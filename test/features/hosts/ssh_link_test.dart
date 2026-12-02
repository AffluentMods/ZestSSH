// ssh:// links (5.0): a host named on a wiki, in a ticket or on a web page,
// ssh://[user@]host[:port], opens Quick connect with it typed in, exactly as
// zestssh://connect?host=&user=&port= does, and nothing connects by itself.
// It is read into that form in one place (lib/features/hosts/ssh_link.dart,
// called from DeepLinkService's one reader) and checked as that link is: the
// user, the port, the host, an IPv6 address in brackets, the length. A
// password is dropped and never logged; a path, a query or a fragment is not
// used, and the person is told so.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/hosts/connect_link.dart';
import 'package:zestssh/features/hosts/ssh_link.dart';
import 'package:zestssh/services/deep_link_service.dart';
import 'package:zestssh/utils/logger.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// What the app's quick connect link reader makes of [link].
  ({bool isLink, String? text, bool partsIgnored}) read(String link) => quickConnectLinkOf(connectLinkOfSshLink(link)!);
  String? text(String link) => read(link).text;

  group('an ssh:// link', () {
    test('is one only where its scheme is ssh://, in any case', () {
      for (final link in ['ssh://web-01', 'SSH://web-01', 'Ssh://web-01']) {
        expect(isSshLink(link), isTrue, reason: link);
        expect(connectLinkOfSshLink(link)?.scheme, 'zestssh', reason: link);
      }
      for (final other in [
        'sftp://web-01',
        'sshx://web-01',
        'xssh://web-01',
        'ssh:web-01',
        'ssh:/web-01',
        ' ssh://web-01',
        'ssh',
        'zestssh://connect?host=web-01',
      ]) {
        expect(isSshLink(other), isFalse, reason: other);
        expect(connectLinkOfSshLink(other), isNull, reason: other);
      }
    });

    test("opens Quick connect with its host, user and port typed in, as the app's own link does", () {
      expect(text('ssh://web-01.example.com'), 'web-01.example.com');
      expect(text('ssh://deploy@web-01.example.com'), 'deploy@web-01.example.com');
      expect(text('ssh://deploy@web-01.example.com:2222'), 'deploy@web-01.example.com:2222');
      expect(text('SSH://deploy@192.0.2.10:22'), 'deploy@192.0.2.10:22', reason: 'a 22 given is kept, as the app link keeps it');
      expect(text('ssh://web-01.example.com/'), 'web-01.example.com', reason: 'a lone slash is nothing');
      expect(text('ssh://web-01.example.com:'), 'web-01.example.com', reason: 'an empty port is the default');
      expect(text('ssh://@web-01.example.com'), 'web-01.example.com', reason: 'an empty user is none');
      expect(text('ssh://dev%2Dops@web-01'), 'dev-ops@web-01', reason: 'a user written with escapes');
      expect(
        text('ssh://deploy@web-01.example.com:2222'),
        quickConnectLinkOf(Uri.parse('zestssh://connect?host=web-01.example.com&user=deploy&port=2222')).text,
      );
      final plain = read('ssh://deploy@web-01.example.com:2222');
      expect((plain.isLink, plain.partsIgnored), (true, false));
    });

    test('an IPv6 address: in brackets, with a port or not, or bare', () {
      expect(text('ssh://ops@[2001:db8::1]:2222'), 'ops@[2001:db8::1]:2222');
      expect(text('ssh://[2001:db8::1]'), '[2001:db8::1]');
      expect(text('ssh://2001:db8::1'), '[2001:db8::1]', reason: 'bare, as Quick connect reads it: port 22');
      for (final link in [
        'ssh://[2001:db8::1',
        'ssh://[web-01]',
        'ssh://[2001:db8::1]x',
        'ssh://[2001:db8::1]:x',
        'ssh://[2001:zz::1]',
        'ssh://[]',
      ]) {
        final r = read(link);
        expect((r.isLink, r.text), (true, null), reason: link);
      }
    });

    test('a password is never taken: dropped, and only the host, user and port are said to be used', () {
      const link = 'ssh://deploy:hunter2@web-01.example.com:2222';
      final converted = connectLinkOfSshLink(link)!;
      expect(converted.toString(), isNot(contains('hunter2')));
      expect(text(link), 'deploy@web-01.example.com:2222');
      expect(read(link).partsIgnored, isTrue);
      expect((text('ssh://deploy:@web-01'), read('ssh://deploy:@web-01').partsIgnored), ('deploy@web-01', true),
          reason: 'an empty one too');
    });

    test('a path, a query, a fragment or connection parameters: only the host, user and port are read, and it is said', () {
      for (final link in [
        'ssh://deploy@web-01.example.com:2222/srv/www',
        'ssh://deploy@web-01.example.com:2222?command=rm%20-rf',
        'ssh://deploy@web-01.example.com:2222#top',
        'ssh://deploy;fingerprint=ssh-ed25519-abc@web-01.example.com:2222',
        'ssh://deploy@web-01.example.com:2222//',
      ]) {
        final r = read(link);
        expect((r.text, r.partsIgnored), ('deploy@web-01.example.com:2222', true), reason: link);
        expect(connectLinkOfSshLink(link)!.queryParameters.keys.toSet(),
            {'host', 'user', 'port', sshLinkFromKey, sshLinkIgnoredKey},
            reason: link);
      }
      // A query never reaches the app's link as parts of its own.
      final smuggled = connectLinkOfSshLink('ssh://web-01?host=evil.example.com&port=23&id=h-web')!;
      expect(smuggled.queryParameters['host'], 'web-01');
      expect(smuggled.queryParameters['port'], isNull);
      expect(connectLinkOf(smuggled), isNull, reason: 'it names no saved host');
      // Nor does a user that holds what a query would.
      final user = connectLinkOfSshLink('ssh://a%26id=h-web@web-01')!;
      expect((user.queryParameters['user'], user.queryParameters['id']), ('a&id=h-web', null));
    });

    test("a user that would read as more than a user, or other than it is, names no host, as the app's link", () {
      for (final link in [
        'ssh://ops%40root@web-01',
        'ssh://ops@root@web-01',
        'ssh://o%E2%80%8Bps@web-01',
        'ssh://o%E2%80%AEps@web-01',
        'ssh://o%C2%85ps@web-01',
        'ssh://o%0Aps@web-01',
        'ssh://o%00ps@web-01',
        'ssh://o%20ps@web-01',
        'ssh://${'o' * 65}@web-01',
        'ssh://o%FFps@web-01',
        'ssh://o%G1ps@web-01',
      ]) {
        final r = read(link);
        expect((r.isLink, r.text, r.partsIgnored), (true, null, false), reason: link);
      }
      expect(text('ssh://${'o' * 64}@web-01'), '${'o' * 64}@web-01', reason: 'as long a user as may be');
    });

    test('a port that is no number from 1 to 65535 names no host', () {
      for (final link in [
        'ssh://web-01:0',
        'ssh://web-01:65536',
        'ssh://web-01:70000',
        'ssh://web-01:123456',
        'ssh://web-01:ssh',
        'ssh://web-01:+22',
        'ssh://web-01:-22',
        'ssh://web-01:22x',
      ]) {
        final r = read(link);
        expect((r.isLink, r.text), (true, null), reason: link);
      }
      expect(text('ssh://web-01:65535'), 'web-01:65535');
      expect(text('ssh://web-01:1'), 'web-01:1');
    });

    test('a host that is no name or address, or none, names no host, and it is said (not left to the rest)', () {
      for (final link in [
        'ssh://',
        'ssh://deploy@',
        'ssh://:22',
        'ssh:///etc/passwd',
        'ssh://web%2001',
        'ssh://web-01%0A.example.com',
        'ssh://web-01%E2%80%AE.example.com',
        'ssh://web-01%FF',
        'ssh://${'a' * 254}',
      ]) {
        final r = read(link);
        expect((r.isLink, r.text), (true, null), reason: link);
      }
    });

    test('one longer than any other link may be names no host', () {
      final long = 'ssh://web-01.example.com/${'a' * sshLinkMaxChars}';
      expect(connectLinkOfSshLink(long)!.queryParameters['host'], isNull);
      expect((read(long).isLink, read(long).text), (true, null));
      expect(read('ssh://web-01.example.com/${'a' * 2000}').text, 'web-01.example.com', reason: 'one within the cap');
    });
  });

  group('as the app is handed one', () {
    const channel = MethodChannel('com.affluentlabs.zestssh/deeplink');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    setUp(DeepLinkService.debugForgetInitialLink);
    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      DeepLinkService.debugForgetInitialLink();
    });

    test('from the command line: picked out as a zestssh:// link is, the scheme in any case', () {
      for (final arg in ['ssh://web-01', 'SSH://deploy@web-01:2222', 'zestssh://connect?id=a', 'ZestSSH://settings']) {
        expect(DeepLinkService.isLinkArgument(arg), isTrue, reason: arg);
      }
      for (final arg in ['sftp://web-01', 'ssh:web-01', 'sshx://web-01', 'web-01', 'admin', '--ssh://web-01']) {
        expect(DeepLinkService.isLinkArgument(arg), isFalse, reason: arg);
      }
      // lib/main.dart picks it so, and hands it over as it came.
      final main = File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');
      expect(main, contains('if (DeepLinkService.isLinkArgument(arg)) {\n        _launchDeepLink = arg;'));
      expect(main, contains('DeepLinkService.injectLinkText(_launchDeepLink!);'));
    });

    test("read into the app's own quick connect link before anything sees it, and never logged", () {
      AppLogger.init();
      AppLogger.forget();
      DeepLinkService.injectLinkText('ssh://deploy:hunter2@web-01.example.com:2222/srv?x=1');
      final link = DeepLinkService.initialLink!;
      expect((link.scheme, link.host), ('zestssh', 'connect'));
      expect(link.toString(), isNot(contains('hunter2')));
      final read = quickConnectLinkOf(link);
      expect((read.text, read.partsIgnored), ('deploy@web-01.example.com:2222', true));
      final logged = AppLogger.recent(AppLogger.kKeptLines).join('\n');
      expect(logged, contains('Injected deep link: zestssh://connect'));
      for (final part in ['hunter2', 'deploy', 'web-01', '2222', 'srv']) {
        expect(logged, isNot(contains(part)), reason: part);
      }
    });

    test('one Uri cannot parse (a port that is no number) is still answered, as naming no host', () {
      DeepLinkService.injectLinkText('ssh://web-01:ssh');
      expect(quickConnectLinkOf(DeepLinkService.initialLink!), (isLink: true, text: null, partsIgnored: false));
    });

    test('one longer than any link but a share link is dropped, as any is', () {
      DeepLinkService.injectLinkText('ssh://web-01/${'a' * 2100}');
      expect(DeepLinkService.initialLink, isNull);
    });

    test('from the platform: the link the app opens with, and one while it runs', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getInitialLink') return 'SSH://ops@[2001:db8::1]:2222';
        return null;
      });
      await DeepLinkService.init();
      expect(quickConnectLinkOf(DeepLinkService.initialLink!).text, 'ops@[2001:db8::1]:2222');

      final came = <Uri>[];
      final listening = DeepLinkService.linkStream.listen(came.add);
      addTearDown(listening.cancel);
      final message = channel.codec.encodeMethodCall(const MethodCall('onDeepLink', 'ssh://deploy@web-01.example.com'));
      await messenger.handlePlatformMessage(channel.name, message, (_) {});
      await pumpEventQueue();
      expect(came.map((u) => quickConnectLinkOf(u).text), ['deploy@web-01.example.com']);
    });
  });
}
