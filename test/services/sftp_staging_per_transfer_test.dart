import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/services/sftp_transfer_safety.dart';

import '../helpers/played_sftp_host.dart';

/// Two transfers to one place at the same time each write a staging file of
/// their own, through the app's file service with the host played by the
/// test.
///
/// Every transfer to a place wrote the one file `<place>.zestpart`, opened
/// with truncation. Two downloads to one file of this device wrote into each
/// other (on Windows the first was then put in place as whole: the start of
/// the other file, a hole, and its own end), and two uploads to one file of
/// a host wrote into one file there, the first to end putting it in place
/// while the other still wrote to it.
void main() {
  Uint8List filled(int length, int byte) =>
      Uint8List(length)..fillRange(0, length, byte);

  /// The app's file service on a connection of its own to [host].
  Future<SftpService> service(PlayedSftpHost host) async {
    final sftp = SftpService(host.connect().client);
    await sftp.open();
    addTearDown(sftp.close);
    return sftp;
  }

  /// Waits until [so] is so.
  Future<void> until(bool Function() so) async {
    for (var i = 0; i < 2000 && !so(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(so(), isTrue, reason: 'it never came to that');
  }

  List<String> namesIn(Directory folder) =>
      [for (final entry in folder.listSync()) entry.uri.pathSegments.last]
        ..sort();

  group('downloads to one file of this device', () {
    late Directory folder;
    late PlayedSftpHost host;
    late String local;
    final a = filled(200000, 0x41);
    final b = filled(300000, 0x42);

    setUp(() async {
      folder = await Directory.systemTemp.createTemp('zest-app-staging-test');
      addTearDown(() => folder.delete(recursive: true));
      local = '${folder.path}${Platform.pathSeparator}config.yml';
      host = PlayedSftpHost()
        ..files['/srv/a/config.yml'] = PlayedFile(a)
        ..files['/srv/b/config.yml'] = PlayedFile(b);
    });

    /// Holds the answers to the reads of [path] from the [from]th on, until
    /// what it gives is completed; and says how many reads came.
    (Completer<void>, int Function()) holdReads(
      String path, {
      required int from,
    }) {
      final gate = Completer<void>();
      var reads = 0;
      host.waitsFor = (request) =>
          request == 'read $path' && ++reads >= from && !gate.isCompleted
          ? gate.future
          : null;
      return (gate, () => reads);
    }

    test(
      'two at the same time: each is whole, the one that ends last has the name, nothing is left',
      () async {
        final first = await service(host);
        final second = await service(host);
        final (gate, reads) = holdReads('/srv/a/config.yml', from: 3);

        final running = first.downloadFileToPath('/srv/a/config.yml', local);
        await until(() => reads() >= 3);
        // While the first is half way: another file to the same place.
        await second.downloadFileToPath('/srv/b/config.yml', local);
        expect(File(local).readAsBytesSync(), b);

        gate.complete();
        await running;
        expect(
          File(local).readAsBytesSync(),
          a,
          reason: 'whole, not a mix of the two',
        );
        expect(namesIn(folder), ['config.yml']);
      },
    );

    test(
      'one that broke off while another ran goes on from its own part the next time',
      () async {
        final first = await service(host);
        final second = await service(host);
        final (gate, reads) = holdReads('/srv/a/config.yml', from: 3);

        final running = first.downloadFileToPath('/srv/a/config.yml', local);
        await until(() => reads() >= 3);
        // The second breaks off after some of it came.
        var readsOfB = 0;
        host.refuses = (request) =>
            request == 'read /srv/b/config.yml' && ++readsOfB == 4
            ? SftpStatusCode.failure
            : null;
        await expectLater(
          second.downloadFileToPath('/srv/b/config.yml', local),
          throwsA(isA<SftpStatusError>()),
        );
        host.refuses = null;
        gate.complete();
        await running;
        expect(File(local).readAsBytesSync(), a);
        final parts = namesIn(
          folder,
        ).where((name) => name.endsWith('.zestpart')).toList();
        expect(
          parts,
          hasLength(1),
          reason: 'what came of the second is kept, to go on from',
        );
        expect(
          parts.single,
          isNot('config.yml.zestpart'),
          reason: 'under a name of its own',
        );
        final had = File(
          '${folder.path}${Platform.pathSeparator}${parts.single}',
        ).lengthSync();
        expect(had, greaterThan(0));

        final firstByte = <int>[];
        await second.downloadFileToPath(
          '/srv/b/config.yml',
          local,
          onProgress: (done, total) => firstByte.add(done),
        );
        expect(File(local).readAsBytesSync(), b);
        expect(
          firstByte.first,
          greaterThan(had),
          reason: 'it went on from what it had, not from the start',
        );
        expect(namesIn(folder), ['config.yml']);
      },
    );

    test(
      'one alone that broke off still goes on from where it stopped, under the plain name',
      () async {
        final sftp = await service(host);
        var reads = 0;
        host.refuses = (request) =>
            request == 'read /srv/a/config.yml' && ++reads == 4
            ? SftpStatusCode.failure
            : null;
        await expectLater(
          sftp.downloadFileToPath('/srv/a/config.yml', local),
          throwsA(isA<SftpStatusError>()),
        );
        host.refuses = null;
        expect(namesIn(folder), [
          'config.yml.zestpart',
          'config.yml.zestpart.meta',
        ]);
        final had = File('$local.zestpart').lengthSync();
        expect(had, greaterThan(0));

        final seen = <int>[];
        await sftp.downloadFileToPath(
          '/srv/a/config.yml',
          local,
          onProgress: (done, total) => seen.add(done),
        );
        expect(File(local).readAsBytesSync(), a);
        expect(seen.first, greaterThan(had));
        expect(namesIn(folder), ['config.yml']);
      },
    );

    test(
      'a part another file left under the plain name is cleared away, as it was',
      () async {
        final sftp = await service(host);
        var reads = 0;
        host.refuses = (request) =>
            request == 'read /srv/a/config.yml' && ++reads == 4
            ? SftpStatusCode.failure
            : null;
        await expectLater(
          sftp.downloadFileToPath('/srv/a/config.yml', local),
          throwsA(isA<SftpStatusError>()),
        );
        host.refuses = null;

        await sftp.downloadFileToPath('/srv/b/config.yml', local);
        expect(File(local).readAsBytesSync(), b);
        expect(namesIn(folder), ['config.yml']);
      },
    );

    test(
      'files of the person\'s own under the staging names are left as they are, the note beside one too',
      () async {
        final sftp = await service(host);
        File('$local.zestpart').writeAsStringSync('unrelated file');
        File('$local.zestpart.meta').writeAsStringSync('unrelated notes');
        await sftp.downloadFileToPath('/srv/a/config.yml', local);
        expect(File(local).readAsBytesSync(), a);
        expect(File('$local.zestpart').readAsStringSync(), 'unrelated file');
        expect(File('$local.zestpart.meta').readAsStringSync(), 'unrelated notes');
        expect(namesIn(folder), ['config.yml', 'config.yml.zestpart', 'config.yml.zestpart.meta']);
      },
    );

    test(
      'a free staging name whose note is a file of the person\'s own is not taken: the note is never written over',
      () async {
        final sftp = await service(host);
        File('$local.zestpart.meta').writeAsStringSync('unrelated notes');
        var reads = 0;
        host.refuses = (request) => request == 'read /srv/a/config.yml' && ++reads == 4 ? SftpStatusCode.failure : null;
        await expectLater(sftp.downloadFileToPath('/srv/a/config.yml', local), throwsA(isA<SftpStatusError>()));
        host.refuses = null;
        expect(File('$local.zestpart.meta').readAsStringSync(), 'unrelated notes');
        expect(File('$local.zestpart').existsSync(), isFalse);
        await sftp.downloadFileToPath('/srv/a/config.yml', local);
        expect(File(local).readAsBytesSync(), a);
        expect(namesIn(folder), ['config.yml', 'config.yml.zestpart.meta']);
      },
    );
  });

  group('the staging file of a download', () {
    late Directory folder;
    late String target;

    setUp(() async {
      folder = await Directory.systemTemp.createTemp('zest-app-staging-test');
      addTearDown(() => folder.delete(recursive: true));
      target = '${folder.path}${Platform.pathSeparator}disk.img';
    });

    Future<DownloadPart> claim(
      String remotePath, {
      String source = 'sftp:one',
    }) => claimDownloadPart(
      target: target,
      allowResume: true,
      remotePath: remotePath,
      remoteSize: 1000,
      remoteMtime: 5,
      source: source,
    );

    test(
      'is one each for downloads that run at the same time, and the plain name again once it is let go',
      () async {
        final first = await claim('/srv/a/disk.img');
        final second = await claim('/srv/b/disk.img');
        final third = await claim('/srv/b/disk.img');
        final paths = {first.file.path, second.file.path, third.file.path};
        expect(paths, hasLength(3));
        expect(first.file.path, '$target.zestpart');
        expect(first.kept && second.kept, isTrue);
        expect(
          third.kept,
          isFalse,
          reason: 'no later download looks under a random name',
        );
        for (final part in [first, second, third]) {
          expect(part.file.existsSync(), isTrue);
          expect(part.resume.isResume, isFalse);
          expect(
            SftpPartialMeta.decode(part.meta.readAsStringSync())!.source,
            'sftp:one',
          );
        }
        await third.remove();
        third.release();
        second.release();
        first.release();

        // What the second left is its own to go on from; the plain name is the first one's.
        second.file.writeAsBytesSync(List.filled(400, 1));
        final again = await claim('/srv/b/disk.img');
        expect(again.file.path, second.file.path);
        expect(again.resume.startOffset, 400);
        again.release();

        // The same path on another server is another file: it goes on from neither.
        final other = await claim('/srv/b/disk.img', source: 'sftp:two');
        expect(other.resume.isResume, isFalse);
        expect(
          other.file.path,
          '$target.zestpart',
          reason: 'what was left under the plain name was cleared away',
        );
        expect(other.file.lengthSync(), 0);
        other.release();
      },
    );

    test(
      'a folder under the plain name is left alone: the download takes a name of its own',
      () async {
        Directory('$target.zestpart').createSync();
        File(
          '$target.zestpart${Platform.pathSeparator}kept.txt',
        ).writeAsStringSync('kept');
        final part = await claim('/srv/a/disk.img');
        addTearDown(part.release);
        expect(part.file.path, isNot('$target.zestpart'));
        expect(
          File(
            '$target.zestpart${Platform.pathSeparator}kept.txt',
          ).readAsStringSync(),
          'kept',
        );
      },
    );

    test('a folder that is not there is said as that', () async {
      await expectLater(
        claimDownloadPart(
          target:
              '${folder.path}${Platform.pathSeparator}none${Platform.pathSeparator}disk.img',
          allowResume: true,
          remotePath: '/srv/a/disk.img',
          remoteSize: 1,
          source: 'sftp:one',
        ),
        throwsA(isA<FileSystemException>()),
      );
      // And nothing stays claimed for it.
      Directory('${folder.path}${Platform.pathSeparator}none').createSync();
      final part = await claimDownloadPart(
        target:
            '${folder.path}${Platform.pathSeparator}none${Platform.pathSeparator}disk.img',
        allowResume: true,
        remotePath: '/srv/a/disk.img',
        remoteSize: 1,
        source: 'sftp:one',
      );
      expect(part.file.path, endsWith('disk.img.zestpart'));
      part.release();
    });
  });

  group('uploads to one file of a host', () {
    const dest = '/srv/shared/report.pdf';
    final a = filled(200000, 0x41);
    final b = filled(300000, 0x42);

    test(
      'two at the same time: each is whole on the host, and neither fails',
      () async {
        final host = PlayedSftpHost()..folders.add('/srv/shared');
        final first = await service(host);
        final second = await service(host);
        final gate = Completer<void>();
        String? firstPart;
        var writes = 0;
        host.waitsFor = (request) {
          if (!request.startsWith('write /srv/shared/report.pdf.')) return null;
          firstPart ??= request.substring('write '.length);
          return request == 'write $firstPart' && ++writes == 3
              ? gate.future
              : null;
        };

        final running = first.uploadFile(dest, a);
        await until(() => writes >= 3);
        await second.uploadFile(dest, b);
        expect(host.files[dest]!.bytes, b);

        gate.complete();
        await running;
        expect(
          host.files[dest]!.bytes,
          a,
          reason: 'whole, not a mix of the two',
        );
        expect(host.namesIn('/srv/shared'), ['report.pdf']);
        final opened = [
          for (final request in host.asked)
            if (request.startsWith('open ') && request.endsWith('.zestpart'))
              request,
        ];
        expect(
          opened.toSet(),
          hasLength(greaterThanOrEqualTo(2)),
          reason: 'a part each',
        );
      },
    );

    test(
      'a file already under the plain staging name is neither written to nor removed',
      () async {
        final host = PlayedSftpHost()
          ..files['$dest.zestpart'] = PlayedFile(filled(10, 0x58));
        final sftp = await service(host);

        await sftp.uploadFile(dest, a);

        expect(host.files[dest]!.bytes, a);
        expect(host.files['$dest.zestpart']!.bytes, filled(10, 0x58));
        expect(host.namesIn('/srv/shared'), [
          'report.pdf',
          'report.pdf.zestpart',
        ]);
      },
    );

    test(
      'an upload the connection ended under leaves its part; the same upload again clears it away first',
      () async {
        final host = PlayedSftpHost()..folders.add('/srv/shared');
        final connection = host.connect();
        final first = SftpService(connection.client);
        await first.open();
        addTearDown(first.close);
        var writes = 0;
        host.waitsFor = (request) {
          if (request.startsWith('write ') && ++writes == 2) {
            connection.drop(const SocketException('Connection reset by peer'));
          }
          return null;
        };
        await expectLater(first.uploadFile(dest, a), throwsA(anything));
        host.waitsFor = null;
        expect(host.namesIn('/srv/shared'), [
          'report.pdf.zestpart',
        ], reason: 'it could not be removed: no connection');

        // Retry, on a connection of its own to the same host and account.
        final again = await service(host);
        await again.uploadFile(dest, a);

        expect(host.files[dest]!.bytes, a);
        expect(host.namesIn('/srv/shared'), [
          'report.pdf',
        ], reason: 'nothing of the first try is left beside it');
        expect(host.asked, contains('remove /srv/shared/report.pdf.zestpart'));
      },
    );

    test(
      'an upload that fails removes its own part, and leaves another one alone',
      () async {
        final host = PlayedSftpHost()
          ..files['$dest.zestpart'] = PlayedFile(filled(10, 0x58));
        final sftp = await service(host);
        var writes = 0;
        host.refuses = (request) =>
            request.startsWith('write ') && ++writes == 2
            ? SftpStatusCode.failure
            : null;

        await expectLater(
          sftp.uploadFile(dest, a),
          throwsA(isA<SftpStatusError>()),
        );

        expect(host.namesIn('/srv/shared'), ['report.pdf.zestpart']);
        expect(host.files['$dest.zestpart']!.bytes, filled(10, 0x58));
      },
    );

    test(
      'an upload that ends well leaves files of others under the staging names as they are',
      () async {
        final host = PlayedSftpHost()
          ..files['$dest.zestpart'] = PlayedFile(filled(10, 0x58))
          ..files['$dest.zestpart.meta'] = PlayedFile(filled(4, 0x59));
        final sftp = await service(host);
        await sftp.uploadFile(dest, a);
        expect(host.files[dest]!.bytes, a);
        expect(host.files['$dest.zestpart']!.bytes, filled(10, 0x58));
        expect(host.files['$dest.zestpart.meta']!.bytes, filled(4, 0x59));
        expect(host.namesIn('/srv/shared'), ['report.pdf', 'report.pdf.zestpart', 'report.pdf.zestpart.meta']);
      },
    );
  });
}
