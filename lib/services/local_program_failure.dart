import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';

import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/local_program.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/snippet_providers.dart' show commandWithDefaults, snippetRunsUnattended;
import 'package:zestssh/utils/type_name.dart';

/// Why a local session did not start (4.2).
enum LocalProgramFailureKind {
  /// The program the host names is not on this device.
  notFound,

  /// The folder it starts in is not on this device.
  folderMissing,

  /// The host is for other systems than this device's.
  otherSystem,

  /// This device runs no local program at all (an iPhone, an iPad).
  noneHere,

  /// The program is a Windows batch file (.bat or .cmd). Windows starts one
  /// through cmd, which reads the whole command line again by rules of its
  /// own (`&`, `|`, `%` and quotes), so no quoting of its arguments keeps them
  /// arguments: one would run as a command.
  batchFile,
}

/// A local session that did not start: its program is not here, its folder
/// is not, or it is not for this device. Nothing was started. (An iPhone was
/// told "not available on this platform (iOS sandbox)", in English, as an
/// unexpected error.)
class LocalProgramFailure implements Exception, HasTypeName {
  const LocalProgramFailure(this.kind, {this.program = '', this.folder = '', this.systems = const {}});

  final LocalProgramFailureKind kind;

  /// What the host names as its program ([LocalProgramFailureKind.notFound],
  /// [LocalProgramFailureKind.batchFile]).
  final String program;

  /// The folder it was to start in ([LocalProgramFailureKind.folderMissing]).
  final String folder;

  /// The systems the host is for ([LocalProgramFailureKind.otherSystem]).
  final Set<String> systems;

  /// In English, for the log: what kind, never the program or the folder.
  @override
  String toString() => 'LocalProgramFailure: ${kind.name}';

  @override
  String get typeName => 'LocalProgramFailure';
}

/// The code a [LocalProgramFailure] is named by, the same in every language.
ErrorCode localProgramFailureCode(LocalProgramFailure e) => switch (e.kind) {
      LocalProgramFailureKind.notFound => ErrorCodes.localProgramNotFound,
      LocalProgramFailureKind.folderMissing => ErrorCodes.localProgramFolderMissing,
      LocalProgramFailureKind.otherSystem || LocalProgramFailureKind.noneHere => ErrorCodes.localProgramNotForThisDevice,
      LocalProgramFailureKind.batchFile => ErrorCodes.localProgramBatchFile,
    };

/// A system as its maker writes it; these are names and are not translated.
String localSystemName(String system) => switch (system) {
      'windows' => 'Windows',
      'macos' => 'macOS',
      'linux' => 'Linux',
      'android' => 'Android',
      'ios' => 'iOS',
      _ => system,
    };

/// What a local session that failed with [e] says, in the person's language,
/// with its code.
String localProgramFailureText(AppLocalizations l10n, LocalProgramFailure e) {
  final said = switch (e.kind) {
    LocalProgramFailureKind.notFound => l10n.localProgramNotFound(e.program),
    LocalProgramFailureKind.folderMissing => l10n.localProgramFolderMissing(e.folder),
    LocalProgramFailureKind.otherSystem => l10n.localProgramOtherSystem(
        [for (final s in LocalProgram.systems) if (e.systems.contains(s)) localSystemName(s)].join(', '),
        localSystemName(LocalProgram.thisSystem),
      ),
    LocalProgramFailureKind.noneHere => l10n.localProgramNoneHere,
    LocalProgramFailureKind.batchFile => l10n.localProgramBatchFile(e.program),
  };
  return ErrorCodes.withCode(said, localProgramFailureCode(e));
}

/// What the personal host [connection] of the database [db] runs on this
/// device as it opens ([LocalHostRun]): its snippet on connect by the text it
/// types, read now, and only where it runs by itself (one that asks for input
/// or for a yes is not typed as a session starts).
Future<LocalHostRun> localHostRunOf(AppDatabase db, Connection connection) async {
  String? snippet;
  final snippetId = connection.snippetId;
  if (snippetId != null && snippetId.isNotEmpty) {
    final row = await db.snippetsDao.getById(snippetId);
    if (row != null && snippetRunsUnattended(row.command, confirmBeforeRun: row.confirmBeforeRun)) {
      snippet = commandWithDefaults(row.command);
    }
  }
  return LocalHostRun.of(
    localProgram: connection.localProgram,
    envVars: connection.envVars,
    startupCommand: connection.startupCommand,
    snippet: snippet,
  );
}

/// The name a host's proxy command (5.0) is agreed to under in
/// [LocalProgramTrust], beside the host's own: a proxy command runs on this
/// device as a local host's program does, and is asked about the same way,
/// before it first runs here and again after it changes.
String proxyCommandTrustKey(String hostId) => 'proxy-command:$hostId';

/// The name a proxy command of one of [hostId]'s network rules is agreed to
/// under: the command's own [fingerprint] beside the host, so that the
/// host's own command ([proxyCommandTrustKey]) and each rule's are each
/// agreed to once, and agreeing to one never takes back the other (one name
/// for all of them asked again each time the device changed networks).
String ruleProxyCommandTrustKey(String hostId, String fingerprint) => '${proxyCommandTrustKey(hostId)}#$fingerprint';

/// What this device has agreed to run (4.2): for each local host, the
/// fingerprint of everything it runs here that its person said yes to
/// ([LocalHostRun.fingerprint]: the program, arguments, folder, variables,
/// startup command and snippet). A host with any of that is asked about
/// before it first runs on a device, and again after any of it changes
/// anywhere else: a host arrives by sync, a restore, an import or a link, and
/// nothing that arrives runs unread. Saving the host in the host form on this
/// device, with what it runs changed there, is agreeing to it: its person
/// typed it.
///
/// This device's own, never synced: agreeing on one device says nothing of
/// another.
class LocalProgramTrust {
  LocalProgramTrust(this._prefs);

  final SharedPreferences _prefs;

  /// The preference that holds it: a JSON object of host id to fingerprint.
  static const key = 'local_program_agreed';

  Map<String, String> _read() {
    try {
      final v = jsonDecode(_prefs.getString(key) ?? '{}');
      if (v is! Map) return {};
      return {
        for (final e in v.entries)
          if (e.key is String && e.value is String) e.key as String: e.value as String,
      };
    } on FormatException {
      return {};
    }
  }

  /// Whether what [hostId] would run, as [fingerprint] stands for it, was
  /// agreed to on this device.
  bool agreed(String hostId, String fingerprint) => _read()[hostId] == fingerprint;

  /// What was agreed to for [hostId] on this device, or null.
  String? agreedAs(String hostId) => _read()[hostId];

  /// Notes that this device agreed to it.
  Future<void> agree(String hostId, String fingerprint) async {
    final all = _read()..[hostId] = fingerprint;
    await _prefs.setString(key, jsonEncode(all));
  }

  /// Forgets a host that is gone.
  Future<void> forget(String hostId) async {
    final all = _read();
    if (all.remove(hostId) != null) await _prefs.setString(key, jsonEncode(all));
  }

  /// Forgets every name that starts with [prefix] (a host's network rules'
  /// proxy commands, [ruleProxyCommandTrustKey]).
  Future<void> forgetStartingWith(String prefix) async {
    final all = _read();
    final before = all.length;
    all.removeWhere((name, _) => name.startsWith(prefix));
    if (all.length != before) await _prefs.setString(key, jsonEncode(all));
  }
}
