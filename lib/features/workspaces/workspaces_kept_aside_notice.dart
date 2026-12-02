import 'package:flutter/widgets.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/saved_tab_groups_provider.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

/// Tells the person that saved workspaces that could not be read were kept
/// aside on this device, unchanged ([SavedWorkspacesKeptAside]), with Copy
/// details: what was wrong, how many, and where they are kept. Never their
/// content.
void showWorkspacesKeptAsideNotice(BuildContext context, SavedWorkspacesKeptAside notice) {
  showTopSnackBar(
    context,
    AppLocalizations.of(context)!.workspacesKeptAside,
    isWarning: true,
    duration: const Duration(seconds: 12),
    details: notice.details,
  );
}
