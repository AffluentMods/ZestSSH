import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/editor/editor_file_picker.dart';
import 'package:zestssh/ui/screens/editor/editor_open_files.dart';
import 'package:zestssh/ui/screens/editor/editor_source.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart';
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';

import '../../helpers/code_editor_text.dart';
import '../../helpers/fake_editor_source.dart';
import '../../helpers/fake_pane_files.dart';

/// Open files (the editor's "+"): a folder of the current file's host,
/// another host connected now, or this computer, listed as the file manager
/// lists it; files ticked with their boxes or Ctrl and Shift, a path typed,
/// and each file ticked opened in a tab of its own. It was a path field for
/// one file on the current file's host.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  /// A place of [files] named [label].
  EditorPickPlace place(String id, String label, FakePaneFiles files,
          {EditorPickKind kind = EditorPickKind.host, String? start}) =>
      EditorPickPlace(
        id: id,
        label: label,
        kind: kind,
        labelIsHost: kind != EditorPickKind.thisComputer,
        open: () async => files,
        startFolder: start,
        sourceFor: (f, e) => PaneEditorSource(
          files: f,
          path: e.path,
          hostLabel: label,
          fileName: e.name,
          host: EditorHost.saved(connectionId: 'id-$label'),
        ),
      );

  /// A page with a button that shows Open files for [places]; what it gave
  /// back is in the list returned (empty until then; a null where cancelled).
  Future<List<List<EditorOpenRequest>?>> pump(WidgetTester tester, List<EditorPickPlace> places,
      {Future<List<String>> Function(String title)? browse}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final got = <List<EditorOpenRequest>?>[];
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => got.add(await showEditorFilePicker(context, places: places, browse: browse)),
              child: const Text('pick'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('pick'));
    await tester.pumpAndSettle();
    return got;
  }

  Finder row(String name) => find.byKey(ValueKey('editor-pick-row-$name'));
  Finder check(String name) => find.byKey(ValueKey('editor-pick-check-$name'));

  FakePaneFiles web() => FakePaneFiles()
    ..folder('/srv/app/config', ['logs/', 'app.yaml', 'nginx.conf', 'redis.conf', '.env'])
    ..folder('/srv/app/config/logs', ['access.log'])
    ..folder('/srv/app', ['config/', 'README.md']);

  FakePaneFiles db() => FakePaneFiles(home: '/var/lib/postgresql')
    ..folder('/var/lib/postgresql', ['postgresql.conf', 'pg_hba.conf']);

  testWidgets('each place lists its own folder: the current file\'s first, another host at its home', (tester) async {
    await pump(tester, [
      place('current', 'web-01', web(), kind: EditorPickKind.current, start: '/srv/app/config'),
      place('db', 'db-01', db()),
    ]);
    expect(find.text(en.editorOpenFilesTitle), findsOneWidget);
    expect(find.text(en.editorPickCurrentFile), findsOneWidget);
    expect(find.text(en.editorPickConnectedHosts.toUpperCase()), findsOneWidget);
    expect(row('nginx.conf'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('editor-pick-path'))).controller!.text, '/srv/app/config');

    await tester.tap(find.byKey(const ValueKey('editor-pick-place-db')));
    await tester.pumpAndSettle();
    expect(row('nginx.conf'), findsNothing);
    expect(row('pg_hba.conf'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('editor-pick-path'))).controller!.text, '/var/lib/postgresql');

    // Back where it was.
    await tester.tap(find.byKey(const ValueKey('editor-pick-place-current')));
    await tester.pumpAndSettle();
    expect(row('nginx.conf'), findsOneWidget);
  });

  testWidgets('a folder is gone into, never ticked; Up and a typed folder path go where they say', (tester) async {
    final files = web();
    await pump(tester, [place('current', 'web-01', files, kind: EditorPickKind.current, start: '/srv/app/config')]);
    expect(check('logs'), findsNothing, reason: 'a folder has no box');
    await tester.tap(row('logs'));
    await tester.pumpAndSettle();
    expect(row('access.log'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('editor-pick-up')));
    await tester.pumpAndSettle();
    expect(row('nginx.conf'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('editor-pick-up')));
    await tester.pumpAndSettle();
    expect(row('README.md'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('editor-pick-path')), '/srv/app/config/logs');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(row('access.log'), findsOneWidget);

    // Ctrl+A ticks the files alone.
    await tester.tap(row('access.log'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('editor-pick-up')));
    await tester.pumpAndSettle();
    await tester.tap(row('nginx.conf'));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.text(en.editorPickOpenCount(4)), findsOneWidget, reason: 'four files, not the folder');
  });

  testWidgets('three files ticked open as three, in the order ticked: boxes, Ctrl and Shift', (tester) async {
    final got = await pump(tester, [place('current', 'web-01', web(), kind: EditorPickKind.current, start: '/srv/app/config')]);
    // Sorted: logs/, .env, app.yaml, nginx.conf, redis.conf.
    await tester.tap(check('redis.conf'));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(row('app.yaml'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.text(en.editorPickSelectedCount(2)), findsOneWidget);
    // A plain click picks that one alone; Shift then reaches to another.
    await tester.tap(row('.env'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text(en.editorPickSelectedCount(1)), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(row('nginx.conf'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(find.text(en.editorPickOpenCount(3)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('editor-pick-open')));
    await tester.pumpAndSettle();
    expect(got.single!.map((r) => r.source.path), ['/srv/app/config/.env', '/srv/app/config/app.yaml', '/srv/app/config/nginx.conf']);
    expect(got.single!.map((r) => r.source.hostLabel).toSet(), {'web-01'});
  });

  testWidgets('files ticked in two places open together', (tester) async {
    final got = await pump(tester, [
      place('current', 'web-01', web(), kind: EditorPickKind.current, start: '/srv/app/config'),
      place('db', 'db-01', db()),
    ]);
    await tester.tap(check('nginx.conf'));
    await tester.tap(find.byKey(const ValueKey('editor-pick-place-db')));
    await tester.pumpAndSettle();
    await tester.tap(check('pg_hba.conf'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('editor-pick-open')));
    await tester.pumpAndSettle();
    expect([for (final r in got.single!) '${r.source.hostLabel}:${r.source.path}'],
        ['web-01:/srv/app/config/nginx.conf', 'db-01:/var/lib/postgresql/pg_hba.conf']);
  });

  testWidgets('a typed file path opens it, and a path to nothing says so', (tester) async {
    final got = await pump(tester, [place('current', 'web-01', web(), kind: EditorPickKind.current, start: '/srv/app/config')]);
    await tester.enterText(find.byKey(const ValueKey('editor-pick-path')), '/srv/app/nothing-here.conf');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text(en.editorPickNothingAt('/srv/app/nothing-here.conf')), findsOneWidget);
    expect(got, isEmpty);

    // A name alone is the folder's.
    await tester.enterText(find.byKey(const ValueKey('editor-pick-path')), 'redis.conf');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(got.single!.map((r) => r.source.path), ['/srv/app/config/redis.conf']);
  });

  testWidgets('a listing that fails says why, with Retry and details to copy', (tester) async {
    final files = web()..listErrors['/srv/app/config'] = const SocketException('Connection reset by peer');
    await pump(tester, [place('current', 'web-01', files, kind: EditorPickKind.current, start: '/srv/app/config')]);
    expect(find.byKey(const ValueKey('editor-pick-error')), findsOneWidget);
    final report = tester.widget<CopyDetailsButton>(find.byType(CopyDetailsButton)).detail;
    expect(report, startsWith('ZestSSH error details\n'));
    expect(report, contains('Where: Editor: Open files: listing a folder\n'));
    expect(report, contains('Connection reset by peer'));
    expect(find.byKey(const ValueKey('editor-pick-open')), findsOneWidget);

    files.listErrors.clear();
    await tester.tap(find.byKey(const ValueKey('editor-pick-retry')));
    await tester.pumpAndSettle();
    expect(find.byType(CopyDetailsButton), findsNothing);
    expect(row('nginx.conf'), findsOneWidget);
  });

  testWidgets('a place that may not be listed says why, with no details', (tester) async {
    await pump(tester, [
      EditorPickPlace(
        id: 'db',
        label: 'db-01',
        kind: EditorPickKind.host,
        open: () async => throw EditorPickRefused(en.orchardSftpNotAllowed),
        sourceFor: (f, e) => throw UnimplementedError(),
      ),
    ]);
    expect(find.text(en.orchardSftpNotAllowed), findsOneWidget);
    expect(find.byType(CopyDetailsButton), findsNothing);
  });

  testWidgets('more than 20 ticked is said, and Open is off', (tester) async {
    final files = FakePaneFiles()..folder('/srv/logs', [for (var i = 1; i <= 24; i++) 'app-$i.log']);
    await pump(tester, [place('current', 'web-01', files, kind: EditorPickKind.current, start: '/srv/logs')]);
    await tester.tap(row('app-1.log'));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.text(en.editorOpenCap(24, kMaxFilesOpenedAtOnce)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('editor-pick-open')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text(en.editorOpenFilesTitle), findsOneWidget, reason: 'still open: nothing was opened');
  });

  testWidgets('Browse picks this computer\'s files with the system\'s picker, and opens them', (tester) async {
    final files = FakePaneFiles(home: '/home/demo')
      ..folder('/home/demo', ['notes.txt', 'todo.md'])
      ..folder('/home/demo/projects', ['plan.md']);
    final got = await pump(
      tester,
      [place('local', 'This computer', files, kind: EditorPickKind.thisComputer)],
      browse: (_) async => ['/home/demo/projects/plan.md', '/home/demo/todo.md'],
    );
    await tester.tap(find.byKey(const ValueKey('editor-pick-browse')));
    await tester.pumpAndSettle();
    expect(got.single!.map((r) => r.source.path), ['/home/demo/projects/plan.md', '/home/demo/todo.md']);
  });

  group('from the editor', () {
    /// The editor showing [file], whose host lists [files].
    Future<EditorWorkspace> openWith(WidgetTester tester, FakeEditorSource file) async {
      await openEditorPage(tester, [file], size: const Size(1440, 900));
      await openFile(tester, file);
      return ProviderScope.containerOf(tester.element(find.byType(TextEditorScreen))).read(editorWorkspaceProvider);
    }

    FakeEditorSource onWeb(FakePaneFiles files) => FakeEditorSource(
          '/srv/app/config/app.yaml',
          text: 'app:\n  port: 8080\n',
          folder: files,
          siblings: {
            '/srv/app/config/nginx.conf': 'user www-data;\n',
            '/srv/app/config/redis.conf': 'port 6379\n',
            '/srv/app/config/.env': 'APP_ENV=demo\n',
            '/srv/app/config/logo.png': '\u0000PNG',
          },
        );

    testWidgets('the "+" opens the files ticked, each in a tab; one open already is brought forward, not opened twice',
        (tester) async {
      final ws = await openWith(tester, onWeb(web()));
      expect(ws.length, 1);
      await tester.tap(find.byKey(const ValueKey('editor-open-file')));
      await tester.pumpAndSettle();
      expect(find.text(en.editorOpenFilesTitle), findsOneWidget);
      // The current file's folder, the current file marked as in a tab.
      expect(find.byKey(const ValueKey('editor-pick-in-tab-app.yaml')), findsOneWidget);
      expect(find.byKey(const ValueKey('editor-pick-in-tab-nginx.conf')), findsNothing);
      await tester.tap(check('nginx.conf'));
      await tester.tap(check('app.yaml'));
      await tester.tap(check('redis.conf'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('editor-pick-open')));
      await tester.pumpAndSettle();
      expect([for (final d in ws.docs) d.source.path],
          ['/srv/app/config/app.yaml', '/srv/app/config/nginx.conf', '/srv/app/config/redis.conf']);
      expect(editorCode(tester).text, 'port 6379\n', reason: 'the last opened is in front');

      // The one open already, picked alone, is brought to the front.
      await tester.tap(find.byKey(const ValueKey('editor-open-file')));
      await tester.pumpAndSettle();
      await tester.tap(check('app.yaml'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('editor-pick-open')));
      await tester.pumpAndSettle();
      expect(ws.length, 3);
      expect(ws.current!.source.path, '/srv/app/config/app.yaml');
    });

    testWidgets('More has Open files too; a file too large or not text is refused, and said once', (tester) async {
      final files = web();
      files.dirs['/srv/app/config'] = [
        ...files.dirs['/srv/app/config']!,
        const PaneFileEntry(name: 'logo.png', path: '/srv/app/config/logo.png', isDirectory: false, size: 900),
        PaneFileEntry(
            name: 'dump.sql', path: '/srv/app/config/dump.sql', isDirectory: false, size: kMaxInlineEditBytes + 1),
      ];
      final ws = await openWith(tester, onWeb(files));
      await tester.tap(find.byKey(const ValueKey('editor-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('editor-more-open')));
      await tester.pumpAndSettle();
      await tester.tap(check('nginx.conf'));
      await tester.tap(check('logo.png'));
      await tester.tap(check('dump.sql'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('editor-pick-open')));
      await tester.pumpAndSettle();
      expect([for (final d in ws.docs) d.source.fileName], ['app.yaml', 'nginx.conf']);
      final notice = ProviderScope.containerOf(tester.element(find.byType(TextEditorScreen)))
          .read(notificationCenterProvider)
          .history
          .first;
      expect(notice.title, en.editorOpenSomeNotOpened(1, 3, 'logo.png, dump.sql'));
      // Why each was not opened is in the details (names masked there).
      expect(notice.details, contains('is a binary file'));
      expect(notice.details, contains('is too large to edit inline'));
      await tester.pump(const Duration(seconds: 12));
    });
  });
}
