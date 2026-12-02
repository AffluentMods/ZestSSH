import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/proxy_dialer.dart';

/// The code a [ProxyFailure] is named by, the same in every language.
ErrorCode proxyFailureCode(ProxyFailure e) => switch (e.kind) {
      ProxyFailureKind.unreachable => ErrorCodes.proxyUnreachable,
      ProxyFailureKind.noAnswer => ErrorCodes.proxyNoAnswer,
      ProxyFailureKind.notAProxy => ErrorCodes.proxyNotAProxy,
      ProxyFailureKind.signInNeeded || ProxyFailureKind.signInKindUnknown => ErrorCodes.proxySignIn,
      ProxyFailureKind.signInRefused => ErrorCodes.proxySignInRefused,
      ProxyFailureKind.refused => ErrorCodes.proxyRefused,
      ProxyFailureKind.commandDidNotStart || ProxyFailureKind.commandEnded => ErrorCodes.proxyCommandFailed,
      ProxyFailureKind.commandNotHere => ErrorCodes.proxyCommandNotHere,
      ProxyFailureKind.unreadable => ErrorCodes.proxyUnreadable,
      ProxyFailureKind.clientCannotGoThrough => ErrorCodes.proxyNotForThisClient,
    };

/// The proxy as a message names it: its address and port.
String proxyShownAs(ProxyFailure e) {
  final host = e.proxyHost.contains(':') && !e.proxyHost.startsWith('[') ? '[${e.proxyHost}]' : e.proxyHost;
  return e.proxyPort > 0 ? '$host:${e.proxyPort}' : host;
}

/// What a connection that failed at its proxy with [e] says, in the person's
/// language, with its code. It never holds the proxy's sign-in, and names
/// the proxy by its address, which recording mode and Copy details mask as
/// they mask a host's.
String proxyFailureText(AppLocalizations l10n, ProxyFailure e) {
  final proxy = proxyShownAs(e);
  final kind = e.http ? 'HTTP' : 'SOCKS5';
  final said = switch (e.kind) {
    ProxyFailureKind.unreachable => l10n.proxyFailUnreachable(proxy),
    ProxyFailureKind.noAnswer => l10n.proxyFailNoAnswer(proxy),
    ProxyFailureKind.notAProxy => l10n.proxyFailNotAProxy(proxy, kind),
    ProxyFailureKind.signInNeeded =>
      e.signInHeldBack ? l10n.proxyFailSignInHeldBack(proxy) : l10n.proxyFailSignInNeeded(proxy),
    ProxyFailureKind.signInKindUnknown => l10n.proxyFailSignInKind(proxy, e.detail.isEmpty ? '?' : e.detail),
    ProxyFailureKind.signInRefused => l10n.proxyFailSignInRefused(proxy),
    ProxyFailureKind.refused when e.http => l10n.proxyFailRefusedHttp(
        proxy, [if (e.httpStatus != null) '${e.httpStatus}', if (e.detail.isNotEmpty) e.detail].join(' ')),
    ProxyFailureKind.refused => l10n.proxyFailRefusedSocks(proxy, socksReplyText(l10n, e.socksReply)),
    ProxyFailureKind.commandDidNotStart => switch (e.detail) {
        'notFound' => l10n.proxyCommandNotFound(e.program),
        'batch' => l10n.proxyCommandBatch(e.program),
        _ => l10n.proxyCommandNotStarted,
      },
    ProxyFailureKind.commandEnded => l10n.proxyFailCommandEnded('${e.exitCode ?? '?'}'),
    ProxyFailureKind.commandNotHere => l10n.proxyFailCommandNotHere,
    ProxyFailureKind.unreadable => l10n.proxyFailUnreadable,
    ProxyFailureKind.clientCannotGoThrough => l10n.proxyFailClientCannotGoThrough(e.detail),
  };
  return ErrorCodes.withCode(said, proxyFailureCode(e));
}

/// What is wrong with a proxy command as typed, in the person's language, or
/// null where nothing is ([ProxyCommandLine.problemOf]).
String? proxyCommandProblemText(AppLocalizations l10n, String command) => switch (ProxyCommandLine.problemOf(command)) {
      null => null,
      'shell' => l10n.proxyCommandInvalidShell,
      'token' => l10n.proxyCommandInvalidToken,
      _ => l10n.proxyCommandInvalidOther,
    };

/// Why a SOCKS5 proxy did not open the way, as RFC 1928 numbers its replies.
String socksReplyText(AppLocalizations l10n, int? reply) => switch (reply) {
      2 => l10n.proxySocksReplyRules,
      3 || 4 || 6 => l10n.proxySocksReplyUnreachable,
      5 => l10n.proxySocksReplyRefused,
      _ => l10n.proxySocksReplyOther('${reply ?? '?'}'),
    };
