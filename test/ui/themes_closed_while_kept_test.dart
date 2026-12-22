import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/theme_providers.dart';
import 'package:zestssh/theme/terminal_themes.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';
import 'package:zestssh/ui/screens/settings/appearance_screen.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Preferences that keep the custom themes only once [go] is completed.
class _SlowPrefs implements SharedPreferences {
  _SlowPrefs(this._p);

  final SharedPreferences _p;
  final go = Completer<void>();
  var waiting = false;

  @override
  Future<bool> setString(String key, String value) async {
    if (key.contains('custom')) {
      waiting = true;
      await go.future;
    }
    return _p.setString(key, value);
  }

  @override
  Set<String> getKeys() => _p.getKeys();
  @override
  Object? get(String key) => _p.get(key);
  @override
  bool? getBool(String key) => _p.getBool(key);
  @override
  int? getInt(String key) => _p.getInt(key);
  @override
  double? getDouble(String key) => _p.getDouble(key);
  @override
  String? getString(String key) => _p.getString(key);
  @override
  bool containsKey(String key) => _p.containsKey(key);
  @override
  List<String>? getStringList(String key) => _p.getStringList(key);
  @override
  Future<bool> setBool(String key, bool value) => _p.setBool(key, value);
  @override
  Future<bool> setInt(String key, int value) => _p.setInt(key, value);
  @override
  Future<bool> setDouble(String key, double value) => _p.setDouble(key, value);
  @override
  Future<bool> setStringList(String key, List<String> value) => _p.setStringList(key, value);
  @override
  Future<bool> remove(String key) => _p.remove(key);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker extends FilePicker {
  _Picker(this.path);

  final String path;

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
      FilePickerResult([PlatformFile(path: path, name: 'sunset.zestheme', size: 0)]);
}

/// Settings closed while a theme is being deleted or imported: it is done to
/// the end, the theme in use giving way to the default one, and nothing reads
/// a page that is gone.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late _SlowPrefs prefs;
  late ProviderContainer container;

  Future<void> pump(WidgetTester tester, Widget page, Map<String, Object> stored, {double width = 420}) async {
    tester.view.physicalSize = Size(width, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(stored);
    prefs = _SlowPrefs(await SharedPreferences.getInstance());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: page),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// Closes the app's pages while the themes are being kept, then lets it end.
  Future<void> closeAndGoOn(WidgetTester tester) async {
    expect(prefs.waiting, isTrue, reason: 'the themes are being kept');
    await tester.pumpWidget(const SizedBox());
    prefs.go.complete();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 10));
    expect(tester.takeException(), isNull);
  }

  Future<String> harbour() async {
    SharedPreferences.setMockInitialValues({});
    final id = await TerminalThemes.saveCustomTheme(
        prefs: await SharedPreferences.getInstance(), name: 'Harbour', theme: TerminalThemes.builtIn['dracula']!);
    addTearDown(() async =>
        TerminalThemes.deleteCustomTheme(prefs: await SharedPreferences.getInstance(), id: id));
    return id;
  }

  Finder answer(String label) => find.descendant(of: find.byType(ZestConfirmDialog), matching: find.text(label));

  testWidgets("a phone's terminal theme in use", (tester) async {
    final id = await harbour();
    await pump(tester, const AppearanceScreen(), {'terminal_theme': id});
    await tester.tap(find.descendant(
        of: find.byKey(ValueKey('appearance-saved-terminal-$id')), matching: find.byIcon(LucideIcons.trash2)));
    await tester.pumpAndSettle();
    await tester.tap(answer(en.delete));
    await tester.pumpAndSettle();
    await closeAndGoOn(tester);
    expect(container.read(terminalThemeIdProvider), TerminalThemes.defaultId);
  });

  testWidgets("a phone's app theme in use", (tester) async {
    final sunset = BuiltInThemes.getById('dracula').colorScheme.copyWith(id: 'custom_app_1', name: 'Sunset');
    await pump(tester, const AppearanceScreen(), {
      'custom_app_themes_v1': jsonEncode([sunset.toJson()]),
    });
    await tester.tap(find.byKey(const ValueKey('appearance-app-theme-custom_app_1')));
    await tester.pumpAndSettle();
    expect(container.read(appThemeIdProvider), 'custom_app_1');
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('appearance-saved-app-custom_app_1')), matching: find.byIcon(LucideIcons.trash2)));
    await tester.pumpAndSettle();
    await tester.tap(answer(en.themeDesignDeleteTheme));
    await tester.pumpAndSettle();
    await closeAndGoOn(tester);
    expect(container.read(appThemeIdProvider), kDefaultAppThemeId);
  });

  testWidgets('an app theme imported on a phone', (tester) async {
    final dir = Directory.systemTemp.createTempSync('zest_theme_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/sunset.zestheme')
      ..writeAsStringSync(jsonEncode({
        'name': 'Sunset',
        'type': 'app',
        'colors': BuiltInThemes.getById('dracula').colorScheme.toJson(),
      }));
    FilePicker.platform = _Picker(file.path);
    await pump(tester, const AppearanceScreen(), {});
    await tester.tap(find.text(en.appearanceImportTheme));
    for (var i = 0; i < 100 && !prefs.waiting; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await closeAndGoOn(tester);
    final imported = container.read(customAppThemesProvider).values.single;
    expect(imported.name, 'Sunset');
    expect(container.read(appThemeIdProvider), imported.id, reason: 'and used, as an import is');
  });

  testWidgets("a computer's terminal theme in use", (tester) async {
    final id = await harbour();
    await pump(tester, const SettingsInlineView(), {'terminal_theme': id, kSettingsLastSectionKey: 'terminal'},
        width: 1100);
    await tester.tap(find.bySemanticsLabel(en.a11yRemoveNamed('Harbour')));
    await tester.pumpAndSettle();
    await tester.tap(answer(en.settingsInlineDeleteTheme));
    await tester.pumpAndSettle();
    await closeAndGoOn(tester);
    expect(container.read(terminalThemeIdProvider), TerminalThemes.defaultId);
  });
}
