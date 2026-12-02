import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/memory_store_backend.dart';

/// "Reset all settings" on a device that syncs is not undone by the next pull. (It removed the
/// settings: one this device holds no value for takes the one the store holds, so the next push of
/// another device that still had, say, the OSC 52 clipboard on or the question before a new host key
/// off put it back here, with nothing said; and the reset never reached the other devices.)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const key = [5, 5, 5];

  test('after a reset, a pull of what another device still holds keeps the defaults here, and they go to the store',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'osc52_clipboard': true,
      'ask_before_trusting_keys': false,
      'terminal_theme': 'dracula',
      'shortcut_overrides': '{"copy":{"key":"c","ctrl":true}}',
    });
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final service = memoryDataService(db, const FlutterSecureStorage(), settings);

    // In sync with the store, which another device's push holds as it was.
    final stillAsItWas = await service.gatherAll();
    final base = SyncDataService.itemHashes(stillAsItWas, key);

    await settings.resetAllToDefaults();
    final result = await service.restoreAll(stillAsItWas, merge: SyncMergeBase(key: key, base: base));
    expect(result.success, isTrue);
    expect(settings.osc52Clipboard, isFalse, reason: 'the clipboard switch is not turned back on');
    expect(settings.askBeforeTrustingNewKeys, isTrue, reason: 'nor the question before a new key off');
    expect(settings.terminalThemeId, 'zest_night');
    expect(prefs.getString('shortcut_overrides'), '{}');
    expect(result.keptHere, 4, reason: 'each goes to the store with the next push');
    expect((await service.gatherAll())['settings'], containsPair('osc52_clipboard', false));
  });
}
