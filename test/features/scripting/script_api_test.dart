import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/script_api.dart';

/// The one API table (5.0, step 1): its calls are what the JavaScript layer, the reference and
/// the runner's checks come from, so the table itself is held to its rules here.
void main() {
  test('the first calls, no more, each with a sentence, a return and its flags', () {
    expect([for (final c in kScriptApi) c.name], [
      'hosts.list', 'session.open', 'session.send', 'secret', 'session.sendSecret', 'session.waitFor', 'session.read',
      'session.run', 'session.close', 'session.next', 'session.take', 'sleep', 'log', 'fail',
    ]);
    // The layer's own (a regular expression's wait, matched in the sandbox; a secret's typing, which send
    // makes of a zest.secret) are not on zest.
    expect({for (final c in kScriptApi) if (!c.forScripts) c.name}, {'session.next', 'session.take', 'session.sendSecret'});
    for (final c in kScriptApi) {
      expect(c.about.trim(), isNotEmpty, reason: c.name);
      expect(c.returns.trim(), isNotEmpty, reason: c.name);
      for (final p in c.params) {
        expect(p.about.trim(), isNotEmpty, reason: '${c.name} ${p.name}');
      }
      // What changes a server is never "reads only".
      if (c.sendsToServer) expect(c.readsOnly, isFalse, reason: c.name);
      if (c.needsYes) expect(c.sendsToServer, isTrue, reason: c.name);
    }
    expect(kScriptApiByName.length, kScriptApi.length, reason: 'names are unique');
    // Signing in, typing and running are the ones that may need a yes (the review of step 1: opening
    // signs in as the person would); nothing that only reads does.
    expect({for (final c in kScriptApi) if (c.needsYes) c.name}, {'session.open', 'session.send', 'session.sendSecret', 'session.run'});
    expect({for (final c in kScriptApi) if (c.sendsToServer) c.name},
        {'session.open', 'session.send', 'session.sendSecret', 'session.run'});
  });

  test("parameter names are plain identifiers that cannot hide the layer's own helpers", () {
    final identifier = RegExp(r'^[a-z][A-Za-z0-9]*$');
    for (final c in kScriptApi) {
      expect(identifier.hasMatch(c.member), isTrue, reason: c.name);
      for (final p in c.params) {
        expect(identifier.hasMatch(p.name), isTrue, reason: '${c.name} ${p.name}');
        expect(p.name, isNot(anyOf('options', 'session', 'opened')), reason: '${c.name}: a name the layer uses');
      }
      // Options come after the positional ones, and a positional one that is optional comes last.
      final positional = c.params.where((p) => p.positional).toList();
      expect(positional.skipWhile((p) => p.required).every((p) => !p.required), isTrue, reason: c.name);
    }
    final layer = scriptApiLayer();
    // Its helpers, and what a session's methods see beside their own parameters.
    final session = layer.substring(layer.indexOf('const __session ='), layer.indexOf('globalThis.zest'));
    for (final helper in [
      ...RegExp(r'^const (\w+) =', multiLine: true).allMatches(layer).map((m) => m.group(1)!),
      ...RegExp(r'(?:const|let) (\w+) =').allMatches(session).map((m) => m.group(1)!),
    ]) {
      expect(helper, startsWith('__'), reason: 'every helper of the layer begins with __: $helper');
    }
    expect(layer, contains('globalThis.zest = __freeze('));
    expect(RegExp(r'globalThis\.\w+').allMatches(layer).map((m) => m.group(0)).toSet(), {'globalThis.zest'});
  });

  test('how a script writes each call', () {
    String sig(String name) => kScriptApiByName[name]!.signature;
    expect(sig('hosts.list'), 'zest.hosts.list({ query })');
    expect(sig('session.open'), 'zest.session.open(hostId)');
    expect(sig('session.waitFor'), 'session.waitFor(pattern, { timeoutMs })');
    expect(sig('session.close'), 'session.close()');
    expect(sig('fail'), 'zest.fail(message)');
  });

  group('the runner checks arguments against the table', () {
    Object? fails(String name, Map<String, Object?> args) {
      try {
        checkScriptArguments(kScriptApiByName[name]!, args);
        return null;
      } on ScriptCallError catch (e) {
        return e.code;
      }
    }

    test('right ones pass, as their types', () {
      final waited = checkScriptArguments(kScriptApiByName['session.waitFor']!, {
        'session': 's1',
        'pattern': {'regex': r'^\$ ', 'flags': 'mi'},
        'timeoutMs': 5000.0,
      });
      expect(waited['timeoutMs'], 5000);
      final p = waited['pattern']! as ScriptPattern;
      // A regular expression is kept as the script wrote it, never compiled here.
      expect((p.source, p.flags, p.text), (r'^\$ ', 'mi', null));
      final text = checkScriptArguments(kScriptApiByName['session.waitFor']!, {'session': 's1', 'pattern': {'text': 'a.b(c)'}})['pattern']! as ScriptPattern;
      expect((text.text, text.source), ('a.b(c)', null));
      expect(checkScriptArguments(kScriptApiByName['hosts.list']!, {}), isEmpty);
    });

    test('wrong ones are refused with bad_argument', () {
      expect(fails('sleep', {'ms': 'soon'}), 'bad_argument');
      expect(fails('sleep', {'ms': -1}), 'bad_argument');
      expect(fails('sleep', {'ms': 3600001}), 'bad_argument');
      expect(fails('sleep', {'ms': 2.5}), 'bad_argument');
      expect(fails('sleep', {}), 'bad_argument');
      expect(fails('sleep', {'ms': 1, 'extra': true}), 'bad_argument');
      expect(fails('session.send', {'text': 'x'}), 'bad_argument', reason: 'no session');
      expect(fails('session.send', {'session': 's1'}), 'bad_argument');
      expect(fails('session.waitFor', {'session': 's1', 'pattern': 'plain string'}), 'bad_argument');
      expect(fails('session.waitFor', {'session': 's1', 'pattern': {'text': ''}}), 'bad_argument');
      expect(fails('session.waitFor', {'session': 's1', 'pattern': {'regex': 'x', 'flags': 'q'}}), 'bad_argument');
      expect(fails('session.take', {'to': 3}), 'bad_argument', reason: 'a session layer call carries its session');
      expect(fails('session.read', {'session': 's1', 'lines': 0}), 'bad_argument');
      expect(fails('hosts.list', {'query': 3}), 'bad_argument');
    });
  });
}
