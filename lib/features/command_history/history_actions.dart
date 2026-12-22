/// What a recorded command can be used for again, on a computer's History
/// page and a phone's: run on its host or another, or kept as a snippet.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/command_history/history_table.dart';
import 'package:zestssh/features/hosts/host_list_layout.dart';
import 'package:zestssh/features/snippets/run_snippet.dart' show runCommandOnHost;
import 'package:zestssh/features/snippets/save_snippet.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/ui/screens/snippets/widgets/snippet_edit_dialog.dart';
import 'package:zestssh/ui/widgets/connection_picker_dialog.dart';

/// How the History page runs a command again on a host: the way a snippet
/// runs ([runCommandOnHost]: the risky-command check and its questions, in
/// the host's open session or in one opened to it), exactly as it was typed:
/// a `${...}` in it is part of the command, never a snippet's question. A
/// seam so a test can see what was asked for.
typedef HistoryRunOnHost = Future<bool> Function(
  BuildContext context,
  WidgetRef ref, {
  required ConnectionWithDetails host,
  required String command,
});

final historyRunOnHostProvider = Provider<HistoryRunOnHost>(
  (_) => (context, ref, {required host, required command}) =>
      runCommandOnHost(context, ref, host: host, command: command, literal: true),
);

/// The saved host [e] ran on, while it is still among the hosts.
ConnectionWithDetails? historyHostOf(WidgetRef ref, CommandHistoryEntry e) {
  final id = e.connectionId;
  if (id == null) return null;
  for (final c in ref.read(connectionsWithDetailsProvider).valueOrNull ?? const <ConnectionWithDetails>[]) {
    if (c.connection.id == id) return c;
  }
  return null;
}

/// The hosts [entries] name, for a host filter ([historyHostKey] to name): by
/// saved host where there is one, by the name it was recorded under
/// otherwise, by name.
List<MapEntry<String, String>> historyHostItems(List<CommandHistoryEntry> entries) {
  final hosts = <String, String>{};
  for (final e in entries) {
    final key = historyHostKey(e);
    final label = e.hostLabel;
    if (key != null && label != null && label.isNotEmpty) hosts.putIfAbsent(key, () => label);
  }
  return hosts.entries.toList()..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
}

/// The snippet editor, its command filled in with [e]'s; a snippet is
/// made when it is saved there.
Future<void> saveHistoryAsSnippet(BuildContext context, WidgetRef ref, CommandHistoryEntry e) async {
  if (ref.read(recordingModeProvider)) return;
  final result = await showSnippetEditDialog(
    context: context,
    existingCategories: ref.read(snippetCategoriesProvider),
    initialCommand: e.command,
  );
  if (result == null || !context.mounted) return;
  final crud = ref.read(snippetCrudProvider);
  await saveSnippetSaying(
    context,
    name: result.label,
    added: true,
    write: () => crud.create(
      label: result.label,
      command: result.command,
      category: result.category,
      confirmBeforeRun: result.confirmBeforeRun,
      metadata: result.metadata,
    ),
  );
}

/// Runs [e] again on the host it ran on; where that host is no longer
/// saved, on one picked ([runHistoryOn]).
Future<void> runHistoryOnItsHost(BuildContext context, WidgetRef ref, CommandHistoryEntry e) async {
  final host = historyHostOf(ref, e);
  if (host == null) return runHistoryOn(context, ref, e);
  await ref.read(historyRunOnHostProvider)(context, ref, host: host, command: e.command);
}

/// Runs [e] on a host picked in the host picker.
Future<void> runHistoryOn(BuildContext context, WidgetRef ref, CommandHistoryEntry e) async {
  final l10n = AppLocalizations.of(context)!;
  final picked = await ConnectionPickerDialog.show(context,
      title: l10n.histPageRunOnTitle, needsTerminal: true, place: HostListPlace.runSnippet);
  final host = picked.connection;
  if (host == null || !context.mounted) return;
  await ref.read(historyRunOnHostProvider)(context, ref, host: host, command: e.command);
}
