import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

/// How long a secret copied to the clipboard stays there.
const kSecretClipboardLife = Duration(seconds: 45);

/// How long a team's invite code or its link stays there. It is pasted into
/// a chat or an email to the person invited, which takes longer than a paste
/// into a field of this device.
const kInviteClipboardLife = Duration(minutes: 3);

/// [said] ("Copied", "Code copied") with, on a line of its own, that the
/// clipboard clears by itself: what a screen says after [SecretClipboard.copy]
/// where its own words do not say so. [note] says when, where that is not
/// after [kSecretClipboardLife].
String clearsSoon(AppLocalizations l10n, String said, {String? note}) =>
    '$said\n${note ?? l10n.identityEditClipboardAutoClearNote}';

/// A secret copied to the clipboard (a private key, an API key, a recovery
/// key, two-step codes) is taken off it [kSecretClipboardLife]
/// later, whatever screen it was copied from, and when the app locks; only
/// where the clipboard still holds it, so what the person copied since stays.
///
/// Each screen kept its own timer and cancelled it when it closed (found 16
/// October 2026 in the client's security review): a secret copied, pasted and
/// the screen closed within 45 seconds, the usual way, stayed on the
/// clipboard for good, though the screen said it would be cleared; locking
/// cleared only the app's own clipboard history.
class SecretClipboard {
  SecretClipboard._();

  static Timer? _timer;
  static String? _held;

  /// Waits for the app to be in front again, where the clipboard could not be
  /// read as the secret was to be taken off it.
  static AppLifecycleListener? _back;

  static const _channel = MethodChannel('zestssh/secret_clipboard');

  /// Whether this system marks a copied secret as one ([_copyMarked]). Off in
  /// a test, where nothing answers the channel, unless the test says so.
  @visibleForTesting
  static bool marks = !Platform.isLinux && !Platform.environment.containsKey('FLUTTER_TEST');

  /// Copies [secret], to be taken off the clipboard after [life].
  static Future<void> copy(String secret, {Duration life = kSecretClipboardLife}) async {
    if (!await _copyMarked(secret, life)) await Clipboard.setData(ClipboardData(text: secret));
    _forget();
    _held = secret;
    _timer = Timer(life, () => unawaited(clear()));
  }

  /// Copies [secret] marked as one, where the system has such a mark: out of
  /// Windows' clipboard history and its cloud, hidden in Android's preview of
  /// what was copied, passed over by a Mac's clipboard managers, and on an
  /// iPhone taken off by the system itself after [life]. False where this
  /// system has none (Linux) or it did not go: it is then copied as any text.
  static Future<bool> _copyMarked(String secret, Duration life) async {
    if (!marks) return false;
    try {
      return await _channel.invokeMethod<bool>('copy', {'text': secret, 'seconds': life.inSeconds}) ?? false;
    } catch (_) {
      return false;
    }
  }

  static void _forget() {
    _timer?.cancel();
    _timer = null;
    _back?.dispose();
    _back = null;
    _held = null;
  }

  /// Takes the secret copied last off the clipboard now, where it is still
  /// what the clipboard holds.
  ///
  /// Android gives an app that is not in front no clipboard, and that is where
  /// this one is when the secret was pasted into another: it is then taken off
  /// as soon as the app is back. (It was given up as it could not be read, and
  /// the secret stayed though the app had said it would go; found in the 6.1
  /// security review.)
  static Future<void> clear() async {
    _timer?.cancel();
    _timer = null;
    final held = _held;
    if (held == null) return;
    final inFront = switch (WidgetsBinding.instance.lifecycleState) {
      null || AppLifecycleState.resumed => true,
      _ => false,
    };
    if (inFront) _forget();
    String? current;
    try {
      current = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      // A clipboard that cannot be read is left as it is.
    }
    // Copied anew meanwhile: that one has a time of its own.
    if (!inFront && (!identical(_held, held) || _timer != null)) return;
    if (current == null) {
      if (!inFront) _back ??= AppLifecycleListener(onResume: () => unawaited(clear()));
      return;
    }
    if (!inFront) _forget();
    if (current != held) return;
    try {
      await Clipboard.setData(const ClipboardData(text: ''));
    } catch (_) {}
  }

  /// Whether a secret copied is waiting to be taken off (tests).
  static bool get holding => _held != null;
}
