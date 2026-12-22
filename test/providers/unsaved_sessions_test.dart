// Hosts opened and never saved (a Quick connect, this device's own terminal)
// open again (Reconnect), beside themselves (Duplicate) and in a split, as
// they were opened; a session of a host's files alone opens its files again;
// and tabs closed with Undo close when the window that asked is gone.

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/local_terminal.dart';
import 'package:zestssh/features/hosts/quick_target.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart' show finalizePendingCloses;

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// No way to any host: a session is made, and reaches nothing.
class _NoWay implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));

  late ProviderContainer container;
  late AppDatabase db;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      connectionResolverProvider.overrideWithValue(_NoWay()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(workTabsProvider);
  });

  tearDown(() async {
    await container.read(activeSessionsProvider.notifier).endAllSessions();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    container.dispose();
    await db.close();
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  Map<String, SessionState> state() => container.read(activeSessionsProvider);

  // Port 9 of this computer: nothing listens there.
  Connection quick() => quickConnectionOf(const QuickTarget(user: 'dana', host: '127.0.0.1', port: 9, portTyped: true));

  for (final (name, make) in [
    ('a Quick connect', quick),
    ("this device's own terminal", () => localTerminalConnection(l10n)),
  ]) {
    test('$name: Duplicate, a split and Reconnect open it as it was', () async {
      final host = make();
      final id = sessions().startSession(host, space: const TreeSpace());
      expect((await sessions().hostOfSession(id))?.host, host.host, reason: 'what a split opens');

      final beside = await sessions().openLike(id);
      expect(beside, isNotNull);
      expect(beside, isNot(id));
      expect(state()[beside]!.connectionId, host.id);

      final again = await sessions().openAgain(id);
      expect(again, isNotNull);
      expect(state()[again]!.connectionId, host.id);
      expect(state()[again]!.connectionLabel, host.label);
    });
  }

  test("Reconnect of a session of a host's files alone opens its files, not a terminal", () async {
    final at = DateTime(2026, 12, 21);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
        id: 'h1', label: 'web-01', host: '127.0.0.1', port: const Value(9), createdAt: at, updatedAt: at));
    final id = sessions().startFilesOnly((await db.connectionsDao.getById('h1'))!, space: const TreeSpace());
    expect(sessions().isFilesOnly(id), isTrue);
    final again = await sessions().openAgain(id);
    expect(again, isNotNull);
    expect(sessions().isFilesOnly(again!), isTrue);
  });

  test('tabs closed with Undo close through the scope, with no window left to ask', () async {
    final id = sessions().startSession(quick(), space: const TreeSpace());
    final tabs = container.read(workTabsProvider.notifier);
    tabs.onSessionCreated(id);
    final tab = container.read(workTabsProvider).tabs.firstWhere((t) => t.sessionIds.contains(id));
    tabs.markPendingClose(tab.id);
    finalizePendingCloses(container.read, {tab.id: [id]});
    expect(container.read(workTabsProvider).tabs.where((t) => t.id == tab.id), isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(state()[id]?.status, anyOf(isNull, SessionStatus.disconnected));
  });
}
