import 'package:zestssh/l10n/generated/app_localizations.dart';

/// The folders the starter snippets come in.
enum StarterFolder { system, docker, network, files }

extension StarterFolderName on StarterFolder {
  /// Its name in the person's language: the folder (category) a starter is
  /// saved in.
  String nameIn(AppLocalizations l10n) => switch (this) {
        StarterFolder.system => l10n.snippetsCatSystem,
        StarterFolder.docker => l10n.snippetsCatDocker,
        StarterFolder.network => l10n.snippetsCatNetwork,
        StarterFolder.files => l10n.snippetsCatFiles,
      };
}

/// The snippets an empty Snippets page offers to take, a few in each folder.
/// Each is the person's own once added (not a built-in one): renamed, changed
/// or deleted like any other.
enum StarterSnippet {
  diskUsage('df -h', StarterFolder.system, ticked: true),
  serviceLog(r'journalctl -u ${SERVICE} -f', StarterFolder.system, ticked: true),
  restartContainer(r'docker restart ${NAME}', StarterFolder.docker, ticked: true),
  containers('docker ps', StarterFolder.docker),
  listening('sudo ss -tlnp', StarterFolder.network),
  ping(r'ping -c 4 ${HOST}', StarterFolder.network),
  biggestFolders('du -sh * | sort -h | tail', StarterFolder.files),
  followFile(r'tail -f ${FILE}', StarterFolder.files);

  const StarterSnippet(this.command, this.folder, {this.ticked = false});

  /// What it runs.
  final String command;

  /// The folder it is saved in.
  final StarterFolder folder;

  /// Ticked before the person has touched the list.
  final bool ticked;

  String label(AppLocalizations l10n) => switch (this) {
        StarterSnippet.diskUsage => l10n.snippetsStarterDiskUsage,
        StarterSnippet.serviceLog => l10n.snippetsStarterServiceLog,
        StarterSnippet.restartContainer => l10n.snippetsStarterRestartContainer,
        StarterSnippet.containers => l10n.snippetsStarterContainers,
        StarterSnippet.listening => l10n.snippetsStarterListening,
        StarterSnippet.ping => l10n.snippetsStarterPing,
        StarterSnippet.biggestFolders => l10n.snippetsStarterBiggestFolders,
        StarterSnippet.followFile => l10n.snippetsStarterFollowFile,
      };
}

/// A snippet's name made from a command of the history: the command on one
/// line, cut at [max] characters.
String snippetLabelFromCommand(String command, {int max = 48}) {
  final line = command.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (line.length <= max) return line;
  return '${line.substring(0, max - 1).trimRight()}…';
}
