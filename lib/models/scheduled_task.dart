import 'dart:convert';

import 'package:intl/intl.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

/// Schedule types for recurring tasks.
enum ScheduleType {
  /// Run every N minutes.
  interval('interval', 'Every N Minutes'),

  /// Run once daily at a specific time.
  daily('daily', 'Daily'),

  /// Run once weekly on a specific day at a specific time.
  weekly('weekly', 'Weekly');

  const ScheduleType(this.key, this.englishName);

  final String key;

  /// Its name in English, for the log: screens show it in the
  /// person's language (lib/l10n/list_names.dart; it was shown as it is,
  /// in English, whatever the language).
  final String englishName;

  static ScheduleType fromKey(String key) {
    return ScheduleType.values.firstWhere(
      (e) => e.key == key,
      orElse: () => ScheduleType.interval,
    );
  }
}

/// Action types for scheduled tasks.
enum ScheduledTaskAction {
  /// Execute a raw shell command.
  execute('execute', 'Execute Command'),

  /// Run a saved snippet.
  snippet('snippet', 'Run Snippet'),

  /// Run a saved workflow.
  workflow('workflow', 'Run Workflow');

  const ScheduledTaskAction(this.key, this.englishName);

  final String key;

  /// Its name in English, for the log: screens show it in the
  /// person's language (lib/l10n/list_names.dart; it was shown as it is,
  /// in English, whatever the language).
  final String englishName;

  static ScheduledTaskAction fromKey(String key) {
    return ScheduledTaskAction.values.firstWhere(
      (e) => e.key == key,
      orElse: () => ScheduledTaskAction.execute,
    );
  }
}

/// What a scheduled task's last run came to, as its row keeps it (the
/// `lastResult` column): whether it ran, how long it took, and for a run that
/// failed, why. Kept as one text so that no new column is needed: its first
/// line is `success` or `failed` (what versions before this one wrote and
/// read, by its start), and the rest, where there is any, a JSON object.
class ScheduledRunOutcome {
  const ScheduledRunOutcome({
    required this.ok,
    this.took,
    this.reason,
    this.exitCode,
    this.refusal,
  });

  /// Whether the run went through.
  final bool ok;

  /// How long the run took, from its start to its end.
  final Duration? took;

  /// What the run said when it failed, as the automation path reported it
  /// (an error from the host or from the app, or what the command printed).
  final String? reason;

  /// The exit status the run reported, where it was not 0.
  final int? exitCode;

  /// The name of the app's own reason for not running it, where it was
  /// refused before it started (an [Enum] name of the automation path's,
  /// such as `keyNotKnown`), so that the reason can be said in the person's
  /// language.
  final String? refusal;

  /// The longest [reason] kept: the start of a long output says what failed.
  static const int kMaxReason = 2000;

  /// [kept] read back: null for a task that never ran. Text from before this
  /// format (`success`, `failed`, `failure: why`) reads as it meant.
  static ScheduledRunOutcome? parse(String? kept) {
    if (kept == null || kept.trim().isEmpty) return null;
    final text = kept.trim();
    final ok = text.startsWith('success');
    final newline = text.indexOf('\n');
    if (newline < 0) {
      // An older row: "failure: Connection refused".
      final colon = text.indexOf(':');
      final why = ok || colon < 0 ? null : text.substring(colon + 1).trim();
      return ScheduledRunOutcome(ok: ok, reason: why == null || why.isEmpty ? null : why);
    }
    try {
      final map = jsonDecode(text.substring(newline + 1)) as Map<String, dynamic>;
      final ms = map['ms'];
      final reason = map['reason'];
      final exit = map['exit'];
      final refusal = map['refusal'];
      return ScheduledRunOutcome(
        ok: ok,
        took: ms is int ? Duration(milliseconds: ms) : null,
        reason: reason is String && reason.trim().isNotEmpty ? reason : null,
        exitCode: exit is int ? exit : null,
        refusal: refusal is String ? refusal : null,
      );
    } catch (_) {
      // Not what this version writes: whether it ran is still known.
      return ScheduledRunOutcome(ok: ok);
    }
  }

  /// The text kept for this outcome.
  String encode() {
    final why = reason?.trim();
    final map = <String, Object>{
      if (took != null) 'ms': took!.inMilliseconds,
      if (!ok && why != null && why.isNotEmpty)
        'reason': why.length > kMaxReason ? '${why.substring(0, kMaxReason)}...' : why,
      if (!ok && exitCode != null && exitCode != 0) 'exit': exitCode!,
      if (!ok && refusal != null) 'refusal': refusal!,
    };
    final head = ok ? 'success' : 'failed';
    return map.isEmpty ? head : '$head\n${jsonEncode(map)}';
  }
}

/// Common interval presets in minutes.
class ScheduleIntervals {
  static const List<int> presets = [15, 30, 60, 120, 360, 720, 1440];

  /// [minutes] as a schedule says it, in the person's language ("Every 30
  /// min", "Every hour", "Every 6 hours", "Every day"). It was English
  /// whatever the language.
  static String displayLabel(AppLocalizations l10n, int minutes) {
    if (minutes < 60 || minutes % 60 != 0) return l10n.schedTaskEveryMinutes(minutes);
    if (minutes < 1440 || minutes % 1440 != 0) return l10n.schedTaskEveryHours(minutes ~/ 60);
    return l10n.schedTaskEveryDays(minutes ~/ 1440);
  }
}

/// Days of the week for weekly schedules, 1 (Monday) to 7 (Sunday), as
/// DateTime.weekday numbers them.
class WeekDay {
  static const List<int> days = [1, 2, 3, 4, 5, 6, 7];

  /// The date of a [day] (1 January 2024 was a Monday), to name it by.
  static DateTime _a(int day) => DateTime(2024, 1, day.clamp(1, 7));

  /// [day]'s name in the person's language ("Monday", "lundi"); it was
  /// English whatever the language.
  static String name(AppLocalizations l10n, int day) => DateFormat.EEEE(l10n.localeName).format(_a(day));

  /// [day]'s short name in the person's language ("Mon", "lun.").
  static String shortName(AppLocalizations l10n, int day) => DateFormat.E(l10n.localeName).format(_a(day));
}
