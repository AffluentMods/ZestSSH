import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/snippets/starter_snippets.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/command_history_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/redaction_providers.dart';
import 'package:zestssh/ui/screens/desktop/widgets/snippets_library_view.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

import '../../../helpers/desktop_mouse.dart';

/// A computer's Snippets page with no snippet yet: what a snippet is and how
/// a ${NAME} works, starters to tick in their folders and Add N snippets,
/// Save from your history; no editor beside it until New snippet, and that
/// editor without Usage (nothing to say yet) and with hints that read as
/// examples.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> pumpPage(WidgetTester tester, {List<CommandHistoryEntry> history = const [], bool keeping = true}) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    debugTopSnackBarOnPhone = false;
    addTearDown(() => debugTopSnackBarOnPhone = null);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'command_history_enabled': keeping});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        sharedPreferencesProvider.overrideWithValue(prefs),
        redactionFleetRegistrar.overrideWith((ref) {}),
        recentCommandHistoryProvider.overrideWith((ref) => Stream.value(history)),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: Scaffold(body: SnippetsLibraryView()),
      ),
    ));
    await settle(tester);
  }

  Future<void> closePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 11));
  }

  Finder hint(String text) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == text);

  Future<List<Snippet>> stored(WidgetTester tester) async => (await tester.runAsync(db.snippetsDao.getAll))!;

  desktopTest('the start page alone: what a snippet is, the starters in folders, three ticked; no editor', (tester) async {
    await pumpPage(tester);
    expect(find.text(en.snippetsStartTitle), findsOneWidget);
    expect(find.textContaining(en.snippetsStartBody(r'${NAME}').substring(0, 30), findRichText: true), findsOneWidget);
    for (final s in StarterSnippet.values) {
      expect(find.byKey(ValueKey('snippets-starter-${s.name}')), findsOneWidget, reason: s.name);
    }
    for (final f in StarterFolder.values) {
      expect(find.text(f.nameIn(en)), findsWidgets, reason: f.name);
    }
    expect(find.text(en.snippetsStartAdd(3)), findsOneWidget);
    // No editor open beside it, and no "No snippets yet" either.
    expect(hint(en.snippetsExampleHint(en.snippetsLabelHint)), findsNothing);
    expect(find.text(en.snippetsNone), findsNothing);
    await closePage(tester);
  });

  desktopTest('ticking changes the count, and Add N snippets saves them in their folders', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey('snippets-starter-serviceLog')));
    await tester.tap(find.byKey(const ValueKey('snippets-starter-listening')));
    await tester.tap(find.byKey(const ValueKey('snippets-starter-followFile')));
    await tester.pump();
    expect(find.text(en.snippetsStartAdd(4)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('snippets-start-add')));
    await settle(tester);
    final saved = {for (final s in await stored(tester)) s.label: (s.command, s.category)};
    expect(saved, {
      en.snippetsStarterDiskUsage: ('df -h', en.snippetsCatSystem),
      en.snippetsStarterRestartContainer: (r'docker restart ${NAME}', en.snippetsCatDocker),
      en.snippetsStarterListening: ('sudo ss -tlnp', en.snippetsCatNetwork),
      en.snippetsStarterFollowFile: (r'tail -f ${FILE}', en.snippetsCatFiles),
    });
    // Now there are snippets: the library, not the start page.
    expect(find.text(en.snippetsStartTitle), findsNothing);
    expect(find.text(en.snippetsStarterDiskUsage), findsWidgets);
    await closePage(tester);
  });

  desktopTest('New snippet opens the editor beside it: hints read as examples, no Usage until there is some', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey('snippets-new')).first);
    await settle(tester);
    expect(hint(en.snippetsExampleHint(en.snippetsLabelHint)), findsOneWidget);
    expect(hint(en.snippetsExampleHint(r'docker restart ${NAME}')), findsOneWidget);
    expect(hint(en.snippetsAboutHint), findsOneWidget);
    expect(en.snippetsExampleHint(en.snippetsLabelHint), startsWith('e.g. '));
    expect(find.text(en.zestSnippetsUsageTitle), findsNothing);
    expect(find.text(en.zestSnippetsUsageNever), findsNothing);
    expect(find.byKey(const ValueKey('snippet-editor-no-usage')), findsOneWidget);
    // The starters stay beside the editor, to take instead.
    expect(find.byKey(const ValueKey('snippets-start-add')), findsOneWidget);
    // Closed, the start page is alone again.
    await tester.tap(find.byTooltip(en.close).first);
    await settle(tester);
    expect(hint(en.snippetsExampleHint(en.snippetsLabelHint)), findsNothing);
    expect(find.text(en.snippetsStartTitle), findsOneWidget);
    await closePage(tester);
  });

  desktopTest('Save from your history: the commands ticked become snippets named after them', (tester) async {
    final at = DateTime(2026, 11, 20, 9);
    CommandHistoryEntry entry(String id, String command, int minutes) => CommandHistoryEntry(
        id: id, command: command, connectionId: 'c1', hostLabel: 'web-01', createdAt: at.add(Duration(minutes: minutes)));
    await pumpPage(tester, history: [
      entry('h1', 'docker compose logs --tail 3 api', 1),
      entry('h2', 'sudo systemctl restart redis', 2),
      entry('h3', 'docker compose logs --tail 3 api', 3),
    ]);
    await tester.tap(find.byKey(const ValueKey('snippets-from-history')));
    await settle(tester);
    expect(find.text(en.histPickSnippetsTitle), findsOneWidget);
    // The same command on the same host once.
    expect(find.text('docker compose logs --tail 3 api'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('history-pick-h2')));
    await tester.pump();
    expect(find.text(en.histPickSnippetsAction(1)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('history-pick-take')));
    await settle(tester);
    final saved = await stored(tester);
    expect([for (final s in saved) (s.label, s.command)], [('sudo systemctl restart redis', 'sudo systemctl restart redis')]);
    await closePage(tester);
  });

  desktopTest('with history off, the picker says so and offers nothing to take', (tester) async {
    await pumpPage(tester, keeping: false);
    await tester.tap(find.byKey(const ValueKey('snippets-from-history')));
    await settle(tester);
    expect(find.text(en.histPickNoneOff), findsOneWidget);
    expect(find.byKey(const ValueKey('history-pick-list')), findsNothing);
    await closePage(tester);
  });

  test('a long command makes a name cut at 48 characters, on one line', () {
    expect(snippetLabelFromCommand('  ls   -la\n/etc  '), 'ls -la /etc');
    final long = snippetLabelFromCommand('find / -type f -size +100M 2>/dev/null | sort -h | head -20 | tee out');
    expect(long.length, 48);
    expect(long, endsWith('…'));
  });
}
