// Scripting (5.0): the native layer a script run talks to. The Rust library ([RustScriptNative],
// rust/src/script through rust/src/lib.rs's zest_script_* functions).
import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'guarded_callables.dart';
import 'script_bindings.dart';

/// What the native layer calls a run back with: rust/src/script/mod.rs's event kinds, a number,
/// and bytes (already copied into Dart memory and freed natively), or null.
typedef ScriptNativeEvent = void Function(int kind, int a, Uint8List? data);

/// rust/src/script/mod.rs's `event` kinds.
abstract final class ScriptEventKind {
  /// The script called the app: `a` is the call's id, the data JSON `{"name", "argument"}` (the
  /// argument itself JSON text). Answered once, with [ScriptNative.answer].
  static const call = 1;

  /// A line the script printed (UTF-8).
  static const output = 2;

  /// The run ended (JSON: status, value, error, unanswered, output_cut, elapsed_ms); the last
  /// event.
  static const done = 3;
}

/// The native JavaScript engine, one handle per run.
abstract interface class ScriptNative {
  /// Starts a run from [requestJson] (rust/src/script/mod.rs OpenRequest: source, prelude,
  /// timeout_ms). [onEvent] gets every event, DONE last. Returns the handle, or 0 when the request
  /// is refused.
  int open(String requestJson, ScriptNativeEvent onEvent);

  /// The app's answer to call [id]: its value (JSON) where [ok], else an error
  /// (`{"message", "code"}`).
  void answer(int handle, int id, bool ok, String json);

  /// Stops the run. Returns at once; DONE comes within ~100 ms and is the last event: [onEvent]
  /// stays callable until then.
  void stop(int handle);

  /// The app ends run [handle] without the engine, which did not end in time after Stop or its
  /// time limit: the run is stopped, and its place among the runs going at once is given back while
  /// its thread goes on to its end (DONE still comes, last, and [onEvent] stays callable until
  /// then). Returns how many such runs are going, or -1 where the run keeps its place (as many as
  /// the engine allows are going already, or the run has ended).
  int abandon(int handle);

  /// [onEvent] of [handle] is no longer needed: called once its DONE event was delivered.
  void release(int handle);
}

/// [ScriptNative] over the Rust library: callbacks through a `NativeCallable.listener` per run
/// (Rust calls it from the run's thread; Dart gets the messages on the isolate's loop, in order).
class RustScriptNative implements ScriptNative {
  RustScriptNative();

  /// Each run's callback, guarded (guarded_callables.dart): one table for every
  /// instance, so the finalizer that ends what an isolate left lives as long as the isolate.
  static final _callables = GuardedCallables<ScriptCallbackC>(
    zestScriptReleaseC,
    Native.addressOf<NativeFunction<Void Function(Pointer<Void>)>>(zestScriptForgetC),
  );

  @override
  int open(String requestJson, ScriptNativeEvent onEvent) {
    final callable = NativeCallable<ScriptCallbackC>.listener((int handle, int kind, int a, Pointer<Uint8> data, int len) {
      Uint8List? bytes;
      if (data != nullptr) {
        bytes = Uint8List.fromList(data.asTypedList(len));
        zestScriptFreeBytesC(data, len);
      }
      onEvent(kind, a, bytes);
    });
    final request = requestJson.toNativeUtf8();
    final int handle;
    try {
      handle = zestScriptOpenC(request, callable.nativeFunction);
    } finally {
      malloc.free(request);
    }
    if (handle == 0) {
      callable.close();
      return 0;
    }
    _callables.hold(handle, callable);
    return handle;
  }

  @override
  void answer(int handle, int id, bool ok, String json) {
    final bytes = utf8.encode(json);
    final p = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    try {
      p.asTypedList(bytes.length).setAll(0, bytes);
      zestScriptAnswerC(handle, id, ok ? 1 : 0, p, bytes.length);
    } finally {
      malloc.free(p);
    }
  }

  @override
  void stop(int handle) => zestScriptStopC(handle);

  @override
  int abandon(int handle) => zestScriptAbandonC(handle);

  @override
  void release(int handle) => _callables.release(handle);
}
