import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/networks/engine/network_state.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';

/// watchConnectivityChanges: a burst of connectivity flaps is coalesced into
/// one change once it settles (it was queued, each flap emitted a debounce
/// apart, stale states included), and an error from connectivity_plus neither
/// ends the stream nor escapes as an uncaught error.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const connMethods = MethodChannel('dev.fluttercommunity.plus/connectivity');
  const connEvents =
      EventChannel('dev.fluttercommunity.plus/connectivity_status');
  const nativeMethods = MethodChannel('zestssh/network_state');
  const nativeEvents = EventChannel('zestssh/network_state/events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  const debounce = Duration(milliseconds: 200);
  MockStreamHandlerEventSink? connSink;

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 200 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  setUp(() {
    connSink = null;
    messenger.setMockMethodCallHandler(
      connMethods,
      (call) async => call.method == 'check' ? ['wifi'] : null,
    );
    messenger.setMockStreamHandler(
      connEvents,
      MockStreamHandler.inline(
        onListen: (arguments, events) => connSink = events,
      ),
    );
    messenger.setMockMethodCallHandler(nativeMethods, (call) async => null);
    messenger.setMockStreamHandler(
      nativeEvents,
      MockStreamHandler.inline(onListen: (arguments, events) {}),
    );
  });

  tearDown(() {
    debugUseNativeNetworkState = null;
    messenger.setMockMethodCallHandler(connMethods, null);
    messenger.setMockStreamHandler(connEvents, null);
    messenger.setMockMethodCallHandler(nativeMethods, null);
    messenger.setMockStreamHandler(nativeEvents, null);
  });

  /// Listen to the stream inside a guarded zone so an error nobody handles
  /// is collected instead of failing the run somewhere else.
  Future<
      ({
        List<ConnectivityKind> seen,
        List<Object> streamErrors,
        List<Object> uncaught,
        StreamSubscription<ConnectivityKind> sub,
      })> listen({required bool vpnCounts}) async {
    final seen = <ConnectivityKind>[];
    final streamErrors = <Object>[];
    final uncaught = <Object>[];
    late StreamSubscription<ConnectivityKind> sub;
    runZonedGuarded(() {
      sub = watchConnectivityChanges(debounce: debounce, vpnCounts: vpnCounts)
          .listen(seen.add, onError: streamErrors.add);
    }, (e, _) => uncaught.add(e));
    await until(() => connSink != null);
    return (seen: seen, streamErrors: streamErrors, uncaught: uncaught, sub: sub);
  }

  test('a burst of flaps is coalesced into the state it settles on', () async {
    debugUseNativeNetworkState = false;
    final w = await listen(vpnCounts: false);
    connSink!.success(['wifi']);
    await until(() => w.seen.isNotEmpty);
    expect(w.seen, [ConnectivityKind.wifi]);

    // Four flaps well inside one debounce window, settling on mobile.
    connSink!.success(['none']);
    connSink!.success(['wifi']);
    connSink!.success(['none']);
    connSink!.success(['mobile']);
    await Future<void>.delayed(debounce * 6);

    expect(w.seen, [ConnectivityKind.wifi, ConnectivityKind.cellular]);
    await w.sub.cancel();
  });

  test('a burst that settles back on the last state emits nothing more',
      () async {
    debugUseNativeNetworkState = false;
    final w = await listen(vpnCounts: false);
    connSink!.success(['wifi']);
    await until(() => w.seen.isNotEmpty);

    connSink!.success(['none']);
    connSink!.success(['wifi']);
    await Future<void>.delayed(debounce * 4);

    expect(w.seen, [ConnectivityKind.wifi]);
    await w.sub.cancel();
  });

  test('an error from connectivity_plus does not end the stream', () async {
    debugUseNativeNetworkState = false;
    final w = await listen(vpnCounts: false);
    connSink!.success(['wifi']);
    await until(() => w.seen.isNotEmpty);

    connSink!.error(code: 'UNAVAILABLE', message: 'no network manager');
    await Future<void>.delayed(debounce * 2);
    connSink!.success(['mobile']);
    await until(() => w.seen.length > 1);

    expect(w.seen, [ConnectivityKind.wifi, ConnectivityKind.cellular]);
    expect(w.streamErrors, isEmpty);
    expect(w.uncaught, isEmpty);
    await w.sub.cancel();
  });

  test('an error from connectivity_plus is handled on the native-events path',
      () async {
    debugUseNativeNetworkState = true;
    final w = await listen(vpnCounts: true);
    connSink!.success(['wifi']);
    await until(() => w.seen.isNotEmpty);

    connSink!.error(code: 'UNAVAILABLE', message: 'no network manager');
    await Future<void>.delayed(debounce * 2);
    connSink!.success(['mobile']);
    await until(() => w.seen.length > 1);

    expect(w.seen, [ConnectivityKind.wifi, ConnectivityKind.cellular]);
    expect(w.streamErrors, isEmpty);
    expect(w.uncaught, isEmpty);
    await w.sub.cancel();
  });
}
