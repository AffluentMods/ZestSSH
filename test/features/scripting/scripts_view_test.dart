import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/script_api.dart' show scriptApiDeclarations;
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/widgets/script_code_field.dart';
import 'package:zestssh/features/scripting/widgets/scripts_view.dart';
import 'package:zestssh/ui/widgets/zest_field.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/router/routes.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The Scripts page, first version (5.0, queue item 8): the drafts AI apps proposed and the person's
/// scripts; a draft is read and kept as a script or deleted, never run (a security review); a line that
/// looks like a password gets a note as the script is saved (C1); Delete asks first; the editor is beside
/// the list on a wide screen and a page of its own on a phone. Names are made up.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  setUp(() {
    L10nGlobal.update(en);
    // A file one test loads is kept with that test's clock, which no other test turns.
    rootBundle.clear();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<AppDatabase> pump(WidgetTester tester,
      {Size size = const Size(1280, 800), bool scripts = true, bool pro = true}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final now = DateTime(2026, 11, 24, 9);
    if (scripts) {
      await tester.runAsync(() async {
        await db.scriptsDao.insertDraft(ScriptDraftsCompanion.insert(
          id: 'd1',
          name: 'Restart the web tier',
          source: "const s = zest.connect('web-01');\ns.run('systemctl restart nginx');",
          proposedBy: 'helper-bot',
          createdAt: now,
        ));
        await db.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 's1',
          name: 'Disk check',
          source: "zest.connect('web-01').run('df -h');",
          createdAt: now,
          updatedAt: now,
        ));
      });
    }
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const Scaffold(body: ScriptsView())),
      GoRoute(path: Routes.upgrade, builder: (_, _) => const Scaffold(body: Text('route upgrade'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        treeDatabaseProvider.overrideWithValue(db),
        dbReadyProvider.overrideWithValue(true),
        isProProvider.overrideWith((ref) => _Pro(pro)),
      ],
      child: MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        routerConfig: router,
      ),
    ));
    await settle(tester);
    return db;
  }

  /// Until [button] can be pressed (a conversion runs in the script engine, for as long as it takes).
  Future<void> press(WidgetTester tester, String button) async {
    final found = find.byKey(ValueKey(button));
    for (var i = 0; i < 100; i++) {
      // (A dialog's own buttons are not ZestButtons: whatever is drawn says it itself.)
      if (found.evaluate().isNotEmpty && (tester.widget(found) as dynamic).onPressed != null) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    await settle(tester);
    await tester.tap(found);
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  final draftRow = find.byKey(const ValueKey('script-draft-d1'));
  final scriptRow = find.byKey(const ValueKey('script-s1'));

  testWidgets('with none: what a script is, and New script', (tester) async {
    await pump(tester, scripts: false);
    expect(find.byKey(const ValueKey('scripts-empty')), findsOneWidget);
    expect(find.text(en.scriptsStartTitle), findsOneWidget);
    expect(find.text(en.scriptsNew), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a script to start from opens in the editor; left as it came, another opens without a question',
      (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('scripts-template-diskSpace')));
    await settle(tester);
    String source() => tester.widget<TextField>(find.byKey(const ValueKey('script-source'))).controller!.text;
    expect(source(), contains('df -h /'));
    await tester.tap(scriptRow);
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(source(), isNot(contains('hosts.list({ query: "web" })')));
    await finish(tester);
  });

  testWidgets('with none: Convert VBScript is there too, and what it converts opens in the editor', (tester) async {
    await pump(tester, scripts: false);
    await tester.tap(find.byKey(const ValueKey('scripts-convert-vbs')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('vbs-input')), 'crt.Screen.Send "show ver" & vbCr');
    await press(tester, 'vbs-convert');
    // What was typed changes: the output that no longer belongs to it goes.
    await tester.enterText(find.byKey(const ValueKey('vbs-input')), 'crt.Screen.Send "show clock" & vbCr');
    await settle(tester);
    expect(find.textContaining('show ver'), findsNothing);
    await press(tester, 'vbs-convert');
    await press(tester, 'vbs-use');
    final source = tester.widget<TextField>(find.byKey(const ValueKey('script-source'))).controller!.text;
    expect(source, contains('show clock'));
    await finish(tester);
  });

  testWidgets('VBScript in the editor: said so, and converted in place', (tester) async {
    await pump(tester);
    await tester.tap(scriptRow);
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('script-source')),
        '# \$language = "VBScript"\n# \$interface = "1.0"\nDim n\nn = 1\ncrt.Screen.Send "vlan " & n & vbCr\n');
    await settle(tester);
    expect(find.byKey(const ValueKey('script-vbscript-note')), findsOneWidget);
    expect(find.text(en.scriptsVbScriptNote), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('script-vbscript-convert')));
    await settle(tester);
    await press(tester, 'vbs-convert');
    await press(tester, 'vbs-use');
    expect(find.byKey(const ValueKey('script-vbscript-note')), findsNothing);
    final source = tester.widget<TextField>(find.byKey(const ValueKey('script-source'))).controller!.text;
    expect(source, contains('crt.Screen.Send('));
    await finish(tester);
  });

  testWidgets("the AI apps' drafts first, named by what the app calls itself, then the scripts", (tester) async {
    await pump(tester);
    expect(find.text(en.scriptsDrafts.toUpperCase()), findsOneWidget);
    expect(find.descendant(of: draftRow, matching: find.text(en.scriptsDraftBy('helper-bot'))), findsOneWidget);
    expect(find.descendant(of: scriptRow, matching: find.text(en.scriptsNeverRun)), findsOneWidget);
    expect(tester.getTopLeft(draftRow).dy, lessThan(tester.getTopLeft(scriptRow).dy));
    // A draft has no Run: it never runs.
    expect(find.byKey(const ValueKey('script-run-d1')), findsNothing);
    expect(find.byKey(const ValueKey('script-run-s1')), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a draft opened: who proposed it and that it never runs; Save as a script keeps it, the draft goes',
      (tester) async {
    await pump(tester);
    await tester.tap(draftRow);
    await settle(tester);
    expect(find.byKey(const ValueKey('script-draft-note')), findsOneWidget);
    expect(find.text(en.scriptsDraftNote), findsOneWidget);
    expect(find.byKey(const ValueKey('script-run')), findsNothing, reason: 'a draft never runs');
    await tester.tap(find.byKey(const ValueKey('script-save')));
    await settle(tester);
    expect(draftRow, findsNothing, reason: 'the draft went');
    expect(find.text('Restart the web tier'), findsWidgets);
    expect(find.byKey(const ValueKey('script-draft-note')), findsNothing, reason: 'now a kept script');
    expect(find.byKey(const ValueKey('script-run')), findsOneWidget);
    await finish(tester);
  });

  // Code is kept as typed: typographic quotes or a corrected word would change what a script is.
  testWidgets('the script field leaves quotes, dashes and words as they are typed', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('scripts-new')));
    await settle(tester);
    final field = tester.widget<TextField>(find.byKey(const ValueKey('script-source')));
    expect(field.smartQuotesType, SmartQuotesType.disabled);
    expect(field.smartDashesType, SmartDashesType.disabled);
    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
    await finish(tester);
  });

  testWidgets('a line that looks like a password: a note as it is saved; Cancel keeps it unsaved', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('scripts-new')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('script-name')), 'DB backup');
    await tester.enterText(find.byKey(const ValueKey('script-source')),
        "const s = zest.connect('db-01');\ns.run('PGPASSWORD=S3cretPw pg_dump shop');");
    await tester.tap(find.byKey(const ValueKey('script-save')));
    await settle(tester);
    expect(find.text(en.scriptsPasswordTitle), findsOneWidget);
    expect(find.text(en.scriptsPasswordBody('2')), findsOneWidget);
    await tester.tap(find.text(en.cancel));
    await settle(tester);
    expect(find.text('DB backup'), findsOneWidget, reason: 'only in the editor: not saved');
    expect(find.byKey(const ValueKey('script-delete')), findsNothing);

    // Save anyway keeps it.
    await tester.tap(find.byKey(const ValueKey('script-save')));
    await settle(tester);
    await tester.tap(find.text(en.scriptsSaveAnyway));
    await settle(tester);
    expect(find.text('DB backup'), findsNWidgets(2), reason: 'in the list and the editor');
    await finish(tester);
  });

  testWidgets('a script without the note saves at once; Delete asks first, then it goes', (tester) async {
    await pump(tester);
    await tester.tap(scriptRow);
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('script-about')), 'Free space on the web hosts');
    await tester.tap(find.byKey(const ValueKey('script-save')));
    await settle(tester);
    expect(find.text(en.scriptsPasswordTitle), findsNothing);
    expect(find.descendant(of: scriptRow, matching: find.text('Free space on the web hosts')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('script-delete')));
    await settle(tester);
    expect(find.text(en.scriptsDeleteTitle('Disk check')), findsOneWidget);
    await tester.tap(find.text(en.cancel));
    await settle(tester);
    expect(scriptRow, findsOneWidget, reason: 'Cancel keeps it');
    await tester.tap(find.byKey(const ValueKey('script-delete')));
    await settle(tester);
    await tester.tap(find.text(en.delete).last);
    await settle(tester);
    expect(scriptRow, findsNothing);
    expect(find.byKey(const ValueKey('scripts-pick-one')), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Run starts the script as the app runs every script (without Squeezed, the upgrade page)',
      (tester) async {
    await pump(tester, pro: false);
    await tester.tap(find.byKey(const ValueKey('script-run-s1')));
    await settle(tester);
    expect(find.text('route upgrade'), findsOneWidget);
    await finish(tester);
  });

  // TypeScript (5.0): the language picker writes the script's "// zest-language:" line.
  testWidgets('the language picker: a starter in each language, the line written and taken out, the types to copy',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final db = await pump(tester);
    final picker = find.byKey(const ValueKey('script-language'));
    ZestSelect<ScriptLanguage> select() => tester.widget<ZestSelect<ScriptLanguage>>(picker);
    String source() => tester.widget<TextField>(find.byKey(const ValueKey('script-source'))).controller!.text;

    // A new script starts as the guide's first script, in JavaScript.
    await tester.tap(find.byKey(const ValueKey('scripts-new')));
    await settle(tester);
    expect(select().value, ScriptLanguage.javascript);
    expect([for (final i in select().items) i.label], ['JavaScript', 'TypeScript', 'JScript', 'Python']);
    expect(source(), scriptStarter(ScriptLanguage.javascript));
    expect(find.byKey(const ValueKey('script-copy-types')), findsNothing);
    expect(find.byKey(const ValueKey('script-typescript-note')), findsNothing);

    // TypeScript: the untouched starter becomes TypeScript's, with the note and the types to copy.
    select().onChanged!(ScriptLanguage.typescript);
    await settle(tester);
    expect(source(), scriptStarter(ScriptLanguage.typescript));
    expect(select().value, ScriptLanguage.typescript);
    expect(find.text(en.scriptsTypeScriptNote), findsOneWidget);
    expect(tester.widget<ScriptCodeField>(find.byType(ScriptCodeField)).label, 'TypeScript',
        reason: 'the field is named for its language');
    await tester.tap(find.byKey(const ValueKey('script-copy-types')));
    await settle(tester);
    expect(copied, scriptApiDeclarations());

    // A kept script: the picker writes its line, and the line saves with it.
    await tester.tap(scriptRow);
    await settle(tester);
    expect(select().value, ScriptLanguage.javascript);
    select().onChanged!(ScriptLanguage.typescript);
    await settle(tester);
    expect(source(), "// zest-language: typescript\nzest.connect('web-01').run('df -h');");
    await tester.tap(find.byKey(const ValueKey('script-save')));
    await settle(tester);
    final saved = await tester.runAsync(() => db.scriptsDao.getById('s1'));
    expect(saved!.source, "// zest-language: typescript\nzest.connect('web-01').run('df -h');");
    // Back to JavaScript: the line goes, nothing else changes.
    select().onChanged!(ScriptLanguage.javascript);
    await settle(tester);
    expect(source(), "zest.connect('web-01').run('df -h');");
    // Typing the line turns the picker too.
    await tester.enterText(find.byKey(const ValueKey('script-source')), "// zest-language: ts\nlet a: number = 1;");
    await settle(tester);
    expect(select().value, ScriptLanguage.typescript);
    await finish(tester);
  });

  testWidgets("on a phone: the list alone, and a script's editor a page of its own", (tester) async {
    await pump(tester, size: const Size(390, 844));
    expect(find.byKey(const ValueKey('script-editor')), findsNothing);
    expect(find.byKey(const ValueKey('scripts-pick-one')), findsNothing);
    await tester.tap(scriptRow);
    await settle(tester);
    expect(find.byType(ScriptEditorPage), findsOneWidget);
    expect(find.byKey(const ValueKey('script-editor')), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Convert VBScript dialog populates script editor via Use in script editor', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('scripts-convert-vbs')));
    await settle(tester);
    expect(find.text('Convert SecureCRT VBScript'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('vbs-input')),
      'crt.Screen.Send "show ver" & vbCr',
    );
    await press(tester, 'vbs-convert');
    await press(tester, 'vbs-use');

    final sourceText = tester.widget<TextField>(find.byKey(const ValueKey('script-source'))).controller!.text;
    final nameText = 
        tester.widget<ZestField>(find.byKey(const ValueKey('script-name'))).controller!.text;
    expect(sourceText, contains('crt.Screen.Send'));
    expect(sourceText, contains('show ver'));
    expect(nameText, en.vbScriptOutputLabel('JavaScript'));
    await finish(tester);
  });
}
