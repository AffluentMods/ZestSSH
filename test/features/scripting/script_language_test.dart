import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart' show scriptSourceMark;
import 'package:zestssh/features/scripting/script_api.dart' show kScriptApiVersionLines, scriptApiVersionOf;
import 'package:zestssh/features/scripting/script_language.dart';

/// A script's language (5.0) is a line of its text, as its API version is: `// zest-language: typescript`
/// among its first lines; none is JavaScript. So no column, no sync change: the text carries it, and an
/// older ZestSSH round-trips it as it is.
void main() {
  test('the line says the language; none is JavaScript; an unknown one is said as it is', () {
    expect(scriptLanguageOf("zest.log('hi')"), ScriptLanguage.javascript);
    expect(scriptLanguageOf('// zest-language: typescript\nlet a: number = 1;'), ScriptLanguage.typescript);
    expect(scriptLanguageOf("'use strict';\r\n//zest-language:TS\r\n"), ScriptLanguage.typescript);
    expect(scriptLanguageOf('// zest-api: 1\n// zest-language: javascript\n1'), ScriptLanguage.javascript);
    expect(scriptLanguageOf('// zest-language: js'), ScriptLanguage.javascript);
    expect(scriptLanguageOf('// zest-language: python\n'), ScriptLanguage.python);
    expect(scriptLanguageOf('# zest-language: python\n'), ScriptLanguage.python);
    expect(scriptLanguageOf('# \$language = "Python"\n'), ScriptLanguage.python);
    expect(scriptLanguageOf('// zest-language: jscript\n'), ScriptLanguage.jscript);
    expect(scriptLanguageOf('// \$language = "JScript"\n'), ScriptLanguage.jscript);
    expect(scriptLanguageOf('// zest-language: ruby\n'), isNull);
    expect(scriptLanguageWords('// zest-language: ruby\n'), 'ruby');
    expect(scriptLanguageWords('1'), isNull);
    expect(scriptLanguageOf('${'\n' * kScriptApiVersionLines}// zest-language: typescript'), ScriptLanguage.javascript,
        reason: 'past its first lines');
  });

  test('the picker writes the line, or takes it out, and changes nothing else', () {
    const js = "// zest-api: 1\nconst s = await zest.session.open('h1');\n";
    final ts = withScriptLanguage(js, ScriptLanguage.typescript);
    expect(ts, '// zest-language: typescript\n$js');
    expect(scriptLanguageOf(ts), ScriptLanguage.typescript);
    expect(scriptApiVersionOf(ts), 1, reason: 'its API version line is still among its first lines');
    expect(withScriptLanguage(ts, ScriptLanguage.typescript), ts, reason: 'once');
    expect(withScriptLanguage(ts, ScriptLanguage.javascript), js);
    expect(withScriptLanguage(js, ScriptLanguage.javascript), js);
    // A line already there is rewritten in place; Windows line ends stay.
    expect(withScriptLanguage('1;\r\n// zest-language: ts\r\n2;', ScriptLanguage.typescript),
        '1;\r\n// zest-language: typescript\r\n2;');
    expect(withScriptLanguage('a;\r\nb;', ScriptLanguage.typescript), '// zest-language: typescript\r\na;\r\nb;');
    expect(withScriptLanguage('', ScriptLanguage.typescript), '// zest-language: typescript\n');
    // A change of language is a change of the text: a workflow's approval is held to the new one.
    expect(scriptSourceMark(ts), isNot(scriptSourceMark(js)));
  });

  test('each starter says its language and its API version, and has no dash a person would not type', () {
    for (final l in ScriptLanguage.values) {
      final starter = scriptStarter(l);
      expect(scriptLanguageOf(starter), l);
      expect(scriptApiVersionOf(starter), 1);
      final crt = l == ScriptLanguage.jscript || l == ScriptLanguage.python;
      expect(starter, contains(crt ? 'crt.Session.Connect' : 'zest.session.open'));
      expect(starter, isNot(contains(String.fromCharCode(0x2014))));
      expect(starter, isNot(contains(String.fromCharCode(0x2013))));
    }
    expect(scriptStarter(ScriptLanguage.typescript), contains('ZestHost[]'));
    expect(ScriptLanguage.byId('TypeScript'), ScriptLanguage.typescript);
    expect(ScriptLanguage.byId('python'), ScriptLanguage.python);
    expect(ScriptLanguage.byId('jscript'), ScriptLanguage.jscript);
    expect(ScriptLanguage.byId('ruby'), isNull);
  });
}
