import 'dart:ui' show Locale, Size;

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/feedback/feedback_report.dart';
import 'package:zestssh/features/tickets/pointer_seen.dart';
import 'package:zestssh/features/tickets/support_diagnostics.dart';
import 'package:zestssh/features/tickets/support_setup.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/list_names.dart';
import 'package:zestssh/models/enums.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// The Setup part of support's diagnostics (support, 21 November 2026): what
/// it may say of the settings is a list written by hand, each said only where
/// it differs from its default, and every key SettingsService knows is on that
/// list or on the list of keys never said.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  const windows = SetupDevice(kind: SetupDeviceKind.computer, platform: TargetPlatform.windows);
  const mac = SetupDevice(kind: SetupDeviceKind.computer, platform: TargetPlatform.macOS);
  const phone = SetupDevice(kind: SetupDeviceKind.phone, platform: TargetPlatform.android, phoneSettings: true);
  const iPad = SetupDevice(kind: SetupDeviceKind.tablet, platform: TargetPlatform.iOS);

  Future<SharedPreferences> store(Map<String, Object> values) async {
    SharedPreferences.setMockInitialValues(values);
    return SharedPreferences.getInstance();
  }

  Set<String> allowed() => {for (final s in kSetupSettings) ...s.keys};

  /// The keys of [known] neither list decides.
  Set<String> undecided(Set<String> known) => known.difference({...allowed(), ...kSetupNeverKeys});

  group('every key is decided', () {
    test('each key SettingsService knows is on the allowlist or never said, never both, and no list names a key it '
        'no longer has', () {
      final known = {...SettingsService.resetKeys, ...SettingsService.keptKeys};
      expect(undecided(known), isEmpty,
          reason: 'a key SettingsService keeps that support_setup.dart does not decide: put it on kSetupSettings '
              '(a switch, a choice or a number, said only as words written there) or on kSetupNeverKeys');
      expect(allowed().intersection(kSetupNeverKeys), isEmpty);
      expect({...allowed(), ...kSetupNeverKeys}.difference(known), isEmpty,
          reason: 'a list names a key SettingsService no longer has');
      // A new setting added to SettingsService alone is caught.
      expect(undecided({...known, 'a_setting_of_next_week'}), {'a_setting_of_next_week'});
    });

    test("each beginning of a key is never said (a host's, a network's, an account's), and no allowed key begins so",
        () {
      final beginnings = {...SettingsService.resetPrefixes, ...SettingsService.keptPrefixes};
      expect(beginnings.difference(kSetupNeverPrefixes.toSet()), isEmpty);
      expect(kSetupNeverPrefixes.toSet().difference(beginnings), isEmpty);
      for (final key in allowed()) {
        expect(kSetupNeverPrefixes.any(key.startsWith), isFalse, reason: key);
      }
    });

    test('the keys that name a person, a place or a secret are on the never list', () {
      expect(
        kSetupNeverKeys,
        containsAll(<String>[
          'default_username', 'default_port', 'mcp_port', 'session_log_dir', 'default_identity_id',
          'prometheus_url', 'prometheus_bearer_token', 'prometheus_basic_auth_password', 'backup_destinations',
          'password_managers_v1', 'recording_mask_salt', 'tree_display_name_override', 'default_snippet_category',
          'desktop_host_panel_collapsed_groups', 'hosts_folded_sections', 'terminal_theme', 'app_theme_id',
        ]),
      );
    });
  });

  group('what the settings say', () {
    test('nothing where nothing was changed, and nothing where a value was set to its default', () async {
      expect(setupSettingLines(await store({}), windows), isEmpty);
      final atDefault = await store({
        'desktop_right_click_paste': true,
        'desktop_middle_click_paste': true,
        'copy_on_select': true,
        'terminal_font_size': 14.0,
        'scrollback_lines': 50000,
        'cursor_style': 'block',
        'option_as_meta': true,
        'terminal_margin': 8.0,
        'extra_keyboard_position': 'aboveKeyboard',
        'large_screen_layout': 'computer',
        'dangerous_command_protection': true,
        'keepalive_interval': 30,
      });
      expect(setupSettingLines(atDefault, windows), isEmpty);
      // A Mac's Option key types characters until changed; a phone's margin is 0.
      expect(setupSettingLines(await store({'option_as_meta': false, 'terminal_margin': 0.0}), mac), [
        '${en.settingsPageTerminalSsh} > ${en.settingsTerminalMargin}: 0',
      ]);
      expect(setupSettingLines(await store({'terminal_margin': 0.0}), phone), isEmpty);
    });

    test('a changed setting is said where Settings has it, in English, with its value', () async {
      final prefs = await store({
        'desktop_right_click_paste': false,
        'desktop_middle_click_paste': false,
        'copy_on_select': false,
        'terminal_font_size': 16.0,
        'scrollback_lines': 0,
        'extra_keyboard_position': 'aboveTerminal',
        'compact_keyboard': true,
        'option_as_meta': false,
        'large_screen_layout': 'tabs',
        'dangerous_command_protection': false,
        'cursor_style': 'underline',
        'shortcut_overrides': '{"copy":"ctrl+shift+c","paste":"ctrl+shift+v"}',
        'mosh_system_client': true,
        'keepalive_interval': 0,
      });
      final lines = setupSettingLines(prefs, windows);
      expect(lines, [
        'Keyboard and mouse > Right-click paste: Off',
        'Keyboard and mouse > Middle-click paste: Off',
        'Keyboard and mouse > Option key as Meta: Off',
        'Keyboard and mouse > Keyboard shortcuts: 2 changed',
        'Keyboard and mouse > Keyboard row position: Above terminal',
        'Keyboard and mouse > Compact keyboard: On',
        'Terminal and SSH > Copy on select: Off',
        'Terminal and SSH > Font size: 16',
        'Terminal and SSH > Scrollback buffer: unlimited',
        'Terminal and SSH > Cursor style: ${TerminalCursorShape.underline.nameIn(en)}',
        'Terminal and SSH > SSH keepalive interval: off',
        'Terminal and SSH > Built-in Mosh client: Off',
        'Security and privacy > Dangerous command protection: Off',
        'General > Layout on a large screen: Tabs',
      ]);
      expect(lines.join('\n'), isNot(contains('ctrl')), reason: 'how many shortcuts changed, not which');
    });

    test("a phone's Settings names a setting as its own page does; a tablet's key row has a tablet's default",
        () async {
      final prefs = await store({'scrollback_lines': 10000, 'keys_row_auto_hide': false});
      expect(setupSettingLines(prefs, phone), [
        'Keyboard and mouse > With a hardware keyboard: ${en.hwKeysRowAlways}',
        'Terminal and SSH > ${en.settingsScrollbackLines}: 10000 lines',
      ]);
      expect(setupSettingLines(await store({'keys_row_hardware': 'missingOnly'}), iPad), isEmpty);
      expect(setupSettingLines(await store({'keys_row_hardware': 'missingOnly'}), phone), [
        'Keyboard and mouse > With a hardware keyboard: ${en.hwKeysRowMissing}',
      ]);
    });

    test('a value planted in a key that is not on the list is never said, and a value on the list that is not one '
        'it knows is "another value", never the value', () async {
      final values = <String, Object>{};
      for (final key in [...SettingsService.resetKeys, ...SettingsService.keptKeys]) {
        values[key] = 'zz-secret-$key';
      }
      for (final prefix in [...SettingsService.resetPrefixes, ...SettingsService.keptPrefixes]) {
        values['${prefix}host-7'] = 'zz-secret-$prefix';
      }
      values.addAll({
        'default_username': 'deploy-zz',
        'default_port': 2222,
        'mcp_port': 47123,
        'session_log_dir': r'C:\Users\alex\zz-logs',
        'prometheus_url': 'https://metrics.zz.example.com',
        'prometheus_bearer_token': 'eyJhbGciOiJIUzI1NiJ9.zz-token.sig',
        'default_identity_id': 'identity-zz-0001',
        'health_check_interval': 'zz-not-a-number',
        'app_locale': 'zz-not a language; rm -rf /',
        'mystery_key_of_a_later_version': 'zz-secret-later',
      });
      final text = setupSettingLines(await store(values), windows).join('\n');
      expect(text, isNot(contains('zz')), reason: text);
      for (final planted in ['deploy', '2222', '47123', 'alex', 'metrics', 'eyJ', 'identity', 'rm -rf']) {
        expect(text, isNot(contains(planted)), reason: planted);
      }
      // What was kept under a choice's key is not a value it knows.
      expect(text, contains('Keyboard and mouse > Keyboard row position: another value'));
      expect(text, contains('General > Language: another value'));
      // A switch or a number holding text says nothing.
      expect(text, isNot(contains('Right-click paste')));
      expect(text, isNot(contains('Check interval')));
    });

    test('a language is said by its code alone', () async {
      expect(setupSettingLines(await store({'app_locale': 'pt-BR'}), windows), ['General > Language: pt-BR']);
    });
  });

  group('the device and the layout', () {
    test('a computer, a phone, a tablet by its shortest side', () {
      expect(setupDeviceKind(touchLayout: false, size: const Size(390, 844)), SetupDeviceKind.computer);
      expect(setupDeviceKind(touchLayout: true, size: const Size(390, 844)), SetupDeviceKind.phone);
      expect(setupDeviceKind(touchLayout: true, size: const Size(844, 390)), SetupDeviceKind.phone);
      expect(setupDeviceKind(touchLayout: true, size: const Size(1180, 820)), SetupDeviceKind.tablet);
      expect(setupDeviceKind(touchLayout: true, size: const Size(820, 1180)), SetupDeviceKind.tablet);
    });

    test('the layout in use, and why the tabs where the screen could have the computer layout', () {
      const big = Size(1180, 820);
      expect(setupLayout(SetupDeviceKind.computer, big, LargeScreenLayout.tabs), 'computer layout');
      expect(setupLayout(SetupDeviceKind.tablet, big, LargeScreenLayout.computer), 'computer layout (a large screen)');
      expect(setupLayout(SetupDeviceKind.tablet, big, LargeScreenLayout.tabs), 'tabs (chosen in Layout on a large screen)');
      expect(setupLayout(SetupDeviceKind.tablet, const Size(820, 1180), LargeScreenLayout.computer),
          'tabs (the screen is not a large one held this way)');
      expect(setupLayout(SetupDeviceKind.phone, const Size(390, 844), LargeScreenLayout.computer), 'tabs');
    });
  });

  group('the Setup part of the diagnostics', () {
    const ctx = FeedbackContext(
      appVersion: '4.1.2',
      build: 321,
      platform: 'ios',
      osVersion: '18.1',
      locale: 'en-US',
      tier: 'squeezed',
    );

    test('is said above the log, scrubbed, and only where it was gathered', () {
      AppLogger.forget();
      AppLogger.remember(LogRecord(Level.WARNING, 'Connection to admin@db-07.example.net refused', 'ZestSSH'));
      addTearDown(AppLogger.forget);
      const setup = SupportSetup(
        device: iPad,
        layout: 'computer layout (a large screen)',
        size: Size(1180, 820),
        pixelRatio: 2,
        hardwareKeyboard: false,
        pointers: PointerFacts(pressed: {PointerDeviceKind.touch}, hovered: {PointerDeviceKind.mouse}),
        settings: ['Keyboard and mouse > Right-click paste: Off'],
        session: SetupSession(protocol: 'SSH', status: 'connected', alternateScreen: true, mouse: 'clicks',
            bracketedPaste: true, compatibilityMode: false),
      );
      final text = supportDiagnostics(ctx, setup: setup, now: DateTime.utc(2026, 11, 21, 10, 20));
      final setupAt = text.indexOf('\nSetup:\n');
      final logAt = text.indexOf('\nLog, the last');
      expect(setupAt, greaterThan(text.indexOf('Time: 2026-11-21T10:20:00Z')));
      expect(logAt, greaterThan(setupAt));
      expect(text.substring(setupAt, logAt).trim().split('\n'), [
        'Setup:',
        '  Device: tablet, computer layout (a large screen)',
        '  Screen: 1180 x 820 logical pixels, pixel ratio 2.0, text scale 1.0',
        '  Hardware keyboard: no key came in this run',
        '  Pointers in this run: mouse (moved without pressing); touch (pressed)',
        '  Secondary button press (right click): not seen',
        '  Middle button press: not seen',
        '  Scroll signal (a wheel): not seen',
        '  Trackpad pan or zoom: not seen',
        '  Settings changed from their defaults (1):',
        '    Keyboard and mouse > Right-click paste: Off',
        '  Session in front: SSH, connected; alternate screen on; the program holds the mouse (clicks); '
            'bracketed paste on; tmux mode off; compatibility mode off',
      ]);
      expect(text, isNot(contains('db-07.example.net')));

      final without = supportDiagnostics(ctx, now: DateTime.utc(2026, 11, 21, 10, 20));
      expect(without, isNot(contains('Setup:')));
      expect(without, contains('refused'));
    });

    test("a computer's window, no keyboard line, no session, nothing changed", () {
      const setup = SupportSetup(device: windows, layout: 'computer layout', size: Size(1440, 900));
      expect(setup.lines(), [
        'Device: computer, computer layout',
        'Window: 1440 x 900 logical pixels, pixel ratio 1.0, text scale 1.0',
        'Pointers in this run: none yet',
        'Secondary button press (right click): not seen',
        'Middle button press: not seen',
        'Scroll signal (a wheel): not seen',
        'Trackpad pan or zoom: not seen',
        'Settings changed from their defaults: none',
        'Session in front: none',
      ]);
    });

    test('a session with no terminal now says its kind and state only', () {
      expect(const SetupSession(protocol: 'Mosh (built-in client)', status: 'disconnected', tmux: false).line(),
          'Session in front: Mosh (built-in client), disconnected; tmux mode off');
    });
  });
}
