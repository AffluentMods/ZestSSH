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
  typescript('typescript', 'TypeScript'),
  jscript('jscript', 'JScript'),
  python('python', 'Python');

  const ScriptLanguage(this.id, this.label);

  /// As the language line, the engine's request and MCP say it.
  final String id;

  /// Its name, the same in every language of the app.
  final String label;

  static ScriptLanguage? byId(String? id) => switch (id?.trim().toLowerCase()) {
        'javascript' || 'js' => ScriptLanguage.javascript,
        'typescript' || 'ts' => ScriptLanguage.typescript,
        'jscript' => ScriptLanguage.jscript,
        'python' || 'python3' || 'py' => ScriptLanguage.python,
        _ => null,
      };
}

final _languageLine = RegExp(r'^\s*(?://|#)\s*zest-language\s*:\s*(\S*)\s*$');
final _secureCrtLanguageLine = RegExp(
  r'^\s*(?://|#)\s*\$language\s*=\s*["\x27]([^"\x27]+)["\x27]',
  caseSensitive: false,
);

/// The line a TypeScript script carries.
const kTypeScriptLine = '// zest-language: typescript';

/// The line a JScript script carries.
const kJScriptLine = '// zest-language: jscript';

/// The line a Python script carries.
const kPythonLine = '# zest-language: python';

/// Where [source]'s language line is: its index among the lines (split at \n), or null where it has
/// none among its first [kScriptApiVersionLines].
int? _languageLineIndex(List<String> lines) {
  for (var i = 0; i < lines.length && i < kScriptApiVersionLines; i++) {
    if (_languageLine.hasMatch(lines[i].replaceAll('\r', ''))) return i;
  }
  return null;
}

/// The language [source] says it is written in: JavaScript where it says none, null where its line
/// names one this ZestSSH does not run. Also detects SecureCRT `# $language = "Python"` and
/// `// $language = "JScript"` headers when no explicit zest-language header is present.
ScriptLanguage? scriptLanguageOf(String source) {
  final lines = source.split('\n');
  final at = _languageLineIndex(lines);
  if (at != null) {
    return ScriptLanguage.byId(_languageLine.firstMatch(lines[at].replaceAll('\r', ''))!.group(1));
  }
  for (var i = 0; i < lines.length && i < kScriptApiVersionLines; i++) {
    final m = _secureCrtLanguageLine.firstMatch(lines[i].replaceAll('\r', ''));
    if (m != null) {
      final raw = m.group(1)!.trim().toLowerCase();
      if (raw == 'python' || raw == 'python3') return ScriptLanguage.python;
      if (raw == 'jscript') return ScriptLanguage.jscript;
    }
  }
  return ScriptLanguage.javascript;
}

/// What [source]'s language line says, as written (for an error that names it), or null.
String? scriptLanguageWords(String source) {
  final lines = source.split('\n');
  final at = _languageLineIndex(lines);
  return at == null ? null : _languageLine.firstMatch(lines[at].replaceAll('\r', ''))!.group(1);
}

/// [source] said to be in [language]: writes or updates the language header in place; JavaScript
/// removes the header. Nothing else of the text changes.
String withScriptLanguage(String source, ScriptLanguage language) {
  final lines = source.split('\n');
  final at = _languageLineIndex(lines);
  if (language == ScriptLanguage.javascript) {
    if (at == null) return source;
    lines.removeAt(at);
    return lines.join('\n');
  }
  final header = switch (language) {
    ScriptLanguage.typescript => kTypeScriptLine,
    ScriptLanguage.jscript => kJScriptLine,
    ScriptLanguage.python => kPythonLine,
    ScriptLanguage.javascript => '',
  };
  if (at != null) {
    final crlf = lines[at].endsWith('\r');
    lines[at] = crlf ? '$header\r' : header;
    return lines.join('\n');
  }
  final crlf = source.contains('\r\n');
  return source.isEmpty ? '$header\n' : '$header${crlf ? '\r\n' : '\n'}$source';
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
      ScriptLanguage.jscript => '''$kJScriptLine
// zest-api: 1
// JScript compatibility mode with SecureCRT crt.* and scoped Scripting.FileSystemObject.

crt.Session.Connect("/SSH2 web-01");
crt.Screen.Synchronous = true;
crt.Screen.Send("show version\\r");
crt.Screen.WaitForString("#", 10);
// Or use zest.session.open(...) directly.
''',
      ScriptLanguage.python => '''$kPythonLine
# zest-api: 1
# Python 3 sandbox with SecureCRT crt.* compatibility and zest.session.open(...).

crt.Session.Connect("/SSH2 web-01")
crt.Screen.Synchronous = True
crt.Screen.Send("show version\\r")
if crt.Screen.WaitForString("#", 10):
    print("Prompt reached")
''',
    };
