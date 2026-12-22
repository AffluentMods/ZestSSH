import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/crt_script_host.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/features/serial/serial_connect_sheet.dart';
import 'package:zestssh/features/serial/serial_texts.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

import '../scripting/script_test_support.dart';

void main() {
  test('SerialPortConfig validates UART settings and round-trips JSON', () {
    const cfg = SerialPortConfig(
      portName: 'COM4',
      baudRate: 115200,
      dataBits: 8,
      parity: SerialParity.even,
      stopBits: SerialStopBits.one,
      flowControl: SerialFlowControl.rtsCts,
    );
    expect(cfg.validate(), isNull);
    expect(cfg.shortSummary, '115200 8E1');
    expect(SerialPortConfig.tryDecode(cfg.encode()), cfg);

    expect(const SerialPortConfig(portName: '').validate(), isNotNull);
    expect(const SerialPortConfig(portName: 'COM1', baudRate: 10).validate(), isNotNull);
    expect(const SerialPortConfig(portName: 'COM1', dataBits: 9).validate(), isNotNull);
    // A UART has 1.5 stop bits with 5 data bits only, and 2 with the others.
    SerialConfigProblem? stop(int data, SerialStopBits bits) =>
        SerialPortConfig(portName: 'COM1', dataBits: data, stopBits: bits).problem;
    expect(stop(8, SerialStopBits.onePointFive), SerialConfigProblem.stopBits);
    expect(stop(5, SerialStopBits.two), SerialConfigProblem.stopBits);
    expect(stop(5, SerialStopBits.onePointFive), isNull);
    expect(stop(7, SerialStopBits.two), isNull);
  });

  test("a host's port: its address and speed count, and what 6.0.0 wrote in its variables or note is read", () {
    const line = SerialPortConfig(portName: 'COM3', baudRate: 115200, dataBits: 7, parity: SerialParity.even);
    expect(SerialPortConfig.ofHost(host: 'COM3', port: 115200, localProgram: line.encode()), line);
    // Edited: another port, another speed.
    final edited = SerialPortConfig.ofHost(host: 'COM5', port: 9600, localProgram: line.encode());
    expect((edited.portName, edited.baudRate, edited.dataBits), ('COM5', 9600, 7));
    // A console of 6.0.0, and an import of it with more in the note.
    expect(SerialPortConfig.ofHost(host: 'COM3', port: 115200, envVars: line.encode()), line);
    final note = 'Rack 4\nSerial: ${line.shortSummary} (${line.encode()})';
    expect(SerialPortConfig.ofHost(host: 'COM3', port: 22, note: note), line);
    expect(SerialPortConfig.noteWithoutConfig(note), 'Rack 4');
    expect(SerialPortConfig.noteWithoutConfig('Rack 4 (left)'), 'Rack 4 (left)');
    // Nothing that reads: the plain line, never a failure.
    expect(SerialPortConfig.ofHost(host: '/dev/ttyUSB0', port: 22, localProgram: '{"portName":3}'),
        const SerialPortConfig(portName: '/dev/ttyUSB0'));
  });

  test('platform status gracefully degrades on Mac App Store sandbox and guides Linux dialout', () {
    final mas = detectSerialPlatformStatus(
      isWindowsOverride: false,
      isMacOsOverride: true,
      isLinuxOverride: false,
      envOverride: {'APP_SANDBOX_CONTAINER_ID': 'com.affluentlabs.zestssh'},
    );
    expect(mas.supported, isFalse);
    expect(mas.isMacAppStoreSandbox, isTrue);
    expect(mas.reason, contains('Mac App Store'));

    final macDirect = detectSerialPlatformStatus(
      isWindowsOverride: false,
      isMacOsOverride: true,
      isLinuxOverride: false,
      envOverride: const {},
    );
    expect(macDirect.supported, isTrue);

    final linux = detectSerialPlatformStatus(
      isWindowsOverride: false,
      isMacOsOverride: false,
      isLinuxOverride: true,
    );
    expect(linux.supported, isTrue);
    expect(linux.linuxPermissionHint, contains('dialout'));
  });

  test('SerialShellService streams loopback data and runs SecureCRT crt.* scripts over serial', () async {
    final transport = LoopbackSerialTransport(
      onOpenHandler: (written, emit) {
        final text = utf8.decode(written);
        if (text.contains('show ver')) {
          emit(Uint8List.fromList(utf8.encode('Console-Switch OS 4.2\r\nSwitch# ')));
        } else {
          emit(Uint8List.fromList(utf8.encode('\r\nSwitch# ')));
        }
      },
    );
    const cfg = SerialPortConfig(portName: 'COM3', baudRate: 9600);
    final serialShell = SerialShellService(config: cfg, transport: transport);
    await serialShell.connect();
    expect(serialShell.isConnected, isTrue);
    expect(serialShell.isEncryptedSsh, isFalse);
    expect(transport.lastOpenedConfig, cfg);

    const serialHostInfo = ScriptHostInfo(
      id: 'ser1',
      name: 'Switch Console',
      address: 'COM3',
      port: 9600,
      protocol: 'serial',
    );
    final host = CrtScriptHost(
      hosts: TestHosts([serialHostInfo]),
      connector: TestConnector((_) async => serialShell),
      attachedShell: serialShell,
      attachedHost: serialHostInfo,
      onAttachedSend: (bytes) {
        serialShell.write(bytes);
        return true;
      },
    );

    final runner = ScriptRunner();
    final res = await runner
        .start(
          '''
crt.Screen.Synchronous = true;
crt.Screen.Send("\\r");
const p1 = crt.Screen.WaitForString("Switch#", 5);
crt.Screen.Send("show ver\\r");
const out = crt.Screen.ReadString("Switch#", 5);
[p1, out.includes("Console-Switch OS 4.2")];
''',
          host,
          extraPrelude: crtApiLayer(),
          extraCalls: kCrtCompatCallsByName,
          allowExtraLanguages: true,
        )
        .done;

    expect(res.status, ScriptRunStatus.ok, reason: '${res.error}');
    expect(res.value, [true, true]);

    await serialShell.disconnect();
    expect(serialShell.isConnected, isFalse);
  });

  testWidgets('SerialConnectSheet renders port picker and degrades cleanly in MAS sandbox', (tester) async {
    SerialPortConfig? submitted;
    final transport = LoopbackSerialTransport(
      ports: const [SerialPortInfo(portName: 'COM3', description: 'USB UART')],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SerialConnectSheet(
            transport: transport,
            onConnect: (cfg) => submitted = cfg,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Local serial console'), findsOneWidget);
    expect(find.text('COM3'), findsWidgets);

    await tester.tap(find.text('Open serial console'));
    await tester.pumpAndSettle();
    expect(submitted?.portName, 'COM3');
    expect(submitted?.baudRate, 9600);

    // Now test MAS sandbox graceful notice
    final masTransport = LoopbackSerialTransport(
      status: const SerialPlatformStatus(
        supported: false,
        isMacAppStoreSandbox: true,
        reason: 'Unavailable in Mac App Store sandbox.',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SerialConnectSheet(
            transport: masTransport,
            onConnect: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Mac App Store version cannot open serial ports'), findsOneWidget);
    expect(find.text('Open serial console'), findsNothing);
  });

  test('natural COM port sorting and NativeSerialTransport structured error mapping', () async {
    final ports = ['COM10', 'COM2', 'COM1', 'COM11']..sort(compareSerialPortNames);
    expect(ports, ['COM1', 'COM2', 'COM10', 'COM11']);

    final native = NativeSerialTransport();
    await expectLater(
      () => native.open(const SerialPortConfig(portName: 'COM255', baudRate: 9600)),
      throwsA(isA<SerialPortException>().having((e) => e.code, 'code', anyOf('not_found', 'io_error', 'unsupported'))),
    );
  });

  testWidgets('openLocalSerialSession starts a local_serial session preserving full UART config', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    Connection? startedConn;
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith((ref) => _RecordingSerialSessions(ref, (c) => startedConn = c)),
    ]);
    addTearDown(container.dispose);

    const cfg = SerialPortConfig(
      portName: 'COM7',
      baudRate: 115200,
      dataBits: 7,
      parity: SerialParity.even,
      stopBits: SerialStopBits.two,
      flowControl: SerialFlowControl.rtsCts,
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: ElevatedButton(
                onPressed: () => openLocalSerialSession(context, ref, cfg),
                child: const Text('Launch serial'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Launch serial'));
    await tester.pumpAndSettle();

    expect(startedConn, isNotNull);
    expect(startedConn!.protocol, 'local_serial');
    expect(startedConn!.host, 'COM7');
    expect(startedConn!.port, 115200);
    expect(startedConn!.envVars, '', reason: 'variables are typed into a shell: a serial line has none');
    expect(serialConfigOf(startedConn!), cfg);
    expect(unsavedSerialConfig(startedConn), cfg);
    expect(container.read(sidebarSectionProvider), SidebarSection.sessions);
    expect(container.read(workTabsProvider).tabs, isNotEmpty);
  });
}

class _RecordingSerialSessions extends ActiveSessionsNotifier {
  _RecordingSerialSessions(super.ref, this.onStart);
  final void Function(Connection conn) onStart;

  @override
  String startSession(
    Connection connection, {
    bool allowDuplicate = false,
    String? usernameOverride,
    String? asAccount,
    Space? space,
    String? initialCommand,
    bool unattended = false,
  }) {
    onStart(connection);
    return 'serial-test-1';
  }
}
