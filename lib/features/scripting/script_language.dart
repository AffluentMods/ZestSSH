import 'package:zestssh/features/scripting/script_api.dart' show kScriptApiVersionLines;

/// The language a script is written in (5.0): JavaScript, or TypeScript, whose types the engine
/// takes out before it runs the rest as JavaScript (packages/zest_native/rust/src/script/typescript.rs:
/// nothing is compiled, every line and column stays where the person wrote it).
///
/// A script says it on a line among its first lines, as it says its API version
/// (`// zest-api: N`): `// zest-language: typescript`. A script that says none is JavaScript. The
/// line is part of the script's text, so wherever the text goes (sync, a backup, a draft, an AI
/// app's read_script) its language goes with it, an older ZestSSH keeps it as it is, and a change
/// of language is a change of the text (its mark, which a workflow's approval is held to). The
/// Scripts page's picker writes and removes it.
enum ScriptLanguage {
  javascript('javascript', 'JavaScript'),
  typescript('typescript', 'TypeScript');

  const ScriptLanguage(this.id, this.label);

  /// As the language line, the engine's request and MCP say it.
  final String id;

  /// Its name, the same in every language of the app.
  final String label;

  static ScriptLanguage? byId(String? id) => switch (id?.trim().toLowerCase()) {
        'javascript' || 'js' => ScriptLanguage.javascript,
        'typescript' || 'ts' => ScriptLanguage.typescript,
        _ => null,
      };
}

final _languageLine = RegExp(r'^\s*//\s*zest-language\s*:\s*(\S*)\s*$');

/// The line a TypeScript script carries.
const kTypeScriptLine = '// zest-language: typescript';

/// Where [source]'s language line is: its index among the lines (split at \n), or null where it has
/// none among its first [kScriptApiVersionLines].
int? _languageLineIndex(List<String> lines) {
  for (var i = 0; i < lines.length && i < kScriptApiVersionLines; i++) {
    if (_languageLine.hasMatch(lines[i].replaceAll('\r', ''))) return i;
  }
  return null;
}

/// The language [source] says it is written in: JavaScript where it says none, null where its line
/// names one this ZestSSH does not run.
ScriptLanguage? scriptLanguageOf(String source) {
  final lines = source.split('\n');
  final at = _languageLineIndex(lines);
  if (at == null) return ScriptLanguage.javascript;
  return ScriptLanguage.byId(_languageLine.firstMatch(lines[at].replaceAll('\r', ''))!.group(1));
}

/// What [source]'s language line says, as written (for an error that names it), or null.
String? scriptLanguageWords(String source) {
  final lines = source.split('\n');
  final at = _languageLineIndex(lines);
  return at == null ? null : _languageLine.firstMatch(lines[at].replaceAll('\r', ''))!.group(1);
}

/// [source] said to be in [language]: TypeScript gets the language line (in place of the one it has,
/// else as its first line), JavaScript loses it. Nothing else of the text changes.
String withScriptLanguage(String source, ScriptLanguage language) {
  final lines = source.split('\n');
  final at = _languageLineIndex(lines);
  if (language == ScriptLanguage.javascript) {
    if (at == null) return source;
    lines.removeAt(at);
    return lines.join('\n');
  }
  if (at != null) {
    final crlf = lines[at].endsWith('\r');
    lines[at] = crlf ? '$kTypeScriptLine\r' : kTypeScriptLine;
    return lines.join('\n');
  }
  final crlf = source.contains('\r\n');
  return source.isEmpty ? '$kTypeScriptLine\n' : '$kTypeScriptLine${crlf ? '\r\n' : '\n'}$source';
}

/// What a new script starts as, in [language]: the first script of the guide, written for the
/// API's version 1, typed where it is TypeScript (the types are zest.d.ts's: scriptApiDeclarations).
String scriptStarter(ScriptLanguage language) => switch (language) {
      ScriptLanguage.javascript => '''// zest-api: 1
// Every call a script can make: docs.zestssh.com, the scripting reference.

const [web] = await zest.hosts.list({ query: "web-01" });
const s = await zest.session.open(web.id);
const { output, exitCode } = await s.run("df -h /");
if (exitCode !== 0) zest.fail("df failed on " + web.name);
console.log(output);
await s.close();
''',
      ScriptLanguage.typescript => '''$kTypeScriptLine
// zest-api: 1
// The API's types: zest.d.ts (the copy button beside the language, or docs.zestssh.com). Types
// are taken out before it runs; nothing is compiled.

const [web]: ZestHost[] = await zest.hosts.list({ query: "web-01" });
const s: ZestSession = await zest.session.open(web.id);
const { output, exitCode } = await s.run("df -h /");
if (exitCode !== 0) zest.fail(`df failed on \${web.name}`);
console.log(output);
await s.close();
''',
    };
