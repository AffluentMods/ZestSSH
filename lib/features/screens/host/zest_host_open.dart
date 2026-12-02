import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/database/daos/connections_dao.dart' show ConnectionWithDetails;
import 'package:zestssh/database/database.dart' show Connection;
import 'package:zestssh/features/screens/host/zest_host.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/automation_provider.dart' show automationServiceProvider;
import 'package:zestssh/providers/connection_providers.dart' show ConnectionCrudNotifier;
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart' show IdentityCrudNotifier;
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

/// "Find its screen" on an SSH host of the person's own (5.0, step 6.1): looks for the ZestSSH Host there
/// through SSH, as a command the person runs (signed in as they are, nothing asked of a run with nobody
/// there), keeps the screen it offers as a screen of the host (zest_host.dart) and opens it with [open].
/// Says what it found, or why not.
Future<void> findZestHostScreen(
  BuildContext context,
  WidgetRef ref,
  Connection ssh,
  void Function(ConnectionWithDetails screen) open,
) async {
  final l10n = AppLocalizations.of(context)!;
  final name = ssh.label.isNotEmpty ? ssh.label : ssh.host;
  showTopSnackBar(context, l10n.zestHostLooking(name), isInfo: true);
  final automation = ref.read(automationServiceProvider);
  var reached = false;
  Future<String?> run(String command) async {
    final r = await automation.executeCommand(connectionId: ssh.id, command: command, timeout: const Duration(seconds: 20));
    // A command that ran (whatever it said) means the computer was signed in to.
    if (r.exitCode != null) reached = true;
    return r.success && r.exitCode == 0 ? r.output : null;
  }

  final ZestHostInfo? info;
  try {
    info = await findZestHost(run);
  } on ZestHostFolderNotOwn {
    // Its folder may be another account's: nothing in it is followed (no screen is kept or opened).
    if (context.mounted) {
      showTopSnackBar(context, ErrorCodes.withCode(l10n.zestHostFolderNotOwn(name), ErrorCodes.zestHostFolderNotOwn),
          isWarning: true);
    }
    return;
  }
  if (!context.mounted) return;
  final screen = info?.preferred;
  if (info == null || screen == null) {
    showTopSnackBar(context, reached ? l10n.zestHostNotFound(name) : l10n.zestHostUnreachable(name), isWarning: true);
    return;
  }
  final password = await readZestHostSecret(run, info, screen);
  final db = ref.read(treeDatabaseProvider);
  final identities = IdentityCrudNotifier(
      db.identitiesDao, IdentitySecretStore.forDatabase(db, ref.read(secureStorageProvider)), db.connectionsDao);
  final id = await keepZestHostScreen(
    ssh: ssh,
    screen: screen,
    password: password,
    label: l10n.zestHostScreenName(name),
    connections: db.connectionsDao,
    connectionCrud: ConnectionCrudNotifier(db.connectionsDao, db.portForwardRulesDao, db.connectionTagsDao),
    identityCrud: identities,
    passwordOf: identities.getPassword,
  );
  final kept = (await db.connectionsDao.watchAllWithDetails().first).where((c) => c.connection.id == id).firstOrNull;
  if (kept == null || !context.mounted) return;
  open(kept);
}
