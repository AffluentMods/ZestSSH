import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/automation/workflow_events.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/models/workflow_event.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';

/// Events as triggers (5.0, step 5.5): each event starts the workflows whose triggers name it, once; a
/// run an event started starts no other, nor does an event while it is going; a trigger past its runs
/// in an hour is turned off; the run is one with nobody there; and it is told named data only.

Workflow _flow(String id, List<WorkflowEventTrigger> on, {String command = 'echo {{event.kind}} {{event.host_id}}'}) =>
    Workflow(id: id, name: 'Flow $id', createdAt: DateTime(2026, 11, 24), onEvents: on, steps: [
      WorkflowStep(id: 's', type: WorkflowStepType.execute, connectionId: 'h1', command: command),
    ]);

/// Squeezed, which starting by itself needs.
class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Recording extends WorkflowNotifier {
  _Recording(super.dao, super.ref);

  final runs = <(String, bool, Workflow?)>[];

  @override
  Future<WorkflowResult> runWorkflow(String workflowId, {bool unattended = false, Workflow? thisRun}) async {
    runs.add((workflowId, unattended, thisRun));
    return WorkflowResult(
        workflowId: workflowId, workflowName: '', success: true, stepResults: const [], totalElapsed: Duration.zero);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  setUp(() => L10nGlobal.update(en));

  group('the hub', () {
    late List<Workflow> flows;
    late List<Workflow> ran;
    late List<(String, int)> turnedOff;
    late DateTime now;
    Future<void> Function(Workflow w)? runWith;

    WorkflowEventHub hub() => WorkflowEventHub(
          workflows: () async => flows,
          isOwnHost: (id) async => id.startsWith('h'),
          groupOf: (id) async => id == 'h1' ? 'g-web' : null,
          run: (w) async {
            ran.add(w);
            await runWith?.call(w);
          },
          turnOff: (w, i) async => turnedOff.add((w.id, i)),
          clock: () => now,
        );

    setUp(() {
      ran = [];
      turnedOff = [];
      runWith = null;
      now = DateTime(2026, 11, 24, 9);
    });

    test('each event starts the workflows that name it, once; a host event only for the hosts or groups watched',
        () async {
      flows = [
        for (final e in WorkflowEvent.values) _flow(e.key, [WorkflowEventTrigger(event: e)]),
        _flow('web-only', [const WorkflowEventTrigger(event: WorkflowEvent.hostConnected, groupIds: ['g-web'])]),
        _flow('db-only', [const WorkflowEventTrigger(event: WorkflowEvent.hostConnected, hostIds: ['h2'])]),
        _flow('off', [const WorkflowEventTrigger(event: WorkflowEvent.hostConnected, enabled: false)]),
      ];
      final h = hub();
      for (final e in WorkflowEvent.values) {
        ran.clear();
        await h.fire(WorkflowEventData(e, hostId: 'h1', sessionId: 'sess-1', exitCode: 2));
        await pumpEventQueue();
        expect([for (final w in ran) w.id], e == WorkflowEvent.hostConnected ? [e.key, 'web-only'] : [e.key], reason: e.key);
      }
      // Not the person's own host: nothing.
      ran.clear();
      expect(await h.fire(const WorkflowEventData(WorkflowEvent.hostConnected, hostId: 'team-host')), 0);
      expect(ran, isEmpty);
    });

    test('loops are refused: an event of a run an event started, or one while such a run is going, starts nothing',
        () async {
      flows = [
        _flow('a', [const WorkflowEventTrigger(event: WorkflowEvent.commandFailed)]),
        _flow('b', [const WorkflowEventTrigger(event: WorkflowEvent.hostConnected)]),
      ];
      final h = hub();
      final hold = Completer<void>();
      var inner = -1;
      runWith = (w) async {
        // The run fails a command of its own, which would start 'a' again.
        inner = await h.fire(const WorkflowEventData(WorkflowEvent.commandFailed, hostId: 'h1'));
        await hold.future;
      };
      expect(await h.fire(const WorkflowEventData(WorkflowEvent.commandFailed, hostId: 'h1')), 1);
      await pumpEventQueue();
      expect(inner, 0, reason: "an event of the event's run");
      // While it is going, another event starts nothing either.
      expect(await h.fire(const WorkflowEventData(WorkflowEvent.hostConnected, hostId: 'h1')), 0);
      hold.complete();
      await pumpEventQueue();
      expect(await h.fire(const WorkflowEventData(WorkflowEvent.hostConnected, hostId: 'h1')), 1, reason: 'once it ended');

      // What a run leaves behind (a timer it set) still counts as the run's, after it ended.
      await pumpEventQueue();
      final later = Completer<int>();
      runWith = (w) async {
        Timer(const Duration(milliseconds: 30), () => h.fire(const WorkflowEventData(WorkflowEvent.commandFailed, hostId: 'h1')).then(later.complete));
      };
      expect(await h.fire(const WorkflowEventData(WorkflowEvent.commandFailed, hostId: 'h1')), 1);
      expect(await later.future, 0, reason: 'fired in the run\'s zone after it ended');
    });

    test('a trigger starts at most its runs in an hour: past them it is turned off, with a notice', () async {
      flows = [_flow('a', [const WorkflowEventTrigger(event: WorkflowEvent.scheduledTaskFailed, maxPerHour: 2)])];
      final h = hub();
      for (var i = 0; i < 3; i++) {
        await h.fire(const WorkflowEventData(WorkflowEvent.scheduledTaskFailed));
        await pumpEventQueue();
        now = now.add(const Duration(minutes: 10));
      }
      expect(ran, hasLength(2));
      expect(turnedOff, [('a', 0)]);
    });

    test('what the run is told: named data only, ids and numbers, in its steps; nothing else', () async {
      final w = _flow('a', const [], command: 'logger {{event.kind}} {{event.host_id}} {{event.session_id}} {{event.exit_code}}');
      final told = withEventData(w, const WorkflowEventData(WorkflowEvent.commandFailed, hostId: 'h1', sessionId: 'sess-1', exitCode: 2));
      expect(told.steps.single.command, 'logger command_failed h1 sess-1 2');
      // Not an id: left out, so nothing of it reaches a shell.
      final odd = withEventData(w, const WorkflowEventData(WorkflowEvent.commandFailed, hostId: r'h1; rm -rf ~ $(id)'));
      expect(odd.steps.single.command, 'logger command_failed   ');
      expect(const WorkflowEventData(WorkflowEvent.sessionClosed).tokens.keys,
          {'{{event.kind}}', '{{event.host_id}}', '{{event.session_id}}', '{{event.exit_code}}'});
    });

    test('kept with the workflow, and read back; what this version does not know is left out', () {
      final w = _flow('a', [
        const WorkflowEventTrigger(event: WorkflowEvent.monitorAlert, hostIds: ['h1'], maxPerHour: 3),
        const WorkflowEventTrigger(event: WorkflowEvent.backupOrSyncFailed, enabled: false),
      ]);
      final again = Workflow.fromJson(jsonDecode(jsonEncode(w.toJson())) as Map<String, dynamic>);
      expect([for (final t in again.onEvents) t.toJson()], [for (final t in w.onEvents) t.toJson()]);
      expect(WorkflowEventTrigger.listFromJson('[{"event":"a_future_event"},{"event":"host_connected"}]').single.event,
          WorkflowEvent.hostConnected);
    });
  });

  group("the app's hub", () {
    late AppDatabase tree;
    late ProviderContainer container;
    late _Recording workflows;

    setUp(() async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      tree = AppDatabase.forTesting(NativeDatabase.memory());
      final at = DateTime(2026, 11, 24);
      await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: 'h1', label: 'web-01', host: '10.50.0.11', createdAt: at, updatedAt: at));
      await tree.workflowsDao.upsert(WorkflowNotifier.toCompanion(_flow('w1', [
        const WorkflowEventTrigger(event: WorkflowEvent.hostConnected),
        const WorkflowEventTrigger(event: WorkflowEvent.sessionClosed),
      ])));
      container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        treeDatabaseProvider.overrideWithValue(tree),
        workflowsDaoProvider.overrideWithValue(tree.workflowsDao),
        workflowsProvider.overrideWith((ref) => workflows = _Recording(tree.workflowsDao, ref)),
        isProProvider.overrideWith((ref) => _Pro()),
      ]);
      container.read(workflowsProvider);
      container.read(workflowEventHubProvider);
    });

    tearDown(() async {
      container.dispose();
      await tree.close();
    });

    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    test('a session connecting, then closing, starts the workflow each time, with nobody there, told its host',
        () async {
      final sessions = container.read(activeSessionsProvider.notifier);
      SessionState s(SessionStatus status) => SessionState(status: status, connectionId: 'h1', connectionLabel: 'web-01');
      sessions.state = {'sess-1': s(SessionStatus.connecting)};
      sessions.state = {'sess-1': s(SessionStatus.connected)};
      await settle();
      sessions.state = {'sess-1': s(SessionStatus.disconnected)};
      await settle();
      expect([for (final r in workflows.runs) (r.$1, r.$2)], [('w1', true), ('w1', true)]);
      expect(workflows.runs.first.$3!.steps.single.command, 'echo host_connected h1');
      expect(workflows.runs.last.$3!.steps.single.command, 'echo session_closed h1');
      // Anything else fires through the bus: here, a failed scheduled task with no trigger for it.
      WorkflowEvents.fire(const WorkflowEventData(WorkflowEvent.scheduledTaskFailed));
      await settle();
      expect(workflows.runs, hasLength(2));
    });
  });
}
