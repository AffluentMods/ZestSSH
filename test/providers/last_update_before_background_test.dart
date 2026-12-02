import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/update_providers.dart';
import 'package:zestssh/services/app_updater.dart';
import 'package:zestssh/services/background_update.dart';
import 'package:zestssh/services/update_check_service.dart';
import 'package:zestssh/services/update_manifest.dart';

/// An update handed to the installer as the app quit, that did not go in:
/// at the next start the background updater clears its folder away, the
/// installer's log with it, while the start was still about to read that
/// log to say why the update failed (behind Copy details). The log is now
/// read first.
void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('zest-last-update-test-');
  });
  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('the log of an update that did not go in at quit is read before its folder is cleared', () async {
    final root = Directory(p.join(tmp.path, 'updates'))..createSync();
    final dir = Directory(p.join(root.path, 'zestssh-update-3.0.1-a1b2c3'))..createSync();
    final log = p.join(dir.path, 'setup.log');
    File(log).writeAsStringSync('Setup started\nThe disk is full: nothing was changed.\n');
    final release = UpdateInfo(
      version: '3.0.1',
      downloadUrl: 'https://zestssh.com/download',
      notes: 'What is new in 3.0.1.',
      package: UpdatePackage(
        url: Uri.parse('https://zestssh.com/downloads/ZestSSH-3.0.1-Setup.exe'),
        sha256: 'ab' * 32,
        size: 1000,
      ),
    );
    File(p.join(root.path, 'state.json')).writeAsStringSync(jsonEncode({
      'v': 1,
      'release': releaseToJson(release),
      'dir': dir.path,
      'applying': '2026-11-29T20:00:00.000Z',
    }));
    SharedPreferences.setMockInitialValues({
      kUpdatePendingKey: jsonEncode({'version': '3.0.1', 'from': '3.0.0', 'log': log, 'atQuit': true}),
    });
    final prefs = await SharedPreferences.getInstance();
    final bg = BackgroundUpdater(
      root: () async => root,
      makeUpdater: (r) => AppUpdater(tempRoot: r, platform: UpdatePlatform.windows),
      running: () async => (version: '3.0.0', build: null),
      bytesPerSecond: null,
      retryWaits: const [],
    );
    addTearDown(bg.dispose);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      appVersionProvider.overrideWith((ref) async => '3.0.0'),
      appBuildNumberProvider.overrideWith((ref) async => null),
      backgroundUpdaterProvider.overrideWithValue(bg),
    ]);
    addTearDown(container.dispose);

    // The status bar watches the background update from the first frame.
    container.read(backgroundUpdateProvider);
    for (var i = 0; i < 200 && dir.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(dir.existsSync(), isFalse, reason: 'the folder of the failed release is cleared away');

    final last = await container.read(lastUpdateProvider.future);
    expect(last, isA<LastUpdateNotInstalled>());
    expect((last as LastUpdateNotInstalled).log, contains('The disk is full'));
    expect(last.atQuit, isTrue);
  });
}
