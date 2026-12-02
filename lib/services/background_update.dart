import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:path/path.dart' as p;
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/services/app_updater.dart';
import 'package:zestssh/services/update_check_service.dart';
import 'package:zestssh/services/update_manifest.dart';

/// How fast a background download goes at most (about 16 Mbit/s): it never
/// takes the whole connection from the person's sessions.
const int kBackgroundBytesPerSecond = 2000000;

/// After a background download stopped on the network, how long before it
/// is tried again, each time, within one run of the app; then at the next
/// check or start.
const List<Duration> kBackgroundRetryWaits = [Duration(minutes: 5), Duration(minutes: 15), Duration(hours: 1)];

/// Updates downloaded in the background and installed as the app quits
/// (Settings > About, "Download updates in the background", on by default).
///
/// A check that finds a release ([found]) has it downloaded quietly, slowly
/// and resumably, checked and made ready by the same [AppUpdater] steps as
/// Update and restart (the signed manifest's file, from zestssh.com only,
/// its size and SHA-256, into a folder only this account can open, here
/// under the app's own folder so that a download the app quit in the middle
/// of goes on at the next start, [start]). Nothing of the running copy is
/// touched. Once it is ready the app says so quietly ([BackgroundReady]).
///
/// When the app then quits normally ([applyAtQuit], from the app's way out:
/// never a crash or a forced end, which do not get there), what was prepared
/// is checked once more and started with [UpdateThen.atQuit]: the Windows
/// setup or the Linux and macOS helper waits for the app to be gone,
/// installs, and opens nothing; the next start is the new version, and
/// UpdatePending says so (or that it failed, with the log, ZS-1905). Not
/// where Windows would ask to allow it ([AppUpdater.needsAdmin]): that copy
/// keeps Restart to update.
///
/// What is kept between runs is `state.json` in [root]: the release (as the
/// signed manifest named it), its folder, the new copy made beside the
/// running one (Linux, macOS), whether one quit already handed it to the
/// installer (only one ZestSSH does: the file is read and written under a
/// lock), and a release whose install at quit failed (never tried again at
/// every quit; Restart to update offers it).
class BackgroundUpdater {
  BackgroundUpdater({
    required Future<Directory?> Function() root,
    required AppUpdater Function(Directory root) makeUpdater,
    required Future<({String version, int? build})> Function() running,
    int? bytesPerSecond = kBackgroundBytesPerSecond,
    List<Duration> retryWaits = kBackgroundRetryWaits,
    DateTime Function() now = DateTime.now,
  })  : _rootOf = root,
        _makeUpdater = makeUpdater,
        _running = running,
        _rate = bytesPerSecond,
        _retryWaits = retryWaits,
        _now = now;

  final Future<Directory?> Function() _rootOf;
  final AppUpdater Function(Directory root) _makeUpdater;
  final Future<({String version, int? build})> Function() _running;
  final int? _rate;
  final List<Duration> _retryWaits;
  final DateTime Function() _now;

  final _state = ValueNotifier<BackgroundUpdateState>(const BackgroundIdle());

  /// Where the background update is.
  ValueListenable<BackgroundUpdateState> get state => _state;

  Directory? _root;
  AppUpdater? _updater;

  /// The release held (downloading, ready, or waiting for a retry), or null.
  UpdateInfo? _release;

  /// What is kept in state.json besides the release.
  String? _dir;
  String? _staged;
  String? _failed;

  /// The download and prepare under way, and how to stop it.
  Future<void>? _job;
  UpdateCancelToken? _token;
  Timer? _retry;
  int _retries = 0;

  /// Calls one after another: a check, the switch, a quit never cross.
  Future<void> _queue = Future.value();

  bool _started = false;
  bool _off = false;
  bool _paused = false;
  bool _handedOver = false;
  bool _disposed = false;

  /// The updater of [root], once [start] found it.
  AppUpdater? get updater => _updater;

  Future<T> _serial<T>(Future<T> Function() f) {
    final done = _queue.then((_) => f());
    _queue = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  // ── The start ───────────────────────────────────────────────────────

  /// At the start (and when the switch is turned on again): what an earlier
  /// run left is taken up. A release installed meanwhile, or no longer
  /// newer, is cleared away; one handed to the installer at the last quit
  /// that did not go in is noted as failed (not tried again at quit), unless
  /// it was only put off (ZestSSH open again then: [updateSkippedMarkerFor]);
  /// a download left halfway goes on; a ready one is checked again and made
  /// ready once more.
  Future<void> start() => _serial(() async {
        _off = false;
        if (_disposed) return;
        if (!_started) await _restore();
        _kick();
      });

  Future<void> _restore() async {
    _started = true;
    final root = await _openRoot();
    if (root == null) return;
    final saved = await _read();
    await _sweep(keep: saved?.dir);
    if (saved == null) return;
    _failed = saved.failed;
    final release = saved.release;
    final dir = saved.dir;
    if (release == null || dir == null) return;
    _release = release;
    _dir = dir;
    _staged = saved.staged;
    final key = _keyOf(release);
    final now = await _running();
    final notNewer = compareReleases(release.version, release.build, now.version, now.build) <= 0;
    if (saved.applying != null) {
      await _write(applying: null);
      if (notNewer) {
        // In: everything of it goes.
        await _discard(keepFailed: _failed != key);
        return;
      }
      final log = _logIn(dir);
      if (log == null || !File(updateSkippedMarkerFor(log)).existsSync()) {
        // Handed to the installer and not in: never again at every quit;
        // Restart to update offers it, today's way, with its log.
        _failed = key;
        await _discard(keepFailed: true);
        return;
      }
      // Put off (ZestSSH open again then): made ready again below.
    }
    if (notNewer || _failed == key) {
      await _discard(keepFailed: !notNewer);
      return;
    }
    if (!(_updater?.adoptWorkDir(release.version, dir) ?? false)) {
      await _discard(keepFailed: true);
    }
  }

  // ── A release found ─────────────────────────────────────────────────

  /// A check found [info]. The one held already goes on (or, where it
  /// stopped, is tried again); a newer one takes its place: what was held is
  /// stopped and deleted, and the newer one downloaded. An older one, or one
  /// whose install at quit failed here, changes nothing.
  Future<void> found(UpdateInfo info) => _serial(() async {
        if (_off || _disposed || info.package == null) return;
        if (!_started) await _restore();
        if (_updater == null) return;
        if (_failed == _keyOf(info)) return;
        final held = _release;
        if (held != null && sameRelease(held, info)) {
          _retries = 0;
          _kick();
          return;
        }
        if (held != null && compareReleases(info.version, info.build, held.version, held.build) <= 0) return;
        final now = await _running();
        if (compareReleases(info.version, info.build, now.version, now.build) <= 0) return;
        // A newer release than the one held: that one goes.
        await _stopJob();
        await _discard(keepFailed: true);
        _release = info;
        _retries = 0;
        _kick();
      });

  // ── The switch ──────────────────────────────────────────────────────

  /// The switch turned off: whatever is under way stops, and everything
  /// downloaded or made ready is deleted. Nothing is installed at quit.
  Future<void> turnOff() => _serial(() async {
        _off = true;
        await _stopJob();
        if (_root == null) await _openRoot();
        await _discard();
        _set(const BackgroundIdle());
      });

  // ── Update and restart from the dialog ──────────────────────────────

  /// What is ready for [info], started as [then] asks: the update's dialog
  /// uses it instead of downloading again (Restart to update). Null where
  /// [info] is not the release made ready.
  PreparedUpdate? preparedFor(UpdateInfo info, UpdateThen then) {
    final s = _state.value;
    final updater = _updater;
    if (s is! BackgroundReady || updater == null || !sameRelease(s.info, info)) return null;
    return updater.retarget(s.prepared, then);
  }

  /// The update's dialog downloads by itself (its release is not ready
  /// here): the background download stops meanwhile, its part kept.
  Future<void> pause() async {
    _paused = true;
    _retry?.cancel();
    await _stopJob();
  }

  /// The dialog is done without quitting: the background goes on.
  void resume() {
    _paused = false;
    _kick();
  }

  /// The update's own restart started the installer ([handed] true): the
  /// app's quit then installs nothing more. False again where it did not quit.
  void handedOver(bool handed) => _handedOver = handed;

  // ── The quit ────────────────────────────────────────────────────────

  /// The app quits normally: the update made ready is checked once more and
  /// handed to the setup or the helper, which installs it once the app is
  /// gone and opens nothing. [note] runs once it is checked, just before the
  /// start (UpdatePending); [unnote] where the start then failed. Only one
  /// ZestSSH hands it over: state.json says so under a lock. True where it
  /// was handed over. Never throws. It waits for a check's work under way
  /// (a newer release found clears the ready one away), as calls here do.
  Future<bool> applyAtQuit({
    Future<void> Function(PreparedUpdate prepared)? note,
    Future<void> Function()? unnote,
  }) =>
      _serial(() => _applyAtQuit(note: note, unnote: unnote));

  Future<bool> _applyAtQuit({
    Future<void> Function(PreparedUpdate prepared)? note,
    Future<void> Function()? unnote,
  }) async {
    try {
      if (_off || _handedOver || _disposed) return false;
      final s = _state.value;
      final updater = _updater;
      if (s is! BackgroundReady || !s.atQuit || updater == null) return false;
      final lock = await _lock();
      if (lock == null) return false;
      try {
        final saved = await _read();
        final held = saved?.release;
        if (held == null || !sameRelease(held, s.info) || saved!.applying != null) return false;
        final prepared = updater.retarget(s.prepared, UpdateThen.atQuit);
        // Set as soon as the "applying" marker may have been written: any
        // failure from then on, before or at the installer's start, clears it
        // (and the note, however far it got), so the next launch does not
        // take this release for one whose install failed and the next quit
        // tries again.
        var marked = false;
        try {
          await updater.launch(prepared, beforeStart: () async {
            try {
              final skipped = File(updateSkippedMarkerFor(prepared.logPath));
              if (await skipped.exists()) await skipped.delete();
            } on FileSystemException {
              // (A marker that stays says only that a quit put it off.)
            }
            marked = true;
            await _write(applying: _now().toUtc().toIso8601String(), locked: true);
            await note?.call(prepared);
          });
        } catch (_) {
          if (marked) {
            try {
              await _write(applying: null, locked: true);
            } catch (_) {
              // (The failure below is what is reported.)
            }
            try {
              await unnote?.call();
            } catch (_) {
              // (Likewise.)
            }
          }
          rethrow;
        }
        _set(BackgroundApplied(s.info));
        return true;
      } finally {
        await _unlock(lock);
      }
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    _disposed = true;
    _retry?.cancel();
    _token?.cancel();
  }

  // ── The work ────────────────────────────────────────────────────────

  /// Starts the download and prepare of the release held, where none runs,
  /// nothing stops it, and it is not ready yet.
  void _kick() {
    if (_off || _paused || _disposed || _job != null || _release == null || _updater == null) return;
    final s = _state.value;
    if (s is BackgroundReady && sameRelease(s.info, _release!)) return;
    if (s is BackgroundApplied) return;
    _retry?.cancel();
    final token = _token = UpdateCancelToken();
    _job = _work(_release!, token).whenComplete(() {
      _job = null;
      if (identical(_token, token)) _token = null;
    });
  }

  Future<void> _stopJob() async {
    _retry?.cancel();
    _token?.cancel();
    final job = _job;
    if (job != null) {
      try {
        await job;
      } catch (_) {}
    }
  }

  Future<void> _work(UpdateInfo info, UpdateCancelToken token) async {
    final updater = _updater!;
    try {
      final check = updater.check(info);
      if (check is! CanInstall) {
        // Not for this copy (folder, package manager, disk image): the
        // update's dialog says why, as it always did.
        _set(const BackgroundIdle());
        return;
      }
      _dir = (await updater.workDirFor(info.version)).path;
      await _write();
      var file = updater.downloadedFile(info)!;
      if (!await updater.stillTheRelease(file, info)) {
        if (token.cancelled) return;
        _set(BackgroundDownloading(info, 0, info.package!.size));
        var shown = -1;
        file = await updater.download(info, cancel: token, resume: true, bytesPerSecond: _rate, onProgress: (got, total) {
          final percent = total <= 0 ? 0 : got * 100 ~/ total;
          if (percent == shown) return;
          shown = percent;
          _set(BackgroundDownloading(info, got, total));
        });
      }
      if (token.cancelled) return;
      _set(BackgroundPreparing(info));
      final now = await _running();
      final prepared = await updater.prepare(info, file, check.target,
          currentVersion: now.version, currentBuild: now.build, reopen: false, lowPriority: true);
      if (token.cancelled) {
        if (prepared.staged != null) await _deletePath(prepared.staged!);
        return;
      }
      _staged = prepared.staged;
      await _write();
      _retries = 0;
      _set(BackgroundReady(info, prepared, atQuit: !updater.needsAdmin(check.target)));
    } on UpdateCancelled {
      if (!_off) _set(const BackgroundIdle());
    } on UpdateFailure catch (f) {
      if (token.cancelled) return;
      _set(BackgroundFailed(info, f));
      if (f.code == ErrorCodes.updateDownloadFailed && _retries < _retryWaits.length) {
        final wait = _retryWaits[_retries++];
        _retry?.cancel();
        _retry = Timer(wait, () => _serial(() async => _kick()));
      }
    } catch (e) {
      if (token.cancelled) return;
      _set(BackgroundFailed(info, UpdateFailure(ErrorCodes.updateDownloadFailed, 'The background update stopped: $e', e)));
    }
  }

  void _set(BackgroundUpdateState s) {
    if (_disposed) return;
    _state.value = s;
  }

  // ── What is kept ────────────────────────────────────────────────────

  Future<Directory?> _openRoot() async {
    if (_root != null) return _root;
    try {
      final root = await _rootOf();
      if (root == null) return null;
      await root.create(recursive: true);
      // A folder others may write in could hold a state.json of theirs.
      if (!Platform.isWindows && FileStat.statSync(root.path).mode & 0x12 != 0) return null;
      _root = root;
      _updater = _makeUpdater(root);
      return root;
    } catch (_) {
      return null;
    }
  }

  File get _stateFile => File(p.join(_root!.path, 'state.json'));

  Future<_Saved?> _read() async {
    if (_root == null) return null;
    try {
      final raw = jsonDecode(await _stateFile.readAsString());
      if (raw is! Map) return null;
      String? text(String k) => raw[k] is String ? raw[k] as String : null;
      final release = releaseFromJson(raw['release']);
      final dir = text('dir');
      final held = release != null && dir != null;
      return _Saved(held ? release : null, held ? dir : null,
          staged: text('staged'), failed: text('failed'), applying: text('applying'));
    } catch (_) {
      return null;
    }
  }

  /// Writes what is held. [applying] (a sentinel default keeps what is
  /// there) is the time a quit handed it over, or null.
  Future<void> _write({Object? applying = _keep, bool locked = false}) async {
    final root = _root;
    final release = _release;
    if (root == null) return;
    final lock = locked ? null : await _lock();
    try {
      final String? applyingNow = identical(applying, _keep) ? (await _read())?.applying : applying as String?;
      if (release == null || _dir == null) {
        if (_failed == null) {
          if (await _stateFile.exists()) await _stateFile.delete();
          return;
        }
      }
      final json = <String, Object?>{
        'v': 1,
        if (release != null) 'release': releaseToJson(release),
        if (_dir != null) 'dir': _dir,
        if (_staged != null) 'staged': _staged,
        if (_failed != null) 'failed': _failed,
        'applying': ?applyingNow,
      };
      final tmp = File('${_stateFile.path}.new');
      await tmp.writeAsString(jsonEncode(json), flush: true);
      await tmp.rename(_stateFile.path);
    } catch (_) {
      // (Kept in memory: the next write tries again.)
    } finally {
      if (lock != null) await _unlock(lock);
    }
  }

  /// Deletes the release held: its folder, the copy made beside the running
  /// one, and what state.json says of it ([keepFailed]: the release whose
  /// install at quit failed stays noted).
  Future<void> _discard({bool keepFailed = false}) async {
    final dir = _dir;
    final staged = _staged;
    _release = null;
    _dir = null;
    _staged = null;
    if (!keepFailed) _failed = null;
    _set(const BackgroundIdle());
    if (dir != null && _root != null && p.equals(p.dirname(p.normalize(dir)), p.normalize(_root!.path))) {
      await _deletePath(dir);
    }
    if (staged != null && _isStagedName(staged)) await _deletePath(staged);
    await _write(applying: null);
  }

  /// A copy made beside the running one by [AppUpdater.prepare] (Linux:
  /// `.zestssh-update-<version>-<random>`; macOS: `.<name>-update-<version>-<random>.app`).
  static bool _isStagedName(String path) {
    final name = p.basename(path);
    return name.startsWith('.zestssh-update-') || (name.startsWith('.') && name.contains('-update-') && name.endsWith('.app'));
  }

  /// Folders of earlier releases left in [root] (an update made by hand,
  /// the switch turned off while the app was not running): all but [keep].
  Future<void> _sweep({String? keep}) async {
    final root = _root;
    if (root == null) return;
    try {
      await for (final e in root.list(followLinks: false)) {
        if (e is! Directory || !p.basename(e.path).startsWith('zestssh-update-')) continue;
        if (keep != null && p.equals(p.normalize(e.path), p.normalize(keep))) continue;
        await _deletePath(e.path);
      }
    } on FileSystemException {
      // (Tried again at the next start.)
    }
  }

  static Future<void> _deletePath(String path) async {
    try {
      final d = Directory(path);
      if (await d.exists()) await d.delete(recursive: true);
    } on FileSystemException {
      // (Left for the next sweep.)
    }
  }

  /// The installer's or the helper's log in [dir], where there is one.
  static String? _logIn(String dir) {
    for (final name in const ['setup.log', 'swap.log']) {
      final log = p.join(dir, name);
      if (File(log).existsSync() || File(updateSkippedMarkerFor(log)).existsSync()) return log;
    }
    return null;
  }

  Future<RandomAccessFile?> _lock() async {
    final root = _root;
    if (root == null) return null;
    RandomAccessFile? f;
    try {
      f = await File(p.join(root.path, 'state.lock')).open(mode: FileMode.append);
      await f.lock(FileLock.blockingExclusive).timeout(const Duration(seconds: 3));
      return f;
    } catch (_) {
      try {
        await f?.close();
      } catch (_) {}
      return null;
    }
  }

  static Future<void> _unlock(RandomAccessFile f) async {
    try {
      await f.unlock();
    } catch (_) {}
    try {
      await f.close();
    } catch (_) {}
  }
}

const Object _keep = Object();

class _Saved {
  const _Saved(this.release, this.dir, {this.staged, this.failed, this.applying});
  final UpdateInfo? release;
  final String? dir;
  final String? staged;
  final String? failed;
  final String? applying;
}

/// "version+build", as a release is noted ("4.4.0+330"), or the version.
String _keyOf(UpdateInfo info) => info.build == null ? info.version : '${info.version}+${info.build}';

/// Whether [a] and [b] are one release: the same version, build and file.
bool sameRelease(UpdateInfo a, UpdateInfo b) =>
    a.version == b.version && a.build == b.build && a.package?.sha256 == b.package?.sha256;

/// [info] as state.json keeps it.
Map<String, Object?> releaseToJson(UpdateInfo info) => {
      'version': info.version,
      if (info.build != null) 'build': info.build,
      'downloadUrl': info.downloadUrl,
      if (info.notes != null) 'notes': info.notes,
      'critical': info.critical,
      if (info.package != null)
        'package': {'url': info.package!.url.toString(), 'sha256': info.package!.sha256, 'size': info.package!.size},
    };

/// A release read back from state.json, held to what a signed manifest may
/// name (UpdatePackage.parse: an https URL on zestssh.com/downloads/ only, a
/// SHA-256, a size), or null.
UpdateInfo? releaseFromJson(Object? raw) {
  if (raw is! Map) return null;
  final version = raw['version'];
  final downloadUrl = raw['downloadUrl'];
  final build = raw['build'];
  final notes = raw['notes'];
  final pkg = UpdatePackage.parse(raw['package']);
  if (version is! String || !RegExp(r'^\d+(\.\d+){0,3}$').hasMatch(version) || downloadUrl is! String || pkg == null) {
    return null;
  }
  final page = Uri.tryParse(downloadUrl);
  if (page == null || page.scheme != 'https') return null;
  return UpdateInfo(
    version: version,
    build: build is int ? build : null,
    downloadUrl: downloadUrl,
    notes: notes is String ? notes : null,
    critical: raw['critical'] == true,
    package: pkg,
  );
}

/// Where a background update is ([BackgroundUpdater.state]).
sealed class BackgroundUpdateState {
  const BackgroundUpdateState();

  /// The release it is about, or null.
  UpdateInfo? get info => null;
}

/// Nothing held: none found yet, the switch off, or none for this copy.
class BackgroundIdle extends BackgroundUpdateState {
  const BackgroundIdle();
}

/// Downloading quietly.
class BackgroundDownloading extends BackgroundUpdateState {
  const BackgroundDownloading(this.info, this.received, this.total);
  @override
  final UpdateInfo info;
  final int received;
  final int total;
}

/// Downloaded and checked; being made ready (unpacked or copied beside the
/// running copy on Linux and macOS).
class BackgroundPreparing extends BackgroundUpdateState {
  const BackgroundPreparing(this.info);
  @override
  final UpdateInfo info;
}

/// Ready: installed as the app quits ([atQuit]), or (a Windows copy for
/// every account, which Windows asks about) with Restart to update only.
class BackgroundReady extends BackgroundUpdateState {
  const BackgroundReady(this.info, this.prepared, {required this.atQuit});
  @override
  final UpdateInfo info;
  final PreparedUpdate prepared;
  final bool atQuit;
}

/// It stopped ([failure]); tried again later, and the update's dialog
/// offers it as always.
class BackgroundFailed extends BackgroundUpdateState {
  const BackgroundFailed(this.info, this.failure);
  @override
  final UpdateInfo info;
  final UpdateFailure failure;
}

/// Handed to the setup or the helper as the app quits.
class BackgroundApplied extends BackgroundUpdateState {
  const BackgroundApplied(this.info);
  @override
  final UpdateInfo info;
}
