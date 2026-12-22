import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/features/serial/serial_fields.dart';
import 'package:zestssh/features/serial/serial_texts.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The host editor on a serial port of this computer (6.0): it opens as what
/// it is, with its port, speed and line, and saving keeps every one of them;
/// a console opened from the serial sheet is saved as one; and on a phone,
/// which has no serial ports, the kind is not offered.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final at = DateTime(2026, 12, 21);
  const line = SerialPortConfig(
      portName: 'COM7', baudRate: 115200, dataBits: 7, parity: SerialParity.even, stopBits: SerialStopBits.two, flowControl: SerialFlowControl.rtsCts);
  late AppDatabase db;

  setUp(() => debugHostFormOnComputer = true);
  tearDown(() => debugHostFormOnComputer = null);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, {String? id, SerialPortConfig? initial, HostEditorSection? section}) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = const Size(1300, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    if (id != null) {
      await tester.runAsync(() => db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: 'Core switch',
            host: line.portName,
            port: Value(line.baudRate),
            protocol: const Value('local_serial'),
            localProgram: Value(line.encode()),
            note: const Value('Rack 4'),
            createdAt: at,
            updatedAt: at,
          )));
    }
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      isProProvider.overrideWith((ref) => _Pro(true)),
      serialTransportProvider.overrideWithValue(LoopbackSerialTransport(
          ports: const [SerialPortInfo(portName: 'COM3'), SerialPortInfo(portName: 'COM7')])),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConnectionEditScreen(
            connectionId: id,
            initialSerial: initial,
            inDialog: true,
            initialSection: section,
            onClose: () {},
          ),
        ),
      ),
    ));
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
    await settle(tester);
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<List<Connection>> hosts(WidgetTester tester) async => (await tester.runAsync(() => db.connectionsDao.getAll()))!;

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  testWidgets('it opens as a serial port with its own fields, and saving another speed keeps the rest', (tester) async {
    await open(tester, id: 'ser');
    expect(key('host-edit-local-serial'), findsOneWidget);
    expect(tester.widget<SerialFields>(find.byType(SerialFields)).config, line);
    expect(find.text(en.connectionEditLocalSerialInfo), findsOneWidget);

    await tap(tester, key('serial-speed'));
    await tap(tester, find.descendant(of: find.byType(MenuItemButton), matching: find.text('9600')).last);
    await tap(tester, key('serial-found-COM3'));
    await tap(tester, find.text(en.connectionSaveChanges));
    final host = (await hosts(tester)).single;
    expect((host.id, host.protocol, host.host, host.port, host.envVars), ('ser', 'local_serial', 'COM3', 9600, ''));
    expect(serialConfigOf(host), line.copyWith(portName: 'COM3', baudRate: 9600));
    expect(host.note, 'Rack 4');
    await finish(tester);
  });

  testWidgets('a port that is none is not saved, and says why', (tester) async {
    await open(tester, id: 'ser');
    await tester.enterText(key('serial-port'), '');
    await settle(tester);
    await tap(tester, find.text(en.connectionSaveChanges));
    expect(find.text(en.serialProblemPort), findsWidgets);
    expect((await hosts(tester)).single.host, 'COM7');
    await finish(tester);
  });

  testWidgets('a console opened from the sheet is saved as the host it is', (tester) async {
    await open(tester, initial: line);
    expect(tester.widget<SerialFields>(find.byType(SerialFields)).config, line);
    await tap(tester, find.text(en.connectionSaveConnection).last);
    final host = (await hosts(tester)).single;
    expect((host.protocol, host.host, host.port, host.identityId), ('local_serial', 'COM7', 115200, null));
    expect(serialConfigOf(host), line);
    await finish(tester);
  });

  testWidgets('a new host can be one on a computer, and not on a phone', (tester) async {
    await open(tester);
    expect(find.text(en.connectionEditProtocolLocalSerialShort), findsOneWidget);
    await tap(tester, find.text(en.connectionEditProtocolLocalSerialShort));
    expect(key('host-edit-local-serial'), findsOneWidget);
    expect(tester.widget<SerialFields>(find.byType(SerialFields)).config.portName, 'COM3', reason: 'the first port found');
    await finish(tester);

    debugHostFormOnComputer = false;
    await open(tester);
    expect(find.text(en.connectionEditProtocolLocalSerialShort), findsNothing);
    await finish(tester);
  });

  testWidgets('its Network section says it uses none', (tester) async {
    await open(tester, id: 'ser', section: HostEditorSection.network);
    expect(key('host-edit-serial-network'), findsOneWidget);
    expect(find.text(en.connectionEditLocalSerialNetworkNote), findsOneWidget);
    expect(find.text(en.connectionWakeThrough), findsNothing);
    await finish(tester);
  });
}
