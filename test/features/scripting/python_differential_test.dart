import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/scripting/crt_script_host.dart';
import 'package:zestssh/features/scripting/python_transpiler.dart';
import 'package:zestssh/features/scripting/script_file_grant.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';

import 'fake_network_device.dart';
import 'script_test_support.dart';

const _kPyRouter = ScriptHostInfo(
  id: 'r1',
  name: 'core-sw-01',
  address: '192.168.10.2',
  port: 22,
  protocol: 'ssh',
  user: 'netops',
);

class _PythonCase {
  const _PythonCase(this.name, this.source, this.prints);
  final String name;
  final String source;

  /// What CPython 3.12 prints for it; null for one that depends on the clock or the time zone.
  final String? prints;
}

List<_PythonCase> _pythonCases() {
  final text = File('test/features/scripting/python_cases.txt').readAsStringSync().replaceAll('\r\n', '\n');
  return [
    for (final part in text.split(RegExp('^### ', multiLine: true)).skip(1))
      if (part.split('\n--- prints\n') case [final head, ...final rest])
        _PythonCase(
          head.substring(0, head.indexOf('\n')),
          head.substring(head.indexOf('\n') + 1),
          rest.isEmpty ? null : rest.single.trim(),
        ),
  ];
}

final bool _hasCPython312 = () {
  try {
    return '${Process.runSync('python', ['--version']).stdout}'.startsWith('Python 3.12.');
  } catch (_) {
    return false;
  }
}();

/// The first line of a Python script.
const _kHeader = '# zest-language: python\n';

/// What CPython prints for [source], an error it ends with as python_cases.txt writes one.
String _cpython(String source) {
  final r = Process.runSync('python', ['-I', '-X', 'utf8', '-c', source], stdoutEncoding: utf8, stderrEncoding: utf8);
  final out = (r.stdout as String).replaceAll('\r\n', '\n').trimRight();
  if (r.exitCode == 0) return out.trim();
  final error = (r.stderr as String).replaceAll('\r\n', '\n').trimRight();
  final line = RegExp(r'File "<string>", line (\d+)').allMatches(error).last[1];
  final said = error.split('\n').last.trim().replaceFirst(RegExp(r'^(?:\w+\.)+(?=\w+:)'), '');
  return '$out\n!line $line $said'.trim();
}

void main() {
  final runner = ScriptRunner();

  Future<ScriptRunResult> runPy(
    String pyBody, {
    CrtScriptHost? host,
    Duration timeout = const Duration(seconds: 15),
  }) {
    final effectiveHost = host ??
        CrtScriptHost(
          hosts: TestHosts([_kPyRouter]),
          connector: TestConnector((_) async => FakeNetworkDevice()),
        );
    final src = pyBody.startsWith('#') ? pyBody : '# zest-language: python\n$pyBody';
    return runner.start(src, effectiveHost, timeout: timeout).done;
  }

  // python_cases.txt: what CPython 3.12 prints, recorded, and compared with it where it is on this computer.
  test('scripts print what CPython 3.12 prints, and end with the same error on the same line', () async {
    final cases = _pythonCases();
    expect(cases.length, greaterThan(100));
    final differing = <String>[];
    for (final c in cases) {
      final r = await runPy(_kHeader + c.source, timeout: const Duration(seconds: 60));
      final e = r.error;
      // (The case begins on the line after the header.)
      final said = [
        ...r.output.join('\n').trimRight().split('\n'),
        if (e != null) '!line ${(e.line ?? 0) - 1} ${e.name}${e.message.isEmpty ? '' : ': ${e.message}'}',
      ].join('\n').trim();
      final python = _hasCPython312 ? _cpython(c.source) : null;
      if (c.prints != null && python != null && c.prints != python) {
        differing.add('${c.name}: recorded\n${c.prints}\nCPython\n$python');
      }
      final expected = c.prints ?? python;
      if (expected == null) {
        if (r.status != ScriptRunStatus.ok) differing.add('${c.name}: $e');
      } else if (said != expected) {
        differing.add('${c.name}: expected\n$expected\nsaid\n$said');
      }
    }
    expect(differing, isEmpty, reason: differing.join('\n\n'));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('what is not certainly run as Python runs it is refused, on its line', () async {
    const refused = <(String, int, String)>[
      ('def g():\n    yield 1', 2, 'Generators'),
      ('x = 1\nasync def f(): pass', 2, 'async'),
      ('x = 1\nmatch x:\n    case 1: pass', 2, 'match statements'),
      ('class A(int): pass', 1, 'made from int'),
      ('class A:\n    pass\nclass B(A, object): pass', 3, 'more than one base'),
      ('class A:\n    def __getattr__(self, n): return 1', 2, '__getattr__'),
      ('x = "\\N{BULLET}"', 1, 'Named characters'),
      ('x = b"a"', 1, 'bytes'),
      ('import re\nre.compile(r"(?>a)")', 2, 'atomic group'),
      ('import re\n\nre.search(r"a++", "a")', 3, 'possessive'),
      ('import re\nre.search(r"(a)?\\1", "a")', 2, 'may not have matched'),
      ('import re\nre.search(r"(?:(a)|b)*", "ab")', 2, 'not every repeat'),
      ('import re\nre.search(r"(a*)*", "ab")', 2, 'can match nothing'),
      ('"a".encode()', 1, "'encode' of str"),
      ('import os\nprint(os.environ)', 2, 'os.environ'),
      ('import os\nprint(os.getcwd())', 2, 'os.getcwd'),
      ('x = [1]\nx[0:1] += [2]', 2, 'slice'),
      ('x = 1\nprint(input("a"))', 2, 'crt.Dialog.Prompt'),
      ('import time\nprint(time.strftime("%-d"))', 2, 'strftime'),
      ('print(format(1, "n"))', 1, "'n'"),
      ('print(f"{1!a}")', 1, '!r and !s'),
      ('import datetime\ndatetime.datetime.now(datetime.timezone.utc)', 2, 'timezone'),
      ('open("x", "rb")', 1, "mode 'rb'"),
      ('from os import *', 1, 'import *'),
      ('from . import x', 1, 'Relative imports'),
      ('x = 1\nzest.log("a")', 2, 'crt.*'),
      ('import json\njson.dumps(1, cls=None)', 2, "unexpected keyword argument 'cls'"),
      ('"a,b".split(",", limit=1)', 1, "unexpected keyword argument 'limit'"),
      ('import math\nmath.gamma(3)', 2, 'math.gamma'),
      ('getattr("a", "constructor")', 1, 'restricted'),
      ('def f():\n    nonlocal y\n    y = 1', 2, 'nonlocal'),
    ];
    for (final (source, line, says) in refused) {
      final r = await runPy(_kHeader + source);
      expect(r.status, ScriptRunStatus.error, reason: source);
      expect(r.output, isEmpty, reason: source);
      expect(r.error!.message, contains(says), reason: source);
      expect(r.error!.line, line + 1, reason: source);
    }
  });

  test('crt in Python: its errors are caught as Python catches, text must be text, and Quit ends it', () async {
    final caught = await runPy('''
import sys
try:
    crt.Screen.Send("x")
except Exception as e:
    print("caught", type(e).__name__)
try:
    crt.Screen.Send(None)
except TypeError as e:
    print(e)
try:
    crt.Screen.Send("x", True, foo=1)
except TypeError as e:
    print("no keywords")
crt.Sleep(1.0)
crt.Sleep(0)
print(crt.Arguments.Count, len(sys.argv))
try:
    print("quits", end="")
    crt.Quit()
except:
    print("never")
finally:
    print("never")
''');
    expect(caught.status, ScriptRunStatus.ok, reason: '${caught.error}');
    expect(caught.output, [
      'caught ScriptError',
      'Send() argument must be str, not NoneType',
      'no keywords',
      '0 1',
      'quits',
    ]);

    final left = await runPy('$_kHeader\ndef go():\n    crt.Screen.Send("x")\n\ngo()');
    expect(left.status, ScriptRunStatus.error);
    expect(left.error!.line, 4, reason: '${left.error} ${left.error!.stack}');
    expect(left.error!.stack, isNot(contains('script.js')));

    final exits = await runPy('import sys\nprint("a")\nsys.exit("no such device")');
    expect(exits.status, ScriptRunStatus.error);
    expect('${exits.error}', contains('no such device'));
  });

  test('a Python loop of some size ends in good time', () async {
    final took = Stopwatch()..start();
    final r = await runPy('total = 0\nfor i in range(200000):\n    total += i % 7\nprint(total)');
    expect(r.output, ['599994'], reason: '${r.error}');
    expect(took.elapsed, lessThan(const Duration(seconds: 12)));
  });

  test('Python SecureCRT crt.* script drives FakeNetworkDevice and writes scoped file via with open()', () async {
    final tmp = Directory.systemTemp.createTempSync('zest_py_crt_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    final host = CrtScriptHost(
      hosts: TestHosts([_kPyRouter]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: _kPyRouter,
      onAttachedSend: (bytes) {
        dev.write(bytes);
        return true;
      },
      fileGrant: ScriptFileGrant.folder(tmp.path),
    );
    await dev.connect();

    final r = await runPy('''
# \$language = "Python"
# \$interface = "1.0"
import re

crt.Screen.Synchronous = True
crt.Screen.WaitForString("core-sw-01>", 5)
crt.Screen.Send("show version\\r")
out = crt.Screen.ReadString("core-sw-01>", 5)
m = re.search(r"Version ([0-9.]+a)", out)
ver = m.group(1) if m else "unknown"
with open("version.txt", "w") as f:
    f.write(f"core-sw-01={ver}\\n")
with open("version.txt", "r") as f:
    print(f.read().strip())
''', host: host);

    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.output, ['core-sw-01=17.9.4a']);
    expect(File(p.join(tmp.path, 'version.txt')).readAsStringSync(), 'core-sw-01=17.9.4a\n');
  });

  test('refuses Python 2 syntax, disallowed modules, and eval/exec with line numbers', () {
    expect(
      () => transpilePythonToJs('x = 1\nprint "hello"\n'),
      throwsA(isA<PythonTranspileError>().having((e) => e.line, 'line', 2)),
    );
    expect(
      () => transpilePythonToJs('x = 1\nimport subprocess\n'),
      throwsA(isA<PythonTranspileError>().having((e) => e.code, 'code', 'ImportError').having((e) => e.line, 'line', 2)),
    );
    expect(
      () => transpilePythonToJs('from socket import socket\n'),
      throwsA(isA<PythonTranspileError>().having((e) => e.code, 'code', 'ImportError').having((e) => e.line, 'line', 1)),
    );
    expect(
      () => transpilePythonToJs('x = eval("1+1")\n'),
      throwsA(isA<PythonTranspileError>().having((e) => e.line, 'line', 1)),
    );
    expect(
      () => transpilePythonToJs('if a <> b:\n    pass\n'),
      throwsA(isA<PythonTranspileError>().having((e) => e.line, 'line', 1)),
    );
    expect(
      () => transpilePythonToJs('try:\n    pass\nexcept ValueError, e:\n    pass\n'),
      throwsA(isA<PythonTranspileError>().having((e) => e.line, 'line', 3)),
    );
    expect(
      () => transpilePythonToJs('from os import system\n'),
      throwsA(isA<PythonTranspileError>().having((e) => e.code, 'code', 'ImportError')),
    );
    expect(
      () => transpilePythonToJs('class Meta(metaclass=type):\n    pass\n'),
      throwsA(isA<PythonTranspileError>().having((e) => e.code, 'code', 'not_supported')),
    );
  });

  test('Stop terminates Python tight loop and time.sleep promptly and is uncatchable', () async {
    final host = CrtScriptHost(
      hosts: TestHosts([_kPyRouter]),
      connector: TestConnector((_) async => FakeNetworkDevice()),
    );

    // 1. Tight loop inside try/except/finally
    final loopRun = runner.start(
      '''# zest-language: python
try:
    while True:
        pass
except Exception:
    print("CAUGHT")
finally:
    print("FINALLY")
''',
      host,
      timeout: const Duration(seconds: 30),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final sw1 = Stopwatch()..start();
    loopRun.stop();
    final res1 = await loopRun.done;
    sw1.stop();
    expect(res1.status, ScriptRunStatus.stopped);
    expect(res1.output, isEmpty);
    expect(sw1.elapsedMilliseconds, lessThan(300));

    // 2. Blocking time.sleep inside try/except/finally
    final sleepHost = CrtScriptHost(
      hosts: TestHosts([_kPyRouter]),
      connector: TestConnector((_) async => FakeNetworkDevice()),
    );
    final sleepRun = runner.start(
      '''# zest-language: python
import time
try:
    time.sleep(30)
except Exception:
    print("CAUGHT")
finally:
    print("FINALLY")
''',
      sleepHost,
      timeout: const Duration(seconds: 30),
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final sw2 = Stopwatch()..start();
    sleepRun.stop();
    final res2 = await sleepRun.done;
    sw2.stop();
    expect(res2.status, ScriptRunStatus.stopped);
    expect(res2.output, isEmpty);
    expect(sw2.elapsedMilliseconds, lessThan(350));
  });
}
