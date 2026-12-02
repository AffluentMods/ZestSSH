import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart' show TreeSpace;
import 'package:zestssh/features/run/run_client.dart';
import 'package:zestssh/features/scripting/saved_host_connector.dart';
import 'package:zestssh/features/scripting/script_host.dart' show ScriptHostInfo;
import 'package:zestssh/features/scripting/ssh_script_host.dart' show ScriptConnectFailure;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

/// One sign-in for what no terminal shows (5.0, step 4.3): a script's session and automation's
/// command both sign in through SavedHostScriptConnector, in your Tree whatever space is on screen,
/// as a session to the host would (openRunClient), with nobody there by the rule of such a run; a
/// script's with a shell and never the agent, a task's with no shell and the agent as the host
/// says. And the key check a run with nobody there makes before it opens anything.

/// What a sign-in was asked for.
typedef _Asked = ({Object? space, bool unattended, bool withShell, bool forwardAgent, bool told});

class _Sessions implements ActiveSessionsNotifier {
  final asked = <_Asked>[];

  @override
  Future<RunClient> openRunClient(Connection connection,
      {ConnectionLogCallback? onLog,
      bool unattended = false,
      Object? space,
      bool withShell = false,
      bool Function()? ended,
      void Function(SshService ssh)? beforeConnect,
      bool forwardAgent = true}) async {
    asked.add((space: space, unattended: unattended, withShell: withShell, forwardAgent: forwardAgent, told: onLog != null));
    throw StateError('signed in to nothing');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  final at = DateTime.utc(2026, 11, 23);

  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<Connection> host(String id, {String? key}) async {
    await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
        id: id, label: 'web-$id', host: '10.50.0.$id', identityId: Value(key), createdAt: at, updatedAt: at));
    return (await db.connectionsDao.getById(id))!;
  }

  Future<void> key(String id, {required bool unattended}) => db.into(db.identities).insert(IdentitiesCompanion.insert(
      id: id, label: 'key $id', username: 'deploy', authMethod: 'publicKey', createdAt: at,
      allowUnattended: Value(unattended)));

  test("a task's command and a script's session sign in the one way, each as its run needs", () async {
    final web = await host('11');
    final sessions = _Sessions();
    for (final unattended in [false, true]) {
      final connector = SavedHostScriptConnector(db: db, sessions: sessions, unattended: unattended);
      await expectLater(connector.signIn(web, onLog: (_) {}), throwsStateError, reason: "the sign-in's own failure");
      await expectLater(
          connector.connect(const ScriptHostInfo(id: '11', name: 'web-11', address: '10.50.0.11', port: 22, protocol: 'ssh')),
          throwsA(isA<ScriptConnectFailure>()),
          reason: 'a script reads it as connect_failed');
    }
    expect(sessions.asked, [
      (space: const TreeSpace(), unattended: false, withShell: false, forwardAgent: true, told: true),
      (space: const TreeSpace(), unattended: false, withShell: true, forwardAgent: false, told: false),
      (space: const TreeSpace(), unattended: true, withShell: false, forwardAgent: true, told: true),
      (space: const TreeSpace(), unattended: true, withShell: true, forwardAgent: false, told: false),
    ]);
  });

  test('with nobody there: the first host whose key is not allowed, before anything opens', () async {
    await key('ok', unattended: true);
    await key('no', unattended: false);
    await host('1');
    await host('2', key: 'ok');
    await host('3', key: 'no');
    await host('4', key: 'gone');
    expect(await keyNotAllowedUnattended(db, ['1', '2', '4']), isNull,
        reason: 'no saved key (its sign-in judges), a key allowed, a key not on this device');
    expect((await keyNotAllowedUnattended(db, ['1', '2', '3']))?.label, 'key no');
    expect(await keyNotAllowedUnattended(db, ['missing']), isNull);
  });
}
