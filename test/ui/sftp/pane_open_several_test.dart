import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/editor/editor_open_files.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane_source.dart';

import '../../helpers/fake_pane_files.dart';

/// Several files selected in a file pane open in the editor at once, each in
/// a tab of its own (its row menu, its footer, Enter): only "Open in editor"
/// for exactly one file was there, so three files of one folder took three
/// trips. Folders are never handed over, and more than 20 is said.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  /// The pane over [files] at /srv/app/config; what it asks to open, each
  /// time, in the list returned.
  Future<(List<List<String>>, ProviderContainer)> open(WidgetTester tester, FakePaneFiles files) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final asked = <List<String>>[];
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: SftpPane(
            source: files,
            sourceDescriptor: const LocalPaneSource(),
            paneSide: 0,
            initialPath: '/srv/app/config',
            onInterPaneDrop: (_, _) {},
            onOpenFile: (e) => asked.add([e.name]),
            onOpenFiles: (entries) async => asked.add([for (final e in entries) e.name]),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    return (asked, ProviderScope.containerOf(tester.element(find.byType(SftpPane))));
  }

  FakePaneFiles config() =>
      FakePaneFiles(home: '/srv/app/config')..folder('/srv/app/config', ['logs/', 'app.yaml', 'nginx.conf', 'redis.conf']);

  /// Clicks [names] with Ctrl held, as a person picks several rows.
  Future<void> pick(WidgetTester tester, List<String> names) async {
    await tester.tap(find.text(names.first));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    for (final n in names.skip(1)) {
      await tester.tap(find.text(n));
      await tester.pump(const Duration(milliseconds: 400));
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }

  Future<void> rightClick(WidgetTester tester, String name) async {
    await tester.tap(find.text(name), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
  }

  testWidgets('three files selected: the row menu opens all three, in the order listed', (tester) async {
    final (asked, _) = await open(tester, config());
    await pick(tester, ['redis.conf', 'app.yaml', 'nginx.conf']);
    await rightClick(tester, 'nginx.conf');
    final item = find.byKey(const ValueKey('sftp-menu-open-several'));
    expect(find.descendant(of: item, matching: find.text(en.sftpOpenSeveralInEditor(3))), findsOneWidget);
    expect(find.text(en.sftpOpenInEditor), findsNothing, reason: 'one file at a time is for one file');
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(asked, [
      ['app.yaml', 'nginx.conf', 'redis.conf'],
    ]);
  });

  testWidgets('with a folder among them: the label says folders are skipped, and none is handed over', (tester) async {
    final (asked, _) = await open(tester, config());
    await pick(tester, ['logs', 'app.yaml', 'redis.conf']);
    await rightClick(tester, 'app.yaml');
    final item = find.byKey(const ValueKey('sftp-menu-open-several'));
    expect(find.descendant(of: item, matching: find.text(en.sftpOpenSeveralSkipsFolders(2))), findsOneWidget);
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(asked, [
      ['app.yaml', 'redis.conf'],
    ]);
  });

  testWidgets('one file, or one file and a folder, keeps the one-file menu', (tester) async {
    final (_, _) = await open(tester, config());
    await pick(tester, ['app.yaml']);
    await rightClick(tester, 'app.yaml');
    expect(find.text(en.sftpOpenInEditor), findsOneWidget);
    expect(find.textContaining('in editor ('), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await pick(tester, ['app.yaml', 'logs']);
    await rightClick(tester, 'app.yaml');
    expect(find.byKey(const ValueKey('sftp-menu-open-several')), findsNothing);
  });

  testWidgets('Enter and the footer open them all too', (tester) async {
    final (asked, _) = await open(tester, config());
    await pick(tester, ['app.yaml', 'nginx.conf']);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(asked, [
      ['app.yaml', 'nginx.conf'],
    ]);
    await tester.tap(find.byKey(const ValueKey('sftp-footer-open-several')));
    await tester.pump();
    expect(asked.last, ['app.yaml', 'nginx.conf']);
    expect(find.descendant(of: find.byKey(const ValueKey('sftp-footer-open-several')), matching: find.text(en.sftpOpenSeveralInEditor(2))),
        findsOneWidget);
  });

  testWidgets('more than 20 files is said, and nothing opens', (tester) async {
    final files = FakePaneFiles(home: '/srv/app/config')
      ..folder('/srv/app/config', [for (var i = 1; i <= 23; i++) 'app-$i.log']);
    final (asked, container) = await open(tester, files);
    await tester.tap(find.text('app-1.log'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(asked, isEmpty);
    expect(container.read(notificationCenterProvider).history.first.title, en.editorOpenCap(23, kMaxFilesOpenedAtOnce));
    await tester.pump(const Duration(seconds: 12));
  });

  test('the cap is 20', () => expect(kMaxFilesOpenedAtOnce, 20));

  test('a file named as not text, or whose first bytes are not, is refused', () {
    expect(editorRefusesByName('logo.PNG'), isTrue);
    expect(editorRefusesByName('nginx.conf'), isFalse);
    expect(editorRefusesByName('Makefile'), isFalse);
    expect(bytesLookBinary([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]), isTrue);
    expect(bytesLookBinary('server {\n  listen 80;\n}\n'.codeUnits), isFalse);
    expect(bytesLookBinary(const <int>[]), isFalse);
  });

}
