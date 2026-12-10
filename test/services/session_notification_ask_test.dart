// The notification permission, asked for as the first session connects
// (5.5). On Android 13 and later an app posts no notification until its
// person allows it, so the "active SSH session" notification of the
// service that keeps sessions running stayed out of sight: only the
// Notifications screen asked. Now the system's question comes once, as the
// first session connects; a no is kept and not asked again; the session
// connects whatever the answer and does not wait for it. Nothing is asked
// on Android 12 and earlier, on iOS, on a computer, or where notifications
// are allowed already.
//
// The host is played by the test, and so are the system's notification
// plugin and the app's own channel to Android (which says its version).

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/foreground_service.dart';
import 'package:zestssh/services/notification_service.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../features/sharing/share_fakes.dart' show until;
import '../helpers/fake_notifications_plugin.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A host the test plays: it connects at once and says nothing.
class _Host extends ShellService {
  final _state = StreamController<bool>.broadcast();
  bool _connected = false;

  @override
  Future<void> connect() async {
    _connected = true;
    _state.add(true);
  }

  @override
  Future<void> disconnect() async {
    if (!_connected) return;
    _connected = false;
    _state.add(false);
  }

  @override
  Stream<Uint8List> get stdout => const Stream.empty();

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  void write(Uint8List data) {}

  @override
  void resize(int width, int height) {}

  @override
  bool get isConnected => _connected;

  @override
  Stream<bool> get connectionState => _state.stream;

  @override
  bool get exitedCleanly => false;

  @override
  bool get isEncryptedSsh => true;
}

const _askedKey = 'session_notification_asked';
const _plugin = MethodChannel('dexterous.com/flutter/local_notifications');
const _foreground = MethodChannel('com.affluentlabs.zestssh/foreground');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late SharedPreferences prefs;
  final containers = <ProviderContainer>[];

  /// What the system was asked, by method name.
  final asked = <String>[];

  /// What the service that keeps sessions running was asked.
  final service = <String>[];

  /// Android's version, whether notifications are allowed, and what the
  /// person answers (null: the question stays open).
  int? sdk;
  var allowed = false;
  bool? answer;
  Completer<bool>? open;

  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// The app as it starts: its sessions, over the same settings store.
  ProviderContainer appStart() {
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(workTabsProvider);
    container.read(activeSessionsProvider.notifier).debugShellFor = (_) => _Host();
    containers.add(container);
    return container;
  }

  /// The device: [os], Android's version where it is one, and the system's
  /// notification plugin of that system.
  void device(String os, {int? version, FlutterLocalNotificationsPlatform? plugin}) {
    sdk = version;
    NotificationService.debugOs = os;
    NotificationService.debugPlugin = FakeNotificationsPlugin()..platform = plugin;
  }

  Future<String> connect(ProviderContainer container) async {
    final connection = (await db.connectionsDao.getById('h1'))!;
    await Future<void>.delayed(const Duration(milliseconds: 3));
    final id = container.read(activeSessionsProvider.notifier).startSession(connection);
    await until(() => container.read(activeSessionsProvider)[id]?.status == SessionStatus.connected,
        what: 'the session to connect');
    return id;
  }

  /// Time for a question that would be asked to be asked.
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));

  int questions() =>
      asked.where((m) => m == 'requestNotificationsPermission' || m == 'requestPermissions').length;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    asked.clear();
    service.clear();
    sdk = null;
    allowed = false;
    answer = false;
    open = null;
    messenger.setMockMethodCallHandler(_plugin, (call) async {
      asked.add(call.method);
      switch (call.method) {
        case 'areNotificationsEnabled':
          return allowed;
        case 'requestNotificationsPermission':
          final said = answer ?? await (open = Completer<bool>()).future;
          allowed = said;
          return said;
        case 'requestPermissions':
          return false;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_foreground, (call) async => call.method == 'sdkInt' ? sdk : null);
    ForegroundService.debugCalls = (method, _) => service.add(method);
    final at = DateTime(2026, 12, 9);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'web-01',
          host: '127.0.0.1',
          port: const Value(22),
          protocol: const Value('ssh'),
          createdAt: at,
          updatedAt: at,
        ));
  });

  tearDown(() async {
    if (open != null && !open!.isCompleted) open!.complete(false);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    await db.close();
    messenger.setMockMethodCallHandler(_plugin, null);
    messenger.setMockMethodCallHandler(_foreground, null);
    ForegroundService.debugCalls = null;
    NotificationService.debugReset();
  });

  test('Android 13: the first session to connect asks once; a second one, and the app started again, do not',
      () async {
    device('android', version: 33, plugin: AndroidFlutterLocalNotificationsPlugin());
    final app = appStart();
    await connect(app);
    await settle();
    expect(questions(), 1, reason: 'the system asks as the first session connects');
    expect(prefs.getBool(_askedKey), isTrue, reason: 'that it was asked is kept');

    await connect(app);
    await settle();
    expect(questions(), 1, reason: 'a no is not asked about again at the next connect');

    final again = appStart();
    await connect(again);
    await settle();
    expect(questions(), 1, reason: 'nor after the app starts again');
  });

  test('Android 14 with notifications allowed already: nothing is asked, at any connect', () async {
    device('android', version: 34, plugin: AndroidFlutterLocalNotificationsPlugin());
    allowed = true;
    final app = appStart();
    await connect(app);
    await connect(app);
    await settle();
    expect(questions(), 0);
    expect(prefs.getBool(_askedKey), isNull, reason: 'nothing was asked, so nothing is kept as asked');
    expect(service, contains('startService'));
  });

  test('a no: the session is connected all the same, and its service runs', () async {
    device('android', version: 35, plugin: AndroidFlutterLocalNotificationsPlugin());
    answer = false;
    final app = appStart();
    final id = await connect(app);
    await settle();
    expect(questions(), 1);
    expect(app.read(activeSessionsProvider)[id]?.status, SessionStatus.connected);
    expect(service, contains('startService'));
    expect(service, isNot(contains('stopService')));
  });

  test('the session does not wait for the answer; a yes brings its notification up', () async {
    device('android', version: 33, plugin: AndroidFlutterLocalNotificationsPlugin());
    answer = null;
    final app = appStart();
    final id = await connect(app);
    await until(() => open != null, what: 'the question');
    expect(app.read(activeSessionsProvider)[id]?.status, SessionStatus.connected,
        reason: 'connected while the question is still open');
    final before = service.where((m) => m == 'startService').length;
    expect(before, greaterThan(0), reason: 'the service runs before any answer');

    open!.complete(true);
    await settle();
    expect(service.where((m) => m == 'startService').length, greaterThan(before),
        reason: 'the service is told again once notifications are allowed, so its notification shows');
    expect(questions(), 1);
  });

  test('Android 12 and earlier: never asked, with notifications off as well', () async {
    for (final version in [32, 31, 26]) {
      await prefs.clear();
      device('android', version: version, plugin: AndroidFlutterLocalNotificationsPlugin());
      allowed = false;
      await connect(appStart());
      await settle();
      expect(questions(), 0, reason: 'Android API $version has no such question');
      expect(prefs.getBool(_askedKey), isNull);
    }
  });

  test('an Android whose version is not known: never asked', () async {
    device('android', plugin: AndroidFlutterLocalNotificationsPlugin());
    await connect(appStart());
    await settle();
    expect(questions(), 0);
  });

  test('iOS and computers: never asked', () async {
    for (final (os, plugin) in <(String, FlutterLocalNotificationsPlatform?)>[
      ('ios', IOSFlutterLocalNotificationsPlugin()),
      ('macos', MacOSFlutterLocalNotificationsPlugin()),
      ('windows', null),
      ('linux', null),
    ]) {
      await prefs.clear();
      device(os, version: 34, plugin: plugin);
      await connect(appStart());
      await settle();
      expect(questions(), 0, reason: '$os is not asked as a session connects');
      expect(prefs.getBool(_askedKey), isNull);
    }
  });
}
