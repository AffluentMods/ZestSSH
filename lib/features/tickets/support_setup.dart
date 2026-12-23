import 'dart:convert';
import 'dart:ui' show Locale, Size;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/screens/screen_settings.dart' show ScreenRecordingBehaviour, screenTouchModeNameIn;
import 'package:zestssh/features/screens/view/screen_touch.dart' show ScreenTouchMode;
import 'package:zestssh/features/tickets/pointer_seen.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/list_names.dart';
import 'package:zestssh/models/enums.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/theme/ui_density.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// The Setup part of "Include diagnostics" and Copy setup details (support,
/// 21 November 2026): which settings matter to a problem, at once ("Right-click
/// paste is off"), the device and its layout, what this run of the app was
/// handed (a hardware keyboard's keys, which pointers), and the session in
/// front. In English: support reads it.
///
/// What it may say is written here by hand. A setting is named only where it
/// is on [kSetupSettings] (switches, choices and numbers, each said as a word
/// or a number this file wrote, never the text kept), and only where it
/// differs from its default. Never a host, an address, a user name, a key, a
/// password, a snippet, a path, a team's name, an account, a token or a port,
/// and nothing the person typed. Every key SettingsService knows is on that
/// list or on [kSetupNeverKeys] (test/features/tickets/support_setup_test.dart
/// fails for one on neither), so a new setting is never left out by accident
/// and never said by one.

/// What kind of device this is.
enum SetupDeviceKind { phone, tablet, computer }

/// The device, as the Setup lines and the defaults that hang on it need it.
@immutable
class SetupDevice {
  const SetupDevice({required this.kind, required this.platform, this.phoneSettings = false});

  final SetupDeviceKind kind;
  final TargetPlatform platform;

  /// Settings is the phone's page here (a phone, a tablet showing the tabs),
  /// not the computer layout's pop-up: a setting is named as that page names
  /// it.
  final bool phoneSettings;

  bool get computer => kind == SetupDeviceKind.computer;
  bool get tablet => kind == SetupDeviceKind.tablet;
}

/// The kind of [size]'s device: a computer, or a phone or a tablet by its
/// shortest side (600 and more is a tablet, as the key row's default and the
/// split terminal have it).
SetupDeviceKind setupDeviceKind({required bool touchLayout, required Size size}) => !touchLayout
    ? SetupDeviceKind.computer
    : size.shortestSide >= 600
        ? SetupDeviceKind.tablet
        : SetupDeviceKind.phone;

/// The layout in use, said for support: a computer's own; on a phone or a
/// tablet the computer layout or the tabs, and why the tabs where the screen
/// could have the other.
String setupLayout(SetupDeviceKind kind, Size size, LargeScreenLayout chosen) {
  if (kind == SetupDeviceKind.computer) return 'computer layout';
  if (chosen == LargeScreenLayout.computer && isLargeScreen(size)) return 'computer layout (a large screen)';
  if (isLargeScreen(size)) return 'tabs (chosen in Layout on a large screen)';
  if (canBeLargeScreen(size)) return 'tabs (the screen is not a large one held this way)';
  return 'tabs';
}

typedef SetupWords = String Function(AppLocalizations l);

/// English, as Settings shows it in English.
final AppLocalizations _en = lookupAppLocalizations(const Locale('en'));

/// One setting the Setup lines may name: the keys it reads, where it is and
/// what it is called in Settings, and what it says where its value differs
/// from the default (null where it does not, or where what is kept is not a
/// value this file knows how to say).
class SetupSetting {
  SetupSetting._(this.keys, this._page, this._name, this._changed, {SetupWords? phonePage, SetupWords? phoneName})
      : _phonePage = phonePage,
        _phoneName = phoneName;

  /// A switch: On or Off. [inverted]: the row says the opposite of the key
  /// (a key "use the system's program" under a row "Built-in client").
  factory SetupSetting.toggle(String key, SetupWords page, SetupWords name,
          {bool byDefault = true,
          bool Function(SetupDevice device)? defaultFor,
          bool inverted = false,
          SetupWords? phonePage,
          SetupWords? phoneName}) =>
      SetupSetting._([key], page, name, (prefs, device) {
        final v = prefs.get(key);
        if (v is! bool || v == (defaultFor?.call(device) ?? byDefault)) return null;
        return (v != inverted) ? 'On' : 'Off';
      }, phonePage: phonePage, phoneName: phoneName);

  /// A choice among the values of [said], each said as [said] says it. A value
  /// kept that is none of them is "another value", never the value itself.
  factory SetupSetting.choice(String key, SetupWords page, SetupWords name,
          {required String byDefault, required Map<String, SetupWords> said, SetupWords? phonePage, SetupWords? phoneName}) =>
      SetupSetting._([key], page, name, (prefs, device) {
        final v = prefs.get(key);
        if (v is! String || v == byDefault) return null;
        return said[v]?.call(_en) ?? 'another value';
      }, phonePage: phonePage, phoneName: phoneName);

  /// A number, said as one, with [unit]; [named] says the numbers that have a
  /// name of their own (0 for unlimited).
  factory SetupSetting.number(String key, SetupWords page, SetupWords name,
          {num? byDefault,
          num Function(SetupDevice device)? defaultFor,
          String unit = '',
          Map<num, String> named = const {},
          SetupWords? phonePage,
          SetupWords? phoneName}) =>
      SetupSetting._([key], page, name, (prefs, device) {
        final v = prefs.get(key);
        if (v is! num || v == (defaultFor?.call(device) ?? byDefault)) return null;
        return named[v] ?? '${_number(v)}$unit';
      }, phonePage: phonePage, phoneName: phoneName);

  /// How many of something there are (keys hidden, shortcuts changed): said
  /// as that number, never as what they are. None is the default.
  factory SetupSetting.count(String key, SetupWords page, SetupWords name,
          {required int Function(Object kept) count, required String Function(int n) said}) =>
      SetupSetting._([key], page, name, (prefs, device) {
        final v = prefs.get(key);
        if (v == null) return null;
        final n = count(v);
        return n <= 0 ? null : said(n);
      });

  /// A setting read its own way: [keys] are every key it reads.
  factory SetupSetting.custom(List<String> keys, SetupWords page, SetupWords name,
          String? Function(SharedPreferences prefs, SetupDevice device) changed,
          {SetupWords? phonePage, SetupWords? phoneName}) =>
      SetupSetting._(keys, page, name, changed, phonePage: phonePage, phoneName: phoneName);

  /// Every key of the store it reads.
  final List<String> keys;
  final SetupWords _page;
  final SetupWords _name;
  final SetupWords? _phonePage;
  final SetupWords? _phoneName;
  final String? Function(SharedPreferences prefs, SetupDevice device) _changed;

  /// Its line ("Keyboard and mouse > Right-click paste: Off"), or null where
  /// it is at its default.
  String? lineFor(SharedPreferences prefs, SetupDevice device) {
    String? value;
    try {
      value = _changed(prefs, device);
    } catch (_) {
      // A value of another type than the key's (a damaged store): said as
      // nothing, and the rest are still said.
      value = null;
    }
    if (value == null) return null;
    final phone = device.phoneSettings;
    final page = (phone ? _phonePage : null) ?? _page;
    final name = (phone ? _phoneName : null) ?? _name;
    return '${page(_en)} > ${name(_en)}: $value';
  }

  static String _number(num v) => v is double && v == v.roundToDouble() ? '${v.toInt()}' : '$v';

  /// Its name in English as a computer's Settings says it ("Keyboard and
  /// mouse > Right-click paste").
  String get computerLabel => '${_page(_en)} > ${_name(_en)}';

  /// Its name as Settings shows it in [l]'s language: a phone's ([phone])
  /// or a computer's.
  String nameIn(AppLocalizations l, {required bool phone}) => ((phone ? _phoneName : null) ?? _name)(l);

  /// Its name in English as a phone's Settings says it, where that differs
  /// from [computerLabel]; null where it does not.
  String? get phoneLabel {
    final label = '${(_phonePage ?? _page)(_en)} > ${(_phoneName ?? _name)(_en)}';
    return label == computerLabel ? null : label;
  }
}

String _normLabel(String s) => s.replaceAll(RegExp(r'\s*>\s*'), ' > ').trim().toLowerCase();

/// The setting of [kSetupSettings] that [label] names, by a computer's name
/// or a phone's ("Keyboard and mouse > Copy on select"); null where none.
SetupSetting? setupSettingFor(String label) {
  final want = _normLabel(label);
  for (final s in kSetupSettings) {
    if (_normLabel(s.computerLabel) == want) return s;
    final phone = s.phoneLabel;
    if (phone != null && _normLabel(phone) == want) return s;
  }
  return null;
}

/// The computer's name of the setting a phone's Settings calls [label] (a
/// Setup line of a phone names it so, and Astryx may name it so too); null
/// where no setting of [kSetupSettings] is called that on a phone.
String? setupComputerLabelFor(String label) {
  final want = _normLabel(label);
  for (final s in kSetupSettings) {
    final phone = s.phoneLabel;
    if (phone != null && _normLabel(phone) == want) return s.computerLabel;
  }
  return null;
}

// The pages of Settings, as both Settings name them.
String _keyboard(AppLocalizations l) => l.settingsPageKeyboardMouse;
String _terminal(AppLocalizations l) => l.settingsPageTerminalSsh;
String _security(AppLocalizations l) => l.settingsPageSecurityPrivacy;
String _general(AppLocalizations l) => l.settingsInlineSectionGeneral;
String _appearance(AppLocalizations l) => l.settingsInlineSectionAppearance;
String _notifications(AppLocalizations l) => l.settingsNotifications;
String _screens(AppLocalizations l) => l.settingsScreensSection;
String _about(AppLocalizations l) => l.settingsInlineSectionAbout;

/// Every setting the Setup lines may name, in the order they are said: the
/// ones support is asked about most first (the mouse and the keyboard, the
/// terminal), then the rest.
final List<SetupSetting> kSetupSettings = [
  // Keyboard and mouse.
  SetupSetting.toggle('desktop_right_click_paste', _keyboard, (l) => l.settingsInlineRightClickPaste),
  SetupSetting.toggle('desktop_middle_click_paste', _keyboard, (l) => l.settingsInlineMiddleClickPaste),
  SetupSetting.toggle('option_as_meta', _keyboard, (l) => l.hwKeysOptionMeta,
      defaultFor: (d) => d.platform != TargetPlatform.macOS),
  SetupSetting.count('shortcut_overrides', _keyboard, (l) => l.settingsInlineKeyboardShortcutsSection,
      count: _jsonEntries, said: (n) => '$n changed'),
  SetupSetting.toggle('show_extra_keyboard', _keyboard, (l) => l.settingsExtraKeyboardRow),
  SetupSetting.choice('extra_keyboard_position', _keyboard, (l) => l.settingsKeyboardRowPosition,
      byDefault: 'aboveKeyboard',
      said: {
        'aboveKeyboard': (l) => l.settingsAboveKeyboard,
        'aboveTerminal': (l) => l.settingsAboveTerminal,
        'disabled': (_) => 'Off',
      }),
  SetupSetting.custom(['keys_row_hardware', 'keys_row_auto_hide'], _keyboard, (l) => l.hwKeysRowWhen, (prefs, device) {
    final kept = SettingsService(prefs).keysRowHardware;
    if (kept == null) return null;
    // A tablet keeps the keys its keyboard lacks, a phone hides the row; a
    // tablet in the computer layout and a computer as a tablet does.
    final byDefault = device.kind == SetupDeviceKind.phone ? 'hide' : 'missingOnly';
    if (kept == byDefault) return null;
    return switch (kept) {
      'hide' => _en.hwKeysRowAuto,
      'always' => _en.hwKeysRowAlways,
      'missingOnly' => _en.hwKeysRowMissing,
      _ => 'another value',
    };
  }),
  SetupSetting.toggle('soft_keyboard_scrollable_mode', _keyboard, (l) => l.settingsMobScrollableKeyRow, byDefault: false),
  SetupSetting.choice('soft_keyboard_style', _keyboard, (l) => l.keysRowStyle,
      byDefault: 'grouped',
      said: {'grouped': (l) => l.keysRowStyleGrouped, 'flat': (l) => l.keysRowStyleFlat, 'compact': (_) => 'Compact'}),
  SetupSetting.custom(['soft_keyboard_key_size'], _keyboard, (l) => l.keysRowSize, (prefs, device) {
    final v = prefs.get('soft_keyboard_key_size');
    if (v is! String) return null;
    final byDefault = prefs.get('soft_keyboard_style') == 'compact' ? 'small' : 'medium';
    if (v == byDefault) return null;
    return switch (v) {
      'small' => _en.keysRowSizeSmall,
      'medium' => _en.keysRowSizeMedium,
      'large' => _en.keysRowSizeLarge,
      _ => 'another value',
    };
  }),
  SetupSetting.count('soft_keyboard_disabled_keys', _keyboard, (l) => l.settingsMobCustomizeKeys,
      count: (kept) => kept is String ? kept.split(',').where((s) => s.isNotEmpty).length : 0,
      said: (n) => n == 1 ? '1 key hidden' : '$n keys hidden'),
  SetupSetting.toggle('compact_keyboard', _keyboard, (l) => l.settingsCompactKeyboard, byDefault: false),
  SetupSetting.toggle('keyboard_incognito', _keyboard, (l) => l.settingsKeyboardIncognito),
  SetupSetting.toggle('volume_keys_enabled', _keyboard, (l) => l.settingsVolumeKeyShortcuts, byDefault: false),

  // Terminal and SSH.
  // A phone's page has it under Keyboard and mouse (4.2).
  SetupSetting.toggle('copy_on_select', _terminal, (l) => l.settingsInlineCopyOnSelect, phonePage: _keyboard),
  SetupSetting.choice('terminal_font', _terminal, (l) => l.settingsInlineFontFamily,
      phoneName: (l) => l.settingsFont,
      byDefault: TerminalFontFamily.jetBrainsMono.name,
      said: {for (final f in TerminalFontFamily.values) f.name: (l) => f.nameIn(l)}),
  SetupSetting.number('terminal_font_size', _terminal, (l) => l.settingsInlineFontSize, byDefault: 14),
  SetupSetting.number('scrollback_lines', _terminal, (l) => l.settingsInlineScrollbackBuffer,
      phoneName: (l) => l.settingsScrollbackLines, byDefault: 50000, unit: ' lines', named: {0: 'unlimited'}),
  SetupSetting.choice('cursor_style', _terminal, (l) => l.settingsInlineCursorStyle,
      phoneName: (l) => l.settingsMobCursorShape,
      byDefault: TerminalCursorShape.block.key,
      said: {for (final s in TerminalCursorShape.values) s.key: (l) => s.nameIn(l)}),
  SetupSetting.toggle('cursor_blink', _terminal, (l) => l.settingsInlineCursorBlink),
  SetupSetting.choice('cursor_visibility', _terminal, (l) => l.settingsCursorVisibility,
      byDefault: TerminalCursorVisibility.always.key,
      said: {for (final v in TerminalCursorVisibility.values) v.key: (l) => v.nameIn(l)}),
  SetupSetting.toggle('terminal_ligatures', _terminal, (l) => l.settingsMobProgrammingLigatures, byDefault: false),
  SetupSetting.number('terminal_margin', _terminal, (l) => l.settingsTerminalMargin,
      defaultFor: (d) => d.computer ? 8 : 0),
  SetupSetting.toggle('bell_enabled', _terminal, (l) => l.settingsInlineTerminalBell),
  SetupSetting.toggle('keep_screen_awake', _terminal, (l) => l.settingsKeepAwake),
  SetupSetting.toggle('osc52_clipboard', _terminal, (l) => l.settingsOsc52Clipboard, byDefault: false),
  SetupSetting.toggle('auto_reconnect', _terminal, (l) => l.settingsInlineAutoReconnect),
  SetupSetting.toggle('tmux_auto_detect', _terminal, (l) => l.settingsTmuxAutoDetect),
  SetupSetting.toggle('zmodem_detect', _terminal, (l) => l.settingsZmodem),
  SetupSetting.number('keepalive_interval', _terminal, (l) => l.settingsInlineSshKeepaliveInterval,
      phoneName: (l) => l.settingsKeepaliveInterval, byDefault: 30, unit: ' s', named: {0: 'off'}),
  SetupSetting.number('connection_timeout', _terminal, (l) => l.settingsInlineConnectionTimeout, byDefault: 15, unit: ' s'),
  SetupSetting.toggle('mosh_system_client', _terminal, (l) => l.settingsMoshBuiltin, byDefault: false, inverted: true),
  SetupSetting.toggle('session_log_enabled', _terminal, (l) => l.settingsSessionLogEnabled, byDefault: false),
  SetupSetting.toggle('session_log_timestamps', _terminal, (l) => l.settingsSessionLogTimestamps, byDefault: false),
  SetupSetting.toggle('haptic_feedback', _terminal, (l) => l.settingsHapticFeedback),
  SetupSetting.toggle('auto_execute_snippets', _terminal, (l) => l.settingsAutoExecuteSnippets, byDefault: false),
  SetupSetting.choice('tab_source_mode', _terminal, (l) => l.settingsTabSource,
      byDefault: 'auto',
      said: {'auto': (l) => l.tabSourceAuto, 'always': (l) => l.tabSourceAlways, 'off': (l) => l.tabSourceOff}),
  SetupSetting.toggle('tab_source_vault', _terminal, (l) => l.settingsTabSourceVault),
  SetupSetting.toggle('tab_source_group', _terminal, (l) => l.settingsTabSourceGroup),
  SetupSetting.toggle('reachability_checks_enabled', _terminal, (l) => l.settingsHealthChecks, byDefault: false,
      phonePage: _notifications, phoneName: (l) => l.notifPrefsServerHealthChecks),
  SetupSetting.number('health_check_interval', _terminal, (l) => l.settingsInlineCheckInterval, byDefault: 60, unit: ' s'),

  // Security and privacy.
  SetupSetting.toggle('dangerous_command_protection', _security, (l) => l.settingsInlineDangerousCommandProtection),
  SetupSetting.toggle('ask_before_trusting_keys', _security, (l) => l.secSetAskBeforeTrusting),
  SetupSetting.toggle('security_lock_enabled', _security, (l) => l.settingsInlineAppLock, byDefault: false),
  SetupSetting.toggle('encrypting_lock_enabled', _security, (l) => l.secSetEncryptAtRest, byDefault: false),
  SetupSetting.custom(['lock_sessions_shown', 'lock_show_sessions'], _security, (l) => l.secSetLockShowSessions,
      (prefs, device) => switch (SettingsService(prefs).lockSessionsShown) {
            LockSessionsShown.off => null,
            LockSessionsShown.count => 'how many',
            LockSessionsShown.names => 'how many and their names',
          }),
  SetupSetting.toggle('recording_mode_enabled', _security, (l) => l.recModeName, byDefault: false),
  SetupSetting.choice('recording_redact_level', _security, (l) => '${l.recModeName}, ${l.recModeLevelLabel.toLowerCase()}',
      byDefault: 'layout', said: {'strict': (_) => 'Strict'}),

  // General.
  SetupSetting.custom(['app_locale'], _general, (l) => l.settingsLanguage, (prefs, device) {
    final v = prefs.get('app_locale');
    // A language's code and nothing else: what is kept is said only where it
    // looks like one ("de", "pt-BR", "zh_Hant").
    if (v is! String || v.isEmpty) return null;
    return RegExp(r'^[a-z]{2,3}([_-][A-Za-z0-9]{2,8}){0,2}$').hasMatch(v) ? v : 'another value';
  }),
  SetupSetting.choice('large_screen_layout', _general, (l) => l.largeLayoutLabel,
      byDefault: 'computer', said: {'computer': (l) => l.largeLayoutComputer, 'tabs': (l) => l.largeLayoutTabs}),
  SetupSetting.toggle('desktop_minimize_to_tray', _general, (l) => l.settingsInlineCloseToTray, byDefault: false),
  SetupSetting.toggle('desktop_confirm_close_sessions', _general, (l) => l.settingsConfirmCloseWindow),
  SetupSetting.toggle('desktop_restore_sessions', _general, (l) => l.settingsInlineAutoRestore),

  // Appearance.
  SetupSetting.choice('ui_density', _appearance, (l) => l.settingsControlSize,
      byDefault: UiDensity.auto.name, said: {for (final d in UiDensity.values) d.name: (l) => d.nameIn(l)}),
  SetupSetting.toggle('follow_system_theme', _appearance, (l) => l.settingsInlineFollowSystemTheme, byDefault: false),

  // Notifications.
  SetupSetting.toggle('desktop_system_notifications', _notifications, (l) => l.notifPrefsSystemComputer, byDefault: false),
  SetupSetting.toggle('monitor_alerts_enabled', _notifications, (l) => l.notifPrefsMonitorAlerts),
  SetupSetting.toggle('notify_connection_lost', _notifications, (l) => l.notifPrefsConnectionLost),
  SetupSetting.toggle('notify_transfer_complete', _notifications, (l) => l.notifPrefsTransferComplete),
  SetupSetting.toggle('notify_transfer_failed', _notifications, (l) => l.notifPrefsTransferFailed),
  SetupSetting.toggle('notify_security_alerts', _notifications, (l) => l.notifPrefsSecurityAlerts),
  SetupSetting.toggle('notify_update_available', _notifications, (l) => l.notifPrefsUpdateAvailable),

  // Remote screens.
  SetupSetting.toggle('screen_system_keys', _screens, (l) => l.screenSystemKeys),
  SetupSetting.choice('screen_menu_key', _screens, (l) => l.settingsScreenMenuKey,
      byDefault: 'f8', said: {for (final k in ['f8', 'f9', 'f10', 'f11', 'f12']) k: (_) => k.toUpperCase()}),
  SetupSetting.choice('screen_default_scaling', _screens, (l) => l.settingsScreenScalingDefault,
      byDefault: 'fit', said: {'fit': (_) => 'Fit', 'oneToOne': (_) => '1:1', 'remoteResize': (_) => 'Resize the remote'}),
  SetupSetting.custom(['screen_default_touch'], _screens, (l) => l.settingsScreenTouchDefault,
      (prefs, device) =>
          prefs.get('screen_default_touch') == 'mouse' ? screenTouchModeNameIn(_en, ScreenTouchMode.mousePointer) : null),
  SetupSetting.choice('screen_recording', _screens, (l) => l.settingsScreenRecording,
      byDefault: ScreenRecordingBehaviour.cover.name,
      said: {for (final b in ScreenRecordingBehaviour.values) b.name: (l) => b.nameIn(l)}),
  SetupSetting.custom(['screen_default_clipboard'], _screens, (l) => l.settingsScreenClipboardDefault,
      (prefs, device) => prefs.get('screen_default_clipboard') == 'off' ? 'Off' : null),
  SetupSetting.toggle('screen_engine_texture', _screens, (l) => l.settingsScreenGpuDrawing),

  // AI apps, automation, updates.
  // (AI apps is the AI page's second tab from 5.2.)
  SetupSetting.toggle('mcp_enabled', (l) => '${l.settingsPageAi} > ${l.settingsPageMcp}', (l) => l.mcpSwitch, byDefault: false),
  SetupSetting.toggle('automation_enabled', (l) => l.settingsMobAutomation, (l) => l.settingsMobExternalAutomation,
      byDefault: false),
  SetupSetting.toggle('update_check_enabled', _about, (l) => l.updateCheckAutomatic),
  SetupSetting.toggle('update_auto_install', _about, (l) => l.updateAutoInstall, byDefault: false),
  SetupSetting.toggle('update_background_download', _about, (l) => l.updateBackgroundDownload),
];

/// How many entries a JSON object kept as text has (0 where it is none).
int _jsonEntries(Object kept) {
  if (kept is! String || kept.isEmpty) return 0;
  try {
    final v = jsonDecode(kept);
    return v is Map ? v.length : 0;
  } catch (_) {
    return 0;
  }
}

/// Keys the Setup lines never name, with why, so that each key SettingsService
/// knows is decided ([kSetupSettings] or here).
const Set<String> kSetupNeverKeys = {
  // Names, addresses, ports, ids and text the person typed or chose by name.
  'default_username', 'default_port', 'default_identity_id', 'default_snippet_category', 'mcp_port',
  'manual_network_override_id', 'session_log_dir', 'desktop_host_panel_collapsed_groups', 'hosts_folded_sections',
  // Folders of hosts' and groups' own session logs (5.0): paths, and by host.
  'session_log_folders',
  // Which hosts and groups each AI app may reach: ids, kept by the app's token.
  'mcp_host_scopes',
  'tree_display_name_override', 'profile_custom_avatar_path', 'app_theme_id', 'terminal_theme',
  'custom_accent_color', 'default_auth_method',
  // Secrets and the sign-in of other services.
  'prometheus_auth_type', 'prometheus_basic_auth_password', 'prometheus_basic_auth_user', 'prometheus_bearer_token',
  'prometheus_custom_header_key', 'prometheus_url', 'prometheus_verify_ssl', 'backup_destinations',
  'password_managers_v1', 'recording_mask_salt', 'step_up_at', 'team_premium_uid', 'report_vote_device_id',
  // The same switches under the names they have with profiles: read as security_lock_enabled and
  // encrypting_lock_enabled above.
  'lock2_app_lock', 'lock2_encrypting',
  // What a person made or collected, and what is open.
  'custom_app_themes_v1', 'custom_terminal_themes', 'desktop_pinned_connections', 'desktop_saved_tab_groups',
  'desktop_workspaces', 'notification_history', 'pinned_connection_ids', 'quick_connect_recent', 'sftp_local_pins',
  'snippet_usage_v1', 'widget_connections', 'zest_recent_custom_colors', 'monitor_host_alert_prefs_v1',
  'desktop_pane_layout', 'desktop_pane_layout_preset', 'desktop_work_tabs', 'lastOpenSessions', 'last_workspace_id',
  'persisted_active_tab_index', 'persisted_sessions', 'persisted_tab_snapshots_v1', 'settings_last_section',
  'soft_keyboard_row1_order', 'soft_keyboard_row2_order',
  // What was sent from the command window: typed text, which can hold a secret.
  'command_window_history',
  // The keys that send (5.0): a text they type can hold a secret. And whether a computer shows the
  // button bar, which is how a window is laid out.
  'key_mappings', 'button_bar_shown',
  // The in-app AI's provider and a compatible service's address (a company gateway's); its profiles,
  // with the names the person gave them (5.2).
  'ai_provider', 'ai_base_url', 'ai_base_url_local', 'ai_base_url_custom', 'ai_profiles', 'ai_profile_active',
  // What ZestSSH AI may do without asking (5.4): a security choice, never set from a ticket.
  'ai_permission_mode',
  // How panels and lists are laid out: sizes, columns, what is folded or collapsed.
  'compact_session_bar', 'desktop_host_panel_visible', 'desktop_host_panel_width', 'desktop_sidebar_collapsed', 'desktop_sidebar_width', 'dim_inactive_panes',
  'sftp_dock_follow_terminal', 'sftp_dock_height', 'sftp_dock_side', 'sftp_dock_two_panes', 'sftp_dock_whole', 'sftp_dock_width', 'ai_dock_width',
  'terminal_window_frames', 'desktop_window_bounds',
  'desktop_connection_editor_width', 'hosts_sort', 'snippets_sort', 'sftp_sort', 'monitor_table_sort',
  'sftp_text_size', 'editor_word_wrap', 'snippets_grid', 'monitor_chart_range', 'monitor_auto_refresh_seconds', 'phone_hosts_folded',
  'phone_snippets_folded', 'history_hide_trivial',
  'sftp_col_name', 'sftp_col_size', 'sftp_col_modified', 'sftp_panes_split', 'sftp_panes_split_stacked',
  'sftp_rail_collapsed', 'mobile_split_ratio',
  // Which local programs this device agreed to run (4.2): host ids and fingerprints.
  'local_program_agreed',
  'sftp_rail_split', 'workflow_run_panel_fraction', 'host_card_settings', 'hosts_list_columns', 'hosts_view_list',
  'hosts_view_mode', 'monitor_chart_series_v1', 'monitor_column_widths_v1', 'monitor_columns_v1', 'monitor_sort_mode',
  'monitor_threshold_config_v1', 'screen_display_strip', 'screen_panel_folded', 'screen_bar_kept', 'screen_mouse_bar',
  'screen_mouse_bar_at', 'screen_scroll_strip_at', 'screen_bar_button_at',
  // Chosen elsewhere than Settings (an editor's menu, a screen's menu, a dialog), or a row Settings no longer has.
  'editor_minimap', 'editor_nano_keys', 'editor_terminal_look', 'editor_text_size', 'screen_cmd_as_ctrl',
  'screen_smooth_scaling', 'copy_screen_lines', 'terminal_read_aloud', 'command_history_enabled',
  'command_history_include_sensitive', 'command_history_suggestions', 'close_confirmation',
  'snippet_destructive_confirm', 'agentless_monitor_enabled', 'auto_restore_workspace', 'monitor_data_source',
  'sync_off_notice_hidden', 'auto_backup_interval', 'sync_interval_minutes',
  'command_window_line_delay', 'type_password_press_enter',
  // The file browser's look: not needed for support.
  'sftp_delete_hold_seconds', 'sftp_hidden_level', 'sftp_time_format',
  // What sync knows of the state it last shared.
  'last_sync_time', 'sync_content_hash', 'sync_dirty', 'sync_dirty_since', 'sync_mode', 'sync_paused_until',
  'sync_recovery_key_set', 'sync_disconnect_owed', 'sync_server_version', 'sync_store_updated_at', 'themes_synced',
  // What was seen, answered or done once.
  'acked_policy_version', 'ios_port_forward_intro_shown', 'onboarding_complete', 'pins_migrated_to_db',
  'tmux_intro_seen', 'screen_hints_seen', 'update_dismissed_version', 'update_pill_hidden_on', 'sync_turn_on_asked',
  'app_lock_offered', 'passkey_offered', 'recovery_proof_ask_dismissed', 'review_first_seen', 'review_good_sessions',
  'session_notification_asked',
  'review_asked_version', 'report_vote_device_votes', 'mac_keychain_told_build', 'store_handover_remove_tried',
  'store_handover_older_told',
  // What the app keeps for its own work.
  'cached_server_stats', 'changed_host_keys', 'desktop_entitlement_checked_at', 'desktop_entitlement_cloud_sync',
  'desktop_entitlement_pro', 'feedback_last_sent_at', 'feedback_queue_v1', 'team_premium_member',
  'last_auto_backup_time', 'last_change_backup_time', 'monitor_capabilities_v1', 'orchard_key_replacement_v1',
  'sftp_delete_failures', 'ftps_partial_uploads', 'update_last_check_ms', 'update_pending_v1', 'update_auto_failed',
  'sftp_only_turned_back', 'widget_locked',
};

/// Beginnings of keys the Setup lines never name: each is one host's, one
/// network's or one account's (its id is in the key).
const List<String> kSetupNeverPrefixes = [
  'zest_split_', 'active_first_', 'screen_touch.', 'screen_clipboard.', 'os_kind_', 'terminal_theme_', 'sftp_sync_',
  'zest_network_mode_', 'sftp_folder_visits:', 'sftp_pin_declined:', 'jump_gate_notice_shown:', 'team_sync_offer_told_',
  // The in-app AI's model, one key per provider.
  'ai_model_',
];

/// The lines of the settings in [prefs] that differ from their defaults on
/// [device], in [kSetupSettings]' order.
List<String> setupSettingLines(SharedPreferences prefs, SetupDevice device) => [
      for (final s in kSetupSettings) ?s.lineFor(prefs, device),
    ];

/// The session in front, as the Setup lines say it: never its host, its user
/// or its title.
@immutable
class SetupSession {
  const SetupSession({
    required this.protocol,
    required this.status,
    this.alternateScreen,
    this.mouse,
    this.bracketedPaste,
    this.tmux = false,
    this.compatibilityMode,
  });

  /// Its kind of connection, in English ("SSH", "Mosh (built-in)").
  final String protocol;

  /// connecting, connected, disconnected, error.
  final String status;

  /// Whether a full-screen program has the terminal (vim, less, htop); null
  /// where the session has no terminal now.
  final bool? alternateScreen;

  /// What the program asked of the mouse ("clicks", "clicks and drags"), or
  /// null where it holds none; [hasTerminal] says whether this was known.
  final String? mouse;

  /// Whether the program asked for pasted text marked as such.
  final bool? bracketedPaste;

  /// Whether the session shows tmux's panes (tmux mode).
  final bool tmux;

  /// Whether its host connects in compatibility mode; null where not known.
  final bool? compatibilityMode;

  bool get hasTerminal => alternateScreen != null;

  String line() {
    String yes(bool b) => b ? 'on' : 'off';
    return [
      'Session in front: $protocol, $status',
      if (hasTerminal) ...[
        'alternate screen ${yes(alternateScreen!)}',
        mouse == null ? 'the program does not hold the mouse' : 'the program holds the mouse ($mouse)',
        'bracketed paste ${yes(bracketedPaste ?? false)}',
      ],
      'tmux mode ${yes(tmux)}',
      if (compatibilityMode != null) 'compatibility mode ${yes(compatibilityMode!)}',
    ].join('; ');
  }
}

/// Everything the Setup part says, gathered at one moment.
@immutable
class SupportSetup {
  const SupportSetup({
    required this.device,
    required this.layout,
    required this.size,
    this.pixelRatio = 1,
    this.textScale = 1,
    this.hardwareKeyboard,
    this.pointers = const PointerFacts(),
    this.settings = const [],
    this.session,
  });

  final SetupDevice device;

  /// [setupLayout]'s words.
  final String layout;

  /// The window's (a computer) or the screen's size, in logical pixels.
  final Size size;
  final double pixelRatio;
  final double textScale;

  /// Whether a hardware keyboard's key came in this run (a phone or a tablet:
  /// hardwareKeyboardUseProvider); null on a computer.
  final bool? hardwareKeyboard;
  final PointerFacts pointers;

  /// [setupSettingLines].
  final List<String> settings;
  final SetupSession? session;

  /// The lines, in English.
  List<String> lines() {
    // Two places at most, a point always (English, for support; never shown
    // on a screen).
    String n(double v) {
      final r = (v * 100).round() / 100;
      return r == r.roundToDouble() ? '${r.toInt()}.0' : '$r';
    }
    return [
      'Device: ${device.kind.name}, $layout',
      '${device.computer ? 'Window' : 'Screen'}: ${size.width.round()} x ${size.height.round()} logical pixels, '
          'pixel ratio ${n(pixelRatio)}, text scale ${n(textScale)}',
      if (hardwareKeyboard != null)
        'Hardware keyboard: ${hardwareKeyboard! ? 'a key came in this run' : 'no key came in this run'}',
      ...pointers.lines(),
      if (settings.isEmpty)
        'Settings changed from their defaults: none'
      else ...[
        'Settings changed from their defaults (${settings.length}):',
        for (final s in settings) '  $s',
      ],
      session?.line() ?? 'Session in front: none',
    ];
  }
}
