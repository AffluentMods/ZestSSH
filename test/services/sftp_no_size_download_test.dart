import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations_en.dart';
import 'package:zestssh/services/sftp_error_messages.dart';
import 'package:zestssh/services/sftp_service.dart';

import '../helpers/played_sftp_host.dart';

/// A file whose size the host does not report is read to where the host says
/// it ends. A broken or hostile host may never say (a device behind a link):
/// the download ran until this device's disk was full. It now looks at the
/// free space as it goes and stops while some is left, said as a full disk
/// is, and keeps no part (nothing could go on from it).
void main() {
  const remote = '/srv/data/stream.bin';
  late Directory folder;
  late PlayedSftpHost host;
  late List<String> looked;
  var free = 10 << 30;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('zest-no-size-download');
    addTearDown(() => folder.delete(recursive: true));
    host = PlayedSftpHost()..files[remote] = PlayedFile(Uint8List(3 << 20));
    looked = [];
    free = 10 << 30;
    final every = SftpService.freeSpaceLookEvery;
    final freeBytesAt = SftpService.freeBytesAt;
    SftpService.freeSpaceLookEvery = 1 << 20;
    SftpService.freeBytesAt = (directory) async {
      looked.add(directory);
      return free;
    };
    addTearDown(() {
      SftpService.freeSpaceLookEvery = every;
      SftpService.freeBytesAt = freeBytesAt;
    });
  });

  Future<SftpService> service() async {
    final sftp = SftpService(host.client);
    await sftp.open();
    addTearDown(sftp.close);
    return sftp;
  }

  List<String> namesIn(Directory d) => [for (final e in d.listSync()) e.uri.pathSegments.last]..sort();

  test('stops while some free space is left, says so as a full disk, and leaves nothing', () async {
    host.saysSizes = false;
    free = 100 << 20;
    final sftp = await service();
    final local = '${folder.path}${Platform.pathSeparator}stream.bin';

    Object? thrown;
    try {
      await sftp.downloadFileToPath(remote, local);
    } catch (e) {
      thrown = e;
    }

    expect(thrown, isA<FileSystemException>(), reason: 'the whole file came, with no room left for it');
    expect(sftpErrorMessage(thrown!, l10n: AppLocalizationsEn()), AppLocalizationsEn().sftpErrNoSpace);
    expect(looked, isNotEmpty);
    expect(looked.first, folder.path);
    expect(namesIn(folder), isEmpty, reason: 'no file and no part are left');
  });

  test('with room enough, the whole file comes', () async {
    host.saysSizes = false;
    final sftp = await service();
    final local = '${folder.path}${Platform.pathSeparator}stream.bin';
    await sftp.downloadFileToPath(remote, local);
    expect(File(local).lengthSync(), 3 << 20);
    expect(looked, isNotEmpty);
  });

  test('a file whose size the host reports is not looked at: it ends at that size', () async {
    free = 1;
    final sftp = await service();
    final local = '${folder.path}${Platform.pathSeparator}stream.bin';
    await sftp.downloadFileToPath(remote, local);
    expect(File(local).lengthSync(), 3 << 20);
    expect(looked, isEmpty);
  });
}
