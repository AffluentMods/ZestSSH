import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/widgets/scripts_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/profile_providers.dart' show refreshPersonState;
import 'package:zestssh/providers/purchase_providers.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What the Scripts editor holds, and when it lets go of it: unsaved text is asked about before
/// another script is opened and before Back, kept while the page is away and while the window is
/// narrower; a change of profile closes what was open; a draft opened before the lists loaded is
/// read from the database; and a script a sync changed under an open editor is loaded, or said
/// where the editor holds unsaved text. Names are made up.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  setUp(() => L10nGlobal.update(en));

  late AppDatabase db;
  late ProviderContainer container;
  final now = DateTime(2026, 11, 24, 9);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> seed(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await tester.runAsync(() async {
      await db.scriptsDao.insertDraft(ScriptDraftsCompanion.insert(
        id: 'd1',
        name: 'Restart the web tier',
        source: "const s = zest.connect('web-01');\ns.run('systemctl restart nginx');",
        proposedBy: 'helper-bot',
        createdAt: now,
      ));
      await db.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 's1', name: 'Disk check', source: "zest.connect('web-01').run('df -h');", createdAt: now, updatedAt: now));
      await db.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 's2', name: 'Uptime', source: "zest.connect('web-01').run('uptime');", createdAt: now, updatedAt: now));
    });
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      treeDatabaseProvider.overrideWithValue(db),
      dbReadyProvider.overrideWithValue(true),
      isProProvider.overrideWith((ref) => _Pro(true)),
    ]);
  }

  Future<void> pumpHome(WidgetTester tester, Widget home, {Size size = const Size(1280, 800)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: home,
      ),
    ));
    await settle(tester);
  }

  /// The Scripts page, which [shown] takes away and brings back (a terminal in its place).
  Future<ValueNotifier<bool>> pump(WidgetTester tester, {Size size = const Size(1280, 800)}) async {
    await seed(tester);
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    await pumpHome(
      tester,
      Scaffold(
        body: ValueListenableBuilder<bool>(
          valueListenable: shown,
          builder: (_, on, _) => on ? const ScriptsView() : const Text('a terminal'),
        ),
      ),
      size: size,
    );
    return shown;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(minutes: 5));
    await tester.runAsync(db.close);
  }

  final s1 = find.byKey(const ValueKey('script-s1'));
  final s2 = find.byKey(const ValueKey('script-s2'));
  final nameField = find.byKey(const ValueKey('script-name'));
  final sourceField = find.byKey(const ValueKey('script-source'));
  String text(WidgetTester tester, Finder field) => 
      tester.widget<TextField>(find.descendant(of: field, matching: find.byType(TextField), matchRoot: true)).controller!.text;
  Future<SavedScript?> kept(WidgetTester tester, String id) => tester.runAsync<SavedScript?>(() => db.scriptsDao.getById(id));

  group('unsaved text', () {
    testWidgets('another script picked: the discard question; Cancel stays, Discard opens it, Save saves first',
        (tester) async {
      await pump(tester);
      await tester.tap(s1);
      await settle(tester);
      await tester.enterText(sourceField, "zest.connect('web-01').run('df -h /var');");
      await tester.tap(s2);
      await settle(tester);
      expect(find.text(en.zestDiscardTitle), findsOneWidget, reason: 'the text typed was replaced with no word');
      await tester.tap(find.text(en.zestDiscardCancel));
      await settle(tester);
      expect(text(tester, nameField), 'Disk check');
      expect(text(tester, sourceField), "zest.connect('web-01').run('df -h /var');");

      // Save: saved, then the other script opens.
      await tester.tap(s2);
      await settle(tester);
      await tester.tap(find.text(en.zestDiscardSave).last);
      await settle(tester);
      expect((await kept(tester, 's1'))!.source, "zest.connect('web-01').run('df -h /var');");
      expect(text(tester, nameField), 'Uptime');

      // Discard: nothing saved, the other script opens.
      await tester.enterText(sourceField, 'zest.log(1);');
      await tester.tap(s1);
      await settle(tester);
      await tester.tap(find.text(en.zestDiscardDiscard));
      await settle(tester);
      expect(text(tester, nameField), 'Disk check');
      expect((await kept(tester, 's2'))!.source, "zest.connect('web-01').run('uptime');");

      // With nothing unsaved, no question.
      await tester.tap(s2);
      await settle(tester);
      expect(find.text(en.zestDiscardTitle), findsNothing);
      expect(text(tester, nameField), 'Uptime');
      await finish(tester);
    });

    testWidgets('the page goes (a terminal in its place) and comes back: the same script, with what was typed',
        (tester) async {
      final shown = await pump(tester);
      await tester.tap(s1);
      await settle(tester);
      await tester.enterText(sourceField, "zest.connect('web-01').run('df -h /srv');");
      shown.value = false;
      await settle(tester);
      expect(find.text('a terminal'), findsOneWidget);
      shown.value = true;
      await settle(tester);
      expect(text(tester, nameField), 'Disk check');
      expect(text(tester, sourceField), "zest.connect('web-01').run('df -h /srv');", reason: 'the text went with the page');
      expect((await kept(tester, 's1'))!.source, "zest.connect('web-01').run('df -h');", reason: 'kept unsaved');

      // With nothing unsaved, nothing is kept: the page comes back with nothing open.
      await tester.tap(find.byKey(const ValueKey('script-save')));
      await settle(tester);
      shown.value = false;
      await settle(tester);
      expect(container.read(scriptEditsKeptProvider).isEmpty, isTrue);
      shown.value = true;
      await settle(tester);
      expect(find.byKey(const ValueKey('scripts-pick-one')), findsOneWidget);
      await finish(tester);
    });

    testWidgets('the window made narrower, then wide again: the text typed is still there', (tester) async {
      await pump(tester);
      await tester.tap(s1);
      await settle(tester);
      await tester.enterText(sourceField, "zest.connect('web-01').run('df -h /home');");
      tester.view.physicalSize = const Size(700, 800);
      await settle(tester);
      expect(find.byKey(const ValueKey('script-editor')), findsNothing, reason: 'the list alone');
      // Wide again: the editor beside the list, with what was typed.
      tester.view.physicalSize = const Size(1280, 800);
      await settle(tester);
      expect(text(tester, sourceField), "zest.connect('web-01').run('df -h /home');", reason: 'the text went with the width');
      tester.view.physicalSize = const Size(700, 800);
      await settle(tester);
      // Another script picked there asks first.
      await tester.tap(s2);
      await settle(tester);
      expect(find.text(en.zestDiscardTitle), findsOneWidget);
      await tester.tap(find.text(en.zestDiscardCancel));
      await settle(tester);
      // The same script picked: its page, as it was left.
      await tester.tap(s1);
      await settle(tester);
      expect(find.byType(ScriptEditorPage), findsOneWidget);
      expect(text(tester, sourceField), "zest.connect('web-01').run('df -h /home');");
      // Wide again with its page up: the page stays, with the text.
      tester.view.physicalSize = const Size(1280, 800);
      await settle(tester);
      expect(text(tester, sourceField), "zest.connect('web-01').run('df -h /home');", reason: 'the text went with the width');
      await finish(tester);
    });

    testWidgets('on a phone, Back asks first; Cancel stays on the editor, Discard leaves', (tester) async {
      await pump(tester, size: const Size(390, 844));
      await tester.tap(s1);
      await settle(tester);
      await tester.enterText(sourceField, 'zest.log(2);');
      await tester.pump();
      await tester.pageBack();
      await settle(tester);
      expect(find.text(en.zestDiscardTitle), findsOneWidget, reason: 'Back left with no word');
      await tester.tap(find.text(en.zestDiscardCancel));
      await settle(tester);
      expect(find.byType(ScriptEditorPage), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      await tester.tap(find.text(en.zestDiscardDiscard));
      await settle(tester);
      await tester.pump(const Duration(seconds: 1)); // (the page's way out)
      expect(find.byType(ScriptEditorPage), findsNothing);
      expect((await kept(tester, 's1'))!.source, "zest.connect('web-01').run('df -h');");
      // Opened again: as it is saved.
      await tester.tap(s1);
      await settle(tester);
      expect(text(tester, sourceField), "zest.connect('web-01').run('df -h');");
      // With nothing unsaved, Back leaves at once.
      await tester.pageBack();
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(en.zestDiscardTitle), findsNothing);
      expect(find.byType(ScriptEditorPage), findsNothing);
      await finish(tester);
    });
  });

  group('a change of profile', () {
    testWidgets('the script open beside the list closes: it was the profile before\'s', (tester) async {
      await pump(tester);
      await tester.tap(s1);
      await settle(tester);
      await tester.enterText(sourceField, 'zest.log(3);');
      refreshPersonState(container);
      await settle(tester);
      expect(find.byKey(const ValueKey('script-editor')), findsNothing, reason: 'the editor stayed open');
      expect(find.byKey(const ValueKey('scripts-pick-one')), findsOneWidget);
      expect(find.text('zest.log(3);'), findsNothing);
      expect(container.read(scriptEditsKeptProvider).isEmpty, isTrue);
      await finish(tester);
    });

    testWidgets('the editor\'s page on a phone closes, and so does a page opened for a recording', (tester) async {
      await pump(tester, size: const Size(390, 844));
      await tester.tap(s1);
      await settle(tester);
      await tester.enterText(sourceField, 'zest.log(4);');
      refreshPersonState(container);
      await settle(tester);
      expect(find.byType(ScriptEditorPage), findsNothing);
      expect(find.text(en.zestDiscardTitle), findsNothing);

      // The page a recording's Open pushes, on its own.
      final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
      navigator.push(MaterialPageRoute<void>(builder: (_) => const ScriptEditorPage(pick: DraftScriptPick('d1'))));
      await settle(tester);
      expect(find.byType(ScriptEditorPage), findsOneWidget);
      refreshPersonState(container);
      await settle(tester);
      expect(find.byType(ScriptEditorPage), findsNothing);
      await finish(tester);
    });
  });

  testWidgets('a draft opened before the lists were ever read (Record as script, Stop, Open): the recording, not an empty editor',
      (tester) async {
    await seed(tester);
    await pumpHome(tester, const ScriptEditorPage(pick: DraftScriptPick('d1')), size: const Size(390, 844));
    expect(find.byKey(const ValueKey('script-draft-note')), findsOneWidget, reason: 'opened as a new script');
    expect(text(tester, nameField), 'Restart the web tier');
    expect(text(tester, sourceField), startsWith("const s = zest.connect('web-01');"));
    // Saved from there: the draft becomes the script, once.
    await tester.ensureVisible(find.byKey(const ValueKey('script-save')));
    await tester.tap(find.byKey(const ValueKey('script-save')));
    await settle(tester);
    expect((await tester.runAsync(db.scriptsDao.getDrafts))!, isEmpty);
    expect([for (final s in (await tester.runAsync(db.scriptsDao.getAll))!) s.name],
        containsAll(['Restart the web tier', 'Disk check', 'Uptime']));
    await finish(tester);
  });

  group('a script a sync changed under the open editor', () {
    Future<void> syncChanges(WidgetTester tester, String source) => tester.runAsync(() => db.scriptsDao.updateScript(
        ScriptsCompanion(id: const Value('s1'), source: Value(source), updatedAt: Value(now.add(const Duration(hours: 1))))));

    testWidgets('with nothing unsaved, the editor shows the script as it is now', (tester) async {
      await pump(tester);
      await tester.tap(s1);
      await settle(tester);
      await syncChanges(tester, "zest.connect('db-01').run('df -h');");
      await settle(tester);
      expect(text(tester, sourceField), "zest.connect('db-01').run('df -h');", reason: 'the old text stayed, and Run ran it');
      expect(find.byKey(const ValueKey('script-changed-note')), findsNothing);
      await finish(tester);
    });

    testWidgets('with unsaved text: a note with Load; Save asks, and Save mine or Load is the person\'s choice',
        (tester) async {
      await pump(tester);
      await tester.tap(s1);
      await settle(tester);
      await tester.enterText(nameField, 'Disk check (mine)');
      await syncChanges(tester, "zest.connect('db-01').run('df -h');");
      await settle(tester);
      expect(find.byKey(const ValueKey('script-changed-note')), findsOneWidget, reason: 'nothing said of the change');
      expect(text(tester, sourceField), "zest.connect('web-01').run('df -h');", reason: 'what was typed is not replaced unasked');

      // Save: asked first. Cancel writes nothing.
      await tester.tap(find.byKey(const ValueKey('script-save')));
      await settle(tester);
      expect(find.text(en.scriptsChangedTitle), findsOneWidget, reason: 'saved over the change with no word');
      await tester.tap(find.text(en.cancel));
      await settle(tester);
      expect((await kept(tester, 's1'))!.source, "zest.connect('db-01').run('df -h');");
      expect((await kept(tester, 's1'))!.name, 'Disk check');

      // Save mine: the editor's text is what is kept.
      await tester.tap(find.byKey(const ValueKey('script-save')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('script-changed-mine')));
      await settle(tester);
      expect((await kept(tester, 's1'))!.source, "zest.connect('web-01').run('df -h');");
      expect((await kept(tester, 's1'))!.name, 'Disk check (mine)');
      expect(find.byKey(const ValueKey('script-changed-note')), findsNothing);

      // Again, and Load: the changed script is in the editor, and nothing was written.
      await tester.enterText(nameField, 'Disk check (again)');
      await syncChanges(tester, "zest.connect('db-02').run('df -h');");
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('script-changed-note-load')));
      await settle(tester);
      expect(text(tester, sourceField), "zest.connect('db-02').run('df -h');");
      expect(text(tester, nameField), 'Disk check (mine)');
      expect(find.byKey(const ValueKey('script-changed-note')), findsNothing);
      await finish(tester);
    });

    testWidgets('a script deleted elsewhere: the editor closes; with unsaved text it stays, and Save keeps it again',
        (tester) async {
      await pump(tester);
      await tester.tap(s1);
      await settle(tester);
      await tester.runAsync(() => db.scriptsDao.deleteScript('s1'));
      await settle(tester);
      expect(find.byKey(const ValueKey('scripts-pick-one')), findsOneWidget);

      await tester.tap(s2);
      await settle(tester);
      await tester.enterText(sourceField, "zest.connect('web-01').run('uptime -p');");
      await tester.runAsync(() => db.scriptsDao.deleteScript('s2'));
      await settle(tester);
      expect(text(tester, sourceField), "zest.connect('web-01').run('uptime -p');");
      await tester.tap(find.byKey(const ValueKey('script-save')));
      await settle(tester);
      final all = (await tester.runAsync(db.scriptsDao.getAll))!;
      expect([for (final s in all) (s.name, s.source)], [('Uptime', "zest.connect('web-01').run('uptime -p');")]);
      await finish(tester);
    });
  });

  testWidgets('a save leaves what the script is meant for as it was (its hint is not the editor\'s to clear)',
      (tester) async {
    await pump(tester);
    await tester.runAsync(() => db.scriptsDao.updateScript(
        const ScriptsCompanion(id: Value('s1'), targets: Value('{"hosts":["h1"]}'))));
    await tester.tap(s1);
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('script-about')), 'Free space');
    await tester.tap(find.byKey(const ValueKey('script-save')));
    await settle(tester);
    final saved = (await kept(tester, 's1'))!;
    expect((saved.description, saved.targets), ('Free space', '{"hosts":["h1"]}'));
    await finish(tester);
  });
}
