#!/usr/bin/env bash
# Build the FluffyChat Linux bundle on OpenShift and copy it back.
#
#   build.sh <source-dir> <output-dir> [--distro fedora|ubuntu] [--toolchain]
#
# --distro picks the toolchain image, so the bundle links against the
# libraries of the host it will run on (default: fedora, i.e. Fedora 44;
# ubuntu is Ubuntu 26.04). Each distro has its own BuildConfig and image:
#   fedora  ocp/Dockerfile.toolchain.fedora  bc/fluffychat-toolchain-fedora
#   ubuntu  ocp/Dockerfile.toolchain         bc/fluffychat-toolchain
#
# The toolchain image (Flutter, Rust, packages) is built by the BuildConfig
# once, then again whenever the Flutter version in .fvmrc changes
# (--toolchain). The compilation itself runs in a temporary pod started from
# that image: no image to push, so no one-hour limit from the registry token.
#
# OC_CONTEXT overrides the oc context (default: the homelab cluster).
set -euo pipefail

usage() { sed -n '4p' "$0" | sed 's/^#  */usage: /' >&2; exit 2; }

DISTRO=fedora; TOOLCHAIN=; ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --distro) DISTRO=${2:-}; shift 2 || usage ;;
    --distro=*) DISTRO=${1#*=}; shift ;;
    --toolchain) TOOLCHAIN=1; shift ;;
    -h|--help) usage ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
[ ${#ARGS[@]} -eq 2 ] || usage

case "$DISTRO" in
  fedora) BC=fluffychat-toolchain-fedora; DOCKERFILE=Dockerfile.toolchain.fedora ;;
  ubuntu) BC=fluffychat-toolchain;        DOCKERFILE=Dockerfile.toolchain ;;
  *) echo "unknown distro: $DISTRO (fedora or ubuntu)" >&2; exit 2 ;;
esac

SRC=$(realpath "${ARGS[0]}"); OUT=$(realpath -m "${ARGS[1]}")
HERE=$(cd "$(dirname "$0")" && pwd)
CTX=${OC_CONTEXT:-"default/api-ocp4-infra-donovanwinter-fr:6443/Dwoinn"}
NS=fluffychat-build
POD=fluffychat-compile-$DISTRO
oc() { command oc --context="$CTX" -n "$NS" "$@"; }

command oc --context="$CTX" get ns "$NS" >/dev/null 2>&1 || command oc --context="$CTX" create namespace "$NS"

if ! oc get bc "$BC" >/dev/null 2>&1; then
  oc new-build --name="$BC" --binary --strategy=docker --to="$BC:latest" >/dev/null
  oc patch bc "$BC" --type=merge -p \
    "{\"spec\":{\"strategy\":{\"dockerStrategy\":{\"dockerfilePath\":\"ocp/$DOCKERFILE\"}}}}" >/dev/null
fi

# Git-tracked sources, without the other platforms.
srctar() {
  ( cd "$SRC" && git ls-files -co --exclude-standard -z \
      | grep -zvE '^(android|ios|macos|windows|web|integration_test|fastlane|\.github)/' \
      | tar --null -T - -cf - )
}

if [ -n "$TOOLCHAIN" ] || ! oc get istag "$BC:latest" >/dev/null 2>&1; then
  echo ">>> toolchain image ($DISTRO)"
  STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
  mkdir -p "$STAGE/ocp"; cp "$HERE/$DOCKERFILE" "$STAGE/ocp/"
  cp "$SRC/.fvmrc" "$SRC/pubspec.yaml" "$SRC/pubspec.lock" "$STAGE/"
  oc start-build "$BC" --from-dir="$STAGE" --follow --wait
fi

echo ">>> build pod"
IMG=$(oc get istag "$BC:latest" -o jsonpath='{.image.dockerImageReference}')
oc delete pod "$POD" --ignore-not-found --wait >/dev/null
trap 'oc delete pod "$POD" --ignore-not-found --wait=false >/dev/null 2>&1; rm -rf "${STAGE:-}"' EXIT
oc apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: $POD
spec:
  restartPolicy: Never
  activeDeadlineSeconds: 7200
  containers:
  - name: build
    image: $IMG
    command: ["sleep", "7200"]
    securityContext: {runAsUser: 0}
    resources:
      requests: {cpu: "8", memory: 12Gi}
      limits: {memory: 32Gi}
YAML
oc wait --for=condition=Ready "pod/$POD" --timeout=600s >/dev/null

echo ">>> sending sources"
srctar | oc exec -i "$POD" -- tar -xf - -C /app --no-same-owner

echo ">>> compiling"
oc exec "$POD" -- bash -c 'cd /app && flutter pub get && flutter build linux --release \
  && cp pubspec.lock build/linux/x64/release/bundle/'

echo ">>> fetching the bundle"
rm -rf "$OUT"; mkdir -p "$OUT"
oc exec "$POD" -- tar -C /app/build/linux/x64/release/bundle -cf - . | tar -xf - -C "$OUT"
ls -la "$OUT"
