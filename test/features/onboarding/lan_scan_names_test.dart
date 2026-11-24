// The phone's local network scan says what it found by name and by what
// answered: names from the network itself (multicast DNS, reverse DNS), and
// the SSH server read from the line it sends first, with nothing ever sent
// to it. Hosts saved already are marked and not ticked, a router is not
// ticked by itself, and Add is the one orange button.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/onboarding/data/lan_scan_service.dart';
import 'package:zestssh/features/onboarding/lan_scan_screen.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';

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

/// A made-up home network whose scan finds four SSH servers at once.
class _DemoNetwork extends LanScanService {
  @override
  Future<LanScanScope?> resolveScope() async =>
      const LanScanScope(cidr: '192.168.10.0/24', hostCount: 254, networkName: 'Home Wi-Fi');

  @override
  Future<void> scan({
    required LanScanScope scope,
    required void Function(LanScanHit hit) onHit,
    required void Function(int scanned, int total) onProgress,
  }) async {
    onHit(const LanScanHit(host: '192.168.10.1', latencyMs: 2, banner: 'SSH-2.0-dropbear_2022.83'));
    onHit(const LanScanHit(
        host: '192.168.10.9', latencyMs: 3, banner: 'SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.5', name: 'nas.local'));
    onHit(const LanScanHit(host: '192.168.10.21', latencyMs: 3, banner: 'SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.5'));
    onHit(const LanScanHit(
        host: '192.168.10.30', latencyMs: 2, banner: 'SSH-2.0-OpenSSH_9.2p1 Debian-2+deb12u3', name: 'pihole'));
    onProgress(scope.hostCount, scope.hostCount);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));

  group('what the identification line says', () {
    test('OpenSSH and the system it names', () {
      expect(describeSshBanner('SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.5')?.summary, 'OpenSSH 9.6, Ubuntu');
      expect(describeSshBanner('SSH-2.0-OpenSSH_9.2p1 Debian-2+deb12u3')?.summary, 'OpenSSH 9.2, Debian');
      expect(describeSshBanner('SSH-2.0-OpenSSH_9.2p1 Raspbian-2+deb12u3')?.osIcon, 'raspberry_pi');
      expect(describeSshBanner('SSH-2.0-OpenSSH_for_Windows_9.5')?.summary, 'OpenSSH 9.5, Windows');
      expect(describeSshBanner('SSH-2.0-OpenSSH_9.7')?.summary, 'OpenSSH 9.7');
      expect(describeSshBanner('SSH-2.0-OpenSSH_9.7')?.osIcon, isNull);
    });

    test("what routers run is a router's guess", () {
      final dropbear = describeSshBanner('SSH-2.0-dropbear_2022.83')!;
      expect((dropbear.summary, dropbear.routerGuess, dropbear.osIcon), ('dropbear 2022.83', true, 'router'));
      expect(describeSshBanner('SSH-2.0-ROSSSH')?.routerGuess, isTrue);
      expect(describeSshBanner('SSH-2.0-Cisco-1.25')?.routerGuess, isTrue);
      expect(describeSshBanner('SSH-2.0-OpenSSH_9.6')?.routerGuess, isFalse);
    });

    test('anything else as it names itself; a line that is no SSH line, nothing', () {
      expect(describeSshBanner('SSH-2.0-libssh_0.10.6')?.summary, 'libssh 0.10.6');
      expect(describeSshBanner('HTTP/1.1 400 Bad Request'), isNull);
      expect(describeSshBanner(null), isNull);
    });
  });

  group('reading the line', () {
    test('lines before it are passed over; nothing longer than an SSH line is taken', () async {
      Stream<List<int>> of(String s) => Stream.value(utf8.encode(s));
      expect(await readSshBanner(of('Welcome\r\nSSH-2.0-OpenSSH_9.6\r\n')), 'SSH-2.0-OpenSSH_9.6');
      expect(await readSshBanner(of('${'x' * 300}\n')), isNull);
      expect(await readSshBanner(const Stream<List<int>>.empty()), isNull);
      // A line with what would disguise the text around it is cleaned.
      expect(await readSshBanner(of('SSH-2.0-Open\u202eSSH\r\n')), 'SSH-2.0-OpenSSH');
    });

    test('nothing that never sends a line holds the scan up', () async {
      final quiet = StreamController<List<int>>();
      addTearDown(quiet.close);
      final clock = Stopwatch()..start();
      expect(await readSshBanner(quiet.stream, timeout: const Duration(milliseconds: 200)), isNull);
      expect(clock.elapsedMilliseconds, lessThan(2000));
    });

    test('a probe reads the line and closes: the server is sent nothing at all', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final received = <int>[];
      final closed = Completer<void>();
      server.listen((client) {
        client.write('SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.5\r\n');
        client.listen(received.addAll, onDone: () {
          client.destroy();
          if (!closed.isCompleted) closed.complete();
        }, onError: (_) {
          if (!closed.isCompleted) closed.complete();
        });
      });
      final hit = await LanScanService(port: server.port, lookUpNames: false).probe('127.0.0.1');
      await closed.future.timeout(const Duration(seconds: 5));
      expect(hit?.banner, 'SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.5');
      expect(received, isEmpty, reason: 'reading the banner must never send anything (no version line, no sign-in)');
    });
  });

  group('names from the network', () {
    test('a multicast DNS answer for the reverse name, read through a pointer', () {
      final query = mdnsPtrQuery('192.168.10.9');
      // The question as asked, then one PTR answer whose owner points back at
      // the question's name (offset 12) and whose name is nas.local.
      final answer = BytesBuilder()
        ..add([0, 0, 0x84, 0, 0, 1, 0, 1, 0, 0, 0, 0])
        ..add(query.sublist(12))
        ..add([0xC0, 12, 0, 12, 0, 1, 0, 0, 0, 120])
        ..add([0, 11, 3, ...'nas'.codeUnits, 5, ...'local'.codeUnits, 0]);
      expect(mdnsPtrAnswer(answer.toBytes(), reverseNameOf('192.168.10.9')), 'nas.local');
      // A question, or an answer for another address, gives nothing.
      expect(mdnsPtrAnswer(query, reverseNameOf('192.168.10.9')), isNull);
      expect(mdnsPtrAnswer(answer.toBytes(), reverseNameOf('192.168.10.10')), isNull);
    });

    test('a broken reply is passed over, never read past its end or round in a loop', () {
      final loop = Uint8List.fromList([0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0xC0, 12]);
      expect(mdnsPtrAnswer(loop, 'x'), isNull);
      expect(mdnsPtrAnswer(Uint8List.fromList([0, 0, 0x84]), 'x'), isNull);
    });

    test("a router's suffix is left off a reverse DNS name", () {
      expect(cleanNetworkName('pihole.lan.', reverse: true), 'pihole');
      expect(cleanNetworkName('nas.local'), 'nas.local');
      expect(cleanNetworkName('db.example.com', reverse: true), 'db.example.com');
      expect(cleanNetworkName('  '), isNull);
    });
  });

  group('the screen', () {
    late AppDatabase db;
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });
    tearDown(() => db.close());

    Future<void> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      await tester.runAsync(() => db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
            id: 'w1',
            label: 'web-01',
            host: '192.168.10.21',
            port: const Value(22),
            createdAt: DateTime(2026, 9, 24),
            updatedAt: DateTime(2026, 9, 24),
          )));
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('home'))),
        GoRoute(path: '/scan', builder: (_, _) => LanScanScreen(service: _DemoNetwork())),
      ], initialLocation: '/');
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => false),
          databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
          orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ));
      router.push('/scan');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('lan-rescan-header')), findsNothing, reason: 'nothing to scan again yet');
      await tester.tap(find.text(l10n.networkScanStart));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('names, what answered, saved hosts marked and left out, a router not ticked, one Add button', (tester) async {
      await pump(tester);
      expect(find.text('nas.local'), findsOneWidget);
      expect(find.text('192.168.10.9 · OpenSSH 9.6, Ubuntu'), findsOneWidget);
      expect(find.text('192.168.10.30 · OpenSSH 9.2, Debian'), findsOneWidget);
      expect(find.text('dropbear 2022.83 · ${l10n.networkScanRouterGuess}'), findsOneWidget);
      // The saved host by its saved name, with no box.
      expect(find.text('web-01'), findsOneWidget);
      expect(find.text('192.168.10.21 · ${l10n.networkScanAlreadySaved}'), findsOneWidget);
      expect(find.byKey(const ValueKey('lan-saved-192.168.10.21')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('lan-hit-192.168.10.21')), matching: find.byType(Checkbox)),
          findsNothing);
      // The router is there to see, not ticked: two to add.
      expect(find.text(l10n.networkScanAddN(2)), findsOneWidget);
      expect(find.text(l10n.importPickNewCount(3)), findsOneWidget);
      expect(find.text(l10n.networkScanSavedCount(1)), findsOneWidget);
      // Scan again is in the header now, not a second big button.
      expect(find.byKey(const ValueKey('lan-rescan-header')), findsOneWidget);
      expect(find.text(l10n.networkScanRescan), findsNothing);
      expect(find.byType(FilledButton), findsOneWidget);
      expect(find.textContaining('Home Wi-Fi · 192.168.10.0/24'), findsOneWidget);

      // The Saved chip hides the saved host.
      await tester.tap(find.byKey(const ValueKey('lan-chip-saved')));
      await tester.pump();
      expect(find.text('web-01'), findsNothing);
    });

    testWidgets('Add makes the hosts ticked, named as the network names them, with the icon of what they run', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('lan-add')));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 5));
      final hosts = (await tester.runAsync(db.connectionsDao.getAll))!;
      expect({for (final h in hosts) h.host: (h.label, h.iconId)}, {
        '192.168.10.21': ('web-01', null),
        '192.168.10.9': ('nas.local', 'ubuntu'),
        '192.168.10.30': ('pihole', 'debian'),
      });
    });
  });
}
