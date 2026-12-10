import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/widgets/mcp_app_mark.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show mcpAppShown, reviewMcpRequest;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_ago.dart' show timeLeftWords;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';

/// Another AI app's question waiting for the person, at the top of the AI room (5.2): who asks, what,
/// on which host, and the time left before it counts as no, with Review, which opens the question's
/// own dialog (the one it always had: the answer is only ever given there). Nothing while no such
/// question is open.
///
/// While it is on screen it counts in [roomQuestionsShownProvider], so such a question waits here
/// rather than coming up as a dialog over the person's work; when the last room goes, an open one
/// comes up as a dialog.
///
/// What it shows follows the dialogs: the question as it is, recording mode or not (a stand-in would
/// have the person allow what they never saw).
class AiRoomWaiting extends ConsumerStatefulWidget {
  const AiRoomWaiting({super.key});

  @override
  ConsumerState<AiRoomWaiting> createState() => _AiRoomWaitingState();
}

class _AiRoomWaitingState extends ConsumerState<AiRoomWaiting> with SingleTickerProviderStateMixin {
  late final StateController<int> _shown;
  late final AnimationController _pulse;
  Timer? _tick;

  /// When a question with no arrival time was first seen here: its time is counted from then.
  final _seen = Expando<DateTime>();

  @override
  void initState() {
    super.initState();
    _shown = ref.read(roomQuestionsShownProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) => _shown.state++);
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
    // The time left, said each second while a question waits.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final r = ref.read(mcpRequestProvider);
      if (mounted && r != null && r.isOpen && roomQuestion(r)) setState(() {});
    });
  }

  @override
  void dispose() {
    final shown = _shown;
    Future.microtask(() {
      try {
        shown.state--;
      } catch (_) {}
    });
    _tick?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  Duration _left(McpRequest r) {
    final from = r.caller.arrivedAt ?? (_seen[r] ??= DateTime.now());
    final left = from.add(kMcpRequestTimeout).difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// What is asked, in the words of its dialog's title, and the host where the title has none.
  (String, String?) _what(AppLocalizations l10n, McpRequest r, String app) => switch (r) {
        McpOpenRequest() => (l10n.mcpOpenTitle(app, r.hostName), null),
        McpReadRequest() => (l10n.mcpReadTitle(app), r.hostName),
        McpRunRequest() => (l10n.mcpRunTitle(app), r.hostName),
        McpScriptPlanRequest() => ('$app: ${l10n.scriptPlanTitle}', r.scriptName),
        McpScriptQuestionRequest() => (l10n.mcpRunTitle(app), r.hostName),
        McpReadScriptRequest() => (l10n.mcpReadScriptTitle(app, r.scriptName), null),
      };

  @override
  Widget build(BuildContext context) {
    final request = ref.watch(mcpRequestProvider);
    if (request == null || !request.isOpen || !roomQuestion(request)) {
      if (_pulse.isAnimating) _pulse.stop();
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context)!;
    // A slow pulse while a question waits, still where the system asks for less motion.
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _pulse.value = 1;
    } else if (!_pulse.isAnimating) {
      unawaited(_pulse.repeat(reverse: true));
    }
    final app = mcpAppShown(l10n, request.caller);
    final (title, detail) = _what(l10n, request, app);
    final command = request is McpRunRequest ? request.command.split('\n').first : null;
    return Container(
      key: const ValueKey('ai-room-waiting'),
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 2),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: AppColors.brandOrange.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.brandOrange.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              FadeTransition(
                opacity: Tween<double>(begin: 0.35, end: 1).animate(_pulse),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: AppColors.brandOrange, shape: BoxShape.circle),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.aiRoomWaiting,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.accentInk),
                ),
              ),
              Text(
                timeLeftWords(l10n, _left(request), seconds: true),
                key: const ValueKey('ai-room-waiting-left'),
                style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Who asks, by the mark of the person's own name for it (never the app's word).
              McpCallerMark(request.caller, size: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        key: const ValueKey('ai-room-waiting-title'),
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
                    if (detail != null)
                      Text(detail, style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary)),
                    if (command != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          command,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: AppColors.v3TextPrimary),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ZestButton(
                variant: ZestButtonVariant.primary,
                key: const ValueKey('ai-room-review'),
                label: l10n.aiRoomReview,
                onPressed: () => unawaited(reviewMcpRequest(context, request)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
