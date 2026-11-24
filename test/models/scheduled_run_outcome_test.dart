import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/scheduled_task.dart';
import 'package:zestssh/providers/automation_provider.dart' show AutomationBlocked;
import 'package:zestssh/ui/screens/automation/scheduled_tasks_screen.dart';

/// What a scheduled task's last run came to, as its row keeps it: whether it
/// ran, how long it took, and why it failed. Its first line is what earlier
/// versions wrote and read; what they wrote reads as it meant.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  setUpAll(() => initializeDateFormatting('en'));

  test('a run that went through: its time, nothing of what it printed', () {
    final kept = const ScheduledRunOutcome(ok: true, took: Duration(milliseconds: 41250), reason: 'all done').encode();
    expect(kept.startsWith('success'), isTrue, reason: 'what an earlier version reads');
    final back = ScheduledRunOutcome.parse(kept)!;
    expect(back.ok, isTrue);
    expect(back.took, const Duration(milliseconds: 41250));
    expect(back.reason, isNull, reason: 'a run that went through keeps no output (Automation history has it)');
  });

  test('a run that failed: why, its exit status, the app\'s own reason', () {
    final kept = ScheduledRunOutcome(
      ok: false,
      took: const Duration(seconds: 3),
      reason: 'Connection refused\nline two',
      exitCode: 255,
      refusal: AutomationBlocked.keyNotKnown.name,
    ).encode();
    expect(kept.split('\n').first, 'failed');
    final back = ScheduledRunOutcome.parse(kept)!;
    expect(back.ok, isFalse);
    expect(back.reason, 'Connection refused\nline two');
    expect(back.exitCode, 255);
    expect(back.refusal, 'keyNotKnown');
  });

  test('a long reason is cut, so a long output does not fill the row', () {
    final back = ScheduledRunOutcome.parse(ScheduledRunOutcome(ok: false, reason: 'x' * 5000).encode())!;
    expect(back.reason!.length, lessThanOrEqualTo(ScheduledRunOutcome.kMaxReason + 3));
  });

  test("earlier versions' text reads as it meant", () {
    expect(ScheduledRunOutcome.parse(null), isNull);
    expect(ScheduledRunOutcome.parse(''), isNull);
    expect(ScheduledRunOutcome.parse('success')!.ok, isTrue);
    expect(ScheduledRunOutcome.parse('failed')!.ok, isFalse);
    expect(ScheduledRunOutcome.parse('failed')!.reason, isNull);
    expect(ScheduledRunOutcome.parse('failure: Connection refused')!.reason, 'Connection refused');
    expect(ScheduledRunOutcome.parse('failed\nnot json')!.ok, isFalse);
  });

  test("what a row says of why: the app's own reason in the language, or the run's first line with its code", () {
    expect(scheduledRunReason(en, const ScheduledRunOutcome(ok: false, refusal: 'off', reason: 'Automation is disabled')),
        en.automationBlockedDisabled);
    expect(scheduledRunReason(en, const ScheduledRunOutcome(ok: false)), en.schedFailedNoReason);
    const coded = ScheduledRunOutcome(ok: false, reason: 'Connection failed\nmosh-server is not installed (ZS-1004)');
    expect(scheduledRunReasonLine(en, coded), en.schedReasonWithCode('Connection failed', 'ZS-1004'));
    const inLine = ScheduledRunOutcome(ok: false, reason: 'mosh-server is not installed (ZS-1004)');
    expect(scheduledRunReasonLine(en, inLine), 'mosh-server is not installed (ZS-1004)', reason: 'the code said once');
  });

  test('when, and how long', () {
    final now = DateTime(2026, 11, 23, 10);
    expect(scheduledRunWhen(en, DateTime(2026, 11, 23, 9, 30), now: now), '09:30');
    expect(scheduledRunWhen(en, DateTime(2026, 11, 24, 3), now: now), en.schedWhenTomorrow('03:00'));
    expect(scheduledRunWhen(en, DateTime(2026, 11, 22, 3), now: now), en.schedWhenYesterday('03:00'));
    expect(scheduledRunWhen(en, DateTime(2026, 11, 20, 4), now: now), 'Fri 04:00');
    expect(scheduledRunWhen(en, DateTime(2026, 12, 1, 5), now: now), 'Tue, Dec 1 05:00');
    expect(scheduledRunTook(en, const Duration(milliseconds: 300)), en.schedTookUnderSecond);
    expect(scheduledRunTook(en, const Duration(seconds: 41)), en.schedTookSeconds(41));
    expect(scheduledRunTook(en, const Duration(seconds: 125)), en.schedTookMinutes(2, 5));
  });
}
