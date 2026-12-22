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

/// The callback Rust calls from a serial port's thread: (port, kind, a, data, len).
typedef SerialCallbackC = Void Function(Uint64, Uint32, Int64, Pointer<Uint8>, Size);

/// `zest_serial_start`: opens a local serial port (JSON settings) on a thread of its own; returns
/// its handle at once, or 0. Everything later comes through the callback.
@Native<Uint64 Function(Pointer<Utf8>, Pointer<NativeFunction<SerialCallbackC>>)>(symbol: 'zest_serial_start')
external int zestSerialStartC(Pointer<Utf8> configJson, Pointer<NativeFunction<SerialCallbackC>> callback);

/// `zest_serial_write`: queues bytes for a port and returns at once; 0 where it takes none.
@Native<Int32 Function(Uint64, Pointer<Uint8>, Size)>(symbol: 'zest_serial_write', isLeaf: true)
external int zestSerialWriteC(int handle, Pointer<Uint8> data, int len);

/// `zest_serial_close`: closes a port; returns at once, CLOSED comes last.
@Native<Void Function(Uint64)>(symbol: 'zest_serial_close', isLeaf: true)
external void zestSerialCloseC(int handle);

/// `zest_serial_free_bytes`: frees what the callback handed over.
@Native<Void Function(Pointer<Uint8>, Size)>(symbol: 'zest_serial_free_bytes', isLeaf: true)
external void zestSerialFreeBytesC(Pointer<Uint8> data, int len);

/// `zest_serial_release`: nothing calls the port's callback from now on; returns once no call to it
/// is under way (rust/src/callback.rs), so the callable may then be closed.
@Native<Void Function(Uint64)>(symbol: 'zest_serial_release')
external void zestSerialReleaseC(int handle);

/// `zest_serial_forget`, a NativeFinalizer's: the isolate that made the port's callback is gone
/// ([token] is its handle). Nothing calls the callback again, and the port is closed.
@Native<Void Function(Pointer<Void>)>(symbol: 'zest_serial_forget')
external void zestSerialForgetC(Pointer<Void> token);
