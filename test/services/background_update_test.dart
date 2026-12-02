import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/services/app_updater.dart';
import 'package:zestssh/services/background_update.dart';
import 'package:zestssh/services/update_check_service.dart';
import 'package:zestssh/services/update_manifest.dart';

/// Updates downloaded in the background and installed as the app quits
/// (lib/services/background_update.dart): found, downloading, ready,
/// superseded, handed to the installer at quit, put off, failed, and what a
/// later start makes of each.
void main() {
  late Directory tmp;
  late Directory root;
  late Directory inst;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('zest-bg-update-test-');
    root = Directory(p.join(tmp.path, 'updates'));
    inst = Directory(p.join(tmp.path, 'ZestSSH'))..createSync();
    File(p.join(inst.path, 'zestssh.exe')).writeAsStringSync('the app');
    File(p.join(inst.path, 'unins000.exe')).writeAsStringSync('its uninstaller');
  });
  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  List<int> bytesOf(String version) => utf8.encode('the setup of $version, byte for byte ' * 300);

  UpdateInfo release(String version, {int? build}) => UpdateInfo(
        version: version,
        build: build,
        downloadUrl: 'https://zestssh.com/download',
        notes: 'What is new in $version.',
        package: UpdatePackage(
          url: Uri.parse('https://zestssh.com/downloads/ZestSSH-$version-Setup.exe'),
          sha256: crypto.sha256.convert(bytesOf(version)).toString(),
          size: bytesOf(version).length,
        ),
      );

  /// A background updater over [root], its site [site], the app at
  /// [running], and what it started.
  (BackgroundUpdater, List<(String, List<String>, ProcessStartMode)>) make(
    _Site site, {
    String running = '3.0.0',
    bool admin = false,
  }) {
    final started = <(String, List<String>, ProcessStartMode)>[];
    final bg = BackgroundUpdater(
      root: () async => root,
      makeUpdater: (r) => AppUpdater(
        tempRoot: r,
        clientFactory: () => MockClient.streaming(site.respond),
        platform: UpdatePlatform.windows,
        executable: p.join(inst.path, 'zestssh.exe'),
        pid: 4242,
        start: (exe, args, {mode = ProcessStartMode.normal}) async {
          started.add((exe, args, mode));
          return _Started();
        },
        windowsNeedsAdmin: (_) => admin,
        resumeWaits: const [],
      ),
      running: () async => (version: running, build: null),
      bytesPerSecond: null,
      retryWaits: const [],
    );
    addTearDown(bg.dispose);
    return (bg, started);
  }

  /// Waits until [bg] gets to a state [done] accepts.
  Future<BackgroundUpdateState> until(BackgroundUpdater bg, bool Function(BackgroundUpdateState s) done) async {
    for (var i = 0; i < 500; i++) {
      if (done(bg.state.value)) return bg.state.value;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('stayed at ${bg.state.value}');
  }

  bool ready(BackgroundUpdateState s) => s is BackgroundReady;

  Map<String, dynamic>? saved() {
    final f = File(p.join(root.path, 'state.json'));
    return f.existsSync() ? jsonDecode(f.readAsStringSync()) as Map<String, dynamic> : null;
  }

  List<String> folders() => root.existsSync()
      ? [for (final d in root.listSync().whereType<Directory>()) p.basename(d.path)]
      : const [];

  group('found, downloading, ready', () {
    test('a release found is downloaded quietly, checked and made ready to go in at quit', () async {
      final site = _Site({for (final v in ['3.0.1']) v: bytesOf(v)});
      final (bg, started) = make(site);
      final seen = <Type>[];
      bg.state.addListener(() => seen.add(bg.state.value.runtimeType));
      await bg.start();
      await bg.found(release('3.0.1'));
      final s = await until(bg, ready) as BackgroundReady;
      expect(s.info.version, '3.0.1');
      expect(s.atQuit, isTrue);
      expect(seen, containsAllInOrder([BackgroundDownloading, BackgroundPreparing, BackgroundReady]));
      expect(started, isEmpty, reason: 'nothing runs before the quit');
      expect(saved()!['release']['version'], '3.0.1');
      expect(File(p.join(saved()!['dir'] as String, 'ZestSSH-3.0.1-Setup.exe')).readAsBytesSync(), bytesOf('3.0.1'));
      expect(site.requests.single.headers['Range'], isNull);
    });

    test('found again while ready, or while it comes: downloaded once', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, _) = make(site);
      await bg.found(release('3.0.1'));
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      await bg.found(release('3.0.1'));
      expect(site.requests, hasLength(1));
    });

    test('superseded: a newer release found takes the place of the one ready, which is deleted', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1'), '3.0.2': bytesOf('3.0.2')});
      final (bg, _) = make(site);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      final oldDir = saved()!['dir'] as String;
      await bg.found(release('3.0.2'));
      final s = await until(bg, (s) => s is BackgroundReady && s.info.version == '3.0.2') as BackgroundReady;
      expect(s.prepared.version, '3.0.2');
      expect(Directory(oldDir).existsSync(), isFalse);
      expect(folders(), hasLength(1));
      expect(saved()!['release']['version'], '3.0.2');
      // An older one found afterwards changes nothing.
      await bg.found(release('3.0.1'));
      expect((bg.state.value as BackgroundReady).info.version, '3.0.2');
    });

    test('a release that is not newer than this copy is not downloaded', () async {
      final site = _Site({'3.0.0': bytesOf('3.0.0')});
      final (bg, _) = make(site);
      await bg.found(release('3.0.0'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(bg.state.value, isA<BackgroundIdle>());
      expect(site.requests, isEmpty);
    });

    test('a copy that cannot install it itself downloads nothing (the dialog says why, as always)', () async {
      File(p.join(inst.path, 'unins000.exe')).deleteSync();
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, _) = make(site);
      await bg.found(release('3.0.1'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(bg.state.value, isA<BackgroundIdle>());
      expect(site.requests, isEmpty);
    });

    test('a file that is not the signed one fails (ZS-1903), and nothing is kept of it', () async {
      final site = _Site({'3.0.1': utf8.encode('something else ' * 300)});
      final (bg, _) = make(site);
      final info = release('3.0.1');
      await bg.found(UpdateInfo(
          version: info.version,
          downloadUrl: info.downloadUrl,
          package: UpdatePackage(url: info.package!.url, sha256: info.package!.sha256, size: utf8.encode('something else ' * 300).length)));
      final s = await until(bg, (s) => s is BackgroundFailed) as BackgroundFailed;
      expect(s.failure.code, ErrorCodes.updateFileMismatch);
      final dir = saved()!['dir'] as String;
      expect(Directory(dir).listSync().where((e) => e.path.endsWith('.part') || e.path.endsWith('.exe')), isEmpty);
    });
  });

  group('the app quit while the download was half done', () {
    test('the next start picks it up where it stopped (a range from the bytes held), and checks it as one file',
        () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')})..dropAfter = 2000;
      final (first, _) = make(site);
      await first.found(release('3.0.1'));
      final s = await until(first, (s) => s is BackgroundFailed) as BackgroundFailed;
      expect(s.failure.code, ErrorCodes.updateDownloadFailed);
      final dir = saved()!['dir'] as String;
      final part = File(p.join(dir, 'ZestSSH-3.0.1-Setup.exe.part'));
      expect(part.lengthSync(), 2000, reason: 'kept for the next start');
      first.dispose();

      final (next, _) = make(site);
      await next.start();
      final r = await until(next, ready) as BackgroundReady;
      expect(r.info.version, '3.0.1', reason: 'the release came back from state.json, no check needed');
      expect(site.requests.last.headers['Range'], 'bytes=2000-');
      expect(File(p.join(dir, 'ZestSSH-3.0.1-Setup.exe')).readAsBytesSync(), bytesOf('3.0.1'));
    });

    test('a site that sends all of it again is taken from the start, hashed afresh', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')})..dropAfter = 1500;
      final (first, _) = make(site);
      await first.found(release('3.0.1'));
      await until(first, (s) => s is BackgroundFailed);
      first.dispose();
      site.ranges = false;
      final (next, _) = make(site);
      await next.start();
      await until(next, ready);
    });
  });

  test('review: a preferences failure before installer launch allows retry at the next quit', () async {
    final site = _Site({'3.0.1': bytesOf('3.0.1')});
    final (bg, started) = make(site);
    await bg.found(release('3.0.1'));
    await until(bg, ready);
    expect(await bg.applyAtQuit(note: (_) async => throw StateError('preferences unavailable')), isFalse);
    expect(started, isEmpty);
    final (reopened, _) = make(site);
    await reopened.start();
    expect(saved()?['failed'], isNull, reason: 'the installer has never been started');
  });

  group('the quit', () {
    test('Windows: the setup is started detached, silent, with /ONQUIT and the app\'s process id, never /RELAUNCH',
        () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, started) = make(site);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      PreparedUpdate? noted;
      expect(await bg.applyAtQuit(note: (prepared) async => noted = prepared), isTrue);
      final (exe, args, mode) = started.single;
      expect(exe, endsWith('ZestSSH-3.0.1-Setup.exe'));
      expect(mode, ProcessStartMode.detached);
      expect(args, containsAll(['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/FROMAPP', '/ONQUIT=4242']));
      expect(args, isNot(contains('/RELAUNCH')));
      expect(args.last, startsWith('/LOG='));
      expect(noted!.version, '3.0.1');
      expect(noted!.waitsForSetupLog, isFalse, reason: 'the app does not wait at quit');
      expect(bg.state.value, isA<BackgroundApplied>());
      expect(saved()!['applying'], isNotNull);
    });

    // The quit ran beside a check's work: a newer release found just before
    // it cleared the ready one's folder away and rewrote state.json while
    // the quit was starting that release's installer.
    test('a quit while a newer release is being taken up waits for it, and starts nothing of the old one', () async {
      final site = _Site({for (final v in ['3.0.1', '3.0.2']) v: bytesOf(v)});
      final started = <List<String>>[];
      // The check's work held at its first step until [gate] opens.
      final gate = Completer<void>();
      var held = false;
      final bg = BackgroundUpdater(
        root: () async => root,
        makeUpdater: (r) => AppUpdater(
          tempRoot: r,
          clientFactory: () => MockClient.streaming(site.respond),
          platform: UpdatePlatform.windows,
          executable: p.join(inst.path, 'zestssh.exe'),
          pid: 4242,
          start: (exe, args, {mode = ProcessStartMode.normal}) async {
            started.add(args);
            return _Started();
          },
          windowsNeedsAdmin: (_) => false,
          resumeWaits: const [],
        ),
        running: () async {
          if (held) await gate.future;
          return (version: '3.0.0', build: null);
        },
        bytesPerSecond: null,
        retryWaits: const [],
      );
      addTearDown(bg.dispose);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      held = true;
      final newer = bg.found(release('3.0.2'));
      final quit = bg.applyAtQuit();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      gate.complete();
      expect(await quit, isFalse, reason: 'the release ready before is being cleared away');
      await newer;
      expect(started, isEmpty);
    });

    test('two ZestSSH on one computer: only the first to quit hands it over', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (a, startedA) = make(site);
      await a.found(release('3.0.1'));
      await until(a, ready);
      final (b, startedB) = make(site);
      await b.start();
      await until(b, ready);
      expect(await a.applyAtQuit(), isTrue);
      expect(await b.applyAtQuit(), isFalse);
      expect(startedA, hasLength(1));
      expect(startedB, isEmpty);
    });

    test('nothing goes in at quit while it is not ready, or where the update\'s own restart started it', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, started) = make(site);
      expect(await bg.applyAtQuit(), isFalse);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      bg.handedOver(true);
      expect(await bg.applyAtQuit(), isFalse);
      expect(started, isEmpty);
    });

    test('a Windows copy for every account (Windows would ask): ready, but never installed at quit', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, started) = make(site, admin: true);
      await bg.found(release('3.0.1'));
      final s = await until(bg, ready) as BackgroundReady;
      expect(s.atQuit, isFalse);
      expect(await bg.applyAtQuit(), isFalse);
      expect(started, isEmpty);
      // Restart to update still has it, the way it always went (UAC waited for).
      final restart = bg.preparedFor(release('3.0.1'), UpdateThen.reopen)!;
      expect(restart.arguments, contains('/RELAUNCH'));
      expect(restart.waitsForSetupLog, isTrue);
    });

    test('the file changed after it was made ready: nothing is started or noted, and the next start downloads it again',
        () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, started) = make(site);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      final dir = saved()!['dir'] as String;
      File(p.join(dir, 'ZestSSH-3.0.1-Setup.exe')).writeAsStringSync('changed');
      var noted = false;
      expect(await bg.applyAtQuit(note: (_) async => noted = true), isFalse);
      expect(started, isEmpty);
      expect(noted, isFalse);
      bg.dispose();

      final (next, _) = make(site);
      await next.start();
      await until(next, ready);
      expect(site.requests, hasLength(2));
    });

    test('a prepared file deleted while the app ran is downloaded again at the next start', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, _) = make(site);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      bg.dispose();
      File(p.join(saved()!['dir'] as String, 'ZestSSH-3.0.1-Setup.exe')).deleteSync();
      final (next, _) = make(site);
      await next.start();
      await until(next, ready);
      expect(site.requests, hasLength(2));
    });

    test('a start of the process that fails takes the note back', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final bg = BackgroundUpdater(
        root: () async => root,
        makeUpdater: (r) => AppUpdater(
          tempRoot: r,
          clientFactory: () => MockClient.streaming(site.respond),
          platform: UpdatePlatform.windows,
          executable: p.join(inst.path, 'zestssh.exe'),
          pid: 4242,
          start: (exe, args, {mode = ProcessStartMode.normal}) async => throw const ProcessException('setup', [], 'no'),
          windowsNeedsAdmin: (_) => false,
        ),
        running: () async => (version: '3.0.0', build: null),
        bytesPerSecond: null,
      );
      addTearDown(bg.dispose);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      var noted = 0;
      expect(await bg.applyAtQuit(note: (_) async => noted++, unnote: () async => noted--), isFalse);
      expect(noted, 0);
      expect(saved()!['applying'], isNull);
    });
  });

  group('the start after a quit that handed it over', () {
    Future<String> handedOver(_Site site) async {
      final (bg, _) = make(site);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      expect(await bg.applyAtQuit(), isTrue);
      bg.dispose();
      return saved()!['dir'] as String;
    }

    test('it went in: everything of it is cleared away', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final dir = await handedOver(site);
      final (next, _) = make(site, running: '3.0.1');
      await next.start();
      expect(next.state.value, isA<BackgroundIdle>());
      expect(Directory(dir).existsSync(), isFalse);
      expect(saved(), isNull);
    });

    test('put off (ZestSSH open again then): ready again, and goes in at the next quit', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final dir = await handedOver(site);
      File(updateSkippedMarkerFor(p.join(dir, 'setup.log'))).writeAsStringSync('ZestSSH is open again');
      final (next, started) = make(site);
      await next.start();
      await until(next, ready);
      expect(site.requests, hasLength(1), reason: 'the file kept is used');
      expect(await next.applyAtQuit(), isTrue);
      expect(started, hasLength(1));
      expect(File(updateSkippedMarkerFor(p.join(dir, 'setup.log'))).existsSync(), isFalse,
          reason: 'a marker of an earlier quit says nothing of this one');
    });

    test('failed: noted, never tried again at quit, nor downloaded again; a newer release is', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1'), '3.0.2': bytesOf('3.0.2')});
      final dir = await handedOver(site);
      final (next, started) = make(site);
      await next.start();
      expect(next.state.value, isA<BackgroundIdle>());
      expect(Directory(dir).existsSync(), isFalse);
      expect(saved()!['failed'], '3.0.1');
      await next.found(release('3.0.1'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(next.state.value, isA<BackgroundIdle>());
      expect(site.requests, hasLength(1));
      expect(await next.applyAtQuit(), isFalse);
      expect(started, isEmpty);
      await next.found(release('3.0.2'));
      await until(next, ready);
    });
  });

  group('the switch', () {
    test('off: what runs stops, everything downloaded is deleted, nothing goes in at quit', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, started) = make(site);
      await bg.found(release('3.0.1'));
      await until(bg, ready);
      await bg.turnOff();
      expect(bg.state.value, isA<BackgroundIdle>());
      expect(folders(), isEmpty);
      expect(saved(), isNull);
      expect(await bg.applyAtQuit(), isFalse);
      await bg.found(release('3.0.1'));
      expect(site.requests, hasLength(1), reason: 'off, a check downloads nothing');
      expect(started, isEmpty);
      // On again: the release known is downloaded.
      await bg.start();
      await bg.found(release('3.0.1'));
      await until(bg, ready);
    });
  });

  group('Restart to update from the dialog', () {
    test('the file made ready is started as asked: reopen with /RELAUNCH, stay without; same file, checked again',
        () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')});
      final (bg, _) = make(site);
      expect(bg.preparedFor(release('3.0.1'), UpdateThen.reopen), isNull);
      await bg.found(release('3.0.1'));
      final s = await until(bg, ready) as BackgroundReady;
      final reopen = bg.preparedFor(release('3.0.1'), UpdateThen.reopen)!;
      final stay = bg.preparedFor(release('3.0.1'), UpdateThen.stay)!;
      expect(reopen.executable, s.prepared.executable);
      expect(reopen.arguments, contains('/RELAUNCH'));
      expect(stay.arguments, isNot(contains('/RELAUNCH')));
      expect(reopen.arguments.where((a) => a.startsWith('/ONQUIT')), isEmpty);
      expect(reopen.checks.single.sha256, release('3.0.1').package!.sha256);
      expect(bg.preparedFor(release('3.0.2'), UpdateThen.reopen), isNull, reason: 'another release is not it');
    });

    test('pause keeps the part; resume goes on from it', () async {
      final site = _Site({'3.0.1': bytesOf('3.0.1')})..hold = Completer<void>();
      final (bg, _) = make(site);
      await bg.found(release('3.0.1'));
      await until(bg, (s) => s is BackgroundDownloading);
      // (A real connection ends as its client is closed; this one's answer is let go.)
      final paused = bg.pause();
      site.hold!.complete();
      site.hold = null;
      await paused;
      expect(bg.state.value, isA<BackgroundIdle>());
      bg.resume();
      await until(bg, ready);
    });
  });

  test('state.json is read back only as a signed manifest may name a release', () {
    final good = releaseToJson(release('3.0.1', build: 300));
    expect(releaseFromJson(good)!.build, 300);
    expect(sameRelease(releaseFromJson(good)!, release('3.0.1', build: 300)), isTrue);
    final elsewhere = {...good, 'package': {...(good['package'] as Map), 'url': 'https://example.com/ZestSSH-3.0.1-Setup.exe'}};
    expect(releaseFromJson(elsewhere), isNull);
    final notHex = {...good, 'package': {...(good['package'] as Map), 'sha256': 'zz'}};
    expect(releaseFromJson(notHex), isNull);
    expect(releaseFromJson({...good, 'version': '../../x'}), isNull);
  });
}

/// The site: each release's file by its version; with [ranges] it answers a
/// Range with 206; [dropAfter] ends the first answer after that many bytes;
/// [hold] keeps every answer back until it completes.
class _Site {
  _Site(this.files);

  final Map<String, List<int>> files;
  final requests = <http.BaseRequest>[];
  bool ranges = true;
  int? dropAfter;
  Completer<void>? hold;

  Future<http.StreamedResponse> respond(http.BaseRequest r, Stream<List<int>> _) async {
    requests.add(r);
    final name = r.url.pathSegments.last;
    final version = RegExp(r'ZestSSH-(.+)-Setup\.exe').firstMatch(name)?.group(1);
    final body = files[version];
    if (body == null) return http.StreamedResponse(const Stream.empty(), 404);
    final range = r.headers['Range'];
    var from = 0;
    if (range != null && ranges) from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
    final rest = body.sublist(from);
    final drop = dropAfter;
    dropAfter = null;
    final waitFor = hold;
    Stream<List<int>> stream() async* {
      if (waitFor != null) await waitFor.future;
      for (var i = 0; i < rest.length; i += 500) {
        if (drop != null && i >= drop) throw http.ClientException('Connection closed while receiving data');
        yield rest.sublist(i, i + 500 > rest.length ? rest.length : i + 500);
      }
    }

    return http.StreamedResponse(
      stream(),
      from > 0 ? 206 : 200,
      contentLength: rest.length,
      headers: from > 0 ? {'content-range': 'bytes $from-${body.length - 1}/${body.length}'} : const {},
    );
  }
}

class _Started implements Process {
  @override
  int get pid => 777;
  @override
  Future<int> get exitCode => Completer<int>().future;
  @override
  IOSink get stdin => throw UnimplementedError();
  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}
