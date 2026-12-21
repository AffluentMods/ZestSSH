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

/// Runs [pySource] with system CPython 3 if available on PATH, returning stdout lines.
List<String>? _runCPython(String pySource) {
  for (final exe in ['python', 'python3', 'py']) {
    try {
      final res = Process.runSync(
        exe,
        ['-c', pySource],
        environment: {'PYTHONUTF8': '1', 'PYTHONIOENCODING': 'utf-8'},
        stdoutEncoding: utf8,
      );
      if (res.exitCode == 0) {
        final raw = (res.stdout as String).replaceAll('\r\n', '\n');
        final lines = raw.split('\n');
        if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
        return lines;
      }
    } catch (_) {
      continue;
    }
  }
  return null;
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

  test('differential suite against CPython 3: arithmetic, BigInt, floor-div/mod, Unicode slicing, collections, f-strings, regex, json, math, csv',
      () async {
    final cases = <String, String>{
      'floor_div_and_mod_signs': '''
print(-7 // 2, 7 // -2, -7 // -2, 7 // 2)
print(-7 % 2, 7 % -2, -7 % -2, 7 % 2)
print(divmod(-7, 2))
print(round(2.5), round(3.5), round(4.5), round(-2.5))
''',
      'bigint_precision': '''
big = 10 ** 30 + 12345678901234567890
print(big)
print(big // 3)
print(big % 97)
print(big == 10 ** 30 + 12345678901234567890)
''',
      'unicode_codepoint_slicing': '''
s = "A😀B🚀C"
print(len(s))
print(s[1], s[-2])
print(s[1:4])
print(s[::-1])
''',
      'collections_and_comprehensions': '''
nums = [3, 1, 4, 1, 5, 9]
evens = [x * 2 for x in nums if x > 2]
print(evens)
d = {"b": 2, "a": 1}
d["c"] = 3
print(sorted(d.keys()))
print(d.get("missing", 99), "a" in d, "z" not in d)
print([1, 2] == [1, 2], {"x": 1} == {"x": 1})
a, b = 10, 20
a, b = b, a
print(a, b)
print(0 <= 5 < 10, 0 <= 12 < 10)
trace = []
def mark(v):
    trace.append(v)
    return v
print(2 < 1 < mark(99), trace)
print(1 < mark(2) < mark(3), trace)
''',
      'strings_fstrings_and_format': '''
host = "core-sw-01"
port = 22
load = 1.2345
print(f"{host}:{port} load={load:.2f}")
print("host=%s port=%04d" % (host, port))
print("{0} -> {val}".format("up", val=42))
print("  a,b,c  ".strip().split(","))
print("-".join(["x", "y", "z"]))
''',
      'functions_classes_exceptions': '''
def greet(name, prefix="hi"):
    return f"{prefix} {name}"

print(greet("router"))
print(greet("switch", prefix="yo"))

class Counter:
    def __init__(self, start=0):
        self.n = start
    def inc(self, step=1):
        self.n += step
        return self.n

c = Counter(10)
print(c.inc(), c.inc(5))

try:
    x = 1 // 0
except ZeroDivisionError:
    print("caught zero div")
finally:
    print("finally ran")
''',
      'stdlib_re_json_math_csv': '''
import re
import json
import math
import csv

m = re.search(r"Version (?P<ver>[0-9.]+a)", "ZestOS Version 17.9.4a ready")
print(m.group("ver"))
print(re.findall(r"\\d+", "eth0/1 and eth2/3"))
print(re.sub(r"\\d+", "X", "sw01-port22"))

obj = json.loads('{"hosts": ["a", "b"], "count": 2}')
print(obj["count"], obj["hosts"][1])
print(math.gcd(48, 18), math.floor(-2.3), math.ceil(2.3))

rows = csv.reader(["host,ip", 'sw1,"192.168.10.2"'])
for r in rows:
    print("|".join(r))
''',
      'int_vs_float_and_round': '''
print(10 / 2)
print(float(3))
print(str(1.0))
print(7.0 // 2)
print(1e16)
print(0 * -1)
print(round(2.675, 2))
print(divmod(7.5, 2))
print(isinstance(1, int), isinstance(1.0, int), isinstance(1.0, float))
''',
      'exception_hierarchy_and_unicode_U': '''
class MyErr(Exception):
    pass
out = []
try:
    d = {"a": 1}
    _ = d["missing"]
except LookupError as e:
    out.append(str(e))
try:
    raise MyErr("boom")
except Exception as e:
    out.append(str(e))
out.append(str(issubclass(KeyError, LookupError)))
out.append(str(issubclass(MyErr, Exception)))
out.append(str(type(1) is int))
out.append(str(type(1.0) is float))
s = "\\U0001F600"
out.append(str(len(s)))
print("|".join(out))
''',
    };

    for (final entry in cases.entries) {
      final sandboxResult = await runPy(entry.value);
      expect(sandboxResult.status, ScriptRunStatus.ok, reason: '${entry.key}: ${sandboxResult.error}');

      final cpythonOut = _runCPython(entry.value);
      expect(cpythonOut, isNotNull, reason: 'CPython 3 must be installed on this dev PC for differential verification');
      expect(sandboxResult.output, cpythonOut, reason: 'Mismatch vs CPython 3 on case "${entry.key}"');
    }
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
