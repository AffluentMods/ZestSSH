import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';

/// One of a host's other sign-ins, as "Connect as" offers it (3.0, accounts
/// per host): [id] is what a session is told to sign in with (the sign-in's
/// [HostSignIn.token]: its key's id alone where it names no user of its
/// own), [username] the user it signs in as (its own, else its key's), and
/// [label] its key's name.
typedef HostAccountChoice = ({String id, String username, String label});

/// One entry of "Connect as": [id] as [HostAccountChoice.id]; [text] the
/// words ("Connect as postgres"); [detail] the key's name where [text] does
/// not say it, for a menu that has room for it beside the words.
typedef ConnectAsItem = ({String id, String text, String? detail});

/// The other sign-ins of the host [connectionId] in the space in view, in
/// their order, kept current: what a host's menu offers under "Connect as".
final hostAccountChoicesProvider =
    StreamProvider.autoDispose.family<List<HostAccountChoice>, String>((ref, connectionId) {
  final db = ref.watch(databaseProvider);
  // Read again whenever the host, its other keys or a key changes.
  return db
      .customSelect('SELECT 1', readsFrom: {db.hostAccounts, db.connections, db.identities})
      .watch()
      .asyncMap((_) => hostAccountChoicesIn(db, connectionId));
});

/// The other sign-ins of [connectionId] in [db], in their order: each whose
/// key is there.
Future<List<HostAccountChoice>> hostAccountChoicesIn(AppDatabase db, String connectionId) async {
  final signIns = await db.hostAccountsDao.otherSignInsOf(connectionId);
  if (signIns.isEmpty) return const [];
  final byId = {for (final i in await db.identitiesDao.getAll()) i.id: i};
  return [
    for (final s in signIns)
      if (byId[s.identityId] case final i?) (id: s.token, username: signInUserOf(s, i.username), label: i.label),
  ];
}

/// The other sign-ins of [connectionId] in the space in view, read once:
/// for a menu that reads them as it opens.
Future<List<HostAccountChoice>> hostAccountChoicesNow(WidgetRef ref, String connectionId) =>
    hostAccountChoicesIn(ref.read(databaseProvider), connectionId);

/// "Connect as" and the user, for each of [choices]: the sign-in by the
/// user it signs in as, and by its key's name as well where the user is not
/// enough to tell it from the host's default ([defaultUsername]) or from
/// another of them. Where the words do not name the key, [ConnectAsItem.detail]
/// does. Names are shown as recording mode shows them.
List<ConnectAsItem> connectAsItems(
  AppLocalizations l10n,
  WidgetRef ref,
  List<HostAccountChoice> choices, {
  String? defaultUsername,
}) {
  int sharing(String username) =>
      choices.where((c) => c.username == username).length + (defaultUsername == username ? 1 : 0);
  return [
    for (final c in choices)
      if (sharing(c.username) > 1)
        (
          id: c.id,
          text: l10n.hostConnectAs('${Redactable.username(c.username).displayIn(ref)} '
              '(${Redactable.keyName(c.label).displayIn(ref)})'),
          detail: null,
        )
      else
        (
          id: c.id,
          text: l10n.hostConnectAs(Redactable.username(c.username).displayIn(ref)),
          detail: Redactable.keyName(c.label).displayIn(ref),
        ),
  ];
}
