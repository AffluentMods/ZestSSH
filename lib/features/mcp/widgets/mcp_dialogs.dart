import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/features/mcp/command_host_parts.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show McpCaller;
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/widgets/mcp_question_dialog.dart';
import 'package:zestssh/features/scripting/widgets/script_dialogs.dart' show showScriptCommandQuestion, showScriptPlan;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// Answers the MCP server's questions on screen, in the context [navigator]
/// gives (the app's navigator), bringing the window forward first: the
/// person is likely in their AI app's window when it asks. Call it from a
/// build: the app's root does.
///
/// The in-app AI's questions of one Allow or Deny are answered on its tool cards while its panel is
/// on screen ([inAppQuestionsShownProvider]); one still open when the last panel goes is put here.
///
/// Another AI app's question waits in the AI room (5.2) while one is on screen and ZestSSH's window is
/// the one in front ([roomQuestionsShownProvider]): the person answers it with Review, in this same
/// dialog ([reviewMcpRequest]). With the window behind another, or once the last room goes, the
/// dialog comes up at once, as before.
///
/// While the in-app AI's panel is in a window of its own (5.3, [mcpQuestionWindowProvider]), every
/// question is that window's: one waits in its room while that window is the one in front, and a
/// dialog comes up there, that window brought forward, never in the main window.
void answerMcpRequests(WidgetRef ref, BuildContext? Function() navigator) {
  Future<void> answer(McpRequest request) {
    final away = ref.read(mcpQuestionWindowProvider);
    if (away == null) return _answer(navigator(), request);
    return _answer(away.context(), request, forward: away.forward);
  }

  ref.listen<McpRequest?>(mcpRequestProvider, (_, request) {
    if (request == null || !request.isOpen) return;
    if (inlineQuestion(request) && ref.read(inAppQuestionsShownProvider) > 0) return;
    if (roomQuestion(request) && ref.read(roomQuestionsShownProvider) > 0) {
      final Future<bool> Function() focused =
          ref.read(mcpQuestionWindowProvider)?.focused ?? ref.read(mcpWindowFocusedProvider);
      unawaited(() async {
        if (await focused()) return;
        if (request.isOpen) await answer(request);
      }());
      return;
    }
    unawaited(answer(request));
  });
  ref.listen<int>(inAppQuestionsShownProvider, (before, now) {
    if (now > 0 || (before ?? 0) == 0) return;
    final request = ref.read(mcpRequestProvider);
    if (request != null && request.isOpen && inlineQuestion(request)) unawaited(answer(request));
  });
  ref.listen<int>(roomQuestionsShownProvider, (before, now) {
    if (now > 0 || (before ?? 0) == 0) return;
    final request = ref.read(mcpRequestProvider);
    if (request != null && request.isOpen && roomQuestion(request)) unawaited(answer(request));
  });
}

/// The in-app AI's panel's window of its own while it is open (5.3, set by it): where questions are
/// answered meanwhile ([context]), whether it is the window in front ([focused]), and how it is
/// brought forward ([forward]).
typedef McpQuestionWindow = ({
  BuildContext? Function() context,
  Future<bool> Function() focused,
  Future<void> Function() forward,
});

final mcpQuestionWindowProvider = StateProvider<McpQuestionWindow?>((ref) => null);

/// Whether ZestSSH's window is the one in front (a computer). A phone or tablet, or a window that
/// cannot say, counts as not: its questions come up as dialogs.
final mcpWindowFocusedProvider = Provider<Future<bool> Function()>((ref) => () async {
      if (!isDesktopPlatform) return false;
      try {
        return await windowManager.isFocused();
      } catch (_) {
        return false;
      }
    });

/// Brings ZestSSH's window forward before a question's dialog (a computer): the person is likely in
/// their AI app's window when it asks. Replaced in tests, where there is no window to bring.
@visibleForTesting
Future<void> Function() mcpBringWindowForward = () async {
  if (!isDesktopPlatform) return;
  try {
    await windowManager.show();
    await windowManager.focus();
  } catch (_) {}
};

/// The questions on screen in a dialog now: none is put up twice (Review pressed again, or the last
/// room closing while its question is in a dialog already).
final _inDialog = Set<McpRequest>.identity();

/// The AI room's Review: [request] in its dialog, as any question is answered.
/// The window the room is in is the one the person pressed Review in: nothing is brought forward
/// (the main window would be, over the AI panel's window of its own).
Future<void> reviewMcpRequest(BuildContext context, McpRequest request) =>
    _answer(context, request, forward: () async {});

Future<void> _answer(BuildContext? context, McpRequest request, {Future<void> Function()? forward}) async {
  if (!_inDialog.add(request)) return;
  try {
    if (context == null || !context.mounted) {
      request.reply(false);
      return;
    }
    await (forward ?? mcpBringWindowForward)();
    if (!context.mounted) {
      request.reply(false);
      return;
    }
    request.reply(await showMcpRequest(context, request) ?? false);
  } catch (e) {
    AppLogger.warning('MCP: a question was not shown (${errorKind(e)})');
    request.reply(false);
  } finally {
    _inDialog.remove(request);
  }
}

/// Who asks, as a question names them: the person's own name for the app (its token's label), with
/// what the app says it is after it, in words that say whose word that is ("Claude Desktop on this PC
/// (says it is Claude Code)"); the in-app AI under its own name; an app with neither a label nor a
/// name as an AI app.
String mcpAppShown(AppLocalizations l10n, McpCaller caller) {
  final label = caller.label?.trim();
  final given = caller.givenName;
  if (!caller.inApp && label != null && label.isNotEmpty && given != null) return l10n.mcpAppSaysItIs(label, given);
  return caller.shownName ?? l10n.mcpUnknownApp;
}

/// The question [request] asks, as a dialog: true when allowed. Enter does
/// not allow it (the confirm button is not focused): an AI app's command is
/// allowed by a click or a deliberate Tab. The dialog closes by itself (null)
/// once the question is taken back: no answer in time, the AI app gave up on
/// its call, or AI apps were turned off, so nobody allows what nothing waits
/// for any more.
///
/// Opening a host, reading a terminal, running a command and reading a script are one dialog
/// ([McpQuestionDialog], 5.5): who asks by its mark and the person's name for it, where, and the
/// command as it will be typed.
Future<bool?> showMcpRequest(BuildContext context, McpRequest request) {
  final l10n = AppLocalizations.of(context)!;
  return switch (request) {
    McpOpenRequest() ||
    McpReadRequest() ||
    McpRunRequest() ||
    McpReadScriptRequest() =>
      McpQuestionDialog.show(context, request),
    // A script an AI app chose (5.0, step 5): its plan as any run shows it, under who asks and
    // which script; then each of its questions as any run asks it.
    McpScriptPlanRequest r => showScriptPlan(context, r.plan,
        closeWhen: request.answer,
        meantFor: r.meantFor,
        askedBy: mcpAppShown(l10n, request.caller),
        scriptName: r.scriptName),
    McpScriptQuestionRequest r =>
      showScriptCommandQuestion(context, r.question, askedBy: mcpAppShown(l10n, request.caller)),
  };
}

/// Who asks, as a question's heading names them (5.5): the person's own name for the app alone,
/// where it has one; what the app says it is where it has none; the in-app AI under its own name;
/// an app with neither as an AI app. What a labelled app says it is goes in a line of its own
/// under the heading ([mcpAppSaysOf]), never into the name.
String mcpAppHeading(AppLocalizations l10n, McpCaller caller) {
  if (caller.inApp) return caller.shownName ?? l10n.mcpUnknownApp;
  final label = caller.label?.trim() ?? '';
  if (label.isEmpty) return caller.shownName ?? l10n.mcpUnknownApp;
  // (An app labelled as the in-app AI is called is still shown as another app.)
  return McpCaller(label: label).shownName ?? label;
}

/// What a labelled app says it is, where that differs from the person's name for it: hearsay, shown
/// in a quiet line under the heading ("It says it is claude-code"). Null where it says nothing, says
/// the same, or has no label (its own word is then the heading, there being no other).
String? mcpAppSaysOf(McpCaller caller) {
  if (caller.inApp) return null;
  final label = caller.label?.trim() ?? '';
  final given = caller.givenName;
  if (label.isEmpty || given == null || given.trim().toLowerCase() == label.toLowerCase()) return null;
  return given;
}

/// [command] in the pieces its box draws: [mcpCommandPieces] of it, each with whether it lies in a
/// part the host fills in when the command runs ([hostFilledParts]; none where [marked] is false).
List<({String text, bool code, bool filled})> mcpCommandSpans(String command, {required bool marked}) {
  final out = <({String text, bool code, bool filled})>[];
  void add(String part, bool filled) {
    for (final (text, code) in mcpCommandPieces(part)) {
      out.add((text: text, code: code, filled: filled));
    }
  }

  var from = 0;
  for (final part in marked ? hostFilledParts(command) : const <HostFilledPart>[]) {
    if (part.start > from) add(command.substring(from, part.start), false);
    add(command.substring(part.start, part.end), true);
    from = part.end;
  }
  if (from < command.length) add(command.substring(from), false);
  return out;
}

/// A command this long (in characters) has its length shown over it.
const kMcpLongCommand = 200;

/// Characters a command may still hold (spacing, control and format
/// characters are refused before it is asked about) that would show as
/// nothing, or as part of the character before: combining marks, variation
/// selectors, letters drawn blank (the Hangul fillers, the blank Braille
/// pattern), private and unassigned ones.
final _unseen = RegExp(r'[\p{M}\p{Co}\p{Cn}ᅟᅠㅤﾠ⠀]', unicode: true);

/// [command] in pieces as the question shows it: the text as it is, and
/// each character of [_unseen] as its code (`U+3164`, the piece's second
/// field true), so that what is read is all that runs.
List<(String, bool)> mcpCommandPieces(String command) {
  final out = <(String, bool)>[];
  var from = 0;
  for (final m in _unseen.allMatches(command)) {
    if (m.start > from) out.add((command.substring(from, m.start), false));
    final code = m.group(0)!.runes.first.toRadixString(16).toUpperCase().padLeft(4, '0');
    out.add(('U+$code', true));
    from = m.end;
  }
  if (from < command.length) out.add((command.substring(from), false));
  return out;
}

/// The command an AI app asks to run, as it must be read: in the terminal's
/// font, in a box of a bounded height that scrolls (its scrollbar always
/// showing, so a command taller than the box says so), with [_unseen]
/// characters written as their codes and, for a long one, its length. The text can be selected.
///
/// Nothing is drawn in the box but the command: no prompt sign, no line number. What is read is
/// all that runs.
///
/// With [filledBy] (the host's name: the question an AI app's command waits on, and the in-app AI's
/// card), the parts the host's shell fills in as the command runs ([hostFilledParts]) are drawn
/// marked, tinted and underlined, and a line under the box says the host fills them in and that
/// ZestSSH cannot show what they become. A script's commands are not marked: they are the
/// person's own.
class McpCommandBox extends StatefulWidget {
  const McpCommandBox(this.command, {super.key, this.filledBy});

  final String command;

  /// The host that fills in the marked parts; null: nothing is marked.
  final String? filledBy;

  @override
  State<McpCommandBox> createState() => _McpCommandBoxState();
}

class _McpCommandBoxState extends State<McpCommandBox> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final ground = AppColors.v3Background;
    final style = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.55, color: AppColors.v3TextPrimary);
    final codeStyle = style.copyWith(
      color: AppColors.v3TextSecondary,
      backgroundColor: AppColors.v3BorderSubtle,
      fontWeight: FontWeight.w700,
    );
    // A part the host fills in: the warning colour behind it and a line under it, so it is not
    // told by colour alone.
    final amber = AppColors.v3Warning;
    final filledStyle = TextStyle(
      backgroundColor: amber.withValues(alpha: 0.20),
      decoration: TextDecoration.underline,
      decorationColor: ZestColors.inkOn(amber, ground),
      decorationThickness: 1.5,
    );
    final spans = mcpCommandSpans(widget.command, marked: widget.filledBy != null);
    final anyFilled = spans.any((s) => s.filled);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.command.length > kMcpLongCommand) ...[
          Text(
            l10n.mcpRunLength(widget.command.length),
            key: const ValueKey('mcp-command-length'),
            style: TextStyle(fontFamily: 'GeistSans', fontSize: 12, color: AppColors.v3TextTertiary),
          ),
          const SizedBox(height: 6),
        ],
        Container(
          key: const ValueKey('mcp-command'),
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 168),
          decoration: BoxDecoration(
            color: ground,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.v3BorderDefault),
          ),
          child: Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsetsDirectional.fromSTEB(14, 11, 16, 11),
              child: SelectionArea(
                // A command reads from the left in every language.
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text.rich(
                      TextSpan(children: [
                        for (final s in spans)
                          TextSpan(
                            text: s.code ? ' ${s.text} ' : s.text,
                            style: s.code
                                ? (s.filled ? codeStyle.merge(filledStyle) : codeStyle)
                                : (s.filled ? filledStyle : null),
                          ),
                      ]),
                      style: style,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (anyFilled) ...[
          const SizedBox(height: 8),
          Row(
            key: const ValueKey('mcp-command-filled'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1.5),
                child: Icon(LucideIcons.alertTriangle, size: 14, color: ZestColors.inkOn(amber, AppColors.v3Elevated)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.mcpRunFilledByHost(widget.filledBy!),
                  style:
                      TextStyle(fontFamily: 'GeistSans', fontSize: 12, height: 1.45, color: AppColors.v3TextSecondary),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
