import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';

import '../../visual/shots_util.dart';
import 'mcp_test_support.dart';

/// Pictures of the question an AI app waits on (5.5), drawn by the real dialog with the app's
/// themes and fonts, on a computer (1300 by 900) and a phone (390 by 844):
///
/// ```
/// flutter test --no-pub --dart-define=ZEST_ORCHARDS=true
///   "--dart-define=ZEST_AI_PROMPT_SHOTS=FOLDER" test/features/mcp/mcp_question_dialog_render_test.dart
/// ```
///
/// They are written to that folder as `render-NAME-computer.png` and `render-NAME-phone.png`. With no folder given
/// nothing is drawn or written: the test does nothing in the suite. Every host, address and name
/// on them is made up.
const _out = String.fromEnvironment('ZEST_AI_PROMPT_SHOTS');

const _claude = McpCaller(name: 'claude-code 2.1.4', label: 'Claude Code on this PC', tokenId: 'aaaaaaaaaaaaaaaa');

McpRunRequest _run(String command, {McpCaller caller = _claude, String host = 'web-01.example.com', String id = 'h1'}) =>
    McpRunRequest(
      caller: caller,
      hostName: host,
      connectionId: id,
      command: command,
      dangers: [for (final m in DangerousCommandService.checkFilled(command)) m.pattern],
    );

/// A command of 600 characters, as an AI app might send one.
String get _long {
  final parts = [
    for (var day = 1; day <= 30; day++)
      'gzip -9 /var/log/nginx/access.log.2026-11-${day.toString().padLeft(2, '0')}',
  ];
  final all = parts.join(' && ');
  return all.substring(0, 600).trimRight().padRight(600, 'x');
}

typedef _Shot = ({String name, McpRequest Function() request, String theme, String locale});

final List<_Shot> _shots = [
  (name: 'run-neutral', request: () => _run('sudo systemctl restart nginx'), theme: 'default_dark', locale: 'en'),
  (
    name: 'run-variable',
    request: () => _run(r'tar czf /srv/backup/$STAMP.tgz /var/www'),
    theme: 'default_dark',
    locale: 'en',
  ),
  (
    name: 'run-produced',
    request: () => _run(r'rm -rf $(cat /tmp/old-builds.txt)',
        caller: const McpCaller(name: 'cursor-vscode 1.4', label: 'Cursor', tokenId: 'bbbbbbbbbbbbbbbb'),
        host: 'build-03.example.com',
        id: 'h3'),
    theme: 'default_dark',
    locale: 'en',
  ),
  (
    name: 'run-flagged',
    request: () => _run('rm -rf /var/lib/docker',
        caller: const McpCaller(name: 'gemini-cli 0.9', label: 'Gemini CLI', tokenId: 'cccccccccccccccc'),
        host: 'db-02.example.com',
        id: 'h2'),
    theme: 'default_dark',
    locale: 'en',
  ),
  (name: 'run-long', request: () => _run(_long), theme: 'default_dark', locale: 'en'),
  (
    name: 'open-session',
    request: () => McpOpenRequest(
        caller: const McpCaller(name: 'cursor-vscode 1.4', label: 'Cursor', tokenId: 'bbbbbbbbbbbbbbbb'),
        hostName: 'db-02.example.com',
        connectionId: 'h2'),
    theme: 'default_dark',
    locale: 'en',
  ),
  (
    name: 'read-terminal',
    request: () => McpReadRequest(
        caller: const McpCaller(name: 'Gemini CLI', label: 'Gemini CLI', tokenId: 'cccccccccccccccc'),
        hostName: 'web-01.example.com',
        connectionId: 'h1'),
    theme: 'default_dark',
    locale: 'en',
  ),
  (
    name: 'read-script',
    request: () => McpReadScriptRequest(
        caller: const McpCaller(name: 'codex-cli 0.31', label: 'Codex', tokenId: 'dddddddddddddddd'),
        scriptName: 'Rotate the nginx logs'),
    theme: 'default_dark',
    locale: 'en',
  ),
  (
    name: 'unlabelled-app',
    request: () => _run('df -h /srv', caller: const McpCaller()),
    theme: 'default_dark',
    locale: 'en',
  ),
  (
    name: 'in-app-ai',
    request: () => _run('uptime', caller: const McpCaller.inApp()),
    theme: 'default_dark',
    locale: 'en',
  ),
  (
    name: 'long-names',
    request: () => _run(r'tar czf /srv/backup/$STAMP.tgz /var/www',
        caller: const McpCaller(
            name: 'claude-code 2.1.4',
            label: 'Claude Code in the terminal of the build laptop in the back office',
            tokenId: 'aaaaaaaaaaaaaaaa'),
        host: 'staging-eu-central-1-web-frontend-blue-04.internal.example.com',
        id: 'none'),
    theme: 'default_dark',
    locale: 'en',
  ),
  (name: 'run-neutral-daylight', request: () => _run('sudo systemctl restart nginx'), theme: 'default_light', locale: 'en'),
  (
    name: 'run-variable-daylight',
    request: () => _run(r'tar czf /srv/backup/$STAMP.tgz /var/www'),
    theme: 'default_light',
    locale: 'en',
  ),
  (name: 'run-neutral-arabic', request: () => _run('sudo systemctl restart nginx'), theme: 'default_dark', locale: 'ar'),
];

/// The app bundles no Arabic face (the system's own fills in on a device): for the pictures, the
/// system's Segoe UI where the computer has it, as the family Arabic letters fall back to. False
/// where it has none (the letters are then boxes).
Future<bool> _loadArabicFallback() async {
  final files = [for (final f in ['segoeui.ttf', 'segoeuib.ttf']) File('C:/Windows/Fonts/$f')];
  if (!files.every((f) => f.existsSync())) return false;
  final loader = FontLoader(_arabicFallback);
  for (final f in files) {
    loader.addFont(Future.value(ByteData.view(f.readAsBytesSync().buffer)));
  }
  await loader.load();
  return true;
}

const _arabicFallback = 'ShotArabicFallback';

ThemeData _withFallback(ThemeData data) => data.copyWith(
      textTheme: data.textTheme.apply(fontFamilyFallback: const [_arabicFallback]),
      primaryTextTheme: data.primaryTextTheme.apply(fontFamilyFallback: const [_arabicFallback]),
    );

/// Two more AI apps in the keychain of every picture (5.5): one with an icon of the catalog chosen
/// for it, one with a picture of the person's own. (The others are found by none: their marks are
/// their labels'.)
const _withIcon = 'eeeeeeeeeeeeeeee';
const _withPicture = 'ffffffffffffffff';

List<McpAppToken> _apps(String picture) => [
      appToken(kTokenA, 'zmcp_one', label: 'Claude Code on this PC'),
      appToken(_withIcon, 'zmcp_two', label: 'Deploy helper').withIcon(iconId: 'ai_cursor').withReadOnly(true),
      appToken(_withPicture, 'zmcp_three', label: 'Home lab helper').withIcon(customIcon: picture),
    ];

/// What a picture of an AI app's icon shows: a question one of them asks, the icon picker opened
/// for an AI app, or Settings' list of them.
typedef _IconShot = ({String name, String theme, McpRequest Function()? request, bool picker, bool list});

final List<_IconShot> _iconShots = [
  (
    name: 'run-chosen-icon',
    theme: 'default_dark',
    request: () => _run('systemctl status nginx',
        caller: const McpCaller(name: 'claude-code 2.1.4', label: 'Deploy helper', tokenId: _withIcon)),
    picker: false,
    list: false,
  ),
  (
    name: 'run-own-picture',
    theme: 'default_dark',
    request: () => _run('zpool status tank',
        caller: const McpCaller(name: 'claude-code 2.1.4', label: 'Home lab helper', tokenId: _withPicture),
        host: 'db-02.example.com',
        id: 'h2'),
    picker: false,
    list: false,
  ),
  (name: 'picker-ai-apps', theme: 'default_dark', request: null, picker: true, list: false),
  (name: 'picker-ai-apps-daylight', theme: 'default_light', request: null, picker: true, list: false),
  (name: 'settings-ai-apps', theme: 'default_dark', request: null, picker: false, list: true),
  (name: 'settings-ai-apps-daylight', theme: 'default_light', request: null, picker: false, list: true),
];

class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  /// One picture: [home] on a computer or a [phone] in [themeId] and [localeCode], the AI apps of
  /// [_apps] read from the keychain, then what [show] puts up, written as render-[name]-WHERE.png.
  Future<void> shoot(
    WidgetTester tester, {
    required String name,
    required bool phone,
    required String themeId,
    String localeCode = 'en',
    Widget home = const Scaffold(),
    void Function(BuildContext context)? show,
  }) async {
    if (_out.isEmpty) return;
    final where = phone ? 'phone' : 'computer';
    realShadows();
    await tester.runAsync(loadShotFonts);
    final arabic = localeCode == 'ar' && await tester.runAsync(_loadArabicFallback) == true;
    final picture = (await tester.runAsync(madeUpPicture))!;
    debugDefaultTargetPlatformOverride = phone ? TargetPlatform.android : TargetPlatform.windows;
    try {
      final locale = Locale(localeCode);
      L10nGlobal.update(lookupAppLocalizations(locale));
      final theme = BuiltInThemes.getById(themeId);
      AppColors.applyTheme(theme.colorScheme);
      tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({kMcpTokensKey: keptTokens(_apps(base64Encode(picture)))});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final at = DateTime(2026, 12, 1);
      await tester.runAsync(() async {
        for (final (id, label, address, user, icon) in const [
          ('h1', 'web-01.example.com', '10.50.0.7', 'deploy', 'ubuntu'),
          ('h2', 'db-02.example.com', '10.50.0.12', 'admin', 'debian'),
          ('h3', 'build-03.example.com', '10.50.0.21', 'ci', 'container'),
        ]) {
          await db.into(db.connections).insert(ConnectionsCompanion.insert(
                id: id,
                label: label,
                host: address,
                username: Value(user),
                iconId: Value(icon),
                createdAt: at,
                updatedAt: at,
              ));
        }
      });
      final key = GlobalKey();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
        isProProvider.overrideWith((ref) => _Plan()),
      ]);
      addTearDown(container.dispose);
      // The AI apps as the app has them read wherever one can ask.
      await tester.runAsync(() => container.read(mcpTokensProvider.future));
      late BuildContext context;
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: arabic ? _withFallback(theme.toThemeData()) : theme.toThemeData(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: locale,
            home: Builder(builder: (c) {
              context = c;
              return home;
            }),
          ),
        ),
      ));
      await tester.pump();
      show?.call(context);
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_out/render-$name-$where.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(data!.buffer.asUint8List());
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    } finally {
      debugDefaultTargetPlatformOverride = null;
      plainShadows();
      AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    }
  }

  for (final phone in [false, true]) {
    final where = phone ? 'phone' : 'computer';
    for (final shot in _shots) {
      testWidgets('${shot.name} ($where)', (tester) async {
        final request = shot.request();
        await shoot(tester,
            name: shot.name,
            phone: phone,
            themeId: shot.theme,
            localeCode: shot.locale,
            show: (context) => unawaited(showMcpRequest(context, request)));
        request.reply(false);
      });
    }
    for (final shot in _iconShots) {
      testWidgets('${shot.name} ($where)', (tester) async {
        final request = shot.request?.call();
        await shoot(
          tester,
          name: shot.name,
          phone: phone,
          themeId: shot.theme,
          home: shot.list
              ? const Scaffold(body: SingleChildScrollView(padding: EdgeInsets.all(20), child: McpAppsList()))
              : const Scaffold(),
          show: (context) {
            if (request != null) unawaited(showMcpRequest(context, request));
            if (shot.picker) {
              unawaited(showMcpAppIconPicker(context, label: 'Claude Code on this PC', iconId: 'ai_claude'));
            }
          },
        );
        request?.reply(false);
      });
    }
  }
}
