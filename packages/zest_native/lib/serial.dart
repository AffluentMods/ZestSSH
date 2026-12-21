/// Native Local Serial Console FFI wrapper backed by `packages/zest_native/rust/src/serial/mod.rs`.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/bindings.dart';

/// Lists available local serial ports using the Rust Win32/POSIX backend (sorted naturally).
List<String> zestSerialListPorts() {
  final ptr = zestSerialListPortsC();
  try {
    final decoded = jsonDecode(ptr.toDartString()) as Map<String, Object?>;
    final list = decoded['ports'];
    if (list is List) {
      return [for (final item in list) '$item'];
    }
    return const [];
  } finally {
    zestStringFreeC(ptr);
  }
}

/// Opens a local serial port using JSON config, returning `{handle: int}` or `{error: {kind, message}}`.
Map<String, Object?> zestSerialOpenJson(String configJson) {
  final cStr = configJson.toNativeUtf8();
  final outPtr = zestSerialOpenC(cStr);
  try {
    return jsonDecode(outPtr.toDartString()) as Map<String, Object?>;
  } finally {
    malloc.free(cStr);
    zestStringFreeC(outPtr);
  }
}

/// Reads up to [maxBytes] from [handle]. Returns `null` on error or empty [Uint8List] on timeout/no data.
Uint8List? zestSerialRead(int handle, {int maxBytes = 4096}) {
  final buf = malloc<Uint8>(maxBytes);
  try {
    final n = zestSerialReadC(handle, buf, maxBytes);
    if (n < 0) return null;
    if (n == 0) return Uint8List(0);
    return Uint8List.fromList(buf.asTypedList(n));
  } finally {
    malloc.free(buf);
  }
}

/// Writes [data] to [handle]. Returns bytes written (`>= 0`) or `-1` on error.
int zestSerialWrite(int handle, Uint8List data) {
  if (data.isEmpty) return 0;
  final ptr = malloc<Uint8>(data.length);
  try {
    ptr.asTypedList(data.length).setAll(0, data);
    return zestSerialWriteC(handle, ptr, data.length);
  } finally {
    malloc.free(ptr);
  }
}

/// Closes [handle] immediately, releasing the underlying Win32 HANDLE or POSIX fd.
void zestSerialClose(int handle) => zestSerialCloseC(handle);
