import 'dart:async';

import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/daos/identities_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart' show Space;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/screens/home/widgets/quick_connect_bar.dart';
import 'package:zestssh/ui/widgets/button_spinner.dart';
import 'package:zestssh/ui/widgets/zest_pane_footer.dart';

/// Save and Quick connect turn off at once, on the first press (before any
/// await), so a second press while the first still works starts nothing; and
/// the busy spinner shows only after 200 ms, so a quick one does not flash it.
/// Made-up hosts.

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  final asked = <String>[];

  @override
  String startSession(
    Connection connection, {
    bool allowDuplicate = false,
    String? usernameOverride,
    String? initialCommand,
    String? asAccount,
    bool unattended = false,
    Space? space,
  }) {
    asked.add(connection.host);
    return 'session-${asked.length}';
  }
}

class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan(super.pro);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Keys that answer only when the test lets them (a slow disk).
class _SlowKeys extends IdentitiesDao {
  _SlowKeys(super.db, this.gate);

  final Completer<void> gate;
  int asked = 0;

  @override
  Future<List<Identity>> getAll() async {
    asked++;
    await gate.future;
    return super.getAll();
  }
}

/// A host's save that ends only when the test lets it.
class _SlowCrud implements ConnectionCrudNotifier {
  _SlowCrud(this.gate);

  final Completer<void> gate;
  int updates = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #update) {
      updates++;
      return gate.future;
    }
    return super.noSuchMethod(invocation);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final at = DateTime(2026, 12, 8);
  late AppDatabase db;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    debugHostFormOnComputer = null;
    try {
      await db.close();
    } catch (_) {}
  });

  group('the phone quick connect bar', () {
    Future<(_Sessions, _SlowKeys)> pump(WidgetTester tester, Completer<void> gate) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Column(children: [QuickConnectBar()]))),
        GoRoute(path: '/terminal/:id', builder: (_, _) => const Scaffold(body: Text('terminal'))),
      ]);
      addTearDown(router.dispose);
      final keys = _SlowKeys(db, gate);
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
        activeSessionsProvider.overrideWith(_Sessions.new),
        identitiesDaoProvider.overrideWithValue(keys),
        isProProvider.overrideWith((ref) => _Plan(true)),
      ]);
      addTearDown(c.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ));
      await tester.pumpAndSettle();
      return (c.read(activeSessionsProvider.notifier) as _Sessions, keys);
    }

    testWidgets('two quick presses connect once; the spinner is not there at 100 ms and is at 300 ms', (tester) async {
      final gate = Completer<void>();
      final (sessions, keys) = await pump(tester, gate);
      await tester.enterText(find.byType(TextField), 'ops@192.168.10.5');
      final go = find.byKey(const ValueKey('quick-connect-go'));
      // Two presses of Go and an Enter, with no frame between them.
      await tester.tap(go);
      await tester.tap(go);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ButtonSpinner), findsNothing, reason: 'a quick one never flashes it');
      expect(tester.widget<IconButton>(go).onPressed, isNull, reason: 'off at once');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(ButtonSpinner), findsOneWidget, reason: 'there at 300 ms');
      gate.complete();
      await tester.pumpAndSettle();
      expect(keys.asked, 1, reason: 'one connect started');
      expect(sessions.asked, ['192.168.10.5'], reason: 'one session');
    });

    testWidgets('a quick connect never shows the spinner', (tester) async {
      final gate = Completer<void>()..complete();
      final (sessions, _) = await pump(tester, gate);
      await tester.enterText(find.byType(TextField), 'ops@192.168.10.6');
      await tester.tap(find.byKey(const ValueKey('quick-connect-go')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(ButtonSpinner), findsNothing);
      await tester.pumpAndSettle();
      expect(sessions.asked, ['192.168.10.6']);
    });
  });

  group('the host form Save', () {
    testWidgets('two quick presses save once; the spinner is not there at 100 ms and is at 300 ms', (tester) async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
      messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
          MockStreamHandler.inline(onListen: (arguments, events) {}));
      tester.view.physicalSize = const Size(1300, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h-web', label: 'web-01', host: '192.168.10.20', createdAt: at, updatedAt: at));
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final gate = Completer<void>();
      final crud = _SlowCrud(gate);
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
        connectionCrudProvider.overrideWithValue(crud),
        isProProvider.overrideWith((ref) => _Plan(true)),
      ]);
      addTearDown(c.dispose);
      debugHostFormOnComputer = true;
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(body: ConnectionEditScreen(connectionId: 'h-web', inDialog: true, onClose: () {})),
        ),
      ));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      final label = find.byWidgetPredicate((w) => w is EditableText && w.controller.text == 'web-01');
      await tester.enterText(label.first, 'web-02');
      await tester.pump();
      expect(tester.widget<ZestPaneFooter>(find.byType(ZestPaneFooter)).saveEnabled, isTrue);
      // Two presses with no frame between them.
      final footer = tester.widget<ZestPaneFooter>(find.byType(ZestPaneFooter));
      footer.onSave!();
      footer.onSave!();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<ZestPaneFooter>(find.byType(ZestPaneFooter)).saveBusy, isFalse,
          reason: 'no spinner at 100 ms');
      expect(tester.widget<ZestPaneFooter>(find.byType(ZestPaneFooter)).saveEnabled, isFalse, reason: 'off at once');
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.widget<ZestPaneFooter>(find.byType(ZestPaneFooter)).saveBusy, isTrue, reason: 'spinner at 300 ms');
      expect(crud.updates, 1, reason: 'one save');
      gate.complete();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(crud.updates, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(hours: 1));
    });
  });
}
