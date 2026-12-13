# Linux build on OpenShift

`ocp/build.sh` builds the Linux desktop bundle of this fork on the homelab
OpenShift cluster and copies it back. A Flutter Linux bundle links against the
system libraries of the image it was built in (GTK, WebKitGTK, libsecret,
jsoncpp, OpenSSL and their own dependencies), so build it on the distro it
will run on:

| `--distro` | Image | Dockerfile | BuildConfig / ImageStream |
|---|---|---|---|
| `fedora` (default) | `fedora:44` | `ocp/Dockerfile.toolchain.fedora` | `fluffychat-toolchain-fedora` |
| `ubuntu` | `ubuntu:26.04` | `ocp/Dockerfile.toolchain` | `fluffychat-toolchain` |

## How it works

1. Namespace `fluffychat-build` (created if missing), oc context
   `default/api-ocp4-infra-donovanwinter-fr:6443/Dwoinn` (override with
   `OC_CONTEXT`).
2. **Toolchain image**: a BuildConfig per distro, Docker strategy, binary
   source. The script uploads only the Dockerfile, `.fvmrc`, `pubspec.yaml` and
   `pubspec.lock`; the image holds the dev packages, Rust, the Flutter SDK
   pinned by `.fvmrc` and a warm Dart package cache. It is built the first
   time, and again with `--toolchain` (do that after a Flutter bump).
3. **Compilation**: a temporary pod `fluffychat-compile-<distro>` runs that
   image (8 CPU requested, 32 GiB limit, 2 h deadline); the script streams the
   git-tracked sources into it, runs `flutter build linux --release`, then
   streams `build/linux/x64/release/bundle/` back and deletes the pod.

## Usage

```bash
# From a checkout of the branch to build (e.g. tray-prototype with this ocp/ dir)
ocp/build.sh . ~/.local/opt/fluffychat-tray                  # Fedora 44 bundle
ocp/build.sh . ~/.local/opt/fluffychat-tray --toolchain      # rebuild the image first
ocp/build.sh . /tmp/fluffychat-ubuntu --distro ubuntu        # Ubuntu 26.04 bundle
```

The bundle lands in the output directory, which is **wiped first**:
`fluffychat` (the executable), `lib/`, `data/` and the `pubspec.lock` it was
built from. Run it as `<output-dir>/fluffychat`; the user data stays in
`~/.local/share/chat.fluffy.fluffychat`.

To build the toolchain image by hand, without the script:

```bash
oc -n fluffychat-build new-build --name=fluffychat-toolchain-fedora --binary --strategy=docker --to=fluffychat-toolchain-fedora:latest
oc -n fluffychat-build patch bc fluffychat-toolchain-fedora --type=merge -p '{"spec":{"strategy":{"dockerStrategy":{"dockerfilePath":"ocp/Dockerfile.toolchain.fedora"}}}}'
# stage dir = ocp/Dockerfile.toolchain.fedora + .fvmrc + pubspec.yaml + pubspec.lock
oc -n fluffychat-build start-build fluffychat-toolchain-fedora --from-dir=<stage-dir> --follow --wait
```

## Runtime packages on Fedora 44

The bundle needs the runtime side of the build packages:
`gtk3 webkit2gtk4.1 libsecret openssl-libs libX11 libXi pulseaudio-libs`, plus
`mpv-libs` for media playback (media_kit loads libmpv at runtime).
