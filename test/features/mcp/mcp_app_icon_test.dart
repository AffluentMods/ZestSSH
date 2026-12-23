import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/data/os_catalog.dart';
import 'package:zestssh/core/models/host_icon_limits.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/mcp/widgets/mcp_app_mark.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart';
import 'package:zestssh/features/mcp/widgets/mcp_question_dialog.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;

import '../../visual/shots_util.dart';
import 'mcp_test_support.dart';

/// An AI app's icon (5.5, the owner: "allow people to choose from a selection of icons just like
/// server hosts have, and people can upload custom ones"): chosen in Settings, AI apps with the
/// host's picker, kept with the app's token in this device's keychain, and drawn wherever the
/// app's mark is. Still the person's choice alone: the name an app gives itself changes nothing.
/// Names and pictures are made up.

class _NoOrchards implements OrchardDatabaseStorage {
  @override
  Future<bool> exists(String orchardId) async => false;
  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async => throw StateError('no team here');
  @override
  Future<void> delete(String orchardId) async {}
  @override
  Future<List<String>> list() async => const [];
}

class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan(super.squeezed);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The system's file picker, giving [bytes] as the file the person chose.
class _Picked extends FilePicker {
  _Picked(this.bytes);

  final Uint8List bytes;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async =>
      FilePickerResult([PlatformFile(name: 'helper.png', size: bytes.length, bytes: bytes)]);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  const keychain = FlutterSecureStorage();

  /// What the keychain holds of the AI apps now, read as a start of the app reads it.
  Future<List<McpAppToken>> kept(WidgetTester tester) async {
    final raw = await tester.runAsync(() => keychain.read(key: kMcpTokensKey));
    return [for (final e in jsonDecode(raw!) as List) McpAppToken.fromJson(e)!];
  }

  Future<void> settle(WidgetTester tester, [int times = 6]) async {
    for (var i = 0; i < times; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Settings' list of AI apps on a start of the app with [apps] in the keychain ([raw]: the
  /// keychain's entry as it is, instead), on a computer.
  Future<(ProviderContainer, BuildContext)> pump(WidgetTester tester, {List<McpAppToken>? apps, String? raw}) async {
    await tester.runAsync(loadShotFonts);
    L10nGlobal.update(en);
    final t = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(t.colorScheme);
    FlutterSecureStorage.setMockInitialValues({kMcpTokensKey: raw ?? keptTokens(apps ?? const [])});
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    tester.view.physicalSize = const Size(1274, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
      isProProvider.overrideWith((ref) => _Plan(true)),
    ]);
    addTearDown(container.dispose);
    late BuildContext context;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: t.toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Builder(builder: (c) {
            context = c;
            return const SingleChildScrollView(padding: EdgeInsets.all(24), child: McpAppsList());
          }),
        ),
      ),
    ));
    await settle(tester);
    return (container, context);
  }

  /// The menu of the first app's card (Change icon, Remove), open.
  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('mcp-app-menu-$kTokenA')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> takeDown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  Finder markOf(String id) => find.byKey(ValueKey('mcp-app-mark-$id'));
  Finder inMark(String id, Finder f) => find.descendant(of: markOf(id), matching: f);

  /// The question [caller] asks to run uptime, put up over the list; its dialog.
  Future<McpRunRequest> ask(WidgetTester tester, BuildContext context, McpCaller caller) async {
    final r = McpRunRequest(caller: caller, hostName: 'web-01.example.com', command: 'uptime');
    unawaited(showMcpRequest(context, r));
    await settle(tester);
    expect(find.byType(McpQuestionDialog), findsOneWidget);
    return r;
  }

  Finder inQuestion(Finder f) => find.descendant(of: find.byType(McpQuestionDialog), matching: f);

  group('kept with the token', () {
    test('a catalog icon and a picture go into the record and come back from it; a record of before 5.5, with '
        'neither, reads as before', () {
      final png = base64Encode(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44,
        0x52, 0, 0, 0, 16, 0, 0, 0, 16, 8, 6, 0, 0, 0]);
      final app = appToken(kTokenA, 'zmcp_one', label: 'Deploy helper');
      final withIcon = app.withIcon(iconId: 'ai_cursor');
      final back = McpAppToken.fromJson(jsonDecode(jsonEncode(withIcon.toJson())))!;
      expect((back.iconId, back.customIcon), ('ai_cursor', null));
      final pictured = McpAppToken.fromJson(jsonDecode(jsonEncode(app.withIcon(customIcon: png).toJson())))!;
      expect((pictured.iconId, pictured.customIcon), (null, png));
      // Kept through what else changes of it.
      final used = back.usedAt(DateTime.utc(2026, 12, 1)).withReadOnly(true);
      expect((used.iconId, used.readOnly), ('ai_cursor', true));

      final old = {
        'id': kTokenA,
        'label': 'Claude Code',
        'hash': mcpTokenHash('zmcp_one'),
        'createdAt': '2026-11-20T00:00:00.000Z',
      };
      final read = McpAppToken.fromJson(old)!;
      expect((read.label, read.iconId, read.customIcon), ('Claude Code', null, null));
      expect(read.toJson().keys, isNot(contains('iconId')));
      expect(read.toJson().keys, isNot(contains('customIcon')));
    });

    test('a picture a host could not have is refused as a host\'s is: too long, not base64, not a PNG; an id not of '
        'the catalog\'s shape is dropped', () {
      final app = appToken(kTokenA, 'zmcp_one');
      final tooLong = 'A' * (kMaxHostIconChars + 4);
      final notPng = base64Encode(utf8.encode('GIF89a, not a PNG at all, padded out to be long enough'));
      for (final bad in [tooLong, notPng, 'not base64 %%%', '']) {
        expect(app.withIcon(customIcon: bad).customIcon, isNull, reason: bad.length.toString());
        final json = {...app.toJson(), 'customIcon': bad};
        expect(McpAppToken.fromJson(json)!.customIcon, isNull, reason: bad.length.toString());
      }
      for (final bad in ['../etc/passwd', 'Ai Claude', 'x' * 41, 7]) {
        expect(McpAppToken.fromJson({...app.toJson(), 'iconId': bad})!.iconId, isNull, reason: '$bad');
      }
    });
  });

  testWidgets('a catalog icon chosen in Settings: the AI apps come first in the picker; it is kept across a new start '
      'and shown in the list and in the question the app asks', (tester) async {
    var (container, context) = await pump(tester, apps: [appToken(kTokenA, 'zmcp_one', label: 'Deploy helper')]);
    // Before: the initials of its name.
    expect(inMark(kTokenA, find.text('De')), findsOneWidget);

    await openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('mcp-app-icon-change-$kTokenA')));
    await settle(tester);
    // Its marks first, the host icons after.
    final aiApps = tester.getTopLeft(find.text(en.hostIconCatAiApps.toUpperCase())).dy;
    expect(aiApps, lessThan(tester.getTopLeft(find.text(en.hostIconCatOs.toUpperCase())).dy));
    expect(find.text(en.hostIconColorLabel), findsNothing, reason: 'a mark keeps its own colour');
    await tester.tap(find.text('Cursor'));
    await settle(tester, 2);
    expect(find.descendant(of: find.byKey(const ValueKey('mcp-app-icon-preview')), matching: find.byKey(const ValueKey('ai-mark-cursor'))),
        findsOneWidget);
    await tester.tap(find.text(en.hostIconApply));
    await settle(tester);

    expect((await kept(tester)).single.iconId, 'ai_cursor');
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-cursor'))), findsOneWidget);

    // A new start of the app, on what the keychain holds.
    final raw = await tester.runAsync(() => keychain.read(key: kMcpTokensKey));
    await takeDown(tester);
    (container, context) = await pump(tester, raw: raw);
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-cursor'))), findsOneWidget);

    // Its question: Cursor's mark, which it says nothing of; never Claude's, which it says it is.
    final r = await ask(tester, context, const McpCaller(name: 'Claude Code', label: 'Deploy helper', tokenId: kTokenA));
    expect(inQuestion(find.byKey(const ValueKey('ai-mark-cursor'))), findsOneWidget);
    expect(inQuestion(find.byKey(const ValueKey('ai-mark-claude'))), findsNothing);
    r.reply(false);
    await settle(tester);
    await takeDown(tester);
  });

  testWidgets('a picture of one\'s own: uploaded as a host\'s is, kept across a new start, drawn as it is in the list '
      'and in the question', (tester) async {
    final picture = (await tester.runAsync(madeUpPicture))!;
    // (No picker is set in a test before: this file's own, for its tests alone.)
    FilePicker.platform = _Picked(picture);
    var (container, context) = await pump(tester, apps: [appToken(kTokenA, 'zmcp_one', label: 'Home lab helper')]);

    await openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('mcp-app-icon-change-$kTokenA')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('host-icon-upload')));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('mcp-app-icon-preview')), matching: find.byKey(const ValueKey('ai-mark-picture'))),
        findsOneWidget);
    await tester.tap(find.text(en.hostIconApply));
    await settle(tester);

    final app = (await kept(tester)).single;
    expect(app.customIcon, isNotNull);
    expect(hostIconBytes(app.customIcon), isNotNull, reason: 'a PNG a host could have');
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-picture'))), findsOneWidget);
    // Drawn as it is: no colour put over it.
    final image = tester.widget<Image>(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-picture'))));
    expect((image.color, image.colorBlendMode, image.fit), (null, null, BoxFit.cover));

    final raw = await tester.runAsync(() => keychain.read(key: kMcpTokensKey));
    await takeDown(tester);
    (container, context) = await pump(tester, raw: raw);
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-picture'))), findsOneWidget);
    final r = await ask(tester, context, const McpCaller(name: 'claude-code', label: 'Home lab helper', tokenId: kTokenA));
    expect(inQuestion(find.byKey(const ValueKey('ai-mark-picture'))), findsOneWidget);
    r.reply(false);
    await settle(tester);
    await takeDown(tester);
  });

  testWidgets('a file that is no picture is refused as the host picker refuses it, and nothing is kept', (tester) async {
    FilePicker.platform = _Picked(Uint8List.fromList(utf8.encode('#!/bin/sh\necho this is no picture\n')));
    // (The message as a card on screen, where a test can read it, not the system's notification.)
    debugTopSnackBarOnPhone = true;
    addTearDown(() => debugTopSnackBarOnPhone = null);
    await pump(tester, apps: [appToken(kTokenA, 'zmcp_one', label: 'Claude Code')]);
    await openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('mcp-app-icon-change-$kTokenA')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('host-icon-upload')));
    await settle(tester);
    expect(find.text(en.hostIconUploadFailed), findsOneWidget);
    await tester.tap(find.text(en.hostIconApply));
    await settle(tester);
    final app = (await kept(tester)).single;
    expect((app.iconId, app.customIcon), (null, null));
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-claude'))), findsOneWidget);
    await settle(tester, 40);
    await takeDown(tester);
  });

  testWidgets('the icon taken away (Use auto): the mark its name gives comes back, in the list and the keychain',
      (tester) async {
    await pump(tester, apps: [appToken(kTokenA, 'zmcp_one', label: 'Claude Code').withIcon(iconId: 'server')]);
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-icon-server'))), findsOneWidget);
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-claude'))), findsNothing);
    await openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('mcp-app-icon-change-$kTokenA')));
    await settle(tester);
    await tester.tap(find.text(en.hostIconResetAuto));
    await settle(tester, 2);
    await tester.tap(find.text(en.hostIconApply));
    await settle(tester);
    expect((await kept(tester)).single.iconId, isNull);
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-claude'))), findsOneWidget);
    expect(inMark(kTokenA, find.byKey(const ValueKey('ai-mark-icon-server'))), findsNothing);
    await takeDown(tester);
  });

  testWidgets('Add an AI app: its icon is chosen in the same dialog, which comes back with the name typed, and kept '
      'with the new token', (tester) async {
    await pump(tester, apps: const []);
    await tester.tap(find.byKey(const ValueKey('mcp-app-add')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('mcp-app-name')), 'Gemini on the build box');
    await settle(tester, 2);
    final field = find.byKey(const ValueKey('mcp-app-add-icon'));
    expect(find.descendant(of: field, matching: find.byKey(const ValueKey('ai-mark-gemini'))), findsOneWidget,
        reason: 'the mark its name gives, before any is chosen');
    await tester.tap(find.byKey(const ValueKey('mcp-app-add-icon-change')));
    await settle(tester);
    // In the dialog's place: no dialog over a dialog.
    expect(find.byKey(const ValueKey('mcp-app-name')), findsNothing);
    await tester.tap(find.text('Ollama'));
    await settle(tester, 2);
    await tester.tap(find.text(en.hostIconApply));
    await settle(tester);
    expect(tester.widget<EditableText>(find.descendant(of: find.byKey(const ValueKey('mcp-app-name')), matching: find.byType(EditableText))).controller.text,
        'Gemini on the build box');
    expect(find.descendant(of: field, matching: find.byKey(const ValueKey('ai-mark-ollama'))), findsOneWidget);
    expect(find.descendant(of: field, matching: find.text('Ollama')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('zest-dialog-primary')));
    await settle(tester);
    final app = (await kept(tester)).single;
    expect((app.label, app.iconId), ('Gemini on the build box', 'ai_ollama'));
    await tester.tap(find.text(en.done));
    await settle(tester);
    expect(inMark(app.id, find.byKey(const ValueKey('ai-mark-ollama'))), findsOneWidget);
    await takeDown(tester);
  });

  testWidgets('THE TRUST RULE, with icons: only the token the request came with brings an icon; the name an app gives '
      'itself never does', (tester) async {
    final (container, context) = await pump(tester, apps: [
      appToken(kTokenA, 'zmcp_one', label: 'Deploy helper'),
      appToken(kTokenB, 'zmcp_two', label: 'Notes').withIcon(iconId: 'ai_gemini'),
    ]);
    expect(container.read(mcpTokensProvider).value, hasLength(2));
    for (final (caller, shows, never) in [
      // No icon chosen for it: its name's initials, whatever it says it is.
      (const McpCaller(name: 'Claude', label: 'Deploy helper', tokenId: kTokenA), 'De', 'ai-mark-claude'),
      // It says it is Claude; the person gave it Gemini's.
      (const McpCaller(name: 'Claude', label: 'Notes', tokenId: kTokenB), 'ai-mark-gemini', 'ai-mark-claude'),
      // A token that is none of the person's: no icon of anyone's.
      (const McpCaller(name: 'Gemini CLI', label: 'Deploy helper', tokenId: 'cccccccccccccccc'), 'De', 'ai-mark-gemini'),
    ]) {
      final r = await ask(tester, context, caller);
      final want = shows.startsWith('ai-mark') ? find.byKey(ValueKey(shows)) : find.text(shows);
      expect(inQuestion(want), findsOneWidget, reason: '${caller.name} / ${caller.tokenId}');
      expect(inQuestion(find.byKey(ValueKey(never))), findsNothing, reason: '${caller.name} / ${caller.tokenId}');
      r.reply(false);
      await settle(tester);
    }
    // And a mark drawn with nothing chosen is the label's, by the catalog's own ids too.
    expect(OsCatalog.aiMarkOf('ai_cursor'), 'cursor');
    expect(OsCatalog.aiMarkOf('ai_codex'), isNull, reason: 'initials: no logo of OpenAI is drawn');
    expect(OsCatalog.aiMarkOf('cursor'), isNull);
    await takeDown(tester);
  });

  testWidgets('the tokens are never read for a mark: a question with none read yet draws the label\'s', (tester) async {
    // (Read only where an AI app can ask, so a question cannot be what reads the keychain.)
    await tester.runAsync(loadShotFonts);
    L10nGlobal.update(en);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: McpCallerMark(McpCaller(name: 'x', label: 'Cursor', tokenId: kTokenA))),
      ),
    ));
    expect(find.byKey(const ValueKey('ai-mark-cursor')), findsOneWidget);
    expect(container.exists(mcpTokensProvider), isFalse);
    expect(container.exists(mcpServerProvider), isFalse);
  });
}
