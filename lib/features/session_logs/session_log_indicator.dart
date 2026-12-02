import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/features/orchards/sessionlogs/team_session_logs.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/session_log_service.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

// A session's own log (5.0): said for as long as the session writes one, and
// while it is paused, beside the session's name on a computer and as a strip
// under the toolbar on a phone. A tap pauses or resumes it, as the session
// menu (a computer) and the terminal menu (a phone) do. A team's log of the
// session is not this one: it has its own chip, and goes on whatever is
// done here.

/// [sessionId]'s own log now: writing, paused, or none.
SessionLogStatus? sessionLogStatusOf(String sessionId) => SessionLogService.status.value[sessionId];

/// Pauses [sessionId]'s own log where it writes, resumes it where it is
/// paused, and says which; that a team's log of it goes on, where one does.
void toggleSessionLogPause(BuildContext context, String sessionId) {
  final l10n = AppLocalizations.of(context)!;
  final String said;
  if (SessionLogService.isPaused(sessionId)) {
    if (!SessionLogService.resume(sessionId)) return;
    said = l10n.sessionLogResumedNotice;
  } else {
    if (!SessionLogService.pause(sessionId)) return;
    said = l10n.sessionLogPausedNotice;
  }
  final team = TeamSessionLogs.isLogged(sessionId);
  showTopSnackBar(context, team ? '$said ${l10n.sessionLogTeamGoesOn}' : said, isInfo: true);
}

/// The menu's words for [sessionId]'s log, or null where it writes none.
String? sessionLogMenuLabel(AppLocalizations l10n, String sessionId) => switch (sessionLogStatusOf(sessionId)) {
      SessionLogStatus.writing => l10n.sessionLogPause,
      SessionLogStatus.paused => l10n.sessionLogResume,
      null => null,
    };

/// The session header's chip (a computer).
class SessionLogChip extends StatelessWidget {
  const SessionLogChip({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ValueListenableBuilder<Map<String, SessionLogStatus>>(
      valueListenable: SessionLogService.status,
      builder: (context, all, _) {
        final status = all[sessionId];
        if (status == null) return const SizedBox.shrink();
        final paused = status == SessionLogStatus.paused;
        final color = paused ? ZestColors.textSecondary : ZestColors.statusInfo;
        return Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Tooltip(
            message: paused ? l10n.sessionLogPausedTooltip : l10n.sessionLogWritingTooltip,
            child: InkWell(
              key: ValueKey('session-log-chip-$sessionId'),
              borderRadius: BorderRadius.circular(999),
              onTap: () => toggleSessionLogPause(context, sessionId),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: color.withValues(alpha: 0.4)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(paused ? LucideIcons.pause : LucideIcons.fileText, size: 12, color: color),
                    const SizedBox(width: 4),
                    Text(
                      paused ? l10n.sessionLogChipPaused : l10n.sessionLogChip,
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The strip under a phone session's toolbar while its log is paused, with
/// Resume. A log being written takes no room of the terminal: it is paused
/// from the terminal's menu.
class SessionLogStrip extends StatelessWidget {
  const SessionLogStrip({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ValueListenableBuilder<Map<String, SessionLogStatus>>(
      valueListenable: SessionLogService.status,
      builder: (context, all, _) {
        final status = all[sessionId];
        if (status != SessionLogStatus.paused) return const SizedBox.shrink();
        final color = ZestColors.textSecondary;
        return Container(
          key: ValueKey('session-log-strip-$sessionId'),
          width: double.infinity,
          padding: const EdgeInsets.only(left: 12, right: 4),
          color: color.withValues(alpha: 0.1),
          child: Row(
            children: [
              Icon(LucideIcons.pause, size: 13, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.sessionLogPausedTooltip,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, height: 1.35, color: color),
                ),
              ),
              TextButton(
                key: ValueKey('session-log-strip-toggle-$sessionId'),
                onPressed: () => toggleSessionLogPause(context, sessionId),
                child: Text(l10n.sessionLogResumeShort),
              ),
            ],
          ),
        );
      },
    );
  }
}
