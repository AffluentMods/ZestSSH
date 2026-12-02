import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';

import 'script_test_support.dart';

const _db = ScriptHostInfo(id: 'h2', name: 'db-01', address: '192.168.10.21', port: 22, protocol: 'ssh', user: 'deploy');

/// What a script types into one session goes one write at a time (a send, a run, a saved password),
/// each from reading what the session's line holds, through the question about it, to its typing:
/// two sends at once (Promise.all) never have the second asked about with a line the first then
/// changes. Other sessions go on meanwhile. Made-up hosts.
void main() {
  ScriptCall c(String name) => kScriptApiByName[name]!;

  late ScriptedShell shell;
  late ScriptedShell other;
  late SshScriptHost host;
  late String session;
  late HostScope scope;
  final asked = <ScriptCommandQuestion>[];

  /// A run whose questions wait for the test to answer them ([ScriptCommandQuestion.reply]).
  SshScriptHost hostWith({bool askEveryCommand = true}) => SshScriptHost(
        hosts: ScopedHostDirectory(TestHosts(const [kWeb, _db]), () => scope),
        connector: TestConnector((h) async => h.id == kWeb.id ? shell : other),
        approvals: ScriptApprovals(
          ask: (q) {
            asked.add(q);
            return Completer<bool?>().future;
          },
          askEveryCommand: askEveryCommand,
          gap: Duration.zero,
        ),
        secrets: (name) async => 'made-up-password',
      );

  setUp(() async {
    asked.clear();
    scope = const HostScope.all();
    shell = ScriptedShell()..onLine = answerRun;
    other = ScriptedShell()..onLine = answerRun;
    host = hostWith();
    session = ((await host.call(c('session.open'), {'hostId': kWeb.id})) as Map)['session'] as String;
  });

  tearDown(() => host.runEnded());

  Future<void> questions(int n) async {
    for (var i = 0; i < 2000 && asked.length < n; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(asked, hasLength(n));
  }

  Future<Object?> send(String text, [String? on]) =>
      host.call(c('session.send'), {'session': on ?? session, 'text': text});

  Matcher refused(String code) => throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', code));

  test('two sends at once: the second is asked about with the first fragment as what the line holds', () async {
    final first = send('echo PREFIX; ');
    final second = send('uptime\n');
    await questions(1);
    expect((asked[0].text, asked[0].pending), ('echo PREFIX; ', ''));
    asked[0].reply(true);
    await first;
    await questions(2);
    expect(asked[1].text, 'uptime\n');
    expect(asked[1].pending, 'echo PREFIX; ', reason: 'the line the Enter runs: "echo PREFIX; uptime"');
    asked[1].reply(true);
    await second;
    expect(shell.typed, ['echo PREFIX; ', 'uptime\r']);
  });

  test('a send and a run at once: the run is asked about with what the send left on the line', () async {
    final first = send('echo PREFIX; ');
    final second = host.call(c('session.run'), {'session': session, 'command': 'uptime', 'timeoutMs': 2000});
    await questions(1);
    asked[0].reply(true);
    await first;
    await questions(2);
    expect((asked[1].text, asked[1].runs, asked[1].pending), ('uptime', true, 'echo PREFIX; '));
    asked[1].reply(false);
    await expectLater(second, refused('refused'));
    expect(shell.typed, ['echo PREFIX; ']);
  });

  test('the first refused: the second is asked about an empty line, and only it is typed', () async {
    final first = send('echo PREFIX; ');
    final second = send('uptime\n');
    await questions(1);
    asked[0].reply(false);
    await expectLater(first, refused('refused'));
    await questions(2);
    expect(asked[1].pending, '');
    asked[1].reply(true);
    await second;
    expect(shell.typed, ['uptime\r']);
  });

  test('stopped while one waits its turn: neither is typed', () async {
    final first = send('echo PREFIX; ');
    final second = send('uptime\n');
    await questions(1);
    host.stop();
    await expectLater(first, refused('closed'));
    await expectLater(second, refused('closed'));
    expect(asked, hasLength(1), reason: 'the one waiting its turn is never asked');
    expect(shell.typed, isEmpty);
  });

  test("the host taken out of the run's scope while one waits its turn: neither is typed", () async {
    final first = send('echo PREFIX; ');
    final second = send('uptime\n');
    await questions(1);
    scope = const HostScope.none();
    asked[0].reply(true);
    await expectLater(first, refused('out_of_scope'));
    await expectLater(second, throwsA(isA<ScriptCallError>()));
    expect(asked, hasLength(1));
    expect(shell.typed, isEmpty);
    expect(shell.disconnected, isTrue);
  });

  test('the session closed while one waits its turn: neither is typed', () async {
    final first = send('echo PREFIX; ');
    final second = send('uptime\n');
    await questions(1);
    await host.call(c('session.close'), {'session': session});
    asked[0].reply(true);
    await expectLater(first, refused('unknown_session'));
    await expectLater(second, refused('unknown_session'));
    expect(shell.typed, isEmpty);
  });

  test('a saved password waits its turn too, and a send after it sees an empty line', () async {
    // (Typed only at a prompt, on a line of its own: the line before it is entered, and the shell,
    // echoing nothing, still shows its prompt.)
    shell
      ..echo = false
      ..print(kPrompt);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final first = send('echo PREFIX\n');
    final secret = host.call(c('session.sendSecret'), {'session': session, 'name': 'deploy'});
    final third = send('uptime\n');
    await questions(1);
    asked[0].reply(true);
    await first;
    await questions(2);
    expect((asked[1].secret, asked[1].pending), (true, kPrompt), reason: 'asked at the prompt it is typed at');
    asked[1].reply(true);
    await secret;
    await questions(3);
    expect(asked[2].pending, '', reason: 'the password ended the line with its Enter');
    asked[2].reply(true);
    await third;
    expect(shell.typed, ['echo PREFIX\r', 'made-up-password\r', 'uptime\r']);
  });

  test("another session's sends go on while one session's question is up", () async {
    await host.runEnded();
    shell = ScriptedShell()..onLine = answerRun;
    host = hostWith(askEveryCommand: false);
    session = ((await host.call(c('session.open'), {'hostId': kWeb.id})) as Map)['session'] as String;
    final second = ((await host.call(c('session.open'), {'hostId': _db.id})) as Map)['session'] as String;
    // A flagged command: asked about, the question left up.
    final flagged = send('rm -rf /var/www\n');
    await questions(1);
    await send('uptime\n', second);
    expect(other.typed, ['uptime\r'], reason: 'not held behind the other session');
    expect(shell.typed, isEmpty);
    asked[0].reply(false);
    await expectLater(flagged, refused('refused'));
  });
}
