import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/dev_run_script.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';

/// The developer's command (5.0, step 2: a debug build started with ZEST_RUN_SCRIPT): the file is
/// read and run as a run started from the app is, its plan asked first, and what came of it and
/// its record printed. Nothing of it in a release build: there the file is a constant empty name.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late Directory dir;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues(const {});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    dir = Directory.systemTemp.createTempSync('zest_dev_script');
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('no file named in this build (no ZEST_RUN_SCRIPT): nothing to run', () {
    expect(kScriptFileToRun, isEmpty);
    expect(kScriptAskEvery, isFalse);
  });

  test('the file is run as a run from the app is: its plan asked first (no screen to ask on: Cancel), and its '
      'record printed', () async {
    final file = File('${dir.path}/hello.js')..writeAsStringSync("zest.log('hello');\n'done'");
    final lines = <String>[];
    final out = await runScriptFile(container.read, file, () => null, log: lines.add);
    expect(out!.record.endedAs, 'cancelled', reason: 'nobody saw its plan, so it did not run');
    expect(lines.first, 'ZEST_RUN_SCRIPT: running ${file.path}');
    expect(lines, contains('ZEST_RUN_SCRIPT: ended as cancelled'));
    final record = jsonDecode(lines.last) as Map<String, Object?>;
    expect(record['ended_as'], 'cancelled');
    expect(record['plan'], containsPair('answer', 'no'));
  });

  test('a file that cannot be read is said so, by its kind', () async {
    final lines = <String>[];
    final out = await runScriptFile(container.read, File('${dir.path}/missing.js'), () => null, log: lines.add);
    expect(out, isNull);
    expect(lines.single, startsWith('ZEST_RUN_SCRIPT: ${dir.path}'));
    expect(lines.single, contains('could not be read'));
  });
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
