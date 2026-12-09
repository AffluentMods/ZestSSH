// Scripting (5.0): the C functions of rust/src/lib.rs's zest_script_* family, used through
// RustScriptNative (script_native.dart). They are in the library only when it is built with the
// feature "script" (hook/build.dart, cargo_features from the app's pubspec); a @Native function is
// looked up on its first call, so a build without them fails only if one is called.
@DefaultAsset('package:zest_native/src/bindings.dart')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// The callback Rust calls from the run's thread: (run, kind, a, data, len).
typedef ScriptCallbackC = Void Function(Uint64, Uint32, Int64, Pointer<Uint8>, Size);

@Native<Uint64 Function(Pointer<Utf8>, Pointer<NativeFunction<ScriptCallbackC>>)>(symbol: 'zest_script_open')
external int zestScriptOpenC(Pointer<Utf8> request, Pointer<NativeFunction<ScriptCallbackC>> callback);

@Native<Void Function(Uint64, Uint64, Uint8, Pointer<Uint8>, Size)>(symbol: 'zest_script_answer', isLeaf: true)
external void zestScriptAnswerC(int handle, int id, int ok, Pointer<Uint8> data, int len);

@Native<Void Function(Uint64)>(symbol: 'zest_script_stop', isLeaf: true)
external void zestScriptStopC(int handle);

@Native<Int32 Function(Uint64)>(symbol: 'zest_script_abandon', isLeaf: true)
external int zestScriptAbandonC(int handle);

@Native<Void Function(Pointer<Uint8>, Size)>(symbol: 'zest_script_free_bytes', isLeaf: true)
external void zestScriptFreeBytesC(Pointer<Uint8> data, int len);

/// Nothing calls the run's callback from now on: returns once no call to it is under way
/// (rust/src/callback.rs), so the callable may then be closed.
@Native<Void Function(Uint64)>(symbol: 'zest_script_release')
external void zestScriptReleaseC(int handle);

/// A NativeFinalizer's: the isolate that made the run's callback is gone ([token] is its
/// handle). Nothing calls the callback again, and the run is stopped.
@Native<Void Function(Pointer<Void>)>(symbol: 'zest_script_forget')
external void zestScriptForgetC(Pointer<Void> token);
