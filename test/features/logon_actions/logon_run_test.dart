import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/logon_actions/logon_run.dart';

/// A session as a run sees it: what it typed, in order, and a line on screen.
class _Target implements LogonTarget {
  final typed = <String>[];
  String line = '';
  @override
  bool locked = false;
  @override
  bool recording = false;
  LogonPasswordTyped password = LogonPasswordTyped.typed;

  @override
  String screenLine() => line;

  @override
  bool typeText(String text) {
    typed.add(text);
    return true;
  }

  @override
  bool pressEnter() {
    typed.add('<enter>');
    return true;
  }

  @override
  Future<LogonPasswordTyped> typePassword(String name, {required bool enter, required bool Function() stillGoing}) async {
    if (password == LogonPasswordTyped.typed) {
      typed.add('<password $name>');
      if (enter) typed.add('<enter>');
    }
    return password;
  }
}

void main() {
  const telnetLogin = LogonActions(steps: [
    LogonStep.wait('login:'),
    LogonStep.send('admin'),
    LogonStep.wait('Password:', timeoutSeconds: 12),
    LogonStep.password('console admin'),
    LogonStep.wait(r'[>#]\s*$', regex: true),
    LogonStep.send('enable'),
    LogonStep.wait('password:', caseSensitive: false),
    LogonStep.password('enable secret'),
  ]);

  ({LogonRun run, _Target target, List<LogonRunView> views}) runOf(LogonActions actions, {_Target? target}) {
    final t = target ?? _Target();
    final views = <LogonRunView>[];
    final run = LogonRun(actions: actions, target: t, onView: views.add);
    return (run: run, target: t, views: views);
  }

  test('the steps run in order against output that comes in pieces, a prompt cut anywhere and coloured', () {
    fakeAsync((async) {
      final r = runOf(telnetLogin);
      r.run.start();
      async.flushMicrotasks();
      expect(r.target.typed, isEmpty, reason: 'nothing before login: came');
      r.run.output('Welcome to the console\r\nlog');
      async.flushMicrotasks();
      expect(r.target.typed, isEmpty);
      r.run.output('in: ');
      async.flushMicrotasks();
      expect(r.target.typed, ['admin', '<enter>']);
      // The echo of the login, then the prompt, with a colour code in the
      // middle of its word, cut in two by the pieces.
      r.run.output('admin\r\nPass\x1B[1');
      async.flushMicrotasks();
      expect(r.target.typed, ['admin', '<enter>']);
      r.run.output(';33mword:\x1B[0m ');
      async.flushMicrotasks();
      expect(r.target.typed, ['admin', '<enter>', '<password console admin>', '<enter>']);
      r.run.output('\r\nrouter1>');
      async.flushMicrotasks();
      expect(r.target.typed.sublist(4), ['enable', '<enter>']);
      r.run.output('enable\r\nPASSWORD: ');
      async.flushMicrotasks();
      expect(r.target.typed.last, '<enter>');
      expect(r.target.typed[r.target.typed.length - 2], '<password enable secret>');
      expect(r.run.view!.phase, LogonRunPhase.done);
      expect(r.run.running, isFalse);
    });
  });

  test('a wait looks only at what came after the last one: a prompt typed over is not the next one', () {
    fakeAsync((async) {
      final r = runOf(const LogonActions(steps: [
        LogonStep.wait(r'$ '),
        LogonStep.send('cd /tmp'),
        LogonStep.wait(r'$ '),
        LogonStep.send('ls'),
      ]));
      r.run.start();
      r.run.output(r'host $ ');
      async.flushMicrotasks();
      expect(r.target.typed, ['cd /tmp', '<enter>']);
      async.elapse(const Duration(seconds: 1));
      expect(r.target.typed, ['cd /tmp', '<enter>'], reason: 'the old prompt was used up');
      r.run.output('cd /tmp\r\n');
      async.flushMicrotasks();
      expect(r.target.typed.length, 2);
      r.run.output(r'host:/tmp $ ');
      async.flushMicrotasks();
      expect(r.target.typed, ['cd /tmp', '<enter>', 'ls', '<enter>']);
    });
  });

  test('a first step that waits finds a prompt that is on screen already', () {
    fakeAsync((async) {
      final target = _Target()..line = 'Press RETURN to get started';
      final r = runOf(const LogonActions(steps: [LogonStep.wait('RETURN'), LogonStep.enter()]), target: target);
      r.run.start();
      async.flushMicrotasks();
      expect(r.target.typed, ['<enter>']);
      expect(r.run.view!.phase, LogonRunPhase.done);
    });
  });

  test('a wait that times out stops the rest and says so, with its code', () {
    fakeAsync((async) {
      final r = runOf(telnetLogin);
      r.run.start();
      async.flushMicrotasks();
      expect(r.run.view!.phase, LogonRunPhase.waiting);
      expect(r.run.view!.secondsLeft, 30);
      async.elapse(const Duration(seconds: 18));
      expect(r.run.view!.secondsLeft, 12, reason: 'the strip counts down');
      r.run.output('Username: ');
      async.elapse(const Duration(seconds: 12));
      final v = r.run.view!;
      expect(v.phase, LogonRunPhase.stopped);
      expect(v.reason, LogonStopReason.timeout);
      expect(v.index, 0);
      expect(v.code, ErrorCodes.logonWaitTimedOut);
      expect(v.details(), contains('Waited for: login:'));
      expect(r.target.typed, isEmpty);
      // Output after the end changes nothing.
      r.run.output('login: ');
      async.elapse(const Duration(seconds: 5));
      expect(r.target.typed, isEmpty);
    });
  });

  test('the person stops it: nothing more is typed', () {
    fakeAsync((async) {
      final r = runOf(telnetLogin);
      r.run.start();
      r.run.output('login: ');
      async.flushMicrotasks();
      r.run.stop();
      r.run.output('Password: ');
      async.elapse(const Duration(seconds: 1));
      expect(r.target.typed, ['admin', '<enter>']);
      expect(r.run.view!.reason, LogonStopReason.byPerson);
      expect(r.run.view!.code, isNull);
    });
  });

  test('a regular expression that could hold up the app stops the run before anything is typed', () {
    fakeAsync((async) {
      final r = runOf(const LogonActions(steps: [
        LogonStep.send('x'),
        LogonStep.wait(r'(a+)+$', regex: true),
      ]));
      r.run.start();
      async.flushMicrotasks();
      expect(r.target.typed, isEmpty);
      expect(r.run.view!.reason, LogonStopReason.stepUnusable);
      expect(r.run.view!.index, 1);
      expect(r.run.view!.code, ErrorCodes.logonStepUnusable);
    });
  });

  test('a lock stops it, and nothing is typed after; recording mode stops it before a saved password', () {
    fakeAsync((async) {
      final r = runOf(telnetLogin);
      r.run.start();
      async.flushMicrotasks();
      r.target.locked = true;
      async.elapse(const Duration(seconds: 1));
      expect(r.run.view!.reason, LogonStopReason.locked);
      r.run.output('login: ');
      async.flushMicrotasks();
      expect(r.target.typed, isEmpty);

      final s = runOf(telnetLogin);
      s.target.recording = true;
      s.run.start();
      s.run.output('login: ');
      async.flushMicrotasks();
      s.run.output('Password: ');
      async.flushMicrotasks();
      expect(s.target.typed, ['admin', '<enter>'], reason: 'text is typed; the password is not');
      expect(s.run.view!.reason, LogonStopReason.recording);
      expect(s.run.view!.index, 3);
    });
  });

  test('a saved password that cannot be typed stops the run with its code and why', () {
    fakeAsync((async) {
      final target = _Target()..password = LogonPasswordTyped.telnet;
      final r = runOf(const LogonActions(steps: [LogonStep.password('db admin'), LogonStep.send('whoami')]),
          target: target);
      r.run.start();
      async.flushMicrotasks();
      expect(r.target.typed, isEmpty);
      final v = r.run.view!;
      expect(v.reason, LogonStopReason.password);
      expect(v.password, LogonPasswordTyped.telnet);
      expect(v.code, ErrorCodes.logonPasswordNotTyped);
      expect(v.details(), isNot(contains('db admin')), reason: "a password's name is not in Copy details");
    });
  });

  test('a regular expression matches across pieces, and in any case where asked', () {
    fakeAsync((async) {
      final r = runOf(const LogonActions(steps: [
        LogonStep.wait(r'press \d+ for shell', regex: true, caseSensitive: false),
        LogonStep.send('3', enter: false),
      ]));
      r.run.start();
      r.run.output('Main menu\r\n 1) Status\r\n 2) Reboot\r\n PRESS 3 F');
      async.flushMicrotasks();
      expect(r.target.typed, isEmpty);
      r.run.output('OR SHELL\r\n> ');
      async.flushMicrotasks();
      expect(r.target.typed, ['3']);
    });
  });
}
