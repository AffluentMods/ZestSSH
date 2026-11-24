import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';

/// Questions from AI apps come one at a time, and the next one waits a
/// moment after the one before closes, so a double click on Run it cannot
/// answer a second command unread.
void main() {
  McpRunRequest run(String command) =>
      McpRunRequest(caller: const McpCaller(name: 'Claude Code'), hostName: 'web-01', command: command);

  test('the next question shows only after a pause once the one before is answered', () {
    fakeAsync((async) {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final first = run('uptime');
      final second = run('reboot');
      final answers = <bool>[];
      askMcp(container.read, first).then(answers.add);
      async.flushMicrotasks();
      askMcp(container.read, second).then(answers.add);
      async.flushMicrotasks();
      expect(container.read(mcpRequestProvider), same(first));

      first.reply(true);
      async.flushMicrotasks();
      expect(answers, [true]);
      // A second click now lands on nothing: the next question is not up yet.
      expect(container.read(mcpRequestProvider), isNull);
      async.elapse(kMcpQuestionGap - const Duration(milliseconds: 50));
      expect(container.read(mcpRequestProvider), isNull);
      async.elapse(const Duration(milliseconds: 100));
      expect(container.read(mcpRequestProvider), same(second));

      second.reply(false);
      async.flushMicrotasks();
      expect(answers, [true, false]);
    });
  });

  test('two waiting behind one: they still come one at a time', () {
    fakeAsync((async) {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final a = run('one');
      final b = run('two');
      final c = run('three');
      for (final r in [a, b, c]) {
        askMcp(container.read, r);
        async.flushMicrotasks();
      }
      a.reply(true);
      async.elapse(kMcpQuestionGap * 2);
      final shown = container.read(mcpRequestProvider);
      expect(shown == b || shown == c, isTrue);
      final other = identical(shown, b) ? c : b;
      expect(other.isOpen, isTrue);
      shown!.reply(true);
      async.elapse(kMcpQuestionGap * 2);
      expect(container.read(mcpRequestProvider), same(other));
      other.reply(true);
      async.flushMicrotasks();
    });
  });

  test('at most three wait behind the one on screen: the next is not asked at all', () {
    fakeAsync((async) {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final shown = run('one');
      askMcp(container.read, shown);
      async.flushMicrotasks();
      final waiting = [for (var i = 0; i < kMcpMaxWaiting; i++) run('waiting $i')];
      for (final r in waiting) {
        askMcp(container.read, r);
        async.flushMicrotasks();
      }
      Object? refused;
      askMcp(container.read, run('one too many')).catchError((Object e) {
        refused = e;
        return false;
      });
      async.flushMicrotasks();
      expect(refused, isA<McpQuestionsWaiting>());
      expect(container.read(mcpRequestProvider), same(shown));

      // Once one is answered, there is room again.
      shown.reply(true);
      async.elapse(kMcpQuestionGap * 2);
      Object? later;
      askMcp(container.read, run('now')).catchError((Object e) {
        later = e;
        return false;
      });
      async.flushMicrotasks();
      expect(later, isNull);
      async.elapse(kMcpRequestTimeout + const Duration(seconds: 1));
    });
  });

  test('a question\'s two minutes count from when its request arrived, while it waits its turn too', () {
    fakeAsync((async) {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final first = run('uptime');
      askMcp(container.read, first);
      async.flushMicrotasks();
      // Its request came 110 seconds ago (it waited on the server meanwhile).
      final stale = McpRunRequest(
        caller: McpCaller(name: 'Claude Code', arrivedAt: DateTime.now().subtract(const Duration(seconds: 110))),
        hostName: 'web-01',
        command: 'reboot',
      );
      bool? answer;
      askMcp(container.read, stale).then((a) => answer = a);
      async.elapse(const Duration(seconds: 9));
      expect(answer, isNull);
      async.elapse(const Duration(seconds: 2));
      expect(answer, isFalse, reason: 'its time ran out behind the question on screen');
      expect(first.isOpen, isTrue);
      first.reply(true);
      async.elapse(kMcpQuestionGap * 2);
      expect(container.read(mcpRequestProvider), isNull, reason: 'what ran out never comes up');
    });
  });
}
