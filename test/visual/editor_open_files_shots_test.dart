import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/editor/editor_file_picker.dart';
import 'package:zestssh/ui/screens/editor/editor_source.dart';
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane_source.dart';

import '../helpers/fake_editor_source.dart';
import '../helpers/fake_pane_files.dart';
import 'shots_util.dart';

/// Pictures of Open files (the editor's "+") on a computer and a phone, and
/// of a file pane's menu with several files selected, in the dark theme with
/// the app's fonts. Made-up hosts and files only.
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/editor_open_files_shots_test.dart
///
/// Pictures land in build/shots/.
void main() {
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  FakePaneFiles web() {
    final files = FakePaneFiles(home: '/srv/app/config')..folder('/srv/app/config', ['certs/', 'conf.d/', 'logs/']);
    files.dirs['/srv/app/config']!.addAll([
      for (final (name, size) in [
        ('.env', 412),
        ('app.yaml', 1830),
        ('docker-compose.yml', 2764),
        ('nginx.conf', 4120),
        ('redis.conf', 61230),
        ('supervisord.conf', 940),
        ('logo.png', 18432),
      ])
        PaneFileEntry(
          name: name,
          path: '/srv/app/config/$name',
          isDirectory: false,
          size: size,
          modifiedAt: DateTime(2026, 11, 20, 9, 30),
        ),
    ]);
    return files;
  }

  FakePaneFiles hostFiles(String home, List<String> names) => FakePaneFiles(home: home)..folder(home, names);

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

  /// The editor showing app.yaml of web-01, on a computer or a phone.
  Future<GlobalKey> editor(WidgetTester tester, {required bool phone}) async {
    realShadows();
    await tester.runAsync(loadShotFonts);
    debugDefaultTargetPlatformOverride = phone ? TargetPlatform.android : TargetPlatform.windows;
    SharedPreferences.setMockInitialValues({'app_theme_id': 'default_dark'});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(theme.colorScheme);
    final key = GlobalKey();
    final file = FakeEditorSource('/srv/app/config/app.yaml',
        text: 'app:\n  name: orchard-api\n  port: 8080\n  workers: 4\n', folder: web());
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => false),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(onPressed: () => openInEditor(context, file), child: const Text('open')),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await settle(tester);
    return key;
  }

  Future<void> finish(WidgetTester tester) async {
    plainShadows();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
    debugDefaultTargetPlatformOverride = null;
  }

  testWidgets('a computer: Open files with three files ticked', (tester) async {
    final key = await editor(tester, phone: false);
    final files = web();
    unawaited(showEditorFilePicker(tester.element(find.byType(TextEditorScreen)), places: [
      place('current', 'web-01', files, kind: EditorPickKind.current, start: '/srv/app/config'),
      place('db', 'db-primary', hostFiles('/etc/postgresql/16/main', ['pg_hba.conf', 'postgresql.conf'])),
      place('logs', 'log-store', hostFiles('/var/log', ['syslog', 'auth.log'])),
      place('local', 'This PC', hostFiles('C:/Users/demo', ['notes.txt']), kind: EditorPickKind.thisComputer),
    ]));
    await settle(tester);
    for (final name in ['nginx.conf', 'docker-compose.yml', 'redis.conf']) {
      await tester.tap(find.byKey(ValueKey('editor-pick-check-$name')));
      await tester.pump();
    }
    await settle(tester);
    await saveShot(tester, key, 'editor-open-files-computer');
    await finish(tester);
  }, skip: !shotsEnabled);

  testWidgets('a phone: Open files as a sheet', (tester) async {
    final key = await editor(tester, phone: true);
    unawaited(showEditorFilePicker(tester.element(find.byType(TextEditorScreen)), places: [
      place('current', 'web-01', web(), kind: EditorPickKind.current, start: '/srv/app/config'),
      place('db', 'db-primary', hostFiles('/etc/postgresql/16/main', ['pg_hba.conf', 'postgresql.conf'])),
    ]));
    await settle(tester);
    for (final name in ['.env', 'docker-compose.yml']) {
      await tester.tap(find.byKey(ValueKey('editor-pick-check-$name')));
      await tester.pump();
    }
    await settle(tester);
    await saveShot(tester, key, 'editor-open-files-phone', pixelRatio: 2);
    await finish(tester);
  }, skip: !shotsEnabled);

  testWidgets('a computer: a file pane\'s menu with three files selected', (tester) async {
    realShadows();
    await tester.runAsync(loadShotFonts);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    SharedPreferences.setMockInitialValues({'app_theme_id': 'default_dark'});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(theme.colorScheme);
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => false),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: SftpPane(
              source: web(),
              sourceDescriptor: const LocalPaneSource(),
              paneSide: 0,
              initialPath: '/srv/app/config',
              onInterPaneDrop: (_, _) {},
              onOpenFile: (_) {},
              onOpenFiles: (_) async {},
            ),
          ),
        ),
      ),
    ));
    await settle(tester);
    await tester.tap(find.text('nginx.conf'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    for (final name in ['docker-compose.yml', 'redis.conf']) {
      await tester.tap(find.text(name));
      await tester.pump(const Duration(milliseconds: 400));
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(find.text('redis.conf'), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
    await settle(tester);
    await saveShot(tester, key, 'sftp-pane-open-several');
    await finish(tester);
  }, skip: !shotsEnabled);
}
