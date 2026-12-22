// The file browser on an FTPS host (3.4): a [PaneFileSource] over an [FtpsClient], beside the
// local and the SFTP ones, so the browser, its queue and its editor work on FTPS as they do on
// SFTP where FTP can do the same.
//
// What FTP cannot do is left as a source without it does: no free space, no trash, no links made.
// A transfer runs on a connection of its own (FTP moves one file at a time on a connection), so
// browsing goes on beside it; it goes through a `.zestpart` file and is put in place only when
// whole, as SFTP's are, and a download that broke off resumes from what came; an upload that broke
// off with the connection resumes from what the server has, after a restart of the app too
// ([FtpsUploadResume]). Each transfer stages in a file of its own: an upload under a name with a
// random tag (FTP cannot make a file only where none is, so the name is one nobody can tell
// beforehand), a download as SFTP's ([claimDownloadPart]).
import 'dart:convert' show utf8;
import 'dart:async';
import 'dart:io';
import 'dart:math' show Random, min;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:zest_native/ftps.dart';
import 'package:zestssh/services/ftps/ftps_upload_resume.dart';
import 'package:zestssh/services/sftp_service.dart'
    show FreeSpaceWatch, SftpKeptBesideException, SftpService, SftpSetAsideException, SftpWrittenInPlaceException;
import 'package:zestssh/services/sftp_transfer_safety.dart';
import 'package:zestssh/services/transfer_cancel_token.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/utils/logger.dart';

class FtpsPaneFileSource extends PaneFileSource {
  FtpsPaneFileSource({
    required FtpsClient client,
    required this.sourceId,
    FtpsUploadResume? uploads,
    Future<FtpsClient> Function()? reconnect,
  })  : _client = client,
        _reconnect = reconnect,
        _uploads = uploads ?? FtpsUploadResume();

  /// The browsing connection; another takes its place where it dropped ([_browse]).
  FtpsClient _client;

  /// Connects the session again (FtpsShellService.reconnect), for a connection that dropped:
  /// once, on the next action, as an SFTP pane opens its channel again.
  final Future<FtpsClient> Function()? _reconnect;

  @override
  final String sourceId;

  /// The connection transfers run on, opened at the first one (with the browsing connection's
  /// certificate and no other) and kept while the source is.
  FtpsClient? _transfers;
  Future<FtpsClient>? _opening;

  /// Uploads that broke off with the connection, by where their bytes went on the server: from
  /// which file of this device, at which size and time, so the same upload again goes on from
  /// what the server has, in this run of the app or a later one.
  final FtpsUploadResume _uploads;

  String _uploadKey(String path) => FtpsUploadResume.keyOf(
      host: _client.options.host, port: _client.options.port, user: _client.options.username, path: path);

  /// Staged files this run's saves and uploads left on a server, by server, account and file
  /// ([_uploadKey]): whole ones whose rename into place failed (kept on purpose, so nothing is
  /// lost) and ones that could not be removed. Without this, every failed try left one more
  /// beside the file. The next save or upload of that file that works removes them
  /// ([_clearLeftStaged]); only names this run made itself are removed.
  static final _leftStaged = <String, Set<String>>{};

  /// Forgets them (they name the person's servers and folders): at a change of profile.
  static void forgetLeftStaged() => _leftStaged.clear();

  void _noteLeftStaged(String dest, String staged) => (_leftStaged[_uploadKey(dest)] ??= {}).add(staged);

  /// Removes [staged], a file of this save's or upload's own that nothing can come of; where
  /// that fails, it is noted, to be removed by the next save or upload of [dest] that works.
  Future<void> _removeStaged(FtpsClient c, String dest, String staged) async {
    try {
      await c.delete(staged);
    } catch (_) {
      _noteLeftStaged(dest, staged);
    }
  }

  /// Removes what earlier failed saves and uploads of [dest] in this run left beside it, now
  /// that one has put the file in place. A name that is gone already, or cannot be removed, is
  /// let go; one whose removal broke off with the connection is kept for the next time.
  Future<void> _clearLeftStaged(FtpsClient c, String dest) async {
    final key = _uploadKey(dest);
    final left = _leftStaged.remove(key);
    if (left == null) return;
    for (final staged in left) {
      try {
        await c.delete(staged);
      } on FtpsException catch (e) {
        if (_dropped(e)) (_leftStaged[key] ??= {}).add(staged);
      } catch (_) {}
    }
  }

  /// Eight hex digits that nobody can tell beforehand, for a staging name.
  static String _newTag() {
    final r = Random.secure();
    return [for (var i = 0; i < 4; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }

  /// The browsing connection (for a test, or for whoever holds the session).
  FtpsClient get client => _client;

  /// Whether [e] says the connection itself is gone (not a refusal, not a slow data port).
  static bool _dropped(FtpsException e) => e.kind == FtpsErrorKind.connection || e.kind == FtpsErrorKind.closed;

  /// [op] on the browsing connection; where the connection dropped, the session connects
  /// again once (no question for a certificate already trusted) and [op] runs once more on the
  /// new one. The transfer connection goes with the old one: the next transfer opens its own.
  Future<T> _browse<T>(Future<T> Function(FtpsClient c) op) async {
    final before = _client;
    try {
      return await op(before);
    } on FtpsException catch (e) {
      final again = _reconnect;
      if (again == null || !_dropped(e)) rethrow;
      final FtpsClient fresh;
      try {
        // Another action may have connected again already.
        fresh = identical(_client, before) ? await again() : _client;
      } catch (_) {
        throw e;
      }
      _client = fresh;
      final t = _transfers;
      _transfers = null;
      _opening = null;
      unawaited(t?.close());
      AppLogger.info('FTPS: connected again after a dropped connection (${e.kind.name})');
      return op(fresh);
    }
  }

  @override
  bool get isPosix => true;

  @override
  Future<String> homeDirectory() async => _client.home;

  Future<FtpsClient> _transferClient() async {
    if (_closed) throw const FtpsException(FtpsErrorKind.closed, 'the file browser was closed');
    final t = _transfers;
    if (t != null && !t.isClosed) return t;
    final pending = _opening;
    if (pending != null) return pending;
    // (Its own connection, made from the browsing one's certificate: it does not need the
    // browsing connection to be alive.)
    late final Future<FtpsClient> opening;
    opening = _client.another().then((c) {
      if (identical(_opening, opening)) {
        _transfers = c;
        _opening = null;
        return c;
      }
      // Let go of while it opened: the source was closed (nothing would ever close this
      // connection), or the browsing connection was made again (it is the old one's). It is
      // closed; a transfer still waiting for it opens one beside the new connection.
      unawaited(c.close());
      return _transferClient();
    }, onError: (Object e) {
      if (identical(_opening, opening)) _opening = null;
      throw e;
    });
    return _opening = opening;
  }

  bool _closed = false;

  /// Ends the transfer connection (the browsing one is the session's), and one still opening as
  /// it opens.
  Future<void> close() async {
    _closed = true;
    _opening = null;
    final t = _transfers;
    _transfers = null;
    await t?.close();
  }

  PaneFileEntry _entry(String dir, FtpsEntry e) {
    final mode = e.mode;
    return PaneFileEntry(
      name: e.name,
      path: join(dir, e.name),
      isDirectory: e.isDirectory,
      size: e.size,
      modifiedAt: e.modified?.toLocal(),
      permissions: mode == null ? null : _perms(mode, dir: e.isDirectory, link: e.isSymlink),
      isSymlink: e.isSymlink,
      modeBits: mode,
      linkTarget: e.linkTarget,
      isHidden: e.name.startsWith('.'),
      isSystemHidden: isWindowsSystemFile(e.name),
    );
  }

  static String _perms(int mode, {required bool dir, required bool link}) {
    String t(int b) => '${b & 4 != 0 ? 'r' : '-'}${b & 2 != 0 ? 'w' : '-'}${b & 1 != 0 ? 'x' : '-'}';
    return '${link ? 'l' : dir ? 'd' : '-'}${t((mode >> 6) & 7)}${t((mode >> 3) & 7)}${t(mode & 7)}';
  }

  @override
  Future<List<PaneFileEntry>> list(String path, {bool includeHidden = true}) async {
    final entries = [for (final e in await _browse((c) => c.list(path))) _entry(path, e)];
    if (includeHidden) return entries;
    return entries.where((e) => !e.isHidden && !e.isSystemHidden).toList();
  }

  @override
  Future<PaneFileEntry?> stat(String path) async {
    try {
      final e = await _browse((c) => c.stat(path));
      return e == null ? null : _entry(parentOf(path), e);
    } on FtpsException catch (e) {
      if (e.notThere) return null;
      rethrow;
    }
  }

  @override
  Future<bool> exists(String path) async => (await stat(path)) != null;

  @override
  Future<void> mkdir(String path, {bool recursive = false}) async {
    if (!recursive) return _browse((c) => c.mkdir(path));
    // Each folder on the way that is not there yet.
    final parts = p.posix.split(p.posix.normalize(path));
    var at = parts.first == '/' ? '/' : '';
    for (final part in parts) {
      if (part == '/') continue;
      at = at.isEmpty ? part : join(at, part);
      final there = await stat(at);
      if (there == null) {
        final dir = at;
        await _browse((c) => c.mkdir(dir));
      } else if (!there.isDirectory) {
        throw FtpsException(FtpsErrorKind.reply, '$at is not a folder', code: 550);
      }
    }
  }

  /// Never onto a name that is taken: most FTP servers hand RNTO to the system's rename, which
  /// replaces a file that is there. FTP has no rename that refuses one, so it is looked at first.
  @override
  Future<void> rename(String oldPath, String newPath) async {
    await refuseTakenName(oldPath, newPath);
    await _browse((c) => c.rename(oldPath, newPath));
  }

  @override
  Future<void> deleteFile(String path) => _browse((c) => c.delete(path));

  /// Everything under [path], deepest first; a link is removed as itself and never followed
  /// (the SFTP rule: following one could delete outside the tree that was chosen).
  @override
  Future<void> deleteDirectoryRecursive(
    String path, {
    void Function(String deletedPath)? onDeleted,
    bool Function()? isCancelled,
  }) async {
    for (final e in await _browse((c) => c.list(path))) {
      if (isCancelled?.call() ?? false) return;
      final child = join(path, e.name);
      if (e.isDirectory && !e.isSymlink) {
        await deleteDirectoryRecursive(child, onDeleted: onDeleted, isCancelled: isCancelled);
        if (isCancelled?.call() ?? false) return;
      } else {
        await _browse((c) => c.delete(child));
        onDeleted?.call(child);
      }
    }
    if (isCancelled?.call() ?? false) return;
    await _browse((c) => c.rmdir(path));
    onDeleted?.call(path);
  }

  @override
  Future<int> countEntriesRecursive(String path) async {
    var n = 1;
    for (final e in await _browse((c) => c.list(path))) {
      n += e.isDirectory && !e.isSymlink ? await countEntriesRecursive(join(path, e.name)) : 1;
    }
    return n;
  }

  @override
  Future<void> chmod(String path, int mode) => _browse((c) => c.chmod(path, mode & 0x0fff));

  @override
  Future<void> chmodRecursive(
    String path,
    int mode, {
    void Function(String path)? onDone,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) return;
    await chmod(path, mode);
    onDone?.call(path);
    final here = await stat(path);
    if (here == null || !here.isDirectory || here.isSymlink) return;
    for (final e in await _browse((c) => c.list(path))) {
      if (isCancelled?.call() ?? false) return;
      if (e.isSymlink) continue;
      final child = join(path, e.name);
      if (e.isDirectory) {
        await chmodRecursive(child, mode, onDone: onDone, isCancelled: isCancelled);
      } else {
        await chmod(child, mode);
        onDone?.call(child);
      }
    }
  }

  /// Into memory only, never through a file of this device (as SFTP's).
  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) => _browse((c) => c.read(path, maxBytes: maxBytes));

  /// Beside the file, under a name of this save's own, then into its place ([_putInPlace]), with
  /// the permissions of the file it replaces.
  ///
  /// Where the file's folder takes no new file (a server answers 550 or 553 for the staged name)
  /// and the file is there, the file itself is written, as an SFTP or a local save does: the save
  /// failed outright. Written where it is, a save that breaks off leaves part of the new content
  /// there, and says so ([SftpWrittenInPlaceException]).
  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {
    final staged = SftpService.stagedName(path);
    final there = await _statQuietly(_client, path);
    try {
      await _browse((c) => c.write(staged, bytes));
    } catch (e) {
      // What came of it is no use to anyone, and no later save writes this name again.
      await _removeStaged(_client, path, staged);
      if (e is FtpsException && _refusesNewFile(e) && there != null && !there.isDirectory && !there.isSymlink) {
        AppLogger.info('FTPS save: the folder takes no new file (${e.code}); the file is written where it is');
        try {
          await _browse((c) => c.write(path, bytes));
          verifyTransferSize(path: path, expected: bytes.length, actual: await _client.size(path));
        } catch (inPlace) {
          throw SftpWrittenInPlaceException(path, inPlace);
        }
        await _clearLeftStaged(_client, path);
        return;
      }
      rethrow;
    }
    await _putInPlace(_client, staged, path, expected: bytes.length, mode: there?.mode);
    await _clearLeftStaged(_client, path);
  }

  /// Whether [e] is a server turning down a new file's name (550 no access, 553 name not allowed),
  /// not one that is out of room (552) or did not answer.
  static bool _refusesNewFile(FtpsException e) => e.kind == FtpsErrorKind.reply && (e.code == 550 || e.code == 553);

  /// What [c] says of [path], or null where it is not there or that could not be asked.
  static Future<FtpsEntry?> _statQuietly(FtpsClient c, String path) async {
    try {
      return await c.stat(path);
    } on FtpsException catch (_) {
      return null;
    }
  }

  /// [staged] (the whole new file) in the place of [dest]: the server's size of it is held
  /// against what was sent first, so a short file never takes the place of one.
  ///
  /// Where the server does not rename over a file (IIS), the old one is moved aside to a name of
  /// this save's own first, the new one renamed onto its name, and the old one removed only then
  /// ([SftpService.replaceByRename]). The old file is never deleted before the new one has its
  /// name: a refusal of the first rename says nothing of why (a server may refuse every rename),
  /// and where the old file cannot be moved aside, or the second rename fails, it stays (or is put
  /// back) under its name, with the new content beside it in [staged].
  ///
  /// [mode]: the permissions of the file it replaces, given to [staged] before it takes its place
  /// (SITE CHMOD, where the server has it): a file only its owner could read came back with the
  /// server's default for a new file, readable by everyone. FTP makes a file with no permissions
  /// of its own choosing, so it has the default while it is written, under its staged name.
  ///
  /// Where the server kept another size than was sent, [staged] is removed: nothing can come of
  /// it, and each try left another one beside the file. Where it is whole and cannot take the
  /// file's place, it stays beside the file, as an SFTP upload's does, and the error says where
  /// ([SftpKeptBesideException]; [SftpSetAsideException] where the old file was moved aside and
  /// not put back). Either way it is noted, so the next save or upload of the file that works
  /// removes it ([_clearLeftStaged]).
  Future<void> _putInPlace(FtpsClient c, String staged, String dest, {required int expected, int? mode}) async {
    final int has;
    try {
      has = await c.size(staged);
    } catch (_) {
      _noteLeftStaged(dest, staged);
      rethrow;
    }
    try {
      verifyTransferSize(path: dest, expected: expected, actual: has);
    } catch (_) {
      await _removeStaged(c, dest, staged);
      rethrow;
    }
    if (mode != null) {
      try {
        await c.chmod(staged, mode & 0x1ff);
      } on FtpsException catch (e) {
        AppLogger.info('FTPS: the permissions of the file replaced were not kept (${e.kind.name} ${e.code ?? ''})');
      }
    }
    final aside = SftpService.asideName(dest);
    try {
      await SftpService.replaceByRename(
        rename: () => c.rename(staged, dest),
        mayBeTaken: (e) => e is FtpsException && e.kind == FtpsErrorKind.reply,
        moveAside: () => c.rename(dest, aside),
        putBack: () => c.rename(aside, dest),
        discard: () => c.delete(aside),
        setAside: (cause) => SftpSetAsideException(dest, aside, staged, cause),
      );
    } on SftpSetAsideException {
      _noteLeftStaged(dest, staged);
      rethrow;
    } catch (e) {
      _noteLeftStaged(dest, staged);
      throw SftpKeptBesideException(dest, staged, e);
    }
  }

  @override
  Future<void> downloadFile(
    String remotePath,
    String localPath, {
    PaneTransferProgress? onProgress,
    TransferCancelToken? cancelToken,
    int? maxBytes,
    bool bulk = false,
  }) async {
    if (localPath.split(RegExp(r'[/\\]')).contains('..')) {
      throw ArgumentError('Path traversal detected in local path: $localPath');
    }
    final there = await stat(remotePath);
    if (there == null) throw FtpsException(FtpsErrorKind.reply, 'not found: $remotePath', code: 550);
    if (there.isDirectory) throw FtpsException(FtpsErrorKind.reply, 'a folder, not a file: $remotePath', code: 550);
    final total = there.size;
    if (maxBytes != null && total > maxBytes) {
      throw FtpsException(FtpsErrorKind.tooLarge, '$remotePath is $total bytes');
    }
    final target = p.normalize(localPath);
    final mtime = there.modifiedAt == null ? null : there.modifiedAt!.millisecondsSinceEpoch ~/ 1000;
    // Which server this is: its address, port and the user signed in as.
    final at = _client.options;
    final source = transferSource('ftps', utf8.encode('${at.host.toLowerCase()} ${at.port} ${at.username}'));
    // A staging file of this download's own, with the note of what it belongs to beside it, gone
    // on from where an earlier download of this file left it (as an SFTP download's).
    final claimed = await claimDownloadPart(
      target: target,
      allowResume: true,
      remotePath: remotePath,
      remoteSize: total,
      remoteMtime: mtime,
      source: source,
    );
    final part = claimed.file;
    final metaFile = claimed.meta;
    final resume = claimed.resume;
    // A file whose size the server does not report: the free space is looked
    // at as it comes, and the download stopped while some is left
    // ([FreeSpaceWatch]).
    final space = total <= 0 ? FreeSpaceWatch(target) : null;
    try {
      if (resume.isResume) AppLogger.info('FTPS download ${resume.reason} of $total bytes');
      final c = bulk ? await _transferClient() : _client;
      try {
        if (!(resume.isResume && resume.startOffset == total)) {
          final cancelled = cancelToken?.whenCancelled;
          await c.download(
            remotePath,
            part.path,
            offset: resume.startOffset,
            // No more than the size it has: a server that goes on sending
            // would fill the disk.
            maxBytes: total > 0 ? min(maxBytes ?? total, total) : maxBytes,
            onProgress: onProgress == null && space == null
                ? null
                : (done) {
                    onProgress?.call(done, total);
                    space?.saw(done);
                  },
            whenCancelled: space == null ? cancelled : Future.any([space.low, ?cancelled]),
          );
        }
      } on FtpsException catch (e) {
        _forgetIfDropped(c, e);
        final stopped = space?.stopped;
        if (e.kind == FtpsErrorKind.cancelled && stopped != null) {
          await claimed.remove();
          throw stopped;
        }
        if (e.kind == FtpsErrorKind.cancelled) {
          // Cancelled: nothing of it is kept. Broken off: kept, to go on from next time.
          await claimed.remove();
          throw const TransferCancelledException();
        }
        // Too large, under a name no later download looks under, or of a
        // size the server does not report (such a download starts over):
        // nothing goes on from it.
        if (e.kind == FtpsErrorKind.tooLarge || !claimed.kept || total <= 0) await claimed.remove();
        // More came than the size the server gave: not the file it named, or
        // one that grew meanwhile.
        if (e.kind == FtpsErrorKind.tooLarge && total > 0 && (maxBytes == null || total <= maxBytes)) {
          verifyTransferSize(path: remotePath, expected: total, actual: total + 1);
        }
        rethrow;
      }
      verifyTransferSize(path: remotePath, expected: total, actual: await part.length());
      // In one step, as an SFTP download is ([publishDownload]): what was
      // there goes only as the complete new file takes its name.
      final dest = File(target);
      await publishDownload(part, dest);
      await _deleteQuietly(metaFile);
      final when = there.modifiedAt;
      if (when != null) {
        try {
          await File(target).setLastModified(when);
        } catch (_) {}
      }
    } finally {
      claimed.release();
    }
  }

  @override
  Future<void> uploadFile(
    String localPath,
    String remotePath, {
    PaneTransferProgress? onProgress,
    TransferCancelToken? cancelToken,
    bool bulk = false,
  }) async {
    final local = File(localPath);
    final stat = await local.stat();
    final total = stat.size;
    final c = bulk ? await _transferClient() : _client;
    // The permissions of the file it replaces, which the new one is given ([_putInPlace]).
    final replaced = await _statQuietly(c, remotePath);
    // Staged under a name of this upload's own ([SftpService.stagedName]). Every upload to a
    // place wrote the one `<file>.zestpart`: two at the same time wrote into one file, and a link
    // put under that name on the server was written through.
    //
    // Goes on from what the server has where the same file of this device, unchanged, broke off
    // there (in this run or before a restart): under the name it had then, the server's size of
    // it first, and only from a size the file has. What another file left there, which nothing
    // goes on from, is removed (the next upload wrote over it when there was the one name).
    var offset = 0;
    var tag = _newTag();
    var staged = SftpService.stagedName(remotePath, tag: tag);
    final key = _uploadKey(remotePath);
    var broken = await _uploads.take(key);
    var brokenAt = broken?.tag == null ? null : SftpService.stagedName(remotePath, tag: broken!.tag);
    if (broken == null || brokenAt == null) {
      // (Noted by a version that staged under the plain name.)
      broken = await _uploads.take(_uploadKey('$remotePath.zestpart'));
      brokenAt = broken == null ? null : '$remotePath.zestpart';
    }
    if (broken != null && brokenAt != null) {
      if (broken.isOf(localPath, total, stat.modified)) {
        try {
          final has = await c.size(brokenAt);
          if (has > 0 && has <= total) {
            offset = has;
            staged = brokenAt;
            tag = broken.tag ?? '';
          }
        } on FtpsException catch (_) {}
      }
      if (staged != brokenAt) await _removeStaged(c, remotePath, brokenAt);
    }
    if (offset > 0) AppLogger.info('FTPS upload resumed at $offset of $total bytes');
    Future<void> send(int from) => c.upload(
          localPath,
          staged,
          offset: from,
          onProgress: onProgress == null ? null : (done) => onProgress(done, total),
          whenCancelled: cancelToken?.whenCancelled,
        );
    try {
      try {
        await send(offset);
      } on FtpsException catch (e) {
        // A server that takes neither REST before STOR nor APPE: the whole file again (STOR
        // replaces what the .zestpart held).
        if (offset == 0 || e.kind != FtpsErrorKind.reply) rethrow;
        AppLogger.info('FTPS upload: the server would not resume (${e.code}); sent from the start');
        offset = 0;
        await send(0);
      }
    } on FtpsException catch (e) {
      if (e.kind == FtpsErrorKind.cancelled) {
        await _removeStaged(c, remotePath, staged);
        throw const TransferCancelledException();
      }
      _forgetIfDropped(c, e);
      // The connection broke: what came stays beside the file, to go on from.
      if (e.kind == FtpsErrorKind.connection || e.kind == FtpsErrorKind.timeout || e.kind == FtpsErrorKind.closed) {
        try {
          // (An upload gone on with under the plain name of an earlier version stays under that
          // name's key, with no tag.)
          await _uploads.remember(
            tag.isEmpty ? _uploadKey(staged) : key,
            localPath: localPath,
            size: total,
            modified: stat.modified,
            tag: tag.isEmpty ? null : tag,
          );
        } catch (_) {}
      } else {
        await _removeStaged(c, remotePath, staged);
      }
      rethrow;
    }
    await _putInPlace(c, staged, remotePath, expected: total, mode: replaced?.mode);
    await _clearLeftStaged(c, remotePath);
  }

  /// A transfer connection that dropped is let go, so the next transfer (Retry in the queue)
  /// opens a new one rather than failing on it again.
  void _forgetIfDropped(FtpsClient c, FtpsException e) {
    if (!_dropped(e) || !identical(c, _transfers)) return;
    _transfers = null;
    unawaited(c.close());
  }

  /// The server's SHA-256 of [path], where it can say one (HASH, XSHA256); else null, and a
  /// transfer is held to its size only.
  Future<String?> sha256(String path) async {
    if (!_client.features.hash) return null;
    try {
      return await _client.sha256(path);
    } on FtpsException catch (_) {
      return null;
    }
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
