import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/database/database.dart' show Identity;
import 'package:zestssh/features/orchards/certs/crate_authorities.dart' show authorityOfKey;
import 'package:zestssh/features/orchards/guardrails.dart' show isOrchardWriteRefused;
import 'package:zestssh/features/orchards/orchard_providers.dart' show activeOrchardProvider;
import 'package:zestssh/features/orchards/widgets/orchard_ui.dart' show crateDisplayName;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/identity_providers.dart' show identityCrudProvider;
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// Where [identity] is the key a vault's certificates are signed with, asks
/// first: its vault signs nothing without it. True where the delete may go
/// on to its own question (the person said so, or it is no such key).
Future<bool> confirmAuthorityKeyDelete(BuildContext context, WidgetRef ref, Identity identity) async {
  final authority = authorityOfKey(ref, identity);
  if (authority == null) return true;
  final l10n = AppLocalizations.of(context)!;
  final crate = ref.read(activeOrchardProvider).valueOrNull?.crates.where((c) => c.id == authority.crateId).firstOrNull;
  final sure = await ZestConfirmDialog.show(
    context,
    tone: ZestDialogTone.destructive,
    title: l10n.certAuthorityKeyDeleteTitle,
    body: l10n.certAuthorityKeyDeleteBody(crate == null ? l10n.crateUnnamed : crateDisplayName(crate, l10n)),
    confirmLabel: l10n.certAuthorityKeyDeleteConfirm,
  );
  return sure == true && context.mounted;
}

/// Deletes the key [id], once asked. Where it could not go it says why, as a
/// host's delete does: a team vault's refusal in the words every change
/// refused there uses, anything else with its details. True where the key
/// went.
Future<bool> deleteOneKey(BuildContext context, WidgetRef ref, String id) async {
  final l10n = AppLocalizations.of(context)!;
  try {
    await ref.read(identityCrudProvider).delete(id);
    return true;
  } catch (e) {
    if (context.mounted) {
      final refused = isOrchardWriteRefused(e);
      showTopSnackBar(context, refused ? l10n.orchardWriteNotAllowed : l10n.zestKeysNotDeleted,
          isError: true, details: refused ? null : '$e');
    }
    return false;
  }
}
