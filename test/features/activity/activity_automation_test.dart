import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/models/automation_api_key.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/automation_provider.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/services/automation_service.dart';

/// Automation in the one activity log (5.0, step 5.7): a link's or another app's request by its key's
/// label and under that key, a scheduled task's by the task's name with nobody there, a workflow by its
/// name (not as a host) with each step's host and command, and a request refused before it ran. Names,
/// keys and addresses are made up.

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Commands succeed, printing what nobody keeps.
class _Automation implements AutomationService {
  @override
  Future<AutomationResult> executeCommand({
    required String connectionId,
    required String command,
    Duration timeout = const Duration(seconds: 30),
    bool unattended = false,
  }) async =>
      const AutomationResult(success: true, output: 'load average: 0.42', error: '', exitCode: 0, elapsed: Duration.zero);

  @override
  Future<String?> resolveConnectionId(String identifier) async => const {'web-01', 'h1'}.contains(identifier) ? 'h1' : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const phoneKey = 'zk_made-up-key-for-this-test-only';
  const taskerKey = 'zk_another-made-up-key-held-to-one-host';
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() async {
    final at = DateTime(2026, 11, 24);
    FlutterSecureStorage.setMockInitialValues({
      'automation_api_keys': AutomationApiKey.encodeList([
        AutomationApiKey.fromSecret(id: 'k-1', label: 'phone', secret: phoneKey, createdAt: at),
        AutomationApiKey.fromSecret(id: 'k-2', label: 'tasker', secret: taskerKey, createdAt: at, scopeConnectionId: 'h1'),
      ]),
    });
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      automationServiceProvider.overrideWithValue(_Automation()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(automationProvider.notifier).setEnabled(true);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(id: 'h1', label: 'web-01', host: '10.50.0.11', createdAt: at, updatedAt: at));
    for (final (id, name, enabled) in [('wf-off', 'Nightly', false), ('wf-on', 'Daily', true)]) {
      await container.read(workflowsProvider.notifier).addWorkflow(Workflow(
            id: id,
            name: name,
            enabled: enabled,
            createdAt: at,
            steps: const [WorkflowStep(id: 's1', type: WorkflowStepType.execute, connectionId: 'h1', command: 'uptime')],
          ));
    }
    await db.scheduledTasksDao.upsert(ScheduledTasksCompanion.insert(
      id: 'task-1',
      name: 'Nightly backup',
      action: 'workflow',
      connectionId: '',
      scheduleType: 'daily',
      intervalMinutes: const Value(1440),
      apiKeyId: 'k-1',
      createdAt: at,
    ).copyWith(workflowId: const Value('wf-off')));
    await db.scheduledTasksDao.upsert(ScheduledTasksCompanion.insert(
      id: 'task-2',
      name: 'Daily check',
      action: 'workflow',
      connectionId: '',
      scheduleType: 'daily',
      intervalMinutes: const Value(1440),
      apiKeyId: 'k-1',
      createdAt: at,
    ).copyWith(workflowId: const Value('wf-on')));
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<Set<(String, String?, String?, String, String?, String?, String)>> entries() async {
    await Future<void>.delayed(const Duration(milliseconds: 80));
    return {
      for (final e in await db.activityLogDao.getAll())
        (e.actor, e.actorName, e.hostName, e.action, e.detail, e.approval, e.outcome),
    };
  }

  Future<void> handle(Map<String, dynamic> data) => container.read(automationProvider.notifier).handleAutomation(data);

  test("a link's command: the person, by the key's label, under the key; the host by its name; not what it printed",
      () async {
    await handle({'action': 'execute', 'connection_id': 'h1', 'command': 'uptime', 'key': phoneKey});
    expect(await entries(), {('person', 'phone', 'web-01', 'execute', 'uptime', 'key', 'ok')});
  });

  test("a connection's check: no command of its own is noted", () async {
    await handle({'action': 'connect', 'connection_id': 'h1', 'key': phoneKey});
    expect(await entries(), {('person', 'phone', 'web-01', 'connect', null, 'key', 'ok')});
  });

  test('a workflow from a link: by its name, not as a host; each step with its host and command', () async {
    await handle({'action': 'workflow', 'workflow_name': 'Daily', 'key': phoneKey});
    expect(await entries(), {
      ('person', 'phone', null, 'workflow', 'Daily', 'key', 'ok'),
      ('person', 'Daily', 'web-01', 'step', 'uptime', 'key', 'ok'),
    });
    expect([for (final e in await db.activityLogDao.getAll()) if (e.action == 'workflow') e.hostId], [null],
        reason: 'its name is not a host');
  });

  test("a scheduled task's run: the schedule, by the task's name, with nobody there", () async {
    await handle({'action': 'workflow', 'workflow_id': 'wf-off', 'api_key_id': 'k-1', 'scheduled_task_id': 'task-1'});
    await handle({'action': 'workflow', 'workflow_id': 'wf-on', 'api_key_id': 'k-1', 'scheduled_task_id': 'task-2'});
    expect(await entries(), {
      ('schedule', 'Nightly backup', null, 'workflow', 'Nightly', 'unattended', 'failed'),
      ('schedule', 'Nightly backup', null, 'task', null, 'unattended', 'failed'),
      ('schedule', 'Daily check', null, 'workflow', 'Daily', 'unattended', 'ok'),
      ('schedule', 'Daily', 'web-01', 'step', 'uptime', 'unattended', 'ok'),
      ('schedule', 'Daily check', null, 'task', null, 'unattended', 'ok'),
    });
  });

  test('refused before it ran: a key not known approved nothing; a key held to one host, used on another', () async {
    await handle({'action': 'execute', 'connection_id': 'h1', 'command': 'uptime', 'key': 'zk_not-a-key-of-this-device'});
    await handle({'action': 'execute', 'connection_id': 'db-01', 'command': 'uptime', 'key': taskerKey});
    expect(await entries(), {
      ('person', null, null, 'execute', null, 'none', 'refused'),
      ('person', 'tasker', null, 'execute', null, 'key', 'refused'),
    });
  });
}
