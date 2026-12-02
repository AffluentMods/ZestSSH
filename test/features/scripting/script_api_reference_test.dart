import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/script_api.dart';

/// The scripting API's plain-text reference (tool/scripting/api-reference.md), which a person or
/// an AI reads to write a script: every call of the table with its parameters, what it returns,
/// what it does and its flags. Written by this test with
/// `--dart-define=ZEST_WRITE_SCRIPT_REFERENCE=true`; otherwise it fails while the file is out of
/// date, so the reference always says what the table says.
void main() {
  const path = 'tool/scripting/api-reference.md';
  const write = bool.fromEnvironment('ZEST_WRITE_SCRIPT_REFERENCE');

  test('tool/scripting/api-reference.md says what the API table says', () {
    final expected = scriptApiReference();
    final file = File(path);
    if (write) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(expected);
    }
    expect(file.existsSync(), isTrue, reason: 'write it with --dart-define=ZEST_WRITE_SCRIPT_REFERENCE=true');
    expect(file.readAsStringSync().replaceAll('\r\n', '\n'), expected,
        reason: 'out of date: run this test with --dart-define=ZEST_WRITE_SCRIPT_REFERENCE=true');
    for (final c in kScriptApi) {
      // Every call a script makes; the layer's own (a regular expression's wait) are not its to make.
      expect(expected, c.forScripts ? contains('## `${c.signature}`') : isNot(contains(c.name)), reason: c.name);
    }
    expect(expected, isNot(contains(String.fromCharCode(0x2014))));
    expect(expected, isNot(contains(String.fromCharCode(0x2013))));
  });

  // The docs site's (5.0, step 4): the same calls, and the MCP server's tools, from the same tables.
  test('docs/scripting/api-reference.md says what the tables say: the calls and the MCP tools', () {
    const docs = 'docs/scripting/api-reference.md';
    final expected = scriptingDocsReference();
    final file = File(docs);
    if (write) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(expected);
    }
    expect(file.existsSync(), isTrue, reason: 'write it with --dart-define=ZEST_WRITE_SCRIPT_REFERENCE=true');
    expect(file.readAsStringSync().replaceAll('\r\n', '\n'), expected,
        reason: 'out of date: run this test with --dart-define=ZEST_WRITE_SCRIPT_REFERENCE=true');
    for (final c in kScriptApi.where((c) => c.forScripts)) {
      expect(expected, contains('### `${c.signature}`'), reason: c.name);
    }
    for (final t in kMcpTools) {
      expect(expected, contains('### `${t.name}`: ${t.title}'), reason: t.name);
      for (final p in t.params) {
        expect(expected, contains('- `${p.name}`'), reason: '${t.name}.${p.name}');
      }
    }
    expect(expected, isNot(contains(String.fromCharCode(0x2014))));
    expect(expected, isNot(contains(String.fromCharCode(0x2013))));
  });

  // TypeScript (5.0): zest.d.ts, the same table as declarations, which the docs show and the app gives.
  test('docs/scripting/zest.d.ts declares every call of the API table, with its parameters and types', () {
    const path = 'docs/scripting/zest.d.ts';
    final expected = scriptApiDeclarations();
    final file = File(path);
    if (write) file.writeAsStringSync(expected);
    expect(file.existsSync(), isTrue, reason: 'write it with --dart-define=ZEST_WRITE_SCRIPT_REFERENCE=true');
    expect(file.readAsStringSync().replaceAll('\r\n', '\n'), expected,
        reason: 'out of date: run this test with --dart-define=ZEST_WRITE_SCRIPT_REFERENCE=true');
    expect(scriptingDocsReference(), contains(expected), reason: 'the docs page shows it');
    for (final c in kScriptApi) {
      if (!c.forScripts) {
        // The layer's own calls are not the script's to make.
        expect(expected, isNot(contains(' ${c.member}(')), reason: c.name);
        continue;
      }
      expect(c.tsReturns, isNotEmpty, reason: '${c.name} says what it gives as TypeScript');
      final returns = c.kind == ScriptCallKind.layerFunction || c.kind == ScriptCallKind.throws
          ? c.tsReturns
          : 'Promise<${c.tsReturns}>';
      final line = expected.split('\n').firstWhere((l) => l.trimLeft().startsWith('${c.member}('),
          orElse: () => fail('${c.name} is not declared'));
      expect(line, endsWith('): $returns;'), reason: c.name);
      for (final p in c.params) {
        expect(line, contains('${p.name}${p.required ? '' : '?'}: ${p.typeScript}'), reason: '${c.name}.${p.name}');
      }
      if (c.onSession) {
        expect(expected.indexOf(line), greaterThan(expected.indexOf('interface ZestSession {')), reason: c.name);
        expect(expected.indexOf(line), lessThan(expected.indexOf('declare const zest')), reason: c.name);
      } else if (c.namespace != null) {
        expect(expected, contains('  readonly ${c.namespace}: {'), reason: c.name);
      }
    }
    // The parameter kinds as TypeScript says them.
    expect(kScriptApiByName['session.waitFor']!.params.first.typeScript, 'string | RegExp');
    expect(kScriptApiByName['sleep']!.params.first.typeScript, 'number');
    expect(kScriptApiByName['session.send']!.params.first.typeScript, 'string | ZestSecret');
    expect(expected, isNot(contains(String.fromCharCode(0x2014))));
    expect(expected, isNot(contains(String.fromCharCode(0x2013))));
  });
}
