// A computer's Automation page with no workflow yet: the templates full
// width, each with the steps it holds; New workflow and Make one from your
// history; and no blank editor beside them until the person chooses.

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/automation/workflow_templates.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/command_history_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/redaction_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/ui/screens/desktop/widgets/automation_view.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final made = DateTime(2026, 1, 1);

  test("a template's card shows the steps its workflow has, a line each", () {
    expect(templateStepLines(WorkflowTemplate.updatePackages, en), [
      WorkflowTemplate.updatePackages.snippet(en)!.command,
      en.autoTplStepNotify(en.autoTplUpdatesFinished),
    ]);
    expect(templateStepLines(WorkflowTemplate.restartContainer, en), [r'docker restart ${CONTAINER}']);
    expect(templateStepLines(WorkflowTemplate.checkDiskSpace, en), [kDiskOver85Command]);
    expect(templateStepLines(WorkflowTemplate.backUpFolder, en), [r'rsync -az ${FOLDER}/ ${DESTINATION}']);
  });

  test('commands of the history become a step each, in their order, on the host each ran on', () {
    final wf = buildHistoryWorkflow(
      [(command: ' uptime ', connectionId: 'web-01'), (command: 'df -h', connectionId: 'gone')],
      en,
      savedHostIds: {'web-01'},
    );
    expect(wf.name, en.autoHistoryWorkflowName);
    expect([for (final s in wf.steps) (s.type, s.command, s.connectionId)], [
      (WorkflowStepType.execute, 'uptime', 'web-01'),
      (WorkflowStepType.execute, 'df -h', null),
    ]);
  });

  late AppDatabase db;
  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    for (final id in ['web-01', 'db-primary']) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: id,
            host: '$id.example.internal',
            createdAt: made,
            updatedAt: made,
          ));
    }
  });
  tearDown(() => db.close().timeout(const Duration(seconds: 5), onTimeout: () {}));

  Future<ProviderContainer> pump(WidgetTester tester, {List<CommandHistoryEntry> history = const []}) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    debugTopSnackBarOnPhone = false;
    addTearDown(() => debugTopSnackBarOnPhone = null);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'automation_enabled': true, 'command_history_enabled': true});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      redactionFleetRegistrar.overrideWith((ref) {}),
      isProProvider.overrideWith((ref) => _Pro()),
      recentCommandHistoryProvider.overrideWith((ref) => Stream.value(history)),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: Scaffold(body: AutomationView()),
      ),
    ));
    await settle(tester);
    return container;
  }

  Future<void> finish(WidgetTester tester, ProviderContainer container) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    container.dispose();
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(seconds: 1));
    }
  }

  testWidgets('the start page alone, full width: templates with their steps, one orange New workflow, no editor',
      (tester) async {
    final container = await pump(tester);
    expect(find.byKey(const ValueKey('automation-start-page')), findsOneWidget);
    expect(find.text(en.autoStartTitle), findsOneWidget);
    for (final t in WorkflowTemplate.values) {
      final card = find.byKey(ValueKey('automation-template-${t.name}'));
      expect(card, findsOneWidget);
      for (final line in templateStepLines(t, en)) {
        expect(find.descendant(of: card, matching: find.text(line)), findsOneWidget, reason: '${t.name}: $line');
      }
      expect(find.descendant(of: card, matching: find.text(en.autoTplUse)), findsOneWidget);
    }
    // The page is the start page full width: the cards run across it.
    final first = tester.getTopLeft(find.byKey(const ValueKey('automation-template-updatePackages')));
    final last = tester.getTopLeft(find.byKey(const ValueKey('automation-template-backUpFolder')));
    expect(last.dy, first.dy, reason: 'four on one row');
    // No editor beside it, and New workflow only once (the page head's waits
    // until there is a workflow).
    expect(find.text(en.autoSaveWorkflow), findsNothing);
    expect(find.byKey(const ValueKey('automation-new-workflow')), findsNothing);
    expect(find.byKey(const ValueKey('automation-start-new')), findsOneWidget);
    expect(tester.getBottomLeft(find.byKey(const ValueKey('automation-start-new'))).dy, lessThan(first.dy),
        reason: 'before the templates, in sight in a low window');
    expect(find.text(en.autoFromHistory), findsOneWidget);
    await finish(tester, container);
  });

  testWidgets('New workflow opens the editor beside the page; closed, the page is alone again', (tester) async {
    final container = await pump(tester);
    await tester.tap(find.byKey(const ValueKey('automation-start-new')));
    await settle(tester);
    expect(find.text(en.autoSaveWorkflow), findsOneWidget);
    // The templates stay beside it, to take instead.
    expect(find.byKey(const ValueKey('automation-template-checkDiskSpace')), findsOneWidget);
    await tester.tap(find.byTooltip(en.close).first);
    await settle(tester);
    expect(find.text(en.autoSaveWorkflow), findsNothing);
    expect(find.byKey(const ValueKey('automation-start-page')), findsOneWidget);
    await finish(tester, container);
  });

  testWidgets('Make one from your history: the commands ticked, in that order, a step each on its host',
      (tester) async {
    final at = DateTime(2026, 11, 20, 9);
    CommandHistoryEntry entry(String id, String command, String host, int minutes) => CommandHistoryEntry(
        id: id, command: command, connectionId: host, hostLabel: host, createdAt: at.add(Duration(minutes: minutes)));
    final container = await pump(tester, history: [
      entry('h1', 'sudo apt-get update', 'web-01', 1),
      entry('h2', 'sudo systemctl restart nginx', 'web-01', 2),
      entry('h3', 'pg_dump shop > backups/shop.dump', 'db-primary', 3),
    ]);
    await tester.tap(find.byKey(const ValueKey('automation-from-history')));
    await settle(tester);
    expect(find.text(en.histPickWorkflowTitle), findsOneWidget);
    expect(find.text(en.histPickWorkflowAction(0)), findsOneWidget);
    // Ticked in the order they should run, which is not the list's.
    await tester.tap(find.byKey(const ValueKey('history-pick-h3')));
    await tester.tap(find.byKey(const ValueKey('history-pick-h1')));
    await tester.pump();
    expect(find.text(en.histPickWorkflowAction(2)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('history-pick-take')));
    await settle(tester);
    expect(find.text(en.autoSaveWorkflow), findsOneWidget);
    await tester.tap(find.text(en.autoSaveWorkflow));
    await settle(tester);
    final saved = container.read(workflowsProvider).single;
    expect(saved.name, en.autoHistoryWorkflowName);
    expect([for (final s in saved.steps) (s.command, s.connectionId)], [
      ('pg_dump shop > backups/shop.dump', 'db-primary'),
      ('sudo apt-get update', 'web-01'),
    ]);
    await finish(tester, container);
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 60));
  }
}
