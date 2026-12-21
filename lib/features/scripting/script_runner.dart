import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:zest_native/script.dart';
import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/python_runtime.dart';
import 'package:zestssh/features/scripting/python_transpiler.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/utils/error_kind.dart';

/// How a run ended (packages/zest_native/rust/src/script/engine.rs Status).
enum ScriptRunStatus { ok, error, stopped, timeout, refused }

/// Where a run's error came from, as the script's author counts (from 1).
class ScriptRunError {
  const ScriptRunError({required this.name, required this.message, this.line, this.column, this.stack});

  final String name;
  final String message;
  final int? line;
  final int? column;
  final String? stack;

  factory ScriptRunError.fromJson(Map<String, Object?> j) => ScriptRunError(
        name: '${j['name'] ?? 'Error'}',
        message: '${j['message'] ?? ''}',
        line: j['line'] as int?,
        column: j['column'] as int?,
        stack: j['stack'] as String?,
      );

  @override
  String toString() => '$name: $message${line == null ? '' : ' (line $line${column == null ? '' : ', column $column'})'}';
}

/// The end of a run.
class ScriptRunResult {
  const ScriptRunResult({
    required this.status,
    this.value,
    this.error,
    this.output = const [],
    this.outputCut = false,
    this.elapsed = Duration.zero,
  });

  final ScriptRunStatus status;

  /// The value of the script's last expression (decoded JSON), where it had one.
  final Object? value;
  final ScriptRunError? error;

  /// What the script printed (console.log and its kin), line by line.
  final List<String> output;
  final bool outputCut;
  final Duration elapsed;
}

/// One run going: its end, and Stop.
class ScriptRun {
  ScriptRun._(this._stop, this.done);

  final void Function() _stop;

  /// Completes when the run ended and its host let go of what it opened.
  final Future<ScriptRunResult> done;

  /// Stops the run: it ends within ~100 ms as [ScriptRunStatus.stopped], and its host closes what it
  /// opened.
  void stop() => _stop();
}

/// How long after Stop, or after a run's time is up, the engine's end may take before the run is
/// ended without it (what it opened closed, its result given), should the engine not end.
const kScriptBackstop = Duration(seconds: 2);

/// Starts scripts on the native engine and answers their calls through a [ScriptHost], each call
/// checked against the API table first (script_api.dart): a name not in the table, or arguments
/// that are not as it says, never reach the host. From Stop, or once the run's time is up, no call
/// reaches the host: each is answered with code stopped.
class ScriptRunner {
  ScriptRunner({ScriptNative? native, int apiVersion = kScriptApiVersion, int Function(ScriptCall call)? sinceOf})
      : _native = native ?? RustScriptNative(),
        _apiVersion = apiVersion,
        _sinceOf = sinceOf ?? _since;

  final ScriptNative _native;

  /// The newest API version this app knows ([kScriptApiVersion]; a test may say another).
  final int _apiVersion;

  /// The version each call came in ([ScriptCall.since]; a test may say another).
  final int Function(ScriptCall call) _sinceOf;

  static int _since(ScriptCall call) => call.since;

  /// Runs [source] with [host] answering, for at most [timeout]. [onOutput] gets each line the
  /// script prints as it prints it. [blocked], where it says why (ZestSSH is locked, scripts are
  /// turned off), refuses every call with code blocked. [record], where given, gets every call in
  /// order (the host fills in what only it knows), each answer's outcome and size, and how the run
  /// ended.
  ScriptRun start(
    String source,
    ScriptHost host, {
    Duration timeout = const Duration(minutes: 5),
    void Function(String line)? onOutput,
    String? Function()? blocked,
    ScriptRunRecord? record,
    String? extraPrelude,
    Map<String, ScriptCall>? extraCalls,
    bool allowExtraLanguages = false,
  }) {
    final done = Completer<ScriptRunResult>();
    // The scripting API version it was written for (5.0, step 5.6).
    final version = scriptApiVersionOf(source);
    final output = <String>[];
    final clock = Stopwatch()..start();
    var handle = 0;
    // The engine's end came (DONE).
    var ended = false;
    // Stop, or the run's time is up: no call reaches the host any more.
    var stopping = false;
    var hostEnded = false;
    Map<String, ScriptCall>? extraCallsRef = extraCalls;
    Timer? backstop;
    Timer? limit;
    Timer? overtime;

    Future<void> endHost() async {
      if (hostEnded) return;
      hostEnded = true;
      try {
        await host.runEnded();
      } catch (_) {
        // What the run opened is let go of as far as it could be; the result stands.
      }
    }

    void stopHost() {
      if (stopping) return;
      stopping = true;
      host.stop();
    }

    Future<void> answer(int id, Object? data) async {
      String? json;
      var ok = true;
      ScriptCallNote? note;
      final took = Stopwatch()..start();
      try {
        final call = jsonDecode(utf8.decode(data as Uint8List)) as Map<String, Object?>;
        final name = call['name'] as String;
        final known = kScriptApiByName[name] ?? extraCallsRef?[name];
        // The layer's own calls (a regular expression's wait) are the script's waitFor in the record; one
        // that sends (a zest.secret's typing) is in it as itself.
        if (known == null || known.forScripts || known.sendsToServer) note = record?.begin(name);
        if (stopping || clock.elapsed >= timeout) {
          throw const ScriptCallError('stopped', 'The run is being stopped: nothing more is done for it.');
        }
        if (known == null) throw ScriptCallError('unknown_call', 'There is no call "$name".');
        // A call of a later version than the script's: refused, saying which (5.0, step 5.6).
        final since = _sinceOf(known);
        if (since > (version ?? 1)) {
          throw ScriptCallError('newer_api', '${known.signature} came in version $since of the scripting API; this '
              'script is written for version ${version ?? 1}: put "// zest-api: $since" at its top.');
        }
        final why = blocked?.call();
        if (why != null) throw ScriptCallError('blocked', why);
        final argument = call['argument'] as String? ?? '{}';
        final decoded = argument.trim().isEmpty ? <String, Object?>{} : jsonDecode(argument);
        if (decoded is! Map<String, Object?>) {
          throw ScriptCallError('bad_argument', '${known.signature}: its arguments must be an object.');
        }
        final value = await host.call(known, checkScriptArguments(known, decoded), note);
        if (stopping || clock.elapsed >= timeout) {
          throw const ScriptCallError('stopped', 'The run is being stopped: nothing more is done for it.');
        }
        json = jsonEncode(value);
      } on ScriptCallError catch (e) {
        ok = false;
        json = jsonEncode(e.toJson());
      } on FormatException {
        ok = false;
        json = jsonEncode(const ScriptCallError('bad_argument', 'The call was not JSON.').toJson());
      } catch (e) {
        ok = false;
        // Never the error's own text: it could hold what a server or a library said.
        json = jsonEncode(ScriptCallError('failed', 'The call failed (${errorKind(e)}).').toJson());
      }
      if (note != null) {
        note
          ..took = took.elapsed
          ..outcome = ok ? 'ok' : '${(jsonDecode(json) as Map)['code']}'
          ..answerBytes = utf8.encode(json).length;
      }
      if (!ended) _native.answer(handle, id, ok, json);
    }

    /// The engine did not end within [kScriptBackstop] of Stop or of the run's time: the run is
    /// ended without it (its engine's end, when it comes, is let go of).
    void overdue(ScriptRunStatus status) {
      if (ended || done.isCompleted) return;
      // Its place among the runs going at once is given back (within the engine's bound on such
      // runs), so that an engine stuck in one native call does not shut later scripts out until the
      // app is restarted.
      _native.abandon(handle);
      stopHost();
      unawaited(endHost().then((_) {
        if (done.isCompleted) return;
        final result = ScriptRunResult(
          status: status,
          error: ScriptRunError(
            name: status == ScriptRunStatus.stopped ? 'Stopped' : 'Timeout',
            message: 'The engine did not end within ${kScriptBackstop.inSeconds} s; what the run opened was closed.',
          ),
          output: List.unmodifiable(output),
          elapsed: clock.elapsed,
        );
        record?.finish(result.status.name, error: result.error?.toString());
        done.complete(result);
      }));
    }

    String redact(String text) {
      if (host is ScriptRedactingHost) {
        return (host as ScriptRedactingHost).redactText(text);
      }
      return text;
    }

    ScriptRunError? redactError(ScriptRunError? err) {
      if (err == null) return null;
      return ScriptRunError(
        name: redact(err.name),
        message: redact(err.message),
        line: err.line,
        column: err.column,
        stack: err.stack == null ? null : redact(err.stack!),
      );
    }

    Future<void> finish(Uint8List? data) async {
      ended = true;
      backstop?.cancel();
      limit?.cancel();
      overtime?.cancel();
      _native.release(handle);
      ScriptRunResult result;
      try {
        final j = jsonDecode(utf8.decode(data ?? Uint8List(0))) as Map<String, Object?>;
        final status = ScriptRunStatus.values.byName('${j['status']}');
        final rawValue = j['value'] as String?;
        final decodedValue = rawValue == null ? null : jsonDecode(rawValue);
        final safeValue = decodedValue is String ? redact(decodedValue) : decodedValue;
        final rawErr = j['error'] is Map<String, Object?> ? ScriptRunError.fromJson(j['error']! as Map<String, Object?>) : null;
        result = ScriptRunResult(
          status: status,
          value: safeValue,
          error: redactError(rawErr),
          output: List.unmodifiable([for (final line in output) redact(line)]),
          outputCut: j['output_cut'] == true,
          elapsed: Duration(milliseconds: (j['elapsed_ms'] as int?) ?? 0),
        );
      } catch (_) {
        result = ScriptRunResult(
          status: ScriptRunStatus.error,
          error: const ScriptRunError(name: 'InternalError', message: 'The engine ended the run without saying how.'),
          output: List.unmodifiable([for (final line in output) redact(line)]),
        );
      }
      stopping = true;
      await endHost();
      if (!done.isCompleted) {
        record?.finish(result.status.name, error: result.error == null ? null : redact(result.error.toString()));
        done.complete(result);
      }
    }

    // (The engine's events reach this isolate through its event loop: none can come before open
    // returns.)
    void onEvent(int kind, int a, Uint8List? data) {
      switch (kind) {
        case ScriptEventKind.call:
          unawaited(answer(a, data));
        case ScriptEventKind.output:
          final line = redact(utf8.decode(data ?? Uint8List(0), allowMalformed: true));
          output.add(line);
          onOutput?.call(line);
        case ScriptEventKind.done:
          unawaited(finish(data));
      }
    }

    // The language it is written in (5.0/6.0): JavaScript, TypeScript, JScript, or Python.
    final language = allowExtraLanguages ? (scriptLanguageOf(source) ?? ScriptLanguage.javascript) : scriptLanguageOf(source);
    if (language == null) {
      final refused = ScriptRunResult(
        status: ScriptRunStatus.refused,
        error: ScriptRunError(
          name: 'ZestError',
          message: 'It says it is written in "${scriptLanguageWords(source)}" (its "// zest-language:" line); this '
              'ZestSSH runs JavaScript, TypeScript, JScript, and Python: it needs a newer ZestSSH.',
        ),
      );
      record?.finish(refused.status.name, error: refused.error.toString());
      done.complete(refused);
      return ScriptRun._(() {}, done.future);
    }
    // The API version it was written for (5.0, step 5.6): one this app does not know does not run.
    if (version == null || version > _apiVersion) {
      final refused = ScriptRunResult(
        status: ScriptRunStatus.refused,
        error: ScriptRunError(
          name: 'ZestError',
          message: version == null
              ? 'Its "// zest-api:" line does not say a version (a whole number from 1).'
              : 'It is written for version $version of the ZestSSH scripting API; this ZestSSH knows versions up to '
                  '$_apiVersion: it needs a newer ZestSSH.',
        ),
      );
      record?.finish(refused.status.name, error: refused.error.toString());
      done.complete(refused);
      return ScriptRun._(() {}, done.future);
    }
    final effectiveExtraCalls = <String, ScriptCall>{
      if (language == ScriptLanguage.python || language == ScriptLanguage.jscript) ...kCrtCompatCallsByName,
      if (extraCalls != null) ...extraCalls,
    };
    final effectiveCallMap = effectiveExtraCalls.isEmpty ? null : effectiveExtraCalls;
    final preludeParts = <String>[scriptApiLayer()];
    if (language == ScriptLanguage.jscript) {
      preludeParts.add(crtApiLayer(includeJScript: true));
    } else if (language == ScriptLanguage.python) {
      preludeParts
        ..add(crtApiLayer(includeJScript: false))
        ..add(pythonRuntimeLayer());
    }
    if (extraPrelude != null && extraPrelude.isNotEmpty) {
      preludeParts.add(extraPrelude);
    }

    var effectiveSource = source;
    if (language == ScriptLanguage.jscript) {
      // JScript historically executes in non-strict mode (allowing implicit globals & arguments.callee).
      effectiveSource = '/* __zest_non_strict__ */\n$source';
    } else if (language == ScriptLanguage.python) {
      try {
        effectiveSource = transpilePythonToJs(source);
      } on PythonTranspileError catch (e) {
        final refused = ScriptRunResult(
          status: ScriptRunStatus.error,
          error: ScriptRunError(name: e.code, message: e.message, line: e.line),
        );
        record?.finish(refused.status.name, error: refused.error.toString());
        done.complete(refused);
        return ScriptRun._(() {}, done.future);
      }
    }

    // Bind extraCalls lookup for answer() closure via local variable updated before open().
    extraCallsRef = effectiveCallMap;

    final request = jsonEncode({
      'source': effectiveSource,
      // (Said only for TypeScript: an engine before it read every script as JavaScript.)
      if (language == ScriptLanguage.typescript) 'language': language.id,
      'prelude': preludeParts.join('\n'),
      'timeout_ms': timeout.inMilliseconds.clamp(1, 24 * 60 * 60 * 1000),
    });
    handle = _native.open(request, onEvent);
    if (handle == 0) {
      const refused = ScriptRunResult(
        status: ScriptRunStatus.refused,
        // (Past the engine's cap, the likely cause: a security review.)
        error: ScriptRunError(
            name: 'Refused',
            message: 'The engine did not take the run: at most 8 scripts run at once, and one that does not end '
                'holds its place until it does. Try again once one has ended.'),
      );
      record?.finish(refused.status.name, error: refused.error.toString());
      done.complete(refused);
      return ScriptRun._(() {}, done.future);
    }
    // At its time no call reaches the host; and should the engine not end by itself, the run is
    // ended without it a little after.
    limit = Timer(timeout, stopHost);
    overtime = Timer(timeout + kScriptBackstop, () => overdue(ScriptRunStatus.timeout));
    return ScriptRun._(() {
      if (ended) return;
      stopHost();
      _native.stop(handle);
      backstop ??= Timer(kScriptBackstop, () => overdue(ScriptRunStatus.stopped));
    }, done.future);
  }
}
