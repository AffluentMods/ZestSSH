import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/host_scope.dart' show ScopedHostDirectory;
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_file_grant.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/utils/command_text.dart';

/// UI/test delegate for `crt.Dialog.*` calls.
abstract interface class CrtDialogHandler {
  Future<int> messageBox(String message, {required String title, required int buttons});

  Future<String> prompt(
    String message, {
    required String title,
    required String defaultValue,
    required bool isPassword,
  });

  Future<String> fileOpenDialog({
    required String title,
    required String buttonLabel,
    required String defaultFilename,
    required String filter,
  });

  /// Optional hook called when the script run is stopped while a dialog is open.
  void cancelPending() {}
}

/// Optional clipboard handler for `crt.Clipboard`. Disabled when null (default safe mode).
abstract interface class CrtClipboardHandler {
  Future<String> getText();
  Future<void> setText(String text);
}

/// A deterministic in-memory [CrtDialogHandler] for headless runs and automated tests.
class RecordingCrtDialogHandler implements CrtDialogHandler {
  RecordingCrtDialogHandler({
    this.defaultButton = 1, // IDOK
    this.promptAnswers = const [],
    this.fileOpenAnswer = '',
  });

  final int defaultButton;
  final List<String> promptAnswers;
  final String fileOpenAnswer;

  var _promptIndex = 0;

  /// Recorded non-sensitive dialog calls (password prompt answers are NEVER recorded).
  final log = <Map<String, Object?>>[];

  @override
  Future<int> messageBox(String message, {required String title, required int buttons}) async {
    log.add({'kind': 'messageBox', 'title': title, 'message': message, 'buttons': buttons});
    return defaultButton;
  }

  @override
  Future<String> prompt(
    String message, {
    required String title,
    required String defaultValue,
    required bool isPassword,
  }) async {
    final answer = _promptIndex < promptAnswers.length ? promptAnswers[_promptIndex++] : defaultValue;
    log.add({
      'kind': 'prompt',
      'title': title,
      'message': message,
      'isPassword': isPassword,
      'answer': isPassword ? kScriptSecretMask : answer,
    });
    return answer;
  }

  @override
  Future<String> fileOpenDialog({
    required String title,
    required String buttonLabel,
    required String defaultFilename,
    required String filter,
  }) async {
    log.add({
      'kind': 'fileOpenDialog',
      'title': title,
      'defaultFilename': defaultFilename,
    });
    return fileOpenAnswer;
  }

  @override
  void cancelPending() {}
}

/// A [ScriptHost] that serves BOTH standard `zest.*` calls (delegated to [inner]) AND
/// SecureCRT `crt.*` + JScript `fso.*` calls, with shared [ScriptFileGrant] security,
/// [ScriptApprovals] plan & per-command gates, password-prompt redaction, continuous logging,
/// and immediate Stop/disconnect invalidation.
class CrtScriptHost implements ScriptHost, ScriptRedactingHost {
  CrtScriptHost({
    required this.hosts,
    required this.connector,
    this.inner,
    this.approvals,
    this.attachedShell,
    this.attachedHost,
    this.onAttachedSend,
    this.fileGrant,
    this.dialogs,
    this.clipboard,
    this.arguments = const [],
    this.scriptFullName = '',
    this.version = '6.0.0 (ZestSSH)',
    this.byAiApp = false,
    this.attachedScreen,
    this.attachedAllowed,
    ScriptSessionSlots? slots,
  }) : _slots = slots ?? ScriptSessionSlots() {
    if (attachedShell != null) {
      final text = _newText(attachedHost);
      final seen = attachedScreen?.call();
      if (seen != null) text.seedScreen(seen);
      text.attach(attachedShell!);
      _sessions['tab1'] = _CrtSessionState(
        id: 'tab1',
        text: text,
        host: attachedHost,
        ownedByScript: false,
      );
      _initialSessionId = 'tab1';
    }
  }

  final ScriptHostDirectory hosts;
  final ScriptConnector connector;
  final ScriptHost? inner;
  final ScriptApprovals? approvals;
  final ShellService? attachedShell;
  final ScriptHostInfo? attachedHost;

  /// Required door callback (`ActiveSessionsNotifier.sendInput`) used when driving an attached
  /// on-screen session (`ownedByScript == false`) so user-initiated vs remote-closed tracking,
  /// session/team logs, and files-only/remote-screen refusals are enforced. Attached sessions with
  /// no callback are refused instead of falling back to a direct shell write.
  final bool Function(Uint8List bytes)? onAttachedSend;
  final ScriptFileGrant? fileGrant;
  final CrtDialogHandler? dialogs;
  final CrtClipboardHandler? clipboard;
  final List<String> arguments;
  final String scriptFullName;
  final String version;
  final bool byAiApp;

  /// What the terminal of the attached session shows: its text and cursor when the run starts, and its
  /// size whenever the script reads the screen.
  final ScriptScreen Function()? attachedScreen;

  /// Whether the run may still use the attached session's host (the script's scope, read at every call).
  /// None: it may.
  final Future<bool> Function()? attachedAllowed;

  /// The places of the run's sessions, shared with its zest.* sessions.
  final ScriptSessionSlots _slots;

  ScriptSessionText _newText(ScriptHostInfo? host) =>
      ScriptSessionText(host: host, secrets: _redactedSecrets, keepReturns: true, withScreen: true);

  final _sessions = <String, _CrtSessionState>{};

  /// The passwords the person gave the script, with those its zest.* sessions typed: one set for the run, so that
  /// none of its sessions, questions or notes shows one the other half of it was given.
  late final Set<String> _redactedSecrets = switch (inner) {
    final SshScriptHost zest => zest.typedSecrets,
    _ => <String>{},
  };
  final _sleeps = <Completer<void>>{};
  final _stopSignal = Completer<void>();
  var _nextId = 1;
  var _ended = false;
  var _quitRequested = false;
  String? _initialSessionId;

  /// True if the script invoked `crt.Quit()` to end cleanly.
  bool get quitRequested => _quitRequested;

  /// Returns all redacted secrets collected from `crt.Dialog.Prompt(..., true)` (for tests).
  Set<String> get redactedSecretsForTesting => Set.unmodifiable(_redactedSecrets);

  /// Updates the attached or named session's terminal grid geometry on resize.
  void resizeSession(String sessionId, int rows, int cols) {
    _sessions[sessionId]?.text.resizeScreen(rows, cols);
  }

  @override
  String redactText(String text) => maskScriptSecrets(text, _redactedSecrets, mask: '[redacted]');

  Future<T> _awaitDialog<T>(Future<T> future) {
    if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');
    return Future.any<T>([
      future,
      _stopSignal.future.then<T>((_) => throw const ScriptCallError('stopped', 'The run has stopped.')),
    ]);
  }

  /// The session [id] of a call, open and its host still among the hosts the run may use: read again at every
  /// call, as the zest.* calls have it (SshScriptHost). A host the scope no longer lets in has its session
  /// closed (one the script did not open is let go of), and the call is refused.
  Future<_CrtSessionState> _scoped(ScriptCall call, String id, ScriptCallNote? note) async {
    final st = _requireSession(id);
    final host = st.host;
    note
      ?..hostId = host?.id
      ..hostName = host?.name;
    bool allowed;
    if (st.ownedByScript) {
      final dir = hosts;
      allowed = dir is! ScopedHostDirectory || host == null || (await dir.list()).any((h) => h.id == host.id);
    } else {
      allowed = await (attachedAllowed?.call() ?? Future.value(true));
    }
    if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');
    if (!allowed) {
      if (identical(_sessions[id], st)) _sessions.remove(id);
      await (st.ownedByScript ? st.text.close() : st.text.detach());
      throw ScriptCallError('out_of_scope', '${call.signature}: ${host?.name ?? 'that host'} is not among the hosts this '
          'script may use.');
    }
    if (!identical(_sessions[id], st)) throw const ScriptCallError('unknown_session', 'No active session (closed?).');
    return st;
  }

  /// [st] just before something is typed into it: the run going, the session open, its host in scope.
  Future<void> _stillOpen(ScriptCall call, _CrtSessionState st, ScriptCallNote? note) async {
    final now = await _scoped(call, st.id, note);
    if (!identical(now, st) || !st.text.isOpen) {
      throw const ScriptCallError('__zest_session_lost', 'The session disconnected.');
    }
  }

  /// Types [text] (each line end in it an Enter) into the session of a send, once it may be: checked, asked
  /// about and kept in the record as a zest.* send is (SshScriptHost, session.send).
  Future<void> _send(ScriptCall call, String sessionId, String text, ScriptCallNote? note) async {
    if (byAiApp) {
      final hidden = hiddenCharInScriptSend(text);
      if (hidden != null) throw ScriptCallError('bad_argument', '${call.signature}: $hidden');
    }
    if (note?.recordFull ?? false) {
      throw ScriptCallError('limit', "${call.signature}: the run's record keeps $kScriptRecordSentKept characters "
          'of what is typed at most.');
    }
    final st = await _scoped(call, sessionId, note);
    await st.text.inWriteTurn(() async {
      await _stillOpen(call, st, note);
      // A password the person gave the script (crt.Dialog.Prompt) is shown and kept as its mask, as the plan
      // showed it; what is really typed is what is checked.
      final pending = st.text.pendingLine;
      final shown = maskScriptTyped(pending, text, _redactedSecrets);
      if (scriptLineAfter(pending.length, text) == null) {
        throw ScriptCallError('limit', '${call.signature}: ${scriptLineTooLong(pending.length, text)}');
      }
      final gate = approvals;
      if (gate != null) {
        final hostName = st.host?.name ?? '';
        final verdict = await gate.allow(
          hostId: st.host?.id ?? '',
          hostName: hostName,
          hostAddress: st.host?.address ?? '',
          text: shown.text,
          checkText: shown.pending + shown.text,
          exact: (line: pending + text, text: text),
          runs: false,
          onScreen: !st.ownedByScript,
          note: note,
        );
        if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');
        if (verdict == ScriptAllow.notInPlan) {
          throw ScriptCallError('not_in_plan', '${call.signature}: the plan you approved sends nothing; nothing was typed.');
        }
        if (verdict == ScriptAllow.no) {
          throw ScriptCallError('refused', '${call.signature}: not allowed on $hostName; nothing was typed.');
        }
        // Closed, or its host taken out of the run's hosts, while it was asked about.
        await _stillOpen(call, st, note);
      }
      final typed = CommandText.typed(text);
      if (shown.text != text) {
        st.text.secretTyped();
        note?.notKept = ScriptNotKept.looksSecret;
      } else {
        st.text.typed(typed, note);
      }
      _writeToSession(st, Uint8List.fromList(utf8.encode(typed)));
      st.text.pendingLine = afterLastEnter(pending + text);
    });
  }

  /// Who shows a dialog of the script: refused in a run an AI app started, and where nobody is there.
  CrtDialogHandler _dialogs(ScriptCall call) {
    if (byAiApp) {
      throw ScriptCallError('blocked', '${call.signature}: a run an AI app started shows no dialogs.');
    }
    final handler = dialogs;
    if (handler == null) {
      throw ScriptCallError('not_supported', '${call.signature}: dialogs are shown only in a run you start from ZestSSH '
          'yourself.');
    }
    return handler;
  }

  @override
  Future<Object?> call(ScriptCall call, Map<String, Object?> arguments, [ScriptCallNote? note]) async {
    if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');
    final name = call.name;
    if (name.startsWith('crt.')) {
      return _handleCrt(call, arguments, note);
    }
    if (name.startsWith('fso.')) {
      return _handleFso(call, arguments);
    }
    if (inner != null) {
      return inner!.call(call, arguments, note);
    }
    throw ScriptCallError('not_supported', '${call.signature}: not handled by this host.');
  }

  Future<Object?> _handleCrt(ScriptCall call, Map<String, Object?> args, ScriptCallNote? note) async {
    switch (call.name) {
      case 'crt.init':
        return {
          'session': _initialSessionId ?? '',
          'arguments': arguments,
          'scriptFullName': scriptFullName,
          'version': version,
        };

      case 'crt.sleep':
        final ms = args['ms'] as int;
        if (ms <= 0) return null;
        final c = Completer<void>();
        _sleeps.add(c);
        final timer = Timer(Duration(milliseconds: ms), () {
          if (!c.isCompleted) c.complete();
        });
        try {
          await c.future;
        } finally {
          timer.cancel();
          _sleeps.remove(c);
        }
        return null;

      case 'crt.quit':
        _quitRequested = true;
        throw const ScriptCallError('__zest_clean_quit', 'Script exited cleanly.');

      case 'crt.dialog.messageBox':
        final handler = _dialogs(call);
        final buttons = (args['buttons'] as int?) ?? 0;
        final refused = crtMessageBoxRefused(buttons);
        if (refused != null) throw ScriptCallError('not_supported', '${call.signature}: $refused');
        return _awaitDialog(handler.messageBox(
          maskScriptSecrets(args['message'] as String, _redactedSecrets),
          title: maskScriptSecrets((args['title'] as String?) ?? '', _redactedSecrets),
          buttons: buttons,
        ));

      case 'crt.dialog.prompt':
        final handler = _dialogs(call);
        final isPassword = (args['isPassword'] as bool?) ?? false;
        final given = (args['defaultValue'] as String?) ?? '';
        final value = await _awaitDialog(handler.prompt(
          maskScriptSecrets(args['message'] as String, _redactedSecrets),
          title: maskScriptSecrets((args['title'] as String?) ?? '', _redactedSecrets),
          // (A password typed before is not put on screen as the answer of a plain question.)
          defaultValue: isPassword || maskScriptSecrets(given, _redactedSecrets) == given ? given : '',
          isPassword: isPassword,
        ));
        if (isPassword && value.isNotEmpty) {
          _redactedSecrets.add(value);
          // Mark note so the run record never retains the password.
          note?.notKept = ScriptNotKept.looksSecret;
        }
        return value;

      case 'crt.dialog.fileOpenDialog':
        // Files are not given to scripts yet: only a run with a folder of its own (a test's) picks from it.
        if (fileGrant == null) {
          throw ScriptCallError('not_supported', '${call.signature}: scripts are given no files yet.');
        }
        final handler = _dialogs(call);
        final picked = await _awaitDialog(handler.fileOpenDialog(
          title: (args['title'] as String?) ?? '',
          buttonLabel: (args['buttonLabel'] as String?) ?? '',
          defaultFilename: (args['defaultFilename'] as String?) ?? '',
          filter: (args['filter'] as String?) ?? '',
        ));
        if (picked.isNotEmpty && fileGrant != null) {
          // Validate picked path stays within granted folder.
          fileGrant!.resolveFile(picked, forWrite: false);
        }
        return picked;

      case 'crt.clipboard.get':
        if (clipboard == null) {
          throw const ScriptCallError(
            'permission_denied',
            'crt.Clipboard access is disabled for this script run.',
          );
        }
        return clipboard!.getText();

      case 'crt.clipboard.set':
        if (clipboard == null) {
          throw const ScriptCallError(
            'permission_denied',
            'crt.Clipboard access is disabled for this script run.',
          );
        }
        await clipboard!.setText(args['text'] as String);
        return null;

      case 'crt.session.connect':
        return _connectSession(call, args['spec'] as String, note);

      case 'crt.session.disconnect':
        final st = _requireSession(args['session'] as String);
        // One that was open before the script (its person's, on screen) is not the script's to close.
        if (!st.ownedByScript) throw ScriptCallError('refused', crtNotOurs(call));
        note
          ?..hostId = st.host?.id
          ..hostName = st.host?.name;
        _sessions.remove(st.id);
        await st.text.close();
        return null;

      case 'crt.session.info':
        final st = _sessions[args['session'] as String];
        if (st == null) {
          return {
            'connected': false,
            'hostname': '',
            'port': 0,
            'username': '',
            'logging': false,
            'logFileName': '',
            'path': '',
            'remoteAddress': '',
          };
        }
        return {
          'connected': st.text.isOpen && st.text.shell.isConnected,
          'hostname': st.host?.name ?? '',
          'port': st.host?.port ?? 22,
          'username': st.host?.user ?? '',
          'logging': st.logging,
          'logFileName': st.logFileName ?? '',
          'path': st.host?.name ?? '',
          'remoteAddress': st.host?.address ?? '',
        };

      case 'crt.session.setLogFileName':
        final st = _requireSession(args['session'] as String);
        final grant = _requireFileGrant('crt.Session.LogFileName');
        final path = args['path'] as String;
        final resolved = grant.resolveFile(path, forWrite: true);
        st.logFileName = resolved.path;
        return resolved.path;

      case 'crt.session.log':
        final st = _requireSession(args['session'] as String);
        final enable = args['enable'] as bool;
        final append = (args['append'] as bool?) ?? false;
        if (!enable) {
          st.logging = false;
          st.text.onOutputChunk = null;
          return false;
        }
        final grant = _requireFileGrant('crt.Session.Log');
        final path = st.logFileName;
        if (path == null || path.isEmpty) {
          throw const ScriptCallError(
            'bad_argument',
            'crt.Session.Log(true): set crt.Session.LogFileName first.',
          );
        }
        // Initialize log file (truncate or append) and attach live chunk listener so subsequent
        // output streams continuously into the log file until crt.Session.Log(false) or run end.
        final snapshot = st.text.lastLines(2000);
        grant.writeText(path, snapshot.isEmpty ? '' : '$snapshot\n', append: append);
        st.logging = true;
        st.text.onOutputChunk = (chunk) {
          if (!st.logging || _ended) return;
          try {
            grant.writeText(path, redactText(chunk), append: true);
          } catch (_) {
            // Stop logging on write limit / disk error without crashing stdout listener.
            st.logging = false;
            st.text.onOutputChunk = null;
          }
        };
        return true;

      case 'crt.screen.send':
        await _send(call, args['session'] as String, args['text'] as String, note);
        return null;

      case 'crt.screen.sendSpecial':
        await _send(call, args['session'] as String, crtSpecialKeyTyped(args['name'] as String), note);
        return null;

      case 'crt.screen.waitForString':
        final st = await _scoped(call, args['session'] as String, note);
        final ms = (args['timeoutMs'] as int?) ?? 0;
        final res = await st.text.waitForAny(
          [args['text'] as String],
          timeout: ms > 0 ? Duration(milliseconds: ms) : null,
          ignoreCase: (args['ignoreCase'] as bool?) ?? false,
          synchronous: (args['synchronous'] as bool?) ?? false,
          ignoreEscape: (args['ignoreEscape'] as bool?) ?? true,
          failOnDisconnect: true,
        );
        // (What came while it waited is given only where the host is still the run's.)
        await _scoped(call, st.id, note);
        return {
          'matched': res['matched'] == true,
          'timedOut': res['timedOut'] == true,
        };

      case 'crt.screen.waitForStrings':
        final st = await _scoped(call, args['session'] as String, note);
        final list = _decodeStringList(args['patternsJson'] as String, 'crt.Screen.WaitForStrings');
        final ms = (args['timeoutMs'] as int?) ?? 0;
        final res = await st.text.waitForAny(
          list,
          timeout: ms > 0 ? Duration(milliseconds: ms) : null,
          ignoreCase: (args['ignoreCase'] as bool?) ?? false,
          synchronous: (args['synchronous'] as bool?) ?? false,
          ignoreEscape: (args['ignoreEscape'] as bool?) ?? true,
          failOnDisconnect: true,
        );
        // (What came while it waited is given only where the host is still the run's.)
        await _scoped(call, st.id, note);
        return {
          'index': res['index'] as int,
          'match': res['match'] as String,
          'timedOut': res['timedOut'] == true,
        };

      case 'crt.screen.readString':
        final st = await _scoped(call, args['session'] as String, note);
        final list = _decodeStringList(args['patternsJson'] as String, 'crt.Screen.ReadString');
        final ms = (args['timeoutMs'] as int?) ?? 0;
        final res = await st.text.waitForAny(
          list,
          timeout: ms > 0 ? Duration(milliseconds: ms) : null,
          ignoreCase: (args['ignoreCase'] as bool?) ?? false,
          synchronous: (args['synchronous'] as bool?) ?? false,
          ignoreEscape: (args['ignoreEscape'] as bool?) ?? true,
          failOnDisconnect: true,
        );
        // (What came while it waited is given only where the host is still the run's.)
        await _scoped(call, st.id, note);
        return {
          'text': res['before'] as String,
          'matchIndex': res['index'] as int,
          'timedOut': res['timedOut'] == true,
        };

      case 'crt.screen.waitForCursor':
        final st = await _scoped(call, args['session'] as String, note);
        final ms = (args['timeoutMs'] as int?) ?? 5000;
        final moved = await st.text.waitForCursor(Duration(milliseconds: ms), failOnDisconnect: true);
        await _scoped(call, st.id, note);
        return moved;

      case 'crt.screen.get':
        final st = await _scoped(call, args['session'] as String, note);
        _screenSize(st);
        return st.text.getScreenRect(
          args['row1'] as int,
          args['col1'] as int,
          args['row2'] as int,
          args['col2'] as int,
          lineEnds: args['lineEnds'] == true ? '\r\n' : '',
        );

      case 'crt.screen.clear':
        final st = await _scoped(call, args['session'] as String, note);
        st.text.advanceMarkToEnd();
        return null;

      case 'crt.screen.info':
        final st = await _scoped(call, args['session'] as String, note);
        _screenSize(st);
        return {
          'rows': st.text.screenRows,
          'columns': st.text.screenColumns,
          'currentRow': st.text.currentRow,
          'currentColumn': st.text.currentColumn,
        };
    }
    throw ScriptCallError('not_supported', '${call.signature}: not supported.');
  }

  Future<Object?> _connectSession(ScriptCall call, String specRaw, ScriptCallNote? note) async {
    final match = await resolveCrtConnect(hosts, specRaw);
    if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');
    final text = await openScriptSession(call, match,
        connector: connector,
        slots: _slots,
        ended: () => _ended,
        text: () => _newText(match),
        approvals: approvals,
        note: note);
    // As large as the screen the script reads.
    text.shell.resize(text.screenColumns, text.screenRows);
    final id = 'crt${++_nextId}';
    _sessions[id] = _CrtSessionState(
      id: id,
      text: text,
      host: match,
      ownedByScript: true,
    );
    return {
      'session': id,
      'hostname': match.name,
      'port': match.port,
      'username': match.user ?? '',
      'connected': true,
      'path': match.name,
    };
  }

  Object? _handleFso(ScriptCall call, Map<String, Object?> args) {
    final grant = _requireFileGrant(call.signature);
    switch (call.name) {
      case 'fso.readText':
        return grant.readText(args['path'] as String);
      case 'fso.writeText':
        return grant.writeText(
          args['path'] as String,
          args['text'] as String,
          append: (args['append'] as bool?) ?? false,
          createParents: (args['createParents'] as bool?) ?? false,
        );
      case 'fso.fileExists':
        return grant.fileExists(args['path'] as String);
      case 'fso.folderExists':
        return grant.folderExists(args['path'] as String);
      case 'fso.createFolder':
        grant.createFolder(args['path'] as String);
        return null;
      case 'fso.deleteFile':
        grant.deleteFile(args['path'] as String);
        return null;
      case 'fso.listDirectory':
        return grant.listDirectory(args['path'] as String);
    }
    throw ScriptCallError('not_supported', '${call.signature}: not supported.');
  }

  /// The attached session's screen is as large as its terminal is now.
  void _screenSize(_CrtSessionState st) {
    if (st.ownedByScript) return;
    final seen = attachedScreen?.call();
    if (seen != null) st.text.resizeScreen(seen.rows, seen.columns);
  }

  ScriptFileGrant _requireFileGrant(String where) {
    final g = fileGrant;
    if (g == null) {
      throw ScriptCallError(
        'permission_denied',
        '$where: this script run has no granted folder. Grant a folder before accessing files.',
      );
    }
    return g;
  }

  _CrtSessionState _requireSession(String id) {
    final st = _sessions[id];
    if (st == null) {
      throw const ScriptCallError('unknown_session', 'No active session (closed?).');
    }
    return st;
  }

  List<String> _decodeStringList(String jsonText, String where) {
    final decoded = jsonDecode(jsonText);
    if (decoded is! List) {
      throw ScriptCallError('bad_argument', '$where: patterns must be a list of strings.');
    }
    return [for (final item in decoded) '$item'];
  }

  @override
  void stop() {
    _ended = true;
    if (!_stopSignal.isCompleted) _stopSignal.complete();
    dialogs?.cancelPending();
    approvals?.stop();
    inner?.stop();
    for (final c in _sleeps.toList()) {
      if (!c.isCompleted) c.completeError(const ScriptCallError('stopped', 'The run has stopped.'));
    }
    for (final st in _sessions.values.toList()) {
      st.logging = false;
      st.text.onOutputChunk = null;
      st.text.abortWaits();
    }
  }

  void _writeToSession(_CrtSessionState st, Uint8List bytes) {
    if (!st.ownedByScript) {
      final send = onAttachedSend;
      if (send == null) {
        throw const ScriptCallError(
          'refused',
          'Cannot send to an attached on-screen session without ActiveSessionsNotifier.sendInput.',
        );
      }
      if (!send(bytes)) {
        throw const ScriptCallError(
          'refused',
          'The attached session does not accept shell input.',
        );
      }
      return;
    }
    // Headless shell owned by this script (never an on-screen session).
    st.text.shell.write(bytes);
  }

  @override
  Future<void> runEnded() async {
    stop();
    await inner?.runEnded();
    final list = _sessions.values.toList();
    _sessions.clear();
    for (final st in list) {
      if (st.ownedByScript) {
        await st.text.close();
      } else {
        await st.text.detach();
      }
    }
  }
}

class _CrtSessionState {
  _CrtSessionState({
    required this.id,
    required this.text,
    required this.host,
    required this.ownedByScript,
  });

  final String id;
  final ScriptSessionText text;
  final ScriptHostInfo? host;
  final bool ownedByScript;
  var logging = false;
  String? logFileName;
}
