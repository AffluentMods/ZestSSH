import 'dart:convert';
import 'dart:io' show Platform;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';

/// What a local session runs (4.2): a host of the kind Local shell is a
/// program on the device it is opened on, not a place with an address. It
/// has the program (a name the system finds, like `cmd` or `bash`, or a full
/// path; none is the system's own shell), its arguments, the folder it starts
/// in, and the systems it is for.
///
/// Kept as JSON in the host's `localProgram` column, null while it is all
/// defaults, so a local shell from before 4.2 is what it was. It syncs with
/// the host; a team's host is never a local one.
///
/// A host that runs a program is a way to run code, and hosts arrive from
/// other devices (sync, a restore, an import, a link): what one would run is
/// asked about on a device before it first runs there, and again after it
/// changes ([LocalHostRun], `LocalProgramTrust`).
@immutable
class LocalProgram {
  const LocalProgram({this.program = '', this.arguments = '', this.startIn = '', this.runsOn = const {}});

  /// A name looked up on the system's PATH, or a full path. Empty: the
  /// system's own shell, as a local shell always was.
  final String program;

  /// The arguments as typed, split as a command line splits them ([argv]).
  final String arguments;

  /// The folder it starts in. Empty: the person's home folder.
  final String startIn;

  /// The systems it is for, of [systems]. Empty: any.
  final Set<String> runsOn;

  /// The systems a local session can run on (an iPhone and an iPad run none).
  static const systems = ['windows', 'macos', 'linux', 'android'];

  static const maxProgram = 1024;
  static const maxArguments = 4096;
  static const maxStartIn = 1024;

  /// Nothing set: the host is a plain local shell and keeps no JSON.
  bool get isDefault => program.trim().isEmpty && arguments.trim().isEmpty && startIn.trim().isEmpty && runsOn.isEmpty;

  /// Whether it names a program of its own, in place of the system's shell.
  bool get hasProgram => program.trim().isNotEmpty;

  /// The system this app runs on, as [runsOn] names them; `ios` on an iPhone
  /// or an iPad, which is none of [systems].
  static String get thisSystem => debugLocalProgramSystem ?? Platform.operatingSystem;

  /// Whether it is for [system] (this device's, by default).
  bool runsOnSystem([String? system]) => runsOn.isEmpty || runsOn.contains(system ?? thisSystem);

  LocalProgram copyWith({String? program, String? arguments, String? startIn, Set<String>? runsOn}) => LocalProgram(
        program: program ?? this.program,
        arguments: arguments ?? this.arguments,
        startIn: startIn ?? this.startIn,
        runsOn: runsOn ?? this.runsOn,
      );

  /// The JSON kept with the host, or null while nothing is set.
  String? encode() {
    if (isDefault) return null;
    return jsonEncode({
      if (program.trim().isNotEmpty) 'program': program.trim(),
      if (arguments.trim().isNotEmpty) 'arguments': arguments.trim(),
      if (startIn.trim().isNotEmpty) 'startIn': startIn.trim(),
      if (runsOn.isNotEmpty) 'runsOn': [for (final s in systems) if (runsOn.contains(s)) s],
    });
  }

  /// What [json] says, or the defaults where it says nothing that reads as
  /// one: a host with a damaged value opens the system's shell.
  static LocalProgram decode(String? json) {
    if (json == null || json.isEmpty) return const LocalProgram();
    try {
      final v = jsonDecode(json);
      if (v is! Map) return const LocalProgram();
      String text(String key, int max, {bool tabs = false}) {
        final s = v[key];
        if (s is! String || s.length > max || _hasControl(tabs ? s.replaceAll('\t', ' ') : s)) return '';
        return s.trim();
      }

      final on = v['runsOn'];
      return LocalProgram(
        program: text('program', maxProgram),
        // A tab parts arguments as a space does ([splitArguments]), and one
        // pasted into the field was saved: the arguments are kept with it,
        // where they all went and the program started with none.
        arguments: text('arguments', maxArguments, tabs: true),
        startIn: text('startIn', maxStartIn),
        runsOn: {
          if (on is List)
            for (final s in on)
              if (s is String && systems.contains(s)) s,
        },
      );
    } on FormatException {
      return const LocalProgram();
    }
  }

  /// A value from a synced blob, a restore or an import, as it may be kept:
  /// the JSON of what [decode] reads from it (so nothing it does not know and
  /// nothing over its bounds), or null where that is nothing.
  static String? sanitize(Object? value) => value is String ? decode(value).encode() : null;

  /// A control character in a value: none belongs in a path or an argument,
  /// and a line break in one would read as two.
  static bool _hasControl(String s) => s.codeUnits.any((c) => c < 0x20 || c == 0x7f);

  /// [arguments] as the program receives them: split at spaces, a part in
  /// double or single quotes kept whole, the quotes taken away. A backslash
  /// is a backslash (a Windows path has them), but before a double quote
  /// inside double quotes it makes that quote part of the argument.
  List<String> get argv => splitArguments(arguments);

  static List<String> splitArguments(String line) {
    final out = <String>[];
    final now = StringBuffer();
    var has = false;
    String? quote;
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (quote != null) {
        if (c == r'\' && quote == '"' && i + 1 < line.length && line[i + 1] == '"') {
          now.write('"');
          i++;
        } else if (c == quote) {
          quote = null;
        } else {
          now.write(c);
        }
      } else if (c == '"' || c == "'") {
        quote = c;
        has = true;
      } else if (c == ' ' || c == '\t') {
        if (has) out.add(now.toString());
        now.clear();
        has = false;
      } else {
        now.write(c);
        has = true;
      }
    }
    if (has) out.add(now.toString());
    return out;
  }

  /// The line a person reads before it runs: the program and its arguments.
  String get commandLine => [if (hasProgram) program.trim(), if (arguments.trim().isNotEmpty) arguments.trim()].join(' ');

  @override
  bool operator ==(Object other) =>
      other is LocalProgram &&
      other.program == program &&
      other.arguments == arguments &&
      other.startIn == startIn &&
      setEquals(other.runsOn, runsOn);

  @override
  int get hashCode => Object.hash(program, arguments, startIn, Object.hashAllUnordered(runsOn));
}

/// Everything a local host runs on this device as it opens (4.2): its
/// program, arguments and folder ([program]), the variables it starts with
/// ([environment]), its startup command ([startup]) and the text of its
/// snippet on connect ([snippet], empty where it has none or one that does
/// not run by itself). The startup command and the snippet are typed into
/// what starts, so they run on this device as much as the program does, and
/// the variables can too (PROMPT_COMMAND runs at every prompt): a host that
/// came from somewhere else is asked about for all of it, and again after any
/// of it changes ([fingerprint]).
@immutable
class LocalHostRun {
  const LocalHostRun({
    this.program = const LocalProgram(),
    this.environment = const {},
    this.startup = '',
    this.snippet = '',
  });

  /// From a host's columns: its `localProgram` JSON, its variables' JSON, its
  /// startup command, and the command its snippet on connect types.
  factory LocalHostRun.of({String? localProgram, String envVars = '', String? startupCommand, String? snippet}) =>
      LocalHostRun(
        program: LocalProgram.decode(localProgram),
        environment: localEnvironment(envVars),
        startup: startupCommand?.trim() ?? '',
        snippet: snippet?.trim() ?? '',
      );

  final LocalProgram program;
  final Map<String, String> environment;
  final String startup;
  final String snippet;

  /// Whether anything of its own runs: none of it is a plain local shell, the
  /// system's shell as it always opened, which asks nothing.
  bool get asks =>
      program.commandLine.isNotEmpty ||
      program.startIn.trim().isNotEmpty ||
      environment.isNotEmpty ||
      startup.isNotEmpty ||
      snippet.isNotEmpty;

  /// What stands for "this is what was agreed to run": all of the above but
  /// the systems it is for, which run nothing. The snippet is in it by its
  /// text, since snippets sync apart from hosts and the same id can come to
  /// type something else. A change to any of it is another fingerprint.
  String get fingerprint => sha256
      .convert(utf8.encode(jsonEncode([
        'zestssh-local-run-v2',
        program.program.trim(),
        program.arguments.trim(),
        program.startIn.trim(),
        [
          for (final name in environment.keys.toList()..sort()) [name, environment[name]],
        ],
        startup,
        snippet,
      ])))
      .toString();
}

/// The variables a local program starts with, from the host's own JSON
/// ([envVars]): each with a name a variable may have and a value with no
/// control character in it; anything else is left out, and a value that is
/// no such JSON gives none.
Map<String, String> localEnvironment(String envVars) {
  if (envVars.trim().isEmpty) return const {};
  try {
    final v = jsonDecode(envVars);
    if (v is! Map) return const {};
    final name = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_]*$');
    return {
      for (final e in v.entries)
        if (e.key is String && name.hasMatch(e.key as String) && !'${e.value}'.codeUnits.any((c) => c < 0x20 || c == 0x7f))
          e.key as String: '${e.value}',
    };
  } on FormatException {
    return const {};
  }
}

/// The shells looked for on [system], to offer under a local host's Program:
/// each system's own. (Android has a `cmd` too, its service tool, which is no
/// shell.)
List<String> localShellNamesFor(String system) => switch (system) {
      'windows' => const ['pwsh', 'powershell', 'cmd', 'wsl', 'bash'],
      'macos' || 'linux' => const ['zsh', 'bash', 'fish', 'sh', 'pwsh'],
      'android' => const ['sh'],
      _ => const [],
    };

/// A test's word for the system the app runs on ([LocalProgram.thisSystem]).
@visibleForTesting
String? debugLocalProgramSystem;
