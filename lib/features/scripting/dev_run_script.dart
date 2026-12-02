import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/widgets/script_dialogs.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/utils/error_kind.dart';

/// The developer's way to try a script run (5.0, step 2), in a debug build only:
///
///   flutter run --debug --dart-define=ZEST_RUN_SCRIPT=C:\path\to\script.js
///
/// (and --dart-define=ZEST_RUN_SCRIPT_ASK_EVERY=true to be asked before every command, as a run an
/// AI app started is). Once ZestSSH is unlocked, the file is run once on this build's saved hosts
/// (your Tree), as runScriptOnSavedHosts runs it: its plan asked about first, then what the
/// dangerous command check flags; what it prints and its record are printed to the console.
///
/// [kDebugMode] is a constant false in a release or profile build, so these are empty and false
/// there, and nothing of this runs or is kept in such a build.
const String kScriptFileToRun = kDebugMode ? String.fromEnvironment('ZEST_RUN_SCRIPT') : '';
const bool kScriptAskEvery = kDebugMode && bool.fromEnvironment('ZEST_RUN_SCRIPT_ASK_EVERY');

var _ran = false;

/// Runs [kScriptFileToRun] once the app is unlocked, its questions asked in the context [navigator]
/// gives (the app's navigator). Call it from a build: the app's root does.
void runScriptFileIfAsked(WidgetRef ref, BuildContext? Function() navigator) {
  if (kScriptFileToRun.isEmpty) return;
  void maybe() {
    if (_ran || ref.read(isAppLockedProvider) || !ref.read(dbReadyProvider)) return;
    _ran = true;
    unawaited(runScriptFile(ref.read, File(kScriptFileToRun), navigator, askEveryCommand: kScriptAskEvery));
  }

  ref.listen<bool>(dbReadyProvider, (_, _) => maybe());
  ref.listen<bool>(isAppLockedProvider, (_, _) => maybe());
  if (!_ran) WidgetsBinding.instance.addPostFrameCallback((_) => maybe());
}

/// Runs the script in [file] on the saved hosts, its questions shown in [navigator]'s context,
/// and prints what it printed and its record ([log]: the console).
Future<ScriptRunOutcome?> runScriptFile(
  T Function<T>(ProviderListenable<T> provider) read,
  File file,
  BuildContext? Function() navigator, {
  bool askEveryCommand = false,
  void Function(String line)? log,
}) async {
  final void Function(String line) say = log ?? ((String line) => debugPrint(line));
  String source;
  try {
    source = await file.readAsString();
    // A .ts file is TypeScript where it does not say otherwise.
    if (file.path.toLowerCase().endsWith('.ts') && scriptLanguageWords(source) == null) {
      source = withScriptLanguage(source, ScriptLanguage.typescript);
    }
  } catch (e) {
    say('ZEST_RUN_SCRIPT: ${file.path} could not be read (${errorKind(e)})');
    return null;
  }
  say('ZEST_RUN_SCRIPT: running ${file.path}');
  final outcome = await runScriptOnSavedHosts(
    read,
    source,
    approvePlan: (plan, takenBack) async {
      final context = navigator();
      if (context == null || !context.mounted) return false;
      return showScriptPlan(context, plan, closeWhen: takenBack);
    },
    ask: (question) async {
      final context = navigator();
      if (context == null || !context.mounted) return false;
      return showScriptCommandQuestion(context, question);
    },
    askEveryCommand: askEveryCommand,
    onOutput: (line) => say('script> $line'),
  );
  final result = outcome.result;
  say('ZEST_RUN_SCRIPT: ended as ${outcome.record.endedAs}'
      '${result?.value == null ? '' : ', its value: ${result!.value}'}');
  say(outcome.record.toPrettyJson());
  return outcome;
}
