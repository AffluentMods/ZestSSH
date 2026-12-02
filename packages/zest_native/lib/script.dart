/// Scripting (5.0): the JavaScript engine built into the Rust library (rust/src/script), behind
/// [ScriptNative]. The app's runner (lib/features/scripting) starts a run and answers its calls.
library;

export 'src/script_native.dart' show RustScriptNative, ScriptEventKind, ScriptNative, ScriptNativeEvent;
