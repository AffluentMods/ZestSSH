import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:quick_actions/quick_actions.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/services/deep_link_service.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/host_address.dart';

/// Manages app shortcuts (iOS Quick Actions / Android App Shortcuts).
///
/// Provides one-tap connection launching from the OS-level app icon
/// long-press menu. Shows the 4 most recently connected servers.
class ShortcutService {
  static const QuickActions _quickActions = QuickActions();

  /// The host of the shortcut last picked, until something connects to it:
  /// set as the app starts and while it runs, and told to whoever listens
  /// (it was read once, as the home screen started).
  static final pendingConnection = ValueNotifier<String?>(null);

  /// Get and clear any pending connection ID from a shortcut launch.
  static String? consumePendingConnectionId() {
    final id = pendingConnection.value;
    pendingConnection.value = null;
    return id;
  }

  /// A shortcut of the app's icon picked, [type] naming it: a recent host,
  /// or one of [fixedItems], whose type is the link it opens.
  static void picked(String type) {
    AppLogger.info('Quick action triggered: $type');
    if (type.startsWith('connect_')) {
      pendingConnection.value = type.replaceFirst('connect_', '');
    } else if (fixedLinks.contains(type)) {
      DeepLinkService.injectLinkText(type);
    }
  }

  /// The links of the app icon's fixed shortcuts: New host, Import SSH
  /// config and Snippets, as Android's manifest has them
  /// (res/xml/shortcuts.xml).
  static const fixedLinks = ['zestssh://connection/new', 'zestssh://import/ssh-config', 'zestssh://snippets'];

  /// The fixed shortcuts on an iPhone or iPad, which has no manifest of
  /// them: Android's three, in [l10n]'s words. iOS had none (platform parity
  /// audit, November 2026).
  static List<ShortcutItem> fixedItems(AppLocalizations l10n) => [
        for (final (link, title) in [
          (fixedLinks[0], l10n.appIconShortcutNewHost),
          (fixedLinks[1], l10n.settingsImportSshConfig),
          (fixedLinks[2], l10n.snippetsTitle),
        ])
          ShortcutItem(type: link, localizedTitle: title),
      ];

  /// What the app icon shows: the [recent] hosts, the last used first, four
  /// at most (iOS shows four). On an iPhone or iPad ([fixed]) New host is
  /// always the last of the four, so a host can always be added from the
  /// icon: three recent hosts at most, then Import SSH config and Snippets
  /// in the places the recent hosts leave, then New host.
  static List<ShortcutItem> itemsFor(List<Connection> recent, {required bool fixed, required bool android,
      required AppLocalizations l10n}) {
    final hosts = [
      for (final conn in recent.take(fixed ? 3 : 4))
        ShortcutItem(
          type: 'connect_${conn.id}',
          localizedTitle: conn.label.isNotEmpty ? conn.label : hostWithPort(conn.host, conn.port),
          icon: android ? 'ic_shortcut_connect' : 'ConnectIcon',
        ),
    ];
    if (!fixed) return hosts;
    final [newHost, ...fillers] = fixedItems(l10n);
    return [...hosts, ...fillers.take(3 - hosts.length), newHost];
  }

  /// Initialize shortcut handling. Call once on app startup.
  static void initialize() {
    // Desktop platforms don't support quick actions
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) return;

    _quickActions.initialize(picked);
  }

  /// Update shortcuts with the most recently connected servers.
  ///
  /// Call this after a successful connection or on app startup
  /// when connection data is available.
  static Future<void> updateShortcuts(List<Connection> recentConnections) async {
    // Desktop platforms don't support quick actions
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) return;

    try {
      // Android has the fixed ones from its manifest.
      final shortcuts =
          itemsFor(recentConnections, fixed: Platform.isIOS, android: Platform.isAndroid, l10n: gl10n);

      await _quickActions.setShortcutItems(shortcuts);
      AppLogger.info('Updated ${shortcuts.length} app shortcuts');
    } catch (e) {
      AppLogger.error('Failed to update shortcuts', e);
    }
  }

  /// Clear all shortcuts.
  static Future<void> clearShortcuts() async {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) return;

    try {
      await _quickActions.clearShortcutItems();
    } catch (e) {
      AppLogger.error('Failed to clear shortcuts', e);
    }
  }
}
