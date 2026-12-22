// A serial port of this computer (6.0) in the app's own sessions: opening one
// sends the device nothing, whatever its host carries; unplugging the adapter
// ends the session and says so; a console saved nowhere opens again
// (Reconnect) and beside itself (Duplicate); and why a port did not open is
// said in its own words, with its code.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/features/serial/serial_fields.dart' show serialTransportProvider;
import 'package:zestssh/features/serial/serial_texts.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';

import '../sharing/share_fakes.dart' show until;

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late ProviderContainer container;
  late AppDatabase db;
  late LoopbackSerialTransport transport;
  const line = SerialPortConfig(portName: 'COM3', baudRate: 115200, dataBits: 7, parity: SerialParity.even);
  final at = DateTime(2026, 12, 21);

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    transport = LoopbackSerialTransport(onOpenHandler: (written, emit) {});
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
      serialTransportProvider.overrideWithValue(transport),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(workTabsProvider);
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 40));
    container.dispose();
    await db.close();
  });

  Map<String, SessionState> sessions() => container.read(activeSessionsProvider);
  ActiveSessionsNotifier notifier() => container.read(activeSessionsProvider.notifier);

  /// A saved host as [envVars] and [localProgram] leave it.
  Future<Connection> saved({String envVars = '', String? localProgram, String? note}) async {
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'ser1',
          label: 'switch-console',
          host: 'COM3',
          port: const Value(115200),
          protocol: const Value('local_serial'),
          envVars: Value(envVars),
          localProgram: Value(localProgram),
          note: Value(note),
          createdAt: at,
          updatedAt: at,
        ));
    return (await db.connectionsDao.getById('ser1'))!;
  }

  /// A console opened from the sheet: in no database.
  Connection unsaved() => Connection(
        id: '${kUnsavedSerialPrefix}1',
        label: 'COM3',
        host: 'COM3',
        port: 115200,
        colorIndex: 0,
        protocol: 'local_serial',
        zlibCompression: false,
        forwardAgent: false,
        compatibilityMode: false,
        keepAliveSeconds: 0,
        envVars: '',
        localProgram: line.encode(),
        sortOrder: 0,
        sizeTier: 1,
        pinned: false,
        monitored: false,
        createdAt: at,
        updatedAt: at,
      );

  Future<String> open(Connection connection) async {
    final id = notifier().startSession(connection, space: const TreeSpace());
    await until(() => sessions()[id]?.status == SessionStatus.connected, what: 'the console');
    return id;
  }

  test('opening a port sends the device nothing, whatever the host carries, and then what is typed and no more',
      () async {
    // As 6.0.0 left one: the line's settings as its variables. And one with a
    // variable of its own.
    for (final envVars in [line.encode(), '{"LANG":"C.UTF-8"}']) {
      final id = await open(await saved(envVars: envVars));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(transport.lastHandle!.written, isEmpty, reason: 'a console at a boot prompt takes it as typed');
      sessions()[id]!.session!.shell.write(Uint8List.fromList(utf8.encode('show ver\r')));
      expect(utf8.decode(transport.lastHandle!.written), 'show ver\r');
      await notifier().endSession(id);
      await db.delete(db.connections).go();
    }
  });

  test('a port 6.0.0 saved opens with the line it was saved with', () async {
    await open(await saved(note: 'Serial: 115200 7E1 (${line.encode()})'));
    expect(transport.lastOpenedConfig, line);
  });

  test('what the device sends the moment its port opens is in the terminal', () async {
    transport = LoopbackSerialTransport(onOpenHandler: (written, emit) {});
    final shell = SerialShellService(config: line, transport: transport);
    await shell.connect();
    (transport.lastHandle!).receive(Uint8List.fromList(utf8.encode('U-Boot 2026.01\r\n')));
    final got = <int>[];
    await Future<void>.delayed(const Duration(milliseconds: 10));
    shell.stdout.listen(got.addAll);
    await until(() => got.isNotEmpty, what: 'the first line');
    expect(utf8.decode(got), 'U-Boot 2026.01\r\n');
    await shell.disconnect();
  });

  test('the newest megabyte of what a device sends before anybody listens is kept, and none that comes later unheard',
      () async {
    final shell = SerialShellService(config: line, transport: transport);
    await shell.connect();
    final device = transport.lastHandle!;
    for (var i = 0; i < 40; i++) {
      device.receive(Uint8List(65536)..fillRange(0, 65536, i));
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final got = <int>[];
    final first = shell.stdout.listen(got.addAll);
    await until(() => got.isNotEmpty, what: 'the first of it');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect((got.length, got.first, got.last), (1 << 20, 24, 39));

    await first.cancel();
    device.receive(Uint8List.fromList(utf8.encode('unheard')));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    got.clear();
    shell.stdout.listen(got.addAll);
    device.receive(Uint8List.fromList(utf8.encode('heard')));
    await until(() => got.isNotEmpty, what: 'what comes now');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(utf8.decode(got), 'heard');
    await shell.disconnect();
  });

  test('a write that was dropped is said, once for a paste of many, and the session stays', () async {
    final id = await open(unsaved());
    transport.lastHandle!.full = true;
    for (var i = 0; i < 5; i++) {
      sessions()[id]!.session!.shell.write(Uint8List.fromList(utf8.encode('interface $i')));
    }
    String log() => sessions()[id]!.connectionLog.join(' ');
    await until(() => log().contains('Dropped what was sent'), what: 'the word');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect('Dropped what was sent'.allMatches(log()).length, 1);
    expect(log(), isNot(contains('takes nothing')));
    expect(transport.lastHandle!.written, isEmpty);
    expect(sessions()[id]!.status, SessionStatus.connected);
  });

  test('unplugged: the session ends, says that it was, and by which code it can be told', () async {
    final id = await open(unsaved());
    final handle = transport.lastHandle!;
    transport.refuseWith = const SerialPortException('not_found', 'There is no such port.');
    handle.unplug();
    await until(() => sessions()[id]!.status != SessionStatus.connected, what: 'the end');
    await until(() => sessions()[id]!.connectionLog.join('\n').contains('unplugged'), what: 'why, in its log');
  });

  test('a device that takes nothing is said, and the session stays', () async {
    final id = await open(unsaved());
    transport.lastHandle!.sayStalled(true);
    await until(() => sessions()[id]!.connectionLog.join('\n').contains('The device takes nothing'), what: 'the word');
    expect(sessions()[id]!.status, SessionStatus.connected);
    transport.lastHandle!.sayStalled(false);
    await until(() => sessions()[id]!.connectionLog.join('\n').contains('takes what is sent again'), what: 'the end of it');
    expect(sessions()[id]!.status, SessionStatus.connected);
  });

  test('a console saved nowhere: Reconnect opens its port again and Duplicate another, each with its line', () async {
    final id = await open(unsaved());
    final again = await notifier().openAgain(id);
    expect(again, isNotNull);
    await until(() => sessions()[again]?.status == SessionStatus.connected, what: 'it again');
    expect(transport.opens, 2);
    expect(transport.lastOpenedConfig, line);

    final beside = await notifier().openLike(again!);
    expect(beside, isNotNull);
    await until(() => sessions()[beside]?.status == SessionStatus.connected, what: 'another');
    expect(transport.opens, 3);

    final host = await notifier().openHostAgain(unsaved().id);
    expect(host, isNotNull);
    await until(() => sessions()[host]?.status == SessionStatus.connected, what: 'the host again');
    expect(transport.lastOpenedConfig, line);
  });

  test('a port that does not open says why in its own words, with its code, and never as a sign-in', () async {
    for (final (code, said, zs) in [
      ('not_found', 'COM3 was not found', 'ZS-1033'),
      ('busy', 'COM3 is in use by another program', 'ZS-1034'),
      ('permission_denied', 'This account may not open COM3', 'ZS-1035'),
      ('bad_settings', 'COM3 does not take these settings', 'ZS-1036'),
      ('io_error', 'COM3 could not be opened: the driver said no', 'ZS-1036'),
    ]) {
      transport.refuseWith = SerialPortException(code, 'the driver said no');
      final id = notifier().startSession(unsaved(), allowDuplicate: true, space: const TreeSpace());
      await until(() => sessions()[id]?.status == SessionStatus.error, what: '$code said');
      final message = sessions()[id]!.errorMessage ?? '';
      expect(message, contains(said));
      expect(message, contains(zs));
      expect(message.toLowerCase(), isNot(contains('authentication')));
    }
  });
}
