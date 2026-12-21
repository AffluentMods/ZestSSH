// The Rust library's C functions (rust/src/lib.rs). The asset is this library's own URI,
// package:zest_native/src/bindings.dart, which hook/build.dart builds the library under.
import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// `zest_native_version` in rust/src/lib.rs: a NUL-terminated string the library owns.
@Native<Pointer<Utf8> Function()>(symbol: 'zest_native_version', isLeaf: true)
external Pointer<Utf8> zestNativeVersionC();

/// `zest_ftps_open`: a new FTPS handle, not connected yet.
@Native<Uint64 Function()>(symbol: 'zest_ftps_open', isLeaf: true)
external int zestFtpsOpenC();

/// `zest_ftps_call`: one request (JSON) on a handle; blocks until it is done, so it is called on
/// a background isolate. The answer is freed with [zestStringFreeC].
@Native<Pointer<Utf8> Function(Uint64, Pointer<Utf8>)>(symbol: 'zest_ftps_call')
external Pointer<Utf8> zestFtpsCallC(int handle, Pointer<Utf8> request);

/// `zest_ftps_cancel`: asks a running transfer to stop; returns at once.
@Native<Void Function(Uint64)>(symbol: 'zest_ftps_cancel', isLeaf: true)
external void zestFtpsCancelC(int handle);

/// `zest_ftps_progress`: bytes the running transfer has moved; returns at once.
@Native<Uint64 Function(Uint64)>(symbol: 'zest_ftps_progress', isLeaf: true)
external int zestFtpsProgressC(int handle);

/// `zest_ftps_close`: QUIT and close_notify; can wait for the server, so on a background isolate.
@Native<Void Function(Uint64)>(symbol: 'zest_ftps_close')
external void zestFtpsCloseC(int handle);

/// `zest_string_free`: frees an answer of [zestFtpsCallC].
@Native<Void Function(Pointer<Utf8>)>(symbol: 'zest_string_free', isLeaf: true)
external void zestStringFreeC(Pointer<Utf8> s);

/// `zest_crash_reports_install`: the library's panics are written as local crash reports to a
/// folder (docs/crash-reports.md); 1 when set up.
@Native<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)>(symbol: 'zest_crash_reports_install')
external int zestCrashReportsInstallC(Pointer<Utf8> folder, Pointer<Utf8> app, Pointer<Utf8> os);

/// `zest_serial_list_ports`: returns JSON `{"ports":[...]}`; freed with [zestStringFreeC].
@Native<Pointer<Utf8> Function()>(symbol: 'zest_serial_list_ports')
external Pointer<Utf8> zestSerialListPortsC();

/// `zest_serial_open`: opens a local serial port from JSON config; freed with [zestStringFreeC].
@Native<Pointer<Utf8> Function(Pointer<Utf8>)>(symbol: 'zest_serial_open')
external Pointer<Utf8> zestSerialOpenC(Pointer<Utf8> configJson);

/// `zest_serial_read`: reads up to [cap] bytes from [handle] into [buf].
@Native<Int32 Function(Uint64, Pointer<Uint8>, IntPtr)>(symbol: 'zest_serial_read')
external int zestSerialReadC(int handle, Pointer<Uint8> buf, int cap);

/// `zest_serial_write`: writes [len] bytes from [data] to [handle].
@Native<Int32 Function(Uint64, Pointer<Uint8>, IntPtr)>(symbol: 'zest_serial_write')
external int zestSerialWriteC(int handle, Pointer<Uint8> data, int len);

/// `zest_serial_close`: closes a local serial [handle].
@Native<Void Function(Uint64)>(symbol: 'zest_serial_close')
external void zestSerialCloseC(int handle);
