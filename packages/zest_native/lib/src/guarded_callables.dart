// The NativeCallables the Rust library calls sessions back with (remote screens, Mosh, scripts),
// and what tells the library to stop calling one (rust/src/callback.rs).
//
// A session's thread can outlive the moment its last event matters to Dart: the library keeps
// each callback in a slot it looks up under a lock before every call. Releasing a callable here
// first empties that slot (the library's call returns once no call is under way), then closes the
// callable, so nothing calls a callable that is gone. Should the isolate end with a callable still
// held, its NativeFinalizer runs the library's forget for that handle: the slot is emptied and the
// session ends, since nothing is left to show or end it.
import 'dart:ffi';

/// A session's callable, held until it is released.
final class _Held<T extends Function> implements Finalizable {
  _Held(this.callable);
  final NativeCallable<T> callable;
}

/// The callables of one kind of session, by handle.
class GuardedCallables<T extends Function> {
  /// [release] empties a handle's slot in the library; [forget] is the library's function a
  /// finalizer calls with the handle as its token.
  GuardedCallables(this._release, Pointer<NativeFunction<Void Function(Pointer<Void>)>> forget)
      : _finalizer = NativeFinalizer(forget);

  final void Function(int handle) _release;
  final NativeFinalizer _finalizer;
  final _held = <int, _Held<T>>{};

  /// [callable] is what the library calls [handle] back with until [release].
  void hold(int handle, NativeCallable<T> callable) {
    final held = _Held<T>(callable);
    _held[handle] = held;
    _finalizer.attach(held, Pointer<Void>.fromAddress(handle), detach: held);
  }

  /// Whether [handle]'s callable is held.
  bool holds(int handle) => _held.containsKey(handle);

  /// The library calls [handle]'s callable no more (its slot emptied, no call under way), and the
  /// callable is closed. Twice is once.
  void release(int handle) {
    final held = _held.remove(handle);
    if (held == null) return;
    _finalizer.detach(held);
    _release(handle);
    held.callable.close();
  }
}
