import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/port_forward_service.dart';
import 'package:zestssh/services/socks5_service.dart';
import 'package:zestssh/ui/screens/port_forward/port_forward_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// Forwards that start once [answer] is completed, and say what they were
/// started as.
class _Forwards extends Fake implements PortForwardService {
  final started = <PortForward>[];
  final active = <String>{};
  Completer<void>? answer;

  @override
  bool isActive(String id) => active.contains(id);

  @override
  Socks5ProxyServer? getSocks5Server(String id) => null;

  @override
  Future<void> startForward(PortForward forward) async {
    if (started.any((f) => f.id == forward.id)) throw StateError('Forward ${forward.id} is already active');
    started.add(forward);
    await answer?.future;
    active.add(forward.id);
  }

  @override
  Future<void> stopForward(String id) async => active.remove(id);
}

/// A session's port forwards on a phone and a tablet, as the computer's page
/// and the start with the connection have them.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final made = DateTime(2026, 3, 4, 5, 6);
  late AppDatabase db;
  late _Forwards service;
  late ProviderContainer container;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, {String type = 'local', bool gatewayPorts = false}) async {
    debugTopSnackBarOnPhone = true;
    debugTouchLayout = true;
    addTearDown(() {
      debugTopSnackBarOnPhone = null;
      debugTouchLayout = null;
    });
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => db.close());
    service = _Forwards();
    await tester.runAsync(() async {
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
        id: 'h1',
        label: 'web-01',
        host: 'web-01.example.com',
        createdAt: made,
        updatedAt: made,
      ));
      await db.portForwardRulesDao.insertRule(PortForwardRulesCompanion.insert(
        id: 'r1',
        connectionId: 'h1',
        type: type,
        bindPort: 8080,
        remoteHost: 'localhost',
        remotePort: 80,
        label: const Value('Web'),
        gatewayPorts: Value(gatewayPorts),
        createdAt: made,
      ));
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: PortForwardScreen(portForwardService: service, connectionLabel: 'web-01', connectionId: 'h1'),
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  testWidgets('a forward other devices may reach listens on every address, and its row says so', (tester) async {
    await pump(tester, gatewayPorts: true);
    expect(find.textContaining('0.0.0.0:8080'), findsOneWidget);
    await tester.tap(find.byTooltip(en.portForwardStart));
    await settle(tester);
    expect(service.started.single.bindAddress, '0.0.0.0');
    await finish(tester);
  });

  testWidgets("one from a port on the host asks for every address of the host's", (tester) async {
    await pump(tester, type: 'remote', gatewayPorts: true);
    await tester.tap(find.byTooltip(en.portForwardStart));
    await settle(tester);
    expect(service.started.single.remoteHost, '0.0.0.0');
    expect(service.started.single.bindAddress, '127.0.0.1');
    await finish(tester);
  });

  testWidgets('one for this device alone stays on this device', (tester) async {
    await pump(tester);
    await tester.tap(find.byTooltip(en.portForwardStart));
    await settle(tester);
    expect(service.started.single.bindAddress, '127.0.0.1');
    await finish(tester);
  });

  testWidgets('Start and Stop tell what else shows which forwards run', (tester) async {
    await pump(tester);
    final shown = container.read(activeForwardIdsProvider.notifier);
    shown.state = {'as it was'};
    await tester.tap(find.byTooltip(en.portForwardStart));
    await settle(tester);
    expect(shown.state, isNot(contains('as it was')));
    shown.state = {'as it was'};
    await tester.tap(find.byTooltip(en.portForwardStop));
    await settle(tester);
    expect(shown.state, isNot(contains('as it was')));
    await finish(tester);
  });

  testWidgets('Start pressed twice starts it once, and says no failure', (tester) async {
    await pump(tester);
    service.answer = Completer();
    await tester.tap(find.byTooltip(en.portForwardStart));
    await tester.tap(find.byTooltip(en.portForwardStart), warnIfMissed: false);
    await tester.pump();
    await tester.tap(find.byTooltip(en.portForwardStart), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 100));
    expect(service.started, hasLength(1));
    expect(find.textContaining('did not start'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    service.answer!.complete();
    await settle(tester);
    expect(find.byTooltip(en.portForwardStop), findsOneWidget);
    await finish(tester);
  });

  testWidgets('an edited forward keeps when it was made, and what a computer set on it', (tester) async {
    await pump(tester, gatewayPorts: true);
    await tester.tap(find.text('Web'));
    await settle(tester);
    await tester.enterText(
        find.descendant(of: find.byKey(const ValueKey('pf-touch-name')), matching: find.byType(EditableText)), 'Web 2');
    await tester.tap(find.text(en.save));
    await settle(tester);
    final rule = (await tester.runAsync(() => db.portForwardRulesDao.getAll()))!.single;
    expect(rule.label, 'Web 2');
    expect(rule.createdAt, made);
    expect(rule.gatewayPorts, isTrue);
    await finish(tester);
  });

  testWidgets('an edit that could not be saved says so', (tester) async {
    await pump(tester);
    await tester.runAsync(() => db.customStatement('CREATE TRIGGER full BEFORE UPDATE ON port_forward_rules '
        "BEGIN SELECT RAISE(ABORT, 'disk full'); END"));
    await tester.tap(find.text('Web'));
    await settle(tester);
    await tester.enterText(
        find.descendant(of: find.byKey(const ValueKey('pf-touch-name')), matching: find.byType(EditableText)), 'Web 2');
    await tester.tap(find.text(en.save));
    await settle(tester);
    expect(find.textContaining(en.portForwardNotSaved), findsOneWidget);
    await finish(tester);
  });
}
