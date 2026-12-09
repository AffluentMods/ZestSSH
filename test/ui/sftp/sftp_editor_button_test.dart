import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/ui/screens/editor/editor_document.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart';
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_locations_rail.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../../helpers/fake_editor_source.dart';
import '../../helpers/phone_screen_harness.dart';
import '../../helpers/played_sftp_host.dart';

/// The way back to the editor from the file screen (there was no easy way back to the editor):
/// while editor files are open, the SFTP screen's header has "Editor (N)", N the files open in the
/// editor (every host's), which shows the editor as its tab in the top bar does, with the tab that
/// was in front last. None open, no button. Hosts and files are made up.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  const button = ValueKey('sftp-editor-button');

  EditorDocument doc(String path, {String host = 'web-01'}) {
    final source = FakeEditorSource(path, hostLabel: host);
    return EditorDocument.fromBytes(source, source.bytes);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('a computer\'s file screen: hidden with no editor files, "Editor (N)" with them, N following the files '
      'opened and closed; pressed, the editor is in front with the tab that was in front last', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
    ]);
    addTearDown(container.dispose);
    final web = PlayedSftpHost()..home = '/srv/app';
    web.files['/srv/app/notes.txt'] = PlayedFile('x'.codeUnits);
    final sftp = SftpService(web.connect().client);
    await tester.runAsync(sftp.open);
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final ws = container.read(editorWorkspaceProvider)..hostedInShell = true;

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: SftpDualPaneScreen(sftp: sftp, connectionLabel: 'web-01', embedded: true)),
      ),
    ));
    await settle(tester);
    expect(find.byType(SftpLocationsRail), findsOneWidget, reason: 'the two panes and their rail');
    expect(find.byKey(button), findsNothing, reason: 'no editor files: no button');

    // Two files open, on two hosts.
    ws.add(doc('/srv/app/notes.txt'));
    final second = doc('/etc/nginx/nginx.conf', host: 'db-02');
    ws.add(second);
    await tester.pump();
    expect(find.byKey(button), findsOneWidget);
    expect(find.descendant(of: find.byKey(button), matching: find.text(en.sftpEditorButton(2))), findsOneWidget);

    // One more, then one closed: N follows.
    final third = doc('/srv/app/.env');
    ws.add(third);
    await tester.pump();
    expect(find.descendant(of: find.byKey(button), matching: find.text(en.sftpEditorButton(3))), findsOneWidget);
    ws.remove(third);
    await tester.pump();
    expect(find.descendant(of: find.byKey(button), matching: find.text(en.sftpEditorButton(2))), findsOneWidget);

    // Pressed: the editor in front, with its tab in front last.
    expect(ws.front, isFalse);
    await tester.tap(find.byKey(button));
    await tester.pump();
    expect(ws.front, isTrue);
    expect(ws.current, same(second));

    // Every file closed: no button.
    ws.clear();
    await tester.pump();
    expect(find.byKey(button), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  });

  testWidgets('a phone\'s file screen: "Editor (N)" in its header while editor files are open, none without; pressed, '
      'the editor\'s screen opens with the tab that was in front last', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    debugTouchLayout = true;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      debugTouchLayout = null;
    });
    final web = PlayedSftpHost()..home = '/srv/app';
    web.files['/srv/app/notes.txt'] = PlayedFile('x'.codeUnits);
    final sftp = SftpService(web.connect().client);
    await tester.runAsync(sftp.open);
    await PhoneScreenHarness.pump(tester, SftpDualPaneScreen(sftp: sftp, connectionLabel: 'web-01'));
    final container = ProviderScope.containerOf(tester.element(find.byType(SftpDualPaneScreen)));
    final ws = container.read(editorWorkspaceProvider);
    expect(find.byKey(const ValueKey('sftp-phone-layout')), findsOneWidget);
    expect(find.byKey(button), findsNothing);

    final first = doc('/srv/app/notes.txt');
    ws.add(first);
    await tester.pump();
    expect(find.descendant(of: find.byType(AppBar), matching: find.byKey(button)), findsOneWidget);
    expect(find.descendant(of: find.byKey(button), matching: find.text(en.sftpEditorButton(1))), findsOneWidget);
    final second = doc('/srv/app/app.conf');
    ws.add(second);
    ws.activate(first);
    await tester.pump();
    expect(find.descendant(of: find.byKey(button), matching: find.text(en.sftpEditorButton(2))), findsOneWidget);

    await tester.tap(find.byKey(button));
    await settle(tester);
    expect(find.byType(TextEditorScreen), findsOneWidget, reason: 'the editor\'s screen');
    expect(ws.current, same(first));
    await PhoneScreenHarness.takeDown(tester);
  });
}
