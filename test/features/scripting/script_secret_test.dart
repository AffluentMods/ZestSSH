import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/script_secrets.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/identity_secret_store.dart';

import 'script_test_support.dart';

/// zest.secret (a security review): a script needs no password written in it. It names
/// one saved in ZestSSH; send types it, the app looks it up, so the engine never holds it; the person is
/// asked the first time a run types it; what the host prints back has it masked; the record keeps its
/// name. Names and passwords are made up.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const source = "const s = await zest.session.open('h1');\n"
      "await s.waitFor('\$ ');\n"
      "const sent = await s.send(zest.secret('db'));\n"
      "await s.waitFor('\$ ');\n"
      "await s.send(zest.secret('db'));\n"
      "await s.waitFor('\$ ');\n"
      'const seen = await s.read();\n'
      "let missing; try { await s.send(zest.secret('nope')); } catch (e) { missing = e.code; }\n"
      "let asText; try { String(zest.secret('db')); } catch (e) { asText = e.code; }\n"
      "let joined; try { 'pw: ' + zest.secret('db'); } catch (e) { joined = e.code; }\n"
      "let ran; try { await s.run(zest.secret('db')); } catch (e) { ran = e.code; }\n"
      "let empty; try { zest.secret(''); } catch (e) { empty = e.code; }\n"
      "[sent, seen, missing, asText, joined, ran, empty, JSON.stringify(zest.secret('db'))]";

  Future<(ScriptRunResult, ScriptedShell, List<ScriptCommandQuestion>, ScriptRunRecord)> run(String source,
      {ScriptPlan? plan, bool yes = true, bool byAiApp = false}) async {
    // A shell at its prompt again after each line (a password is typed only at one).
    final shell = ScriptedShell()
      ..print(kPrompt)
      ..onLine = (shell, _) => shell.print(kPrompt);
    final asked = <ScriptCommandQuestion>[];
    final approvals = ScriptApprovals(ask: (q) async {
      asked.add(q);
      return yes;
    }, plan: plan);
    final host = SshScriptHost(
        hosts: TestHosts([kWeb]),
        connector: TestConnector((_) async => shell),
        approvals: approvals,
        byAiApp: byAiApp,
        secrets: (name) async => name == 'db' ? 'hunter2-long' : null);
    final record = ScriptRunRecord(source: source);
    final r = await ScriptRunner().start(source, host, record: record, timeout: const Duration(seconds: 20)).done;
    return (r, shell, asked, record);
  }

  test('send(zest.secret(name)) types the saved password, then Enter; the script never holds it, and what the host '
      'prints back has it masked; the record keeps its name', () async {
    final (r, shell, asked, record) = await run(source);
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    final value = r.value! as List;
    expect(value[0], {'typed': true}, reason: 'no length of it');
    expect(shell.typed.where((t) => t == 'hunter2-long\r'), hasLength(2));
    expect(value[1], isNot(contains('hunter2')), reason: 'its echo is masked');
    expect(value[1], contains('$kScriptSecretMask\n$kPrompt'), reason: 'the line it was typed on reads as one mark');
    expect(value.sublist(2), ['no_secret', 'secret', 'secret', 'bad_argument', 'bad_argument', '{}']);
    // Asked the first time this run types it at that prompt, then not again; a name with no password
    // is asked about too, and told no_secret only after the Yes (no question says which names have one).
    final secretQuestions = [for (final q in asked) if (q.secret) q];
    expect([for (final q in secretQuestions) (q.text, q.why, q.hostName, q.pending)], [
      ('db', ScriptApprovalWhy.secret, 'web-01', kPrompt),
      ('nope', ScriptApprovalWhy.secret, 'web-01', kPrompt),
    ]);
    final kept = jsonEncode(record.toJson());
    expect(kept, isNot(contains('hunter2')));
    expect(kept, contains('(the secret db)'));
  });

  // A security review: what the host prints back goes to the AI app that started the run, and a
  // host (or a command run before it, `read -r P; printf %s "$P" | od -An -tx1`) can print the password in
  // a form the mask never finds.
  test('a run an AI app started types no saved password: refused before it is looked up, nothing typed, nothing '
      'asked', () async {
    final (r, shell, asked, record) = await run(
        "const s = await zest.session.open('h1');\n"
        "await s.waitFor('\$ ');\n"
        "try { await s.send(zest.secret('db')); 'typed' } catch (e) { e.code + ': ' + e.message }",
        byAiApp: true);
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect(r.value, startsWith('blocked: '));
    expect(r.value, contains('AI app'));
    expect(shell.typed.join(), isNot(contains('hunter2')));
    expect([for (final q in asked) if (q.secret) q], isEmpty, reason: 'nothing to ask: it is never typed');
    expect(jsonEncode(record.toJson()), isNot(contains('hunter2')));
    // A person's own run types it, as before.
    final (mine, myShell, _, _) = await run("const s = await zest.session.open('h1');\n"
        "await s.waitFor('\$ ');\nawait s.send(zest.secret('db')); 'typed'");
    expect(mine.value, 'typed', reason: '${mine.error}');
    expect(myShell.typed, contains('hunter2-long\r'));
  });

  test('a No types nothing', () async {
    final (r, shell, _, _) = await run("const s = await zest.session.open('h1');\n"
        "try { await s.send(zest.secret('db')); } catch (e) { e.code }",
        yes: false);
    expect(r.value, 'refused');
    expect(shell.typed.join(), isNot(contains('hunter2')));
  });

  test("the plan lists it by its name, asked about when reached; a run is held to it as to any step", () async {
    final plan = await planScript("const s = await zest.session.open('h1');\nawait s.send(zest.secret('db'));\n'done'",
        TestHosts([kWeb]));
    final step = plan.steps.single;
    expect((step.secret, step.text, step.hostId, step.runs), (true, 'db', 'h1', false));
    expect(plan.askedWhenReached, [step]);
    expect((plan.holdsSecret('h1', 'db'), plan.holdsSecret('h1', 'other'), plan.holds('h1', 'db', runs: false)),
        (true, false, false), reason: "a secret's step is no send of its name");
    expect(step.mark, isNot(scriptStepMark('h1', 'db', runs: false)));
    // Another secret than the plan showed: asked as off the plan.
    final (r, shell, asked, _) =
        await run("const s = await zest.session.open('h1');\nawait s.send(zest.secret('db'));", plan: (await planScript(
            "const s = await zest.session.open('h1');\nawait s.send(zest.secret('other'));", TestHosts([kWeb]))));
    expect(r.status, ScriptRunStatus.ok, reason: '${r.error}');
    expect([for (final q in asked) if (q.secret) q.why], [ScriptApprovalWhy.notInPlan]);
    expect(shell.typed.join(), contains('hunter2'), reason: 'allowed when asked');
  });

  test("the layer: send knows a secret by the layer's own map, never by its shape", () {
    final layer = scriptApiLayer();
    expect(layer, contains('__isSecret('));
    expect(kScriptApiByName['secret']!.kind, ScriptCallKind.layerFunction);
    expect(kScriptApiByName['session.sendSecret']!.forScripts, isFalse);
  });

  group("where a secret comes from: the person's own sign-in, by its name", () {
    late AppDatabase db;
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });
    tearDown(() => db.close());

    test('one by that name with its password saved; none, two of that name or no password: none', () async {
      const storage = FlutterSecureStorage();
      final at = DateTime(2026, 11, 24);
      for (final (id, label) in [('i1', 'db'), ('i2', 'twice'), ('i3', 'twice'), ('i4', 'no password')]) {
        await db.into(db.identities).insert(
            IdentitiesCompanion.insert(id: id, label: label, username: 'deploy', authMethod: 'password', createdAt: at)
                .copyWith(updatedAt: Value(at)));
      }
      final store = IdentitySecretStore.forDatabase(db, storage);
      await store.write('i1', IdentitySecret.password, 'hunter2-long');
      await store.write('i2', IdentitySecret.password, 'one');
      await store.write('i3', IdentitySecret.password, 'two');
      final of = treeScriptSecrets(db, storage);
      expect([await of('db'), await of('twice'), await of('no password'), await of('nobody')],
          ['hunter2-long', null, null, null]);
    });
  });
}
