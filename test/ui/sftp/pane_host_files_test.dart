import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart' show SftpFileAttrs, SftpFileMode, SftpStatusCode, SftpStatusError;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/sftp_delete_hold_provider.dart';
import 'package:zestssh/providers/sftp_pins_provider.dart';
import 'package:zestssh/providers/sftp_transfers_provider.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/transfer_queue_panel.dart';

import '../../visual/shots_util.dart';

/// A host's files in the pane, the one a phone's two panes and a computer's
/// share, over the real remote file source and a file service played by the
/// test. What only the phone's own one-pane browser's tests held, of what the
/// pane does too (that browser is gone): a delete that is held (its row goes,
/// nothing is sent, Undo brings it back), held deletes made before the
/// connection closes, a delete with no hold really made, which files of a host
/// are hidden and the menu that says so, and a link followed to its folder or
/// its file.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  // The app's fonts and theme: in the test font, whose letters are boxes, the menu's words have no room.
  setUpAll(() async => loadShotFonts());
  setUp(() => L10nGlobal.update(en));
  tearDown(() => L10nGlobal.update(en));

  /// What the pane was asked to open.
  late List<String> opened;
  setUp(() => opened = []);

  /// The pane on [host]'s home folder, with the Activity list under it wired
  /// as the file screen wires it (Undo and Delete now go to the held deletes).
  Future<ProviderContainer> open(WidgetTester tester, _Host host, {Map<String, Object> settings = const {}}) async {
    SharedPreferences.setMockInitialValues(settings);
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // The app's own, which outlives the pane (the held deletes are kept there).
    final container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: BuiltInThemes.getById('graphite').toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                child: SftpPane(
                  key: ObjectKey(host),
                  source: RemotePaneFileSource(service: host, sourceId: 's1'),
                  sourceDescriptor: RemotePaneSource(sessionId: 's1', hostLabel: 'web-01', service: host),
                  paneSide: 0,
                  onInterPaneDrop: (_, _) {},
                  onOpenFile: (entry) => opened.add(entry.path),
                ),
              ),
              Consumer(
                builder: (context, ref, _) => TransferQueuePanel(
                  transfers: ref.watch(sftpTransfersProvider),
                  onUndoHold: (id) => ref.read(sftpDeleteHoldProvider).undo(id),
                  onCommitHold: (id) => unawaited(ref.read(sftpDeleteHoldProvider).commitNow(id)),
                ),
              ),
            ],
          ),
        ),
      ),
    ));
    await settle(tester);
    return container;
  }

  /// Selects the row [name] and asks to delete it; the question is then up.
  Future<void> askDelete(WidgetTester tester, String name) async {
    await tester.tap(find.text(name));
    // (A row's tap lands once a double-tap is ruled out.)
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
  }

  /// Answers the question with Delete.
  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(find.text(en.delete).last);
    await settle(tester);
  }

  /// The pane taken down, and what it left waiting let run.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  group('a delete on a host', () {
    testWidgets('that is held: its row goes, nothing is sent, and Undo in Activity brings it back', (tester) async {
      final host = _Host()..entries.addAll([_folder('logs'), _file('notes.txt')]);
      final container = await open(tester, host, settings: {'sftp_delete_hold_seconds': 30});
      await askDelete(tester, 'notes.txt');
      expect(find.text(en.sftpDeleteConfirmRemote('web-01 /home/demo/notes.txt', 30)), findsOneWidget);
      await confirm(tester);

      expect(find.text('notes.txt'), findsNothing, reason: 'its row goes at once');
      expect(host.events, isEmpty, reason: 'nothing is sent while it is held');
      expect(container.read(sftpTransfersProvider).single.status, TransferStatus.holding);
      expect(container.read(sftpDeleteHoldProvider).holdCount, 1);

      // Activity is folded at first: its title opens it, and the held delete's row has Undo.
      await tester.tap(find.text(en.sftpActivityTitle));
      await tester.pump();
      await tester.tap(find.text(en.sftpDeleteUndo));
      await settle(tester);

      expect(find.text('notes.txt'), findsOneWidget, reason: 'listed again');
      expect(host.events, isEmpty, reason: 'nothing was ever sent');
      expect(container.read(sftpTransfersProvider), isEmpty);
      expect(container.read(sftpDeleteHoldProvider).hasHolds, isFalse);
      await finish(tester);
    });

    testWidgets('that is held is made before the connection closes when the files are left', (tester) async {
      final host = _Host()..entries.addAll([_folder('logs'), _file('notes.txt')]);
      final container = await open(tester, host, settings: {'sftp_delete_hold_seconds': 30});
      await askDelete(tester, 'notes.txt');
      await confirm(tester);
      expect(host.events, isEmpty);

      // The files are left, and their connection is closed as a phone's terminal closes it.
      final holds = container.read(sftpDeleteHoldProvider);
      await tester.pumpWidget(const SizedBox());
      await holds.commitSessionThenClose('s1', host.close);
      expect(host.events, ['delete /home/demo/notes.txt', 'close']);
      expect(holds.hasHolds, isFalse);
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('that is under way when the files are left is waited for: the connection closes after it',
        (tester) async {
      final host = _Host()
        ..entries.add(_file('notes.txt'))
        ..deleting = Completer<void>();
      final container = await open(tester, host);
      await askDelete(tester, 'notes.txt');
      await confirm(tester);
      expect(host.events, ['asked to delete /home/demo/notes.txt'], reason: 'with no hold it is sent at once');

      final holds = container.read(sftpDeleteHoldProvider);
      await tester.pumpWidget(const SizedBox());
      var closed = false;
      unawaited(holds.commitSessionThenClose('s1', host.close).then((_) => closed = true));
      await tester.pump(const Duration(seconds: 5));
      expect(closed, isFalse, reason: 'closed under the delete, it failed');
      expect(host.events, isNot(contains('close')));

      host.deleting!.complete();
      await tester.pump();
      await tester.pump();
      expect(closed, isTrue);
      expect(host.events, ['asked to delete /home/demo/notes.txt', 'delete /home/demo/notes.txt', 'close']);
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('that is held is made before a new folder takes its name: the new folder is not removed with it',
        (tester) async {
      final host = _Host()
        ..entries.addAll([_folder('logs'), _file('notes.txt')])
        ..there.add('/home/demo/logs');
      final container = await open(tester, host, settings: {'sftp_delete_hold_seconds': 30});
      await askDelete(tester, 'logs');
      await confirm(tester);
      expect(find.text('logs'), findsNothing);
      expect(host.events, isEmpty, reason: 'held: the folder is still on the host');

      // New folder, with the name of the one that is held.
      await tester.tap(find.byKey(const ValueKey('sftp-toolbar-new-folder')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'logs');
      await tester.tap(find.text(en.create).last);
      await settle(tester);

      expect(find.text(en.sftpNameExists('logs')), findsNothing, reason: 'the old one is gone before it is asked');
      expect(host.events, ['rmdir /home/demo/logs', 'mkdir /home/demo/logs'], reason: 'the delete first, then the new one');
      expect(container.read(sftpDeleteHoldProvider).hasHolds, isFalse, reason: 'nothing left to remove the new folder');
      await finish(tester);
    });

    testWidgets('with no hold: asked with the host and the path named, and really made; a folder with all in it',
        (tester) async {
      final host = _Host()..entries.addAll([_folder('logs'), _file('notes.txt')]);
      final container = await open(tester, host);
      await askDelete(tester, 'notes.txt');
      expect(find.text(en.sftpDeleteConfirmRemoteNoHold('web-01 /home/demo/notes.txt')), findsOneWidget);
      await confirm(tester);
      expect(host.events, ['delete /home/demo/notes.txt']);
      expect(find.text('notes.txt'), findsNothing);
      expect(container.read(sftpTransfersProvider).single.status, TransferStatus.completed);

      await askDelete(tester, 'logs');
      expect(find.text(en.sftpDeleteConfirmRemoteNoHold(en.sftpTargetAndContents('web-01 /home/demo/logs'))),
          findsOneWidget);
      await confirm(tester);
      expect(host.events.last, 'rmdir /home/demo/logs');
      expect(find.text('logs'), findsNothing);
      await finish(tester);
    });
  });

  group('hidden files on a host', () {
    final names = ['.bashrc', 'NTUSER.DAT', 'notes.txt'];
    _Host host() => _Host()..entries.addAll([for (final n in names) _file(n)]);
    List<String> shown() => [
          for (final n in names)
            if (find.text(n).evaluate().isNotEmpty) n,
        ];

    /// Picks [level] in the pane's menu.
    Future<void> pick(WidgetTester tester, String level) async {
      await tester.tap(find.byKey(const ValueKey('sftp-toolbar-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(level));
      await tester.pumpAndSettle();
    }

    testWidgets('as the setting has them: dotfiles shown and Windows system names hidden where nothing was chosen, '
        'dotfiles hidden too at Hidden and system, everything at Hide nothing', (tester) async {
      var container = await open(tester, host());
      expect(container.read(sftpHiddenLevelProvider), SftpHiddenLevel.systemOnly);
      expect(shown(), ['.bashrc', 'notes.txt']);
      expect(find.text(en.sftpHiddenCount(1)), findsOneWidget, reason: 'the footer says how many are hidden');
      await finish(tester);

      container = await open(tester, host(), settings: {'sftp_hidden_level': 'hiddenAndSystem'});
      expect(shown(), ['notes.txt']);
      expect(find.text(en.sftpHiddenCount(2)), findsOneWidget);

      // The setting changed elsewhere (Settings > SFTP) is followed by a pane that is open.
      container.read(sftpHiddenLevelProvider.notifier).setLevel(SftpHiddenLevel.none);
      await tester.pumpAndSettle();
      expect(shown(), names);
      await finish(tester);
    });

    testWidgets("the pane's menu changes the setting itself, which the next visit keeps", (tester) async {
      var container = await open(tester, host());
      await pick(tester, en.sftpHideHiddenAndSystem);
      expect(container.read(sftpHiddenLevelProvider), SftpHiddenLevel.hiddenAndSystem);
      expect(container.read(sharedPreferencesProvider).getString('sftp_hidden_level'), 'hiddenAndSystem');
      expect(shown(), ['notes.txt']);
      await finish(tester);

      // Another visit, with what the first one kept.
      container = await open(tester, host(), settings: {'sftp_hidden_level': 'hiddenAndSystem'});
      expect(shown(), ['notes.txt']);
      await pick(tester, en.sftpShowAllFiles);
      expect(container.read(sftpHiddenLevelProvider), SftpHiddenLevel.none);
      expect(shown(), names);
      await pick(tester, en.sftpHideSystemOnly);
      expect(container.read(sftpHiddenLevelProvider), SftpHiddenLevel.systemOnly);
      expect(shown(), ['.bashrc', 'notes.txt']);
      await finish(tester);
    });
  });

  // A listing reports a link as a link, never as what it points at: opening
  // one asks the host what it leads to.
  testWidgets('a link to a folder opens the folder; a link to a file opens the file', (tester) async {
    final host = _Host()
      ..entries.addAll([
        const SftpEntry(name: 'bin', path: '/home/demo/bin', isDirectory: false, isSymlink: true, size: 7),
        const SftpEntry(name: 'latest.log', path: '/home/demo/latest.log', isDirectory: false, isSymlink: true, size: 9),
      ])
      // A folder, followed (S_IFDIR); the log's link leads to a plain file.
      ..followed['/home/demo/bin'] = SftpFileAttrs(mode: const SftpFileMode.value(0x4000 | 0x1ed))
      ..followed['/home/demo/latest.log'] = SftpFileAttrs(mode: const SftpFileMode.value(0x8000 | 0x1a4));
    await open(tester, host);

    await tester.tap(find.text('latest.log'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(opened, ['/home/demo/latest.log']);
    expect(host.listed.last, '/home/demo', reason: 'a file is not gone into');

    await tester.tap(find.text('bin'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(host.listed.last, '/home/demo/bin');
    expect(opened, ['/home/demo/latest.log'], reason: 'a folder is not opened as a file');
    await finish(tester);
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

SftpEntry _file(String name) => SftpEntry(name: name, path: '/home/demo/$name', isDirectory: false, size: 5);
SftpEntry _folder(String name) => SftpEntry(name: name, path: '/home/demo/$name', isDirectory: true, size: 0);

/// A host's file service with one folder, played by the test: it notes what
/// it is asked to delete and when it is closed.
class _Host implements SftpService {
  final List<SftpEntry> entries = [];
  final Set<String> gone = {};

  /// What was asked of it that changes something, in order.
  final List<String> events = [];
  final List<String> listed = [];

  /// What a path is when followed (a link's target).
  final Map<String, SftpFileAttrs> followed = {};

  /// Folders that are there when asked for by their path, until they are removed.
  final Set<String> there = {};

  /// Where set, a file's delete is noted as asked for, and not done before
  /// this completes.
  Completer<void>? deleting;

  @override
  bool get isOpen => true;

  @override
  Future<String> getHomeDirectory() async => '/home/demo';

  @override
  Future<String> realPath(String path) async => path;

  @override
  Future<List<SftpEntry>> listDirectory(String path) async {
    listed.add(path);
    return path == '/home/demo'
        ? [
            for (final e in entries)
              if (!gone.contains(e.path)) e,
          ]
        : const [];
  }

  @override
  Future<({int freeBytes, int totalBytes})?> statvfs(String path) async => null;

  @override
  Future<SftpFileAttrs> stat(String path) async =>
      followed[path] ??
      (there.contains(path) && !gone.contains(path)
          ? SftpFileAttrs(mode: const SftpFileMode.value(0x4000 | 0x1ed))
          : throw SftpStatusError(SftpStatusCode.noSuchFile, 'No such file'));

  @override
  Future<void> createDirectory(String remotePath) async {
    events.add('mkdir $remotePath');
    gone.remove(remotePath);
  }

  @override
  Future<void> deleteFile(String remotePath) async {
    final wait = deleting;
    if (wait != null) {
      events.add('asked to delete $remotePath');
      await wait.future;
    }
    events.add('delete $remotePath');
    gone.add(remotePath);
  }

  @override
  Future<void> deleteDirectoryRecursive(String remotePath,
      {int depth = 0, void Function(String deletedPath)? onDeleted, bool Function()? isCancelled}) async {
    events.add('rmdir $remotePath');
    gone.add(remotePath);
    onDeleted?.call(remotePath);
  }

  @override
  Future<void> close() async => events.add('close');

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('not in this test: ${invocation.memberName}');
}
