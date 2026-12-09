import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';

/// A connector that must never be used: a dry run that touched it would throw.
class _Forbidden implements ScriptConnector {
  var asked = 0;

  @override
  Future<ShellService> connect(ScriptHostInfo host, {bool Function()? ended, void Function(ShellService shell)? listen}) async {
    asked++;
    return _ThrowingShell();
  }
}

/// A shell that throws on anything it is asked to send.
class _ThrowingShell implements ShellService {
  @override
  Future<void> connect() => throw StateError('a dry run connected');
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) => throw StateError('a dry run sent ${data.length} bytes');
  @override
  void resize(int width, int height) => throw StateError('a dry run resized');
  @override
  bool get isConnected => false;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => true;
}

/// The dry run (5.0, step 1): it opens nothing and sends nothing, and gives the list of what the
/// script would have done, in order, with the host each step was for.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = DateTime(2026, 11, 22);
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'i1', label: 'deploy key', username: 'deploy', authMethod: 'password', createdAt: at,
        updatedAt: Value(at), passwordRef: const Value('vault:pw-hunter2')));
    await db.into(db.connectionGroups).insert(ConnectionGroupsCompanion.insert(id: 'g1', name: 'Web', createdAt: at));
    for (final (id, label, host, protocol) in const [
      ('h1', 'web-01', '10.50.0.11', 'ssh'),
      ('h2', 'db-01', '10.50.0.21', 'ssh'),
      ('h3', 'old-switch', '10.50.0.99', 'telnet'),
    ]) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(id: id, label: label, host: host, createdAt: at, updatedAt: at)
          .copyWith(
        protocol: Value(protocol),
        identityId: Value(id == 'h1' ? 'i1' : null),
        groupId: Value(id == 'h1' ? 'g1' : null),
        startupCommand: const Value('export TOKEN=s3cret-token'),
        note: const Value('the root password is hunter2'),
      ));
    }
    await db.connectionTagsDao.setTagsForConnection('h1', ['prod', 'nginx']);
  });

  tearDown(() => db.close());

  test("the host list is the person's own hosts, with nothing secret in it", () async {
    final hosts = await TreeScriptHosts(db).list();
    expect([for (final h in hosts) h.id]..sort(), ['h1', 'h2', 'h3']);
    final web = hosts.firstWhere((h) => h.id == 'h1');
    expect(web.toJson(), {
      'id': 'h1',
      'name': 'web-01',
      'address': '10.50.0.11',
      'port': 22,
      'user': 'deploy',
      'protocol': 'ssh',
      'group': 'Web',
      'tags': ['nginx', 'prod'],
    });
    final text = hosts.map((h) => h.toJson()).toString();
    for (final secret in ['hunter2', 's3cret', 'vault:', 'TOKEN']) {
      expect(text, isNot(contains(secret)));
    }
  });

  // 5.4: the user a script is told a host signs in as is the host's own user name where it has one.
  test("a host's user is the one it signs in as: its own user name above its key's", () async {
    Future<String?> userOf(String? username) async {
      await (db.update(db.connections)..where((c) => c.id.equals('h1')))
          .write(ConnectionsCompanion(username: Value(username)));
      return (await TreeScriptHosts(db).list()).firstWhere((h) => h.id == 'h1').user;
    }

    expect(await userOf(null), 'deploy', reason: "none named: its key's, as before");
    expect(await userOf('ops'), 'ops');
    expect(await userOf(''), 'deploy', reason: 'taken away: none');
  });

  test('a dry run opens nothing, sends nothing, and lists every step in order with its host', () async {
    final connector = _Forbidden();
    final dry = DryRunScriptHost(TreeScriptHosts(db));
    // The real host of the same hosts, so the test proves which one ran: it would throw.
    final real = SshScriptHost(hosts: TreeScriptHosts(db), connector: connector);
    final r = await ScriptRunner().start('''
const [web] = await zest.hosts.list({ query: 'prod' });
const s = await zest.session.open(web.id);
await s.waitFor(/[\$#] \$/m);
await s.send('sudo systemctl restart nginx\\n');
const done = await s.run('rm -rf /tmp/build-cache', { timeoutMs: 20000 });
await zest.sleep(600);
await zest.log('restarted on ' + web.name);
await s.close();
done.exitCode
''', dry).done;
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, 0);
    expect(connector.asked, 0, reason: 'the dry run never asked for a connection');
    expect(real.openSessions, 0);
    expect([for (final s in dry.steps) s.call], [
      'hosts.list', 'session.open', 'session.waitFor', 'session.send', 'session.run', 'sleep', 'log', 'session.close',
    ]);
    final byCall = {for (final s in dry.steps) s.call: s};
    for (final call in ['session.open', 'session.waitFor', 'session.send', 'session.run', 'session.close']) {
      expect(byCall[call]!.hostId, 'h1', reason: call);
      expect(byCall[call]!.hostName, 'web-01', reason: call);
    }
    expect(byCall['session.send']!.detail, {'text': 'sudo systemctl restart nginx\n'});
    expect(byCall['session.run']!.detail, {'command': 'rm -rf /tmp/build-cache', 'timeoutMs': 20000});
    expect(byCall['session.waitFor']!.detail['pattern'], r'/[$#] $/m');
    expect(byCall['sleep']!.detail, {'ms': 600});
    expect(byCall['hosts.list']!.hostId, isNull);
  });

  // The second review's 4: the plan's dangerous command check ran on the app's own thread for
  // every step, as long as it took; it has a budget now, past which a step is marked flagged
  // unchecked (and is asked about when the run reaches it).
  test('the plan checks within its budget; past it, a step that types anything is marked flagged', () {
    const ok = ScriptRunResult(status: ScriptRunStatus.ok);
    final steps = [
      for (var i = 0; i < 3; i++)
        DryRunStep('session.run', hostId: 'h1', hostName: 'web-01', detail: {'command': 'echo $i'}),
      const DryRunStep('session.send', hostId: 'h1', hostName: 'web-01', detail: {'text': '\n'}),
    ];
    expect([for (final s in ScriptPlan.of(steps, ok).steps) s.flagged], [false, false, false, false]);
    expect([for (final s in ScriptPlan.of(steps, ok, checkBudget: Duration.zero).steps) s.flagged],
        [true, true, true, false]);
  });

  // A security review: the plan listed 200 steps, each cut at 400 characters, and a run was
  // held to every step, whole.
  test('C3: a run is held to the steps the plan shows; one past them, or one the dry run cut, is asked when reached',
      () {
    const ok = ScriptRunResult(status: ScriptRunStatus.ok);
    final cut = '${'x' * kDryRunStepKept} [cut]';
    final steps = [
      for (var i = 0; i < kScriptPlanShown + 3; i++)
        DryRunStep('session.run', hostId: 'h1', hostName: 'web-01', detail: {'command': 'echo $i'}),
      DryRunStep('session.send', hostId: 'h1', hostName: 'web-01', detail: {'text': cut}),
    ];
    final plan = ScriptPlan.of(steps, ok);
    expect(plan.shown, hasLength(kScriptPlanShown + 1), reason: 'the first 200, and the cut one (asked about)');
    expect(plan.holds('h1', 'echo 0', runs: true), isTrue);
    expect(plan.holds('h1', 'echo ${kScriptPlanShown + 1}', runs: true), isFalse, reason: 'counted, never shown');
    expect(plan.steps.last.flagged, isTrue, reason: 'the dry run cut it');
    expect([for (final s in plan.askedWhenReached) s.text], [cut]);
  });

  test('a plan of 10,000 steps of 4,096 characters each is made in about its budget', () {
    final text = 'rm -rf /var/lib/old-backups; ' * 141;
    final steps = [
      for (var i = 0; i < 10000; i++)
        DryRunStep('session.run', hostId: 'h1', hostName: 'web-01', detail: {'command': '$text$i'}),
    ];
    final clock = Stopwatch()..start();
    final plan = ScriptPlan.of(steps, const ScriptRunResult(status: ScriptRunStatus.ok));
    expect(clock.elapsed, lessThan(const Duration(milliseconds: 1500)));
    expect(plan.steps, hasLength(10000));
    expect(plan.steps.every((s) => s.flagged), isTrue);
  });

  test('a dry run says the same for an unknown host as a real run would', () async {
    final dry = DryRunScriptHost(TreeScriptHosts(db));
    final r = await ScriptRunner().start(
        "try { await zest.session.open('nope'); } catch (e) { e.code }", dry).done;
    expect(r.value, 'unknown_host');
  });

  test('the real host would have sent: what the dry run listed is what it does', () async {
    // The same script against the real host and the throwing connector: it reaches the shell and
    // throws there, which the dry run never did.
    final connector = _Forbidden();
    final real = SshScriptHost(hosts: TreeScriptHosts(db), connector: connector);
    final r = await ScriptRunner()
        .start("const s = await zest.session.open('h1');\nawait s.send('x');", real)
        .done;
    expect(connector.asked, 1);
    expect(r.status, ScriptRunStatus.error);
    expect(r.error!.name, 'ZestError');
    expect(real.openSessions, 0, reason: 'what the run opened is closed when it ends');
  });
}
