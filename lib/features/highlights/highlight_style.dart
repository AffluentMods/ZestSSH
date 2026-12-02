import 'dart:convert';

import 'package:flutter/foundation.dart';

// Richer highlighting (5.0): a highlight can colour its text, make it bold,
// underline it or reverse it, besides the colour laid behind it. The terminal
// draws each of those per cell (packages/xterm: TerminalHighlightStyle), and
// keeps a text colour readable on whatever background it lands on.

/// How a highlight draws what it matches.
@immutable
class HighlightLook {
  const HighlightLook({this.foreground, this.background, this.bold = false, this.underline = false, this.reverse = false});

  /// The text's colour (ARGB), or null for the terminal's own.
  final int? foreground;

  /// The colour laid behind the text (ARGB, drawn see-through), or null for
  /// none.
  final int? background;

  final bool bold;
  final bool underline;
  final bool reverse;

  /// Whether it styles the text itself (beyond a background).
  bool get stylesText => foreground != null || bold || underline || reverse;

  /// Whether it draws anything at all.
  bool get isEmpty => !stylesText && background == null;

  @override
  bool operator ==(Object other) =>
      other is HighlightLook &&
      other.foreground == foreground &&
      other.background == background &&
      other.bold == bold &&
      other.underline == underline &&
      other.reverse == reverse;

  @override
  int get hashCode => Object.hash(foreground, background, bold, underline, reverse);
}

/// A colour as kept: opaque, whatever wrote it; null where it is no colour.
int? keptColour(Object? v) => v is int ? (v & 0xFFFFFF) | 0xFF000000 : null;

/// What a trigger's highlight draws beyond its colour, kept as JSON in its
/// `highlight_style` column (schema 62): a text colour, bold, underline,
/// reverse, and whether it lays no colour behind the text at all. Null on a
/// trigger that never had one, so every trigger travels exactly as it did
/// before the column; `{"v":1}` once it was taken away.
@immutable
class TriggerHighlightStyle {
  const TriggerHighlightStyle({
    this.foreground,
    this.bold = false,
    this.underline = false,
    this.reverse = false,
    this.noBackground = false,
  });

  static const plain = TriggerHighlightStyle();

  final int? foreground;
  final bool bold;
  final bool underline;
  final bool reverse;

  /// The highlight lays no colour behind the text (its colour is not drawn).
  final bool noBackground;

  bool get isPlain => foreground == null && !bold && !underline && !reverse && !noBackground;

  TriggerHighlightStyle copyWith({
    int? Function()? foreground,
    bool? bold,
    bool? underline,
    bool? reverse,
    bool? noBackground,
  }) =>
      TriggerHighlightStyle(
        foreground: foreground == null ? this.foreground : foreground(),
        bold: bold ?? this.bold,
        underline: underline ?? this.underline,
        reverse: reverse ?? this.reverse,
        noBackground: noBackground ?? this.noBackground,
      );

  /// The look of a trigger whose highlight colour is [colour] (its own, or
  /// the default where it has none).
  HighlightLook lookWith(int colour) => HighlightLook(
        foreground: foreground,
        background: noBackground ? null : colour,
        bold: bold,
        underline: underline,
        reverse: reverse,
      );

  String encode() => jsonEncode({
        'v': 1,
        'fg': ?foreground,
        if (bold) 'bold': true,
        if (underline) 'underline': true,
        if (reverse) 'reverse': true,
        if (noBackground) 'noBg': true,
      });

  /// [raw] read as a style, held to what the app writes; null where it is
  /// none (null, or not a style).
  static TriggerHighlightStyle? decode(String? raw) {
    if (raw == null || raw.isEmpty || raw.length > 4096) return null;
    try {
      final v = jsonDecode(raw);
      if (v is! Map) return null;
      return TriggerHighlightStyle(
        foreground: keptColour(v['fg']),
        bold: v['bold'] == true,
        underline: v['underline'] == true,
        reverse: v['reverse'] == true,
        noBackground: v['noBg'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// [raw] as a restore keeps it.
  static String? sanitize(Object? raw) => raw is String ? decode(raw)?.encode() : null;

  /// What the column keeps for [chosen] where it held [before]: null for a
  /// trigger that never had a style and has none, `{"v":1}` once it was taken
  /// away.
  static String? toKeep(TriggerHighlightStyle chosen, String? before) {
    if (!chosen.isPlain) return chosen.encode();
    if (before == null) return null;
    return plain.encode();
  }

  @override
  bool operator ==(Object other) =>
      other is TriggerHighlightStyle &&
      other.foreground == foreground &&
      other.bold == bold &&
      other.underline == underline &&
      other.reverse == reverse &&
      other.noBackground == noBackground;

  @override
  int get hashCode => Object.hash(foreground, bold, underline, reverse, noBackground);
}
