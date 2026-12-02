// The scripting engine (packages/zest_native's feature `script`, QuickJS-ng with the changes in
// rust/vendor/rquickjs-sys/NOTICE-ZESTSSH) on a real device or an emulator, through the app's own
// runner and native binding: a short script, Stop ending an endless loop, the time limit ending a
// loop of long native calls, and normalize on a long run of combining marks out of order. The Rust
// tests (rust/src/script/tests.rs) check the same on the computer that builds; this checks the
// library built for the device's ABI. Needs no server:
//
//   flutter test integration_test/script_engine_run_test.dart -d <device> --dart-define=ZEST_ORCHARDS=true
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zest_native/script.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';

/// The app's native binding, noting when the engine's own end (DONE) came and whether the runner
/// had to give the run up (its backstop, which ends a run without the engine): a run that ends
/// only by the backstop has not been ended by the engine.
class _TimedNative implements ScriptNative {
  final _inner = RustScriptNative();
  final clock = Stopwatch()..start();
  Duration? doneAt;
  var abandoned = false;

  @override
  int open(String requestJson, ScriptNativeEvent onEvent) => _inner.open(requestJson, (kind, a, data) {
        if (kind == ScriptEventKind.done) doneAt = clock.elapsed;
        onEvent(kind, a, data);
      });

  @override
  void answer(int handle, int id, bool ok, String json) => _inner.answer(handle, id, ok, json);

  @override
  void stop(int handle) => _inner.stop(handle);

  @override
  int abandon(int handle) {
    abandoned = true;
    return _inner.abandon(handle);
  }

  @override
  void release(int handle) => _inner.release(handle);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => debugPrint('device: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}'));

  testWidgets('a short script runs and gives its value and what it printed', (tester) async {
    final native = _TimedNative();
    final r = await ScriptRunner(native: native)
        .start("const xs = [1, 2, 3].map((x) => x * 2);\nconsole.log('sum', xs.reduce((a, b) => a + b));\n"
            "[xs, 'e\\u0301'.normalize('NFC') === '\\u00e9', 'abc'.toUpperCase()]", FakeScriptHost(),
            timeout: const Duration(seconds: 20))
        .done;
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, [
      [2, 4, 6],
      true,
      'ABC',
    ]);
    expect(r.output, ['sum 12']);
    expect(native.abandoned, isFalse);
  });

  // Stop is seen at the engine's next poll; the plain loop and the loop over a Proxy's keys (whose
  // duplicate check asks the handler at every key) each end well within the runner's backstop.
  for (final (name, source) in [
    ('an endless loop', 'let i = 0;\nfor (;;) i++;'),
    (
      "a loop over a Proxy's many keys",
      "const keys = Array.from({ length: 150000 }, (_, i) => 'k' + i);\n"
          'for (;;) Reflect.ownKeys(new Proxy({}, { ownKeys: () => keys }));'
    ),
  ]) {
    testWidgets('Stop ends $name within 2 s, by the engine', (tester) async {
      final native = _TimedNative();
      final run = ScriptRunner(native: native).start(source, FakeScriptHost(), timeout: const Duration(seconds: 60));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final stoppedAt = native.clock.elapsed;
      run.stop();
      final r = await run.done;
      final took = native.doneAt! - stoppedAt;
      debugPrint('Stop of $name: the engine ended ${took.inMilliseconds} ms after Stop');
      expect(r.status, ScriptRunStatus.stopped, reason: '${r.error}');
      expect(native.abandoned, isFalse, reason: 'the engine ended, not the backstop');
      expect(took, lessThan(const Duration(seconds: 2)));
    });
  }

  testWidgets("the time limit ends a loop of a big string's toUpperCase near the limit", (tester) async {
    const limit = Duration(milliseconds: 1000);
    final native = _TimedNative();
    final startedAt = native.clock.elapsed;
    final r = await ScriptRunner(native: native)
        .start("const s = 'x'.repeat(6000000);\nfor (;;) s.toUpperCase();", FakeScriptHost(), timeout: limit)
        .done;
    final took = native.doneAt! - startedAt;
    debugPrint('toUpperCase loop, time limit ${limit.inMilliseconds} ms: the engine ended after '
        '${took.inMilliseconds} ms (its own count ${r.elapsed.inMilliseconds} ms)');
    expect(r.status, ScriptRunStatus.timeout, reason: '${r.error}');
    expect(native.abandoned, isFalse, reason: 'the engine ended, not the backstop');
    expect(took, lessThan(limit + const Duration(milliseconds: 1500)));
  });

  testWidgets('normalize sorts a long run of combining marks out of order quickly, and as before', (tester) async {
    final native = _TimedNative();
    final startedAt = native.clock.elapsed;
    final r = await ScriptRunner(native: native).start(r"""
const n = '̖́'.repeat(500000).normalize();
const long = 'a' + '̖̗́̀'.repeat(20);
const want = 'a' + '̖̗'.repeat(20) + '́̀'.repeat(20);
[n.length, n.charCodeAt(0), n.charCodeAt(n.length - 1), n.indexOf('́'),
 long.normalize('NFD') === want, 'é̖'.normalize('NFD') === 'é̖']
""", FakeScriptHost(), timeout: const Duration(seconds: 30)).done;
    final took = native.doneAt! - startedAt;
    debugPrint('normalize of 1,000,000 combining marks out of order: ${took.inMilliseconds} ms');
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    // Class 220 (U+0316) before class 230 (U+0301), each kept in its order.
    expect(r.value, [1000000, 0x316, 0x301, 500000, true, true]);
    expect(took, lessThan(const Duration(seconds: 5)));
  });
}
