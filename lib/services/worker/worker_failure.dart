import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/services/ssh_auth_prompts.dart' show SignInTimedOut, SshPromptCancelled;

/// What a connection worker's connect failed with, as it crosses to the main isolate
/// ([WorkerError.failure]): its kind and its fields, in primitives and lists only, so the main
/// isolate rebuilds the same error and says it, offers Compatibility mode for it and decides on
/// connecting again by it exactly as for the same failure of a connection on the main isolate.
/// It crossed as its text, and every error was "a connection error" there: a key exchange with
/// nothing in common offered no Compatibility mode, a refused sign-in had no ways tried, and
/// nothing was known of what could not help on the next try.
///
/// Only the SSH core's errors whose fields say something, the sign-in's own time-out and a
/// cancel at a banner's link are carried; anything else is null, and the main isolate has its
/// text as before. What the host key and the server's questions end with is decided on the main
/// isolate and never crosses at all (WorkerSshService).
List<Object?>? encodeWorkerFailure(Object error) => switch (error) {
      SignInTimedOut(:final duration) => ['signInTimedOut', duration?.inMicroseconds],
      SshPromptCancelled() => const ['promptCancelled'],
      SSHHostkeyError(:final message, :final fault, :final duringRekey, :final bits, :final shortestTaken) => [
          'hostkey',
          message,
          fault?.name,
          duringRekey,
          bits,
          shortestTaken,
        ],
      SSHHandshakeError(
        :final message,
        :final strictOrderBroken,
        :final offered,
        :final otherSideOffered,
        :final kexUnanswered
      ) =>
        ['handshake', message, strictOrderBroken, offered, otherSideOffered, kexUnanswered],
      SSHKexGroupError(:final message, :final bits, :final shortestTaken) => ['kexGroup', message, bits, shortestTaken],
      SSHPacketError(:final message, :final damaged) => ['packet', message, damaged],
      SSHAuthFailError(
        :final message,
        :final methodsTried,
        :final serverTakes,
        :final keysPassedOver,
        :final serverSignatureAlgorithms
      ) =>
        ['authFail', message, methodsTried, serverTakes, keysPassedOver, serverSignatureAlgorithms],
      SSHAuthAbortError(:final message, :final reason) => [
          'authAbort',
          message,
          if (reason != null) encodeWorkerFailure(reason) ?? ['text', '$reason'],
        ],
      SSHDisconnectError(:final reasonCode, :final description, :final authentic) => [
          'disconnect',
          reasonCode,
          description,
          authentic,
        ],
      SSHSocketError(:final error) => ['socket', '$error'],
      _ => null,
    };

/// The error [encodeWorkerFailure] carried, rebuilt; null for none, or for a kind this side does
/// not know.
Object? decodeWorkerFailure(List<Object?>? w) {
  if (w == null || w.isEmpty) return null;
  List<String>? names(Object? list) => (list as List<Object?>?)?.cast<String>().toList();
  switch (w[0]) {
    case 'signInTimedOut':
      final us = w[1] as int?;
      return SignInTimedOut(us == null ? Duration.zero : Duration(microseconds: us));
    case 'promptCancelled':
      return const SshPromptCancelled();
    case 'hostkey':
      final fault = w[2] as String?;
      return SSHHostkeyError(
        w[1] as String,
        fault: fault == null ? null : SSHHostkeyFault.values.where((f) => f.name == fault).firstOrNull,
        duringRekey: w[3] as bool,
        bits: w[4] as int?,
        shortestTaken: w[5] as int?,
      );
    case 'handshake':
      return SSHHandshakeError(
        w[1] as String,
        strictOrderBroken: w[2] as bool,
        offered: names(w[3]),
        otherSideOffered: names(w[4]),
        kexUnanswered: w[5] as bool,
      );
    case 'kexGroup':
      return SSHKexGroupError(w[1] as String, bits: w[2] as int, shortestTaken: w[3] as int);
    case 'packet':
      return SSHPacketError(w[1] as String, damaged: w[2] as bool);
    case 'authFail':
      return SSHAuthFailError(
        w[1] as String,
        methodsTried: names(w[2]) ?? const [],
        serverTakes: names(w[3]),
        keysPassedOver: names(w[4]) ?? const [],
        serverSignatureAlgorithms: names(w[5]),
      );
    case 'authAbort':
      final reason = w.length > 2 ? decodeWorkerFailure(w[2] as List<Object?>?) : null;
      return SSHAuthAbortError(w[1] as String, reason is SSHError ? reason : null);
    case 'disconnect':
      return SSHDisconnectError(w[1] as int, w[2] as String, authentic: w[3] as bool);
    case 'socket':
      return SSHSocketError(WorkerCarriedError(w[1] as String));
    case 'text':
      return WorkerCarriedError(w[1] as String);
    default:
      return null;
  }
}

/// An error of a worker's connection that crossed as its text only (the cause of an
/// [SSHAuthAbortError] or [SSHSocketError] that is not itself carried): said as it was said
/// there.
class WorkerCarriedError implements SSHError, Exception {
  WorkerCarriedError(this.text);
  final String text;

  @override
  String toString() => text;
}
