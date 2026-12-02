// What importers make of a host's proxy (5.0): an OpenSSH ProxyCommand, a
// PuTTY session's proxy (from the registry or a .reg file) and WinSCP's. A
// common form of an HTTP or a SOCKS5 proxy becomes one, which every device
// can use; `ssh -W %h:%p bastion` stays a jump host, as ProxyJump is; a
// program that runs without a shell becomes a proxy command; anything else is
// kept in the host's note. A proxy's password is never taken.
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/cloud_import/csv/csv_import_writer.dart';
import 'package:zestssh/features/cloud_import/csv/other_app_hosts.dart';
import 'package:zestssh/features/cloud_import/putty_sessions.dart';
import 'package:zestssh/features/hosts/proxy_import.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/onboarding/data/ssh_config_source.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('an OpenSSH ProxyCommand', () {
    ProxySetting? proxy(String raw) => proxyFromOpenSsh(raw).proxy;

    test('nc, ncat and connect forms of a proxy become one', () {
      expect(proxy('nc -X connect -x proxy.corp.example:3128 %h %p'),
          const ProxySetting(kind: ProxyKind.http, host: 'proxy.corp.example', port: 3128));
      expect(proxy('/usr/bin/nc -X 5 -x 127.0.0.1:1080 %h %p'),
          const ProxySetting(kind: ProxyKind.socks5, host: '127.0.0.1', port: 1080));
      expect(proxy('nc -x socks.example %h %p'), const ProxySetting(kind: ProxyKind.socks5, host: 'socks.example'),
          reason: "nc's default with -x is SOCKS5");
      expect(proxy('ncat --proxy proxy.example:8080 --proxy-type http %h %p'),
          const ProxySetting(kind: ProxyKind.http, host: 'proxy.example', port: 8080));
      expect(proxy('ncat --proxy proxy.example:1080 --proxy-type socks5 %h %p')!.kind, ProxyKind.socks5);
      expect(proxy('connect -H proxy.example:3128 %h %p')!.kind, ProxyKind.http);
      expect(proxy('connect-proxy -S proxy.example:1080 %h %p')!.kind, ProxyKind.socks5);
    });

    test('ssh -W %h:%p is a jump host, as ProxyJump is', () {
      expect(proxyFromOpenSsh('ssh -W %h:%p bastion').jumpHost, 'bastion');
      expect(proxyFromOpenSsh('ssh -q -l ops -p 2222 -W %h:%p bastion.example').jumpHost, 'ops@bastion.example:2222');
      expect(proxyFromOpenSsh('exec ssh ops@gw -W %h:%p').jumpHost, 'ops@gw');
      expect(proxyFromOpenSsh('ssh -W %h:%p bastion').proxy, isNull);
      // Several hops, or another config: not one host, so a command.
      expect(proxyFromOpenSsh('ssh -J a,b -W %h:%p c').jumpHost, isNull);
    });

    test('anything else that runs without a shell is a proxy command; what needs a shell is kept in the note', () {
      expect(proxy('corkscrew proxy.example 8080 %h %p'),
          const ProxySetting(kind: ProxyKind.command, command: 'corkscrew proxy.example 8080 %h %p'));
      expect(proxy('nc -X 4 -x proxy.example:1080 %h %p')!.kind, ProxyKind.command, reason: 'SOCKS4 is no proxy here');
      final piped = proxyFromOpenSsh('ssh gw nc %h %p 2>/dev/null');
      expect(piped.proxy, isNull);
      expect(piped.noteLine, 'ProxyCommand: ssh gw nc %h %p 2>/dev/null');
      expect(proxyFromOpenSsh('cloudflared access ssh --hostname %n').noteLine, isNotNull,
          reason: '%n is a token the app does not fill');
      expect(proxyFromOpenSsh('none'), (proxy: null, jumpHost: null, noteLine: null));
    });

    test('in a config file: the host gets the proxy, or the jump host; ProxyJump beside it wins', () {
      const config = '''
Host behind
  HostName 10.0.0.20
  ProxyCommand nc -X connect -x proxy.example:3128 %h %p

Host viaw
  HostName 10.0.0.21
  ProxyCommand ssh -W %h:%p behind

Host both
  HostName 10.0.0.22
  ProxyJump behind
  ProxyCommand nc -X 5 -x socks.example:1080 %h %p

Host shell
  HostName 10.0.0.23
  ProxyCommand ssh gw nc %h %p | cat
''';
      final result = const SshConfigSource().parse(config);
      final byAlias = {for (final e in result.entries) e.alias: e};
      expect(byAlias['behind']!.proxy, const ProxySetting(kind: ProxyKind.http, host: 'proxy.example', port: 3128));
      expect(byAlias['viaw']!.proxy, isNull);
      expect(byAlias['viaw']!.proxyJumpHost, 'behind');
      expect(byAlias['both']!.proxy, isNull);
      expect(byAlias['both']!.proxyJumpHost, 'behind');
      expect(byAlias['shell']!.proxy, isNull);
      expect(byAlias['shell']!.proxyNote, startsWith('ProxyCommand: ssh gw nc'));
    });
  });

  group("PuTTY's proxy", () {
    test('SOCKS5 and HTTP become proxies, their password never taken', () {
      final session = puttySessionFromValues('web', {
        'HostName': 'web.example.com',
        'Protocol': 'ssh',
        'ProxyMethod': '0x00000003',
        'ProxyHost': 'proxy.corp.example',
        'ProxyPort': '0x00000c38',
        'ProxyUsername': 'alice',
        'ProxyPassword': 'proxy-hunter2',
      })!;
      expect(session.proxy, const ProxySetting(kind: ProxyKind.http, host: 'proxy.corp.example', port: 3128));
      expect(session.proxy!.encode(), isNot(contains('hunter2')));
      expect(session.proxy!.encode(), isNot(contains('alice')));
      expect(
          puttySessionFromValues('w', {'HostName': 'h', 'ProxyMethod': '0x00000002', 'ProxyHost': 's.example'})!.proxy!.kind,
          ProxyKind.socks5);
    });

    test('a local command becomes a proxy command; SOCKS4 and a Telnet session are kept in the note', () {
      final command = puttySessionFromValues('w', {
        'HostName': 'h',
        'ProxyMethod': '0x00000005',
        'ProxyTelnetCommand': 'plink.exe gw -nc %host:%port',
      })!;
      expect(command.proxy, const ProxySetting(kind: ProxyKind.command, command: 'plink.exe gw -nc %h:%p'));
      final socks4 = puttySessionFromValues('w', {'HostName': 'h', 'ProxyMethod': '0x00000001', 'ProxyHost': 'p.example'})!;
      expect(socks4.proxy, isNull);
      expect(socks4.proxyNote, contains('SOCKS4'));
      final telnet = puttySessionFromValues(
          'w', {'HostName': 'h', 'Protocol': 'telnet', 'ProxyMethod': '0x00000003', 'ProxyHost': 'p.example'})!;
      expect(telnet.proxy, isNull);
      expect(telnet.proxyNote, isNotNull);
    });

    test('from a .reg file, into the database; WinSCP has the same fields in decimal', () async {
      const reg = '''
Windows Registry Editor Version 5.00

[HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\web%20one]
"HostName"="web.example.com"
"Protocol"="ssh"
"PortNumber"=dword:00000016
"ProxyMethod"=dword:00000002
"ProxyHost"="socks.example"
"ProxyPort"=dword:00000438
"ProxyPassword"="proxy-hunter2"
''';
      final file = readPuttyRegHosts(reg);
      final row = file.rows.single;
      expect(ProxySetting.decode(row.proxy), const ProxySetting(kind: ProxyKind.socks5, host: 'socks.example', port: 1080));

      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await applyCsvImport(CsvImportTarget(db: db, userKeyLabel: (u) => u), file.rows);
      final saved = (await db.connectionsDao.getAll()).single;
      expect(saved.proxy, '{"type":"socks5","host":"socks.example","port":1080}');
      expect('${saved.toJson()}', isNot(contains('proxy-hunter2')));

      expect(
          proxyFromPutty({'ProxyMethod': '3', 'ProxyHost': 'proxy.example', 'ProxyPort': '8080'}, decimal: true).proxy,
          const ProxySetting(kind: ProxyKind.http, host: 'proxy.example', port: 8080));
    });
  });
}
