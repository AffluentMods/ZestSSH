import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/providers/update_providers.dart';
import 'package:zestssh/services/app_updater.dart';
import 'package:zestssh/services/settings_service.dart';

/// The start after an update says whether it went in: the version that runs
/// is the new one, or the app opened again on the old one (with the end of
/// the installer's log).
void main() {
  test('the new version runs: it went in; the note is gone', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await markUpdatePending(prefs, const PreparedUpdate(version: '3.0.1', executable: 'x', arguments: [], logPath: 'nowhere.log'),
        from: '3.0.0');
    final last = await takeLastUpdate(prefs, '3.0.1');
    expect((last as LastUpdateInstalled).version, '3.0.1');
    expect(prefs.getString(kUpdatePendingKey), isNull);
    expect(await takeLastUpdate(prefs, '3.0.1'), isNull, reason: 'said once');
  });

  test('the old version runs: it did not, with the last lines of the log', () async {
    final dir = await Directory.systemTemp.createTemp('zest-pending-');
    addTearDown(() => dir.delete(recursive: true));
    final log = File('${dir.path}/setup.log')..writeAsStringSync([for (var i = 1; i <= 100; i++) 'line $i'].join('\n'));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await markUpdatePending(prefs, PreparedUpdate(version: '3.0.1', executable: 'x', arguments: const [], logPath: log.path),
        from: '3.0.0');
    final last = await takeLastUpdate(prefs, '3.0.0') as LastUpdateNotInstalled;
    expect(last.version, '3.0.1');
    expect(last.log, startsWith('line 41'));
    expect(last.log, endsWith('line 100'));
  });

  test('another build of the same version: it went in only where that build runs', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    Future<LastUpdate?> after(int? runningBuild) async {
      await markUpdatePending(
          prefs, const PreparedUpdate(version: '3.0.0', build: 280, executable: 'x', arguments: [], logPath: 'nowhere.log'),
          from: '3.0.0');
      return takeLastUpdate(prefs, '3.0.0', runningBuild: runningBuild);
    }

    expect(await after(280), isA<LastUpdateInstalled>());
    expect(await after(281), isA<LastUpdateInstalled>());
    final failed = await after(279);
    expect(failed, isA<LastUpdateNotInstalled>(), reason: 'build 279 opened again: the setup did not put 280 in');
    expect((failed as LastUpdateNotInstalled).version, '3.0.0');
  });

  group('installed as the app quit (from the background)', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('zest-pending-quit-'));
    tearDown(() => dir.delete(recursive: true));

    Future<SharedPreferences> noted() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await markUpdatePending(
          prefs, PreparedUpdate(version: '3.0.1', executable: 'x', arguments: const [], logPath: '${dir.path}/setup.log'),
          from: '3.0.0', atQuit: true);
      return prefs;
    }

    test('in: said so, as after a restart', () async {
      final prefs = await noted();
      final last = await takeLastUpdate(prefs, '3.0.1') as LastUpdateInstalled;
      expect(last.atQuit, isTrue);
      expect(last.version, '3.0.1');
    });

    test('put off (ZestSSH open again then): nothing said, and it is not noted as failed', () async {
      final prefs = await noted();
      File(updateSkippedMarkerFor('${dir.path}/setup.log')).writeAsStringSync('ZestSSH is open again');
      final last = await takeLastUpdate(prefs, '3.0.0');
      expect(last, isA<LastUpdatePutOff>());
      expect(prefs.getString('update_auto_failed'), isNull);
      expect(prefs.getString(kUpdatePendingKey), isNull, reason: 'read once');
    });

    test('not in, and not put off: the failure is said with its log (ZS-1905), as after a restart', () async {
      final prefs = await noted();
      File('${dir.path}/setup.log').writeAsStringSync('Setup failed to copy a file.');
      final last = await takeLastUpdate(prefs, '3.0.0') as LastUpdateNotInstalled;
      expect(last.atQuit, isTrue);
      expect(last.log, contains('Setup failed'));
      expect(prefs.getString('update_auto_failed'), '3.0.1');
    });
  });

  test('the switch of background updates is the device\'s, and Reset all settings turns it back on', () {
    expect(SettingsService.isProfileKey('update_background_download'), isFalse);
    expect(SettingsService.deviceKeys, contains('update_background_download'));
    expect(SettingsService.isResetKey('update_background_download'), isTrue);
  });

  test('the note is kept by "Reset all settings" (it is no setting)', () {
    expect(SettingsService.keptKeys, contains(kUpdatePendingKey));
    expect(SettingsService.isResetKey(kUpdatePendingKey), isFalse);
  });
}
