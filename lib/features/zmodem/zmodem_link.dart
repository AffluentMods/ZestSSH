// ZMODEM in a terminal (5.0), the app's side: one [ZmodemLink] per terminal
// whose output can carry it. It asks the person (the strip over the
// terminal), says where files go, puts each file in the transfer queue with
// its progress and its cancel, and tells the strip how it went.
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/zmodem/zmodem_files.dart';
import 'package:zestssh/features/zmodem/zmodem_gate.dart';
import 'package:zestssh/features/zmodem/zmodem_protocol.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/security_providers.dart' show isAppLockedProvider;
import 'package:zestssh/providers/sftp_transfers_provider.dart';
import 'package:zestssh/services/local_shell_service.dart';
import 'package:zestssh/services/serial_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/services/worker/worker_ssh_service.dart';
import 'package:zestssh/ui/screens/sftp/widgets/transfer_queue_panel.dart';
import 'package:zestssh/features/zmodem/zmodem_words.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/type_name.dart';

/// Whether a terminal over [shell] can carry ZMODEM: its bytes reach the
/// host as they are, and come back so. An SSH session (in this isolate or a
/// worker's), Serial over SSH, and a local shell on a Mac, Linux or a phone.
/// Not Telnet (no binary mode is agreed, and a 0xff would be read as a
/// Telnet command), not Mosh (it carries the screen, not the bytes), not a
/// local shell on Windows (its console redraws output rather than passing
/// it), and not a remote screen or a session that is files only.
bool zmodemCarriedBy(ShellService shell, {bool? windows}) {
  final debug = debugZmodemCarriedBy;
  if (debug != null) return debug(shell);
  return switch (shell) {
    SshService() || WorkerSshService() || SerialOverSshService() => true,
    LocalShellService() => !(windows ?? Platform.isWindows),
    _ => false,
  };
}

/// Stands in for [zmodemCarriedBy] in tests whose hosts are played by a
/// shell of their own.
@visibleForTesting
bool Function(ShellService shell)? debugZmodemCarriedBy;

/// Where a transfer stands, for the strip over its terminal.
enum ZmodemStage { asking, running, ended }

/// What the strip over a terminal says of its transfer.
@immutable
class ZmodemView {
  const ZmodemView({
    required this.direction,
    required this.stage,
    this.fileName,
    this.fileNumber = 0,
    this.fileCount,
    this.done = 0,
    this.length,
    this.finished = 0,
    this.folder,
    this.refused = 0,
    this.hostSkipped = 0,
    this.end,
    this.detail,
    this.lastSaved,
  });

  final ZmodemDirection direction;
  final ZmodemStage stage;

  /// The file that goes now (the host's name for one that comes, made safe).
  final String? fileName;

  /// Which file it is, from 1, and how many there are where that is known.
  final int fileNumber;
  final int? fileCount;

  /// Its bytes so far, and its length where it is known.
  final int done;
  final int? length;

  /// Files received whole, or sent and taken by the host.
  final int finished;

  /// Where files that come are put.
  final String? folder;

  /// Files the host offered that were not taken: a name not allowed here,
  /// or past the limit of a transfer.
  final int refused;

  /// Files the host did not take (rz skips a file it has already, say).
  final int hostSkipped;

  final ZmodemEnd? end;

  /// What happened, in English, for Copy details (never a file's name).
  final String? detail;

  /// The last file put in place, for Show in folder and Share.
  final String? lastSaved;

  ZmodemView copyWith({
    ZmodemStage? stage,
    String? fileName,
    int? fileNumber,
    int? fileCount,
    int? done,
    int? length,
    int? finished,
    String? folder,
    int? refused,
    int? hostSkipped,
    ZmodemEnd? end,
    String? detail,
    String? lastSaved,
    bool clearLength = false,
  }) =>
      ZmodemView(
        direction: direction,
        stage: stage ?? this.stage,
        fileName: fileName ?? this.fileName,
        fileNumber: fileNumber ?? this.fileNumber,
        fileCount: fileCount ?? this.fileCount,
        done: done ?? this.done,
        length: clearLength ? null : (length ?? this.length),
        finished: finished ?? this.finished,
        folder: folder ?? this.folder,
        refused: refused ?? this.refused,
        hostSkipped: hostSkipped ?? this.hostSkipped,
        end: end ?? this.end,
        detail: detail ?? this.detail,
        lastSaved: lastSaved ?? this.lastSaved,
      );
}

/// The transfer of each session, as its strip shows it; null where none
/// was asked for since it connected, or it was dismissed.
final zmodemViewProvider = StateProvider.family<ZmodemView?, String>((ref, sessionId) => null);

/// The ZMODEM of one terminal: its [gate] sits in the terminal's output.
class ZmodemLink {
  ZmodemLink({
    required this.sessionId,
    required this.ref,
    required this.hostLabel,
    required this.write,
    required void Function(Uint8List data) passthrough,
    required bool Function() enabled,
    required this.filesAllowed,
    this.log,
  }) {
    gate = ZmodemGate(passthrough: passthrough, enabled: enabled, onStart: _start);
  }

  final String sessionId;
  final Ref ref;
  final String hostLabel;

  /// Sends to the host, past what the person types.
  final void Function(Uint8List bytes) write;

  /// Whether this session may take or send files (a team's host whose vault
  /// turns files off may not).
  final Future<bool> Function() filesAllowed;

  /// A line for the session's connection log.
  final void Function(String line)? log;

  late final ZmodemGate gate;
  _Transfer? _transfer;
  Timer? _hide;
  var _count = 0;

  /// Whether a transfer has the line now: what is typed does not go to the
  /// host meanwhile.
  bool get active => gate.active;

  ZmodemSession? _start(ZmodemDirection direction) {
    _hide?.cancel();
    final t = _Transfer(this, direction, ++_count);
    late ZmodemSession session;
    session = ZmodemSession(
      direction: direction,
      write: write,
      delegate: t,
      onOver: (text) => gate.released(session, text),
    );
    t.session = session;
    _transfer = t;
    log?.call('zmodem: the host started ${direction == ZmodemDirection.download ? 'sz (files to this device)' : 'rz (files to the host)'}');
    return session;
  }

  /// The person's answer to sz: the files go into [folder].
  void acceptDownload(String folder) => _transfer?.acceptDownload(folder);

  /// The person's answer to rz: these files go.
  void acceptUpload(List<ZmodemSource> files) => _transfer?.acceptUpload(files);

  /// The person said no.
  void decline() => _transfer?.decline();

  /// The person stops the transfer under way (the strip's Cancel, the queue's,
  /// Ctrl+C typed into the terminal).
  void cancel() => gate.cancel();

  /// The strip's word goes (not while a transfer runs).
  void dismiss() {
    final view = ref.read(zmodemViewProvider(sessionId));
    if (view != null && view.stage != ZmodemStage.ended) return;
    _hide?.cancel();
    ref.read(zmodemViewProvider(sessionId).notifier).state = null;
  }

  /// The connection ended.
  void connectionEnded() => gate.connectionEnded();

  /// The session is gone.
  void dispose() {
    _hide?.cancel();
    gate.dispose();
  }

  void _show(ZmodemView? v) {
    try {
      ref.read(zmodemViewProvider(sessionId).notifier).state = v;
    } catch (_) {
      // (The app is going: nothing is shown.)
    }
  }

  void _hideLater(Duration after) {
    _hide?.cancel();
    _hide = Timer(after, () {
      final v = ref.read(zmodemViewProvider(sessionId));
      if (v != null && v.stage == ZmodemStage.ended) _show(null);
    });
  }
}

/// One transfer, as the app sees it.
class _Transfer implements ZmodemDelegate {
  _Transfer(this.link, this.direction, this.number);

  final ZmodemLink link;
  final ZmodemDirection direction;
  final int number;
  late final ZmodemSession session;

  ZmodemView? _view;
  Completer<ZmodemAnswer>? _downloadAnswer;
  Completer<({ZmodemAnswer answer, List<ZmodemSource>? files})>? _uploadAnswer;
  String? _folder;
  List<ZmodemSource> _uploads = const [];
  var _bytes = 0;
  ZmodemFileSink? _sink;
  TransferItem? _item;
  DateTime _shownAt = DateTime.fromMillisecondsSinceEpoch(0);

  String get _opId => 'zmodem:${link.sessionId}:$number';

  SftpTransfersNotifier? get _queue {
    try {
      return link.ref.read(sftpTransfersProvider.notifier);
    } catch (_) {
      return null;
    }
  }

  void _set(ZmodemView v) {
    _view = v;
    link._show(v);
  }

  bool get _locked {
    try {
      return link.ref.read(isAppLockedProvider);
    } catch (_) {
      return true;
    }
  }

  /// Whether this transfer may ask at all: not while the app is locked (the
  /// person cannot answer), not where this session takes no files.
  Future<ZmodemAnswer?> _refusal() async {
    if (_locked) return ZmodemAnswer.locked;
    bool allowed;
    try {
      allowed = await link.filesAllowed();
    } catch (_) {
      allowed = false;
    }
    if (!allowed) return ZmodemAnswer.notAllowed;
    // (Locked while that was looked up.)
    if (_locked) return ZmodemAnswer.locked;
    return null;
  }

  @override
  Future<ZmodemAnswer> downloadAsked() async {
    final no = await _refusal();
    if (no != null) return no;
    _set(ZmodemView(direction: direction, stage: ZmodemStage.asking));
    final answer = _downloadAnswer = Completer<ZmodemAnswer>();
    return answer.future;
  }

  @override
  Future<({ZmodemAnswer answer, List<ZmodemSource>? files})> uploadAsked() async {
    final no = await _refusal();
    if (no != null) return (answer: no, files: null);
    _set(ZmodemView(direction: direction, stage: ZmodemStage.asking));
    final answer = _uploadAnswer = Completer<({ZmodemAnswer answer, List<ZmodemSource>? files})>();
    return answer.future;
  }

  void acceptDownload(String folder) {
    final a = _downloadAnswer;
    if (a == null || a.isCompleted) return;
    if (_locked) {
      a.complete(ZmodemAnswer.locked);
      return;
    }
    _folder = folder;
    _set(_view!.copyWith(stage: ZmodemStage.running, folder: folder));
    a.complete(ZmodemAnswer.accept);
  }

  void acceptUpload(List<ZmodemSource> files) {
    final a = _uploadAnswer;
    if (a == null || a.isCompleted) {
      for (final f in files) {
        unawaited(f.close());
      }
      return;
    }
    if (_locked) {
      a.complete((answer: ZmodemAnswer.locked, files: null));
      return;
    }
    _uploads = files;
    _set(_view!.copyWith(stage: ZmodemStage.running, fileCount: files.length));
    a.complete((answer: ZmodemAnswer.accept, files: files));
  }

  void decline() {
    final d = _downloadAnswer;
    if (d != null && !d.isCompleted) d.complete(ZmodemAnswer.decline);
    final u = _uploadAnswer;
    if (u != null && !u.isCompleted) u.complete((answer: ZmodemAnswer.decline, files: null));
  }

  @override
  Future<ZmodemSink?> offered(ZmodemFileOffer offer) async {
    final folder = _folder;
    if (folder == null) return null;
    final safe = zmodemSaveName(offer.name);
    final name = safe.name;
    final length = offer.length;
    if (name == null || (length != null && _bytes + length > zmodemMostBytes)) {
      _set(_view!.copyWith(refused: _view!.refused + 1));
      link.log?.call(name == null
          ? 'zmodem: a file was not taken: its name is not allowed here (${safe.refused?.name})'
          : 'zmodem: a file was not taken: it would pass the limit of a transfer');
      return null;
    }
    final sink = await ZmodemFileSink.open(folder, name, allowed: (n) {
      _bytes += n;
      return _bytes <= zmodemMostBytes;
    });
    _sink = sink;
    _item = TransferItem(
      id: '$_opId:${_view!.finished + _view!.refused}',
      operationId: _opId,
      operationLabel: gl10n.zmodemQueueLabel(link.hostLabel),
      localPath: '$folder${folder.endsWith('/') || folder.endsWith('\\') ? '' : Platform.pathSeparator}$name',
      remotePath: offer.name,
      fileName: name,
      direction: TransferDirection.download,
      totalBytes: length ?? 0,
      status: TransferStatus.active,
      retryable: false,
    );
    return sink;
  }

  @override
  void fileStarted(int index, String name, int? length) {
    if (direction == ZmodemDirection.upload) {
      final source = _uploads[index];
      _item = TransferItem(
        id: '$_opId:$index',
        operationId: _opId,
        operationLabel: gl10n.zmodemQueueLabel(link.hostLabel),
        localPath: source is ZmodemPathSource ? source.path : name,
        remotePath: name,
        fileName: name,
        direction: TransferDirection.upload,
        totalBytes: length ?? 0,
        status: TransferStatus.active,
        retryable: false,
      );
    }
    final item = _item;
    if (item != null) {
      _queue?.add(item);
      _queue?.registerCanceller(item.id, link.cancel);
      _queue?.registerCanceller(_opId, link.cancel);
    }
    final shownName = direction == ZmodemDirection.download ? (_sink?.name ?? name) : name;
    _set(_view!.copyWith(
      stage: ZmodemStage.running,
      fileName: shownName,
      fileNumber: direction == ZmodemDirection.upload ? index + 1 : _view!.finished + _view!.refused + 1,
      done: 0,
      length: length,
      clearLength: length == null,
    ));
  }

  @override
  void fileProgress(int done) {
    final item = _item;
    if (item != null) {
      item.transferredBytes = done;
      if (done > item.totalBytes && direction == ZmodemDirection.download) item.totalBytes = done;
      _queue?.touch();
    }
    // The strip at most ten times a second.
    final now = DateTime.now();
    if (now.difference(_shownAt) < const Duration(milliseconds: 100)) {
      _view = _view!.copyWith(done: done);
      return;
    }
    _shownAt = now;
    _set(_view!.copyWith(done: done));
  }

  @override
  void fileFinished({bool skippedByHost = false}) {
    final item = _item;
    _item = null;
    if (item != null) {
      item
        ..status = skippedByHost ? TransferStatus.cancelled : TransferStatus.completed
        ..completedAt = DateTime.now();
      if (!skippedByHost && item.transferredBytes > item.totalBytes) item.totalBytes = item.transferredBytes;
      _queue?.unregisterCanceller(item.id);
      _queue?.touchNow();
    }
    final saved = _sink?.savedPath;
    _sink = null;
    _set(skippedByHost
        ? _view!.copyWith(hostSkipped: _view!.hostSkipped + 1)
        : _view!.copyWith(finished: _view!.finished + 1, lastSaved: saved));
  }

  @override
  void ended(ZmodemEnd end, {String? detail}) {
    link.log?.call('zmodem: ended (${end.name})${detail == null ? '' : ': $detail'}');
    final item = _item;
    _item = null;
    if (item != null) {
      if (end == ZmodemEnd.cancelled || end == ZmodemEnd.declined) {
        item.status = TransferStatus.cancelled;
      } else {
        item.failWith(ZmodemStopped(end, detail));
        // (In the words the strip has for it, with its code.)
        item.errorMessage = zmodemEndText(gl10n, end);
      }
      item.completedAt = DateTime.now();
      _queue?.unregisterCanceller(item.id);
      _queue?.touchNow();
    }
    _queue?.unregisterCanceller(_opId);
    if (link._transfer == this) link._transfer = null;
    final view = (_view ?? ZmodemView(direction: direction, stage: ZmodemStage.ended)).copyWith(
      stage: ZmodemStage.ended,
      end: end,
      detail: detail,
      done: _view?.done,
    );
    _set(view);
    // A plain no, or a stop, says so a moment; what went whole a little
    // longer (with its folder); what went wrong stays until dismissed.
    switch (end) {
      case ZmodemEnd.declined:
      case ZmodemEnd.cancelled:
        link._hideLater(const Duration(seconds: 5));
      case ZmodemEnd.done:
        if (view.refused == 0) link._hideLater(const Duration(seconds: 30));
      default:
        break;
    }
    AppLogger.info('ZMODEM transfer ended: ${end.name}');
  }
}

/// Why a file of a ZMODEM transfer did not go: what the transfer queue's row
/// keeps for its report.
class ZmodemStopped implements Exception, HasTypeName {
  const ZmodemStopped(this.end, this.detail);
  final ZmodemEnd end;
  final String? detail;

  @override
  String get typeName => 'ZmodemStopped';

  @override
  String toString() => 'ZMODEM transfer stopped (${end.name})${detail == null ? '' : ': $detail'}';
}
