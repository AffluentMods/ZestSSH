import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/guardrails.dart' show OrchardAccessRefused;
import 'package:zestssh/features/orchards/spaces.dart' show TreeSpace;
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/run/run_client.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/automation_service.dart' show AutomationService;
import 'package:zestssh/services/fido/fido_key_pair.dart' show FidoSignInAborted;
import 'package:zestssh/services/fido/fido_words.dart' show fidoFailureCode;
import 'package:zestssh/services/hardware_token/os_agent_key_pair.dart' show AgentSignInAborted;
import 'package:zestssh/services/jump_host_failure.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/utils/error_translator.dart' as translator;

/// A script's sessions on the person's saved hosts (5.0, step 2): Personal only, the hosts
/// hosts.list gives (TreeScriptHosts), signed in as the app signs in to them for Run on hosts
/// (ActiveSessionsNotifier.openRunClient): the network the device is on, the jump hosts on the
/// way, compatibility mode, the saved key or password (never the agent forwarded); a
/// host's key that is new or changed, a password or a passphrase that is not saved, and a
/// server's own question asked of the person with the app's own questions. Then a terminal's
/// shell is opened, which no terminal on screen shows, and that is all the script gets: never
/// the credentials.
///
/// With nobody there ([unattended]: a workflow's Script step run by a schedule, a link or another
/// app), it signs in as such a run of a workflow's Command step does: only with keys allowed for
/// unattended runs, on the way and at the host, and what it would ask anyone stops it.
///
/// It is also how automation signs in for its own commands (5.0, step 4.3: [signIn], a workflow's
/// Command and Snippet steps, Run on…, a link's, another app's and a schedule's commands,
/// AutomationService through automationServiceProvider): one place for the sign-in to a saved host
/// that no terminal shows, in your Tree whatever space is on screen, the jump hosts and the network
/// as a session goes ([_open], ActiveSessionsNotifier.openRunClient), and the rule for a run with
/// nobody there; and [keyNotAllowedUnattended], the check of a key before anything is opened.
class SavedHostScriptConnector implements ScriptConnector {
  SavedHostScriptConnector({required this.db, required this.sessions, this.unattended = false});

  /// Your Tree's database: where hosts.list reads the hosts from.
  final AppDatabase db;
  final ActiveSessionsNotifier sessions;
  final bool unattended;

  /// Signs in to [connection] in your Tree, as a session to it would be: [withShell] for a shell
  /// (a script's session) or none (a task's command, over its own channel).
  Future<RunClient> _open(
    Connection connection, {
    required bool withShell,
    required bool forwardAgent,
    ConnectionLogCallback? onLog,
    bool Function()? ended,
    void Function(SshService ssh)? beforeConnect,
  }) =>
      sessions.openRunClient(connection,
          space: const TreeSpace(),
          withShell: withShell,
          ended: ended,
          beforeConnect: beforeConnect,
          forwardAgent: forwardAgent,
          onLog: onLog,
          unattended: unattended);

  @override
  Future<ShellService> connect(ScriptHostInfo host, {bool Function()? ended, void Function(ShellService shell)? listen}) async {
    final connection = await db.connectionsDao.getById(host.id);
    if (connection == null) throw const ScriptConnectFailure('connect_failed', 'host_not_saved');
    try {
      // The agent is not forwarded to a script's session, whatever the host says (the second
      // review: a script has no use for it, and the host could use your keys while it runs).
      final run = await _open(connection, withShell: true, forwardAgent: false, ended: ended, beforeConnect: listen);
      return run.ssh;
    } catch (e) {
      throw scriptConnectFailureOf(e);
    }
  }

  /// Signs in to [connection] for one of automation's commands (AutomationService's TaskSignIn):
  /// no shell (the command has its own channel), the agent as the host says, [onLog] told how far it
  /// has come. What it throws is the sign-in's own, which the task says as a session would.
  Future<SshService> signIn(Connection connection, {ConnectionLogCallback? onLog}) async =>
      (await _open(connection, withShell: false, forwardAgent: true, onLog: onLog)).ssh;
}

/// The first of [hostIds] whose key is not allowed unattended runs (AutomationService.unattendedBlocked),
/// or null where each one's is (or it has no saved key, which its sign-in then judges). What a run
/// with nobody there checks before it opens anything: a workflow's Script step for every host of its
/// plan, automation's open for its host, for a refusal that names the key.
Future<Identity?> keyNotAllowedUnattended(AppDatabase db, List<String> hostIds) async {
  for (final hostId in hostIds) {
    final host = await db.connectionsDao.getById(hostId);
    final keyId = host?.identityId;
    if (keyId == null) continue;
    final key = await db.identitiesDao.getById(keyId);
    if (key != null && AutomationService.unattendedBlocked(unattended: true, allowUnattended: key.allowUnattended)) {
      return key;
    }
  }
  return null;
}

/// Why a sign-in failed, as a script may read it: connect_failed, a word for the kind of failure,
/// and the app's ZS code where a terminal shows one for the same failure (a security key that did
/// not sign, an agent's pipe served by another account's program). Never the failure's own text: a
/// server's words (a hostile one could say back a password it was sent) or a library's.
///
/// A terminal says an SSH failure by its kind (ConnectionError.translate), as this does.
ScriptConnectFailure scriptConnectFailureOf(Object e) {
  String reason;
  if (e is ConnectionCancelledException) {
    reason = 'cancelled';
  } else if (hostKeyNotAccepted(e) != null) {
    reason = 'host_key_not_accepted';
  } else if (e is HostSkippedOnNetworkException) {
    reason = 'skipped_on_this_network';
  } else if (e is HostRouteRefused) {
    reason = 'route_not_followed';
  } else if (e is JumpHostFailure || e is JumpHostEndedOnTheWay) {
    reason = 'jump_host_failed';
  } else if (e is OrchardAccessRefused) {
    reason = 'not_allowed';
  } else if (e is SSHAuthFailedException) {
    // The app's own words for a sign-in it could not try (a key not on this device, a host that
    // gives files only, a question nobody answered).
    reason = 'sign_in_not_possible';
  } else {
    final type = translator.ConnectionError.translate(connectionFailureText(e)).type;
    reason = type == translator.ConnectionErrorType.saidByApp ? 'failed' : _snake(type.name);
  }
  return ScriptConnectFailure('connect_failed', reason, zsCode: _zsCodeOf(e)?.code);
}

/// The code a terminal shows for [e], where it shows one (connectionFailureText).
ErrorCode? _zsCodeOf(Object e) => switch (e) {
      AgentSignInAborted(pipeNotYours: true) => ErrorCodes.agentPipeNotYours,
      FidoSignInAborted(:final failure) => fidoFailureCode(failure.kind),
      HostRouteRefused(:final code) => code,
      _ => null,
    };

String _snake(String camel) => camel.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');
