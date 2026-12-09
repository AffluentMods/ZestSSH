import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart' show aiPanelOpenProvider;
import 'package:zestssh/providers/help_dock_provider.dart';
import 'package:zestssh/ui/screens/desktop/focus_mode.dart' show exitFocusMode;
import 'package:zestssh/ui/screens/help/setup_guide_screen.dart' show SetupTopic, setupGuideDockProvider;

/// The AI dock takes the right side on its own (5.2): opening it puts the Help panel and the setup
/// guide away, and opening either of those puts the AI dock away, so what is on screen keeps its room
/// and never shrinks behind two panels. The AI's conversation is kept while its dock is closed.
///
/// A dock opened in focus mode ends it (5.2): focus mode keeps the docks off screen, so one asked
/// for would else open where nobody sees it.
///
/// Called from a widget's build ([WidgetRef.listen] is only allowed there).
void listenRightDocksTakeTurns(WidgetRef ref) {
  ref.listen<bool>(aiPanelOpenProvider, (_, open) {
    if (!open) return;
    exitFocusMode(ref);
    if (ref.read(helpDockProvider) != null) ref.read(helpDockProvider.notifier).state = null;
    if (ref.read(setupGuideDockProvider) != null) ref.read(setupGuideDockProvider.notifier).state = null;
  });
  ref.listen<HelpPage?>(helpDockProvider, (_, next) {
    if (next != null) exitFocusMode(ref);
    if (next != null && ref.read(aiPanelOpenProvider)) ref.read(aiPanelOpenProvider.notifier).state = false;
  });
  ref.listen<SetupTopic?>(setupGuideDockProvider, (_, next) {
    if (next != null) exitFocusMode(ref);
    if (next != null && ref.read(aiPanelOpenProvider)) ref.read(aiPanelOpenProvider.notifier).state = false;
  });
}
