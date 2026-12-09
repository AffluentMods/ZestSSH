import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show McpCaller;
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/scripting/widgets/script_dialogs.dart' show showScriptCommandQuestion, showScriptPlan;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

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
Future<bool?> showMcpRequest(BuildContext context, McpRequest request) {
  final l10n = AppLocalizations.of(context)!;
  final app = mcpAppShown(l10n, request.caller);
  return switch (request) {
    McpOpenRequest r => ZestConfirmDialog.show(
        context,
        tone: ZestDialogTone.neutral,
        icon: LucideIcons.bot,
        title: l10n.mcpOpenTitle(app, r.hostName),
        body: l10n.mcpOpenBody,
        confirmLabel: l10n.mcpOpenAllow,
        cancelLabel: l10n.mcpDeny,
        autofocusConfirm: false,
        closeWhen: request.answer,
      ),
    McpReadRequest r => ZestConfirmDialog.show(
        context,
        tone: ZestDialogTone.neutral,
        icon: LucideIcons.bot,
        title: l10n.mcpReadTitle(app),
        body: l10n.mcpReadBody(r.hostName),
        confirmLabel: l10n.mcpReadAllow,
        cancelLabel: l10n.mcpDeny,
        autofocusConfirm: false,
        closeWhen: request.answer,
      ),
    McpRunRequest r => ZestConfirmDialog.show(
        context,
        tone: r.dangers.isEmpty ? ZestDialogTone.neutral : ZestDialogTone.warning,
        icon: LucideIcons.bot,
        title: l10n.mcpRunTitle(app),
        body: l10n.mcpRunBody(r.hostName),
        // The warning first: under a long command it was scrolled away.
        warning: r.dangers.isEmpty ? null : l10n.mcpRunDanger,
        warningFirst: true,
        detail: McpCommandBox(r.command),
        confirmLabel: l10n.mcpRunAllow,
        cancelLabel: l10n.mcpDeny,
        autofocusConfirm: false,
        closeWhen: request.answer,
      ),
    // A script an AI app chose (5.0, step 5): its plan as any run shows it, under who asks and
    // which script; then each of its questions as any run asks it.
    McpScriptPlanRequest r =>
      showScriptPlan(context, r.plan, closeWhen: request.answer, meantFor: r.meantFor, askedBy: app, scriptName: r.scriptName),
    McpScriptQuestionRequest r => showScriptCommandQuestion(context, r.question, askedBy: app),
    McpReadScriptRequest r => ZestConfirmDialog.show(
        context,
        tone: ZestDialogTone.neutral,
        icon: LucideIcons.bot,
        title: l10n.mcpReadScriptTitle(app, r.scriptName),
        body: l10n.mcpReadScriptWhole(app),
        confirmLabel: l10n.mcpReadAllow,
        cancelLabel: l10n.mcpDeny,
        autofocusConfirm: false,
        closeWhen: request.answer,
      ),
  };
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
/// characters written as their codes and, for a long one, its length.
class McpCommandBox extends StatefulWidget {
  const McpCommandBox(this.command, {super.key});

  final String command;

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
    final style = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, height: 1.45, color: AppColors.v3TextPrimary);
    final codeStyle = style.copyWith(
      color: AppColors.v3TextSecondary,
      backgroundColor: AppColors.v3BorderSubtle,
      fontWeight: FontWeight.w700,
    );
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
          const SizedBox(height: 4),
        ],
        Container(
          key: const ValueKey('mcp-command'),
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 168),
          decoration: BoxDecoration(
            color: AppColors.v3Background,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.v3BorderSubtle),
          ),
          child: Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
              child: Text.rich(
                TextSpan(children: [
                  for (final (text, code) in mcpCommandPieces(widget.command))
                    TextSpan(text: code ? ' $text ' : text, style: code ? codeStyle : null),
                ]),
                style: style,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
