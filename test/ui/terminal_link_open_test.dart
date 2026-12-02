import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/widgets/terminal_link_open.dart';

/// One way every terminal opens a link it shows (a session's, a tmux pane's,
/// a window of its own): allowed schemes only, after a question that names
/// the host the link goes to and shows the address as it is, hidden
/// characters shown.
void main() {
  late List<Uri> launched;
  late BuildContext context;

  Future<void> pump(WidgetTester tester) async {
    launched = [];
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Builder(builder: (c) {
          context = c;
          return const Scaffold(body: SizedBox.expand());
        }),
      ),
    ));
  }

  Future<void> open(WidgetTester tester, String url) async {
    openTerminalLink(context, url, launch: (uri) async {
      launched.add(uri);
      return true;
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  final l10n = lookupAppLocalizations(const Locale('en'));

  testWidgets('a web address opens after Open, and not after Cancel', (tester) async {
    await pump(tester);
    const url = 'https://example.com/docs?a=1';
    await open(tester, url);
    expect(find.textContaining(url), findsOneWidget);
    expect(launched, isEmpty, reason: 'nothing opens before the question is answered');
    await tester.tap(find.text(l10n.desktopTerminalAreaOpen));
    await tester.pump(const Duration(milliseconds: 300));
    expect(launched, [Uri.parse(url)]);

    await open(tester, url);
    await tester.tap(find.text(l10n.cancel));
    await tester.pump(const Duration(milliseconds: 300));
    expect(launched, hasLength(1));
  });

  testWidgets('a scheme that could run code or reach files opens nothing and asks nothing', (tester) async {
    await pump(tester);
    for (final url in ['javascript:alert(1)', 'file:///etc/passwd', 'data:text/html,x', 'vbscript:x']) {
      await open(tester, url);
      expect(find.text(l10n.desktopTerminalAreaOpenUrlTitle), findsNothing, reason: url);
    }
    expect(launched, isEmpty);
  });

  /// The question's text: the one that holds [url].
  String bodyWith(WidgetTester tester, String url) =>
      tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').firstWhere((t) => t.contains(url));

  testWidgets('an address that reads as one site and opens another: the question names the one that opens',
      (tester) async {
    await pump(tester);
    const url = 'https://accounts.example.com@203.0.113.7/login';
    await open(tester, url);
    final body = bodyWith(tester, url);
    expect(body, contains('It goes to: 203.0.113.7'));
    expect(
        body,
        contains('the part before the @ sign (accounts.example.com) is a sign-in name, not the site. '
            'The site is 203.0.113.7.'));
    // Where it goes is said before the address, which can be long.
    expect(body.indexOf('It goes to: 203.0.113.7'), lessThan(body.indexOf(url)));
    await tester.tap(find.text(l10n.desktopTerminalAreaOpen));
    await tester.pump(const Duration(milliseconds: 300));
    expect(launched, [Uri.parse(url)]);
  });

  testWidgets('a name with a letter that looks like another: the question gives the name in plain letters',
      (tester) async {
    await pump(tester);
    // The first letter is Cyrillic.
    const url = 'https://\u{0430}ccounts.example.com/';
    await open(tester, url);
    final body = bodyWith(tester, url);
    expect(body, contains('It goes to: xn--ccounts-1fg.example.com'));
    expect(body, contains('as written (\u{0430}ccounts.example.com) it has letters that are not plain Latin letters'));
    expect(body, contains('What opens is xn--ccounts-1fg.example.com.'));
  });

  testWidgets('a plain address: where it goes, and no warning', (tester) async {
    await pump(tester);
    const url = 'https://example.com:8443/docs?a=1';
    await open(tester, url);
    final body = bodyWith(tester, url);
    expect(body, contains('It goes to: example.com:8443'));
    expect(body, isNot(contains('Check the')));
  });

  test('where an address goes', () {
    TerminalLinkTarget of(String url) => TerminalLinkTarget.of(url)!;
    // A user before the host of ssh, sftp and ftp is how such an address is
    // written: named as the host it is, with no warning.
    final ssh = of('ssh://alex@192.168.10.5:2222');
    expect((ssh.host, ssh.userPart, ssh.writtenName, ssh.misleading), ('192.168.10.5:2222', null, null, false));
    expect(of('sftp://deploy@files.example.com/srv').misleading, isFalse);
    // A web address: the name before the @, without what follows a colon.
    final web = of('http://demo:hunter2@192.168.20.9/');
    expect((web.host, web.userPart), ('192.168.20.9', 'demo'));
    // A name made to read as a site and a path.
    expect(of('https://good.example%2Flogin@203.0.113.7/').userPart, 'good.example/login');
    expect(of('https://good.example%2Flogin@203.0.113.7/').host, '203.0.113.7');
    // Upper case, an IPv6 address, a trailing dot.
    expect(of('https://EXAMPLE.com/').host, 'example.com');
    expect(of('https://[2001:db8::1]:8443/x').host, '[2001:db8::1]:8443');
    expect(of('https://[2001:db8::1]/x').host, '[2001:db8::1]');
    expect(of('https://example.com./').host, 'example.com.');
    // Names in other letters, each label on its own.
    expect(of('https://b\u{00fc}cher.example/').host, 'xn--bcher-kva.example');
    expect(of('https://b\u{00fc}cher.example/').writtenName, 'b\u{00fc}cher.example');
    expect(of('https://\u{043f}\u{0440}\u{0438}\u{043c}\u{0435}\u{0440}.\u{65e5}\u{672c}\u{8a9e}/').host, 'xn--e1afmkfd.xn--wgv71a119e');
    expect(of('https://xn--bcher-kva.example/').writtenName, isNull);
    // A direction override in the name is a letter outside the plain ones.
    final override = of('https://example.com\u{202e}/');
    expect(override.host, startsWith('example.xn--com-'));
    expect(override.writtenName, 'example.com${String.fromCharCode(0x5C)}u202e');
    // A long name before the @ is cut: the host is said on its own anyway.
    expect(of('https://${'a' * 500}@203.0.113.7/').userPart!.length, 81);
  });

  test('Punycode, against the names other programs give', () {
    for (final (name, coded) in const [
      ('\u{0430}ccounts', 'ccounts-1fg'),
      ('b\u{00fc}cher', 'bcher-kva'),
      ('m\u{00fc}nchen', 'mnchen-3ya'),
      ('\u{ff45}xample', 'xample-hy68a'),
      ('\u{043f}\u{0440}\u{0438}\u{043c}\u{0435}\u{0440}', 'e1afmkfd'),
      ('\u{65e5}\u{672c}\u{8a9e}', 'wgv71a119e'),
      ('a-\u{00e4}', 'a--wia'),
    ]) {
      expect(TerminalLinkTarget.punycode(name), coded, reason: name);
    }
  });

  test('an address with no host is no link: where it goes could not be said', () {
    for (final url in ['https:example.com', 'https:///login', 'http://', 'ssh:alex', 'https://a@b@c.example/']) {
      expect(terminalLinkOpens(url), isFalse, reason: url);
      expect(TerminalLinkTarget.of(url), isNull, reason: url);
    }
    for (final url in [
      'https://example.com',
      'http://192.168.10.5:8080/x',
      'ssh://alex@192.168.10.5',
      'ftp://files.example.com/a',
    ]) {
      expect(terminalLinkOpens(url), isTrue, reason: url);
    }
  });

  test('the tip beside the pointer leads with the host where the address reads as another', () {
    expect(terminalLinkShown('https://example.com/docs'), 'https://example.com/docs');
    expect(terminalLinkShown('ssh://alex@192.168.10.5'), 'ssh://alex@192.168.10.5');
    expect(terminalLinkShown('https://accounts.example.com@203.0.113.7/login'),
        '203.0.113.7\nhttps://accounts.example.com@203.0.113.7/login');
    expect(terminalLinkShown('https://\u{0430}ccounts.example.com/'),
        'xn--ccounts-1fg.example.com\nhttps://\u{0430}ccounts.example.com/');
  });

  test('the question says the same in every language: the host, and both warnings', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final words = lookupAppLocalizations(locale);
      final userPart = terminalLinkQuestion(words, 'https://accounts.example.com@203.0.113.7/login');
      // The host: where it goes, in the warning, and in the address.
      expect('203.0.113.7'.allMatches(userPart), hasLength(3), reason: '$locale: $userPart');
      // The name before the @: in the warning and in the address.
      expect('accounts.example.com'.allMatches(userPart), hasLength(2), reason: '$locale');
      final letters = terminalLinkQuestion(words, 'https://\u{0430}ccounts.example.com/');
      expect('xn--ccounts-1fg.example.com'.allMatches(letters), hasLength(2), reason: '$locale: $letters');
      expect('\u{0430}ccounts.example.com'.allMatches(letters), hasLength(2), reason: '$locale');
      expect(RegExp('[\u{2013}\u{2014}]').hasMatch(userPart + letters), isFalse, reason: '$locale');
    }
  });

  testWidgets('a link that could not be opened is said, with the reason behind Copy details where there is one',
      (tester) async {
    await pump(tester);
    Future<void> openWith(Future<bool> Function(Uri uri) launch) async {
      openTerminalLink(context, 'https://example.com/', launch: launch);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text(l10n.desktopTerminalAreaOpen));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
    }

    final container = ProviderScope.containerOf(context);
    await openWith((uri) async => false);
    expect(container.read(notificationCenterProvider).history.single.title, 'Could not open https://example.com/');
    await openWith((uri) async => throw StateError('no program opens this'));
    final history = container.read(notificationCenterProvider).history;
    expect(history, hasLength(2));
    final failed = history.firstWhere((n) => n.title == l10n.terminalOpenUrlFailed);
    expect(failed.details, contains('no program opens this'));
    await tester.pump(const Duration(seconds: 30));
  });

  testWidgets('a direction override in the address is shown, not obeyed', (tester) async {
    await pump(tester);
    await open(tester, 'https://example.com/\u{202E}gpj.exe');
    // Shown by its number: a backslash, u, 202e.
    expect(find.textContaining('https://example.com/${String.fromCharCode(0x5C)}u202egpj.exe'), findsOneWidget);
  });
}
