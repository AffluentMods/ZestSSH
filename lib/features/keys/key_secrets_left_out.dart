import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/utils/error_report.dart';

/// The names of the keys in [leftOut], each once, as the screen shows them
/// ([KeySecretLeftOut.label]; the caller masks them while the screen is
/// recorded).
String keySecretsLeftOutNames(List<KeySecretLeftOut> leftOut) => {for (final s in leftOut) s.label}.join(', ');

/// What a report holds of [leftOut]: each secret's storage slot and length,
/// never the secret or the key's name.
String keySecretsLeftOutDetail(List<KeySecretLeftOut> leftOut) => [for (final s in leftOut) s.detail].join('\n');

/// What a backup that left the secrets of the keys [names] out says (in the
/// language of [l10n]), with its code.
String keySecretsNotBackedUpText(AppLocalizations l10n, String names) =>
    ErrorCodes.withCode(l10n.keySecretTooLongBackupBody(names), ErrorCodes.syncKeySecretTooLong);

/// Tells the person that the last sync left out the secrets in [leftOut],
/// longer than any restore takes (SyncDataService.keySecretsLeftOut): which
/// keys by [names] (as the screen may show them), that the secrets stay on
/// this device, and what to do; with Copy details. The app calls it once for
/// each change of the list (AutoSyncService.keySecretsNotSynced).
String tellKeySecretsNotSynced(NotificationCenter center, List<KeySecretLeftOut> leftOut, String names) {
  final body = ErrorCodes.withCode(gl10n.keySecretTooLongSyncBody(names), ErrorCodes.syncKeySecretTooLong);
  return center.warning(
    gl10n.keySecretTooLongSyncTitle,
    body: body,
    dismissAfter: const Duration(seconds: 14),
    // (The keys' names are on the screen, not in the report.)
    details: ErrorReport.build(
        what: ErrorCodes.withCode(gl10n.keySecretTooLongSyncTitle, ErrorCodes.syncKeySecretTooLong),
        where: 'Syncing', details: keySecretsLeftOutDetail(leftOut)),
  );
}

/// As [tellKeySecretsNotSynced], for an automatic backup that left them out.
String tellKeySecretsNotBackedUp(NotificationCenter center, List<KeySecretLeftOut> leftOut, String names) {
  final body = keySecretsNotBackedUpText(gl10n, names);
  return center.warning(
    gl10n.keySecretTooLongBackupTitle,
    body: body,
    dismissAfter: const Duration(seconds: 14),
    details: ErrorReport.build(
        what: ErrorCodes.withCode(gl10n.keySecretTooLongBackupTitle, ErrorCodes.syncKeySecretTooLong),
        where: 'Making an automatic backup', details: keySecretsLeftOutDetail(leftOut)),
  );
}
