import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/transfer_cancel_token.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane_source.dart';

/// A file pane opens as this device last had one: its sort, its columns'
/// widths and its text size. Each was forgotten whenever the page went, a look
/// at a terminal included.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;

  Future<void> start([Map<String, Object> kept = const {}]) async {
    SharedPreferences.setMockInitialValues(kept);
    prefs = await SharedPreferences.getInstance();
  }

  /// A pane built from nothing, as after a look at another page.
  Future<void> open(WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        theme: BuiltInThemes.getById('graphite').toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SftpPane(
            source: _Fs('/srv/demo'),
            sourceDescriptor: const LocalPaneSource(),
            paneSide: 1,
            onInterPaneDrop: (_, _) {},
            onTransferSelection: (_) {},
            onClose: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  Future<void> done(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    debugDefaultTargetPlatformOverride = null;
  }

  Finder head(String label) => find.text(label).first;
  double left(WidgetTester tester, String label) => tester.getTopLeft(head(label)).dx;

  /// The middle of the divider after the Name column: left of Size's cell.
  Offset nameDivider(WidgetTester tester) {
    final handles = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_ColumnResizeHandle');
    return tester.getCenter(handles.first);
  }

  testWidgets('the sort, and which way it runs', (tester) async {
    await start();
    await open(tester);
    await tester.tap(head(l10n.sftpColumnSize));
    await tester.pump(const Duration(milliseconds: 400));
    final once = prefs.getString('sftp_sort');
    await tester.tap(head(l10n.sftpColumnSize));
    await tester.pump(const Duration(milliseconds: 400));
    final twice = prefs.getString('sftp_sort');
    expect({once, twice}, {'size', 'size desc'});
    await open(tester);
    await tester.tap(head(l10n.sftpColumnSize));
    await tester.pump(const Duration(milliseconds: 400));
    expect(prefs.getString('sftp_sort'), once, reason: 'it opened with the second, so a click turned it round');
    await done(tester);
  });

  testWidgets('a kept sort that cannot be read: by name', (tester) async {
    await start({'sftp_sort': 'colour sideways'});
    await open(tester);
    await tester.tap(head(l10n.sftpColumnName));
    await tester.pump(const Duration(milliseconds: 400));
    expect(prefs.getString('sftp_sort'), 'name desc', reason: 'it was by name already');
    await done(tester);
  });

  testWidgets('a column dragged stays as wide; a double click on its divider gives the usual width back',
      (tester) async {
    await start();
    await open(tester);
    final usual = left(tester, l10n.sftpColumnModified);
    // A click alone sizes nothing.
    await tester.tapAt(nameDivider(tester), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(seconds: 1));
    expect(left(tester, l10n.sftpColumnModified), usual);

    await tester.dragFrom(nameDivider(tester), const Offset(-150, 0), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(seconds: 1));
    final dragged = left(tester, l10n.sftpColumnModified);
    expect(dragged, closeTo(usual - 150, 1));

    await open(tester);
    expect(left(tester, l10n.sftpColumnModified), closeTo(dragged, 1));

    await tester.tapAt(nameDivider(tester), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(nameDivider(tester), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(left(tester, l10n.sftpColumnModified), closeTo(usual, 1));
    await open(tester);
    expect(left(tester, l10n.sftpColumnModified), closeTo(usual, 1));
    await done(tester);
  });

  testWidgets('the text size set with Ctrl and the wheel', (tester) async {
    await start();
    await open(tester);
    double size() => tester.widget<Text>(find.text('deploy.log')).style!.fontSize!;
    final usual = size();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendEventToBinding(PointerScrollEvent(
        position: tester.getCenter(find.text('deploy.log')), scrollDelta: const Offset(0, -20)));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    final larger = size();
    expect(larger, greaterThan(usual));
    await open(tester);
    expect(size(), larger);
    await done(tester);
  });
}

class _Fs extends PaneFileSource {
  _Fs(this.home);
  final String home;

  @override
  String get sourceId => 'toolbar-fs:$home';
  @override
  bool get isPosix => true;
  @override
  Future<String> homeDirectory() async => home;
  @override
  Future<List<PaneFileEntry>> list(String path, {bool includeHidden = true}) async => [
        if (path == home) ...[
          PaneFileEntry(name: 'releases', path: '$home/releases', isDirectory: true, size: 0),
          PaneFileEntry(name: '.cache', path: '$home/.cache', isDirectory: true, size: 0),
          PaneFileEntry(name: 'deploy.log', path: '$home/deploy.log', isDirectory: false, size: 48213),
          PaneFileEntry(name: 'notes.txt', path: '$home/notes.txt', isDirectory: false, size: 912),
        ],
      ];
  @override
  Future<PaneFreeSpace?> freeSpace(String path) async =>
      const PaneFreeSpace(freeBytes: 412 * 1024 * 1024 * 1024, totalBytes: 1000 * 1024 * 1024 * 1024);
  @override
  Future<PaneFileEntry?> stat(String path) async => null;
  @override
  Future<void> rename(String oldPath, String newPath) async {}
  @override
  Future<bool> exists(String path) async => false;
  @override
  Future<void> mkdir(String path, {bool recursive = false}) async {}
  @override
  Future<void> deleteFile(String path) async {}
  @override
  Future<void> deleteDirectoryRecursive(String path,
      {void Function(String deletedPath)? onDeleted, bool Function()? isCancelled}) async {}
  @override
  Future<int> countEntriesRecursive(String path) async => 0;
  @override
  Future<void> chmod(String path, int mode) async {}
  @override
  Future<void> chmodRecursive(String path, int mode,
      {void Function(String path)? onDone, bool Function()? isCancelled}) async {}
  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) async => Uint8List(0);
  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {}
  @override
  Future<void> downloadFile(String remotePath, String localPath,
      {PaneTransferProgress? onProgress, TransferCancelToken? cancelToken, int? maxBytes, bool bulk = false}) async {}
  @override
  Future<void> uploadFile(String localPath, String remotePath,
      {PaneTransferProgress? onProgress, TransferCancelToken? cancelToken, bool bulk = false}) async {}
}
