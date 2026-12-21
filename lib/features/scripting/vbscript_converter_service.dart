import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';

/// Target language for deterministic VBScript conversion (6.0 plan item A6).
enum VbScriptTarget {
  javascript('javascript', 'JavaScript'),
  typescript('typescript', 'TypeScript'),
  python('python', 'Python');

  const VbScriptTarget(this.id, this.label);
  final String id;
  final String label;
}

/// One diagnostic error from the deterministic VBScript converter (with line number and hint).
class VbScriptConversionError {
  const VbScriptConversionError({
    required this.line,
    required this.code,
    required this.message,
    required this.hint,
  });

  final int line;
  final String code;
  final String message;
  final String hint;

  factory VbScriptConversionError.fromJson(Map<String, Object?> j) => VbScriptConversionError(
        line: (j['line'] as num?)?.toInt() ?? 1,
        code: '${j['code'] ?? 'error'}',
        message: '${j['message'] ?? ''}',
        hint: '${j['hint'] ?? ''}',
      );
}

/// Result of converting a VBScript file into JavaScript, TypeScript, or Python 3.
class VbScriptConversionResult {
  const VbScriptConversionResult({
    required this.ok,
    required this.target,
    required this.code,
    this.errors = const [],
    this.warnings = const [],
  });

  final bool ok;
  final VbScriptTarget target;
  final String code;
  final List<VbScriptConversionError> errors;
  final List<String> warnings;
}

/// Runs the single-source deterministic VBScript converter (`vbscript_converter.mjs`)
/// inside ZestSSH's QuickJS-ng sandbox so the desktop/mobile app, Node.js tests (A13),
/// and the website browser tool (A12) all share literally one converter implementation.
class VbScriptConverterService {
  VbScriptConverterService({ScriptRunner? runner, String? engineSource})
      : _runner = runner ?? ScriptRunner(),
        _engineSourceOverride = engineSource;

  final ScriptRunner _runner;
  final String? _engineSourceOverride;
  String? _cachedEngineJs;

  static const kToolEnginePath = 'tool/scripting/vbscript_converter/vbscript_converter.mjs';
  static const kAssetEnginePath = 'assets/scripting/vbscript_converter.mjs';

  Future<String> _loadEngineJs() async {
    if (_cachedEngineJs != null) return _cachedEngineJs!;
    String raw;
    if (_engineSourceOverride != null) {
      raw = _engineSourceOverride;
    } else {
      // Load the bundled Flutter asset FIRST so packaged builds never depend on CWD.
      try {
        raw = await rootBundle.loadString(kAssetEnginePath);
      } catch (_) {
        final localFile = File(kToolEnginePath);
        if (localFile.existsSync()) {
          raw = localFile.readAsStringSync();
        } else {
          rethrow;
        }
      }
    }
    // Strip ES module `export ` modifier so QuickJS script-mode prelude loads the exact same file.
    _cachedEngineJs = raw.replaceFirst(RegExp(r'\bexport\s+function\s+convertVbScript\b'), 'function convertVbScript');
    return _cachedEngineJs!;
  }

  /// Converts [vbScriptSource] deterministically into [target]. Never guesses on unsupported
  /// constructs: returns `ok: false` with exact line numbers and migration hints.
  Future<VbScriptConversionResult> convert(
    String vbScriptSource, {
    VbScriptTarget target = VbScriptTarget.javascript,
  }) async {
    final engineJs = await _loadEngineJs();
    final callScript = 'globalThis.__zestConvertVbScript(${jsonEncode(vbScriptSource)}, { target: ${jsonEncode(target.id)} });';
    final run = _runner.start(
      callScript,
      FakeScriptHost(),
      timeout: const Duration(seconds: 10),
      extraPrelude: engineJs,
    );
    final res = await run.done;
    if (res.status != ScriptRunStatus.ok || res.value is! Map<String, Object?>) {
      return VbScriptConversionResult(
        ok: false,
        target: target,
        code: '',
        errors: [
          VbScriptConversionError(
            line: res.error?.line ?? 1,
            code: 'converter_failed',
            message: res.error?.message ?? 'Converter engine failed to run.',
            hint: 'Check script size and syntax.',
          ),
        ],
      );
    }
    final map = res.value! as Map<String, Object?>;
    final errorsRaw = (map['errors'] as List?) ?? const [];
    final warningsRaw = (map['warnings'] as List?) ?? const [];
    return VbScriptConversionResult(
      ok: map['ok'] == true,
      target: target,
      code: (map['code'] as String?) ?? '',
      errors: [
        for (final e in errorsRaw)
          if (e is Map<String, Object?>) VbScriptConversionError.fromJson(e),
      ],
      warnings: [
        for (final w in warningsRaw)
          if (w is Map<String, Object?>) '${w['message'] ?? ''}' else '$w',
      ],
    );
  }
}
