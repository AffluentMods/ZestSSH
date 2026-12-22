import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';

import '../visual/shots_util.dart';

/// A computer's host editor at its narrowest (460 wide, docked beside the
/// Hosts page): the eleven protocols stand in three rows, every name
/// whole (in one row each was 31 wide: "SF...", "FT...", "Te..."), and the
/// one chosen is in the brand's soft fill and border, so the solid orange
/// stays the Save button's alone.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  setUp(() {
    debugHostFormOnComputer = true;
    debugHostFormLocalShell = true;
  });
  tearDown(() {
    debugHostFormOnComputer = null;
    debugHostFormLocalShell = null;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, double width) async {
    await tester.runAsync(loadShotFonts);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: ConnectionEditScreen(inDialog: true, onClose: () {})),
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  const names = ['ssh', 'sftp', 'ftps', 'vnc', 'rdp', 'mosh', 'et', 'telnet', 'serial', 'local_serial', 'localShell'];
  Finder tile(String name) => find.byKey(ValueKey('host-form-protocol-$name'));

  testWidgets('460 wide: three rows, each name whole', (tester) async {
    await open(tester, 460);
    for (final n in names) {
      expect(tile(n), findsOneWidget, reason: n);
    }
    final rects = [for (final n in names) tester.getRect(tile(n))];
    expect(rects.map((r) => r.top).toSet(), hasLength(3), reason: 'three rows');
    expect(rects.take(4).map((r) => r.top).toSet(), hasLength(1), reason: 'four in the first');
    for (final r in rects) {
      expect(r.height, 32);
      expect(r.width, greaterThan(60), reason: 'room for a name (it was 31)');
    }
    for (final n in names) {
      final words = tester.renderObject<RenderParagraph>(find.descendant(of: tile(n), matching: find.byType(RichText)));
      expect(words.didExceedMaxLines, isFalse, reason: '$n: "${words.text.toPlainText()}" whole');
      expect(words.size.width, lessThan(tester.getSize(tile(n)).width - 4), reason: '$n fits its tile');
    }
    await finish(tester);
  });

  testWidgets('the one chosen: the soft fill and the brand border, not the solid orange; a tap moves it',
      (tester) async {
    await open(tester, 460);
    BoxDecoration box(String n) => tester
        .widget<AnimatedContainer>(find.descendant(of: tile(n), matching: find.byType(AnimatedContainer)))
        .decoration! as BoxDecoration;
    expect(box('ssh').color, ZestTokens.brandFill);
    expect(box('ssh').color, isNot(ZestTokens.brand));
    expect((box('ssh').border! as Border).top.color, ZestTokens.brandBorder);
    expect(box('telnet').color, ZestTokens.surfaceSunken);

    await tester.tap(tile('vnc'));
    await settle(tester);
    expect(box('vnc').color, ZestTokens.brandFill);
    expect(box('ssh').color, ZestTokens.surfaceSunken);
    expect(find.text(en.zestHostFieldProtocol), findsOneWidget);
    await finish(tester);
  });
}
