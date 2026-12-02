import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/screens/host/zest_host.dart';
import 'package:zestssh/features/screens/host/zest_host_connect.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/providers/connection_providers.dart' show ConnectionCrudNotifier;
import 'package:zestssh/providers/identity_providers.dart' show IdentityCrudNotifier;
import 'package:zestssh/services/identity_secret_store.dart';

/// The app's side of the ZestSSH Host (5.0, step 6.1): its host.json read through SSH, never trusted
/// further than a screen on the computer itself, and the screen it names kept as a screen of the SSH
/// host (carrier), its VNC password a key. Names and addresses are made up.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  String hostJson({String host = '127.0.0.1', int port = 5900, String? secret = kZestHostSecretWindows, String mode = 'unattended'}) =>
      jsonEncode({
        'zestsshHost': 1,
        'version': '0.1.0',
        'os': 'windows',
        'mode': mode,
        'screens': [
          {'kind': 'vnc', 'host': host, 'port': port, 'secret': ?secret},
          {'kind': 'rdp', 'host': '127.0.0.1', 'port': 3389},
        ],
      });

  // What a Windows computer says of the Host's folder (its security descriptor, after the check's word):
  // as the Host keeps it, and as another account leaves one it made where the Host is not installed.
  const hostsFolder = 'zestssh-host-folder O:BAG:SYD:PAI(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)';
  const plantedFolder = 'zestssh-host-folder O:S-1-5-21-1111-2222-3333-1005G:S-1-5-21-1111-2222-3333-513'
      'D:AI(A;OICIID;FA;;;S-1-5-21-1111-2222-3333-1005)(A;OICIID;FA;;;SY)(A;OICIID;FA;;;BA)';
  bool asksFolder(String command) => command.contains('-EncodedCommand');

  group("the Host's folder on Windows", () {
    test('is asked about by a fixed script that names the folder and nothing a file says, as cmd and PowerShell '
        'both run it', () {
      const head = 'powershell.exe -NoProfile -NonInteractive -EncodedCommand ';
      expect(kZestHostFolderCheck, startsWith(head));
      final bytes = base64.decode(kZestHostFolderCheck.substring(head.length));
      final script = String.fromCharCodes([for (var i = 0; i < bytes.length; i += 2) bytes[i] | bytes[i + 1] << 8]);
      expect(script, contains(r"(Get-Acl -LiteralPath 'C:\ProgramData\ZestSSH Host').Sddl"));
      expect(script, contains("'zestssh-host-folder ' + "));
    });

    test("is the Host's own only where Administrators or SYSTEM own it and nobody else may change it", () {
      for (final (what, said, own) in [
        ('as the Host makes it', hostsFolder, true),
        ('by full SIDs', 'zestssh-host-folder O:S-1-5-18D:P(A;OICI;FA;;;S-1-5-32-544)(A;OICI;FA;;;S-1-5-18)', true),
        ('others may read it', '$hostsFolder(A;OICI;0x1200a9;;;BU)', true),
        ("CREATOR OWNER's rights", '$hostsFolder(A;OICIIO;GA;;;CO)', true),
        ('a denial', '$hostsFolder(D;OICI;FW;;;BU)', true),
        ('after what PowerShell says of its progress', '#< CLIXML\r\n<Objs Version="1.1.0.1"></Objs>$hostsFolder\r\n', true),
        ('made by another account', plantedFolder, false),
        ("an administrator's, with ProgramData's rules: anyone may add to it",
            'zestssh-host-folder O:BAG:SYD:AI(A;OICIID;FA;;;SY)(A;OICIID;FA;;;BA)(A;OICIID;0x1200a9;;;BU)(A;CIID;DCLCRPCR;;;BU)',
            false),
        ('anyone may change it, as a number', '$hostsFolder(A;OICI;0x1301bf;;;WD)', false),
        ('anyone may change its rights', '$hostsFolder(A;;WD;;;AU)', false),
        ('a generic write', '$hostsFolder(A;OICIIO;GW;;;BU)', false),
        ('no rules at all', 'zestssh-host-folder O:BAG:SYD:NO_ACCESS_CONTROL', false),
        ('a right not known', '$hostsFolder(A;;ZZ;;;BU)', false),
        ('TrustedInstaller owns it', 'zestssh-host-folder O:S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464D:P(A;OICI;FA;;;BA)', false),
        ('with a label in its SACL', '${hostsFolder}S:(ML;OICI;NW;;;HI)', true),
        ('an object entry that only reads', '$hostsFolder(OA;CI;FR;00000000-0000-0000-0000-000000000001;;BU)', true),
        ('anyone may change it, after a condition with a space in it',
            '$hostsFolder(XA;OICI;FA;;;BU;(Member_of {SID(BA)}))(A;OICI;FA;;;WD)', false),
        ('anyone may change it, after a condition with nested parentheses',
            '$hostsFolder(XA;OICI;FR;;;BU;(@User.Project==1))(A;OICI;FA;;;WD)', false),
        ('a condition alone', '$hostsFolder(XA;OICI;FR;;;BU;(Member_of{SID(BA)}))', false),
        ('a kind of entry not known', '$hostsFolder(Q;OICI;FR;;;BU)', false),
        ('an entry with more parts than one has', '$hostsFolder(A;OICI;FR;;;BU;x)', false),
        ('anyone may change it, after a space', '$hostsFolder (A;OICI;FA;;;WD)', false),
        ('text after the rules', '${hostsFolder}X', false),
        ('a part not closed', '$hostsFolder(A;OICI;FA;;;WD', false),
        ('a SID not read', '$hostsFolder(A;OICI;FR;;;S-1-x)', false),
        ('no word of the check', 'O:BAG:SYD:PAI(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)', false),
        ('nothing said', '', false),
        ('the check did not run', null, false),
      ]) {
        expect(zestHostFolderIsOwn(said), own, reason: what);
      }
    });

    test('a host.json in a folder another account made is not followed: nothing is kept or opened from it', () async {
      final asked = <String>[];
      Future<String?> run(String command, String folder) async {
        asked.add(command);
        if (asksFolder(command)) return folder;
        return command.startsWith('type ') ? hostJson() : null;
      }

      await expectLater(findZestHost((c) => run(c, plantedFolder)), throwsA(predicate((e) => '$e'.contains('ZestHostFolderNotOwn'))));
      expect(asked.where((c) => c.contains('vnc-password')), isEmpty, reason: 'its password is not read');
      await expectLater(findZestHost((c) => run(c, '')), throwsA(predicate((e) => '$e'.contains('ZestHostFolderNotOwn'))),
          reason: 'not known: not believed');
      expect((await findZestHost((c) => run(c, hostsFolder)))!.windows, isTrue);
    });

    test('a connect file in a folder another account made is not used: the screen server it names is not dialled',
        () async {
      const connect = '{"zestsshHostRdp": 1, "port": 3390, "certificateSha256": '
          '"ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12", '
          '"secret": "cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34"}';
      Future<ZestHostRdpRead> readWith(String? folder) =>
          readZestHostRdpConnect((command) async => asksFolder(command) ? folder : connect);
      final planted = await readWith(plantedFolder);
      expect(planted.connect, isNull);
      expect(planted.unread?.name, 'notOwn');
      expect((await readWith(null)).connect, isNull, reason: 'not known: not used');
      expect((await readWith(hostsFolder)).connect!.port, 3390);
    });
  });

  group("the Host's own screen server (version B)", () {
    const sha = 'AB12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12';
    const secret = 'cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34';
    String file({Object port = 3390, Object certificate = sha, Object secret_ = secret, Object marker = 1}) =>
        jsonEncode({'zestsshHostRdp': marker, 'port': port, 'certificateSha256': certificate, 'secret': secret_});

    test('its connect file: a port, 64 hex digits and 64 hex digits, as the Host writes it; nothing else taken', () {
      final c = ZestHostRdpConnect.parse('\ufeff${file()}\r\n')!;
      expect((c.port, c.certificateSha256, c.secret), (3390, sha.toLowerCase(), secret));
      expect(c.toString(), isNot(contains(secret)), reason: 'the secret is never in what is said of it');
      for (final (what, bad) in [
        ('another marker', file(marker: 2)),
        ('a port that is none', file(port: 0)),
        ('a port too high', file(port: 65536)),
        ('a port as text', file(port: '3390')),
        ('a short fingerprint', file(certificate: 'ab12')),
        ('a fingerprint with colons', file(certificate: List.filled(32, 'ab').join(':'))),
        ('a secret that is not hex', file(secret_: 'z' * 64)),
        ('no secret', jsonEncode({'zestsshHostRdp': 1, 'port': 3390, 'certificateSha256': sha})),
        ('not JSON', 'Access is denied.'),
        ('too long', ' ' * 2000),
      ]) {
        expect(ZestHostRdpConnect.parse(bad), isNull, reason: what);
      }
      // An address in it is not looked at: the server is always the computer's own.
      final withHost = jsonEncode({...jsonDecode(file()) as Map, 'host': '203.0.113.7'});
      expect(ZestHostRdpConnect.parse(withHost)!.port, 3390);
    });

    test('whether the person at the screen is asked first, and for how long, as the Host says it', () {
      String withAsk(Map<String, Object?> more) => jsonEncode({...jsonDecode(file()) as Map, ...more});
      final attended = ZestHostRdpConnect.parse(withAsk({'attended': true, 'askSeconds': 45}))!;
      expect((attended.attended, attended.askSeconds), (true, 45));
      final unattended = ZestHostRdpConnect.parse(withAsk({'attended': false}))!;
      expect((unattended.attended, unattended.askSeconds), (false, null));
      // A server that says nothing of it (before it did): not known.
      expect(ZestHostRdpConnect.parse(file())!.attended, isNull);
      // Held to what the Host's helper allows (5 to 120 seconds); anything else is not a number of seconds.
      expect(ZestHostRdpConnect.parse(withAsk({'attended': true, 'askSeconds': 600}))!.askSeconds, 120);
      expect(ZestHostRdpConnect.parse(withAsk({'attended': true, 'askSeconds': 1}))!.askSeconds, 5);
      expect(ZestHostRdpConnect.parse(withAsk({'attended': true, 'askSeconds': '45'}))!.askSeconds, isNull);
      expect(ZestHostRdpConnect.parse(withAsk({'attended': 'yes'}))!.attended, isNull);
    });

    test("read through SSH from its one place, by the command as Windows runs it, then its folder's owner and rules",
        () async {
      final asked = <String>[];
      final read = await readZestHostRdpConnect((command) async {
        asked.add(command);
        return asksFolder(command) ? hostsFolder : file(port: 3391);
      });
      expect(asked, [r'type "C:\ProgramData\ZestSSH Host\rdp-connect.json"', kZestHostFolderCheck],
          reason: 'nothing more asked of a file read');
      expect(read.connect!.port, 3391);
      expect(read.unread, isNull);
    });

    test('a file that was not read: the account is asked whether it is an administrator, the only ones who read '
        'it, so that what is said is what to do', () async {
      const admins = 'GROUP INFORMATION\r\n-----------------\r\n'
          r'BUILTIN\Administrators  Alias  S-1-5-32-544  Mandatory group, Enabled by default, Enabled group, Group owner'
          '\r\n';
      const users = 'GROUP INFORMATION\r\n-----------------\r\n'
          r'BUILTIN\Users  Alias  S-1-5-32-545  Mandatory group, Enabled by default, Enabled group'
          '\r\n';
      Future<(ZestHostRdpRead, List<String>)> readWith(String? groups, {String? fileSays}) async {
        final asked = <String>[];
        final read = await readZestHostRdpConnect((command) async {
          asked.add(command);
          return command.startsWith('type ') ? fileSays : groups;
        });
        return (read, asked);
      }

      final (notAdmin, asked) = await readWith(users);
      expect(notAdmin.unread, ZestHostRdpUnread.notAdmin);
      expect(notAdmin.connect, isNull);
      expect(asked, [r'type "C:\ProgramData\ZestSSH Host\rdp-connect.json"', 'whoami /groups']);
      expect((await readWith(admins)).$1.unread, ZestHostRdpUnread.notThere, reason: 'an admin: the server is not there');
      expect((await readWith(null)).$1.unread, ZestHostRdpUnread.notThere, reason: 'not known: said as not there');
      expect((await readWith('')).$1.unread, ZestHostRdpUnread.notThere);
      expect((await readWith(users, fileSays: 'Access is denied.')).$1.unread, ZestHostRdpUnread.notAdmin,
          reason: 'what was read is not the file');
    });

    test('in host.json it is the screen to open where it is offered, and only on Windows', () {
      String withOwn({String host = '127.0.0.1'}) => jsonEncode({
            'zestsshHost': 1,
            'version': '0.2.0',
            'screens': [
              {'kind': 'vnc', 'host': '127.0.0.1', 'port': 5900, 'secret': kZestHostSecretWindows},
              {'kind': kZestHostOwnKind, 'host': host, 'port': 3390},
            ],
          });
      final info = ZestHostInfo.parse(withOwn(), windows: true)!;
      expect([for (final s in info.screens) (s.protocol, s.port, s.ownServer)], [('vnc', 5900, false), ('rdp', 3390, true)]);
      expect(info.preferred!.ownServer, isTrue, reason: 'turned on by IT: it is the screen to open');
      expect(ZestHostInfo.parse(withOwn(), windows: false)!.screens.any((s) => s.ownServer), isFalse,
          reason: 'its connect file is a Windows one');
      expect(ZestHostInfo.parse(withOwn(host: '203.0.113.7'), windows: true)!.screens.any((s) => s.ownServer), isFalse,
          reason: 'only the computer itself');
    });

    test('the screen options keep the mark, and nothing else says it', () {
      final kept = ScreenOptions.decode(const ScreenOptions(zestHost: true).encode());
      expect(kept.zestHost, isTrue);
      expect(const ScreenOptions().encode(), isNot(contains('zest_host')));
      expect(ScreenOptions.decode('{"v":1,"zest_host":"yes"}').zestHost, isFalse, reason: 'only true is true');
      expect(kept.copyWith(nla: false).zestHost, isTrue);
    });
  });

  group('host.json', () {
    test('read as the Host writes it, a byte order mark too', () {
      final info = ZestHostInfo.parse('\ufeff${hostJson()}', windows: true)!;
      expect((info.windows, info.version, info.attended), (true, '0.1.0', false));
      expect([for (final s in info.screens) (s.protocol, s.port, s.hasSecret)], [('vnc', 5900, true), ('rdp', 3389, false)]);
      expect(info.preferred!.protocol, 'vnc');
    });

    test("attended: Windows' own Remote Desktop, which never asks the person at the screen, is not taken (the Host "
        'refuses it in attended mode; a file that names it anyway is not followed there)', () {
      final info = ZestHostInfo.parse(hostJson(mode: 'attended'), windows: true)!;
      expect(info.attended, isTrue);
      expect([for (final s in info.screens) (s.protocol, s.port, s.hasSecret)], [('vnc', 5900, true)]);
      // The Host's own screen server asks: it stays.
      final withOwn = jsonEncode({
        ...jsonDecode(hostJson(mode: 'attended')) as Map,
        'screens': [
          {'kind': 'rdp', 'host': '127.0.0.1', 'port': 3389},
          {'kind': kZestHostOwnKind, 'host': '127.0.0.1', 'port': 3390},
        ],
      });
      final own = ZestHostInfo.parse(withOwn, windows: true)!;
      expect([for (final s in own.screens) (s.protocol, s.port, s.ownServer)], [('rdp', 3390, true)]);
    });

    test('never trusted further than a screen on the computer itself, its password from the Host\'s own place', () {
      // A screen on another address is not followed; an RDP one on 127.0.0.1 is left.
      final other = ZestHostInfo.parse(hostJson(host: '203.0.113.7'), windows: true)!;
      expect([for (final s in other.screens) s.protocol], ['rdp']);
      // A password said to be somewhere else is not read.
      final elsewhere = ZestHostInfo.parse(hostJson(secret: r'C:\Temp\x" & del C:\*'), windows: true)!;
      expect(elsewhere.screens.first.hasSecret, isFalse);
      expect(ZestHostInfo.parse(hostJson(secret: kZestHostSecretWindows), windows: false)!.screens.first.hasSecret, isFalse,
          reason: "Windows' place on a computer that is not Windows");
      // Not a port; not the Host's file; not JSON; too long.
      expect(ZestHostInfo.parse(hostJson(port: 70000), windows: true)!.screens.single.protocol, 'rdp');
      expect(ZestHostInfo.parse(jsonEncode({'screens': []}), windows: true), isNull);
      expect(ZestHostInfo.parse('The system cannot find the path specified.', windows: true), isNull);
      expect(ZestHostInfo.parse(' ' * (kZestHostFileMax + 1), windows: true), isNull);
      expect(ZestHostInfo.parse(jsonEncode({'zestsshHost': 1, 'screens': [{'kind': 'ssh', 'host': '127.0.0.1', 'port': 22}]}), windows: true),
          isNull, reason: 'no screen ZestSSH opens');
    });
  });

  // 6.2: the Linux Host's screen is the account's own VNC server on a Unix socket in ~/.zestssh-host (0700),
  // reached through SSH's direct-streamlocal; host.json names the socket, and only that one is taken.
  group('host.json of the Linux Host', () {
    String linuxJson(Object? socket, {String kind = 'vnc'}) => jsonEncode({
          'zestsshHost': 1,
          'version': '0.1.0',
          'mode': 'unattended',
          'screens': [
            {'kind': kind, 'socket': socket},
          ],
        });

    test("its socket screen, at the Host's own place, with no password", () {
      final info = ZestHostInfo.parse(linuxJson(kZestHostSocketUnix), windows: false)!;
      final screen = info.screens.single;
      expect((screen.protocol, screen.socket, screen.hasSecret), ('vnc', '~/.zestssh-host/vnc.sock', false));
      expect(info.preferred, same(screen));
    });

    test('a socket anywhere else, an RDP socket, or a socket on Windows is not followed', () {
      for (final other in ['/tmp/vnc.sock', '~/../root/.zestssh-host/vnc.sock', '~/.zestssh-host/vnc.sock2', 42, null]) {
        expect(ZestHostInfo.parse(linuxJson(other), windows: false), isNull, reason: '$other');
      }
      expect(ZestHostInfo.parse(linuxJson(kZestHostSocketUnix, kind: 'rdp'), windows: false), isNull);
      expect(ZestHostInfo.parse(linuxJson(kZestHostSocketUnix), windows: true), isNull);
    });
  });

  group('finding it through SSH', () {
    test("Windows' file is read as cmd reads it, then a POSIX shell's; the commands hold nothing the files say",
        () async {
      final asked = <String>[];
      final win = await findZestHost((c) async {
        asked.add(c);
        if (asksFolder(c)) return hostsFolder;
        return c.startsWith('type ') ? hostJson() : null;
      });
      expect(win!.windows, isTrue);
      expect(asked, ['type "$kZestHostFileWindows"', kZestHostFolderCheck], reason: 'and whose its folder is');
      asked.clear();
      final unix = await findZestHost((c) async {
        asked.add(c);
        return c.startsWith('cat ') ? hostJson(secret: kZestHostSecretUnix) : null;
      });
      expect((unix!.windows, unix.screens.first.hasSecret), (false, true));
      expect(asked, ['type "$kZestHostFileWindows"', 'cat $kZestHostFileUnix']);
      expect(await findZestHost((_) async => null), isNull, reason: 'no Host');
    });

    test('the VNC password: from its place, 1 to 8 printable characters, or none', () async {
      final info = ZestHostInfo.parse(hostJson(), windows: true)!;
      final asked = <String>[];
      Future<String?> answer(String said) =>
          readZestHostSecret((c) async => (asked..add(c)).isEmpty ? null : said, info, info.screens.first);
      expect(await answer('k7Hq2mZp\r\n'), 'k7Hq2mZp');
      expect(asked.single, 'type "$kZestHostSecretWindows"');
      expect(await answer('toolongpassword'), isNull);
      expect(await answer('two words'), isNull);
      expect(await answer(''), isNull);
      expect(await readZestHostSecret((_) async => 'x', info, info.screens.last), isNull, reason: 'RDP has none');
    });
  });

  group('the screen kept', () {
    late AppDatabase db;
    late ConnectionCrudNotifier connections;
    late IdentityCrudNotifier identities;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
      connections = ConnectionCrudNotifier(db.connectionsDao, db.portForwardRulesDao, db.connectionTagsDao);
      identities = IdentityCrudNotifier(
          db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()), db.connectionsDao);
    });
    tearDown(() => db.close());

    Future<String> keep(Connection ssh, ZestHostScreen screen, String? password) => keepZestHostScreen(
          ssh: ssh,
          screen: screen,
          password: password,
          label: 'pc-01 screen',
          connections: db.connectionsDao,
          connectionCrud: connections,
          identityCrud: identities,
          passwordOf: identities.getPassword,
        );

    test('a screen of the SSH host: VNC to 127.0.0.1 through it, in its group, its password a key; '
        'found again, the same one, its password kept anew where it changed', () async {
      await db.into(db.connectionGroups).insert(ConnectionGroupsCompanion.insert(id: 'g1', name: 'Office', createdAt: DateTime(2026)));
      final sshId = await connections.create(label: 'pc-01', host: '10.50.0.31', groupId: 'g1');
      final ssh = (await db.connectionsDao.getById(sshId))!;
      const vnc = ZestHostScreen(protocol: 'vnc', port: 5900, hasSecret: true);
      final id = await keep(ssh, vnc, 'k7Hq2mZp');
      final screen = (await db.connectionsDao.getById(id))!;
      expect((screen.protocol, screen.host, screen.port, screen.connectViaId, screen.groupId, screen.label),
          ('vnc', '127.0.0.1', 5900, sshId, 'g1', 'pc-01 screen'));
      expect(await identities.getPassword(screen.identityId!), 'k7Hq2mZp');

      expect(await keep(ssh, vnc, 'k7Hq2mZp'), id, reason: 'found again: the same screen');
      expect((await db.connectionsDao.getById(id))!.identityId, screen.identityId, reason: 'the same password: the same key');
      expect(await keep(ssh, vnc, 'Pq8rT3vw'), id);
      final changed = (await db.connectionsDao.getById(id))!;
      expect(await identities.getPassword(changed.identityId!), 'Pq8rT3vw');
      expect([for (final c in await db.connectionsDao.getAll()) c.id]..sort(), ([sshId, id]..sort()));

      final rdp = await keep(ssh, const ZestHostScreen(protocol: 'rdp', port: 3389, hasSecret: false), null);
      final r = (await db.connectionsDao.getById(rdp))!;
      expect((r.protocol, r.port, r.identityId), ('rdp', 3389, null));
    });

    // Each kind of the Host's screens is a host made now: its clipboard goes to the remote on a paste,
    // never whenever the picture takes the keyboard. (The Host's own server and the Linux socket screen
    // were kept as "focus", which nobody had chosen: whatever was copied last went to the remote, in
    // attended mode a computer somebody else sits at, at every click into the picture.)
    test("every kind of the Host's screens is kept as a host made now: the clipboard goes on a paste only",
        () async {
      final sshId = await connections.create(label: 'pc-01', host: '10.50.0.31');
      final ssh = (await db.connectionsDao.getById(sshId))!;
      const kinds = {
        'vnc': ZestHostScreen(protocol: 'vnc', port: 5900, hasSecret: true),
        'rdp': ZestHostScreen(protocol: 'rdp', port: 3389, hasSecret: false),
        'own server': ZestHostScreen(protocol: 'rdp', port: 3390, hasSecret: false, ownServer: true),
        'socket': ZestHostScreen(protocol: 'vnc', port: 5900, hasSecret: false, socket: kZestHostSocketUnix),
      };
      for (final MapEntry(key: kind, value: screen) in kinds.entries) {
        final kept = (await db.connectionsDao.getById(await keep(ssh, screen, kind == 'vnc' ? 'k7Hq2mZp' : null)))!;
        expect(ScreenOptions.decode(kept.screenOptions).clipboardOnPaste, isTrue, reason: kind);
        expect((jsonDecode(kept.screenOptions!) as Map<String, dynamic>)['clipboard_send'], 'paste', reason: kind);
      }
    });

    test('a screen made from options that say nothing of the clipboard is made with "paste", whatever built them',
        () async {
      // Options built here for a new host with no word about it (as the Host's two were).
      for (final built in [
        const ScreenOptions(zestHost: true),
        const ScreenOptions(target: ScreenTargetKind.unix, socket: kZestHostSocketUnix),
        ScreenOptions.defaults.copyWith(viewOnly: true),
      ]) {
        expect(built.encode().contains('clipboard_send'), isFalse, reason: 'nobody chose "focus": it is not written');
        final id = await connections.create(label: 'made', host: '127.0.0.1', protocol: 'rdp', screenOptions: built.encode());
        final made = ScreenOptions.decode((await db.connectionsDao.getById(id))!.screenOptions);
        expect(made.clipboardOnPaste, isTrue);
        expect((made.zestHost, made.target, made.viewOnly), (built.zestHost, built.target, built.viewOnly));
      }
      // What a person chose in the editor (the switch turned off) is said, and kept.
      final chosen = ScreenOptions.forNewHost.copyWith(clipboardOnPaste: false).encode();
      expect((jsonDecode(chosen) as Map<String, dynamic>)['clipboard_send'], 'focus');
      final id = await connections.create(label: 'chosen', host: '127.0.0.1', protocol: 'vnc', screenOptions: chosen);
      expect(ScreenOptions.decode((await db.connectionsDao.getById(id))!.screenOptions).clipboardOnPaste, isFalse);
    });

    test("the Linux Host's socket screen: VNC to the socket through the SSH host, no key; found again, the same one",
        () async {
      final sshId = await connections.create(label: 'ws-02', host: '10.50.0.32');
      final ssh = (await db.connectionsDao.getById(sshId))!;
      const socket = ZestHostScreen(protocol: 'vnc', port: 5900, hasSecret: false, socket: kZestHostSocketUnix);
      final id = await keep(ssh, socket, null);
      final screen = (await db.connectionsDao.getById(id))!;
      final options = ScreenOptions.decode(screen.screenOptions);
      expect((screen.protocol, screen.connectViaId, screen.identityId), ('vnc', sshId, null));
      expect((options.target, options.socket), (ScreenTargetKind.unix, '~/.zestssh-host/vnc.sock'));
      expect(ScreenTarget.of(screen, options), isA<UnixSocketTarget>());
      expect(await keep(ssh, socket, null), id, reason: 'found again: the same screen');
      // A VNC screen of the same host on a TCP port is another screen.
      final tcp = await keep(ssh, const ZestHostScreen(protocol: 'vnc', port: 5900, hasSecret: false), null);
      expect(tcp, isNot(id));
      expect(await keep(ssh, socket, null), id, reason: 'the TCP one is not taken for the socket one');
      expect(ScreenOptions.decode((await db.connectionsDao.getById(tcp))!.screenOptions).target, ScreenTargetKind.tcp);
    });

    test("the Host's own server: an RDP screen through the SSH host marked as the Host's, no key; found again, the "
        'same one whatever port it says now; Windows\' own RDP on the same computer is another screen', () async {
      final sshId = await connections.create(label: 'pc-01', host: '10.50.0.31');
      final ssh = (await db.connectionsDao.getById(sshId))!;
      const own = ZestHostScreen(protocol: 'rdp', port: 3390, hasSecret: false, ownServer: true);
      final id = await keep(ssh, own, null);
      final screen = (await db.connectionsDao.getById(id))!;
      expect((screen.protocol, screen.host, screen.connectViaId, screen.identityId), ('rdp', '127.0.0.1', sshId, null));
      expect(ScreenOptions.decode(screen.screenOptions).zestHost, isTrue);
      expect(await keep(ssh, const ZestHostScreen(protocol: 'rdp', port: 3399, hasSecret: false, ownServer: true), null), id,
          reason: 'its port is read from its connect file at each connection');
      final windows = await keep(ssh, const ZestHostScreen(protocol: 'rdp', port: 3390, hasSecret: false), null);
      expect(windows, isNot(id), reason: "Windows' own RDP is not the Host's server");
      expect(ScreenOptions.decode((await db.connectionsDao.getById(windows))!.screenOptions).zestHost, isFalse);
      expect(await keep(ssh, own, null), id);
    });
  });
}
