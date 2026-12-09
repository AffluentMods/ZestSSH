// What a device key's failure is said as, in the person's language (5.3).
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';

/// The words for [failure].
String deviceKeyFailureText(AppLocalizations l10n, DeviceKeyFailure failure) => switch (failure.kind) {
      DeviceKeyFailureKind.cancelled => l10n.deviceKeyFailCancelled,
      DeviceKeyFailureKind.unavailable => l10n.deviceKeyFailUnavailable,
      DeviceKeyFailureKind.keyGone => l10n.deviceKeyFailKeyGone,
      DeviceKeyFailureKind.lockedOut => l10n.deviceKeyFailLockedOut,
      DeviceKeyFailureKind.notEnrolled => l10n.deviceKeyFailNotEnrolled,
      DeviceKeyFailureKind.failed => l10n.deviceKeyFailFailed,
    };

/// The words for a sign-in that ended because the device key did not sign:
/// [deviceKeyFailureText], and that nothing else was tried in its place (the
/// sentence a security key's ended sign-in says too).
String deviceKeySignInEndedText(AppLocalizations l10n, DeviceKeyFailure failure) =>
    l10n.fidoSignInEnded(deviceKeyFailureText(l10n, failure));
