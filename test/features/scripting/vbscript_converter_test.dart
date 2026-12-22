import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/crt_script_host.dart';
import 'package:zestssh/features/scripting/script_file_grant.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/vbscript_converter_service.dart';

import 'fake_network_device.dart';
import 'script_test_support.dart';

const _kVbsRouter = ScriptHostInfo(
  id: 'r1',
  name: 'core-sw-01',
  address: '192.168.10.2',
  port: 22,
  protocol: 'ssh',
  user: 'netops',
);

class _VbsCase {
  const _VbsCase(this.name, this.source, this.prints);
  final String name;
  final String source;

  /// What cscript prints for it; its last line is `!error` where it ends with one.
  final String prints;
}

List<_VbsCase> _vbsCases() {
  final text = File('test/features/scripting/vbscript_cases.txt').readAsStringSync().replaceAll('\r\n', '\n');
  return [
    for (final part in text.split(RegExp('^### ', multiLine: true)).skip(1))
      if (part.split('\n--- prints\n') case [final head, final prints])
        _VbsCase(head.substring(0, head.indexOf('\n')), head.substring(head.indexOf('\n') + 1), prints.trim()),
  ];
}

/// Stands in for `crt`: what is sent is printed.
const _kPrintingCrt = '''
globalThis.crt = {
  Screen: { Send(text) { if (typeof text !== 'string') throw new Error('no text was sent'); console.log(text); } },
  Arguments: { Count: 0 },
};
''';

/// Replay equivalence and corpus test harness for the deterministic VBScript converter
/// (6.0 plan items A6 and A13).
void main() {
  final converter = VbScriptConverterService();
  final runner = ScriptRunner();

  Future<({List<String> sent, List<String> cmds, List<Map<String, Object?>> dialogs, Map<String, String> files})>
      replayConverted(
    String code, {
    required FakeDeviceScenario scenario,
    required bool isPython,
    required bool isJScript,
    List<String> promptAnswers = const [],
  }) async {
    final tmp = Directory.systemTemp.createTempSync('zest_vbs_replay_');
    try {
      final dev = FakeNetworkDevice(scenario: scenario);
      final dialogs = RecordingCrtDialogHandler(promptAnswers: promptAnswers);
      final grant = ScriptFileGrant.folder(tmp.path);
      final host = CrtScriptHost(
        hosts: TestHosts([_kVbsRouter]),
        connector: TestConnector((_) async => dev),
        attachedShell: dev,
        attachedHost: _kVbsRouter,
        onAttachedSend: (bytes) {
          dev.write(bytes);
          return true;
        },
        fileGrant: grant,
        dialogs: dialogs,
      );
      await dev.connect();

      final res = await runner
          .start(
            code,
            host,
            timeout: const Duration(seconds: 15),
            extraPrelude: isPython ? null : crtApiLayer(includeJScript: isJScript),
            extraCalls: kCrtCompatCallsByName,
            allowExtraLanguages: true,
          )
          .done;
      expect(res.status, ScriptRunStatus.ok, reason: 'Replay failed: ${res.error}\n--- CODE ---\n$code');

      final files = <String, String>{};
      for (final entity in tmp.listSync()) {
        if (entity is File) {
          files[p.basename(entity.path)] = entity.readAsStringSync();
        }
      }
      return (sent: dev.sentLog, cmds: dev.commandLog, dialogs: dialogs.log, files: files);
    } finally {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  test('A13 equivalence harness: converted JS, TS, and Python produce identical device transcripts, dialogs, and files',
      () async {
    final replayCorpus = <({String name, FakeDeviceScenario scenario, String vbs, List<String> expectedCmds})>[
      (
        name: 'cisco_enable_and_version_backup',
        scenario: FakeDeviceScenario.normalRouter,
        expectedCmds: ['enable', 'enable-secret-demo', 'show version'],
        vbs: r'''
# $language = "VBScript"
# $interface = "1.0"
Option Explicit

Sub Main
    Dim fso, outFile, ver
    crt.Screen.Synchronous = True
    crt.Screen.WaitForString "core-sw-01>", 5
    crt.Screen.Send "enable" & vbCr
    crt.Screen.WaitForString "Password:", 5
    crt.Screen.Send "enable-secret-demo" & vbCr
    crt.Screen.WaitForString "core-sw-01#", 5
    crt.Screen.Send "show version" & vbCr
    ver = crt.Screen.ReadString("core-sw-01#", 5)

    Set fso = CreateObject("Scripting.FileSystemObject")
    Set outFile = fso.CreateTextFile("version.txt", True)
    If InStr(ver, "17.9.4a") > 0 Then
        outFile.WriteLine "OK:" & Trim(Mid("  17.9.4a  ", 3, 7))
    Else
        outFile.WriteLine "MISS"
    End If
    outFile.Close
    MsgBox "Done", vbOKOnly, "Backup"
End Sub
''',
      ),
      (
        name: 'paged_more_loop_with_select_case',
        scenario: FakeDeviceScenario.pagedMore,
        expectedCmds: ['show running-config'],
        vbs: r'''
# $language = "VBScript"
# $interface = "1.0"

Sub Main
    Dim hit, pages
    pages = 0
    crt.Screen.Synchronous = True
    crt.Screen.WaitForString "core-sw-01>", 5
    crt.Screen.Send "show running-config" & vbCr
    Do
        hit = crt.Screen.WaitForStrings(Array("--More--", "core-sw-01>"), 5)
        Select Case hit
            Case 1
                pages = pages + 1
                crt.Screen.Send " "
            Case 2
                Exit Do
            Case Else
                Exit Do
        End Select
    Loop
    MsgBox "Pages=" & CStr(pages), vbInformation, "Paging"
End Sub
''',
      ),
      (
        name: 'byref_mutation_bankers_rounding_and_redim_preserve',
        scenario: FakeDeviceScenario.normalRouter,
        expectedCmds: ['echo 15:2:4:2:-2:1:alpha,beta,gamma'],
        vbs: r'''
Sub Bump(x, ByVal delta)
    x = x + delta
End Sub

Sub Main
    Dim n, r1, r2, d1, d2, m1, items(), line
    n = 10
    Bump n, 5
    r1 = CInt(2.5)
    r2 = CInt(3.5)
    d1 = 5 \ 2.5
    d2 = -5 \ 2.5
    m1 = 5 Mod 2.5
    ReDim items(1)
    items(0) = "alpha"
    items(1) = "beta"
    ReDim Preserve items(2)
    items(2) = "gamma"
    line = CStr(n) & ":" & CStr(r1) & ":" & CStr(r2) & ":" & CStr(d1) & ":" & CStr(d2) & ":" & CStr(m1) & ":" & Join(items, ",")
    crt.Screen.Synchronous = True
    crt.Screen.WaitForString "core-sw-01>", 5
    crt.Screen.Send "echo " & line & vbCr
    crt.Screen.WaitForString "core-sw-01>", 5
End Sub
''',
      ),
    ];

    var convertedCount = 0;
    var replayMatchedCount = 0;

    for (final entry in replayCorpus) {
      final jsRes = await converter.convert(entry.vbs, target: VbScriptTarget.javascript);
      final tsRes = await converter.convert(entry.vbs, target: VbScriptTarget.typescript);
      final pyRes = await converter.convert(entry.vbs, target: VbScriptTarget.python);

      expect(jsRes.ok, isTrue, reason: '${entry.name} JS: ${jsRes.errors.map((e) => e.message)}');
      expect(tsRes.ok, isTrue, reason: '${entry.name} TS: ${tsRes.errors.map((e) => e.message)}');
      expect(pyRes.ok, isTrue, reason: '${entry.name} PY: ${pyRes.errors.map((e) => e.message)}');
      convertedCount++;

      final jsTrace = await replayConverted(jsRes.code, scenario: entry.scenario, isPython: false, isJScript: true);
      final tsTrace = await replayConverted(tsRes.code, scenario: entry.scenario, isPython: false, isJScript: true);
      final pyTrace = await replayConverted(pyRes.code, scenario: entry.scenario, isPython: true, isJScript: false);

      expect(jsTrace.cmds, entry.expectedCmds, reason: '${entry.name} JS commands');
      expect(tsTrace.cmds, jsTrace.cmds, reason: '${entry.name} TS vs JS commands');
      expect(pyTrace.cmds, jsTrace.cmds, reason: '${entry.name} PY vs JS commands');
      expect(pyTrace.sent, jsTrace.sent, reason: '${entry.name} PY vs JS sent bytes');
      expect(pyTrace.dialogs, jsTrace.dialogs, reason: '${entry.name} PY vs JS dialogs');
      expect(pyTrace.files, jsTrace.files, reason: '${entry.name} PY vs JS written files');
      replayMatchedCount++;
    }

    expect(convertedCount, replayCorpus.length);
    expect(replayMatchedCount, replayCorpus.length);
  });

  test('A13 differential against real Windows cscript: bitwise, variant +, arrays, scoping, ByRef, loops, reserved ids',
      () async {
    final vbsCases = <({String name, String vbs})>[
      (
        name: 'bitwise_and_eager_eval',
        vbs: '''
Dim side
side = 0
Function Touch(v)
  side = side + 1
  Touch = v
End Function
Dim r1, r2, r3, r4, r5
r1 = 6 And 3
r2 = 4 Or 1
r3 = Not 0
r4 = 5 Xor 1
r5 = (False And (Touch(1) = 1))
OUT CStr(r1) & "," & CStr(r2) & "," & CStr(r3) & "," & CStr(r4) & "," & CStr(r5) & "," & CStr(side)
''',
      ),
      (
        name: 'empty_counter_and_variant_add',
        vbs: '''
Dim c
c = c + 1
c = c + 1
c = c + 1
OUT CStr(c) & "," & CStr("1" + 2) & "," & CStr(IsEmpty(uninitVar))
''',
      ),
      (
        name: 'split_array_indexing_and_func_return_read',
        vbs: '''
Function Acc(n)
  Dim i
  For i = 1 To n
    Acc = Acc + i
  Next
End Function
Dim p
p = Split("a,b,c", ",")
OUT p(1) & ":" & CStr(Acc(4))
''',
      ),
      (
        name: 'exit_do_inside_for_and_for_final_val',
        vbs: '''
Dim i, s
s = 0
Do
  For i = 1 To 5
    s = s + 1
    If i = 2 Then Exit Do
  Next
  s = s + 1000
Loop
Dim j
For j = 1 To 3
Next
OUT CStr(s) & "," & CStr(j)
''',
      ),
      (
        name: 'byval_paren_byref_forwarding_and_expr_call',
        vbs: '''
Function Inc(x)
  x = x + 1
  Inc = x * 10
End Function
Sub B(x)
  x = x & "o"
End Sub
Sub A(x)
  x = x & "i"
  B x
End Sub
Dim n, m, k, s
n = 5
Inc (n)
m = 5
k = Inc(m) + 1
s = "s"
A s
OUT CStr(n) & "," & CStr(m) & "," & CStr(k) & "," & s
''',
      ),
      (
        name: 'intdiv_mod_loose_eq_instr_cint_reserved_and_global_sub',
        vbs: '''
Sub Bump()
  g = g + 1
End Sub
Dim g, pass, default
g = 10
Bump
pass = 7
default = 8
OUT CStr(2.5 \\ 1) & "," & CStr(-7 Mod 3) & "," & CStr(7 Mod -3) & "," & CStr(10 = "10") & "," & CStr(CInt("3.5")) & "," & CStr(InStr(1, "Hello World", "WORLD", 1)) & "," & CStr(InStr(1, "Hello World", "WORLD", 0)) & "," & CStr(g) & "," & CStr(pass + default)
''',
      ),
    ];

    for (final c in vbsCases) {
      // 1. Run in real Windows cscript when on Windows to establish ground truth.
      String? expectedFromCscript;
      if (Platform.isWindows) {
        final tmpVbs = File(p.join(Directory.systemTemp.path, 'zest_cscript_${c.name}.vbs'));
        final vbsForCscript = 'Sub OUT(s)\n  WScript.Echo s\nEnd Sub\n${c.vbs}';
        tmpVbs.writeAsStringSync(vbsForCscript);
        try {
          final proc = Process.runSync('cscript', ['//Nologo', tmpVbs.path]);
          expect(proc.exitCode, 0, reason: 'cscript failed on ${c.name}: ${proc.stderr}');
          expectedFromCscript = '${proc.stdout}'.trim();
        } finally {
          if (tmpVbs.existsSync()) tmpVbs.deleteSync();
        }
      }

      // 2. Replace OUT with crt.Screen.Send and replay JS, TS, and Python!
      final vbsForZest = '''
Sub OUT(s)
  crt.Screen.Send "echo " & CStr(s) & vbCr
End Sub
crt.Screen.Synchronous = True
crt.Screen.WaitForString "core-sw-01>", 5
${c.vbs}
''';
      final jsRes = await converter.convert(vbsForZest, target: VbScriptTarget.javascript);
      final tsRes = await converter.convert(vbsForZest, target: VbScriptTarget.typescript);
      final pyRes = await converter.convert(vbsForZest, target: VbScriptTarget.python);

      expect(jsRes.ok, isTrue, reason: '${c.name} JS convert errors: ${jsRes.errors.map((e) => e.message)}');
      expect(tsRes.ok, isTrue, reason: '${c.name} TS convert errors: ${tsRes.errors.map((e) => e.message)}');
      expect(pyRes.ok, isTrue, reason: '${c.name} PY convert errors: ${pyRes.errors.map((e) => e.message)}');

      final jsTrace = await replayConverted(jsRes.code, scenario: FakeDeviceScenario.normalRouter, isPython: false, isJScript: true);
      final tsTrace = await replayConverted(tsRes.code, scenario: FakeDeviceScenario.normalRouter, isPython: false, isJScript: true);
      final pyTrace = await replayConverted(pyRes.code, scenario: FakeDeviceScenario.normalRouter, isPython: true, isJScript: false);

      expect(tsTrace.cmds, jsTrace.cmds, reason: '${c.name} TS vs JS');
      expect(pyTrace.cmds, jsTrace.cmds, reason: '${c.name} PY vs JS');
      if (expectedFromCscript != null) {
        expect(jsTrace.cmds, ['echo $expectedFromCscript'], reason: '${c.name} vs real cscript');
        expect(pyTrace.cmds, ['echo $expectedFromCscript'], reason: '${c.name} PY vs real cscript');
      }
    }
  });

  test('never-guesses refusals report exact line numbers and actionable hints', () async {
    final refusals = <({String name, String vbs, String expectedCode, int expectedLine})>[
      (
        name: 'on_error_resume_next',
        vbs: 'Dim x\nOn Error Resume Next\nx = 1\n',
        expectedCode: 'unsupported_on_error',
        expectedLine: 2,
      ),
      (
        name: 'wscript_shell_createobject',
        vbs: 'Dim sh\nSet sh = CreateObject("WScript.Shell")\n',
        expectedCode: 'unsupported_createobject',
        expectedLine: 2,
      ),
      (
        name: 'excel_application_createobject',
        vbs: 'Set xl = CreateObject("Excel.Application")\n',
        expectedCode: 'unsupported_createobject',
        expectedLine: 1,
      ),
      (
        name: 'execute_dynamic_code',
        vbs: 'x = 1\nExecute "x = 2"\n',
        expectedCode: 'unsupported_dynamic_exec',
        expectedLine: 2,
      ),
      (
        name: 'eval_dynamic_code',
        vbs: 'y = Eval("1 + 2")\n',
        expectedCode: 'unsupported_dynamic_exec',
        expectedLine: 1,
      ),
      (
        name: 'getobject_com',
        vbs: 'Set obj = GetObject("winmgmts:")\n',
        expectedCode: 'unsupported_getobject',
        expectedLine: 1,
      ),
      (
        name: 'class_definition',
        vbs: 'Class Foo\nEnd Class\n',
        expectedCode: 'unsupported_class',
        expectedLine: 1,
      ),
      (
        name: 'option_explicit_undeclared',
        vbs: 'Option Explicit\nx = 1\n',
        expectedCode: 'undeclared_variable',
        expectedLine: 2,
      ),
      (
        name: 'new_regexp_refusal',
        vbs: 'Dim r\nSet r = New RegExp\n',
        expectedCode: 'unsupported_new_object',
        expectedLine: 2,
      ),
      (
        name: 'wscript_createobject_refusal',
        vbs: 'Dim sh\nSet sh = WScript.CreateObject("WScript.Shell")\n',
        expectedCode: 'unsupported_wscript',
        expectedLine: 2,
      ),
      (
        name: 'unsupported_builtin_typename',
        vbs: 'Dim x\nx = TypeName(1)\n',
        expectedCode: 'unsupported_builtin',
        expectedLine: 2,
      ),
      (name: 'wscript_echo', vbs: 'x = 1\nWScript.Echo x\n', expectedCode: 'unsupported_wscript', expectedLine: 2),
      (name: 'now', vbs: 'Dim x\n\nx = Now\n', expectedCode: 'unsupported_builtin', expectedLine: 3),
      (name: 'date_in_text', vbs: 'x = "log-" & Date\n', expectedCode: 'unsupported_builtin', expectedLine: 1),
      (name: 'timer', vbs: 't = Timer\n', expectedCode: 'unsupported_builtin', expectedLine: 1),
      (name: 'rnd', vbs: 'x = 1\nx = Int(Rnd * 5)\n', expectedCode: 'unsupported_builtin', expectedLine: 2),
      (name: 'unknown_constant', vbs: 'x = 1\nMsgBox "a", vbMsgBoxHelpButton\n', expectedCode: 'unsupported_constant', expectedLine: 2),
      (name: 'forreading_not_set', vbs: 'Set f = CreateObject("Scripting.FileSystemObject")\nSet t = f.OpenTextFile("a", ForReading)\n', expectedCode: 'undefined_name', expectedLine: 2),
      (name: 'err_object', vbs: 'x = 1\nIf Err.Number <> 0 Then x = 2\n', expectedCode: 'unsupported_on_error', expectedLine: 2),
      (name: 'null', vbs: 'Dim x\nx = Null\n', expectedCode: 'unsupported_null', expectedLine: 2),
      (name: 'unknown_function', vbs: 'x = 1\nx = Foo(x)\n', expectedCode: 'undefined_name', expectedLine: 2),
      (name: 'unknown_sub', vbs: 'x = 1\nFoo x\n', expectedCode: 'undefined_name', expectedLine: 2),
      (name: 'unknown_crt_member', vbs: 'crt.Screen.Send "a"\ncrt.Window.Show 1\n', expectedCode: 'unsupported_member', expectedLine: 2),
      (name: 'unknown_screen_member_in_with', vbs: 'With crt.Screen\n  .Send "a"\n  .Print\nEnd With\n', expectedCode: 'unsupported_member', expectedLine: 3),
      (name: 'read_only_member', vbs: 'x = 1\ncrt.Screen.Rows = 5\n', expectedCode: 'illegal_assignment', expectedLine: 2),
      (name: 'too_many_values', vbs: 'x = 1\nMsgBox "a", 0, "t", "help.chm", 5\n', expectedCode: 'wrong_arguments', expectedLine: 2),
      (name: 'missing_value', vbs: 'Sub S(a, b)\nEnd Sub\nS 1\n', expectedCode: 'wrong_arguments', expectedLine: 3),
      (name: 'call_without_call', vbs: 'x = 1\ncrt.Screen.WaitForString("a", 5)\n', expectedCode: 'SyntaxError', expectedLine: 2),
      (name: 'const_is_set', vbs: 'Const A = 1\nA = 2\n', expectedCode: 'illegal_assignment', expectedLine: 2),
      (name: 'fixed_array_resized', vbs: 'Dim a(2)\nReDim a(3)\n', expectedCode: 'illegal_assignment', expectedLine: 2),
      (name: 'array_set_as_a_whole', vbs: 'Dim a(2)\na = Split("x y")\n', expectedCode: 'illegal_assignment', expectedLine: 2),
      (name: 'two_dimensions', vbs: 'x = 1\nDim m(1, 2)\n', expectedCode: 'unsupported_array', expectedLine: 2),
      (name: 'array_made_in_a_loop', vbs: 'For i = 1 To 2\n  Dim z(2)\nNext\n', expectedCode: 'unsupported_array', expectedLine: 2),
      (name: 'date_literal', vbs: 'x = 1\nx = #1/31/2026#\n', expectedCode: 'unsupported_date', expectedLine: 2),
      (name: 'erase', vbs: 'a = Array(1)\nErase a\n', expectedCode: 'unsupported_builtin', expectedLine: 2),
      (name: 'sub_as_a_value', vbs: 'Sub S\nEnd Sub\nx = S\n', expectedCode: 'sub_in_expression', expectedLine: 3),
      (name: 'object_without_set', vbs: 'x = 1\nd = CreateObject("Scripting.Dictionary")\n', expectedCode: 'SyntaxError', expectedLine: 2),
      (name: 'read_and_changed_in_one_expression', vbs: 'Function F(x)\n  x = x + 1\n  F = x\nEnd Function\nn = 1\ny = n + F(n)\n', expectedCode: 'unclear_order', expectedLine: 6),
      (name: 'whose_variable_depends_on_the_order', vbs: 'Sub S\n  y = 2\nEnd Sub\nS\nx = y\n', expectedCode: 'unclear_variable', expectedLine: 2),
      (name: 'cancelled_dialog_is_empty', vbs: 'x = InputBox("Name")\nIf IsEmpty(x) Then crt.Quit\n', expectedCode: 'unclear_cancel', expectedLine: 2),
      (name: 'not_in_a_calculation', vbs: 'x = 1\ny = "a" & Not x\n', expectedCode: 'SyntaxError', expectedLine: 2),
      (name: 'exit_do_outside', vbs: 'For i = 1 To 2\n  Exit Do\nNext\n', expectedCode: 'SyntaxError', expectedLine: 2),
      (name: 'open_block', vbs: 'x = 1\nIf x = 1 Then\n  x = 2\n', expectedCode: 'SyntaxError', expectedLine: 2),
      (name: 'open_text', vbs: 'x = 1\ny = "abc\n', expectedCode: 'SyntaxError', expectedLine: 2),
      (name: 'dictionary_key_renamed', vbs: 'Set d = CreateObject("Scripting.Dictionary")\nd.Key("a") = "b"\n', expectedCode: 'unsupported_member', expectedLine: 2),
    ];

    for (final c in refusals) {
      final res = await converter.convert(c.vbs, target: VbScriptTarget.javascript);
      expect(res.ok, isFalse, reason: '${c.name} must be refused');
      expect(res.errors, isNotEmpty);
      expect(res.errors.first.code, c.expectedCode, reason: c.name);
      expect(res.errors.first.line, c.expectedLine, reason: c.name);
      expect(res.errors.first.hint, isNotEmpty, reason: c.name);
    }
  });

  // vbscript_cases.txt: what cscript prints, recorded, and compared with it on Windows.
  test('converted scripts print what cscript prints, in all three languages', () async {
    final cases = _vbsCases();
    expect(cases.length, greaterThan(300));
    final differing = <String>[];
    CrtScriptHost host() =>
        CrtScriptHost(hosts: TestHosts([_kVbsRouter]), connector: TestConnector((_) async => FakeNetworkDevice()));

    Future<void> cscript(_VbsCase c, Directory dir, int i) async {
      final file = File(p.join(dir.path, 'case$i.vbs'));
      file.writeAsStringSync('Sub OUT(s)\r\n  WScript.Echo "[" & CStr(s) & "]"\r\nEnd Sub\r\n${c.source.replaceAll('\n', '\r\n')}', encoding: latin1);
      final r = await Process.run('cscript', ['//Nologo', file.path], stdoutEncoding: latin1, stderrEncoding: latin1);
      final said = ['${r.stdout}'.replaceAll('\r\n', '\n').trim(), if ('${r.stderr}'.trim().isNotEmpty) '!error'].join('\n').trim();
      if (said != c.prints && !c.source.contains(RegExp(r'[^\x00-\x7f]'))) {
        differing.add('${c.name}: recorded\n${c.prints}\ncscript\n$said');
      }
    }

    if (Platform.isWindows) {
      final dir = Directory.systemTemp.createTempSync('zest_cscript_');
      try {
        for (var i = 0; i < cases.length; i += 3) {
          await Future.wait([for (var j = i; j < i + 3 && j < cases.length; j++) cscript(cases[j], dir, j)]);
        }
      } finally {
        dir.deleteSync(recursive: true);
      }
    }

    for (final c in cases) {
      final vbs = 'Sub OUT(s)\n  crt.Screen.Send "[" & CStr(s) & "]"\nEnd Sub\n${c.source}';
      for (final target in VbScriptTarget.values) {
        final converted = await converter.convert(vbs, target: target);
        if (!converted.ok) {
          differing.add('${c.name}, $target: refused, ${converted.errors.map((e) => '${e.line} ${e.message}')}');
          continue;
        }
        final r = await runner
            .start(converted.code, host(), timeout: const Duration(seconds: 30), extraPrelude: _kPrintingCrt)
            .done;
        final said = [...r.output, if (r.error != null) '!error'].join('\n').trim();
        if (said != c.prints) {
          differing.add('${c.name}, ${target.id}: expected\n${c.prints}\nsaid\n$said\n${r.error ?? ''}');
        }
      }
    }
    expect(differing, isEmpty, reason: differing.join('\n\n'));
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('SecureCRT names are found in any case, with or without parentheses, and get what they take', () async {
    const vbs = '''
sub main
  set tab = crt.getscripttab
  tab.screen.synchronous = true
  tab.SCREEN.send 42 & vbcr
  if tab.screen.waitforstring("#", 5) then crt.sleep 100 : tab.screen.Send True
  hit = tab.Screen.WaitForStrings(Array("a", "b"), 5)
  answer = msgbox("Go" & "?", vbYesNo + vbQuestion, "Title")
  name = InputBox("Name", , "me")
  crt.quit
end sub
''';
    final js = await converter.convert(vbs);
    expect(js.ok, isTrue, reason: '${js.errors.map((e) => '${e.line} ${e.message}')}');
    for (final said in [
      'tab = crt.GetScriptTab();',
      'tab.Screen.Synchronous = true;',
      r'tab.Screen.Send(_vbs.str(42) + "\r");',
      'if (tab.Screen.WaitForString("#", 5)) {',
      'crt.Sleep(100);',
      'tab.Screen.Send(_vbs.str(true));',
      'hit = tab.Screen.WaitForStrings(["a", "b"], 5);',
      'answer = crt.Dialog.MessageBox("Go" + "?", "Title", 4 + 32);',
      'name = crt.Dialog.Prompt("Name", "", "me", false);',
      'crt.Quit();',
      'main();',
    ]) {
      expect(js.code, contains(said));
    }
    final py = await converter.convert(vbs, target: VbScriptTarget.python);
    expect(py.code, contains('answer = crt.Dialog.MessageBox("Go" + "?", "Title", 4 + 32)'));
    expect(py.code, contains('name = crt.Dialog.Prompt("Name", "", "me", False)'));
  });

  test('a script that uses files says at its top that ZestSSH stops it there', () async {
    const vbs = 'Set f = CreateObject("Scripting.FileSystemObject")\nIf f.FileExists("a.txt") Then x = 1\n';
    for (final target in VbScriptTarget.values) {
      final r = await converter.convert(vbs, target: target);
      expect(r.ok, isTrue);
      expect(r.code, contains('ZestSSH does not let a script do that'));
    }
  });

  test('every refusal is the same in the three languages', () async {
    for (final target in VbScriptTarget.values) {
      final r = await converter.convert('x = Now\nOn Error Resume Next\ny = 1\nz = New RegExp\n', target: target);
      expect(r.ok, isFalse);
      expect(r.code, isEmpty);
      expect([for (final e in r.errors) (e.line, e.code)], [(2, 'unsupported_on_error'), (4, 'unsupported_new_object')]);
    }
  });

  test('Node.js loads the exact same single-source ES module and matches QuickJS output byte-for-byte', () async {
    const sample = '''
Sub Main
    crt.Screen.Send "show version" & vbCr
    crt.Screen.WaitForString "#", 5
End Sub
''';
    final appRes = await converter.convert(sample, target: VbScriptTarget.python);
    expect(appRes.ok, isTrue);

    final nodeRes = Process.runSync('node', [
      '--input-type=module',
      '-e',
      '''
import { convertVbScript } from './tool/scripting/vbscript_converter/vbscript_converter.mjs';
const r = convertVbScript(${Uri.encodeComponent(sample) == '' ? '""' : 'decodeURIComponent("${Uri.encodeComponent(sample)}")'}, { target: 'python' });
if (!r.ok) process.exit(2);
process.stdout.write(r.code);
''',
    ]);
    expect(nodeRes.exitCode, 0, reason: '${nodeRes.stderr}');
    expect(nodeRes.stdout, appRes.code);
  });

  test('bundled asset copy matches tool single-source converter byte-for-byte', () {
    final toolSrc = File(VbScriptConverterService.kToolEnginePath).readAsStringSync().replaceAll('\r\n', '\n');
    final assetFile = File(VbScriptConverterService.kAssetEnginePath);
    expect(assetFile.existsSync(), isTrue);
    expect(assetFile.readAsStringSync().replaceAll('\r\n', '\n'), toolSrc);
  });
}
