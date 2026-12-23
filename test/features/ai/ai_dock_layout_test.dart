// Layout rules for the AI panel docked beside a terminal (a computer's window):
// at three window widths, the dock's least and widest, and two text sizes, the
// real AiDock beside a stand-in for the terminal area has no overflow, leaves
// the terminal its room, shows every header button at a usable size and shows
// the whole input row. The panel is being redesigned: these are rules about
// room and reach, not about how it looks.
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_provider.dart' show AiProviderKind;
import 'package:zestssh/features/ai/ai_settings.dart' show aiSecretName;
import 'package:zestssh/features/ai/widgets/ai_panel.dart';
import 'package:zestssh/features/ai/widgets/ai_window.dart' show aiPopOutOfferedProvider;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The app's own fonts, so that widths are the real ones.
Future<void> _loadFonts() async {
  for (final (family, files) in [
    ('GeistSans', ['GeistSans-Regular.ttf', 'GeistSans-Medium.ttf', 'GeistSans-SemiBold.ttf', 'GeistSans-Bold.ttf']),
    ('JetBrainsMono', ['JetBrainsMono-Regular.ttf', 'JetBrainsMono-Bold.ttf']),
  ]) {
    final loader = FontLoader(family);
    for (final file in files) {
      final bytes = File('assets/fonts/$file').readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load().timeout(const Duration(seconds: 30));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  tearDown(() => debugTouchLayout = null);

  var smallestHeaderIcon = double.infinity;
  tearDownAll(() => debugPrint('AI dock: smallest header button side seen = $smallestHeaderIcon'));

  /// The least room the terminal beside the dock is left, as the dock's own
  /// rule promises: the dock is never more than 60% of the window.
  const terminalKey = ValueKey('terminal-stand-in');

  Future<void> pumpDock(WidgetTester tester, double window, double wanted, double scale) async {
    await tester.runAsync(_loadFonts);
    debugTouchLayout = false;
    // (Set up: the box is there once there is an AI to send to.)
    FlutterSecureStorage.setMockInitialValues({aiSecretName(AiProviderKind.anthropic): 'sk-ant-made-up-0000'});
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tree.close);
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(true)),
      aiPopOutOfferedProvider.overrideWithValue(true),
      aiDockWidthProvider.overrideWith((ref) => wanted),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(tree);
    container.read(isAppLockedProvider.notifier).state = false;
    tester.view.physicalSize = Size(window, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        // The shell's arrangement: what is in front takes what the dock leaves.
        home: const Scaffold(
          body: Row(children: [
            Expanded(child: ColoredBox(key: terminalKey, color: Colors.black)),
            AiDock(),
          ]),
        ),
      ),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  for (final window in [900.0, 1200.0, 1600.0]) {
    for (final (label, wanted) in [('least', kAiDockMinWidth), ('widest', kAiDockMaxWidth)]) {
      for (final scale in [1.0, 1.5]) {
        testWidgets('${window.toInt()} px window, dock at its $label, text x$scale: room kept, header buttons and input row in view',
            (tester) async {
          await pumpDock(tester, window, wanted, scale);
          expect(tester.takeException(), isNull, reason: 'no overflow');

          final shown = aiDockShownWidth(wanted, window);
          final panel = tester.getRect(find.byType(AiPanel));
          final terminal = tester.getRect(find.byKey(terminalKey));
          expect(terminal.width, greaterThanOrEqualTo(window * (1 - kAiDockMaxShare) - 6.5),
              reason: 'the terminal keeps at least 40% of the window');
          expect(terminal.width, greaterThanOrEqualTo(340), reason: 'and at least a usable width');
          expect(panel.width, closeTo(shown, 0.5), reason: 'the panel is the width the rule gives');
          expect(panel.right, lessThanOrEqualTo(window + 0.01));
          expect(panel.left, greaterThanOrEqualTo(terminal.right - 0.01), reason: 'beside the terminal, not over it');

          // Header: pop out, new conversation and close, all in the panel's width
          // and at least 32 square.
          final header = Rect.fromLTRB(panel.left, 0, panel.right, 48);
          for (final button in [
            find.byKey(const ValueKey('ai-pop-out')),
            find.byKey(const ValueKey('ai-new')),
            find.byTooltip(lookupAppLocalizations(const Locale('en')).close),
          ]) {
            expect(button, findsOneWidget);
            final r = tester.getRect(button);
            expect(header.inflate(0.5).contains(r.topLeft) && header.inflate(0.5).contains(r.bottomRight), isTrue,
                reason: 'a header button is inside the header: $r in $header');
            expect(r.width, greaterThanOrEqualTo(32));
            expect(r.height, greaterThanOrEqualTo(32));
            expect(button.hitTestable(), findsOneWidget);
            if (r.shortestSide < smallestHeaderIcon) smallestHeaderIcon = r.shortestSide;
          }

          // Input row: the box, and Send at its end, whole inside the panel and
          // the window.
          for (final key in ['ai-composer', 'ai-input', 'ai-send']) {
            final f = find.byKey(ValueKey(key));
            expect(f, findsOneWidget, reason: key);
            final r = tester.getRect(f);
            expect(r.left, greaterThanOrEqualTo(panel.left - 0.01), reason: '$key starts inside the panel');
            expect(r.right, lessThanOrEqualTo(panel.right + 0.01), reason: '$key ends inside the panel');
            expect(r.bottom, lessThanOrEqualTo(800.01), reason: '$key is above the window foot');
            expect(r.top, greaterThanOrEqualTo(48), reason: '$key is below the header');
            expect(r.width, greaterThan(0));
          }
          expect(find.byKey(const ValueKey('ai-send')).hitTestable(), findsOneWidget);
          final send = tester.getRect(find.byKey(const ValueKey('ai-send')));
          expect(send.height, greaterThanOrEqualTo(28), reason: 'Send is a usable size');
        });
      }
    }
  }
}
