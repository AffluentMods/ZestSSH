import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:re_highlight/re_highlight.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/editor/editor_language.dart';
import 'package:zestssh/ui/screens/editor/editor_look.dart';

/// Text past this is shown in one colour: colouring runs again at every key.
const int kScriptColouredMax = 60000;

/// A script's text, coloured by the language it says it is in. The text itself is as typed: only
/// how it is drawn differs from a plain [TextEditingController].
class ScriptSourceController extends TextEditingController {
  ScriptSourceController({super.text});

  static final Highlight _highlight = Highlight()
    ..registerLanguage('javascript', EditorLanguages.modes['javascript']!)
    ..registerLanguage('typescript', EditorLanguages.modes['typescript']!)
    ..registerLanguage('python', EditorLanguages.modes['python']!);

  /// The highlighter's styles to draw with; null draws plain text.
  Map<String, TextStyle>? syntax;

  String? _of;
  Map<String, TextStyle>? _with;
  TextStyle? _base;
  TextSpan? _span;

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final colours = syntax;
    // While a keyboard composes a word the field underlines it itself.
    final composing = withComposing && value.isComposingRangeValid && !value.composing.isCollapsed;
    if (colours == null || composing || text.isEmpty || text.length > kScriptColouredMax) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    if (_span != null && _of == text && identical(_with, colours) && _base == style) return _span!;
    final language = switch (scriptLanguageOf(text)) {
      ScriptLanguage.typescript => 'typescript',
      ScriptLanguage.python => 'python',
      ScriptLanguage.javascript || ScriptLanguage.jscript => 'javascript',
      null => null,
    };
    TextSpan? made;
    if (language != null) {
      try {
        final renderer = TextSpanRenderer(style, colours);
        _highlight.highlight(code: text, language: language).render(renderer);
        made = renderer.span;
      } catch (_) {
        // Text its grammar cannot read is drawn plain.
      }
    }
    // (Colouring must never change what is there: the caret is placed by it.)
    if (made == null || made.toPlainText() != text) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    _of = text;
    _with = colours;
    _base = style;
    return _span = made;
  }
}

/// The text of a script: line numbers, its colours, and [header] above it in the same frame. It is
/// as tall as its text, [minLines] at least; the page it is on scrolls.
class ScriptCodeField extends StatelessWidget {
  const ScriptCodeField({
    super.key,
    required this.controller,
    required this.label,
    required this.header,
    this.fieldKey,
    this.minLines = 12,
  });

  final ScriptSourceController controller;

  /// Its name to a screen reader.
  final String label;
  final Widget header;
  final Key? fieldKey;
  final int minLines;

  static const double _size = 13;
  static const double _height = 1.5;
  static const double _padY = 12;
  static const double _padRight = 14;

  @override
  Widget build(BuildContext context) {
    final look = EditorLook.app(fontSize: _size);
    // The frame draws the ground: a background behind every word would hide the selection.
    controller.syntax = {
      ...look.syntax,
      'root': TextStyle(color: look.foreground),
    };
    // (The leading said out loud: a field takes the theme's where a style says none, the numbers would not.)
    final style = TextStyle(
        fontFamily: 'JetBrainsMono',
        fontSize: _size,
        height: _height,
        leadingDistribution: TextLeadingDistribution.even,
        letterSpacing: 0,
        color: look.foreground);
    final scaler = MediaQuery.textScalerOf(context);
    return Container(
      decoration: BoxDecoration(
        color: ZestTokens.surfaceSunken,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ZestTokens.borderStrong),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: ZestTokens.border))),
            child: header,
          ),
          // Code runs from left to right, in every language of the app.
          Directionality(textDirection: TextDirection.ltr, child: LayoutBuilder(builder: (context, box) {
            return ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) {
                final lines = '\n'.allMatches(value.text).length + 1;
                final digits = '$lines'.length < 2 ? 2 : '$lines'.length;
                final gutter = scaler.scale(8.0 * digits) + 22;
                return Stack(
                  children: [
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: gutter,
                      child: ExcludeSemantics(
                        child: CustomPaint(
                          key: const ValueKey('script-line-numbers'),
                          painter: ScriptLineNumbers(
                            text: value.text,
                            style: style,
                            numberColor: look.gutterText,
                            // (A text field keeps its caret's width and a pixel free at the end.)
                            textWidth: box.maxWidth - gutter - _padRight - 3,
                            top: _padY,
                            scaler: scaler,
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(left: gutter),
                      child: Semantics(
                        label: label,
                        child: TextField(
                          key: fieldKey,
                          controller: controller,
                          decoration: const InputDecoration(
                            isCollapsed: true,
                            visualDensity: VisualDensity.standard,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            disabledBorder: InputBorder.none,
                            errorBorder: InputBorder.none,
                            focusedErrorBorder: InputBorder.none,
                            contentPadding: EdgeInsets.fromLTRB(0, _padY, _padRight, _padY),
                          ),
                          minLines: minLines,
                          maxLines: null,
                          keyboardType: TextInputType.multiline,
                          cursorWidth: 2,
                          // Code, kept as typed: a system that turns quotes and dashes into typographic
                          // ones, or corrects words, would change what the script is.
                          autocorrect: false,
                          enableSuggestions: false,
                          smartQuotesType: SmartQuotesType.disabled,
                          smartDashesType: SmartDashesType.disabled,
                          textCapitalization: TextCapitalization.none,
                          strutStyle: codeStrut(style),
                          style: style,
                        ),
                      ),
                    ),
                  ],
                );
              },
            );
          })),
        ],
      ),
    );
  }
}

/// Every line of the code as high as [style] says, whatever is on it: the same in the text field
/// and beside it, so a number stands level with its line.
StrutStyle codeStrut(TextStyle style) => StrutStyle.fromTextStyle(style, forceStrutHeight: true);

/// The number of each line, beside where that line starts: a long line wraps, and the next
/// number stands where the next line does.
class ScriptLineNumbers extends CustomPainter {
  ScriptLineNumbers({
    required this.text,
    required this.style,
    required this.numberColor,
    required this.textWidth,
    required this.top,
    required this.scaler,
  });

  final String text;
  final TextStyle style;
  final Color numberColor;
  final double textWidth;
  final double top;
  final TextScaler scaler;

  /// What stands beside each row of the text as the field lays it out: a line's number, or
  /// nothing where a line goes on from the row above.
  @visibleForTesting
  List<String> rows() {
    final painter = _laid(TextSpan(text: text, style: style), textWidth);
    final out = <String>[];
    var line = 0;
    var starts = true;
    for (final row in painter.computeLineMetrics()) {
      out.add(starts ? '${++line}' : '');
      starts = row.hardBreak;
    }
    painter.dispose();
    return out.isEmpty ? ['1'] : out;
  }

  TextPainter _laid(TextSpan span, double width, {TextAlign align = TextAlign.left, bool fill = false}) => TextPainter(
        text: span,
        textAlign: align,
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        strutStyle: codeStrut(style),
      )..layout(minWidth: fill ? width : 0, maxWidth: width < 1 ? 1 : width);

  @override
  void paint(Canvas canvas, Size size) {
    // One text of as many rows as the code has, so that each number is level with its line.
    final numbers = _laid(TextSpan(text: rows().join('\n'), style: style.copyWith(color: numberColor)), size.width - 12,
        align: TextAlign.right, fill: true);
    numbers.paint(canvas, Offset(0, top));
    numbers.dispose();
  }

  @override
  bool shouldRepaint(ScriptLineNumbers old) =>
      old.text != text ||
      old.textWidth != textWidth ||
      old.numberColor != numberColor ||
      old.scaler != scaler ||
      old.style != style;
}
