import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/sessionlogs/team_session_logs.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/enums.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/command_output.dart';

// Wake through (5.5): a host's Wake-on-LAN packet sent by another saved
// host, an always-on SSH host on the sleeping machine's network, for a
// device that is away from that network (over a VPN that passes no
// broadcasts, most often). The other host is signed in to as a run on hosts
// signs in (ActiveSessionsNotifier.openRunClient: its network's rules, its
// jump hosts, its keys and the host key check, a closed Crate refused), runs
// the one command WolRemoteCommand builds, and is let go of.

/// The id of the host that sends [connection]'s packet, or null where this
/// device sends it (none was ever chosen, or it was taken away: an empty
/// text).
String? wolViaOf(Connection connection) {
  final id = connection.wolViaHostId?.trim();
  return id == null || id.isEmpty ? null : id;
}

/// Whether [host] can send a packet for another host: an SSH host that runs
/// commands (SFTP only is a kind of its own). A Telnet, Mosh, serial, local
/// or remote screen host never does: the command runs only where a run on
/// hosts can run one ([ActiveSessionsNotifier.openRunClient]).
bool canWakeThrough(Connection host) => host.protocol == ConnectionProtocol.ssh.name;

/// How the other host's command ended: its exit status (null where the host
/// gave none) and what it printed and printed as errors.
class WakeThroughRun {
  const WakeThroughRun({required this.exitCode, this.output = '', this.errors = ''});

  final int? exitCode;
  final String output;
  final String errors;
}

/// Runs [command] on [via] and gives how it ended; throws what stopped it
/// (a sign-in, a refusal, no end in time). The app's own in the app; a test
/// puts its own here.
typedef WakeThroughRunner = Future<WakeThroughRun> Function(Connection via, String command);

/// How long the command is given on the other host, from its start to its
/// end. (Its sign-in has its own limits, and none while its person is
/// asked.)
const kWakeThroughTimeout = Duration(seconds: 30);

/// How much of what the command prints is kept, each stream.
const kWakeThroughOutputKept = 16 * 1024;

/// The saved host [id] of the space on screen, or null where there is none.
/// A test puts its own here.
final wolViaHostProvider = Provider<Future<Connection?> Function(String id)>(
    (ref) => (id) => ref.read(databaseProvider).connectionsDao.getById(id));

final wakeThroughRunnerProvider = Provider<WakeThroughRunner>((ref) => (via, command) => _runOn(ref, via, command));

Future<WakeThroughRun> _runOn(Ref ref, Connection via, String command) async {
  final sessions = ref.read(activeSessionsProvider.notifier);
  // Run in the space on screen now, as a run on hosts is.
  sessions.runStarting([via.id]);
  // One command of the app's own: the agent is not forwarded to the via
  // host, whatever its switch says (the command needs no key).
  final client = await sessions.openRunClient(via, forwardAgent: false);
  final log = client.teamLog;
  try {
    if (log != null) {
      TeamSessionLogs.append(log, '[ZestSSH] ${gl10n.wolThroughLogLine}\r\n\$ $command\r\n');
    }
    void toLog(String text) {
      if (log != null) TeamSessionLogs.append(log, text);
    }

    final clock = Stopwatch()..start();
    // The app's own command (WolRemoteCommand.build): one line, made only of
    // a checked MAC address, IPv4 address and port.
    final session = await client.ssh.client.execute(command).timeout(kWakeThroughTimeout);
    final out = CommandOutput(session.stdout, kWakeThroughOutputKept, alsoTo: toLog);
    final err = CommandOutput(session.stderr, kWakeThroughOutputKept, alsoTo: toLog);
    // It reads nothing.
    unawaited(session.stdin.close());
    await Future.wait([out.ended, err.ended, session.done]).timeout(kWakeThroughTimeout - clock.elapsed);
    return WakeThroughRun(exitCode: session.exitCode, output: out.text, errors: err.text);
  } finally {
    if (log != null) {
      TeamSessionLogs.append(log, '\r\n');
      unawaited(TeamSessionLogs.end(log));
    }
    unawaited(client.ssh.disconnect());
  }
}
