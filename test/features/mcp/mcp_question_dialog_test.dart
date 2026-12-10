import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart';
import 'package:zestssh/features/mcp/widgets/mcp_question_dialog.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/widgets/host_row.dart' show HostGlyph;
import 'package:zestssh/ui/widgets/zest_dialog.dart';

import '../../visual/shots_util.dart';

/// The question an AI app waits on (5.5, McpQuestionDialog): who asks by the person's own name for
/// it, what the app says it is in a line of its own, the host in its row, the command with the
/// parts the host fills in marked, a warning where part of it is produced on the host; Enter
/// allows nothing, Escape is no, a question taken back closes. Names are made up.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  const claude = McpCaller(name: 'claude-code 2.1.4', label: 'Claude Code on this PC', tokenId: 'aaaaaaaaaaaaaaaa');

  McpRunRequest run(String command,
          {McpCaller caller = claude, String host = 'web-01.example.com', List<String> dangers = const [], String? id}) =>
      McpRunRequest(caller: caller, hostName: host, command: command, dangers: dangers, connectionId: id);

  /// The app with nothing on screen, as [locale] on a computer or a [phone], [size] and [scale] the
  /// text size; with [db], the person's hosts.
  Future<BuildContext> pump(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    Size size = const Size(1100, 760),
    bool phone = false,
    double scale = 1,
    AppDatabase? db,
  }) async {
    await tester.runAsync(loadShotFonts);
    L10nGlobal.update(lookupAppLocalizations(locale));
    final theme = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(theme.colorScheme);
    debugDefaultTargetPlatformOverride = phone ? TargetPlatform.android : TargetPlatform.windows;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    late BuildContext context;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        if (db != null) databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      ],
      child: MaterialApp(
        theme: theme.toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(builder: (c) {
          context = c;
          return const Scaffold(body: SizedBox.expand(key: ValueKey('home')));
        }),
      ),
    ));
    await tester.pump();
    return context;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Ends a test: the platform put back (the binding checks it), the tree taken down.
  Future<void> done(WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  ZestDialogShell shell(WidgetTester tester) => tester.widget<ZestDialogShell>(find.byType(ZestDialogShell));

  /// The command as its box draws it: each piece of text with whether it is marked.
  List<(String, bool)> drawn(WidgetTester tester) {
    final text = tester.widget<Text>(
        find.descendant(of: find.byKey(const ValueKey('mcp-command')), matching: find.byType(Text)));
    return [
      for (final span in (text.textSpan! as TextSpan).children!.cast<TextSpan>())
        (span.text!, span.style?.decoration == TextDecoration.underline && span.style?.backgroundColor != null),
    ];
  }

  testWidgets('the heading names the app by the person\'s own name alone; what the app says it is stands in a line '
      'of its own, only where it differs', (tester) async {
    final context = await pump(tester);
    final says = find.byKey(const ValueKey('mcp-question-says'));

    final differs = run('uptime');
    unawaited(showMcpRequest(context, differs));
    await settle(tester);
    expect(find.text('Claude Code on this PC wants to run a command'), findsOneWidget);
    expect(tester.widget<Text>(says).data, 'It says it is claude-code 2.1.4');
    expect(find.textContaining('claude-code'), findsOneWidget, reason: 'the app\'s word is nowhere in the heading');
    expect(shell(tester).title, en.mcpRunTitle('Claude Code on this PC'));
    differs.reply(false);
    await settle(tester);
    expect(find.byType(McpQuestionDialog), findsNothing);

    // The same name, however it is written: nothing to say.
    final same = run('uptime', caller: const McpCaller(name: 'gemini cli', label: 'Gemini CLI', tokenId: 't'));
    unawaited(showMcpRequest(context, same));
    await settle(tester);
    expect(find.text('Gemini CLI wants to run a command'), findsOneWidget);
    expect(says, findsNothing);
    same.reply(false);
    await settle(tester);

    // It says nothing of itself.
    final silent = run('uptime', caller: const McpCaller(label: 'Cursor', tokenId: 't'));
    unawaited(showMcpRequest(context, silent));
    await settle(tester);
    expect(find.text('Cursor wants to run a command'), findsOneWidget);
    expect(says, findsNothing);
    silent.reply(false);
    await settle(tester);

    // No name of the person's: its own word is the heading, there being no other, with no mark.
    final unnamed = run('uptime', caller: const McpCaller(name: 'Claude Code'));
    unawaited(showMcpRequest(context, unnamed));
    await settle(tester);
    expect(find.text('Claude Code wants to run a command'), findsOneWidget);
    expect(says, findsNothing);
    expect(find.byKey(const ValueKey('ai-mark-bot')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-mark-claude')), findsNothing);
    unnamed.reply(false);
    await settle(tester);

    // Named as the in-app AI is called, it is still shown as another app.
    expect(mcpAppHeading(en, const McpCaller(name: 'x', label: 'ZestSSH AI', tokenId: 't')), 'ZestSSH AI (another app)');
    expect(mcpAppHeading(en, const McpCaller.inApp()), kInAppAiName);
    expect(mcpAppHeading(en, const McpCaller()), en.mcpUnknownApp);
    expect(mcpAppSaysOf(const McpCaller.inApp()), isNull);
    await done(tester);
  });

  testWidgets('a command with a value the host fills in: that part is marked (tinted and underlined) and a line '
      'under the box says so; the question stays neutral. A plain command has neither', (tester) async {
    final context = await pump(tester);
    final line = find.byKey(const ValueKey('mcp-command-filled'));

    final plain = run('sudo systemctl restart nginx');
    unawaited(showMcpRequest(context, plain));
    await settle(tester);
    expect(drawn(tester), [('sudo systemctl restart nginx', false)]);
    expect(line, findsNothing);
    expect(find.byKey(const ValueKey('zest-callout')), findsNothing);
    expect(shell(tester).tone, ZestDialogTone.neutral);
    expect(shell(tester).primaryWarning, isFalse);
    plain.reply(false);
    await settle(tester);

    final filled = run(r'tar czf /srv/backup/$STAMP.tgz /var/www');
    unawaited(showMcpRequest(context, filled));
    await settle(tester);
    expect(drawn(tester), [('tar czf /srv/backup/', false), (r'$STAMP', true), ('.tgz /var/www', false)]);
    expect(find.descendant(of: line, matching: find.text(en.mcpRunFilledByHost('web-01.example.com'))), findsOneWidget);
    expect(find.descendant(of: line, matching: find.byType(Icon)), findsOneWidget);
    expect(en.mcpRunFilledByHost('web-01'),
        'The marked parts are filled in by web-01 when this runs. ZestSSH cannot show what they become.');
    expect(find.byKey(const ValueKey('zest-callout')), findsNothing, reason: 'a plain value does not warn');
    expect(shell(tester).tone, ZestDialogTone.neutral);
    filled.reply(false);
    await settle(tester);
    await done(tester);
  });

  testWidgets('a command part of which is produced on the host as it runs: the question warns, above the command, '
      'and its main button is the warning\'s; a flagged command says both', (tester) async {
    final context = await pump(tester);
    final callout = find.byKey(const ValueKey('zest-callout'));

    for (final command in [r'rm -rf $(cat /tmp/old-builds.txt)', 'rm -rf `cat list`', 'eval "ls"']) {
      final r = run(command, host: 'build-03');
      unawaited(showMcpRequest(context, r));
      await settle(tester);
      expect(shell(tester).tone, ZestDialogTone.warning, reason: command);
      expect(shell(tester).primaryWarning, isTrue, reason: command);
      expect(find.descendant(of: callout, matching: find.text(en.mcpRunHidden('build-03'))), findsOneWidget,
          reason: command);
      expect(tester.getRect(callout).bottom, lessThan(tester.getRect(find.byKey(const ValueKey('mcp-command'))).top),
          reason: 'read before the command, never scrolled away under it');
      expect(drawn(tester).any((p) => p.$2), isTrue, reason: command);
      expect(find.byKey(const ValueKey('mcp-command-filled')), findsOneWidget);
      r.reply(false);
      await settle(tester);
    }
    expect(en.mcpRunHidden('web-01'),
        'Part of this command is produced on web-01 when it runs, so it may do something other than what it reads as.');

    // The dangerous command check flags it and part of it is produced: one amber box, both said.
    final both = run(r'rm -rf $(cat /tmp/x)', dangers: const ['rm -rf']);
    unawaited(showMcpRequest(context, both));
    await settle(tester);
    expect(callout, findsOneWidget);
    expect(find.textContaining(en.mcpRunDanger), findsOneWidget);
    expect(find.textContaining(en.mcpRunHidden('web-01.example.com')), findsOneWidget);
    both.reply(false);
    await settle(tester);

    // Flagged alone, as before 5.5.
    final flagged = run('rm -rf /var/lib/docker', dangers: const ['rm -rf']);
    unawaited(showMcpRequest(context, flagged));
    await settle(tester);
    expect(shell(tester).tone, ZestDialogTone.warning);
    expect(find.descendant(of: callout, matching: find.text(en.mcpRunDanger)), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-command-filled')), findsNothing);
    flagged.reply(false);
    await settle(tester);
    await done(tester);
  });

  testWidgets('Enter allows nothing; Escape is no; a question taken back closes by itself', (tester) async {
    final context = await pump(tester);

    final r = run('uptime');
    final shown = showMcpRequest(context, r);
    await settle(tester);
    expect(shell(tester).autofocusPrimary, isFalse);
    for (final (key, platform) in [
      (LogicalKeyboardKey.enter, 'windows'),
      // (The test's Windows key map has no numpad Enter: sent as Android sends it.)
      (LogicalKeyboardKey.numpadEnter, 'android'),
      (LogicalKeyboardKey.space, 'windows'),
    ]) {
      await tester.sendKeyEvent(key, platform: platform);
      await settle(tester);
      expect(r.isOpen, isTrue, reason: '${key.keyLabel} answers nothing');
      expect(find.byType(McpQuestionDialog), findsOneWidget, reason: key.keyLabel);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(McpQuestionDialog), findsNothing);
    expect(await shown, isNull, reason: 'no answer, which the app takes as no');

    // Taken back (no answer in time, the AI app gave up): it closes, and only it.
    final takenBack = run('uptime');
    final gone = showMcpRequest(context, takenBack);
    await settle(tester);
    expect(find.byType(McpQuestionDialog), findsOneWidget);
    takenBack.reply(false);
    await settle(tester);
    expect(find.byType(McpQuestionDialog), findsNothing);
    expect(await gone, isNull);
    expect(find.byKey(const ValueKey('home')), findsOneWidget);

    // The buttons answer.
    final allowed = run('uptime');
    final yes = showMcpRequest(context, allowed);
    await settle(tester);
    await tester.tap(find.text(en.mcpRunAllow));
    await settle(tester);
    expect(await yes, isTrue);
    final refused = run('uptime');
    final no = showMcpRequest(context, refused);
    await settle(tester);
    await tester.tap(find.text(en.mcpDeny));
    await settle(tester);
    expect(await no, isFalse);
    refused.reply(false);
    allowed.reply(true);
    await done(tester);
  });

  testWidgets('the host in its row: its own icon as the host lists draw it and user@address, where the question '
      'names a host of the list; its name alone otherwise', (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final at = DateTime(2026, 12, 1);
    await tester.runAsync(() => db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'web-01.example.com',
          host: '10.50.0.7',
          port: const Value(2222),
          username: const Value('deploy'),
          iconId: const Value('ubuntu'),
          createdAt: at,
          updatedAt: at,
        )));
    final context = await pump(tester, db: db);
    final row = find.byKey(const ValueKey('mcp-question-host'));

    final known = run('uptime', id: 'h1');
    unawaited(showMcpRequest(context, known));
    await settle(tester);
    expect(find.descendant(of: row, matching: find.text('web-01.example.com')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.byType(HostGlyph)), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('mcp-question-endpoint'))).data, 'deploy@10.50.0.7:2222');
    expect(find.text(en.mcpRunBodyHere), findsOneWidget);
    known.reply(false);
    await settle(tester);

    for (final id in <String?>['gone', null]) {
      final unknown = run('uptime', id: id);
      unawaited(showMcpRequest(context, unknown));
      await settle(tester);
      expect(find.descendant(of: row, matching: find.text('web-01.example.com')), findsOneWidget);
      expect(find.byType(HostGlyph), findsNothing);
      expect(find.byKey(const ValueKey('mcp-question-endpoint')), findsNothing);
      unknown.reply(false);
      await settle(tester);
    }

    // The other questions: each with its words and its button, a script by its name.
    final open = McpOpenRequest(caller: claude, hostName: 'web-01.example.com', connectionId: 'h1');
    unawaited(showMcpRequest(context, open));
    await settle(tester);
    expect(find.text(en.mcpOpenTitle('Claude Code on this PC', 'web-01.example.com')), findsOneWidget);
    expect(find.text(en.mcpOpenBody), findsOneWidget);
    expect(find.text(en.mcpOpenAllow), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-command')), findsNothing);
    open.reply(false);
    await settle(tester);

    final read = McpReadRequest(caller: claude, hostName: 'web-01.example.com', connectionId: 'h1');
    unawaited(showMcpRequest(context, read));
    await settle(tester);
    expect(find.text(en.mcpReadTitle('Claude Code on this PC')), findsOneWidget);
    expect(find.text(en.mcpReadBody('web-01.example.com')), findsOneWidget);
    expect(find.text(en.mcpReadAllow), findsOneWidget);
    read.reply(false);
    await settle(tester);

    final script = McpReadScriptRequest(caller: claude, scriptName: 'Rotate the logs');
    unawaited(showMcpRequest(context, script));
    await settle(tester);
    expect(find.text(en.mcpReadScriptTitle('Claude Code on this PC', 'Rotate the logs')), findsOneWidget);
    expect(find.text(en.mcpReadScriptWhole('Claude Code on this PC')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('mcp-question-script')), matching: find.text('Rotate the logs')),
        findsOneWidget);
    expect(row, findsNothing);
    script.reply(false);
    await settle(tester);
    await done(tester);
  });

  // Long names and a command at its longest, on a narrow phone and a narrow window, at a larger
  // text size: nothing runs over, the command keeps its bounded box, the buttons stay on screen.
  const longLabel = 'Claude Code in the terminal of the build laptop in the back office';
  const longHost = 'staging-eu-central-1-web-frontend-blue-04.internal.example.com';
  // 4096 characters: many values the host fills in, and a $(...) at the very end.
  final longest = '${List.filled(200, r'gzip -9 /var/log/$NAME.log').join(' && ').substring(0, 4096 - 8)} ; \$(id)';

  for (final language in ['en', 'de', 'ar', 'ja']) {
    for (final phone in [true, false]) {
      testWidgets('nothing runs over at 360 wide and 1.3 text size ($language, ${phone ? 'a phone' : 'a narrow window'})',
          (tester) async {
        expect(longest.length, 4096);
        final l10n = lookupAppLocalizations(Locale(language));
        final context = await pump(tester,
            locale: Locale(language), size: phone ? const Size(360, 740) : const Size(360, 640), phone: phone, scale: 1.3);
        final caller = const McpCaller(name: 'claude-code 2.1.4 (a long name it gives itself)', label: longLabel, tokenId: 't');
        final requests = <McpRequest>[
          McpRunRequest(caller: caller, hostName: longHost, command: longest, dangers: const ['rm -rf']),
          McpRunRequest(caller: caller, hostName: longHost, command: 'ls'),
          McpOpenRequest(caller: caller, hostName: longHost),
          McpReadRequest(caller: caller, hostName: longHost),
          McpReadScriptRequest(caller: caller, scriptName: 'Rotate the nginx logs on every web host of the cluster'),
        ];
        for (final r in requests) {
          unawaited(showMcpRequest(context, r));
          await settle(tester);
          expect(tester.takeException(), isNull, reason: '${r.runtimeType}');
          final allow = find.byKey(const ValueKey('zest-dialog-primary'));
          final deny = find.byKey(const ValueKey('zest-dialog-secondary'));
          for (final button in [allow, deny]) {
            final rect = tester.getRect(button);
            expect(rect.left, greaterThanOrEqualTo(0), reason: '${r.runtimeType}');
            expect(rect.right, lessThanOrEqualTo(360), reason: '${r.runtimeType}');
            expect(rect.bottom, lessThanOrEqualTo(phone ? 740 : 640), reason: '${r.runtimeType}');
          }
          expect(find.text(l10n.mcpDeny), findsOneWidget);
          if (r is McpRunRequest) {
            final box = find.byKey(const ValueKey('mcp-command'));
            expect(tester.getSize(box).height, lessThanOrEqualTo(168));
            if (r.command.length > kMcpLongCommand) {
              expect(find.byKey(const ValueKey('mcp-command-length')), findsOneWidget);
              expect(find.text(l10n.mcpRunLength(4096)), findsOneWidget);
            }
          }
          r.reply(false);
          await settle(tester);
          expect(find.byType(McpQuestionDialog), findsNothing);
        }
        await done(tester);
      });
    }
  }
}
