// What a connection that failed at its proxy says (5.0): in the person's
// words, with a code of its own (ZS-1013 to ZS-1020), naming the proxy by its
// address and never its sign-in; through connectionFailureText as well, also
// when a proxy command ended the SSH connection's stream.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart' show SSHSocketError;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/terminal_providers.dart' show connectionFailureText;
import 'package:zestssh/services/proxy_dialer.dart';
import 'package:zestssh/services/proxy_failure_text.dart';
import 'package:zestssh/utils/report_scrub.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  test('each kind says what happened, with its code', () {
    String said(ProxyFailure f) => proxyFailureText(en, f);
    const at = (proxyHost: 'proxy.corp.example', proxyPort: 3128);
    expect(said(ProxyFailure(ProxyFailureKind.unreachable, proxyHost: at.proxyHost, proxyPort: at.proxyPort)),
        allOf(contains('proxy.corp.example:3128'), endsWith('(ZS-1013)')));
    expect(said(const ProxyFailure(ProxyFailureKind.noAnswer, proxyHost: 'p', proxyPort: 1)), endsWith('(ZS-1014)'));
    expect(said(const ProxyFailure(ProxyFailureKind.notAProxy, proxyHost: 'p', proxyPort: 1, http: true)),
        allOf(contains('HTTP'), endsWith('(ZS-1015)')));
    expect(said(const ProxyFailure(ProxyFailureKind.signInNeeded, proxyHost: 'p', proxyPort: 1)), endsWith('(ZS-1016)'));
    expect(said(const ProxyFailure(ProxyFailureKind.signInNeeded, proxyHost: 'p', proxyPort: 1, signInHeldBack: true)),
        allOf(contains('unencrypted'), endsWith('(ZS-1016)')));
    expect(said(const ProxyFailure(ProxyFailureKind.signInKindUnknown, proxyHost: 'p', proxyPort: 1, detail: 'NTLM')),
        allOf(contains('NTLM'), endsWith('(ZS-1016)')));
    expect(said(const ProxyFailure(ProxyFailureKind.signInRefused, proxyHost: 'p', proxyPort: 1)), endsWith('(ZS-1017)'));
    expect(
        said(const ProxyFailure(ProxyFailureKind.refused,
            proxyHost: 'p', proxyPort: 1, http: true, httpStatus: 403, detail: 'Forbidden')),
        allOf(contains('403 Forbidden'), endsWith('(ZS-1018)')));
    expect(said(const ProxyFailure(ProxyFailureKind.refused, proxyHost: 'p', proxyPort: 1, socksReply: 5)),
        allOf(contains('refused the connection'), endsWith('(ZS-1018)')));
    expect(said(const ProxyFailure(ProxyFailureKind.commandDidNotStart, detail: 'notFound', program: 'corkscrew')),
        allOf(contains('corkscrew'), endsWith('(ZS-1019)')));
    expect(said(const ProxyFailure(ProxyFailureKind.commandEnded, exitCode: 255)),
        allOf(contains('255'), endsWith('(ZS-1019)')));
    expect(said(const ProxyFailure(ProxyFailureKind.commandNotHere)), endsWith('(ZS-1020)'));
    expect(said(const ProxyFailure(ProxyFailureKind.unreachable, proxyHost: '2001:db8::1', proxyPort: 1080)),
        contains('[2001:db8::1]:1080'));
  });

  test('a failed connection says it so, also where a proxy command ended its stream', () {
    const f = ProxyFailure(ProxyFailureKind.commandEnded, exitCode: 1);
    expect(connectionFailureText(f), contains('ZS-1019'));
    expect(connectionFailureText(SSHSocketError(f)), contains('ZS-1019'));
  });

  test('Copy details names the proxy as it names a host: masked once the app knows it', () {
    addTearDown(ReportScrub.clearFolders);
    final text = proxyFailureText(
        en, const ProxyFailure(ProxyFailureKind.signInRefused, proxyHost: 'proxy.corp.example', proxyPort: 3128));
    ReportScrub.registerHosts(['proxy.corp.example']);
    final scrubbed = ReportScrub.scrub(text);
    expect(scrubbed, isNot(contains('proxy.corp.example')));
    expect(scrubbed, contains('ZS-1017'));
  });
}
