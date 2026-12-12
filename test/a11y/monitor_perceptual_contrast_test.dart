import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/theme/zest_tokens.dart';

/// Contrast of the Server monitor's small values and the app's secondary labels, measured two ways:
/// the WCAG 2.x ratio (the one the other contrast tests use) and APCA's Lc, a measure of how
/// light and dark are seen (the same ratio over- and under-rates thin small text on dark grounds).
///
/// APCA-W3 0.98G-4g, Myndex (https://github.com/Myndex/SAPC-APCA, apca-w3 `APCAcontrast`),
/// implemented below in full for opaque colours: sRGB with the 2.4 exponent and the 0.2126729,
/// 0.7151522, 0.0721750 coefficients, a soft clamp of near-black, then
/// the power curves for dark-on-light and light-on-dark text. The result is the signed Lc
/// (positive dark text on light, negative light text on dark); the thresholds here use its size.
double apcaLc(Color text, Color background) {
  const blkThrs = 0.022, blkClmp = 1.414, deltaYmin = 0.0005, loClip = 0.1;
  const normBG = 0.56, normTXT = 0.57, revTXT = 0.62, revBG = 0.65;
  const scaleBoW = 1.14, scaleWoB = 1.14, loBoWoffset = 0.027, loWoBoffset = 0.027;

  double y(Color c) {
    double ch(double v) => math.pow(v, 2.4).toDouble();
    final yy = ch(c.r) * 0.2126729 + ch(c.g) * 0.7151522 + ch(c.b) * 0.0721750;
    return yy >= blkThrs ? yy : yy + math.pow(blkThrs - yy, blkClmp).toDouble();
  }

  final yt = y(text), yb = y(background);
  if ((yb - yt).abs() < deltaYmin) return 0;
  double out;
  if (yb > yt) {
    final s = (math.pow(yb, normBG) - math.pow(yt, normTXT)) * scaleBoW;
    out = s < loClip ? 0 : s - loBoWoffset;
  } else {
    final s = (math.pow(yb, revBG) - math.pow(yt, revTXT)) * scaleWoB;
    out = s > -loClip ? 0 : s + loWoBoffset;
  }
  return out * 100;
}

/// One text colour on one ground, as the monitor or the app paints it.
class _Pair {
  const _Pair(this.name, this.ink, this.ground, {this.apcaMin = 60});
  final String name;
  final Color Function() ink;
  final Color Function() ground;

  /// 60 for the small values themselves (10 to 12 px), 45 for secondary labels.
  final double apcaMin;
}

const _themes = ['default_dark', 'graphite', 'default_light'];
const _wcagMin = 4.5;

// What the Server monitor draws small: its labels and values (server_monitor_screen.dart, 10 to 11.5 px),
// on the screen, its cards and their raised parts.
final _monitor = <_Pair>[
  for (final g in <(String, Color Function())>[
    ('background', () => AppColors.background),
    ('surface', () => AppColors.surface),
    ('surfaceContainerHigh', () => AppColors.surfaceContainerHigh),
  ]) ...[
    _Pair('monitor label textSecondary on ${g.$1}', () => AppColors.textSecondary, g.$2),
    _Pair('monitor dim value onSurfaceDim on ${g.$1}', () => AppColors.onSurfaceDim, g.$2),
    _Pair('monitor value success on ${g.$1}', () => AppColors.success, g.$2),
    _Pair('monitor value warning on ${g.$1}', () => AppColors.warning, g.$2),
    _Pair('monitor value error on ${g.$1}', () => AppColors.error, g.$2),
    _Pair('monitor link accentInk on ${g.$1}', () => AppColors.accentInk, g.$2),
  ],
];

// The app's secondary label colours on the grounds the screens put them on.
final _secondary = <_Pair>[
  for (final g in <(String, Color Function())>[
    ('surfaceBase', () => ZestTokens.surfaceBase),
    ('surfaceRaised', () => ZestTokens.surfaceRaised),
    ('surfaceElevated', () => ZestTokens.surfaceElevated),
    ('surfaceChip', () => ZestTokens.surfaceChip),
  ]) ...[
    _Pair('secondary textSecondary on ${g.$1}', () => ZestTokens.textSecondary, g.$2, apcaMin: 45),
    _Pair('secondary textTertiary on ${g.$1}', () => ZestTokens.textTertiary, g.$2, apcaMin: 45),
    _Pair('secondary textMuted on ${g.$1}', () => ZestTokens.textMuted, g.$2, apcaMin: 45),
    _Pair('secondary textFaint on ${g.$1}', () => ZestTokens.textFaint, g.$2, apcaMin: 45),
  ],
  for (final g in <(String, Color Function())>[
    ('v3Background', () => AppColors.v3Background),
    ('v3Surface', () => AppColors.v3Surface),
    ('v3Elevated', () => AppColors.v3Elevated),
  ]) ...[
    _Pair('secondary v3TextSecondary on ${g.$1}', () => AppColors.v3TextSecondary, g.$2, apcaMin: 45),
    _Pair('secondary v3TextTertiary on ${g.$1}', () => AppColors.v3TextTertiary, g.$2, apcaMin: 45),
  ],
];

/// KNOWN LOW CONTRAST. Pairs that are under the thresholds today (WCAG 4.5:1, APCA Lc 60 for small
/// values, 45 for secondary labels), kept so the test passes and a pair cannot get worse than its
/// recorded value. The tokens are for the project to change; when a pair is raised, its line is removed
/// here (a pair listed that no longer fails is itself reported). 'theme|name': (WCAG, Lc as measured).
const Map<String, (double, double)> _knownLowContrast = {
  'default_dark|monitor label textSecondary on background': (8.14, 54.0),
  'default_dark|monitor dim value onSurfaceDim on background': (6.11, 41.9),
  'default_dark|monitor value success on background': (5.99, 41.4),
  'default_dark|monitor value error on background': (6.94, 47.6),
  'default_dark|monitor link accentInk on background': (7.59, 51.6),
  'default_dark|monitor label textSecondary on surface': (7.43, 53.2),
  'default_dark|monitor dim value onSurfaceDim on surface': (5.58, 41.1),
  'default_dark|monitor value success on surface': (5.47, 40.6),
  'default_dark|monitor value error on surface': (6.34, 46.8),
  'default_dark|monitor link accentInk on surface': (6.92, 50.8),
  'default_dark|monitor label textSecondary on surfaceContainerHigh': (6.75, 52.1),
  'default_dark|monitor dim value onSurfaceDim on surfaceContainerHigh': (5.07, 40.0),
  'default_dark|monitor value success on surfaceContainerHigh': (4.97, 39.5),
  'default_dark|monitor value error on surfaceContainerHigh': (5.76, 45.7),
  'default_dark|monitor link accentInk on surfaceContainerHigh': (6.30, 49.7),
  'default_dark|secondary textTertiary on surfaceBase': (6.00, 41.8),
  'default_dark|secondary textMuted on surfaceBase': (5.85, 40.8),
  'default_dark|secondary textTertiary on surfaceRaised': (5.07, 40.0),
  'default_dark|secondary textMuted on surfaceRaised': (4.94, 39.0),
  'default_dark|secondary textTertiary on surfaceElevated': (5.58, 41.1),
  'default_dark|secondary textMuted on surfaceElevated': (5.44, 40.1),
  'default_dark|secondary textTertiary on surfaceChip': (4.84, 39.4),
  'default_dark|secondary textMuted on surfaceChip': (4.71, 38.4),
  'default_dark|secondary v3TextTertiary on v3Background': (5.80, 39.9),
  'default_dark|secondary v3TextTertiary on v3Surface': (5.29, 39.1),
  'default_dark|secondary v3TextTertiary on v3Elevated': (4.81, 38.0),
  'graphite|monitor label textSecondary on background': (8.65, 56.5),
  'graphite|monitor dim value onSurfaceDim on background': (6.52, 44.3),
  'graphite|monitor value success on background': (7.26, 49.0),
  'graphite|monitor value error on background': (6.96, 47.5),
  'graphite|monitor link accentInk on background': (7.63, 51.6),
  'graphite|monitor label textSecondary on surface': (7.64, 55.4),
  'graphite|monitor dim value onSurfaceDim on surface': (5.76, 43.1),
  'graphite|monitor value success on surface': (6.41, 47.8),
  'graphite|monitor value error on surface': (6.15, 46.4),
  'graphite|monitor link accentInk on surface': (6.74, 50.5),
  'graphite|monitor label textSecondary on surfaceContainerHigh': (7.01, 54.4),
  'graphite|monitor dim value onSurfaceDim on surfaceContainerHigh': (5.28, 42.1),
  'graphite|monitor value success on surfaceContainerHigh': (5.88, 46.8),
  'graphite|monitor value error on surfaceContainerHigh': (5.64, 45.3),
  'graphite|monitor link accentInk on surfaceContainerHigh': (6.18, 49.5),
  'graphite|secondary textTertiary on surfaceBase': (6.19, 43.9),
  'graphite|secondary textMuted on surfaceBase': (6.04, 42.9),
  'graphite|secondary textTertiary on surfaceRaised': (5.28, 42.1),
  'graphite|secondary textMuted on surfaceRaised': (5.16, 41.1),
  'graphite|secondary textTertiary on surfaceElevated': (5.76, 43.1),
  'graphite|secondary textMuted on surfaceElevated': (5.62, 42.2),
  'graphite|secondary textTertiary on surfaceChip': (4.91, 41.1),
  'graphite|secondary textMuted on surfaceChip': (4.79, 40.2),
  'graphite|secondary v3TextTertiary on v3Background': (6.28, 42.8),
  'graphite|secondary v3TextTertiary on v3Surface': (5.55, 41.7),
  'graphite|secondary v3TextTertiary on v3Elevated': (5.09, 40.6),
};

void main() {
  tearDown(() => AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme));

  test('APCA helper matches published reference values', () {
    // Myndex's published examples: black on white Lc 106.0, white on black Lc -107.9.
    expect(apcaLc(const Color(0xFF000000), const Color(0xFFFFFFFF)), closeTo(106.0, 0.2));
    expect(apcaLc(const Color(0xFFFFFFFF), const Color(0xFF000000)), closeTo(-107.9, 0.2));
    // #888 on white is about Lc 63.1 (the reference calculator's value).
    expect(apcaLc(const Color(0xFF888888), const Color(0xFFFFFFFF)), closeTo(63.1, 0.3));
  });

  for (final id in _themes) {
    test('small monitor values and secondary labels in $id: WCAG 4.5:1 and APCA Lc, or recorded as known low', () {
      AppColors.applyTheme(BuiltInThemes.getById(id).colorScheme);
      final report = StringBuffer('--- $id ---\n');
      final problems = <String>[];
      final seenLow = <String>{};
      for (final p in [..._monitor, ..._secondary]) {
        final ink = p.ink(), ground = p.ground();
        final wcag = ZestColors.contrast(ink, ground);
        final lc = apcaLc(ink, ground).abs();
        final low = wcag < _wcagMin || lc < p.apcaMin;
        report.writeln('${low ? 'LOW ' : 'ok  '}${p.name}: WCAG ${wcag.toStringAsFixed(2)}, Lc ${lc.toStringAsFixed(1)}');
        final key = '$id|${p.name}';
        final known = _knownLowContrast[key];
        if (low) {
          seenLow.add(key);
          if (known == null) {
            problems.add('$key is under the thresholds and not recorded: '
                '(${wcag.toStringAsFixed(2)}, ${lc.toStringAsFixed(1)})');
          } else if (wcag < known.$1 - 0.05 || lc < known.$2 - 0.5) {
            problems.add('$key got worse: recorded $known, now (${wcag.toStringAsFixed(2)}, ${lc.toStringAsFixed(1)})');
          }
        }
      }
      for (final k in _knownLowContrast.keys.where((k) => k.startsWith('$id|') && !seenLow.contains(k))) {
        problems.add('$k is recorded as low but passes now: remove it from the list');
      }
      // ignore: avoid_print
      print(report);
      expect(problems, isEmpty, reason: problems.join('\n'));
    });
  }
}
