import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart' show AppDatabase;
import 'package:zestssh/features/monitoring/monitor_evaluation.dart' show MonitorBucket;
import 'package:zestssh/features/monitoring/monitor_host_alerts.dart';
import 'package:zestssh/features/monitoring/monitor_state_ui.dart' show MonitorBucketUi;
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/services/server_stats_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/monitoring/server_monitor_screen.dart';
import 'package:zestssh/ui/widgets/zest_status.dart' show ZestStatusPill;
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../helpers/monitor_table_fixture.dart';
import '../visual/shots_util.dart' show loadShotFonts;

/// A fleet whose hypervisor-b is read through Prometheus, the others over SSH.
class _MixedFleet extends MonitorFleet {
  @override
  Map<String, ServerStats> get stats {
    final all = super.stats;
    final hvb = all['hvb']!;
    return {
      ...all,
      'hvb': ServerStats(
        cpuPercent: hvb.cpuPercent,
        ramUsedMB: hvb.ramUsedMB,
        ramTotalMB: hvb.ramTotalMB,
        diskPercent: hvb.diskPercent,
        loadAverage: hvb.loadAverage,
        collectedAt: hvb.collectedAt,
        source: MetricSource.prometheus,
      ),
    };
  }
}

/// hypervisor-a's memory in use is mostly a ZFS cache, which its alert menu
/// counts as free, and web-01 answers in 120 ms, within its limit of 150.
class _LimitsFleet extends MonitorFleet {
  @override
  Map<String, ServerStats> get stats => {
        ...super.stats,
        'hva': ServerStats(
            cpuPercent: 91, ramUsedMB: 14240, ramTotalMB: 16000, zfsArcFreeableMB: 6240, diskPercent: 96, collectedAt: now),
        'web1': ServerStats(cpuPercent: 75, ramUsedMB: 11520, ramTotalMB: 16000, diskPercent: 38, pingMs: 120, collectedAt: now),
        'web2': ServerStats(cpuPercent: 5, ramUsedMB: 3200, ramTotalMB: 16000, diskPercent: 38, pingMs: 420, collectedAt: now),
      };

  @override
  List<Override> overrides(AppDatabase db, SharedPreferences prefs, {bool pro = true}) => [
        ...super.overrides(db, prefs, pro: pro),
        connectionHealthProvider.overrideWith((ref) => _Health({
              for (final (id, ms) in [('web1', 120), ('web2', 420)])
                id: HealthCheckResult(status: ConnectionHealth.online, latencyMs: ms, checkedAt: now),
            })),
      ];
}

class _Health extends ConnectionHealthNotifier {
  _Health(Map<String, HealthCheckResult> initial) {
    state = initial;
  }
}

/// The phone's Server monitor cards read at 13 at the least, and say "via
/// SSH" only where the hosts' sources differ (a 4.0 review found
/// CPU, RAM and Disk read at 11, RAM's megabytes at 9, and every card
/// said "via SSH").
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  /// Runs [body] drawn as a phone's ([touch]) or a computer's.
  void drawn(String name, Future<void> Function(WidgetTester tester) body, {bool touch = true}) {
    testWidgets(name, (tester) async {
      debugTouchLayout = touch;
      debugDefaultTargetPlatformOverride = touch ? TargetPlatform.android : TargetPlatform.windows;
      try {
        await body(tester);
      } finally {
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  Future<void> pumpMonitor(WidgetTester tester, MonitorFleet fleet,
      {Size size = const Size(390, 4200), Map<String, HostAlertPrefs> alerts = const {}}) async {
    final theme = BuiltInThemes.getById('graphite');
    AppColors.applyTheme(theme.colorScheme);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = (await tester.runAsync(fleet.database))!;
    final prefs = (await tester.runAsync(fleet.preferences))!;
    addTearDown(() => tester.runAsync(db.close));
    await tester.pumpWidget(fleet.app(fleet.overrides(db, prefs), const ServerMonitorScreen(), theme: theme.toThemeData()));
    if (alerts.isNotEmpty) {
      final container = ProviderScope.containerOf(tester.element(find.byType(ServerMonitorScreen)));
      final notifier = container.read(hostAlertPrefsProvider.notifier);
      for (final id in alerts.keys) {
        notifier.setCountArcAsFree(id, alerts[id]!.countArcAsFree);
      }
    }
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // On a phone the hosts that need nothing are folded to a few.
    final more = find.byKey(const ValueKey('monitor-show-more'));
    if (more.evaluate().isNotEmpty) {
      await tester.tap(more);
      await tester.pump();
    }
  }

  Future<void> unpump(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  Finder cardOf(String host) => find.ancestor(of: find.text(host), matching: find.byType(Card)).first;

  drawn('on a phone a card reads at 13 at the least, its readings whole, RAM in GB', (tester) async {
    // The real fonts: whether a reading fits is a matter of their widths.
    await tester.runAsync(loadShotFonts);
    await pumpMonitor(tester, MonitorFleet());
    final card = cardOf('hypervisor-b');
    // Every line of the card at 13 or more but its address, which is
    // monospace and keeps 12 (at 13 a status pill cut its port off).
    final paragraphs = tester.renderObjectList<RenderParagraph>(find.descendant(of: card, matching: find.byType(RichText)));
    expect(paragraphs, isNotEmpty);
    for (final p in paragraphs) {
      final text = p.text.toPlainText();
      if (text == '192.168.20.12:22' || text.trim().isEmpty) continue;
      final sizes = <double?>[];
      p.text.visitChildren((span) {
        // (An icon is drawn as text too, in its icon font: not words.)
        final iconFont = span.style?.fontFamily?.toLowerCase().contains('lucide') ?? false;
        if (span is TextSpan && span.text != null && !iconFont) sizes.add(span.style?.fontSize);
        return true;
      });
      for (final size in sizes) {
        expect(size, greaterThanOrEqualTo(13), reason: '"$text"');
      }
    }
    // CPU, RAM and Disk whole (a Spacer beside the value took half its room
    // and cut "89%" short), each at 13.
    for (final (label, value) in [('CPU', '24%'), ('RAM', '71%'), ('Disk', '47%')]) {
      final finder = find.descendant(of: card, matching: find.byKey(ValueKey('monitor-gauge-value-$label')));
      expect(tester.widget<Text>(finder).data, value);
      expect(tester.widget<Text>(finder).style?.fontSize, 13);
      expect(tester.renderObject<RenderParagraph>(find.descendant(of: finder, matching: find.byType(RichText))).didExceedMaxLines,
          isFalse,
          reason: label);
    }
    final hva = find.descendant(of: cardOf('hypervisor-a'), matching: find.byKey(const ValueKey('monitor-gauge-value-RAM')));
    expect(tester.renderObject<RenderParagraph>(find.descendant(of: hva, matching: find.byType(RichText))).didExceedMaxLines,
        isFalse,
        reason: '89% whole');
    // RAM in use in GB, which fits a third of a card at 13.
    expect(find.descendant(of: card, matching: find.text('11.1 / 15.6 GB')), findsOneWidget);
    expect(find.textContaining('MB'), findsNothing);
    await unpump(tester);
  });

  drawn("a card's figures take the colour and the memory of the host's own limits and alert menu", (tester) async {
    await pumpMonitor(tester, _LimitsFleet(),
        alerts: const {'hva': HostAlertPrefs(countArcAsFree: true)});
    (String?, Color?) figure(String host, String label) {
      final text = tester.widget<Text>(
          find.descendant(of: cardOf(host), matching: find.byKey(ValueKey('monitor-gauge-value-$label'))));
      return (text.data, text.style?.color);
    }

    // The limits: CPU 90 and 95, RAM and Disk 85 and 95.
    expect(figure('hypervisor-a', 'CPU'), ('91%', AppColors.warning));
    expect(figure('hypervisor-a', 'Disk'), ('96%', AppColors.error));
    expect(figure('web-01', 'CPU'), ('75%', AppColors.success));
    expect(figure('web-01', 'RAM'), ('72%', AppColors.success));
    // 14240 MB in use, 6240 of it the cache: 8000 of 16000.
    expect(figure('hypervisor-a', 'RAM'), ('50%', AppColors.success));
    expect(find.descendant(of: cardOf('hypervisor-a'), matching: find.text('7.8 / 15.6 GB')), findsOneWidget);
    // Latency 150 and 400.
    Color? latency(String id) => tester.widget<Text>(find.byKey(ValueKey('monitor-latency-text-$id'))).style?.color;
    expect(latency('web1'), AppColors.textSecondary);
    expect(latency('web2'), AppColors.error);
    await unpump(tester);
  });

  drawn('the most alarming first goes by the limits set, not by fixed ones', (tester) async {
    await pumpMonitor(tester, _LimitsFleet(), size: const Size(1440, 4200));
    double top(String host) => tester.getTopLeft(find.text(host)).dy;
    // hypervisor-a and web-02 are critical; web-01's 75% is within its limits,
    // so it comes after db-primary by name.
    expect(top('hypervisor-a'), lessThan(top('web-02')));
    expect(top('web-02'), lessThan(top('db-primary')));
    expect(top('db-primary'), lessThan(top('hypervisor-b')));
    expect(top('hypervisor-b'), lessThan(top('log-store')));
    expect(top('log-store'), lessThan(top('web-01')));
    await unpump(tester);
  }, touch: false);

  drawn('on a phone no card says "via SSH" when every card would', (tester) async {
    await pumpMonitor(tester, MonitorFleet());
    expect(find.text('via SSH', skipOffstage: false), findsNothing);
    expect(
        find.byWidgetPredicate(
            (w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('monitor-source-text-'),
            skipOffstage: false),
        findsNothing);
    await unpump(tester);
  });

  drawn('on a phone, where the sources differ, each card says its own', (tester) async {
    await pumpMonitor(tester, _MixedFleet());
    expect(find.descendant(of: cardOf('hypervisor-b'), matching: find.byKey(const ValueKey('monitor-source-text-hvb'))),
        findsOneWidget);
    expect(find.text('via Prometheus'), findsOneWidget);
    expect(find.descendant(of: cardOf('hypervisor-a'), matching: find.text('via SSH')), findsOneWidget);
    await unpump(tester);
  });

  drawn("a computer's cards keep their sizes and say via SSH in their address line", (tester) async {
    await pumpMonitor(tester, MonitorFleet(), size: const Size(1440, 2400));
    expect(find.text('via SSH'), findsWidgets);
    final cpu = find.descendant(of: cardOf('hypervisor-b'), matching: find.byKey(const ValueKey('monitor-gauge-value-CPU')));
    expect(tester.widget<Text>(cpu).style?.fontSize, 11);
    expect(find.descendant(of: cardOf('hypervisor-b'), matching: find.text('11360 / 16000 MB')), findsOneWidget);
    await unpump(tester);
  }, touch: false);

  // 5.5.4 (the 5.5.3 review, item 11).
  drawn("a card's gauges start on one line, its stripe is its state's colour, where and when it was read are in "
      'its address line, and Disk says used of total', (tester) async {
    await pumpMonitor(tester, _RootFleet(), size: const Size(1440, 2400));
    final card = cardOf('hypervisor-a');
    // RAM has a caption under it; CPU and Disk do not: their labels still start level with its.
    double top(String label) =>
        tester.getTopLeft(find.descendant(of: card, matching: find.byKey(ValueKey('monitor-gauge-value-$label')))).dy;
    expect(top('RAM'), top('CPU'));
    expect(top('Disk'), top('CPU'));
    // The stripe: warning on hypervisor-a, healthy on web-01 (it was the host's own colour).
    Color stripe(String id) =>
        (tester.widget<Container>(find.byKey(ValueKey('monitor-stripe-$id'))).decoration! as BoxDecoration).color!;
    expect(stripe('hva'), MonitorBucket.warning.color);
    expect(stripe('web1'), MonitorBucket.healthy.color);
    // Where and when, in the address line; no chip row nor "Last collected" bar of their own.
    final line = find.byKey(const ValueKey('monitor-address-line-hva'));
    expect(find.descendant(of: line, matching: find.text('via SSH')), findsOneWidget);
    expect(find.descendant(of: line, matching: find.byKey(const ValueKey('monitor-collected-hva'))), findsOneWidget);
    expect(find.textContaining('Last collected'), findsNothing);
    // Disk: used of total of the root filesystem, no history bars.
    expect(find.descendant(of: card, matching: find.text('65 / 120 GB')), findsOneWidget);
    await unpump(tester);
  }, touch: false);

  drawn("on a phone a host's name starts its card, its state under it: a long name is whole", (tester) async {
    await tester.runAsync(loadShotFonts);
    await pumpMonitor(tester, _LongName());
    final name = find.text('hypervisor-a.example.com');
    final card = tester.getRect(cardOf('hypervisor-a.example.com'));
    expect(tester.renderObject<RenderParagraph>(find.descendant(of: name, matching: find.byType(RichText))).didExceedMaxLines, isFalse);
    expect(tester.getTopLeft(name).dx - card.left, lessThan(80), reason: 'only the stripe and the icon before it');
    final pill = find.descendant(of: cardOf('hypervisor-a.example.com'), matching: find.byType(ZestStatusPill));
    expect(tester.getTopLeft(pill).dy, greaterThan(tester.getBottomLeft(name).dy));
    await unpump(tester);
  });
}

/// The demo fleet with one host named in full.
class _LongName extends MonitorFleet {
  @override
  Future<AppDatabase> database() async {
    final db = await super.database();
    await db.customUpdate("UPDATE connections SET label = 'hypervisor-a.example.com' WHERE id = 'hva'", updates: {db.connections});
    return db;
  }
}

/// The demo fleet with hypervisor-a's root filesystem reported: 65 of 120 GB.
class _RootFleet extends MonitorFleet {
  @override
  Map<String, ServerStats> get stats {
    final all = super.stats;
    return {
      ...all,
      'hva': all['hva']!.copyWith(filesystems: const [
        FilesystemUsage(mount: '/boot', usedBytes: 1, totalBytes: 2, usedPercent: 50),
        FilesystemUsage(mount: '/', usedBytes: 69578470195, totalBytes: 128849018880, usedPercent: 54),
      ]),
    };
  }
}
