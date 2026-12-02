import 'dart:async';

import 'package:zestssh/features/orchards/sessionlogs/team_session_logs.dart';
import 'package:zestssh/services/session_log_service.dart';

// What the app itself knows to be secret in a session stays out of the
// session's logs: a team's log (TeamSessionLogs) and the person's own log
// file (SessionLogService). A log is fed what the host prints, and a host
// prints a secret back wherever it is typed at a prompt that shows what is
// typed: a saved password typed for sudo when sudo did not ask this time, a
// sign-in password typed again by hand at a shell's prompt. The logs cannot
// know such a value by its look, so they are told it.

/// Keeps [value] out of every session log open now, a team's and the
/// person's own, wherever a session shows it: a saved password the app types
/// for its person, the password or the key's passphrase a session signed in
/// with, a sudo password typed for the files or the editor, a masked snippet
/// value. The logs hold it only while one is open, and forget it with the
/// last; with none open nothing is kept.
void keepOutOfSessionLogs(String value) {
  TeamSessionLogs.addSecret(value);
  SessionLogService.addSecret(value);
}

const Symbol _signInSecrets = #zestsshSignInSecrets;

/// Runs [signIn] (what makes a session's connection ready: its own sign-in
/// and those of the jump hosts on its way) and puts into [into] every
/// password and passphrase resolved for it ([noteSignInSecret]), so that the
/// session's logs, which open after it, can be told them
/// ([keepOutOfSessionLogs]). They are resolved before any log is open, and
/// deep inside the sign-in, which does not know which session it is for:
/// the zone [signIn] runs in carries [into] to it.
Future<T> collectingSignInSecrets<T>(Set<String> into, Future<T> Function() signIn) =>
    runZoned(signIn, zoneValues: {_signInSecrets: into});

/// Notes [value] (a password or a passphrase a sign-in resolved) for the
/// session that is being connected, where one is ([collectingSignInSecrets]);
/// nothing otherwise: a sign-in for anything else keeps nothing.
void noteSignInSecret(String? value) {
  if (value == null || value.isEmpty) return;
  final into = Zone.current[_signInSecrets];
  if (into is Set<String>) into.add(value);
}
