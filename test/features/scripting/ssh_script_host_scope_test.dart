import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';

import 'script_test_support.dart';

/// A run's hosts are its scope (and an AI app's around it), read again at every call: a host the
/// person takes out of it while a session to it is open can no longer be typed into or read, its
/// session is closed, and closing it stays possible. Made-up hosts.
void main() {
  ScriptCall c(String name) => kScriptApiByName[name]!;

  late ScriptedShell shell;
  late SshScriptHost host;
  late String session;
  // The app's scope, as the person sets it (read at every call).
  late HostScope scope;
  final asked = <ScriptCommandQuestion>[];
  // What a question is answered with (or what happens as it comes up).
  late FutureOr<bool?> Function(ScriptCommandQuestion q) answer;

  setUp(() async {
    asked.clear();
    answer = (_) => true;
    scope = HostScope.hosts(const ['h1']);
    shell = ScriptedShell()..onLine = answerRun;
    host = SshScriptHost(
      hosts: ScopedHostDirectory(TestHosts(const [kWeb]), () => scope),
      connector: TestConnector((_) async => shell),
      approvals: ScriptApprovals(
        ask: (q) async {
          asked.add(q);
          return answer(q);
        },
        askEveryCommand: true,
        gap: Duration.zero,
      ),
      secrets: (name) async => 'made-up-password',
    );
    session = ((await host.call(c('session.open'), {'hostId': 'h1'})) as Map)['session'] as String;
    shell.print(kPrompt);
  });

  tearDown(() => host.runEnded());

  Matcher outOfScope() => throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'out_of_scope'));

  test('the scope changed to none: send, run, a secret, waits and reads are refused, and the session is closed',
      () async {
    await host.call(c('session.send'), {'session': session, 'text': 'echo one\n'});
    expect(shell.typed, ['echo one\r'], reason: 'allowed while the host is in scope');

    scope = const HostScope.none();
    await expectLater(host.call(c('session.read'), {'session': session, 'lines': 5}), outOfScope());
    expect(shell.disconnected, isTrue, reason: 'its session is closed');
    expect(host.openSessions, 0);
    // Every other call on it: it is gone.
    for (final (name, args) in <(String, Map<String, Object?>)>[
      ('session.send', {'session': session, 'text': 'uptime\n'}),
      ('session.run', {'session': session, 'command': 'uptime'}),
      ('session.sendSecret', {'session': session, 'name': 'deploy'}),
      ('session.waitFor', {'session': session, 'pattern': const ScriptPattern.text('\$'), 'timeoutMs': 100}),
      ('session.next', {'session': session}),
    ]) {
      await expectLater(host.call(c(name), args), throwsA(isA<ScriptCallError>()), reason: name);
    }
    expect(shell.typed, ['echo one\r'], reason: 'nothing more typed');
    // Closing it stays possible (no error).
    await host.call(c('session.close'), {'session': session});
  });

  test('each call is refused on its own where the scope changes before it', () async {
    for (final (name, args) in <(String, Map<String, Object?>)>[
      ('session.send', {'text': 'uptime\n'}),
      ('session.run', {'command': 'uptime'}),
      ('session.sendSecret', {'name': 'deploy'}),
      ('session.read', {'lines': 5}),
      ('session.waitFor', {'pattern': const ScriptPattern.text('\$'), 'timeoutMs': 100}),
      ('session.next', <String, Object?>{}),
      ('session.take', {'to': 0}),
    ]) {
      scope = HostScope.hosts(const ['h1']);
      shell = ScriptedShell()..onLine = answerRun;
      final s = ((await host.call(c('session.open'), {'hostId': 'h1'})) as Map)['session'] as String;
      scope = const HostScope.none();
      await expectLater(host.call(c(name), {'session': s, ...args}), outOfScope(), reason: name);
      expect(shell.typed, isEmpty, reason: name);
      expect(shell.disconnected, isTrue, reason: name);
    }
  });

  test('taken out of scope while a command was asked about: the yes types nothing', () async {
    answer = (_) {
      scope = const HostScope.none();
      return true;
    };
    await expectLater(host.call(c('session.send'), {'session': session, 'text': 'uptime\n'}), outOfScope());
    expect(asked, hasLength(1));
    expect(shell.typed, isEmpty);
    expect(shell.disconnected, isTrue);
  });

  test('taken out of scope while a command ran: its output is not given', () async {
    shell.onLine = (s, line) {
      // The person changes the scope as the command runs.
      scope = const HostScope.none();
      answerRun(s, line, output: 'secret output\r\n');
    };
    await expectLater(host.call(c('session.run'), {'session': session, 'command': 'cat notes', 'timeoutMs': 2000}),
        outOfScope());
    expect(shell.typed, hasLength(1), reason: 'typed while it was in scope');
  });

  test('a scope of groups: a host moved out of the group is out of scope', () async {
    const grouped = [
      ScriptHostInfo(id: 'h1', name: 'web-01', address: '192.168.10.11', port: 22, protocol: 'ssh', groupId: 'g1'),
    ];
    var hosts = grouped;
    final s2 = ScriptedShell()..onLine = answerRun;
    final h = SshScriptHost(
      hosts: ScopedHostDirectory(_Live(() => hosts), () => HostScope.groups(const ['g1'])),
      connector: TestConnector((_) async => s2),
    );
    addTearDown(h.runEnded);
    final id = ((await h.call(c('session.open'), {'hostId': 'h1'})) as Map)['session'] as String;
    await h.call(c('session.send'), {'session': id, 'text': 'ok\n'});
    hosts = const [ScriptHostInfo(id: 'h1', name: 'web-01', address: '192.168.10.11', port: 22, protocol: 'ssh')];
    await expectLater(h.call(c('session.send'), {'session': id, 'text': 'uptime\n'}), outOfScope());
    expect(s2.typed, ['ok\r']);
  });
}

/// A host list read anew at every call.
class _Live implements ScriptHostDirectory {
  _Live(this.hosts);
  final List<ScriptHostInfo> Function() hosts;
  @override
  Future<List<ScriptHostInfo>> list() async => hosts();
}
