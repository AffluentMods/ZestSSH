import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:zestssh/features/scripting/crt_layer.dart';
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

/// Special key byte mappings for `crt.Screen.SendSpecial(...)`.
const Map<String, String> _kSpecialKeys = {
  'TN_BREAK': '\x03',
  'SSH_BREAK': '\x03',
  'MENU_CLEAR_SCREEN': '\x0c',
  'VT_CURSOR_UP': '\x1b[A',
  'VT_CURSOR_DOWN': '\x1b[B',
  'VT_CURSOR_RIGHT': '\x1b[C',
  'VT_CURSOR_LEFT': '\x1b[D',
  'VT_HOME': '\x1b[H',
  'VT_END': '\x1b[F',
};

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
  }) {
    if (attachedShell != null) {
      final text = ScriptSessionText(host: attachedHost, secrets: _redactedSecrets);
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

  final _sessions = <String, _CrtSessionState>{};
  final _redactedSecrets = <String>{};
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
  String redactText(String text) {
    if (_redactedSecrets.isEmpty || text.isEmpty) return text;
    var out = text;
    for (final secret in _redactedSecrets) {
      if (secret.isNotEmpty) {
        out = out.replaceAll(secret, '[redacted]');
      }
    }
    return out;
  }

  Future<T> _awaitDialog<T>(Future<T> future) {
    if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');
    return Future.any<T>([
      future,
      _stopSignal.future.then<T>((_) => throw const ScriptCallError('stopped', 'The run has stopped.')),
    ]);
  }

  Future<void> _checkSendApproval(
    ScriptCall call,
    _CrtSessionState st,
    String text, {
    required bool runs,
    ScriptCallNote? note,
  }) async {
    if (byAiApp) {
      final hidden = hiddenCharInScriptSend(text);
      if (hidden != null) {
        throw ScriptCallError(
          'bad_argument',
          '${call.signature}: $hidden',
        );
      }
    }
    final fullLine = '${st.pendingLine}$text';
    final gate = approvals;
    if (gate != null) {
      final hostName = st.host?.name ?? '';
      final verdict = await gate.allow(
        hostId: st.host?.id ?? '',
        hostName: hostName,
        hostAddress: st.host?.address ?? '',
        text: text,
        checkText: fullLine,
        runs: runs,
        note: note,
      );
      if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');
      if (verdict == ScriptAllow.notInPlan) {
        throw ScriptCallError('not_in_plan', '${call.signature}: the plan you approved sends nothing; nothing was typed.');
      }
      if (verdict == ScriptAllow.no) {
        throw ScriptCallError('refused', '${call.signature}: not allowed on $hostName; nothing was typed.');
      }
    }
    st.pendingLine = runs ? '' : fullLine.split(RegExp(r'[\r\n]')).last;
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
        final handler = dialogs;
        if (handler == null) {
          throw const ScriptCallError('not_supported', 'crt.Dialog.MessageBox is not available in headless runs.');
        }
        return _awaitDialog(handler.messageBox(
          args['message'] as String,
          title: (args['title'] as String?) ?? 'ZestSSH',
          buttons: (args['buttons'] as int?) ?? 0,
        ));

      case 'crt.dialog.prompt':
        final handler = dialogs;
        if (handler == null) {
          throw const ScriptCallError('not_supported', 'crt.Dialog.Prompt is not available in headless runs.');
        }
        final isPassword = (args['isPassword'] as bool?) ?? false;
        if (isPassword && byAiApp) {
          throw const ScriptCallError(
            'blocked',
            'crt.Dialog.Prompt password input is disabled in AI-started runs.',
          );
        }
        final value = await _awaitDialog(handler.prompt(
          args['message'] as String,
          title: (args['title'] as String?) ?? 'ZestSSH',
          defaultValue: (args['defaultValue'] as String?) ?? '',
          isPassword: isPassword,
        ));
        if (isPassword && value.isNotEmpty) {
          _redactedSecrets.add(value);
          // Mark note so the run record never retains the password.
          note?.notKept = ScriptNotKept.looksSecret;
        }
        return value;

      case 'crt.dialog.fileOpenDialog':
        final handler = dialogs;
        if (handler == null) {
          throw const ScriptCallError('not_supported', 'crt.Dialog.FileOpenDialog is not available in headless runs.');
        }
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
        if (st.ownedByScript) {
          _sessions.remove(st.id);
          await st.close();
        } else {
          await st.text.shell.disconnect();
        }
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
        final st = _requireSession(args['session'] as String);
        if (!st.text.isOpen) {
          throw const ScriptCallError('__zest_session_lost', 'The session disconnected.');
        }
        final rawText = args['text'] as String;
        final containsRedacted = _redactedSecrets.any((s) => s.isNotEmpty && rawText.contains(s));
        final typed = CommandText.typed(rawText);
        final displayForApproval = containsRedacted ? redactText(typed) : typed;
        await _checkSendApproval(
          call,
          st,
          displayForApproval,
          runs: typed.contains('\r') || typed.contains('\n'),
          note: note,
        );
        if (containsRedacted) {
          st.text.secretTyped();
          note?.notKept = ScriptNotKept.looksSecret;
        } else {
          st.text.typed(typed, note);
        }
        final rawBytes = Uint8List.fromList(utf8.encode(CommandText.typed(rawText)));
        _writeToSession(st, rawBytes);
        return null;

      case 'crt.screen.sendSpecial':
        final st = _requireSession(args['session'] as String);
        if (!st.text.isOpen) {
          throw const ScriptCallError('__zest_session_lost', 'The session disconnected.');
        }
        final keyName = (args['name'] as String).trim().toUpperCase();
        final seq = _kSpecialKeys[keyName];
        if (seq == null) {
          throw ScriptCallError('not_supported', 'crt.Screen.SendSpecial("$keyName") is not supported.');
        }
        await _checkSendApproval(call, st, '[SendSpecial:$keyName]', runs: true, note: note);
        final seqBytes = Uint8List.fromList(utf8.encode(seq));
        _writeToSession(st, seqBytes);
        return null;

      case 'crt.screen.waitForString':
        final st = _requireSession(args['session'] as String);
        final ms = (args['timeoutMs'] as int?) ?? 0;
        final res = await st.text.waitForAny(
          [args['text'] as String],
          timeout: ms > 0 ? Duration(milliseconds: ms) : null,
          ignoreCase: (args['ignoreCase'] as bool?) ?? false,
          synchronous: (args['synchronous'] as bool?) ?? false,
          ignoreEscape: (args['ignoreEscape'] as bool?) ?? true,
          failOnDisconnect: true,
        );
        return {
          'matched': res['matched'] == true,
          'timedOut': res['timedOut'] == true,
        };

      case 'crt.screen.waitForStrings':
        final st = _requireSession(args['session'] as String);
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
        return {
          'index': res['index'] as int,
          'match': res['match'] as String,
          'timedOut': res['timedOut'] == true,
        };

      case 'crt.screen.readString':
        final st = _requireSession(args['session'] as String);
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
        return {
          'text': res['before'] as String,
          'matchIndex': res['index'] as int,
          'timedOut': res['timedOut'] == true,
        };

      case 'crt.screen.waitForCursor':
        final st = _requireSession(args['session'] as String);
        final ms = (args['timeoutMs'] as int?) ?? 5000;
        return st.text.waitForCursor(Duration(milliseconds: ms), failOnDisconnect: true);

      case 'crt.screen.get':
        final st = _requireSession(args['session'] as String);
        return st.text.getScreenRect(
          args['row1'] as int,
          args['col1'] as int,
          args['row2'] as int,
          args['col2'] as int,
        );

      case 'crt.screen.clear':
        final st = _requireSession(args['session'] as String);
        st.text.advanceMarkToEnd();
        return null;

      case 'crt.screen.info':
        final st = _requireSession(args['session'] as String);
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
    final parsed = parseSecureCrtConnectSpec(specRaw);
    if (parsed.isRefused) {
      throw ScriptCallError('refused', parsed.refusedReason!);
    }
    final allHosts = await hosts.list();
    if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');

    ScriptHostInfo? match;
    if (parsed.savedSessionName != null) {
      final wanted = parsed.savedSessionName!.toLowerCase();
      match = allHosts.where((h) => h.name.toLowerCase() == wanted || h.id == parsed.savedSessionName).firstOrNull;
      if (match == null) {
        throw ScriptCallError(
          'unknown_host',
          'crt.Session.Connect: no saved host named "${parsed.savedSessionName}" in this script scope.',
        );
      }
    } else if (parsed.host != null) {
      final wanted = parsed.host!.toLowerCase();
      match = allHosts
          .where((h) => h.address.toLowerCase() == wanted || h.name.toLowerCase() == wanted)
          .firstOrNull;
      if (match == null) {
        throw ScriptCallError(
          'out_of_scope',
          'crt.Session.Connect: host "${parsed.host}" is not a saved host in this script scope.',
        );
      }
    } else {
      throw const ScriptCallError(
        'bad_argument',
        'crt.Session.Connect: specify /S "Host Name" or /SSH2 host.',
      );
    }

    note
      ?..hostId = match.id
      ..hostName = match.name;

    final gate = approvals;
    if (gate != null) {
      final verdict = await gate.allowOpen(
        hostId: match.id,
        hostName: match.name,
        hostAddress: match.address,
        note: note,
      );
      if (_ended) throw const ScriptCallError('stopped', 'The run has ended.');
      if (verdict == ScriptAllow.notInPlan) {
        throw ScriptCallError('not_in_plan', '${call.signature}: the plan you approved sends nothing; nothing was opened.');
      }
      if (verdict == ScriptAllow.no) {
        throw ScriptCallError('refused', '${call.signature}: not allowed to open ${match.name}; nothing was opened.');
      }
    }

    // Apply optional /L <username> and /PORT <port> overrides onto the scoped host metadata.
    final effectiveMatch = (parsed.username != null || parsed.port != null)
        ? ScriptHostInfo(
            id: match.id,
            name: match.name,
            address: match.address,
            port: parsed.port ?? match.port,
            protocol: parsed.protocol ?? match.protocol,
            user: parsed.username ?? match.user,
            group: match.group,
            groupId: match.groupId,
            tags: match.tags,
          )
        : match;

    final text = ScriptSessionText(host: effectiveMatch, secrets: _redactedSecrets);
    final shell = await connector.connect(effectiveMatch, ended: () => _ended, listen: text.attach);
    text.attach(shell);
    if (_ended) {
      await text.close();
      throw const ScriptCallError('stopped', 'The run has ended.');
    }

    final id = 'crt${++_nextId}';
    _sessions[id] = _CrtSessionState(
      id: id,
      text: text,
      host: effectiveMatch,
      ownedByScript: true,
    );
    return {
      'session': id,
      'hostname': effectiveMatch.name,
      'port': effectiveMatch.port,
      'username': effectiveMatch.user ?? '',
      'connected': true,
      'path': effectiveMatch.name,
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
        await st.close();
      } else {
        st.text.abortWaits();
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
  var pendingLine = '';

  Future<void> close() => text.close();
}
