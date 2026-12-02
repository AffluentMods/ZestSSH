// What a security key's failure is said as, in the person's language, with
// its code where it has one (docs/ERROR-CODES.md).
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/fido/fido_signer.dart';

/// The words for [failure], with its code where it has one ([fidoFailureCode]).
String fidoFailureText(AppLocalizations l10n, FidoFailure failure) {
  final text = switch (failure.kind) {
    FidoFailureKind.cancelled => l10n.fidoFailTimedOut,
    FidoFailureKind.noWay => l10n.fidoFailNoWay,
    FidoFailureKind.nfcOff => l10n.fidoFailNfcOff,
    FidoFailureKind.keyLeft => l10n.fidoFailKeyLeft,
    FidoFailureKind.notASecurityKey => l10n.fidoFailNotKey,
    FidoFailureKind.wrongKey => l10n.fidoFailWrongKey,
    FidoFailureKind.pinNotSet => l10n.fidoFailPinNotSet,
    FidoFailureKind.pinBlocked => l10n.fidoFailPinBlocked,
    FidoFailureKind.pinLocked => l10n.fidoFailPinLocked,
    FidoFailureKind.timedOut => l10n.fidoFailTimedOut,
    FidoFailureKind.cannotMakeKind => l10n.fidoFailCannotMake,
    FidoFailureKind.keyFull => l10n.fidoFailKeyFull,
    FidoFailureKind.denied => l10n.fidoFailDenied,
    FidoFailureKind.refused => l10n.fidoFailRefused,
    FidoFailureKind.misbehaved => l10n.fidoFailMisbehaved,
  };
  final code = fidoFailureCode(failure.kind);
  return code == null ? text : ErrorCodes.withCode(text, code);
}

/// The app's code for a security key's failure of [kind], where it has one (a script's sign-in
/// that ended so says it too: saved_host_connector.dart).
ErrorCode? fidoFailureCode(FidoFailureKind kind) => switch (kind) {
      FidoFailureKind.noWay => ErrorCodes.fidoNoWay,
      FidoFailureKind.keyLeft => ErrorCodes.fidoKeyLeft,
      FidoFailureKind.wrongKey => ErrorCodes.fidoWrongKey,
      FidoFailureKind.pinBlocked => ErrorCodes.fidoPinBlocked,
      FidoFailureKind.misbehaved => ErrorCodes.fidoAnswerNotTrusted,
      _ => null,
    };

/// The words for a sign-in that ended because the security key did not
/// sign: [fidoFailureText], and that nothing else was tried in its place.
String fidoSignInEndedText(AppLocalizations l10n, FidoFailure failure) =>
    l10n.fidoSignInEnded(fidoFailureText(l10n, failure));
