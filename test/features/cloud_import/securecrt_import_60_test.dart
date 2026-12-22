import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/features/cloud_import/csv/other_app_hosts.dart';
import 'package:zestssh/features/cloud_import/securecrt_import.dart';
import 'package:zestssh/features/cloud_import/securecrt_import_review.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/serial/serial_config.dart';

const _kSampleSecureCrtXml = '''<?xml version="1.0" encoding="UTF-8"?>
<VanDyke version="3.0">
  <key name="Firewalls">
    <key name="CorpJump">
      <string name="Type">SSH2 Session</string>
      <string name="Hostname">bastion.example.internal</string>
      <dword name="Port">22</dword>
    </key>
    <key name="LabSocks">
      <string name="Type">SOCKS version 5</string>
      <string name="Hostname">192.168.10.250</string>
      <dword name="Port">1080</dword>
    </key>
  </key>
  <key name="Sessions">
    <key name="Default">
      <string name="Hostname"></string>
    </key>
    <key name="Core">
      <key name="core-sw-01">
        <string name="Protocol Name">SSH2</string>
        <string name="Hostname">192.168.10.2</string>
        <dword name="[SSH2] Port">2222</dword>
        <string name="Username">netops</string>
        <string name="Firewall Name">CorpJump</string>
        <string name="Identity Filename V2">/Users/alex/.ssh/id_ed25519</string>
        <string name="Password V2">02:encrypted-blob-never-read</string>
        <string name="Emulation">Xterm</string>
        <string name="Color Scheme">Solarized Dark</string>
        <string name="Normal Font V2">Consolas,12,0</string>
        <array name="Login Script V3">
          <string>E:Username:</string>
          <string>S:netops</string>
          <string>E:Enable Password:</string>
          <string>S:super-secret-never-imported</string>
        </array>
        <array name="Port Forward Table V2">
          <string>WebUI,127.0.0.1,8443,0,192.168.10.2,443</string>
          <string>SocksDyn,127.0.0.1,1088,1,,0</string>
        </array>
      </key>
      <key name="console-com3">
        <string name="Protocol Name">Serial</string>
        <string name="Com Port">COM3</string>
        <dword name="Baud Rate">115200</dword>
        <dword name="Data Bits">8</dword>
        <dword name="Parity">0</dword>
        <dword name="Stop Bits">0</dword>
        <dword name="RTS/CTS Flow Control">1</dword>
      </key>
      <key name="legacy-ftp">
        <string name="Protocol Name">FTP</string>
        <string name="Hostname">192.168.10.99</string>
        <dword name="[FTP] Port">21</dword>
        <string name="Username">ftpuser</string>
      </key>
    </key>
  </key>
  <key name="Button Bar V4">
    <array name="Network Ops">
      <string>SEND_STRING=show ip int brief\\r,Show Ints</string>
      <string>RUN_SCRIPT=C:\\scripts\\backup_cisco.vbs,Backup VBS</string>
      <string>MENU_CLEAR_SCREEN=,Clear</string>
    </array>
  </key>
  <key name="Keywords">
    <key name="Cisco Errors">
      <array name="Match List V2">
        <string>"down",FF3333,1</string>
        <string>"%SYS-.*",FFAA00,3</string>
      </array>
    </key>
  </key>
</VanDyke>
''';

void main() {
  test('parses SSH, Serial, plain FTP warning, masked logon secrets, forwards, jump host, buttons, keywords, and skips encrypted passwords',
      () {
    final plan = parseSecureCrtExport(_kSampleSecureCrtXml);

    expect(plan.sessions.length, 3);
    expect(plan.skippedEncryptedPasswords, 1);
    expect(plan.plainFtpCount, 1);
    expect(plan.serialCount, 1);
    expect(plan.maskedLogonActionCount, 1);
    expect(plan.vbScriptButtonCount, 1);

    final sw = plan.sessions.firstWhere((s) => s.name == 'core-sw-01');
    expect(sw.protocol, 'ssh');
    expect(sw.host, '192.168.10.2');
    expect(sw.port, 2222);
    expect(sw.group, 'Core');
    expect(sw.jumpHostName, 'bastion.example.internal');
    expect(sw.identityKeyReference, '/Users/alex/.ssh/id_ed25519');
    expect(sw.emulation, 'Xterm');
    expect(sw.fontSize, 12);

    // Logon actions: benign Username: prompt stays intact while Enable Password: is strictly masked.
    expect(sw.logonActions.length, 2);
    expect(sw.logonActions[0].maskedSecret, isFalse);
    expect(sw.logonActions[0].send, 'netops');
    expect(sw.logonActions[1].maskedSecret, isTrue);
    expect(sw.logonActions[1].canUnmaskInReview, isFalse);
    expect(sw.logonActions[1].send, isEmpty, reason: 'password Send must NEVER be imported in plaintext');

    // Port forwards: local + dynamic SOCKS5
    expect(sw.portForwards.length, 2);
    expect(sw.portForwards[0].kind, 'local');
    expect(sw.portForwards[0].bindPort, 8443);
    expect(sw.portForwards[1].kind, 'dynamic');
    expect(sw.portForwards[1].bindPort, 1088);

    // Serial session
    final ser = plan.sessions.firstWhere((s) => s.name == 'console-com3');
    expect(ser.protocol, 'serial');
    expect(ser.serialConfig, isNotNull);
    expect(ser.serialConfig!.portName, 'COM3');
    expect(ser.serialConfig!.baudRate, 115200);
    expect(ser.serialConfig!.flowControl, SerialFlowControl.rtsCts);

    // Plain FTP is NEVER silently upgraded to FTPS
    final ftp = plan.sessions.firstWhere((s) => s.name == 'legacy-ftp');
    expect(ftp.isPlainFtp, isTrue);
    expect(ftp.protocol, 'ftp_plain_review');

    // Button bar
    expect(plan.buttons.length, 3);
    expect(plan.buttons[0].actionType, 'send_string');
    expect(plan.buttons[1].actionType, 'run_script_ref');
    expect(plan.buttons[1].isVbScriptRef, isTrue);
    expect(plan.buttons[2].actionType, 'clear_screen');

    // Keyword highlight sets
    expect(plan.keywordSets.length, 1);
    expect(plan.keywordSets.single.name, 'Cisco Errors');
    expect(plan.keywordSets.single.rules.length, 2);
    expect(plan.keywordSets.single.rules[1].isRegex, isTrue);
    expect(plan.keywordSets.single.rules[1].bold, isTrue);
  });

  testWidgets('SecureCrtImportReviewSheet keeps plain FTP opt-in OFF by default and confirms user choices',
      (tester) async {
    final plan = parseSecureCrtExport(_kSampleSecureCrtXml);
    SecureCrtImportSelection? chosen;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SecureCrtImportReviewSheet(
            plan: plan,
            onConfirm: (s) => chosen = s,
          ),
        ),
      ),
    );

    expect(find.text('Review SecureCRT import'), findsOneWidget);
    expect(find.textContaining('plain FTP'), findsWidgets);
    expect(find.textContaining('Logon actions that type a password'), findsOneWidget);

    final btn = find.text('Show the hosts');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pumpAndSettle();

    expect(chosen, isNotNull);
    expect(chosen!.importPlainFtpAsFtps, isFalse, reason: 'plain FTP must default to OFF');
    expect(chosen!.keepIdentityKeyReferences, isFalse, reason: 'identity key references require explicit consent');
    expect(chosen!.importSerialSessions, isTrue);
  });

  test('readSecureCrtHosts applies serial & key-path choices and encodes SOCKS5/HTTP proxies for ProxySetting.sanitize', () {
    const xmlWithProxy = '''<?xml version="1.0" encoding="UTF-8"?>
<VanDyke version="3.0">
  <key name="Firewalls">
    <key name="CorpSocks">
      <string name="Type">SOCKS5</string>
      <string name="Hostname">proxy.example.com</string>
      <dword name="Port">1080</dword>
    </key>
  </key>
  <key name="Sessions">
    <key name="app-srv">
      <string name="Protocol Name">SSH2</string>
      <string name="Hostname">192.0.2.15</string>
      <dword name="[SSH2] Port">22</dword>
      <string name="Username">ops</string>
      <string name="Firewall Name">CorpSocks</string>
      <string name="Identity Filename V2">/home/ops/.ssh/id_ed25519</string>
    </key>
    <key name="sw-console">
      <string name="Protocol Name">Serial</string>
      <string name="Com Port">COM4</string>
      <dword name="Baud Rate">115200</dword>
    </key>
  </key>
</VanDyke>''';

    // Default: serial included, key path excluded, SOCKS5 proxy preserved via ProxySetting JSON.
    final withDefaults = readSecureCrtHosts(xmlWithProxy);
    expect(withDefaults.rows.length, 2);
    final sshRow = withDefaults.rows.firstWhere((r) => r.name == 'app-srv');
    expect(sshRow.proxy, isNotNull);
    final decodedProxy = ProxySetting.decode(sshRow.proxy);
    expect(decodedProxy?.kind, ProxyKind.socks5);
    expect(decodedProxy?.host, 'proxy.example.com');
    expect(decodedProxy?.port, 1080);
    expect(sshRow.note ?? '', isNot(contains('id_ed25519')));

    // With includeSerial=false and keepIdentityKeyReferences=true: serial skipped, key path noted.
    final filtered = readSecureCrtHosts(
      xmlWithProxy,
      includeSerial: false,
      keepIdentityKeyReferences: true,
    );
    expect(filtered.rows.length, 1);
    expect(filtered.rows.single.name, 'app-srv');
    expect(filtered.rows.single.note, contains('Key file: /home/ops/.ssh/id_ed25519'));
  });

  test('Verifier 2 security probes: localized/truncated password prompts, 20k deep XML nesting, ::rawkey strip, &xxe; warning, unmappedFields', () {
    // 1. Truncated & localized prompts + non-colon PIN prompt are all masked with empty send.
    const hostileXml = '''<?xml version="1.0" encoding="UTF-8"?>
<VanDyke version="3.0">
  <key name="Sessions">
    <key name="edge-rtr">
      <string name="Protocol Name">SSH2</string>
      <string name="Hostname">&xxe;.example.com</string>
      <string name="Identity Filename V2">/home/ops/.ssh/id_ed25519::rawkey</string>
      <string name="Custom Future Setting">enabled</string>
      <array name="Login Script V3">
        <string>E:assword:</string><string>S:hunter2-demo-A</string>
        <string>E:Passwort:</string><string>S:geheim-B</string>
        <string>E:Enter PIN</string><string>S:123456</string>
        <string>E:Contrasena:</string><string>S:clave-C</string>
        <string>E:ssword</string><string>S:secret-D</string>
        <string>E:router&gt;</string><string>S:terminal length 0</string>
      </array>
    </key>
  </key>
</VanDyke>''';

    final plan = parseSecureCrtExport(hostileXml);
    expect(plan.warnings.any((w) => w.contains('Unexpanded XML entity')), isTrue);
    final s = plan.sessions.single;
    expect(s.identityKeyReference, '/home/ops/.ssh/id_ed25519');
    expect(s.unmappedFields, contains('Custom Future Setting'));
    expect(s.logonActions.length, 6);
    for (var i = 0; i < 5; i++) {
      expect(s.logonActions[i].maskedSecret, isTrue, reason: 'Action $i (${s.logonActions[i].expect}) must be masked');
      expect(s.logonActions[i].send, isEmpty, reason: 'Action $i must NEVER retain plaintext secret');
    }
    expect(s.logonActions[5].maskedSecret, isFalse);
    expect(s.logonActions[5].send, 'terminal length 0');

    // 2. 20,000 deeply nested <key> elements rejected cleanly (never throws StackOverflowError).
    final deepXml = '<VanDyke version="3.0">${'<key name="a">' * 20000}${'</key>' * 20000}</VanDyke>';
    final deepPlan = parseSecureCrtExport(deepXml);
    expect(deepPlan.sessions, isEmpty);
    expect(deepPlan.warnings.any((w) => w.contains('depth limit')), isTrue);
  });
}
