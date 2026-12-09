import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart' show aiPanelOpenProvider, aiDockShownWidth, kAiDockMinWidth;
import 'package:zestssh/providers/help_dock_provider.dart';
import 'package:zestssh/ui/screens/desktop/focus_mode.dart' show focusModeProvider;
import 'package:zestssh/ui/screens/desktop/right_docks.dart';
import 'package:zestssh/ui/screens/help/setup_guide_screen.dart' show SetupTopic, setupGuideDockProvider;

/// The AI dock and the Help panel or the setup guide take turns on the right (5.2): opening one puts
/// the other away, so the content never shrinks behind two panels.
void main() {
  late ProviderContainer container;

  Future<void> mount(WidgetTester tester) async {
    container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: Consumer(builder: (context, ref, _) {
        listenRightDocksTakeTurns(ref);
        return const SizedBox.shrink();
      }),
    ));
  }

  testWidgets('opening the AI dock puts the Help panel and the setup guide away', (tester) async {
    await mount(tester);
    container.read(helpDockProvider.notifier).state = HelpPage.home;
    await tester.pump();
    container.read(aiPanelOpenProvider.notifier).state = true;
    await tester.pump();
    expect(container.read(helpDockProvider), isNull);
    expect(container.read(aiPanelOpenProvider), isTrue);

    container.read(aiPanelOpenProvider.notifier).state = false;
    container.read(setupGuideDockProvider.notifier).state = SetupTopic.snippets;
    await tester.pump();
    container.read(aiPanelOpenProvider.notifier).state = true;
    await tester.pump();
    expect(container.read(setupGuideDockProvider), isNull);
  });

  testWidgets('a dock opened in focus mode ends it, so it is seen (the AI dock, the Help panel, the setup guide)',
      (tester) async {
    await mount(tester);
    void focus() => container.read(focusModeProvider.notifier).state = true;

    focus();
    container.read(aiPanelOpenProvider.notifier).state = true;
    await tester.pump();
    expect(container.read(focusModeProvider), isFalse, reason: 'the AI dock');

    container.read(aiPanelOpenProvider.notifier).state = false;
    focus();
    container.read(helpDockProvider.notifier).state = HelpPage.home;
    await tester.pump();
    expect(container.read(focusModeProvider), isFalse, reason: 'the Help panel');

    container.read(helpDockProvider.notifier).state = null;
    focus();
    container.read(setupGuideDockProvider.notifier).state = SetupTopic.snippets;
    await tester.pump();
    expect(container.read(focusModeProvider), isFalse, reason: 'the setup guide');

    // A dock closing leaves focus mode as it is.
    container.read(setupGuideDockProvider.notifier).state = null;
    focus();
    await tester.pump();
    expect(container.read(focusModeProvider), isTrue);
  });

  testWidgets('opening the Help panel or the setup guide puts the AI dock away', (tester) async {
    await mount(tester);
    container.read(aiPanelOpenProvider.notifier).state = true;
    await tester.pump();
    container.read(helpDockProvider.notifier).state = HelpPage.support;
    await tester.pump();
    expect(container.read(aiPanelOpenProvider), isFalse);
    expect(container.read(helpDockProvider), HelpPage.support, reason: 'the panel asked for stays open');

    container.read(helpDockProvider.notifier).state = null;
    container.read(aiPanelOpenProvider.notifier).state = true;
    await tester.pump();
    container.read(setupGuideDockProvider.notifier).state = SetupTopic.automation;
    await tester.pump();
    expect(container.read(aiPanelOpenProvider), isFalse);
    expect(container.read(setupGuideDockProvider), SetupTopic.automation);
  });

  test('the dock is never wider than 60% of the window, nor narrower than its least', () {
    expect(aiDockShownWidth(420, 1600), 420);
    expect(aiDockShownWidth(2000, 2400), 900, reason: 'its most');
    expect(aiDockShownWidth(800, 1000), 600, reason: '60% of a 1000 wide window');
    expect(aiDockShownWidth(100, 1600), kAiDockMinWidth);
  });
}
