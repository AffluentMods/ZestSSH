/// Local serial ports (6.0): the Rust side is rust/src/serial, one thread per open port. Nothing here
/// waits for a device.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/bindings.dart';
import 'src/guarded_callables.dart';

/// The local serial ports found, USB adapters first.
List<String> zestSerialListPorts() {
  final ptr = zestSerialListPortsC();
  try {
    final decoded = jsonDecode(ptr.toDartString()) as Map<String, Object?>;
    final list = decoded['ports'];
    return list is List ? [for (final item in list) '$item'] : const [];
  } finally {
    zestStringFreeC(ptr);
  }
}

/// rust/src/serial/mod.rs's `event` kinds.
abstract final class SerialEventKind {
  /// The port is open with the settings asked for.
  static const opened = 1;

  /// Bytes the device sent.
  static const data = 2;

  /// What was written is not going out; it stays queued.
  static const writeStalled = 3;

  /// Bytes go out again.
  static const writeResumed = 4;

  /// The port is closed (JSON: kind, message); the last event.
  static const closed = 5;
}

/// Each port's callback, guarded (guarded_callables.dart).
final _callables = GuardedCallables<SerialCallbackC>(
  zestSerialReleaseC,
  Native.addressOf<NativeFunction<Void Function(Pointer<Void>)>>(zestSerialForgetC),
);

/// Opens the port [configJson] names (rust/src/serial/mod.rs SerialOpenConfig) on a thread of its own
/// and returns its handle at once, or 0 where none could start. [onEvent] gets every event with the
/// bytes it carries, [SerialEventKind.closed] last, why the port did not open included.
int zestSerialStart(String configJson, void Function(int kind, Uint8List? data) onEvent) {
  final callable = NativeCallable<SerialCallbackC>.listener((int handle, int kind, int a, Pointer<Uint8> data, int len) {
    Uint8List? bytes;
    if (data != nullptr) {
      bytes = Uint8List.fromList(data.asTypedList(len));
      zestSerialFreeBytesC(data, len);
    }
    // Nothing comes after it.
    if (kind == SerialEventKind.closed) _callables.release(handle);
    onEvent(kind, bytes);
  });
  final json = configJson.toNativeUtf8();
  final int handle;
  try {
    handle = zestSerialStartC(json, callable.nativeFunction);
  } finally {
    malloc.free(json);
  }
  if (handle == 0) {
    callable.close();
    return 0;
  }
  _callables.hold(handle, callable);
  return handle;
}

/// Queues [data] for port [handle] and returns at once; false where the port is closed or far too
/// much waits already.
bool zestSerialWrite(int handle, Uint8List data) {
  if (data.isEmpty) return true;
  final p = malloc<Uint8>(data.length);
  try {
    p.asTypedList(data.length).setAll(0, data);
    return zestSerialWriteC(handle, p, data.length) != 0;
  } finally {
    // What was typed may be a password: not left in freed memory.
    p.asTypedList(data.length).fillRange(0, data.length, 0);
    malloc.free(p);
  }
}

/// Closes port [handle]: returns at once, [SerialEventKind.closed] comes when the system has it back.
void zestSerialClose(int handle) => zestSerialCloseC(handle);
