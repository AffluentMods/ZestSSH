import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Ephemeral desktop terminal-first focus mode: hides side panels and docks so
/// the terminal fills the window, and restores every previously open panel and
/// dock when toggled back off. Never persisted across restarts.
final focusModeProvider = StateProvider<bool>((ref) => false);

/// Toggles desktop focus mode on or off.
void toggleFocusMode(WidgetRef ref) {
  final current = ref.read(focusModeProvider);
  ref.read(focusModeProvider.notifier).state = !current;
}

/// Exits desktop focus mode if it is currently active.
void exitFocusMode(WidgetRef ref) {
  if (ref.read(focusModeProvider)) {
    ref.read(focusModeProvider.notifier).state = false;
  }
}
