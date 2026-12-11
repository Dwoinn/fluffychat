// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:io';

import 'package:matrix/matrix.dart';
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:window_manager/window_manager.dart';

import 'platform_infos.dart';

/// PROTOTYPE: status notifier ("tray") icon for the Linux desktop.
///
/// - Closing the window hides it instead of quitting, so sync and desktop
///   notifications keep running.
/// - The tray menu brings the window back, shows the number of unread chats
///   and offers a real "Quit".
/// - The icon switches to a variant with a red dot while there are unread
///   chats.
///
/// Linux panels do not forward clicks on the icon to the app: they open the
/// menu themselves, so "show" lives in the menu.
class TrayHelper with WindowListener {
  TrayHelper._();

  static final TrayHelper instance = TrayHelper._();

  static const _iconAsset = 'assets/logo/mini/logo_tray.png';
  static const _iconUnreadAsset = 'assets/logo/mini/logo_tray_unread.png';

  static bool get isSupported => PlatformInfos.isLinux;

  bool _initialized = false;
  bool get isActive => _initialized;

  // Keep references: a garbage-collected wrapper removes the native object.
  tray.TrayIcon? _trayIcon;
  tray.Menu? _menu;
  tray.MenuItem? _showItem;
  tray.MenuItem? _unreadItem;
  tray.MenuItem? _quitItem;
  tray.Image? _icon;
  tray.Image? _iconUnread;

  List<Client> _clients = const [];
  final Map<Client, StreamSubscription> _syncSubs = {};
  int? _lastUnread;

  static bool get _french =>
      Platform.localeName.toLowerCase().startsWith('fr');

  static String get _showLabel =>
      _french ? 'Afficher FluffyChat' : 'Show FluffyChat';

  static String get _quitLabel => _french ? 'Quitter' : 'Quit';

  static String _unreadLabel(int count) => switch (count) {
    0 => _french ? 'Aucune discussion non lue' : 'No unread chats',
    1 => _french ? '1 discussion non lue' : '1 unread chat',
    _ => _french ? '$count discussions non lues' : '$count unread chats',
  };

  /// Creates the tray icon and starts intercepting the window close button.
  /// Never throws: without a tray the app must keep its normal behaviour
  /// (closing the window quits).
  Future<void> init(List<Client> clients) async {
    if (!isSupported || _initialized) return;
    try {
      _icon = tray.ImageAsset.fromAsset(_iconAsset);
      _iconUnread = tray.ImageAsset.fromAsset(_iconUnreadAsset);
      final trayIcon = tray.TrayIcon.create();
      final menu = tray.Menu.create();
      if (trayIcon == null || menu == null || _icon == null) {
        Logs().w('[Tray] Tray icon is not available on this system');
        trayIcon?.dispose();
        return;
      }

      _showItem = tray.MenuItem.createWithLabelAndType(
        _showLabel,
        tray.MenuItemType.normal,
      )?..addListener(_onlyClicks(showWindow));
      _unreadItem = tray.MenuItem.createWithLabelAndType(
        _unreadLabel(0),
        tray.MenuItemType.normal,
      )?..isEnabled = false;
      _quitItem = tray.MenuItem.createWithLabelAndType(
        _quitLabel,
        tray.MenuItemType.normal,
      )?..addListener(_onlyClicks(quit));

      menu
        ..addItem(_showItem)
        ..addItem(_unreadItem)
        ..addSeparator()
        ..addItem(_quitItem);

      trayIcon
        ..icon = _icon
        ..setTooltip('FluffyChat')
        ..setContextMenu(menu)
        // Required on Linux, otherwise the menu is not exported to the panel.
        ..setContextMenuTrigger(tray.ContextMenuTrigger.rightClicked)
        ..addListener((event) {
          // Not delivered by Linux panels, but harmless elsewhere.
          if (event is tray.TrayIconClickedEvent) showWindow();
        });

      if (!trayIcon.setVisible(true)) {
        Logs().w('[Tray] No status notifier host, keeping default behaviour');
        trayIcon.dispose();
        return;
      }
      _trayIcon = trayIcon;
      _menu = menu;

      // Only swallow the close button once the icon is really there,
      // otherwise the user would have no way to get the window back.
      await windowManager.ensureInitialized();
      windowManager.addListener(this);
      await windowManager.setPreventClose(true);

      _initialized = true;
      setClients(clients);
    } catch (e, s) {
      Logs().w('[Tray] Unable to set up the tray icon', e, s);
    }
  }

  /// Call again whenever accounts are added or removed.
  void setClients(List<Client> clients) {
    if (!_initialized) return;
    _clients = List.of(clients);
    _syncSubs.removeWhere((client, sub) {
      if (_clients.contains(client)) return false;
      sub.cancel();
      return true;
    });
    for (final client in _clients) {
      _syncSubs[client] ??= client.onSync.stream.listen((_) => _refresh());
    }
    _refresh();
  }

  void _refresh() {
    var unread = 0;
    for (final client in _clients) {
      unread += client.rooms.where((room) => room.isUnreadOrInvited).length;
    }
    if (unread == _lastUnread) return;
    _lastUnread = unread;

    _unreadItem?.label = _unreadLabel(unread);
    _trayIcon
      // nativeapi only tells the panel about menu changes when the menu is
      // (re)assigned: a label change alone leaves the panel's copy stale.
      ?..setContextMenu(_menu)
      ..icon = unread > 0 ? (_iconUnread ?? _icon) : _icon
      ..setTooltip(
        unread > 0 ? 'FluffyChat – ${_unreadLabel(unread)}' : 'FluffyChat',
      );
  }

  Future<void> showWindow() async {
    if (!_initialized) return;
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> quit() async {
    for (final sub in _syncSubs.values) {
      sub.cancel();
    }
    _syncSubs.clear();
    _trayIcon?.dispose();
    _trayIcon = null;
    if (_initialized) {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    }
    exit(0);
  }

  @override
  void onWindowClose() {
    windowManager.hide();
  }

  static FutureOr<void> Function(tray.MenuEvent) _onlyClicks(
    Future<void> Function() action,
  ) => (event) {
    if (event is tray.MenuItemClickedEvent) return action();
  };
}
