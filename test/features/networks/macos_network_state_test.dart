import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/engine/network_detector.dart';
import 'package:zestssh/features/networks/engine/network_state.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';

class _Repo implements NetworkRepository {
  _Repo(this._networks);
  final List<Network> _networks;

  @override
  Future<List<Network>> list() async => _networks;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const connMethods = MethodChannel('dev.fluttercommunity.plus/connectivity');
  const connEvents =
      EventChannel('dev.fluttercommunity.plus/connectivity_status');
  const nativeMethods = MethodChannel('zestssh/network_state');
  const nativeEvents = EventChannel('zestssh/network_state/events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<String> connectivityNow;
  late Map<String, Object?>? nativeSnapshotNow;
  MockStreamHandlerEventSink? connSink;
  MockStreamHandlerEventSink? nativeSink;

  setUp(() {
    debugUseNativeNetworkState = true;
    connectivityNow = ['wifi'];
    nativeSnapshotNow = {
      'addresses': ['192.168.1.50'],
      'vpnUp': false,
    };
    connSink = null;
    nativeSink = null;

    messenger.setMockMethodCallHandler(
      connMethods,
      (call) async => call.method == 'check' ? connectivityNow : null,
    );
    messenger.setMockStreamHandler(
      connEvents,
      MockStreamHandler.inline(
        onListen: (arguments, events) => connSink = events,
      ),
    );
    messenger.setMockMethodCallHandler(
      nativeMethods,
      (call) async => call.method == 'snapshot' ? nativeSnapshotNow : null,
    );
    messenger.setMockStreamHandler(
      nativeEvents,
      MockStreamHandler.inline(
        onListen: (arguments, events) => nativeSink = events,
      ),
    );
  });

  tearDown(() {
    debugUseNativeNetworkState = null;
    messenger.setMockMethodCallHandler(connMethods, null);
    messenger.setMockStreamHandler(connEvents, null);
    messenger.setMockMethodCallHandler(nativeMethods, null);
    messenger.setMockStreamHandler(nativeEvents, null);
  });

  Future<void> until(bool Function() check) async {
    for (var i = 0; i < 400 && !check(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Network net(
    String id,
    List<NetworkTrigger> triggers, {
    bool matchAll = false,
  }) =>
      Network(
        id: id,
        name: id,
        color: GroupColor.blue,
        icon: LucideIcons.globe,
        triggers: triggers,
        matchAll: matchAll,
        isFallback: false,
      );

  test(
      'native snapshot detects split-tunnel GlobalProtect VPN + subnet when connectivity_plus only reports wifi',
      () async {
    nativeSnapshotNow = {
      'addresses': ['192.168.1.50', '10.90.0.12'],
      'vpnUp': true,
    };

    final state = await readCurrentNetworkState();
    expect(state.connectivityKind, ConnectivityKind.wifi);
    expect(state.vpnUp, isTrue);
    expect(state.localAddresses, ['192.168.1.50', '10.90.0.12']);

    final detector = NetworkDetector(_Repo([
      net(
        'corp-vpn',
        const [
          ConnectivityTrigger(ConnectivityKind.vpn),
          SubnetTrigger('10.90.0.0/16'),
        ],
        matchAll: true,
      ),
      net('home', const [SubnetTrigger('192.168.1.0/24')]),
      Network.systemDefault(),
    ]));

    expect((await detector.detect()).id, 'corp-vpn');

    // GlobalProtect disconnects: native channel excludes the stale utun IP
    // and reports vpnUp: false, so detection falls back to Home.
    nativeSnapshotNow = {
      'addresses': ['192.168.1.50'],
      'vpnUp': false,
    };
    expect((await detector.detect()).id, 'home');
  });

  test(
      'native SCDynamicStore change event re-detects VPN connect/disconnect even when connectivity_plus stays on wifi',
      () async {
    final detector = NetworkDetector(_Repo([
      net(
        'corp-vpn',
        const [
          ConnectivityTrigger(ConnectivityKind.vpn),
          SubnetTrigger('10.90.0.0/16'),
        ],
        matchAll: true,
      ),
      net('home', const [SubnetTrigger('192.168.1.0/24')]),
      Network.systemDefault(),
    ]));

    final seen = <String>[];
    final sub = detector.watchMatch().listen((m) => seen.add(m.network.id));
    addTearDown(() => unawaited(sub.cancel()));

    await until(() => seen.isNotEmpty && connSink != null && nativeSink != null);
    expect(seen.last, 'home');

    // GlobalProtect connects over Wi-Fi; connectivity_plus emits nothing,
    // only SCDynamicStore fires on zestssh/network_state/events.
    nativeSnapshotNow = {
      'addresses': ['192.168.1.50', '10.90.0.12'],
      'vpnUp': true,
    };
    nativeSink!.success(true);
    await until(() => seen.contains('corp-vpn'));
    expect(seen.last, 'corp-vpn');

    // GlobalProtect disconnects; SCDynamicStore fires again.
    nativeSnapshotNow = {
      'addresses': ['192.168.1.50'],
      'vpnUp': false,
    };
    nativeSink!.success(true);
    await until(() => seen.length >= 3 && seen.last == 'home');
    expect(seen.last, 'home');
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('falls back cleanly when native network_state channel is missing',
      () async {
    messenger.setMockMethodCallHandler(nativeMethods, null);
    final state = await readCurrentNetworkState();
    expect(state.connectivityKind, ConnectivityKind.wifi);
    expect(state.vpnUp, isFalse);
  });

  test('macOS Runner registers NetworkStateChannel in Swift and Xcode project',
      () {
    final swift = File('macos/Runner/NetworkStateChannel.swift');
    expect(swift.existsSync(), isTrue);
    final swiftText = swift.readAsStringSync();
    expect(swiftText, contains('zestssh/network_state'));
    expect(swiftText, contains('zestssh/network_state/events'));
    expect(swiftText, contains('SCDynamicStoreCopyKeyList'));

    final mainWindow =
        File('macos/Runner/MainFlutterWindow.swift').readAsStringSync();
    expect(mainWindow, contains('NetworkStateChannel('));

    final pbx = File('macos/Runner.xcodeproj/project.pbxproj')
        .readAsStringSync();
    expect(pbx, contains('NetworkStateChannel.swift in Sources'));
    expect(pbx, contains('path = NetworkStateChannel.swift;'));
  });
}
