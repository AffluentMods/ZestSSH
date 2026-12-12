// Layout rules for the host (connection) editor on a phone at large text, in
// English and in German (long words): at 360 x 780 and 390 x 844, text x1.0,
// x1.5 and x2.0, the real form is built and scrolled from top to foot. No
// overflow, the first field and Save can be reached, every text field is a
// finger's height at the largest text, and no text runs past the window's
// sides. Nothing is compared pixel by pixel.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/screens/connection/widgets/phone_host_form.dart' show PhoneFormBox;
import 'package:zestssh/ui/widgets/top_snackbar.dart';

import '../visual/shots_util.dart' show loadShotFonts;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;

  setUp(() async {
    debugTopSnackBarOnPhone = true;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = DateTime(2026, 12, 11);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h-web',
          label: 'web-01',
          host: '192.168.10.21',
          port: const Value(22),
          createdAt: at,
          updatedAt: at,
        ));
  });

  tearDown(() async {
    debugHostFormOnComputer = null;
    debugHostFormLocalShell = null;
    debugTopSnackBarOnPhone = null;
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, Size size, double scale, Locale locale, {String? connectionId}) async {
    debugHostFormOnComputer = false;
    debugHostFormLocalShell = true;
    await tester.runAsync(loadShotFonts);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final theme = BuiltInThemes.getById('graphite');
    AppColors.applyTheme(theme.colorScheme);
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
    ]);
    addTearDown(c.dispose);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('hosts'))),
      GoRoute(path: '/edit', builder: (_, _) => ConnectionEditScreen(connectionId: connectionId)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(
        theme: theme.toThemeData(),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        routerConfig: router,
      ),
    ));
    router.push('/edit');
    await settle(tester);
  }

  Finder keyed(String key) => find.byKey(ValueKey(key));

  /// Every drawn text and field that is in the window now: its rect, to be
  /// compared with the window's sides.
  void collect(WidgetTester tester, Size size, Map<String, double> fieldHeights, List<String> clipped) {
    final window = Offset.zero & size;
    for (final field in find.byType(TextField).evaluate()) {
      // The field as the person sees it: the box the form draws around it
      // (the bare TextField inside is only its line of text).
      final boxes = find.ancestor(of: find.byElementPredicate((e) => e == field), matching: find.byType(PhoneFormBox));
      final r = tester.getRect(boxes.evaluate().isEmpty ? find.byElementPredicate((e) => e == field) : boxes.first);
      if (r.bottom <= 0 || r.top >= size.height || r.width == 0) continue;
      // Only a field wholly in the window counts (the foot bar covers the rest).
      if (r.top < 0 || r.bottom > size.height) continue;
      final tf = field.widget as TextField;
      final name = tf.key ?? tf.decoration?.hintText ?? tf.decoration?.labelText ?? tf.controller?.text ?? 'unnamed';
      fieldHeights['$name (${r.width.toInt()} wide)'] = r.height;
    }
    for (final t in find.byType(RichText).evaluate()) {
      final box = t.renderObject as RenderBox;
      if (!box.attached || !box.hasSize || box.size.isEmpty) continue;
      final topLeft = box.localToGlobal(Offset.zero);
      final r = topLeft & box.size;
      // Only text that is (partly) on the screen vertically: a row scrolled
      // out of the window is clipped by the list on purpose.
      if (r.bottom <= 0 || r.top >= size.height) continue;
      final text = (t.widget as RichText).text.toPlainText();
      if (text.trim().isEmpty) continue;
      if (r.left < window.left - 0.5 || r.right > window.right + 0.5) {
        clipped.add('"$text" at $r');
      }
    }
  }

  var smallestField = double.infinity;
  tearDownAll(() => debugPrint('phone host form: smallest text field height seen at x2.0 = $smallestField'));

  for (final size in [const Size(360, 780), const Size(390, 844)]) {
    for (final locale in [const Locale('en'), const Locale('de')]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        testWidgets('${size.width.toInt()} x ${size.height.toInt()}, ${locale.languageCode}, text x$scale: '
            'no overflow, first field and Save reachable, fields tall enough, nothing clipped sideways', (tester) async {
          await pump(tester, size, scale, locale, connectionId: 'h-web');
          expect(tester.takeException(), isNull, reason: 'no overflow on opening');

          final scrollable = find.byType(Scrollable).first;
          final fieldHeights = <String, double>{};
          final clipped = <String>[];

          // From the top down to the foot, a step at a time.
          final position = tester.state<ScrollableState>(scrollable).position;
          position.jumpTo(position.minScrollExtent);
          await tester.pump();
          collect(tester, size, fieldHeights, clipped);
          // The first field is on the way down: reachable by scrolling.
          await tester.scrollUntilVisible(keyed('host-form-nickname'), 120, scrollable: scrollable);
          await tester.pump();
          expect(keyed('host-form-nickname').hitTestable(), findsOneWidget, reason: 'the first field can be reached');
          position.jumpTo(position.minScrollExtent);
          await tester.pump();
          for (var i = 0; i < 80; i++) {
            collect(tester, size, fieldHeights, clipped);
            if (position.pixels >= position.maxScrollExtent - 0.5) break;
            position.jumpTo((position.pixels + size.height * 0.4).clamp(0, position.maxScrollExtent).toDouble());
            await tester.pump();
            expect(tester.takeException(), isNull, reason: 'no overflow while scrolling');
          }
          expect(position.pixels, greaterThanOrEqualTo(position.maxScrollExtent - 0.5), reason: 'the foot was reached');

          // Save is in the foot bar: on the screen, whole, and a finger's height.
          final save = keyed('host-form-save');
          expect(save, findsOneWidget);
          expect(save.hitTestable(), findsOneWidget, reason: 'Save can be pressed');
          final s = tester.getRect(save);
          expect(s.left, greaterThanOrEqualTo(-0.01));
          expect(s.right, lessThanOrEqualTo(size.width + 0.01));
          expect(s.bottom, lessThanOrEqualTo(size.height + 0.01));
          expect(s.height, greaterThanOrEqualTo(44), reason: 'Save is a finger tall');

          expect(clipped, isEmpty, reason: 'no text runs past the window sides');
          expect(fieldHeights, isNotEmpty, reason: 'text fields were seen');
          if (scale >= 2.0) {
            for (final e in fieldHeights.entries) {
              expect(e.value, greaterThanOrEqualTo(44), reason: 'text field ${e.key} is at least 44 high at text x2');
              if (e.value < smallestField) smallestField = e.value;
            }
          }
        });
      }
    }
  }
}
