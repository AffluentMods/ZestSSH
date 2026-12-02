// The highlight sets' list and editor (5.0), opened from Alerts: a new set
// with a name, a highlight and a host it is on, saved in the Tree; a host
// moved from one set to another; a set deleted. And a phone's alert editor
// saving what an alert does and how its highlight draws.

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/highlights/highlight_set_providers.dart';
import 'package:zestssh/features/highlights/highlight_sets.dart';
import 'package:zestssh/features/highlights/highlight_sets_ui.dart';
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/triggers/widgets/trigger_edit_dialog.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  /// The app with one button that opens [open]; a host and a group in the database.
  Future<ProviderContainer> pump(WidgetTester tester, void Function(BuildContext context) open) async {
    tester.view.physicalSize = const Size(1400, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    final at = DateTime(2026, 11, 24);
    await tester.runAsync(() async {
      await db.into(db.connectionGroups).insert(ConnectionGroupsCompanion.insert(id: 'g1', name: 'Core', createdAt: at));
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1', label: 'switch-01', host: '10.50.0.21', groupId: const Value('g1'), createdAt: at, updatedAt: at));
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => open(context), child: const Text('open')),
          ),
        ),
      ),
    ));
    await settle(tester);
    return container;
  }

  Future<HighlightSet?> setById(String id) async {
    final row = await db.highlightSetsDao.getById(id);
    return row == null ? null : highlightSetOf(row);
  }

  testWidgets('a new set: its name, a highlight drawn bold, and a host it is on, kept in the Tree', (tester) async {
    await pump(tester, (context) => showHighlightSets(context));
    await tester.tap(find.text('open'));
    await settle(tester);
    expect(find.text(l10n.hlSetsTitle), findsOneWidget);
    expect(find.text(l10n.hlSetsEmpty), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('highlight-sets-new')));
    await settle(tester);
    expect(find.text(l10n.hlSetNewTitle), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('highlight-set-name')), 'Network gear');
    await tester.enterText(find.byKey(const ValueKey('highlight-set-pattern-0')), r'\berr-disabled\b');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('alert-style-bold')));
    await tester.tap(find.byKey(const ValueKey('alert-style-bold')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('highlight-set-add-host')));
    await tester.tap(find.byKey(const ValueKey('highlight-set-add-host')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('switch-01').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('highlight-set-scope-host:h1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('highlight-set-save')));
    await settle(tester);

    final rows = await tester.runAsync(() => db.highlightSetsDao.getAll());
    expect(rows, hasLength(1));
    final set = highlightSetOf(rows!.single);
    expect(set.name, 'Network gear');
    expect(set.rules, [
      const HighlightRule(pattern: r'\berr-disabled\b', look: HighlightLook(background: 0xFFE8600A, bold: true)),
    ]);
    expect(set.scopes, {'host:h1'});
    // Back in the list.
    expect(find.text('Network gear'), findsOneWidget);
    expect(find.text(l10n.hlSetRuleCount(1)), findsNothing, reason: 'the two counts share a line');
    expect(find.textContaining(l10n.hlSetRuleCount(1)), findsOneWidget);
  });

  testWidgets('a pattern that is no regular expression cannot be saved', (tester) async {
    await pump(tester, (context) => showHighlightSetEditor(context));
    await tester.tap(find.text('open'));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('highlight-set-name')), 'Broken');
    await tester.enterText(find.byKey(const ValueKey('highlight-set-pattern-0')), '([unclosed');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('highlight-set-save')));
    await settle(tester);
    expect(await tester.runAsync(() => db.highlightSetsDao.getAll()), isEmpty);
  });

  testWidgets('a host put on a second set leaves the first; Delete asks and takes the set away', (tester) async {
    await tester.runAsync(() async {
      final store = HighlightSetStore(db);
      await store.save(const HighlightSet(
          id: 'a', name: 'Old', rules: [HighlightRule(pattern: 'x', look: HighlightLook(bold: true))], scopes: {'host:h1'}));
      await store.save(const HighlightSet(
          id: 'b', name: 'New', rules: [HighlightRule(pattern: 'y', look: HighlightLook(bold: true))], scopes: {}));
    });
    await pump(tester, (context) => showHighlightSets(context));
    await tester.tap(find.text('open'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('highlight-set-edit-b')));
    await settle(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('highlight-set-add-host')));
    await tester.tap(find.byKey(const ValueKey('highlight-set-add-host')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('switch-01').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('highlight-set-save')));
    await settle(tester);
    expect((await tester.runAsync(() => setById('a')))!.scopes, isEmpty);
    expect((await tester.runAsync(() => setById('b')))!.scopes, {'host:h1'});

    await tester.tap(find.byKey(const ValueKey('highlight-set-delete-a')));
    await settle(tester);
    expect(find.text(l10n.hlSetDeleteTitle), findsOneWidget);
    await tester.tap(find.text(l10n.delete).last);
    await settle(tester);
    expect(await tester.runAsync(() => setById('a')), isNull);
  });

  testWidgets("a phone's alert editor saves a reply and how the highlight draws", (tester) async {
    TriggerEditResult? result;
    await pump(tester, (context) async {
      result = await showTriggerEditDialog(context: context, connections: const []);
    });
    await tester.tap(find.text('open'));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, l10n.trgNameHint), 'Pager');
    await tester.enterText(find.widgetWithText(TextField, r'e.g. (?i)\berror\b'), '--More--');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('alert-act-kind')));
    await tester.tap(find.byKey(const ValueKey('alert-act-kind')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.trgActKindText).last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('alert-act-text')), ' ');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('trigger-edit-save')));
    await settle(tester);
    expect(result, isNotNull);
    expect(result!.act, const TriggerAct(action: ZestAction.text(' ')));
    expect(result!.highlightStyle, TriggerHighlightStyle.plain);
    expect(result!.notify, isTrue);
  });
}
