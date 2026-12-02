import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/ftps.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/ftps/ftps_pane_file_source.dart';
import 'package:zestssh/services/sftp_error_messages.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/services/transfer_cancel_token.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';

import '../../helpers/played_sftp_host.dart';
import '../../services/ftps/fake_ftps_native.dart';

/// A rename, and a move into a folder (which is a rename), never puts a file
/// onto a name something else holds: on this device, on an SFTP host and on
/// an FTPS host. This device's rename replaced the file that was there with
/// no word (it was gone, not in the bin), and so does the rename of an FTPS
/// server that hands it to the system's own.
void main() {
  // Twice: with the system's own rename that refuses a taken name where
  // there is one (Windows, Linux), and with the look before the rename that
  // every other system gets.
  for (final oneStep in [true, false]) {
    group(
      'this device, ${oneStep ? 'the rename in one step' : 'looked at, then renamed'}',
      () {
        late Directory dir;
        final fs = LocalPaneFileSource();

        setUp(() async {
          LocalPaneFileSource.debugRenameInOneStep = oneStep;
          addTearDown(() => LocalPaneFileSource.debugRenameInOneStep = true);
          dir = await Directory.systemTemp.createTemp('zest_rename_test_');
        });
        tearDown(() async {
          try {
            await dir.delete(recursive: true);
          } catch (_) {}
        });

        String at(String name) => '${dir.path}${Platform.pathSeparator}$name';

        test(
          'a file is not renamed onto a file that is there: both stay as they were',
          () async {
            File(at('report-new.docx')).writeAsStringSync('new');
            File(at('report.docx')).writeAsStringSync('old');

            await expectLater(
              fs.rename(at('report-new.docx'), at('report.docx')),
              throwsA(
                isA<SftpNameTakenException>().having(
                  (e) => e.name,
                  'name',
                  'report.docx',
                ),
              ),
            );

            expect(File(at('report.docx')).readAsStringSync(), 'old');
            expect(File(at('report-new.docx')).readAsStringSync(), 'new');
          },
        );

        test(
          'a file is not moved into a folder that holds one of its name',
          () async {
            File(at('config.json')).writeAsStringSync('new');
            Directory(at('backup')).createSync();
            final held = File(
              '${at('backup')}${Platform.pathSeparator}config.json',
            )..writeAsStringSync('kept');

            await expectLater(
              fs.rename(at('config.json'), held.path),
              throwsA(isA<SftpNameTakenException>()),
            );

            expect(held.readAsStringSync(), 'kept');
            expect(File(at('config.json')).readAsStringSync(), 'new');
          },
        );

        test(
          'a folder is not renamed onto an empty folder, nor a file onto a folder, nor a folder onto a file',
          () async {
            Directory(at('site')).createSync();
            File(
              '${at('site')}${Platform.pathSeparator}index.html',
            ).writeAsStringSync('page');
            Directory(at('empty')).createSync();
            File(at('notes.txt')).writeAsStringSync('notes');

            await expectLater(
              fs.rename(at('site'), at('empty')),
              throwsA(isA<SftpNameTakenException>()),
            );
            await expectLater(
              fs.rename(at('notes.txt'), at('empty')),
              throwsA(isA<SftpNameTakenException>()),
            );
            await expectLater(
              fs.rename(at('site'), at('notes.txt')),
              throwsA(isA<SftpNameTakenException>()),
            );

            expect(Directory(at('empty')).listSync(), isEmpty);
            expect(
              File(
                '${at('site')}${Platform.pathSeparator}index.html',
              ).readAsStringSync(),
              'page',
            );
            expect(File(at('notes.txt')).readAsStringSync(), 'notes');
          },
        );

        test(
          'a name that is free is taken, by a file and by a folder with what it holds',
          () async {
            File(at('a.txt')).writeAsStringSync('a');
            Directory(at('site')).createSync();
            File(
              '${at('site')}${Platform.pathSeparator}index.html',
            ).writeAsStringSync('page');

            await fs.rename(at('a.txt'), at('b.txt'));
            await fs.rename(at('site'), at('www'));

            expect(File(at('a.txt')).existsSync(), isFalse);
            expect(File(at('b.txt')).readAsStringSync(), 'a');
            expect(Directory(at('site')).existsSync(), isFalse);
            expect(
              File(
                '${at('www')}${Platform.pathSeparator}index.html',
              ).readAsStringSync(),
              'page',
            );
          },
        );

        test('a change of letter case only goes through', () async {
          File(at('readme.txt')).writeAsStringSync('words');

          await fs.rename(at('readme.txt'), at('README.txt'));

          expect(dir.listSync().map((e) => e.uri.pathSegments.last).toList(), [
            'README.txt',
          ]);
          expect(File(at('README.txt')).readAsStringSync(), 'words');
        });

        test(
          'a file that is gone is said as gone, not as a name that is taken',
          () async {
            await expectLater(
              fs.rename(at('none.txt'), at('other.txt')),
              throwsA(isA<FileSystemException>()),
            );
          },
        );
      },
    );
  }

  group('the rename of the system that refuses a taken name', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('zest_rename_test_');
      addTearDown(() => dir.delete(recursive: true));
    });
    String at(String name) => '${dir.path}${Platform.pathSeparator}$name';

    test(
      'renames onto a free name, and does nothing where the name is taken',
      () {
        File(at('a.txt')).writeAsStringSync('a');
        File(at('b.txt')).writeAsStringSync('b');
        Directory(at('empty')).createSync();

        expect(
          LocalPaneFileSource.renameOntoFreeName(at('a.txt'), at('b.txt')),
          isFalse,
        );
        expect(
          LocalPaneFileSource.renameOntoFreeName(at('a.txt'), at('empty')),
          isFalse,
        );
        expect(File(at('a.txt')).readAsStringSync(), 'a');
        expect(File(at('b.txt')).readAsStringSync(), 'b');
        expect(Directory(at('empty')).existsSync(), isTrue);

        expect(
          LocalPaneFileSource.renameOntoFreeName(at('a.txt'), at('c.txt')),
          isTrue,
        );
        expect(File(at('a.txt')).existsSync(), isFalse);
        expect(File(at('c.txt')).readAsStringSync(), 'a');
        expect(
          LocalPaneFileSource.renameOntoFreeName(at('empty'), at('folder')),
          isTrue,
        );
        expect(Directory(at('folder')).existsSync(), isTrue);
      },
      skip: Platform.isWindows || Platform.isLinux
          ? false
          : 'Windows and Linux only',
    );
  });

  group('an FTPS host whose rename replaces', () {
    late FakeFtpsNative native;
    late FtpsPaneFileSource fs;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      native = FakeFtpsNative();
      final client = await FtpsClient.connect(
        const FtpsConnectOptions(
          host: 'files.example.test',
          port: 21,
          username: 'demo',
          password: 'pw',
        ),
        pinnedSha256: native.certificateSha,
        native: native,
      );
      fs = FtpsPaneFileSource(client: client, sourceId: 'session-1');
      addTearDown(fs.close);
    });

    test(
      'a file is not renamed onto a file that is there, and the server is not asked to',
      () async {
        native.files['/home/demo/report-new.txt'] = [1, 2, 3];
        native.files['/home/demo/report.txt'] = [9];

        await expectLater(
          fs.rename('/home/demo/report-new.txt', '/home/demo/report.txt'),
          throwsA(
            isA<SftpNameTakenException>().having(
              (e) => e.name,
              'name',
              'report.txt',
            ),
          ),
        );

        expect(native.files['/home/demo/report.txt'], [9]);
        expect(native.files['/home/demo/report-new.txt'], [1, 2, 3]);
        expect(native.requests.where((r) => r['op'] == 'rename'), isEmpty);
      },
    );

    test('nor onto a folder or a link of that name', () async {
      native.files['/home/demo/a'] = [1];
      native.dirs.add('/home/demo/logs');
      native.links['/home/demo/latest'] = 'logs';

      await expectLater(
        fs.rename('/home/demo/a', '/home/demo/logs'),
        throwsA(isA<SftpNameTakenException>()),
      );
      await expectLater(
        fs.rename('/home/demo/a', '/home/demo/latest'),
        throwsA(isA<SftpNameTakenException>()),
      );

      expect(native.files['/home/demo/a'], [1]);
      expect(native.links['/home/demo/latest'], 'logs');
    });

    test('a name that is free is taken', () async {
      native.files['/home/demo/a.txt'] = [1];
      await fs.rename('/home/demo/a.txt', '/home/demo/b.txt');
      expect(native.files['/home/demo/b.txt'], [1]);
      expect(native.files.containsKey('/home/demo/a.txt'), isFalse);
    });
  });

  group('an SFTP host whose plain rename replaces', () {
    late PlayedSftpHost host;
    late RemotePaneFileSource fs;

    setUp(() async {
      host = PlayedSftpHost()..renameReplaces = true;
      final sftp = SftpService(host.client);
      await sftp.open();
      addTearDown(sftp.close);
      fs = RemotePaneFileSource(service: sftp, sourceId: 'web-01');
    });

    test(
      'a file is not renamed onto a file that is there, and the host is not asked to',
      () async {
        host.files['/srv/report-new.txt'] = PlayedFile(utf8.encode('new'));
        host.files['/srv/report.txt'] = PlayedFile(utf8.encode('old'));

        await expectLater(
          fs.rename('/srv/report-new.txt', '/srv/report.txt'),
          throwsA(
            isA<SftpNameTakenException>().having(
              (e) => e.name,
              'name',
              'report.txt',
            ),
          ),
        );

        expect(utf8.decode(host.files['/srv/report.txt']!.bytes), 'old');
        expect(utf8.decode(host.files['/srv/report-new.txt']!.bytes), 'new');
        expect(
          host.asked.where((request) => request.startsWith('rename ')),
          isEmpty,
        );
        // The name itself is asked for, so a link that leads nowhere counts as taken.
        expect(host.asked, contains('lstat /srv/report.txt'));
      },
    );

    test('a name that is free is taken', () async {
      host.files['/srv/a.txt'] = PlayedFile(utf8.encode('a'));
      await fs.rename('/srv/a.txt', '/srv/b.txt');
      expect(utf8.decode(host.files['/srv/b.txt']!.bytes), 'a');
      expect(host.files.containsKey('/srv/a.txt'), isFalse);
    });
  });

  group('a place where names that differ in case only are one', () {
    test(
      'a change of letter case only goes through; another file of the new name is not replaced',
      () async {
        final fs = _CaseBlind()
          ..names.addAll(['/srv/readme.txt', '/srv/notes.txt']);

        await fs.rename('/srv/readme.txt', '/srv/README.txt');
        expect(fs.names, containsAll(['/srv/README.txt', '/srv/notes.txt']));
        expect(fs.names, isNot(contains('/srv/readme.txt')));

        await expectLater(
          fs.rename('/srv/notes.txt', '/srv/Readme.TXT'),
          throwsA(isA<SftpNameTakenException>()),
        );
        expect(fs.names, containsAll(['/srv/README.txt', '/srv/notes.txt']));
      },
    );

    test(
      'where they are two, a change of case onto the other one is refused',
      () async {
        final fs = _CaseBlind(blind: false)
          ..names.addAll(['/srv/readme.txt', '/srv/README.txt']);
        await expectLater(
          fs.rename('/srv/readme.txt', '/srv/README.txt'),
          throwsA(isA<SftpNameTakenException>()),
        );
        expect(fs.names, containsAll(['/srv/readme.txt', '/srv/README.txt']));
      },
    );
  });

  test('a name that is taken is said with the name, in every language', () {
    const taken = SftpNameTakenException('/srv/demo/report.txt', 'report.txt');
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      sftpErrorMessage(
        taken,
        name: 'report-new.txt',
        op: SftpOp.rename,
        l10n: en,
      ),
      '"report.txt" already exists',
    );
    for (final locale in AppLocalizations.supportedLocales) {
      final t = lookupAppLocalizations(locale);
      expect(
        sftpErrorMessage(
          taken,
          name: 'report-new.txt',
          op: SftpOp.rename,
          l10n: t,
        ),
        t.sftpNameExists('report.txt'),
      );
    }
  });
}

/// A place held in memory whose rename replaces what is under the new name,
/// and (where [blind]) to which names that differ in case only are one.
class _CaseBlind extends PaneFileSource {
  _CaseBlind({this.blind = true});
  final bool blind;
  final names = <String>{};

  String? _held(String path) {
    for (final name in names) {
      if (name == path || (blind && name.toLowerCase() == path.toLowerCase()))
        return name;
    }
    return null;
  }

  @override
  String get sourceId => 'case-blind';
  @override
  bool get isPosix => true;
  @override
  Future<String> homeDirectory() async => '/srv';

  @override
  Future<List<PaneFileEntry>> list(
    String path, {
    bool includeHidden = true,
  }) async => [
    for (final name in names)
      if (parentOf(name) == path)
        PaneFileEntry(
          name: name.substring(name.lastIndexOf('/') + 1),
          path: name,
          isDirectory: false,
          size: 1,
        ),
  ];

  @override
  Future<PaneFileEntry?> stat(String path) async {
    final held = _held(path);
    return held == null
        ? null
        : PaneFileEntry(
            name: held.substring(held.lastIndexOf('/') + 1),
            path: held,
            isDirectory: false,
            size: 1,
          );
  }

  @override
  Future<bool> exists(String path) async => _held(path) != null;

  @override
  Future<void> rename(String oldPath, String newPath) async {
    await refuseTakenName(oldPath, newPath);
    names.remove(_held(newPath));
    names.remove(_held(oldPath));
    names.add(newPath);
  }

  @override
  Future<void> mkdir(String path, {bool recursive = false}) async {}
  @override
  Future<void> deleteFile(String path) async {}
  @override
  Future<void> deleteDirectoryRecursive(
    String path, {
    void Function(String deletedPath)? onDeleted,
    bool Function()? isCancelled,
  }) async {}
  @override
  Future<int> countEntriesRecursive(String path) async => 0;
  @override
  Future<void> chmod(String path, int mode) async {}
  @override
  Future<void> chmodRecursive(
    String path,
    int mode, {
    void Function(String path)? onDone,
    bool Function()? isCancelled,
  }) async {}
  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) async =>
      Uint8List(0);
  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {}
  @override
  Future<void> downloadFile(
    String remotePath,
    String localPath, {
    PaneTransferProgress? onProgress,
    TransferCancelToken? cancelToken,
    int? maxBytes,
    bool bulk = false,
  }) async {}
  @override
  Future<void> uploadFile(
    String localPath,
    String remotePath, {
    PaneTransferProgress? onProgress,
    TransferCancelToken? cancelToken,
    bool bulk = false,
  }) async {}
}
