// PuTTY's import as a dialog: each session with how it signs in (its key file
// found, not found, or a password), the ones already saved (the same address,
// port and user) marked and left unticked so that importing twice makes no
// copies, Compatibility mode ticked per host where its PuTTY settings call
// for older algorithms (no longer one box for all), and the group the hosts go
// into.

import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/cloud_import/putty_sessions.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/ui/screens/import/putty_import_screen.dart';

class _NoOrchards implements OrchardDatabaseStorage {
  @override
  Future<bool> exists(String orchardId) async => false;

  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async => throw StateError('no Orchard here');

  @override
  Future<void> delete(String orchardId) async {}

  @override
  Future<List<String>> list() async => const [];
}

/// A made-up key without a passphrase, and the same with one (the PPK test's).
const _plainPpk = '''PuTTY-User-Key-File-3: ssh-ed25519
Encryption: none
Comment: demo@northwind.example
Public-Lines: 2
AAAAC3NzaC1lZDI1NTE5AAAAIHm1Vi6P5lT5QHixEuipi6eQH4U65pW+1+DjkQut
BJZk
Private-Lines: 1
AAAAIAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8g
Private-MAC: d64971abf36b2d12b887a9cb86d9ada74a5d02dc93aec493275a9b52705f4d70
''';
const _lockedPpk = '''PuTTY-User-Key-File-3: ssh-ed25519
Encryption: aes256-cbc
Comment: demo@northwind.example
Public-Lines: 2
AAAAC3NzaC1lZDI1NTE5AAAAIHm1Vi6P5lT5QHixEuipi6eQH4U65pW+1+DjkQut
BJZk
Key-Derivation: Argon2id
Argon2-Memory: 1024
Argon2-Passes: 3
Argon2-Parallelism: 1
Argon2-Salt: 404142434445464748494a4b4c4d4e4f
Private-Lines: 1
BTQP6Gmu99rIQLq8JDbwjdp6+o026Exu4IlUh66nuZlPXn7hyGt3XbTkJEOM8nPn
Private-MAC: 255ad71837fe334e525131f365122c3aab5421a1e0c7ceae4ed88fedb59d730a
''';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));

  group("reading PuTTY's settings", () {
    // As `reg query` prints one session's key.
    const regOutput = '''
HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\edge-router
    Present    REG_DWORD    0x1
    HostName    REG_SZ    admin@192.168.20.1
    PortNumber    REG_DWORD    0x8ae
    Protocol    REG_SZ    ssh
    UserName    REG_SZ
    PublicKeyFile    REG_SZ    C:\\Users\\alex\\keys\\edge.ppk
    Cipher    REG_SZ    aes,chacha20,aesgcm,3des,WARN,des,blowfish,arcfour
    KEX    REG_SZ    ecdh,dh-gex-sha1,dh-group14-sha1,rsa,WARN,dh-group1-sha1
    BugHMAC2    REG_DWORD    0x0
''';

    test("a session's address, port (a DWORD in hex), user and key file", () {
      final s = puttySessionFromValues('edge-router', puttyRegValues(regOutput))!;
      expect(s.host, '192.168.20.1');
      // 0x8ae: it was read as 22 before, as "0x8ae" is no decimal number.
      expect(s.port, 2222);
      expect(s.user, 'admin');
      expect(s.keyFile, r'C:\Users\alex\keys\edge.ppk');
      expect(s.keyFileName, 'edge.ppk');
      // PuTTY's own defaults: nothing old above the warning line.
      expect(s.oldServer, isFalse);
    });

    test('older algorithms moved above the warning line, or an old server workaround forced on, mean an old server', () {
      expect(puttyWantsOldAlgorithms(const {'Cipher': 'aes,blowfish,WARN,des,arcfour'}), isTrue);
      expect(puttyWantsOldAlgorithms(const {'KEX': 'dh-group1-sha1,ecdh,WARN'}), isTrue);
      expect(puttyWantsOldAlgorithms(const {'BugRSAPad2': '0x2'}), isTrue);
      expect(puttyWantsOldAlgorithms(const {'BugRSAPad2': '0x1', 'Cipher': 'aes,3des,WARN,des'}), isFalse);
      expect(puttyWantsOldAlgorithms(const {}), isFalse);
    });

    test('serial, raw and rlogin sessions are left out; Telnet comes in as Telnet', () {
      expect(puttySessionFromValues('console', const {'HostName': 'COM3', 'Protocol': 'serial'}), isNull);
      expect(puttySessionFromValues('raw', const {'HostName': '192.168.10.5', 'Protocol': 'raw'}), isNull);
      final telnet = puttySessionFromValues('switch', const {'HostName': '192.168.10.2', 'Protocol': 'telnet'})!;
      expect((telnet.protocol, telnet.port), ('telnet', 23));
    });
  });

  group("a session's key file", () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('putty_keys_'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<PuttySignIn> stateOf(String? path) => puttyKeyState(PuttySession(name: 'x', host: '192.168.10.9', keyFile: path));

    test('found, found with a passphrase, not found, none', () async {
      final plain = File('${dir.path}${Platform.pathSeparator}ci.ppk')..writeAsStringSync(_plainPpk);
      final locked = File('${dir.path}${Platform.pathSeparator}nas.ppk')..writeAsStringSync(_lockedPpk);
      expect(await stateOf(plain.path), PuttySignIn.keyFound);
      expect(await stateOf(locked.path), PuttySignIn.keyLocked);
      expect(await stateOf('${dir.path}${Platform.pathSeparator}gone.ppk'), PuttySignIn.keyMissing);
      expect(await stateOf(null), PuttySignIn.password);
    });

    test('noting how it signs in keeps the rest of the session: its proxy, and the note of one not taken', () {
      const proxy = ProxySetting(kind: ProxyKind.socks5, host: '10.50.0.2', port: 1080);
      const read = PuttySession(
          name: 'behind-proxy', host: '192.168.10.30', user: 'deploy', proxy: proxy, proxyNote: 'PuTTY proxy: SOCKS4');
      final noted = read.withSignIn(PuttySignIn.keyFound);
      expect(noted.signIn, PuttySignIn.keyFound);
      expect(noted.proxy, proxy, reason: 'imported with no proxy, it would be dialled directly');
      expect(noted.proxyNote, 'PuTTY proxy: SOCKS4');
    });

    test('a key file on a network share is never opened', () async {
      expect(await stateOf(r'\\fileserver\keys\edge.ppk'), PuttySignIn.keyAway);
    }, skip: !Platform.isWindows);

    test('a key found is converted to the OpenSSH format on import', () async {
      final plain = File('${dir.path}${Platform.pathSeparator}ci.ppk')..writeAsStringSync(_plainPpk);
      final pem = await puttyKeyPem(PuttySession(name: 'x', host: 'h', keyFile: plain.path, signIn: PuttySignIn.keyFound));
      expect(pem, contains('BEGIN OPENSSH PRIVATE KEY'));
      final none = await puttyKeyPem(PuttySession(name: 'x', host: 'h', keyFile: plain.path, signIn: PuttySignIn.keyLocked));
      expect(none, isNull);
    });
  });

  test('the same host already saved: the same address (in any case), port and user; a user one of them leaves out matches any',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final at = DateTime(2026, 9, 24);
    await db.into(db.identities).insert(
        IdentitiesCompanion.insert(id: 'i1', label: 'deploy', username: 'deploy', authMethod: 'password', createdAt: at));
    for (final (id, host, identity) in const [('c1', '192.168.10.21', 'i1'), ('c2', 'nas.example.com', null)]) {
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: id, label: id, host: host, identityId: Value(identity), createdAt: at, updatedAt: at));
    }
    final list = await db.connectionsDao.watchAllWithDetails().first;
    String? here(PuttySession s) => puttySessionHere(s, list)?.connection.id;
    expect(here(const PuttySession(name: 'a', host: '192.168.10.21', user: 'deploy')), 'c1');
    expect(here(const PuttySession(name: 'b', host: '192.168.10.21', user: 'root')), isNull);
    expect(here(const PuttySession(name: 'c', host: '192.168.10.21', port: 2222, user: 'deploy')), isNull);
    expect(here(const PuttySession(name: 'd', host: '192.168.10.21')), 'c1');
    expect(here(const PuttySession(name: 'e', host: 'NAS.example.com', user: 'admin')), 'c2');
  });

  group('the dialog', () {
    late AppDatabase db;
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });
    tearDown(() => db.close());

    const sessions = [
      PuttySession(name: 'build-runner', host: '192.168.10.50', user: 'ci'),
      PuttySession(name: 'edge-router', host: '192.168.20.1', port: 2222, user: 'admin'),
      PuttySession(name: 'old-nas', host: '192.168.10.9', user: 'root', oldServer: true),
      PuttySession(name: 'web-01', host: '192.168.10.21', user: 'deploy'),
    ];

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => false),
          databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
          orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () => showPuttyImport(c, debugSessions: sessions),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('go'));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> import(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('putty-import')));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 5));
    }

    testWidgets('a host saved already is marked and left unticked, with no box', (tester) async {
      await tester.runAsync(() => db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
            id: 'w1',
            label: 'web-01',
            host: '192.168.10.21',
            port: const Value(22),
            createdAt: DateTime(2026, 9, 24),
            updatedAt: DateTime(2026, 9, 24),
          )));
      await open(tester);
      expect(find.text(l10n.puttyImpTitle), findsOneWidget);
      expect(find.text(l10n.puttyImpHereAs('web-01')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('putty-row-3')), matching: find.byType(Checkbox)), findsNothing);
      expect(find.text(l10n.puttyImpSelected(3)), findsOneWidget);
      expect(find.text(l10n.cloudImpImportN(3)), findsOneWidget);
      // Each says how it signs in; the old one says so.
      expect(find.descendant(of: find.byKey(const ValueKey('putty-signin-0')), matching: find.text(l10n.puttyImpPassword)),
          findsOneWidget);
      expect(find.byKey(const ValueKey('putty-old-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('putty-old-0')), findsNothing);

      // The chips hide what they name.
      await tester.tap(find.byKey(const ValueKey('putty-chip-here')));
      await tester.pump();
      expect(find.byKey(const ValueKey('putty-row-3')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('putty-chip-new')));
      await tester.pump();
      expect(find.byKey(const ValueKey('putty-row-0')), findsNothing);
    });

    testWidgets('imports into the group named for PuTTY, with users and Compatibility mode per host; twice makes no copies',
        (tester) async {
      await open(tester);
      // The old server's box is ticked; untick it for nothing, tick it back.
      await tester.tap(find.byKey(const ValueKey('putty-compat-2')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('putty-compat-2')));
      await tester.pump();
      // Leave edge-router out.
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('putty-row-1')), matching: find.byType(Checkbox)));
      await tester.pump();
      expect(find.text(l10n.cloudImpImportN(3)), findsOneWidget);
      await import(tester);

      final hosts = (await tester.runAsync(() => db.connectionsDao.watchAllWithDetails().first))!;
      final groups = (await tester.runAsync(() => db.connectionGroupsDao.watchAll().first))!;
      expect(groups.map((g) => g.name), [l10n.puttyImpGroupName]);
      expect({for (final h in hosts) h.connection.label: h.connection.compatibilityMode},
          {'build-runner': false, 'old-nas': true, 'web-01': false});
      expect({for (final h in hosts) h.connection.label: h.identity?.username},
          {'build-runner': 'ci', 'old-nas': 'root', 'web-01': 'deploy'});
      expect(hosts.every((h) => h.connection.groupId == groups.single.id), isTrue);

      // Again: the three are here now, and only edge-router is new.
      await open(tester);
      expect(find.text(l10n.puttyImpSelected(1)), findsOneWidget);
      expect(find.text(l10n.importPickHereCount(3)), findsOneWidget);
      await import(tester);
      final after = (await tester.runAsync(() => db.connectionsDao.watchAllWithDetails().first))!;
      expect(after.map((h) => h.connection.label).toList()..sort(), ['build-runner', 'edge-router', 'old-nas', 'web-01']);
      // Into the same group, not a second one of that name.
      final groupsAfter = (await tester.runAsync(() => db.connectionGroupsDao.watchAll().first))!;
      expect(groupsAfter, hasLength(1));
    });
  });
}
