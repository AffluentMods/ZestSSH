import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/ftps.dart';
import 'package:zestssh/l10n/generated/app_localizations_en.dart';
import 'package:zestssh/services/ftps/ftps_pane_file_source.dart';
import 'package:zestssh/services/sftp_error_messages.dart';
import 'package:zestssh/services/sftp_service.dart';

import 'fake_ftps_native.dart';

/// A server whose renames are refused: all of them ([refuseAll], renames turned off while
/// writes and deletes are allowed), the ones onto a file that is there ([refuseOntoFile], as
/// IIS does), or the renames numbered in [refuseNumbers] (counted from 1).
class _PickyRenames extends FakeFtpsNative {
  bool refuseAll = false;
  bool refuseOntoFile = false;
  final refuseNumbers = <int>{};
  int renames = 0;

  @override
  Future<Map<String, Object?>> call(int handle, Map<String, Object?> r) {
    if (r['op'] == 'rename') {
      renames++;
      if (refuseAll || refuseNumbers.contains(renames) || (refuseOntoFile && files.containsKey(r['to']))) {
        requests.add(r);
        return Future.value({
          'error': {'kind': 'reply', 'message': 'Rename refused', 'code': 550},
        });
      }
    }
    return super.call(handle, r);
  }
}

/// Saving over a file on an FTPS server that will not rename onto it: the file that was there
/// is never deleted before the new one has its name. A first refusal says nothing of why, so the
/// old file is moved aside (to a name of this save's own) rather than deleted, and put back
/// where the new one cannot take its name (found in a review: a server that allows writes and
/// deletes but refuses renames lost the original on every save).
void main() {
  late _PickyRenames server;
  late FtpsPaneFileSource pane;
  const path = '/home/demo/document';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FtpsPaneFileSource.forgetLeftStaged();
    server = _PickyRenames();
    final client = await FtpsClient.connect(
      const FtpsConnectOptions(host: 'demo.example.test', port: 21, username: 'demo', password: 'dummy'),
      native: server,
      pinnedSha256: server.certificateSha,
    );
    pane = FtpsPaneFileSource(client: client, sourceId: 'demo');
    server.files[path] = [1, 2];
  });
  tearDown(() async {
    await pane.close();
  });

  Iterable<String> asides() => server.files.keys.where((k) => k.contains('.zestold-'));

  /// The one staged file the server holds: under the path, a tag of its own, `.zestpart`.
  String staged() {
    final name = server.files.keys.where((k) => k.endsWith('.zestpart')).single;
    expect(name, matches(RegExp('^${RegExp.escape(path)}\\.[0-9a-f]{8}\\.zestpart\$')));
    return name;
  }

  test('a server refusing every rename leaves the original document intact', () async {
    server.refuseAll = true;
    await expectLater(pane.writeBytes(path, Uint8List.fromList([3, 4])), throwsA(isA<SftpKeptBesideException>().having((e) => e.cause, 'cause', isA<FtpsException>())));
    expect(server.files[path], [1, 2], reason: 'the rename failed and the previous version was deleted');
    expect(server.files[staged()], [3, 4], reason: 'the new content stays beside it');
    expect(asides(), isEmpty);
    expect(server.requests.where((r) => r['op'] == 'delete'), isEmpty, reason: 'nothing is deleted');
  });

  test('an upload to a server refusing every rename leaves the original intact too', () async {
    server.refuseAll = true;
    final dir = await Directory.systemTemp.createTemp('zest_ftps_norename_');
    addTearDown(() => dir.delete(recursive: true));
    final local = File('${dir.path}/document')..writeAsBytesSync([5, 6, 7]);
    await expectLater(pane.uploadFile(local.path, path), throwsA(isA<SftpKeptBesideException>().having((e) => e.cause, 'cause', isA<FtpsException>())));
    expect(server.files[path], [1, 2]);
    expect(server.files[staged()], [5, 6, 7]);
  });

  test('a server that renames only onto a free name (IIS) gets the new file, nothing left over', () async {
    server.refuseOntoFile = true;
    await pane.writeBytes(path, Uint8List.fromList([3, 4]));
    expect(server.files[path], [3, 4]);
    expect(server.files.keys.where((k) => k.endsWith('.zestpart')), isEmpty);
    expect(asides(), isEmpty, reason: 'what was moved aside is removed once the new file has its name');
    final deleted = server.requests.where((r) => r['op'] == 'delete').map((r) => r['path']).toList();
    expect(deleted, hasLength(1));
    expect(deleted.single, startsWith('$path.zestold-'), reason: 'only the copy moved aside is deleted');
  });

  test('where the second rename fails, the old file is put back and the new one stays beside it', () async {
    server.refuseOntoFile = true;
    // 1: the staged file onto the name (refused, taken), 2: the old file aside, 3: the staged
    // file again (refused here), 4: the old file back.
    server.refuseNumbers.add(3);
    await expectLater(pane.writeBytes(path, Uint8List.fromList([3, 4])), throwsA(isA<SftpKeptBesideException>().having((e) => e.cause, 'cause', isA<FtpsException>())));
    expect(server.files[path], [1, 2]);
    expect(server.files[staged()], [3, 4]);
    expect(asides(), isEmpty);
  });

  test('where the old file cannot be put back either, the error says where both are', () async {
    server.refuseOntoFile = true;
    server.refuseNumbers.addAll({3, 4});
    Object? thrown;
    try {
      await pane.writeBytes(path, Uint8List.fromList([3, 4]));
    } catch (e) {
      thrown = e;
    }
    expect(thrown, isA<SftpSetAsideException>());
    final e = thrown! as SftpSetAsideException;
    expect(e.remotePath, path);
    expect(e.stagedPath, staged());
    expect(server.files[e.asidePath], [1, 2], reason: 'the old content is kept under the aside name');
    expect(server.files[staged()], [3, 4]);
    expect(server.requests.where((r) => r['op'] == 'delete'), isEmpty);
  });

  // A staged copy kept by a failed try stays (it holds the new content), but each try left one
  // more beside the file: the next save or upload of that file that works removes the copies
  // the earlier tries of this run left, and only those.
  group('copies kept by failed tries', () {
    Iterable<String> stagedNames() => server.files.keys.where((k) => k.endsWith('.zestpart'));

    test('two refused saves, then one that works: no staged copy is left', () async {
      server.refuseAll = true;
      for (final bytes in [
        [3, 4],
        [5, 6],
      ]) {
        await expectLater(pane.writeBytes(path, Uint8List.fromList(bytes)), throwsA(anything));
      }
      expect(stagedNames(), hasLength(2), reason: 'each try keeps its copy');
      server.refuseAll = false;
      await pane.writeBytes(path, Uint8List.fromList([7, 8]));
      expect(server.files[path], [7, 8]);
      expect(stagedNames(), isEmpty, reason: 'the copies the failed saves kept are removed');
    });

    test('a refused upload, then one that works: no staged copy is left', () async {
      final dir = await Directory.systemTemp.createTemp('zest_ftps_kept_');
      addTearDown(() => dir.delete(recursive: true));
      final local = File('${dir.path}/document')..writeAsBytesSync([5, 6, 7]);
      server.refuseAll = true;
      await expectLater(pane.uploadFile(local.path, path), throwsA(anything));
      expect(stagedNames(), hasLength(1));
      server.refuseAll = false;
      await pane.uploadFile(local.path, path);
      expect(server.files[path], [5, 6, 7]);
      expect(stagedNames(), isEmpty);
    });

    test('the error says the file is as it was and where the new content is kept', () async {
      server.refuseAll = true;
      Object? thrown;
      try {
        await pane.writeBytes(path, Uint8List.fromList([3, 4]));
      } catch (e) {
        thrown = e;
      }
      expect(thrown, isA<SftpKeptBesideException>());
      final e = thrown! as SftpKeptBesideException;
      expect(e.remotePath, path);
      expect(e.stagedPath, staged());
      final en = AppLocalizationsEn();
      final leaf = e.stagedPath.substring(e.stagedPath.lastIndexOf('/') + 1);
      expect(
        sftpErrorMessage(e, name: 'document', op: SftpOp.upload, l10n: en),
        '${en.sftpErrServerSaid('Rename refused')}. ${en.sftpErrKeptBeside(en.sftpErrNamed('document'), leaf)}',
      );
    });

    test('a short copy whose removal failed is removed by the next save that works', () async {
      server.shortWrite = true;
      server.failNext['delete'] = {'kind': 'reply', 'message': 'Busy', 'code': 450};
      await expectLater(pane.writeBytes(path, Uint8List.fromList([3, 4])), throwsA(anything));
      expect(stagedNames(), hasLength(1), reason: 'its removal failed');
      await pane.writeBytes(path, Uint8List.fromList([7, 8]));
      expect(server.files[path], [7, 8]);
      expect(stagedNames(), isEmpty);
    });

    test('after a change of profile nothing earlier is removed', () async {
      server.refuseAll = true;
      await expectLater(pane.writeBytes(path, Uint8List.fromList([3, 4])), throwsA(anything));
      final kept = staged();
      FtpsPaneFileSource.forgetLeftStaged();
      server.refuseAll = false;
      await pane.writeBytes(path, Uint8List.fromList([7, 8]));
      expect(stagedNames(), [kept]);
    });

    test('a staged name this run did not leave is never removed', () async {
      const other = '$path.0badc0de.zestpart';
      server.files[other] = [9];
      server.refuseAll = true;
      await expectLater(pane.writeBytes(path, Uint8List.fromList([3, 4])), throwsA(anything));
      server.refuseAll = false;
      await pane.writeBytes(path, Uint8List.fromList([7, 8]));
      expect(stagedNames(), [other]);
      expect(server.files[other], [9]);
    });
  });
}
