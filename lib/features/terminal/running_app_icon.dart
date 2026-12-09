import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';

/// Foreground program categories recognized from a session's terminal title.
enum RunningApp {
  vim,
  monitor,
  pager,
  tmux,
  docker,
  python,
  node,
  ssh,
  git,
}

/// A detected foreground program with its small icon and command name.
class RunningAppMatch {
  const RunningAppMatch({
    required this.app,
    required this.name,
    required this.icon,
  });

  final RunningApp app;

  /// Canonical command name shown as the tab icon's tooltip (never the raw title).
  final String name;

  final IconData icon;

  @override
  bool operator ==(Object other) =>
      other is RunningAppMatch && other.app == app && other.name == name && other.icon == icon;

  @override
  int get hashCode => Object.hash(app, name, icon);

  @override
  String toString() => 'RunningAppMatch($app, $name)';
}

/// Recognizes a foreground app from what the terminal already reported in its
/// OSC 0/2 title, or returns `null` when unclear. Never sends commands to the host.
RunningAppMatch? detectRunningApp(String? rawTitle) {
  if (rawTitle == null) return null;
  final title = rawTitle.trim();
  if (title.isEmpty) return null;

  // Vim / Neovim editor window titles often end with "- NVIM" or "- VIM".
  final editorSuffix = RegExp(r'(?:^|\s)-\s*(n?vim|gvim)\s*$', caseSensitive: false).firstMatch(title);
  if (editorSuffix != null) {
    final matched = editorSuffix.group(1)!.toLowerCase();
    return RunningAppMatch(
      app: RunningApp.vim,
      name: matched == 'nvim' ? 'nvim' : 'vim',
      icon: LucideIcons.fileCode,
    );
  }

  // Strip an optional "user@host:" or "[user@host]:" prompt prefix.
  var commandPart = title;
  final promptPrefix = RegExp(r'^\[?[^@\s/]+@[^\s:/]+\]?\s*:\s*(.*)$').firstMatch(commandPart);
  if (promptPrefix != null) {
    commandPart = promptPrefix.group(1)!.trim();
    if (commandPart.isEmpty) return null;
  }

  // Pure directory paths (e.g. "~/python" or "/var/lib/docker") are CWD prompts, not commands.
  if (commandPart.startsWith('~') || commandPart.startsWith('./') || commandPart.startsWith('../')) {
    return null;
  }

  final tokens = commandPart.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList(growable: false);
  if (tokens.isEmpty) return null;

  // Walk past common wrappers like sudo, doas, env, and VAR=value assignments.
  var index = 0;
  while (index < tokens.length) {
    final raw = tokens[index];
    final bare = _executableName(raw);
    if (bare == null) return null;
    if (bare == 'sudo' || bare == 'doas' || bare == 'env') {
      index++;
      // Skip wrapper flags (e.g. -E, -u root).
      while (index < tokens.length && tokens[index].startsWith('-')) {
        final flag = tokens[index];
        index++;
        if ((bare == 'sudo' || bare == 'doas') && (flag == '-u' || flag == '-g') && index < tokens.length) {
          index++;
        }
      }
      continue;
    }
    if (RegExp(r'^[A-Za-z_][A-Za-z0-9_]*=').hasMatch(raw)) {
      index++;
      continue;
    }
    return _matchExecutable(bare);
  }
  return null;
}

/// Extracts an executable name from [token], rejecting arbitrary directory paths
/// while still allowing standard binary paths like `/usr/bin/python3`.
String? _executableName(String token) {
  var cleaned = token.trim();
  // Strip trailing colon from titles like "tmux: 0:bash" or "htop:".
  if (cleaned.endsWith(':')) {
    cleaned = cleaned.substring(0, cleaned.length - 1);
  }
  if (cleaned.isEmpty) return null;
  if (cleaned.contains('/')) {
    final binPath = RegExp(r'^(?:/usr)?(?:/local)?/s?bin/([^/\s]+)$').firstMatch(cleaned);
    if (binPath == null) return null;
    cleaned = binPath.group(1)!;
  }
  return cleaned.toLowerCase();
}

RunningAppMatch? _matchExecutable(String exe) {
  switch (exe) {
    case 'vim':
    case 'vi':
      return const RunningAppMatch(app: RunningApp.vim, name: 'vim', icon: LucideIcons.fileCode);
    case 'nvim':
      return const RunningAppMatch(app: RunningApp.vim, name: 'nvim', icon: LucideIcons.fileCode);
    case 'htop':
      return const RunningAppMatch(app: RunningApp.monitor, name: 'htop', icon: LucideIcons.activity);
    case 'btop':
      return const RunningAppMatch(app: RunningApp.monitor, name: 'btop', icon: LucideIcons.activity);
    case 'top':
      return const RunningAppMatch(app: RunningApp.monitor, name: 'top', icon: LucideIcons.activity);
    case 'less':
      return const RunningAppMatch(app: RunningApp.pager, name: 'less', icon: LucideIcons.bookOpen);
    case 'man':
      return const RunningAppMatch(app: RunningApp.pager, name: 'man', icon: LucideIcons.bookOpen);
    case 'tmux':
      return const RunningAppMatch(app: RunningApp.tmux, name: 'tmux', icon: LucideIcons.layoutGrid);
    case 'docker':
    case 'docker-compose':
      return const RunningAppMatch(app: RunningApp.docker, name: 'docker', icon: LucideIcons.box);
    case 'python':
    case 'python3':
    case 'ipython':
      return const RunningAppMatch(app: RunningApp.python, name: 'python', icon: LucideIcons.code2);
    case 'node':
    case 'nodejs':
      return const RunningAppMatch(app: RunningApp.node, name: 'node', icon: LucideIcons.code);
    case 'npm':
    case 'bun':
    case 'deno':
      return RunningAppMatch(app: RunningApp.node, name: exe, icon: LucideIcons.code);
    case 'ssh':
      return const RunningAppMatch(app: RunningApp.ssh, name: 'ssh', icon: LucideIcons.network);
    case 'git':
      return const RunningAppMatch(app: RunningApp.git, name: 'git', icon: LucideIcons.gitBranch);
    default:
      if (RegExp(r'^python3\.\d+$').hasMatch(exe)) {
        return const RunningAppMatch(app: RunningApp.python, name: 'python', icon: LucideIcons.code2);
      }
      return null;
  }
}

/// The foreground app detected for [sessionId], or `null` when unknown or while
/// recording mode is active (so recording mode never reveals extra session details).
final runningAppForSessionProvider = Provider.family<RunningAppMatch?, String>((ref, sessionId) {
  if (ref.watch(recordingModeProvider)) return null;
  final title = ref.watch(terminalTitleProvider(sessionId));
  return detectRunningApp(title);
});
