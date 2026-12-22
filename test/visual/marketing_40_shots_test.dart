import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/screens/desktop/screen_pane.dart';
import 'package:zestssh/features/screens/hints/screen_hint.dart' show kScreenHintsSeenKey;
import 'package:zestssh/features/screens/menu/screen_session_panel.dart' show screenPanelFoldedProvider;
import 'package:zestssh/features/screens/model/screen_action.dart' show ScreenActionGroup;
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/phone/phone_screen_view.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/profile_avatar_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/theme_providers.dart';
import 'package:zestssh/providers/theme_sync_provider.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/services/local_state_store.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/terminal_fonts.dart' show kNerdFontSymbolsFamily;
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/ui/screens/desktop/widgets/account_attention.dart' show accountSetupNeedsAttentionProvider;
import 'package:zestssh/ui/screens/terminal/terminal_screen.dart';

import '../features/screens/screen_clipboard_test.dart' show FakeClipboardIo;
import '../features/screens/view/screen_view_fixture.dart' show settleFrames;
import 'shots_util.dart';

/// Marketing pictures for ZestSSH 4.0, drawn from the real widgets with the
/// real fonts, dark (Graphite): an RDP host's screen with three displays on a
/// computer and a phone, and a Mosh host's terminal with a powerline prompt
/// and file icons. The screens run on the fake engine (zest_native's
/// FakeScreenNative) and show made-up desktops drawn here; every host,
/// address, person and file is made up:
///
///   flutter test --dart-define=ZEST_SHOTS=true --dart-define=ZEST_ORCHARDS=true test/visual/marketing_40_shots_test.dart
///
/// Pictures land in build/shots/marketing-4.0/. The website's
/// static/shots/desktop-rdp-* come from computer-rdp-three-displays.png and
/// phone-rdp-* from phone-display-picker.png, so the hosts are the website's
/// demo fleet on 192.168.10.x, and a picture holding any 10.x or 172.16/12
/// address is refused ([_assertDemoOnly]).
const _dir = 'marketing-4.0';

final _computer = TargetPlatformVariant.only(TargetPlatform.windows);

const _computerSize = Size(1440, 900);
const _phoneSize = Size(390, 844);

/// The one-time hints, as seen: no picture shows one.
const _hintsSeen = {
  kScreenHintsSeenKey: ['threeFingers', 'holdForRightClick', 'releaseKey'],
};

// ---------------------------------------------------------------------------
// The remote's three displays, laid out side by side as the engine tells them.

const _displays = [
  [0, 0, 2560, 1440],
  [2560, 0, 1920, 1080],
  [4480, 0, 1080, 1920],
];
const _desktopWidth = 5560;
const _desktopHeight = 1920;

/// The display shown on the phone: the tall one fills a phone held upright.
const _phoneDisplay = 2;

/// Which display a tile is a picture of (the main view's and the strip's
/// views' tiles alike).
final _sceneOf = Expando<int>('display');

ScreenTile _tileOf(int display, int width, int height) {
  final t = ScreenTile(0, 0, width, height, Uint8List(4));
  _sceneOf[t] = display;
  return t;
}

/// A tile decoder that paints the made-up display at the tile's size (widget
/// tests have no engine thread; see screen_view_fixture's syncDecode).
Future<ui.Image> _paintScene(ScreenTile t) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final size = Size(t.width.toDouble(), t.height.toDouble());
  switch (_sceneOf[t] ?? 0) {
    case 0:
      _paintMain(canvas, size);
    case 1:
      _paintDashboard(canvas, size);
    default:
      _paintEditor(canvas, size);
  }
  final picture = recorder.endRecording();
  final image = picture.toImageSync(t.width, t.height);
  picture.dispose();
  return image;
}

double _textWidth(InlineSpan span) {
  final p = TextPainter(text: span, textDirection: TextDirection.ltr)..layout();
  final w = p.width;
  p.dispose();
  return w;
}

void _text(Canvas c, InlineSpan span, Offset at) {
  final p = TextPainter(text: span, textDirection: TextDirection.ltr)..layout();
  p.paint(c, at);
  p.dispose();
}

TextSpan _sans(String s, double size, Color color, {FontWeight weight = FontWeight.w400}) =>
    TextSpan(text: s, style: TextStyle(fontFamily: 'GeistSans', fontSize: size, color: color, fontWeight: weight));

TextStyle _mono(double size, Color color) => TextStyle(fontFamily: 'JetBrainsMono', fontSize: size, color: color, height: 1.35);

void _glow(Canvas c, Offset at, double radius, Color color) =>
    c.drawCircle(at, radius, Paint()..shader = ui.Gradient.radial(at, radius, [color, color.withValues(alpha: 0)]));

void _wallpaper(Canvas c, Size size, List<Color> colors) => c.drawRect(
    Offset.zero & size,
    Paint()
      ..shader = ui.Gradient.linear(Offset.zero, Offset(size.width, size.height), colors, const [0, 0.55, 1]));

/// A window with its title bar: [paintBody] draws inside it.
void _window(Canvas c, Rect r, double s, String title,
    {required Color bar, required Color body, required Color ink, required void Function(Rect body) paintBody}) {
  final rr = RRect.fromRectAndRadius(r, Radius.circular(10 * s));
  c.drawRRect(
      rr.shift(Offset(0, 12 * s)),
      Paint()
        ..color = const Color(0x77000000)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 24 * s));
  c.save();
  c.clipRRect(rr);
  c.drawRect(r, Paint()..color = body);
  final barRect = Rect.fromLTWH(r.left, r.top, r.width, 38 * s);
  c.drawRect(barRect, Paint()..color = bar);
  final t = _sans(title, 13.5 * s, ink, weight: FontWeight.w500);
  _text(c, t, Offset(r.center.dx - _textWidth(t) / 2, r.top + 10 * s));
  for (var i = 0; i < 3; i++) {
    c.drawCircle(Offset(r.right - (18 + i * 24) * s, r.top + 19 * s), 6.5 * s,
        Paint()..color = i == 0 ? const Color(0xFFE5534B) : ink.withValues(alpha: 0.35));
  }
  paintBody(Rect.fromLTRB(r.left, barRect.bottom, r.right, r.bottom));
  c.restore();
}

/// Display 1, the primary: the top bar, a terminal, a file manager, the dock.
void _paintMain(Canvas c, Size size) {
  final s = size.width / 1600;
  _wallpaper(c, size, const [Color(0xFF141B33), Color(0xFF1D4459), Color(0xFF2A7366)]);
  _glow(c, Offset(size.width * 0.84, size.height * 0.82), 520 * s, const Color(0x66FF7A1A));
  _glow(c, Offset(size.width * 0.12, size.height * 0.18), 460 * s, const Color(0x557B5CFF));

  const white = Color(0xFFF2F2F2);
  c.drawRect(Rect.fromLTWH(0, 0, size.width, 30 * s), Paint()..color = const Color(0xD90B0F17));
  _text(c, _sans('Activities', 13 * s, white, weight: FontWeight.w500), Offset(16 * s, 7 * s));
  final clock = _sans('Mon 16 Nov   10:42', 13 * s, white, weight: FontWeight.w500);
  _text(c, clock, Offset(size.width / 2 - _textWidth(clock) / 2, 7 * s));
  for (var i = 0; i < 3; i++) {
    c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(size.width - (34 + i * 26) * s, 9 * s, 14 * s, 12 * s), Radius.circular(3 * s)),
        Paint()..color = white.withValues(alpha: 0.85));
  }

  _window(c, Rect.fromLTWH(110 * s, 90 * s, 800 * s, 470 * s), s, 'ci@build-runner: ~',
      bar: const Color(0xFF2A2D34), body: const Color(0xFF1B1D22), ink: const Color(0xFFE6E6E6), paintBody: (b) {
    const green = Color(0xFF7BD88F), blue = Color(0xFF6CB6FF), fg = Color(0xFFD7DAE0), dim = Color(0xFF8B919C);
    final st = _mono(15 * s, fg);
    TextSpan prompt(String cmd) => TextSpan(style: st, children: [
          TextSpan(text: 'ci@build-runner', style: st.copyWith(color: green)),
          const TextSpan(text: ':'),
          TextSpan(text: '~', style: st.copyWith(color: blue)),
          TextSpan(text: '\$ $cmd'),
        ]);
    final lines = <TextSpan>[
      prompt('uptime'),
      TextSpan(text: ' 10:42:07 up 12 days,  3:18,  1 user,  load average: 0.21, 0.18, 0.12', style: st),
      prompt('df -h /srv'),
      TextSpan(text: 'Filesystem      Size  Used Avail Use% Mounted on', style: st.copyWith(color: dim)),
      TextSpan(text: '/dev/nvme0n1p2  1.8T  402G  1.4T  23% /srv', style: st),
      prompt('ls ~/projects'),
      TextSpan(style: st, children: [
        TextSpan(text: 'shop-web  ', style: st.copyWith(color: blue)),
        TextSpan(text: 'shop-worker  ', style: st.copyWith(color: blue)),
        const TextSpan(text: 'notes.md  todo.txt'),
      ]),
      prompt(''),
    ];
    var y = b.top + 14 * s;
    for (final l in lines) {
      _text(c, l, Offset(b.left + 16 * s, y));
      y += 15 * s * 1.35 + 2 * s;
    }
    final last = _textWidth(lines.last);
    c.drawRect(Rect.fromLTWH(b.left + 16 * s + last, y - (15 * 1.35 + 2) * s + 2 * s, 9 * s, 18 * s),
        Paint()..color = fg);
  });

  _window(c, Rect.fromLTWH(760 * s, 300 * s, 720 * s, 470 * s), s, 'Projects',
      bar: const Color(0xFFE9E9EC), body: const Color(0xFFFAFAFB), ink: const Color(0xFF2B2E35), paintBody: (b) {
    const ink = Color(0xFF2B2E35);
    final side = Rect.fromLTWH(b.left, b.top, 170 * s, b.height);
    c.drawRect(side, Paint()..color = const Color(0xFFF0F0F3));
    final places = ['Home', 'Documents', 'Downloads', 'Pictures', 'Music', 'Trash'];
    for (var i = 0; i < places.length; i++) {
      if (i == 1) {
        c.drawRRect(
            RRect.fromRectAndRadius(Rect.fromLTWH(b.left + 8 * s, b.top + (14 + i * 34) * s, 154 * s, 28 * s), Radius.circular(6 * s)),
            Paint()..color = const Color(0x33FF7A1A));
      }
      _text(c, _sans(places[i], 13.5 * s, ink), Offset(b.left + 22 * s, b.top + (19 + i * 34) * s));
    }
    final items = [
      ('shop-web', const Color(0xFF5B9BD5), true),
      ('shop-worker', const Color(0xFF5B9BD5), true),
      ('backups', const Color(0xFF5B9BD5), true),
      ('releases', const Color(0xFF5B9BD5), true),
      ('notes.md', const Color(0xFF9AA0AA), false),
      ('load-test.ods', const Color(0xFF4FAE78), false),
      ('runbook.pdf', const Color(0xFFE5534B), false),
      ('logo.png', const Color(0xFFFF7A1A), false),
    ];
    for (var i = 0; i < items.length; i++) {
      final col = i % 4, row = i ~/ 4;
      final x = side.right + (28 + col * 128) * s, y = b.top + (26 + row * 150) * s;
      final (name, color, folder) = items[i];
      final icon = Rect.fromLTWH(x + 22 * s, y, 64 * s, folder ? 50 * s : 64 * s);
      if (folder) {
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(icon.left, icon.top - 8 * s, 28 * s, 14 * s), Radius.circular(4 * s)),
            Paint()..color = color.withValues(alpha: 0.8));
      }
      c.drawRRect(RRect.fromRectAndRadius(icon, Radius.circular(7 * s)), Paint()..color = color);
      final label = _sans(name, 12.5 * s, ink);
      _text(c, label, Offset(x + 54 * s - _textWidth(label) / 2, y + 74 * s));
    }
  });

  final dock = Rect.fromCenter(center: Offset(size.width / 2, size.height - 40 * s), width: 420 * s, height: 60 * s);
  c.drawRRect(RRect.fromRectAndRadius(dock, Radius.circular(18 * s)), Paint()..color = const Color(0x8C0B0F17));
  const apps = [Color(0xFFFF7A1A), Color(0xFF5B9BD5), Color(0xFF4FAE78), Color(0xFFA879E8), Color(0xFFE6A23C), Color(0xFF2A2D34)];
  for (var i = 0; i < apps.length; i++) {
    c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(dock.left + (22 + i * 66) * s, dock.top + 9 * s, 42 * s, 42 * s), Radius.circular(11 * s)),
        Paint()..color = apps[i]);
  }
}

/// A smooth made-up series, [n] points from 0 to 1.
List<double> _series(int n, double seed) => [
      for (var i = 0; i < n; i++)
        (0.5 + 0.22 * math.sin(i * 0.45 + seed) + 0.12 * math.sin(i * 1.3 + seed * 2) + 0.06 * math.cos(i * 2.7)).clamp(0.05, 0.95),
    ];

/// Display 2: a browser with a status dashboard, and a system monitor.
void _paintDashboard(Canvas c, Size size) {
  final s = size.width / 1600;
  _wallpaper(c, size, const [Color(0xFF241338), Color(0xFF4E2463), Color(0xFFB4506F)]);
  _glow(c, Offset(size.width * 0.9, size.height * 0.15), 420 * s, const Color(0x55FFB86B));
  _glow(c, Offset(size.width * 0.1, size.height * 0.9), 480 * s, const Color(0x445B9BD5));

  const panel = Color(0xFF1C1F26), line = Color(0xFF2A2E37), ink = Color(0xFFE6E8EC), dim = Color(0xFF8B919C);
  _window(c, Rect.fromLTWH(60 * s, 50 * s, 1080 * s, 790 * s), s, 'Overview - status.example.test',
      bar: const Color(0xFF2B2E36), body: const Color(0xFF14161B), ink: ink, paintBody: (b) {
    // The address bar.
    final url = Rect.fromLTWH(b.left + 16 * s, b.top + 10 * s, b.width - 32 * s, 30 * s);
    c.drawRRect(RRect.fromRectAndRadius(url, Radius.circular(15 * s)), Paint()..color = const Color(0xFF22252D));
    c.drawCircle(Offset(url.left + 18 * s, url.center.dy), 5 * s, Paint()..color = const Color(0xFF4FAE78));
    _text(c, _sans('https://status.example.test/d/web-01?range=6h', 13 * s, dim), Offset(url.left + 34 * s, url.top + 7 * s));

    final top = url.bottom + 20 * s;
    _text(c, _sans('web-01 overview', 22 * s, ink, weight: FontWeight.w600), Offset(b.left + 24 * s, top));
    final range = _sans('Last 6 hours', 13 * s, ink, weight: FontWeight.w500);
    final rr = Rect.fromLTWH(b.right - 24 * s - _textWidth(range) - 28 * s, top + 2 * s, _textWidth(range) + 28 * s, 28 * s);
    c.drawRRect(RRect.fromRectAndRadius(rr, Radius.circular(6 * s)), Paint()..color = const Color(0xFF262A33));
    _text(c, range, Offset(rr.left + 14 * s, rr.top + 6 * s));

    // Four numbers.
    final stats = [
      ('CPU', '23%', const Color(0xFF4FAE78)),
      ('Memory', '4.1 GB', const Color(0xFF5B9BD5)),
      ('Requests', '1.2k/s', const Color(0xFFFF7A1A)),
      ('Errors', '0.02%', const Color(0xFFE5534B)),
    ];
    final cardTop = top + 48 * s;
    final cardW = (b.width - 48 * s - 3 * 16 * s) / 4;
    for (var i = 0; i < stats.length; i++) {
      final (name, value, color) = stats[i];
      final r = Rect.fromLTWH(b.left + 24 * s + i * (cardW + 16 * s), cardTop, cardW, 110 * s);
      c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(10 * s)), Paint()..color = panel);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(r.left, r.top, 4 * s, r.height), Radius.circular(2 * s)),
          Paint()..color = color);
      _text(c, _sans(name, 13 * s, dim, weight: FontWeight.w500), Offset(r.left + 18 * s, r.top + 16 * s));
      _text(c, _sans(value, 34 * s, ink, weight: FontWeight.w600), Offset(r.left + 18 * s, r.top + 42 * s));
      // A spark line under the number.
      final pts = _series(18, i * 1.7);
      final path = Path();
      for (var k = 0; k < pts.length; k++) {
        final p = Offset(r.left + cardW * 0.55 + k * (cardW * 0.4 / (pts.length - 1)), r.top + 92 * s - pts[k] * 46 * s);
        k == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      c.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2 * s
            ..color = color);
    }

    // A line chart and a bar chart.
    final chartTop = cardTop + 130 * s;
    final chartH = b.bottom - chartTop - 24 * s;
    final wide = Rect.fromLTWH(b.left + 24 * s, chartTop, (b.width - 64 * s) * 0.62, chartH);
    final narrow = Rect.fromLTRB(wide.right + 16 * s, chartTop, b.right - 24 * s, chartTop + chartH);
    for (final r in [wide, narrow]) {
      c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(10 * s)), Paint()..color = panel);
    }
    _text(c, _sans('Requests per second', 14 * s, ink, weight: FontWeight.w600), Offset(wide.left + 18 * s, wide.top + 14 * s));
    _text(c, _sans('Response time, p95', 14 * s, ink, weight: FontWeight.w600), Offset(narrow.left + 18 * s, narrow.top + 14 * s));
    final plot = Rect.fromLTRB(wide.left + 50 * s, wide.top + 50 * s, wide.right - 18 * s, wide.bottom - 34 * s);
    for (var g = 0; g <= 4; g++) {
      final y = plot.bottom - g * plot.height / 4;
      c.drawLine(Offset(plot.left, y), Offset(plot.right, y), Paint()..color = line);
      _text(c, _sans('${g * 400}', 11 * s, dim), Offset(wide.left + 14 * s, y - 7 * s));
    }
    for (final (k, t) in ['05:00', '06:00', '07:00', '08:00', '09:00', '10:00'].indexed) {
      _text(c, _sans(t, 11 * s, dim), Offset(plot.left + k * plot.width / 5 - 14 * s, plot.bottom + 10 * s));
    }
    for (final (seed, color) in [(0.3, const Color(0xFFFF7A1A)), (2.1, const Color(0xFF5B9BD5))]) {
      final pts = _series(48, seed);
      final path = Path();
      for (var k = 0; k < pts.length; k++) {
        final p = Offset(plot.left + k * plot.width / (pts.length - 1), plot.bottom - pts[k] * plot.height * (seed < 1 ? 1 : 0.6));
        k == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      final fill = Path.from(path)
        ..lineTo(plot.right, plot.bottom)
        ..lineTo(plot.left, plot.bottom)
        ..close();
      c.drawPath(
          fill,
          Paint()
            ..shader = ui.Gradient.linear(plot.topCenter, plot.bottomCenter,
                [color.withValues(alpha: 0.35), color.withValues(alpha: 0)]));
      c.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2 * s
            ..color = color);
    }
    final bars = Rect.fromLTRB(narrow.left + 18 * s, narrow.top + 54 * s, narrow.right - 18 * s, narrow.bottom - 34 * s);
    final heights = _series(12, 4.2);
    final bw = bars.width / heights.length;
    for (var k = 0; k < heights.length; k++) {
      final h = heights[k] * bars.height;
      c.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(bars.left + k * bw + bw * 0.18, bars.bottom - h, bw * 0.64, h), Radius.circular(3 * s)),
          Paint()..color = k == heights.length - 1 ? const Color(0xFFFF7A1A) : const Color(0xFF7B5CFF));
    }
    _text(c, _sans('84 ms now', 12 * s, dim), Offset(bars.left, bars.bottom + 10 * s));
  });

  _window(c, Rect.fromLTWH(1180 * s, 120 * s, 370 * s, 430 * s), s, 'System Monitor',
      bar: const Color(0xFFE9E9EC), body: const Color(0xFFFAFAFB), ink: const Color(0xFF2B2E35), paintBody: (b) {
    const ink = Color(0xFF2B2E35), grey = Color(0xFF8B919C);
    _text(c, _sans('Process', 12 * s, grey, weight: FontWeight.w600), Offset(b.left + 18 * s, b.top + 14 * s));
    final head = _sans('CPU', 12 * s, grey, weight: FontWeight.w600);
    _text(c, head, Offset(b.right - 18 * s - _textWidth(head), b.top + 14 * s));
    final rows = [
      ('node', 0.38),
      ('postgres', 0.22),
      ('nginx', 0.12),
      ('redis-server', 0.08),
      ('code', 0.17),
      ('gnome-shell', 0.06),
      ('pipewire', 0.03),
    ];
    for (final (i, (name, v)) in rows.indexed) {
      final y = b.top + (46 + i * 48) * s;
      _text(c, _sans(name, 13.5 * s, ink), Offset(b.left + 18 * s, y));
      final pct = _sans('${(v * 100).round()}%', 13 * s, ink, weight: FontWeight.w500);
      _text(c, pct, Offset(b.right - 18 * s - _textWidth(pct), y));
      final track = Rect.fromLTWH(b.left + 18 * s, y + 22 * s, b.width - 36 * s, 6 * s);
      c.drawRRect(RRect.fromRectAndRadius(track, Radius.circular(3 * s)), Paint()..color = const Color(0xFFE6E7EB));
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(track.left, track.top, track.width * v / 0.4, track.height), Radius.circular(3 * s)),
          Paint()..color = i == 0 ? const Color(0xFFFF7A1A) : const Color(0xFF5B9BD5));
    }
  });
}

/// TypeScript, coloured as an editor colours it.
const _code = [
  "import { Bed, Plant } from './beds/layout';",
  "import { forecast } from './weather';",
  '',
  'export interface WaterPlan {',
  '  bed: Bed;',
  '  litres: number;',
  '  at: Date;',
  '}',
  '',
  'const FROST_C = 2;',
  '',
  '/** How much each bed needs today, after the rain. */',
  'export async function planWatering(beds: Bed[]): Promise<WaterPlan[]> {',
  '  const days = await forecast({ days: 3 });',
  '  const rain = days[0].rainMm;',
  '  const plans: WaterPlan[] = [];',
  '',
  '  for (const bed of beds) {',
  '    if (days[0].minC < FROST_C) {',
  '      bed.cover = true;',
  '    }',
  '    const need = bed.plants',
  '      .map((p: Plant) => p.thirst * bed.areaM2)',
  '      .reduce((a, b) => a + b, 0);',
  '    const litres = Math.max(0, need - rain * bed.areaM2);',
  '    if (litres > 0) {',
  '      plans.push({ bed, litres, at: morningOf(days[0]) });',
  '    }',
  '  }',
  '  return plans.sort((a, b) => b.litres - a.litres);',
  '}',
  '',
  'function morningOf(day: { date: Date }): Date {',
  '  const at = new Date(day.date);',
  '  at.setHours(6, 30);',
  '  return at;',
  '}',
  '',
];

const _keywords = {
  'import', 'export', 'from', 'const', 'async', 'function', 'await', 'for', 'of', 'if', 'return', 'interface', 'new',
  'true', 'number',
};

TextSpan _highlight(String line, TextStyle base) {
  const purple = Color(0xFFC678DD), green = Color(0xFF98C379), orange = Color(0xFFD19A66);
  const comment = Color(0xFF7F848E), yellow = Color(0xFFE5C07B), blue = Color(0xFF61AFEF), cyan = Color(0xFF56B6C2);
  if (line.trimLeft().startsWith('/**')) {
    return TextSpan(text: line, style: base.copyWith(color: comment, fontStyle: FontStyle.italic));
  }
  final out = <TextSpan>[];
  final token = RegExp(r"'[^']*'|\b\d+\b|\b[A-Za-z_][A-Za-z0-9_]*\b|=>|[^A-Za-z0-9_']+");
  for (final m in token.allMatches(line)) {
    final t = m[0]!;
    final next = m.end < line.length ? line[m.end] : '';
    Color? color;
    if (t.startsWith("'")) {
      color = green;
    } else if (RegExp(r'^\d+$').hasMatch(t)) {
      color = orange;
    } else if (_keywords.contains(t)) {
      color = purple;
    } else if (t == '=>') {
      color = purple;
    } else if (RegExp(r'^[A-Z][A-Z_]+$').hasMatch(t)) {
      color = orange;
    } else if (RegExp(r'^[A-Z]').hasMatch(t)) {
      color = yellow;
    } else if (RegExp(r'^[a-z]').hasMatch(t) && next == '(') {
      color = blue;
    } else if (RegExp(r'^[a-z]').hasMatch(t) && m.start > 0 && line[m.start - 1] == '.') {
      color = cyan;
    }
    out.add(TextSpan(text: t, style: color == null ? null : base.copyWith(color: color)));
  }
  return TextSpan(style: base, children: out);
}

/// Display 3, upright: a code editor, a build notice and the day's agenda.
void _paintEditor(Canvas c, Size size) {
  final s = size.width / 1080;
  _wallpaper(c, size, const [Color(0xFF0E2A2F), Color(0xFF1C5A55), Color(0xFF6E9F62)]);
  _glow(c, Offset(size.width * 0.85, size.height * 0.08), 420 * s, const Color(0x5546C2B0));
  _glow(c, Offset(size.width * 0.15, size.height * 0.95), 520 * s, const Color(0x55FF7A1A));

  const ink = Color(0xFFE6E6E6), fg = Color(0xFFABB2BF), gutter = Color(0xFF4B5263);
  _window(c, Rect.fromLTWH(40 * s, 50 * s, 1000 * s, 1380 * s), s, 'planner.ts - shop-web',
      bar: const Color(0xFF21252B), body: const Color(0xFF282C34), ink: ink, paintBody: (b) {
    // The open files.
    final tabs = Rect.fromLTWH(b.left, b.top, b.width, 40 * s);
    c.drawRect(tabs, Paint()..color = const Color(0xFF21252B));
    final open = [('planner.ts', true), ('layout.ts', false), ('weather.ts', false)];
    var x = b.left;
    for (final (name, on) in open) {
      final label = _sans(name, 14 * s, on ? ink : const Color(0xFF8B919C), weight: on ? FontWeight.w500 : FontWeight.w400);
      final w = _textWidth(label) + 44 * s;
      if (on) {
        c.drawRect(Rect.fromLTWH(x, tabs.top, w, tabs.height), Paint()..color = const Color(0xFF282C34));
        c.drawRect(Rect.fromLTWH(x, tabs.top, w, 2 * s), Paint()..color = const Color(0xFFFF7A1A));
      }
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x + 14 * s, tabs.top + 14 * s, 12 * s, 12 * s), Radius.circular(3 * s)),
          Paint()..color = const Color(0xFF3178C6));
      _text(c, label, Offset(x + 32 * s, tabs.top + 11 * s));
      x += w;
    }
    final st = _mono(19 * s, fg);
    final step = 19 * s * 1.6;
    var y = tabs.bottom + 18 * s;
    for (final (i, l) in _code.indexed) {
      if (i == 24) {
        c.drawRect(Rect.fromLTWH(b.left, y - 4 * s, b.width, step), Paint()..color = const Color(0xFF2F343E));
      }
      final n = TextSpan(text: '${i + 1}'.padLeft(3), style: st.copyWith(color: i == 24 ? fg : gutter));
      _text(c, n, Offset(b.left + 12 * s, y));
      _text(c, _highlight(l, st), Offset(b.left + 76 * s, y));
      if (i == 24) {
        c.drawRect(Rect.fromLTWH(b.left + 76 * s + _textWidth(TextSpan(text: l.substring(0, 37), style: st)), y, 2.5 * s, 22 * s),
            Paint()..color = const Color(0xFF528BFF));
      }
      y += step;
    }
    // The status bar.
    final bar = Rect.fromLTWH(b.left, b.bottom - 32 * s, b.width, 32 * s);
    c.drawRect(bar, Paint()..color = const Color(0xFFFF7A1A));
    const dark = Color(0xFF1A1A1A);
    _text(c, _sans('main   0 problems', 13 * s, dark, weight: FontWeight.w500), Offset(bar.left + 14 * s, bar.top + 8 * s));
    final right = _sans('Ln 25, Col 38    TypeScript    UTF-8', 13 * s, dark, weight: FontWeight.w500);
    _text(c, right, Offset(bar.right - 14 * s - _textWidth(right), bar.top + 8 * s));
  });

  // A build notice.
  final note = Rect.fromLTWH(40 * s, 1470 * s, 1000 * s, 130 * s);
  c.drawRRect(RRect.fromRectAndRadius(note.shift(Offset(0, 10 * s)), Radius.circular(16 * s)),
      Paint()
        ..color = const Color(0x55000000)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 20 * s));
  c.drawRRect(RRect.fromRectAndRadius(note, Radius.circular(16 * s)), Paint()..color = const Color(0xF21E2128));
  c.drawCircle(Offset(note.left + 56 * s, note.center.dy), 28 * s, Paint()..color = const Color(0xFF4FAE78));
  final tick = Path()
    ..moveTo(note.left + 43 * s, note.center.dy)
    ..lineTo(note.left + 53 * s, note.center.dy + 10 * s)
    ..lineTo(note.left + 70 * s, note.center.dy - 10 * s);
  c.drawPath(
      tick,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5 * s
        ..strokeCap = StrokeCap.round
        ..color = Colors.white);
  _text(c, _sans('Build passed', 24 * s, ink, weight: FontWeight.w600), Offset(note.left + 104 * s, note.top + 30 * s));
  _text(c, _sans('shop-web #128 on build-runner, 2 minutes ago', 18 * s, const Color(0xFF9AA0AA)),
      Offset(note.left + 104 * s, note.top + 70 * s));

  // Today.
  final day = Rect.fromLTWH(40 * s, 1640 * s, 1000 * s, 240 * s);
  c.drawRRect(RRect.fromRectAndRadius(day, Radius.circular(16 * s)), Paint()..color = const Color(0xE61E2128));
  _text(c, _sans('Today', 22 * s, ink, weight: FontWeight.w600), Offset(day.left + 28 * s, day.top + 22 * s));
  final events = [
    ('10:30', 'Stand-up', const Color(0xFF5B9BD5)),
    ('13:00', 'Review the watering planner', const Color(0xFFFF7A1A)),
    ('16:00', 'Order seeds for spring', const Color(0xFF4FAE78)),
  ];
  for (final (i, (time, what, color)) in events.indexed) {
    final y = day.top + (72 + i * 52) * s;
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(day.left + 28 * s, y, 5 * s, 36 * s), Radius.circular(3 * s)),
        Paint()..color = color);
    _text(c, _sans(time, 18 * s, const Color(0xFF9AA0AA), weight: FontWeight.w500), Offset(day.left + 48 * s, y + 7 * s));
    _text(c, _sans(what, 18 * s, ink), Offset(day.left + 120 * s, y + 7 * s));
  }
}

// ---------------------------------------------------------------------------
// The terminal of a Mosh host: a powerline prompt with Nerd Font icons.

const _e = '\x1b';
String _fg(int rgb) => '$_e[38;2;${(rgb >> 16) & 255};${(rgb >> 8) & 255};${rgb & 255}m';
String _bg(int rgb) => '$_e[48;2;${(rgb >> 16) & 255};${(rgb >> 8) & 255};${rgb & 255}m';
const _r = '$_e[0m';
const _bold = '$_e[1m';

const _orange = 0xFF7A1A, _slate = 0x3B4261, _green = 0x4FAE78, _ink = 0x14161B, _white = 0xF2F2F2;
const _dim = 0x7F848E, _blue = 0x6CB6FF, _yellow = 0xE5C07B, _red = 0xE06C75, _leaf = 0x98C379;

/// A Starship-like prompt: who, where, the branch; [right] at the line's end.
String _prompt({required bool short, required int cols, String? right}) {
  final arrow = '\u{E0B0}';
  final who = short ? ' \u{F31B} ' : ' \u{F31B} ops ';
  final where = short ? ' \u{F07C} ~/shop-web ' : ' \u{F07C} ~/src/shop-web ';
  const branch = ' \u{E0A0} main !1 ';
  var out = '${_bg(_orange)}${_fg(_ink)}$_bold$who$_r'
      '${_bg(_slate)}${_fg(_orange)}$arrow${_fg(_white)}$where'
      '${_bg(_green)}${_fg(_slate)}$arrow${_fg(_ink)}$branch$_r'
      '${_fg(_green)}$arrow$_r';
  if (right != null) {
    final width = right.runes.length + 2;
    out += '$_e[${cols - width + 1}G${_fg(0x2B2F3A)}\u{E0B6}${_bg(0x2B2F3A)}${_fg(0xC8CCD4)}$right$_r${_fg(0x2B2F3A)}\u{E0B4}$_r';
  }
  return '$out\r\n';
}

String _cmd(String c) => '${_fg(_green)}$_bold\u{276F}$_r $c\r\n';

/// One eza -l line: permissions, size, user, date, git status, icon and name.
String _eza(String perms, String size, String date, String git, int icon, String name,
    {bool dir = false, int iconColor = _white}) {
  final p = StringBuffer();
  for (final ch in perms.split('')) {
    p.write(switch (ch) {
      'd' => '${_fg(_blue)}${_bold}d$_r',
      'r' => '${_fg(_yellow)}r',
      'w' => '${_fg(_red)}w',
      'x' => '${_fg(_leaf)}x',
      _ => '${_fg(_dim)}$ch',
    });
  }
  final sz = size == '-' ? '${_fg(_dim)}   -' : '${_fg(_leaf)}$_bold${size.padLeft(4)}';
  final g = git.split('').map((ch) => ch == 'M' ? '${_fg(_blue)}M' : ch == 'N' ? '${_fg(_leaf)}N' : '${_fg(_dim)}-').join();
  final nm = dir ? '${_fg(_blue)}$_bold$name' : name;
  return '$p$_r $sz$_r ${_fg(_yellow)}ops$_r ${_fg(_blue)}$date$_r $g$_r ${_fg(iconColor)}${String.fromCharCode(icon)}$_r $nm$_r\r\n';
}

/// The session as on a computer: [cols] wide.
void _writeComputerSession(Terminal t) {
  final cols = t.viewWidth;
  t.write('$_e[?25l');
  t.write('${_fg(_dim)}Welcome to Ubuntu 24.04.3 LTS (GNU/Linux 6.8.0-124-generic x86_64)$_r\r\n');
  t.write('${_fg(_dim)}Last login: Mon Nov 16 09:58:12 2026 from 192.168.10.5$_r\r\n\r\n');
  t.write(_prompt(short: false, cols: cols, right: ' \u{F017} 10:41:52 '));
  t.write(_cmd('git pull --rebase'));
  t.write('Updating 3f2a9c1..8d47e0b\r\nFast-forward\r\n');
  t.write(' src/planner.ts     | 42 ${_fg(_leaf)}++++++++++++++++++++++++++++++$_r${_fg(_red)}--------$_r\r\n');
  t.write(' src/beds/layout.ts | 17 ${_fg(_leaf)}+++++++++++$_r${_fg(_red)}------$_r\r\n');
  t.write(' 2 files changed, 44 insertions(+), 15 deletions(-)\r\n\r\n');
  t.write(_prompt(short: false, cols: cols, right: ' \u{F252} 2s  \u{F017} 10:42:05 '));
  t.write(_cmd('eza -l --icons --git'));
  t.write(_eza('drwxr-xr-x', '-', '12 Nov 18:20', '--', 0xE5FF, 'docs', dir: true, iconColor: _blue));
  t.write(_eza('drwxr-xr-x', '-', '16 Nov 10:41', '-M', 0xE5FF, 'src', dir: true, iconColor: _blue));
  t.write(_eza('drwxr-xr-x', '-', ' 9 Nov 14:02', '--', 0xE5FF, 'tests', dir: true, iconColor: _blue));
  t.write(_eza('.rw-r--r--', '412', ' 3 Nov 20:48', '--', 0xF308, 'Dockerfile', iconColor: 0x2496ED));
  t.write(_eza('.rw-r--r--', '1.0k', ' 1 Nov 08:30', '--', 0xF02D, 'LICENSE', iconColor: _yellow));
  t.write(_eza('.rw-r--r--', '2.3k', '16 Nov 10:40', '-M', 0xE71E, 'package.json', iconColor: 0xE8274B));
  t.write(_eza('.rw-r--r--', '86k', '16 Nov 10:40', '--', 0xE71E, 'package-lock.json', iconColor: 0xE8274B));
  t.write(_eza('.rw-r--r--', '1.9k', '15 Nov 09:12', '--', 0xF48A, 'README.md', iconColor: 0x9AA0AA));
  t.write(_eza('.rw-r--r--', '640', ' 3 Nov 20:48', '--', 0xE628, 'tsconfig.json', iconColor: 0x3178C6));
  t.write(_eza('.rw-r--r--', '86', '16 Nov 10:42', '-N', 0xF462, 'TODO.md', iconColor: _orange));
  t.write('\r\n');
  t.write(_prompt(short: false, cols: cols, right: ' \u{F017} 10:42:11 '));
  t.write(_cmd('npm test'));
  t.write('\r\n${_fg(_dim)}> shop-web@0.4.0 test$_r\r\n${_fg(_dim)}> vitest run$_r\r\n\r\n');
  void pass(String file, int tests, String ms) =>
      t.write(' ${_fg(_leaf)}\u{2713}$_r $file ${_fg(_dim)}($tests tests) $ms$_r\r\n');
  pass('src/planner.test.ts', 14, '38ms');
  pass('src/beds/layout.test.ts', 9, '21ms');
  pass('src/weather.test.ts', 6, '12ms');
  t.write('\r\n${_fg(_dim)} Test Files $_r $_bold${_fg(_leaf)}3 passed$_r ${_fg(_dim)}(3)$_r\r\n');
  t.write('${_fg(_dim)}      Tests $_r $_bold${_fg(_leaf)}29 passed$_r ${_fg(_dim)}(29)$_r\r\n');
  t.write('${_fg(_dim)}   Duration $_r 412ms\r\n\r\n');
  t.write(_prompt(short: false, cols: cols, right: ' \u{F017} 10:42:19 '));
  t.write('${_fg(_green)}$_bold\u{276F}$_r ');
  t.write('$_e[?25h');
}

/// The session as on a phone: narrower lines.
void _writePhoneSession(Terminal t) {
  final cols = t.viewWidth;
  t.write('$_e[?25l');
  t.write('${_fg(_dim)}Last login: Mon Nov 16 09:58 from 192.168.10.5$_r\r\n\r\n');
  t.write(_prompt(short: true, cols: cols));
  t.write(_cmd('git log --oneline -4'));
  void commit(String hash, String msg, [String? refs]) {
    t.write('${_fg(_yellow)}$hash$_r ');
    if (refs != null) t.write('${_fg(_yellow)}(${_fg(0x56B6C2)}$_bold$refs$_r${_fg(_yellow)})$_r ');
    t.write('$msg\r\n');
  }

  commit('8d47e0b', 'Water per bed', 'HEAD -> main');
  commit('3f2a9c1', 'Frost dates from the forecast');
  commit('b71e04d', 'Beds keep their own area');
  commit('2c9d5aa', 'First planner');
  t.write('\r\n');
  t.write(_prompt(short: true, cols: cols));
  t.write(_cmd('eza --icons'));
  String item(int icon, int color, String name, {bool dir = false}) =>
      '${_fg(color)}${String.fromCharCode(icon)}$_r ${dir ? '${_fg(_blue)}$_bold' : ''}$name$_r';
  String row(String a, int aw, String b) => '$a${' ' * aw}$b\r\n';
  t.write(row(item(0xE5FF, _blue, 'docs', dir: true), 15, item(0xE71E, 0xE8274B, 'package.json')));
  t.write(row(item(0xE5FF, _blue, 'src', dir: true), 16, item(0xF48A, 0x9AA0AA, 'README.md')));
  t.write(row(item(0xE5FF, _blue, 'tests', dir: true), 14, item(0xE628, 0x3178C6, 'tsconfig.json')));
  t.write(row(item(0xF308, 0x2496ED, 'Dockerfile'), 9, item(0xF462, _orange, 'TODO.md')));
  t.write('\r\n');
  t.write(_prompt(short: true, cols: cols));
  t.write(_cmd('npm test'));
  void pass(String file, int tests, String ms) =>
      t.write(' ${_fg(_leaf)}\u{2713}$_r $file ${_fg(_dim)}($tests) $ms$_r\r\n');
  pass('src/planner.test.ts', 14, '38ms');
  pass('src/beds/layout.test.ts', 9, '21ms');
  pass('src/weather.test.ts', 6, '12ms');
  t.write('\r\n${_fg(_dim)}      Tests $_r $_bold${_fg(_leaf)}29 passed$_r ${_fg(_dim)}(29)$_r\r\n');
  t.write('${_fg(_dim)}   Duration $_r 412ms\r\n\r\n');
  t.write(_prompt(short: true, cols: cols));
  t.write('${_fg(_green)}$_bold\u{276F}$_r ');
  t.write('$_e[?25h');
}

// ---------------------------------------------------------------------------
// The computer's shell (as remote_screens_shots_test has it).

void _stubPlugins() {
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async {
    switch (call.method) {
      case 'isMaximized':
      case 'isFullScreen':
      case 'isMinimized':
        return false;
      default:
        return null;
    }
  });
  messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'), (call) async => null);
  messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
}

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> sessions) => state = sessions;

  final screens = <String>{};
  final rdp = <String>{};

  @override
  bool isScreen(String sessionId) => screens.contains(sessionId);

  @override
  bool isRdpScreen(String sessionId) => rdp.contains(sessionId);

  @override
  Set<String> get screenSessionIds => screens;
}

/// A live-looking shell that sends nothing anywhere.
class _Shell extends ShellService {
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {}
  @override
  void resize(int width, int height) {}
  @override
  bool get isConnected => true;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => true;
}

class _Juiced extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Juiced() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Health extends ConnectionHealthNotifier {}

class _ScreenTrust implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => true;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

const _demoAccount = UserProfile(uid: 'uid-alex', email: 'alex@example.com', displayName: 'Alex');

/// The made-up hosts: SSH hosts, a Mosh host and an RDP host.
Future<AppDatabase> _seeded() async {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final at = DateTime(2026, 11, 14);
  Future<void> add(String id, String label, String host,
          {String protocol = 'ssh', int port = 22, String? options, int? color}) =>
      db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: label,
            host: host,
            port: Value(port),
            protocol: Value(protocol),
            screenOptions: Value(options),
            colorValue: Value(color),
            lastConnected: Value(at),
            createdAt: at,
            updatedAt: at,
          ));
  await add('c-web', 'web-01', '192.168.10.21', color: 0xFFFF7A1A);
  await add('c-db', 'db-primary', '192.168.10.31');
  await add('c-nas', 'log-store', '192.168.10.24', color: 0xFF4F9D69);
  await add('c-build', 'mac-studio', '192.168.10.30', protocol: 'mosh', color: 0xFF7B5CFF);
  await add('c-pc', 'build-runner', '192.168.10.50', protocol: 'rdp', port: 3389, options: '{"v":1,"displays":3}');
  return db;
}

const _osKinds = {
  'os_kind_c-web': 'ubuntu',
  'os_kind_c-db': 'debian',
  'os_kind_c-nas': 'debian',
  'os_kind_c-build': 'ubuntu',
};

/// Started a little while ago, so the session's clock reads minutes, not days.
DateTime get _startedAt => DateTime.now().subtract(const Duration(minutes: 42, seconds: 17));

SessionState _terminalSession(String id, String connectionId, String label, {String host = '192.168.10.21', String user = 'deploy'}) {
  final t = Terminal(maxLines: 1000);
  return SessionState(
    status: SessionStatus.connected,
    connectionId: connectionId,
    connectionLabel: label,
    host: host,
    port: 22,
    username: user,
    session: TerminalSession(id: id, connectionId: connectionId, terminal: t, shell: _Shell(), startedAt: _startedAt),
  );
}

/// The remote as the engine tells it when connected: three displays, TLS.
Map<String, Object?> _rdpConnected() => {
      'name': 'build-runner',
      'protocol': 'rdp',
      'width': _desktopWidth,
      'height': _desktopHeight,
      'security': 'TLS',
      'tls': {'protocol': 'TLSv1.3', 'cert_sha256': '5c1e93a07b2f4d68e0a91c3b7f2264d8a5e0b913c47f6a2d8e05b1c9f3a7d260'},
      'displays': _displays,
    };

class _Harness {
  _Harness(this.key, this.container, this.db, this.native);
  final GlobalKey key;
  final ProviderContainer container;
  final AppDatabase db;
  final FakeScreenNative native;

  _Sessions get sessions => container.read(activeSessionsProvider.notifier) as _Sessions;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final graphite = BuiltInThemes.getById('graphite');

  setUpAll(() async {
    if (!shotsEnabled) return;
    await loadShotFonts();
    final loader = FontLoader(kNerdFontSymbolsFamily)
      ..addFont(Future.value(ByteData.view(File('assets/fonts/SymbolsNerdFontMono-Regular.ttf').readAsBytesSync().buffer)));
    await loader.load();
  });

  setUp(() {
    L10nGlobal.update(en);
    AppColors.applyTheme(graphite.colorScheme);
    ScreenPane.debugDecodeTile = _paintScene;
    ScreenPane.debugClipboard = FakeClipboardIo();
  });
  tearDown(() {
    ScreenPane.debugDecodeTile = null;
    ScreenPane.debugClipboard = null;
  });

  Future<void> settle(WidgetTester tester, {int rounds = 6}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> snap(WidgetTester tester, GlobalKey key, String name, {double pixelRatio = 1.5}) {
    _assertDemoOnly(name);
    return saveShot(tester, key, '$_dir/$name', pixelRatio: pixelRatio);
  }

  Future<_Harness> pumpShell(WidgetTester tester) async {
    _stubPlugins();
    realShadows();
    SharedPreferences.setMockInitialValues({
      'app_theme_id': 'graphite',
      if (kAppToTerminalThemeId['graphite'] != null) 'terminal_theme': kAppToTerminalThemeId['graphite']!,
      'cursor_blink': false,
      'terminal_font_size': 15.0,
      ..._osKinds,
      ..._hintsSeen,
    });
    final prefs = await SharedPreferences.getInstance();
    final db = await _seeded();
    addTearDown(db.close);
    tester.view.physicalSize = _computerSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      localStateStoreProvider.overrideWithValue(LocalStateStore(db)),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      currentUserProvider.overrideWith((_) => _demoAccount),
      isCloudSyncProvider.overrideWith((ref) => _Juiced()),
      syncedAvatarUrlProvider.overrideWith((ref) => SyncedAvatarNotifier()),
      authStateProvider.overrideWith((_) => const Stream.empty()),
      accountSetupNeedsAttentionProvider.overrideWith((_) async => false),
      appThemeIdProvider.overrideWith((ref) => 'graphite'),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 11, 16, 10, 42))),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: graphite.toThemeData(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const DesktopShell(),
        ),
      ),
    ));
    await settle(tester);
    return _Harness(key, container, db, FakeScreenNative());
  }

  Future<void> tearDownShell(WidgetTester tester) async {
    plainShadows();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 7));
  }

  Future<void> front(WidgetTester tester, _Harness h, String sessionId) async {
    await tester.pump();
    final tabs = h.container.read(workTabsProvider.notifier);
    final tab = tabs.tabContaining(sessionId);
    if (tab != null) tabs.setActiveTab(tab.id);
    h.container.read(v3ActiveSessionTabProvider.notifier).state = sessionId;
    h.container.read(desktopSelectedTabProvider.notifier).state = 0;
    await settle(tester);
  }

  /// build-runner's RDP screen connected on the fake engine with three displays.
  Future<(ScreenShellService, FakeScreenSession)> connectRdp(WidgetTester tester, _Harness h) async {
    final toServer = StreamController<List<int>>();
    final fromServer = StreamController<Uint8List>();
    addTearDown(() {
      // (toServer is closed by the session, which has it until it ends.)
      unawaited(fromServer.close());
    });
    final shell = ScreenShellService(
      target: const DirectTlsTarget('192.168.10.50', 3389),
      trust: _ScreenTrust(),
      native: h.native,
      protocol: ScreenProtocol.rdp,
      options: const ScreenOptions(displays: 3),
      connectionId: 'c-pc',
      openDirect: (_, _) async => ScreenChannel(fromServer.stream, toServer.sink),
    );
    final connecting = shell.connect();
    for (var i = 0; i < 10; i++) {
      await tester.pump();
      if (h.native.sessions.isNotEmpty) break;
    }
    final engine = h.native.sessions.last;
    engine.emitJson(ScreenEventKind.connected, _rdpConnected());
    await tester.pump();
    await connecting;
    return (shell, engine);
  }

  /// Display [index]'s picture for the view that shows it, as the engine
  /// hands it after a pick.
  void frameOf(FakeScreenSession engine, int index, {int seq = 1}) {
    final d = _displays[index];
    engine.frames.add(ScreenFrame(seq: seq, width: d[2], height: d[3], updates: 1, tiles: [_tileOf(index, d[2], d[3])]));
    engine.emit(ScreenEventKind.frame, a: seq);
  }

  /// A small picture for each of the strip's views, sharp at the shot's size.
  Future<void> feedPreviews(WidgetTester tester, FakeScreenSession engine) async {
    for (var round = 0; round < 3; round++) {
      for (final MapEntry(key: view, value: r) in engine.views.entries) {
        final index = _displays.indexWhere((d) => d[0] == r.x && d[1] == r.y);
        if (index < 0) continue;
        final w = (r.width / 4).round(), hgt = (r.height / 4).round();
        final scale = 480 / math.max(w, hgt);
        final tw = (w * scale).round(), th = (hgt * scale).round();
        engine.viewFrames[view] = [ScreenFrame(seq: round + 1, width: tw, height: th, updates: 1, tiles: [_tileOf(index, tw, th)])];
      }
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
    }
    await settle(tester, rounds: 2);
  }

  testWidgets('computer: an RDP screen with three displays, the strip and the segment; its panel', (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpShell(tester);
    final (shell, engine) = await connectRdp(tester, h);
    h.sessions.screens.add('s-pc');
    h.sessions.rdp.add('s-pc');
    h.sessions.set({
      's-web': _terminalSession('s-web', 'c-web', 'web-01'),
      's-build': _terminalSession('s-build', 'c-build', 'mac-studio', host: '192.168.10.30', user: 'ops'),
      's-pc': SessionState(
        status: SessionStatus.connected,
        connectionId: 'c-pc',
        connectionLabel: 'build-runner',
        host: '192.168.10.50',
        port: 3389,
        session: TerminalSession(id: 's-pc', connectionId: 'c-pc', terminal: Terminal(), shell: shell, startedAt: _startedAt),
      ),
    });
    await front(tester, h, 's-pc');
    expect(find.byKey(const ValueKey('screen-display-segment')), findsOneWidget);
    expect(find.byKey(const ValueKey('screen-display-strip')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('screen-display-segment-0')));
    await tester.pump();
    frameOf(engine, 0);
    await settleFrames(tester);
    await feedPreviews(tester, engine);
    expect(tester.widget<ScreenView>(find.byType(ScreenView)).controller.displays.value.shown, 0);
    expect(find.byKey(const ValueKey('screen-toolbar-security')), findsOneWidget);
    await snap(tester, h.key, 'computer-rdp-three-displays');

    // Video and Input folded (as a person folds them, kept on this
    // computer), so the Displays group is in sight under Session.
    final folded = h.container.read(screenPanelFoldedProvider.notifier);
    for (final g in [ScreenActionGroup.video, ScreenActionGroup.input]) {
      folded.toggle(g);
    }
    await tester.tap(find.byKey(const ValueKey('screen-toolbar-menu')));
    await settle(tester);
    expect(find.byKey(const ValueKey('screen-panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('screen-panel-display-all')), findsOneWidget);
    await snap(tester, h.key, 'computer-rdp-three-displays-panel');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    await tearDownShell(tester);
  }, variant: _computer);

  testWidgets('computer: a Mosh host\'s terminal with a powerline prompt and file icons', (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpShell(tester);
    final build = _terminalSession('s-build', 'c-build', 'mac-studio', host: '192.168.10.30', user: 'ops');
    h.sessions.set({
      's-web': _terminalSession('s-web', 'c-web', 'web-01'),
      's-build': build,
    });
    await front(tester, h, 's-build');
    _writeComputerSession(build.session!.terminal);
    await settle(tester);
    await snap(tester, h.key, 'computer-mosh-terminal');
    await tearDownShell(tester);
  }, variant: _computer);

  // -------------------------------------------------------------------------
  // A phone.

  Future<(GlobalKey, FakeScreenSession)> pumpPhoneScreen(WidgetTester tester) async {
    realShadows();
    SharedPreferences.setMockInitialValues({..._hintsSeen});
    final prefs = await SharedPreferences.getInstance();
    final native = FakeScreenNative();
    final session = ScreenSession.open(const ScreenConnectOptions.rdp(), native: native);
    final engine = native.sessions.single;
    engine.emitJson(ScreenEventKind.connected, _rdpConnected());
    await tester.pump();
    addTearDown(session.close);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = _phoneSize;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => false),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: graphite.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: PhoneScreenView(
            sessionId: 's-pc',
            connectionId: 'c-pc',
            label: 'build-runner',
            session: session,
            rdp: true,
            options: const ScreenOptions(displays: 3),
            onBack: () {},
            onDisconnect: () {},
            decodeTile: _paintScene,
            clipboardIo: FakeClipboardIo(),
          ),
        ),
      ),
    ));
    await tester.pump();
    final c = tester.widget<ScreenView>(find.byType(ScreenView)).controller;
    c.showDisplay(_phoneDisplay);
    await tester.pump();
    frameOf(engine, _phoneDisplay);
    await settleFrames(tester);
    await tester.pump(const Duration(milliseconds: 300));
    return (key, engine);
  }

  Future<void> tearDownPhone(WidgetTester tester) async {
    plainShadows();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  testWidgets('phone: the display picker over an RDP screen with three displays', (tester) async {
    if (!shotsEnabled) return;
    final (key, _) = await pumpPhoneScreen(tester);
    expect(find.byKey(const ValueKey('screen-display-button')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('screen-display-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('screen-display-picker-all')), findsOneWidget);
    await snap(tester, key, 'phone-display-picker', pixelRatio: 3);
    await tearDownPhone(tester);
  });

  testWidgets('phone: the Screen options panel of an RDP screen', (tester) async {
    if (!shotsEnabled) return;
    final (key, _) = await pumpPhoneScreen(tester);
    await tester.tap(find.byKey(const ValueKey('screen-phone-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('screen-panel')), findsOneWidget);
    await snap(tester, key, 'phone-screen-panel', pixelRatio: 3);
    await tearDownPhone(tester);
  });

  testWidgets('phone: a Mosh host\'s terminal with its key bar', (tester) async {
    if (!shotsEnabled) return;
    realShadows();
    // A phone's terminal, with the row of keys a phone has.
    debugPhoneKeysRow = true;
    addTearDown(() => debugPhoneKeysRow = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'), (call) async => null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    SharedPreferences.setMockInitialValues({
      'app_theme_id': 'graphite',
      if (kAppToTerminalThemeId['graphite'] != null) 'terminal_theme': kAppToTerminalThemeId['graphite']!,
      'cursor_blink': false,
    });
    final prefs = await SharedPreferences.getInstance();
    final db = await _seeded();
    addTearDown(db.close);
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      appThemeIdProvider.overrideWith((ref) => 'graphite'),
      recordingModeProvider.overrideWith((ref) => false),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
    ]);
    addTearDown(container.dispose);
    final build = _terminalSession('s-build', 'c-build', 'mac-studio', host: '192.168.10.30', user: 'ops');
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({'s-build': build});
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: graphite.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: const TerminalScreen(sessionId: 's-build'),
        ),
      ),
    ));
    await settle(tester);
    _writePhoneSession(build.session!.terminal);
    await settle(tester);
    await snap(tester, key, 'phone-mosh-terminal', pixelRatio: 3);
    plainShadows();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  });
}

/// Fails where a text of the app in picture [name] holds a 10.x or a 172.16/12 address: these
/// pictures are public (the website's), and only the demo fleet's 192.168.10.x and 192.168.20.x are
/// shown in public material.
void _assertDemoOnly(String name) {
  final private = RegExp(r'(?<![0-9.])(10\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}(?![0-9])');
  for (final e in find.byWidgetPredicate((w) => w is RichText || w is EditableText, skipOffstage: false).evaluate()) {
    final w = e.widget;
    final text = w is RichText ? w.text.toPlainText() : (w as EditableText).controller.text;
    if (private.hasMatch(text)) throw StateError('An address outside the demo fleet is in $name: "$text"');
  }
}
