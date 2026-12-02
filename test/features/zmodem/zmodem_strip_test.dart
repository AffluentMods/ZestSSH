import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/zmodem/zmodem_link.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/features/zmodem/zmodem_strip.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';

/// The strip over a terminal for a ZMODEM transfer (5.0): what it offers at
/// each stage, at a computer's width and a phone's, with nothing overflowing.
void main() {
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
  });

  tearDown(() => container.dispose());

  Future<void> show(WidgetTester tester, ZmodemView view, {double width = 1000}) async {
    tester.view.physicalSize = Size(width, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container.read(zmodemViewProvider('s1').notifier).state = view;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Column(children: [ZmodemStrip(sessionId: 's1')])),
      ),
    ));
    await tester.pump();
  }

  testWidgets('sz asked on a computer: Save in Downloads, Choose folder, Decline', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await show(tester, const ZmodemView(direction: ZmodemDirection.download, stage: ZmodemStage.asking));
    final save = find.byKey(const ValueKey('zmodem-save-s1')).evaluate().length;
    final choose = find.byKey(const ValueKey('zmodem-choose-folder-s1')).evaluate().length;
    final decline = find.byKey(const ValueKey('zmodem-decline-s1')).evaluate().length;
    final asked = find.text('The host wants to send you files (sz).').evaluate().length;
    debugDefaultTargetPlatformOverride = null;
    expect([asked, save, choose, decline], [1, 1, 1, 1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sz asked on a phone: Save and Decline, at its width', (tester) async {
    await show(tester, const ZmodemView(direction: ZmodemDirection.download, stage: ZmodemStage.asking), width: 360);
    expect(find.byKey(const ValueKey('zmodem-save-s1')), findsOneWidget);
    expect(find.byKey(const ValueKey('zmodem-choose-folder-s1')), findsNothing);
    expect(find.byKey(const ValueKey('zmodem-decline-s1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rz asked: Choose files and Decline, at a phone\'s width too', (tester) async {
    await show(tester, const ZmodemView(direction: ZmodemDirection.upload, stage: ZmodemStage.asking), width: 360);
    expect(find.text('The host is waiting for files from you (rz).'), findsOneWidget);
    expect(find.byKey(const ValueKey('zmodem-choose-files-s1')), findsOneWidget);
    expect(find.byKey(const ValueKey('zmodem-decline-s1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('running: the file, its bytes, a bar and Cancel', (tester) async {
    await show(
        tester,
        const ZmodemView(
            direction: ZmodemDirection.download,
            stage: ZmodemStage.running,
            fileName: 'a.bin',
            fileNumber: 2,
            fileCount: 3,
            done: 1024,
            length: 4096));
    expect(find.textContaining('Receiving a.bin (2 of 3)'), findsOneWidget);
    expect(find.byKey(const ValueKey('zmodem-cancel-s1')), findsOneWidget);
    expect(find.byKey(const ValueKey('zmodem-progress-s1')), findsOneWidget);
  });

  testWidgets('ended with an error: its code, Copy details and Dismiss, no Cancel', (tester) async {
    await show(tester,
        const ZmodemView(direction: ZmodemDirection.download, stage: ZmodemStage.ended, end: ZmodemEnd.hostSilent));
    expect(find.textContaining('(ZS-1024)'), findsOneWidget);
    expect(find.byKey(const ValueKey('zmodem-details-s1')), findsOneWidget);
    expect(find.byKey(const ValueKey('zmodem-dismiss-s1')), findsOneWidget);
    expect(find.byKey(const ValueKey('zmodem-cancel-s1')), findsNothing);
  });

  testWidgets('nothing asked: nothing shown', (tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Column(children: [ZmodemStrip(sessionId: 's1')])),
      ),
    ));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('host'), findsNothing);
  });
}
