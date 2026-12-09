/// What ZestSSH AI (the in-app AI) may do without asking (5.4): one choice, kept on this device.
///
/// - [AiPermissionMode.askAll], the default: it asks before it opens a session, reads a terminal or
///   runs anything, as it always has.
/// - [AiPermissionMode.readsOnItsOwn]: it reads what the terminals of its hosts show without asking
///   (once a session, as an allowed read is kept); opening a session, a script's text and every
///   command still ask.
/// - [AiPermissionMode.readOnly]: it may read (asking, as in [AiPermissionMode.askAll]) and never
///   change anything: a command or a script run is refused before anything is asked, as for an AI app
///   the person made read only.
///
/// Its hosts are a separate choice (the scope, mcp_scopes.dart): no mode reaches a host it was not let
/// use. Reset all settings puts it back to [AiPermissionMode.askAll].
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/providers/core_providers.dart' show sharedPreferencesProvider;

enum AiPermissionMode { askAll, readsOnItsOwn, readOnly }

/// Where the mode is kept.
const kAiPermissionModeKey = 'ai_permission_mode';

final aiPermissionModeProvider = NotifierProvider<AiPermissionModeNotifier, AiPermissionMode>(AiPermissionModeNotifier.new);

class AiPermissionModeNotifier extends Notifier<AiPermissionMode> {
  @override
  AiPermissionMode build() {
    final kept = ref.read(sharedPreferencesProvider).getString(kAiPermissionModeKey);
    // Anything not known (a later version's mode, a damaged value) is the strictest.
    return AiPermissionMode.values.where((m) => m.name == kept).firstOrNull ?? AiPermissionMode.askAll;
  }

  Future<void> set(AiPermissionMode mode) async {
    state = mode;
    final prefs = ref.read(sharedPreferencesProvider);
    if (mode == AiPermissionMode.askAll) {
      await prefs.remove(kAiPermissionModeKey);
    } else {
      await prefs.setString(kAiPermissionModeKey, mode.name);
    }
  }
}
