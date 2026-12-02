import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';

// The ZestSSH Host's own screen server in attended mode (the Host's version B): once the app signed in
// with the one-time secret, the server asks the person at the screen and sends nothing until they say
// Yes or No (or the time they have is over). Meanwhile the screen's connecting view says so, and how long
// they have, so that a long wait reads as the person's and not as a connection that hangs.

/// The screens waiting for the person at their computer to answer, by saved host id: how many seconds
/// that person has.
class ZestHostWaiting extends StateNotifier<Map<String, int>> {
  ZestHostWaiting() : super(const {});

  /// [connectionId]'s screen is waiting for the person at its computer, who has [seconds] to answer.
  void waiting(String connectionId, int seconds) => state = {...state, connectionId: seconds};

  /// [connectionId]'s screen waits no more (a picture came, it was refused, it ended).
  void done(String connectionId) {
    if (!state.containsKey(connectionId)) return;
    state = {...state}..remove(connectionId);
  }
}

final zestHostWaitingProvider = StateNotifierProvider<ZestHostWaiting, Map<String, int>>((ref) => ZestHostWaiting());

/// What a connecting screen's view says while the Host's server asks the person at the computer; nothing
/// otherwise.
class ZestHostWaitingNote extends ConsumerWidget {
  const ZestHostWaitingNote({super.key, required this.connectionId});

  /// The saved host of the session being connected; null shows nothing.
  final String? connectionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = connectionId;
    final seconds = id == null ? null : ref.watch(zestHostWaitingProvider.select((m) => m[id]));
    if (seconds == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    return Container(
      key: const ValueKey('zest-host-waiting'),
      constraints: const BoxConstraints(maxWidth: 440),
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ZestTokens.surfaceRaised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ZestTokens.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: ZestTokens.statusWarning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: ZestTokens.statusWarning.withValues(alpha: 0.3)),
            ),
            child: Icon(LucideIcons.userCheck, size: 16, color: ZestTokens.statusWarning),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.zestHostWaiting,
                      style: TextStyle(
                          fontSize: 14, height: 1.35, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
                  const SizedBox(height: 4),
                  Text(l10n.zestHostWaitingHint(seconds),
                      style: TextStyle(fontSize: 12.5, height: 1.45, color: ZestTokens.textTertiary)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
