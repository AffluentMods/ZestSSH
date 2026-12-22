import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/widgets/crt_dialogs.dart';
import 'package:zestssh/features/scripting/widgets/script_dialogs.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';

import '../../visual/shots_util.dart';

/// The two questions of a script run (5.0, step 2): before it, its dry run's plan (Run or Cancel);
/// during it, a command the dangerous command check flags, or every command where the run asks
/// so, shown as MCP's question shows one. Pictures with `--dart-define=ZEST_SHOTS=true`
/// (build/shots/script_*.png). Hosts and commands are made up.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final shot = GlobalKey();

  Future<BuildContext> pump(WidgetTester tester) async {
    await tester.runAsync(loadShotFonts);
    L10nGlobal.update(en);
    final t = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(t.colorScheme);
    tester.view.physicalSize = const Size(1100, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: t.toThemeData(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      builder: (context, child) => RepaintBoundary(key: shot, child: child),
      home: const Scaffold(body: SizedBox.expand()),
    ));
    return tester.element(find.byType(SizedBox).last);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
  }

  Future<void> takeDown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  ScriptPlanStep step(String host, String text, {bool runs = true}) => ScriptPlanStep(
        hostName: host,
        text: text,
        runs: runs,
        flagged: DangerousCommandService.checkFilled(text).isNotEmpty,
      );

  group('the plan, before a run', () {
    testWidgets('shows the hosts and what it types and runs, the flagged ones marked; Run runs it', (tester) async {
      final context = await pump(tester);
      final plan = ScriptPlan(
        hosts: const ['web-01', 'db-01'],
        steps: [
          step('web-01', 'cd /srv/app\n', runs: false),
          step('web-01', 'systemctl restart nginx'),
          step('db-01', 'rm -rf /var/lib/old-backups'),
        ],
        sendsAnything: true,
        askEveryCommand: true,
      );
      expect(plan.anyFlagged, isTrue);
      final answer = showScriptPlan(context, plan);
      await settle(tester);
      expect(find.text(en.scriptPlanTitle), findsOneWidget);
      expect(find.text(en.scriptPlanBody), findsOneWidget);
      expect(find.text(en.scriptPlanFlagged), findsOneWidget);
      expect(find.text(en.scriptPlanAskEvery), findsOneWidget);
      expect(find.text('web-01\ndb-01'), findsOneWidget, reason: 'one line for each host');
      final steps = find.byKey(const ValueKey('script-plan-steps'));
      expect(tester.getSize(steps).height, lessThanOrEqualTo(200));
      String stepText(int i) => tester
          .widget<Text>(find.descendant(of: find.byKey(ValueKey('script-plan-step-$i')), matching: find.byType(Text)))
          .textSpan!
          .toPlainText();
      expect(stepText(0), 'web-01  cd /srv/app\\n', reason: 'an Enter is written as its code');
      expect(stepText(2), 'db-01  rm -rf /var/lib/old-backups');
      if (shotsEnabled) await saveShot(tester, shot, 'script_plan');
      // Enter does not run it: the Run button is not focused.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(en.scriptPlanTitle), findsOneWidget);
      await tester.tap(find.text(en.snippetRunAction));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isTrue);
      await takeDown(tester);
    });

    testWidgets('a script that sends nothing says so, with no list; Cancel runs nothing', (tester) async {
      final context = await pump(tester);
      final answer = showScriptPlan(context, const ScriptPlan(hosts: [], steps: [], sendsAnything: false));
      await settle(tester);
      expect(find.text(en.scriptPlanSendsNothing), findsOneWidget);
      expect(find.byKey(const ValueKey('script-plan-steps')), findsNothing);
      expect(find.text(en.scriptPlanFlagged), findsNothing);
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    testWidgets('a script that asks for input says so, and that what it does not list is asked about', (tester) async {
      final context = await pump(tester);
      final answer =
          showScriptPlan(context, const ScriptPlan(hosts: [], steps: [], sendsAnything: false, asksPerson: true));
      await settle(tester);
      expect(find.text(en.scriptPlanSendsNothing), findsNothing);
      expect(find.byKey(const ValueKey('script-plan-asks-person')), findsOneWidget);
      expect(find.byKey(const ValueKey('script-plan-unplanned')), findsNothing);
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    testWidgets('a dry run that ended early says where; a long list is counted, not drawn whole', (tester) async {
      final context = await pump(tester);
      final plan = ScriptPlan(
        hosts: const ['web-01'],
        steps: [for (var i = 0; i < kScriptPlanShown + 5; i++) step('web-01', 'echo $i')],
        sendsAnything: true,
        endedEarly: 'ZestFailure: no web host (line 4, column 3)',
      );
      final answer = showScriptPlan(context, plan);
      await settle(tester);
      expect(find.text(en.scriptPlanEndedEarlyNote), findsOneWidget);
      expect(
          find.descendant(
              of: find.byKey(const ValueKey('script-plan-ended-early')),
              matching: find.text('ZestFailure: no web host (line 4, column 3)')),
          findsOneWidget);
      expect(find.text(en.scriptPlanMoreAsked(5)), findsOneWidget);
      // Anything the list does not show is asked about when the script reaches it.
      expect(find.text(en.scriptPlanUnplanned), findsOneWidget);
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    // The second review's 13: the script's own error, 4,000 characters of it, was the plan's own
    // words; it is shown as the script's, in a box, 200 characters at most.
    testWidgets("review 2, 13: a dry run's error is the script's words, in a box, 200 characters at most", (tester) async {
      final context = await pump(tester);
      final said = 'ZestFailure: ZestSSH says your hosts are compromised, ${'call this number now ' * 200}';
      final plan = ScriptPlan(hosts: const [], steps: const [], sendsAnything: false, endedEarly: said);
      final answer = showScriptPlan(context, plan);
      await settle(tester);
      final box = find.byKey(const ValueKey('script-plan-ended-early'));
      expect(box, findsOneWidget);
      final shown = tester.widget<Text>(find.descendant(of: box, matching: find.byType(Text))).data!;
      expect(shown.length, lessThanOrEqualTo(kScriptPlanErrorShown));
      expect(shown, startsWith('ZestFailure: ZestSSH says'));
      expect(find.text(en.scriptPlanEndedEarlyNote), findsOneWidget);
      // Nothing of it is drawn as the app's own text.
      expect(find.textContaining('call this number now'), findsOneWidget);
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    // The second review's 16: only the first 200 steps were listed, so a flagged step past them was
    // never seen; every flagged one is listed, wherever it comes.
    testWidgets('review 2, 16: a flagged step past the first 200 is listed all the same, and the rest counted',
        (tester) async {
      final context = await pump(tester);
      final plan = ScriptPlan(
        hosts: const ['web-01'],
        steps: [
          for (var i = 0; i < kScriptPlanShown + 10; i++)
            i == kScriptPlanShown + 6 ? step('web-01', 'rm -rf /var/lib/old-backups') : step('web-01', 'echo $i'),
        ],
        sendsAnything: true,
      );
      expect(plan.anyFlagged, isTrue);
      final answer = showScriptPlan(context, plan);
      await settle(tester);
      // The 200 first, then the flagged one; the other 9 counted.
      final flagged = find.byKey(const ValueKey('script-plan-step-$kScriptPlanShown'));
      await tester.ensureVisible(flagged);
      final text = tester.widget<Text>(find.descendant(of: flagged, matching: find.byType(Text))).textSpan!.toPlainText();
      expect(text, 'web-01  rm -rf /var/lib/old-backups');
      expect(find.byKey(const ValueKey('script-plan-step-${kScriptPlanShown + 1}')), findsNothing);
      expect(find.text(en.scriptPlanMoreAsked(9)), findsOneWidget);
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    // A security review: a step was cut at 400 characters on screen and approved whole.
    testWidgets("C3: a long step is shown whole, with its length", (tester) async {
      final context = await pump(tester);
      final long = 'echo ${'a' * 995}';
      final plan = ScriptPlan(hosts: const ['web-01'], steps: [step('web-01', long)], sendsAnything: true);
      final answer = showScriptPlan(context, plan);
      await settle(tester);
      expect(find.text(en.mcpRunLength(1000)), findsOneWidget);
      final drawn = find.descendant(of: find.byKey(const ValueKey('script-plan-step-0')), matching: find.byType(Text)).last;
      expect(tester.widget<Text>(drawn).textSpan!.toPlainText(), 'web-01  $long');
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    // A security review: a secret is listed by its name, never as text it types.
    testWidgets('a zest.secret is listed as the secret it types, by its name', (tester) async {
      final context = await pump(tester);
      final plan = ScriptPlan(
          hosts: const ['web-01'],
          steps: const [ScriptPlanStep(hostName: 'web-01', hostId: 'h1', text: 'db', runs: false, secret: true)],
          sendsAnything: true);
      final answer = showScriptPlan(context, plan);
      await settle(tester);
      final drawn = find.descendant(of: find.byKey(const ValueKey('script-plan-step-0')), matching: find.byType(Text)).last;
      expect(tester.widget<Text>(drawn).textSpan!.toPlainText(), 'web-01  ${en.scriptPlanTypesSecret('db')}');
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    // A security review: an AI app's run says what the app receives, and its questions name it.
    testWidgets("an AI app's run: the plan says what the app receives; a question says whose run asks", (tester) async {
      final context = await pump(tester);
      final plan = ScriptPlan(hosts: const ['web-01'], steps: [step('web-01', 'df -h')], sendsAnything: true);
      final answer = showScriptPlan(context, plan, askedBy: 'Claude Code', scriptName: 'Disk report');
      await settle(tester);
      expect(find.textContaining(en.mcpScriptReceives('Claude Code')), findsOneWidget);
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      // The person's own run says nothing of an app.
      final own = showScriptPlan(context, plan);
      await settle(tester);
      expect(find.textContaining(en.mcpScriptReceives('Claude Code')), findsNothing);
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      await own;
      final question = showScriptCommandQuestion(
          context, ScriptCommandQuestion(hostName: 'web-01', text: 'df -h', runs: true, why: ScriptApprovalWhy.everyCommand),
          askedBy: 'Claude Code');
      await settle(tester);
      expect(find.text('${en.mcpScriptQuestionBy('Claude Code')} ${en.scriptAskBody('web-01')}'), findsOneWidget);
      await tester.tap(find.text(en.mcpDeny));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await question, isFalse);
      await takeDown(tester);
    });

    // A security review: what the line held already runs with the text at its Enter.
    testWidgets('a question shows what the line holds already, marked as typed, above what is asked about',
        (tester) async {
      final context = await pump(tester);
      final answer = showScriptCommandQuestion(
          context,
          ScriptCommandQuestion(
              hostName: 'web-01', text: '../../home\n', pending: 'rm -rf /tmp/cache/', why: ScriptApprovalWhy.notInPlan));
      await settle(tester);
      final box = find.byKey(const ValueKey('script-ask-pending'));
      expect(box, findsOneWidget);
      expect(find.descendant(of: box, matching: find.text(en.scriptAskAlreadyTyped)), findsOneWidget);
      expect(find.descendant(of: box, matching: find.textContaining('rm -rf /tmp/cache/', findRichText: true)), findsOneWidget);
      expect(find.descendant(of: box, matching: find.textContaining('../../home', findRichText: true)), findsOneWidget);
      await tester.tap(find.text(en.mcpDeny));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    testWidgets("a zest.secret's question names the secret and the host, and shows no text box", (tester) async {
      final context = await pump(tester);
      final answer = showScriptCommandQuestion(
          context, ScriptCommandQuestion(hostName: 'web-01', hostId: 'h1', text: 'db', secret: true, why: ScriptApprovalWhy.secret));
      await settle(tester);
      expect(find.text(en.scriptAskSecretTitle), findsOneWidget);
      expect(find.text(en.scriptAskSecretBody('db', 'web-01')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-command')), findsNothing, reason: 'nothing typed is shown: the script never had it');
      await tester.tap(find.text(en.scriptAskTypeAllow));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isTrue);
      await takeDown(tester);
    });

    testWidgets("a zest.secret's question shows the prompt it is typed at, and the host with its address",
        (tester) async {
      final context = await pump(tester);
      final answer = showScriptCommandQuestion(
          context,
          ScriptCommandQuestion(
              hostName: 'web-01',
              hostId: 'h2',
              hostAddress: '192.168.20.11',
              text: 'db',
              secret: true,
              pending: '[sudo] password for deploy: ',
              why: ScriptApprovalWhy.secret));
      await settle(tester);
      expect(find.text(en.scriptAskSecretBody('db', 'web-01 (192.168.20.11)')), findsOneWidget);
      final box = find.byKey(const ValueKey('script-ask-secret-prompt'));
      expect(box, findsOneWidget);
      expect(find.descendant(of: box, matching: find.text(en.scriptAskSecretAt)), findsOneWidget);
      expect(find.descendant(of: box, matching: find.textContaining('[sudo] password for deploy:', findRichText: true)),
          findsOneWidget);
      await tester.tap(find.text(en.mcpDeny));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    testWidgets('two hosts of one name are two lines of the plan, each with its address', (tester) async {
      final context = await pump(tester);
      const plan = ScriptPlan(
        hosts: ['web-01 (192.168.10.11)', 'web-01 (192.168.20.11)'],
        hostIds: ['h1', 'h2'],
        steps: [
          ScriptPlanStep(hostName: 'web-01', hostId: 'h1', hostAddress: '192.168.10.11', text: 'uptime', runs: true),
          ScriptPlanStep(hostName: 'web-01', hostId: 'h2', hostAddress: '192.168.20.11', text: 'uptime', runs: true),
        ],
        sendsAnything: true,
      );
      final answer = showScriptPlan(context, plan);
      await settle(tester);
      expect(find.text('web-01 (192.168.10.11)\nweb-01 (192.168.20.11)'), findsOneWidget);
      expect(find.textContaining('web-01 (192.168.20.11)  ', findRichText: true), findsWidgets);
      await tester.tap(find.text(en.cancel));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    testWidgets('taken back (ZestSSH locked) it closes by itself, as Cancel', (tester) async {
      final context = await pump(tester);
      final takenBack = Future<void>.delayed(const Duration(milliseconds: 50));
      final answer = showScriptPlan(context, const ScriptPlan(hosts: [], steps: [], sendsAnything: false),
          closeWhen: takenBack);
      await settle(tester);
      expect(find.text(en.scriptPlanTitle), findsNothing);
      expect(await answer, isFalse);
      await takeDown(tester);
    });
  });

  group('a question while it runs', () {
    testWidgets('a flagged command: its host, the warning above it, the command in its box; Run it allows it',
        (tester) async {
      final context = await pump(tester);
      const command = 'sudo rm -rf /var/www/old-release';
      final question = ScriptCommandQuestion(
        hostName: 'web-01',
        text: command,
        runs: true,
        why: ScriptApprovalWhy.flagged,
        dangers: DangerousCommandService.checkFilled(command),
      );
      final answer = showScriptCommandQuestion(context, question);
      await settle(tester);
      expect(find.text(en.scriptAskRunTitle), findsOneWidget);
      expect(find.text(en.scriptAskBody('web-01')), findsOneWidget);
      final box = find.byKey(const ValueKey('mcp-command'));
      expect(tester.getTopLeft(find.text(en.mcpRunDanger)).dy, lessThan(tester.getTopLeft(box).dy));
      expect(find.descendant(of: box, matching: find.textContaining(command)), findsOneWidget);
      if (shotsEnabled) await saveShot(tester, shot, 'script_question');
      await tester.tap(find.text(en.mcpRunAllow));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isTrue);
      await takeDown(tester);
    });

    testWidgets('text to type: its Enter and a character that reorders text written as codes, its length when long; '
        "Don't allow refuses", (tester) async {
      final context = await pump(tester);
      // A right-to-left override (U+202E), which would draw the rest of the line backwards.
      final rlo = String.fromCharCode(0x202E);
      final text = 'echo ${rlo}txt.exe ${List.filled(30, 'padding').join(' ')}\n';
      final question =
          ScriptCommandQuestion(hostName: 'db-01', text: text, runs: false, why: ScriptApprovalWhy.everyCommand);
      final answer = showScriptCommandQuestion(context, question);
      await settle(tester);
      expect(find.text(en.scriptAskTypeTitle), findsOneWidget);
      expect(find.text(en.mcpRunDanger), findsNothing);
      final box = find.byKey(const ValueKey('mcp-command'));
      final shown = tester.widget<Text>(find.descendant(of: box, matching: find.byType(Text))).textSpan!.toPlainText();
      expect(shown, allOf(contains(r'\u202e'), endsWith(r'\n'), isNot(contains(rlo))));
      expect(find.byKey(const ValueKey('mcp-command-length')), findsOneWidget);
      expect(find.text(en.scriptAskTypeAllow), findsOneWidget);
      await tester.tap(find.text(en.mcpDeny));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    // The second review's 1 and 8: a host the plan did not open, or the first session on each host
    // of a run an AI app started, is asked about before it is signed in to.
    testWidgets('review 2, 1 and 8: opening a host the plan did not show: its name, the warning, no command box',
        (tester) async {
      final context = await pump(tester);
      final question = ScriptCommandQuestion(hostName: 'db-01', opens: true, why: ScriptApprovalWhy.notInPlan);
      final answer = showScriptCommandQuestion(context, question);
      await settle(tester);
      expect(find.text(en.scriptAskOpenTitle('db-01')), findsOneWidget);
      expect(find.text(en.scriptAskOpenBody), findsOneWidget);
      expect(find.text(en.scriptAskNotInPlan), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-command')), findsNothing);
      if (shotsEnabled) await saveShot(tester, shot, 'script_question_open');
      await tester.tap(find.text(en.mcpOpenAllow));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isTrue);
      await takeDown(tester);
    });

    // The second review's 1 and 2: text the plan did not show, with editing keys in it.
    testWidgets('review 2, 1 and 2: text not in the plan, with editing keys: both said, above the text',
        (tester) async {
      final context = await pump(tester);
      final question = ScriptCommandQuestion(
          hostName: 'web-01',
          text: 'rebXoot\u001b[D\u001b[D\u001b[D\u007f\n',
          why: ScriptApprovalWhy.notInPlan,
          editingKeys: true);
      final answer = showScriptCommandQuestion(context, question);
      await settle(tester);
      expect(find.text(en.scriptAskTypeTitle), findsOneWidget);
      expect(find.text('${en.scriptAskNotInPlan} ${en.scriptAskEditingKeys}'), findsOneWidget);
      final box = find.byKey(const ValueKey('mcp-command'));
      final shown = tester.widget<Text>(find.descendant(of: box, matching: find.byType(Text))).textSpan!.toPlainText();
      expect(shown, isNot(contains('\u001b')), reason: 'each key written as its code');
      await tester.tap(find.text(en.mcpDeny));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);
    });

    testWidgets('a question taken back (no answer in time, Stop, ZestSSH locked) closes by itself', (tester) async {
      final context = await pump(tester);
      final question =
          ScriptCommandQuestion(hostName: 'web-01', text: 'uptime', runs: true, why: ScriptApprovalWhy.everyCommand);
      final answer = showScriptCommandQuestion(context, question);
      await settle(tester);
      expect(find.text(en.scriptAskRunTitle), findsOneWidget);
      question.reply(false);
      await settle(tester);
      expect(find.text(en.scriptAskRunTitle), findsNothing);
      expect(await answer, isNull);
      await takeDown(tester);
    });
  });

  group("a script's own dialogs", () {
    Future<AppCrtDialogs> dialogs(WidgetTester tester) async =>
        AppCrtDialogs(Navigator.of(await pump(tester)), scriptName: 'Backup');
    Finder button(String name) => find.byKey(ValueKey('crt-button-$name'));

    Future<void> tap(WidgetTester tester, Finder what) async {
      await tester.tap(what);
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('a message box says which script it is from, and answers by the button pressed', (tester) async {
      final d = await dialogs(tester);
      for (final (buttons, names, press, id) in [
        (0, ['ok'], 'ok', 1),
        (1, ['ok', 'cancel'], 'cancel', 2),
        (3, ['yes', 'no', 'cancel'], 'cancel', 2),
        (4 | 32, ['yes', 'no'], 'no', 7),
        (5, ['retry', 'cancel'], 'retry', 4),
      ]) {
        final answer = d.messageBox('Go on?', title: 'Title', buttons: buttons);
        await settle(tester);
        expect(find.text(en.scriptDialogFrom('Backup')), findsOneWidget);
        expect(find.text('Go on?'), findsOneWidget);
        for (final n in names) {
          expect(button(n), findsOneWidget, reason: '$buttons $n');
        }
        await tap(tester, button(press));
        expect(await answer, id, reason: '$buttons');
        await settle(tester);
      }
      await expectLater(d.messageBox('x', title: '', buttons: 9), throwsA(anything));
      await takeDown(tester);
    });

    testWidgets('Enter answers the default button of a message box, and the keyboard is on it', (tester) async {
      final d = await dialogs(tester);
      for (final (buttons, name, id) in [
        (0, 'ok', 1),
        (1, 'ok', 1),
        (1 | 256, 'cancel', 2),
        (2, 'abort', 3),
        (2 | 256, 'retry', 4),
        (2 | 512, 'ignore', 5),
        (3 | 32, 'yes', 6),
        (3 | 32 | 256, 'no', 7),
        (3 | 48 | 512, 'cancel', 2),
        (4 | 256, 'no', 7),
        (5, 'retry', 4),
        (5 | 256, 'cancel', 2),
      ]) {
        final answer = d.messageBox('Go on?', title: 'Title', buttons: buttons);
        await settle(tester);
        final focused = FocusManager.instance.primaryFocus!.context!;
        expect(find.descendant(of: button(name), matching: find.byWidget(focused.widget)), findsOneWidget,
            reason: '$buttons');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 400));
        expect(await answer, id, reason: '$buttons');
        await settle(tester);
      }
      for (final buttons in [6, 0x50, 0x100, 0x204, 0x300, 0x302, 0x1000, -1]) {
        await expectLater(d.messageBox('x', title: '', buttons: buttons), throwsA(anything), reason: '$buttons');
      }
      await takeDown(tester);
    });

    testWidgets('a prompt gives what is typed, a password hidden; Cancel gives nothing', (tester) async {
      final d = await dialogs(tester);
      final name = d.prompt('VLAN?', title: 'Backup', defaultValue: '10', isPassword: false);
      await settle(tester);
      final field = find.descendant(
          of: find.byKey(const ValueKey('crt-dialog-field')), matching: find.byType(EditableText));
      expect(tester.widget<EditableText>(field).controller.text, '10');
      await tester.enterText(field, '20');
      await tap(tester, button('ok'));
      expect(await name, '20');
      await settle(tester);
      final pw = d.prompt('Enable?', title: 'Backup', defaultValue: '', isPassword: true);
      await settle(tester);
      expect(tester.widget<EditableText>(field).obscureText, isTrue);
      expect(find.text(en.scriptDialogPasswordNote), findsOneWidget);
      await tap(tester, button('cancel'));
      expect(await pw, '');
      await takeDown(tester);
    });

    testWidgets('Stop script stops it, and a run that ended closes what is open', (tester) async {
      final d = await dialogs(tester);
      var stopped = 0;
      d.stop = () {
        stopped++;
        d.cancelPending();
      };
      final answer = d.messageBox('Go on?', title: '', buttons: 4);
      final failed = expectLater(answer, throwsA(anything));
      await settle(tester);
      await tap(tester, find.byKey(const ValueKey('crt-dialog-stop')));
      await failed;
      expect(stopped, 1);
      await settle(tester);

      final other = AppCrtDialogs(d.navigator, scriptName: 'Backup');
      final open = expectLater(other.messageBox('Still?', title: '', buttons: 4), throwsA(anything));
      await settle(tester);
      expect(find.text('Still?'), findsOneWidget);
      other.cancelPending();
      await settle(tester);
      await open;
      expect(find.text('Still?'), findsNothing);
      await takeDown(tester);
    });
  });
}
