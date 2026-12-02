import 'dart:async';

import 'package:flutter/services.dart';

/// Android's volume keys as Page Up and Page Down in a terminal, where
/// Settings turns them on (Keyboard, Volume keys). MainActivity takes the
/// keys while it is told to and sends each on one event channel, which has
/// one listener on its side: the terminal in front holds it ([hold]) and
/// lets it go ([release]). A phone's terminal and a pane of a tablet's large
/// screen each listened on their own, and the last one to go turned the keys
/// off for both.
class VolumeKeys {
  VolumeKeys._();

  static const _channel = MethodChannel('com.affluentlabs.zestssh/volume_keys');
  static const _events = EventChannel('com.affluentlabs.zestssh/volume_keys/events');

  static StreamSubscription<dynamic>? _sub;
  static Object? _holder;
  static void Function(bool up)? _onKey;

  /// Who holds the keys now, for tests.
  static Object? get holder => _holder;

  /// The keys to [holder]: [onKey] told of each press, up or down, until it
  /// lets them go or another takes them.
  static void hold(Object holder, void Function(bool up) onKey) {
    final had = _holder != null;
    _holder = holder;
    _onKey = onKey;
    if (!had) unawaited(_channel.invokeMethod<void>('setEnabled', {'enabled': true}));
    _sub ??= _events.receiveBroadcastStream().listen((event) {
      if (event == 'volume_up') {
        _onKey?.call(true);
      } else if (event == 'volume_down') {
        _onKey?.call(false);
      }
    });
  }

  /// [holder] lets the keys go, where it still holds them: they are the
  /// system's again (the volume).
  static void release(Object holder) {
    if (!identical(_holder, holder)) return;
    _holder = null;
    _onKey = null;
    unawaited(_channel.invokeMethod<void>('setEnabled', {'enabled': false}));
    unawaited(_sub?.cancel());
    _sub = null;
  }
}
