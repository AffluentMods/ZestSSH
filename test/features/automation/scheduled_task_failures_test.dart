import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/models/automation_api_key.dart';
import 'package:zestssh/models/scheduled_task.dart';
import 'package:zestssh/providers/automation_provider.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/scheduled_task_providers.dart';
import 'package:zestssh/services/task_scheduler_service.dart';

/// A scheduled task that could not be enqueued, or whose API key is gone: the
/// one asking is told (it throws), no new task is left in the list, and a
/// task being turned on stays off.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.affluentlabs.zestssh/scheduler');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late AppDatabase tree;
  late ProviderContainer container;

  /// The methods Android's scheduler was asked for, and those it refuses.
  late List<String> asked;
  late Set<String> refused;

  setUp(() async {
    asked = [];
    refused = {};
    TaskSchedulerService.debugAvailable = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      if (refused.contains(call.method)) throw PlatformException(code: 'SCHEDULER', message: 'not enqueued');
      return null;
    });
    FlutterSecureStorage.setMockInitialValues({
      'automation_api_keys': AutomationApiKey.encodeList([
        AutomationApiKey.fromSecret(id: 'k-1', label: 'schedule', secret: 'zk_made-up-key-for-this-test', createdAt: DateTime(2026)),
      ]),
    });
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    // The keys are read from the keychain.
    container.read(automationKeysProvider);
    await pumpEventQueue();
  });

  tearDown(() async {
    TaskSchedulerService.debugAvailable = null;
    messenger.setMockMethodCallHandler(channel, null);
    container.dispose();
    await tree.close();
  });

  Future<void> create({String key = 'k-1'}) => container.read(scheduledTasksProvider.notifier).createTask(
        name: 'Check disk space',
        action: ScheduledTaskAction.execute,
        connectionId: 'web-1',
        command: 'df -h /',
        scheduleType: ScheduleType.interval,
        intervalMinutes: 30,
        apiKeyId: key,
      );

  Future<void> addOff(String id, {String key = 'k-1'}) => tree.scheduledTasksDao.upsert(ScheduledTasksCompanion(
        id: Value(id),
        name: const Value('Check disk space'),
        action: const Value('execute'),
        connectionId: const Value('web-1'),
        command: const Value('df -h /'),
        scheduleType: const Value('interval'),
        intervalMinutes: const Value(30),
        enabled: const Value(false),
        apiKeyId: Value(key),
        createdAt: Value(DateTime(2026)),
      ));

  Future<void> turn(String id, bool on) => container.read(scheduledTasksProvider.notifier).setEnabled(id, on);
  Future<bool> isOn(String id) async => (await tree.scheduledTasksDao.getById(id))!.enabled;

  test('a task made is stored, on, and enqueued', () async {
    await create();
    expect((await tree.scheduledTasksDao.getAll()).single.enabled, isTrue);
    expect(asked, ['scheduleTask']);
  });

  test('a task the scheduler refuses throws, and no row of it is left', () async {
    refused = {'scheduleTask'};
    await expectLater(create(), throwsA(isA<PlatformException>()));
    expect(await tree.scheduledTasksDao.getAll(), isEmpty);
  });

  test('a new task whose key is gone throws, and nothing is stored', () async {
    await expectLater(create(key: 'k-gone'), throwsA(isA<ScheduledTaskKeyMissing>()));
    expect(await tree.scheduledTasksDao.getAll(), isEmpty);
    expect(asked, isEmpty);
  });

  test('turning on a task whose key is gone throws, and it stays off', () async {
    await addOff('t', key: 'k-gone');
    await expectLater(turn('t', true), throwsA(isA<ScheduledTaskKeyMissing>()));
    expect(await isOn('t'), isFalse);
  });

  test('turning on a task the scheduler refuses throws, and it stays off', () async {
    await addOff('t');
    refused = {'scheduleTask'};
    await expectLater(turn('t', true), throwsA(isA<PlatformException>()));
    expect(await isOn('t'), isFalse);
    refused = {};
    await turn('t', true);
    expect(await isOn('t'), isTrue);
  });

  test('a task turned off is off even where its job could not be cancelled', () async {
    await addOff('t');
    await turn('t', true);
    refused = {'cancelTask'};
    await turn('t', false);
    expect(await isOn('t'), isFalse);
  });

  test('a delete the scheduler refuses throws', () async {
    await addOff('t');
    refused = {'cancelTask'};
    await expectLater(
        container.read(scheduledTasksProvider.notifier).deleteTask('t'), throwsA(isA<PlatformException>()));
    expect(await tree.scheduledTasksDao.getById('t'), isNotNull);
  });
}
