import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_settings.dart' show kAiSecretNames;
import 'package:zestssh/features/ai/ai_profiles.dart' show kAiOwnSlotPrefix, kAiProfileActiveKey, kAiProfilesKey;
import 'package:zestssh/features/command_window/command_window.dart' show CommandWindowHistoryNotifier;
import 'package:zestssh/features/mcp/mcp_tokens.dart' show kMcpLegacyTokenKey, kMcpTokensKey;
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/services/identity_secret_store.dart';

/// Settings > Data > Clear all data, once "DELETE" was typed: this device's
/// data, and only this device's.
///
/// With sync set up here, [turnSyncOff] turns it off on this device first
/// (disconnectSyncOnThisDevice): what is cleared would otherwise come back at
/// the next sync from the person's other devices, and the deletes went nowhere
/// else either (found in a data review). Sending them as deletes
/// would clear every device of the account; this keeps everything on the
/// others and in the synced data, and the dialog says so. Turned off first, so
/// no sync starts on what is being cleared and sends an empty copy up.
///
/// Then every team's copy on this device ([forgetOrchards]; the teams stay in
/// their Crates), and your Tree's hosts, keys with what the system's secure
/// storage holds of them (private keys, passwords, passphrases, certificates:
/// they stayed there, though the dialog says they are deleted for good),
/// snippets and known hosts; and the scripts (5.0) with the records of their runs (which hold what was
/// typed, the questions and their answers), the drafts AI apps proposed, the button bars (5.0) and the
/// activity log (a security review: they stayed). Deleted here only, with no tombstone: sync is
/// off on this device by then. And the keys pasted for the in-app AI (5.0), which only this device's
/// keychain holds; the AI apps' tokens (an app would otherwise go on reaching ZestSSH, and one let
/// use all hosts would reach every host added afterwards) and the automation history, which holds
/// every command an AI app ran; and what was sent from the command window (5.0), which can hold
/// what was typed at a prompt ([preferences], the store the app reads its settings through).
/// [forgetAiApps] has the running app forget those tokens and the hosts chosen for each AI app
/// and for the in-app AI ([McpTokensNotifier.removeAll]).
Future<void> clearAllDataOnThisDevice({
  required AppDatabase tree,
  required FlutterSecureStorage secureStorage,
  required SharedPreferences preferences,
  required Future<void> Function() forgetOrchards,
  Future<void> Function()? turnSyncOff,
  Future<void> Function()? forgetAiApps,
}) async {
  if (turnSyncOff != null) await turnSyncOff();
  await forgetOrchards();
  final secrets = SecureStorageIdentitySecrets(secureStorage, sealedBy: tree);
  for (final identity in await tree.identitiesDao.getAll()) {
    await secrets.deleteAll(identity.id);
    // A key in this device's secure chip (5.3) is erased from the chip.
    if (identity.authMethod == 'deviceKey') await eraseDeviceKey(identity.id);
  }
  await tree.connectionsDao.deleteAll();
  await tree.identitiesDao.deleteAll();
  await tree.snippetsDao.deleteAll();
  await tree.knownHostsDao.deleteAll();
  await tree.delete(tree.scriptRecords).go();
  await tree.delete(tree.scripts).go();
  await tree.delete(tree.scriptDrafts).go();
  // The button bars (5.0): a text a button types can hold anything.
  await tree.delete(tree.buttonBars).go();
  // The highlight sets (5.0).
  await tree.delete(tree.highlightSets).go();
  // The trusted host certificate authorities (5.0).
  await tree.delete(tree.hostCas).go();
  await tree.activityLogDao.deleteAll();
  await tree.automationHistoryDao.deleteAll();
  for (final name in kAiSecretNames) {
    await secureStorage.delete(key: name);
  }
  // Each AI profile's own keys (5.2), whatever profiles were made, and the list of them (names the
  // person typed).
  for (final name in (await secureStorage.readAll()).keys.where((n) => n.startsWith(kAiOwnSlotPrefix)).toList()) {
    await secureStorage.delete(key: name);
  }
  await preferences.remove(kAiProfilesKey);
  await preferences.remove(kAiProfileActiveKey);
  await secureStorage.delete(key: kMcpTokensKey);
  await secureStorage.delete(key: kMcpLegacyTokenKey);
  if (forgetAiApps != null) await forgetAiApps();
  await preferences.remove(CommandWindowHistoryNotifier.kHistoryKey);
}
