import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_pty/flutter_pty.dart';
import 'package:path_provider/path_provider.dart';
import 'package:zestssh/features/hosts/local_program.dart';
import 'package:zestssh/services/local_program_failure.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// Local Android shell implementation of [ShellService].
///
/// Opens `/system/bin/sh` on Android behind a REAL pseudo-terminal (via
/// `flutter_pty`, the forkpty-backed sibling to the vendored xterm), so the
/// shell has a controlling tty. That is the whole difference: interactive line
/// editing + history recall, tab completion, job control, Ctrl-C/Ctrl-Z
/// signals, live window resize, colour, and full-screen TUIs (vi / top / less)
/// all work - the same reasons the SSH terminal looks good, because a real PTY
/// sits behind it.
///
/// The previous pipe-based `Process.start('/system/bin/sh', ['-i'])` had none
/// of that: without a tty `isatty()` is false, so mksh never engaged its line
/// editor (arrow keys did nothing), Ctrl-C was a raw byte into a pipe rather
/// than a SIGINT, resize was a no-op, and TUIs rendered corrupted - hence
/// "barely useful".
///
/// Available on Android and on desktop (Windows / macOS / Linux) - each gets its
/// native shell (PowerShell, or the user's $SHELL). Not available on iOS, whose
/// sandbox forbids spawning processes. The UI must check [isAvailable] first.
class LocalShellService implements ShellService {
  /// [program]: what the host names to run (4.2); the defaults are the
  /// system's own shell, as every local shell was. [environment]: the
  /// variables its program starts with, over this device's own.
  LocalShellService({this.program = const LocalProgram(), this.environment = const {}});

  final LocalProgram program;
  final Map<String, String> environment;

  Pty? _pty;
  final _stdoutController = StreamController<Uint8List>.broadcast();
  final _stderrController = StreamController<Uint8List>.broadcast();
  final _connectionStateController = StreamController<bool>.broadcast();
  bool _isConnected = false;
  bool _disposed = false;

  // A PTY carries a window size from the moment it starts. Track the terminal's
  // size so a resize that lands before the pty exists is applied at start, and
  // later resizes go straight to the tty (TIOCSWINSZ).
  int _cols = 80;
  int _rows = 25;

  /// Whether local shell is available on this platform: Android + desktop, but
  /// NOT iOS (its sandbox forbids spawning processes).
  static bool get isAvailable => Platform.isAndroid || isDesktopPlatform;

  @override
  Future<void> connect() async {
    if (!isAvailable) throw const LocalProgramFailure(LocalProgramFailureKind.noneHere);
    if (!program.runsOnSystem()) {
      throw LocalProgramFailure(LocalProgramFailureKind.otherSystem, systems: program.runsOn);
    }

    AppLogger.info('Opening local shell (PTY)');

    String exe;
    List<String> args;
    String? workingDirectory;
    final env = <String, String>{...Platform.environment};

    if (Platform.isAndroid) {
      // Android's process env is near-empty and its CWD (`/`) is unreadable by
      // an app UID, so curate: a terminal type, UTF-8 locale, a prompt, a PATH
      // that reaches the toolbox, and a writable HOME/TMPDIR (the app docs dir).
      exe = '/system/bin/sh';
      args = ['-i'];
      env['TERM'] = 'xterm-256color';
      env['LANG'] = 'C.UTF-8';
      env['PS1'] = r'\w \$ ';
      final existingPath = env['PATH'];
      if (existingPath == null || existingPath.isEmpty) {
        env['PATH'] = '/system/bin:/system/xbin';
      } else if (!existingPath.split(':').contains('/system/bin')) {
        env['PATH'] = '$existingPath:/system/bin:/system/xbin';
      }
      try {
        final h = (await getApplicationDocumentsDirectory()).path;
        env['HOME'] = h;
        env.putIfAbsent('TMPDIR', () => h);
        workingDirectory = h; // '/' is unreadable; start in our own HOME.
      } catch (e) {
        AppLogger.warning('Local shell: could not resolve HOME dir: $e');
      }
    } else {
      // Desktop: use the platform's native shell and inherit the real
      // environment. Do NOT override HOME/PATH/PS1 - desktop shells load their
      // own profile/rc, and clobbering the prompt or paths would break them.
      env['TERM'] = 'xterm-256color';
      if (Platform.isWindows) {
        // Launch PowerShell by ABSOLUTE path, never the relative
        // "powershell.exe": a relative name lets Windows CreateProcess search
        // the launch/current directory ahead of System32, so a planted
        // powershell.exe could be run instead. Fall back to cmd via ComSpec if
        // the canonical PowerShell isn't present. -NoLogo suppresses the banner.
        final sysRoot = Platform.environment['SystemRoot'] ??
            Platform.environment['windir'] ??
            r'C:\Windows';
        final psPath =
            '$sysRoot\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
        if (File(psPath).existsSync()) {
          exe = psPath;
          args = ['-NoLogo'];
        } else {
          exe = Platform.environment['ComSpec'] ??
              '$sysRoot\\System32\\cmd.exe';
          args = const [];
        }
        workingDirectory = env['USERPROFILE'];
      } else {
        // macOS / Linux: honor the user's login shell so their aliases and
        // rc/profile load ('-il' = interactive login); sensible fallbacks.
        exe = unixLoginShell(env, macos: Platform.isMacOS);
        args = ['-il'];
        workingDirectory = env['HOME'];
      }
    }

    // What the host names in place of the system's shell (4.2): its
    // program, found here; its arguments (alone, they are the system
    // shell's); its folder, which must be one of this device; its variables.
    if (program.hasProgram) {
      final found = resolveLocalProgram(program.program, env);
      if (found == null) throw LocalProgramFailure(LocalProgramFailureKind.notFound, program: program.program);
      if (Platform.isWindows && isWindowsBatchFile(found)) {
        throw LocalProgramFailure(LocalProgramFailureKind.batchFile, program: program.program);
      }
      exe = found;
      args = program.argv;
    } else if (program.arguments.trim().isNotEmpty) {
      args = program.argv;
    }
    if (program.startIn.trim().isNotEmpty) {
      final folder = expandLocalHome(program.startIn.trim(), env);
      if (!Directory(folder).existsSync()) {
        throw LocalProgramFailure(LocalProgramFailureKind.folderMissing, folder: program.startIn.trim());
      }
      workingDirectory = folder;
    }
    // The host's variables go into the environment of what starts, for the
    // system's shell as for a program of the host's own: never typed into it,
    // where a value is read as code by the shell's own quoting rules
    // (PowerShell's and fish's are not sh's).
    env.addAll(environment);

    final pty = Pty.start(
      exe,
      arguments: args,
      environment: env,
      workingDirectory: workingDirectory,
      columns: _cols,
      rows: _rows,
    );
    _pty = pty;

    _isConnected = true;
    _connectionStateController.add(true);

    // A PTY multiplexes stdout AND stderr onto the single master stream - there
    // is no separate stderr to fan in, so the old stdout/stderr-merge hack is
    // gone.
    pty.output.listen(
      (data) {
        if (!_disposed) _stdoutController.add(data);
      },
      onDone: _onDisconnected,
      onError: (Object error) {
        AppLogger.error('Local shell output error', error);
        _onDisconnected();
      },
    );

    // The child exiting (`exit`, or Ctrl-D - which now delivers a real EOF
    // through the tty) ends the session so the tab closes instead of hanging.
    pty.exitCode.then((code) {
      AppLogger.info('Local shell exited (code $code)');
      _onDisconnected();
    });

    AppLogger.info('Local shell opened');
  }

  void _onDisconnected() {
    if (_isConnected) {
      _isConnected = false;
      if (!_connectionStateController.isClosed) {
        _connectionStateController.add(false);
      }
      AppLogger.info('Local shell closed');
    }
  }

  @override
  void write(Uint8List data) => _pty?.write(data);

  @override
  void resize(int width, int height) {
    if (width <= 0 || height <= 0) return;
    _cols = width;
    _rows = height;
    // flutter_pty's resize is (rows, columns); the [ShellService] contract is
    // (width = columns, height = rows).
    _pty?.resize(height, width);
  }

  @override
  Stream<Uint8List> get stdout => _stdoutController.stream;

  @override
  Stream<Uint8List> get stderr => _stderrController.stream;

  @override
  Future<void> disconnect() async {
    if (_disposed) return;
    _disposed = true;
    AppLogger.info('Closing local shell');
    try {
      _pty?.kill();
    } catch (_) {
      // Already exited - nothing to signal.
    }
    _onDisconnected();
    await _stdoutController.close();
    await _stderrController.close();
    await _connectionStateController.close();
  }

  @override
  bool get isConnected => _isConnected;

  // A local shell has no transport to "drop" - any exit is the process ending
  // (the user typed `exit` / Ctrl-D), which should close the tab like a clean
  // exit rather than offer a reconnect.
  @override
  bool get exitedCleanly => true;

  @override
  bool get isEncryptedSsh => false;

  @override
  Stream<bool> get connectionState => _connectionStateController.stream;
}

/// Whether [path] is a Windows batch file, which a local host does not start
/// ([LocalProgramFailureKind.batchFile]).
bool isWindowsBatchFile(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.bat') || lower.endsWith('.cmd');
}

/// [path] with a leading `~` put for the person's home folder, as a shell
/// would; anything else as it is.
String expandLocalHome(String path, Map<String, String> env) {
  if (path != '~' && !path.startsWith('~/') && !path.startsWith(r'~\')) return path;
  final home = env['HOME'] ?? env['USERPROFILE'];
  return home == null || home.isEmpty ? path : home + path.substring(1);
}

/// The shell a local session starts on macOS and Linux: the one [env]'s SHELL
/// names where that is a file, else the system's usual one (zsh on macOS,
/// bash on Linux) where that is one, else `/bin/sh`, which every such system
/// has. SHELL was taken as it stood: one that names a shell since removed
/// started nothing, and a system without bash (Alpine) and with no SHELL set
/// started nothing either.
///
/// [exists] says whether a file is there (a test's; the disk's by default).
String unixLoginShell(Map<String, String> env, {required bool macos, bool Function(String path)? exists}) {
  final isFile = exists ?? (String p) => File(p).existsSync();
  final named = env['SHELL'] ?? '';
  for (final shell in [if (named.isNotEmpty) named, macos ? '/bin/zsh' : '/bin/bash']) {
    if (isFile(shell)) return shell;
  }
  return '/bin/sh';
}

/// Where the program [name] is on this device, or null where it is not
/// (4.2). A name with a folder in it (a full path, `~/bin/tool`,
/// `.\tool.exe` is refused) is that file. A bare name is looked for in the
/// folders of [env]'s PATH that are full paths, in their order, and never in
/// the current folder: on Windows the system's own search looks there first,
/// so a program planted where the app was started from would run in the
/// place of the one meant. On Windows a name that does not end in one of
/// the endings of PATHEXT is tried with each of them: `python3.12` is
/// `python3.12.exe`, as the system's own search finds it, though `.12` looks
/// like an ending.
///
/// [exists] says whether a file is there (a test's; the disk's by default),
/// [windows] which system's rules apply.
String? resolveLocalProgram(String name, Map<String, String> env, {bool Function(String path)? exists, bool? windows}) {
  final onWindows = windows ?? Platform.isWindows;
  final isFile = exists ?? (String p) => File(p).existsSync();
  final wanted = name.trim();
  if (wanted.isEmpty) return null;
  String? value(String key) {
    if (!onWindows) return env[key];
    for (final e in env.entries) {
      if (e.key.toUpperCase() == key) return e.value;
    }
    return null;
  }

  var pathExt = [
    for (final e in (value('PATHEXT') ?? '').split(';'))
      if (e.trim().startsWith('.')) e.trim().toLowerCase(),
  ];
  if (pathExt.isEmpty) pathExt = const ['.com', '.exe', '.bat', '.cmd'];
  final endings = !onWindows || pathExt.any(wanted.toLowerCase().endsWith) ? const [''] : pathExt;
  String? first(String base) {
    for (final ending in endings) {
      if (isFile(base + ending)) return base + ending;
    }
    return null;
  }

  bool full(String p) => onWindows
      ? RegExp(r'^[A-Za-z]:[\\/]').hasMatch(p) || p.startsWith(r'\\')
      : p.startsWith('/');
  final hasFolder = wanted.contains('/') || (onWindows && wanted.contains(r'\'));
  if (hasFolder) {
    final path = expandLocalHome(wanted, env);
    // A path from the current folder would be whatever is there now.
    return full(path) ? first(path) : null;
  }
  final separator = onWindows ? ';' : ':';
  final slash = onWindows ? r'\' : '/';
  for (final folder in (value('PATH') ?? '').split(separator)) {
    final dir = folder.trim();
    if (dir.isEmpty || !full(dir)) continue;
    final found = first(dir.endsWith('/') || dir.endsWith(r'\') ? dir + wanted : dir + slash + wanted);
    if (found != null) return found;
  }
  return null;
}

