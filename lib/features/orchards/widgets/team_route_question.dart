import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/orchards/rules/route_authors.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_text.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/logger.dart';

/// Answers the sessions' questions before a team key's password goes along a
/// route someone who may not see it chose ([teamRouteRequestProvider]), on
/// screen, in the context [navigator] gives (the app's navigator). Call it
/// from a build: the app's root does.
void answerTeamRouteRequests(WidgetRef ref, BuildContext? Function() navigator) {
  ref.listen<TeamRouteRequest?>(teamRouteRequestProvider, (_, request) {
    if (request == null || !request.isOpen) return;
    unawaited(_answer(navigator(), ref, request));
  });
}

Future<void> _answer(BuildContext? context, WidgetRef ref, TeamRouteRequest request) async {
  try {
    if (context == null || !context.mounted || ref.read(isAppLockedProvider)) {
      request.reply(false);
      return;
    }
    request.reply(await showTeamRouteQuestion(context, request) ?? false);
  } catch (e) {
    AppLogger.warning('Orchards: a question about where a password goes was not shown ($e)');
    request.reply(false);
  }
}

/// Whether the password [request] is about may go; null or false when not.
/// It closes once [request] is answered some other way (nobody answered in
/// time). Nothing is chosen for the keyboard: it comes up over a terminal.
Future<bool?> showTeamRouteQuestion(BuildContext context, TeamRouteRequest request) {
  final l10n = AppLocalizations.of(context)!;
  String line(RouteSetter s) {
    final host = Redactable.host(s.hostLabel).display;
    final at = s.at;
    if (at == null) return l10n.teamRouteLineNoDate(host, s.byName);
    return l10n.teamRouteLine(host, s.byName, DateFormat.yMMMd(l10n.localeName).add_Hm().formatPlain(at.toLocal()));
  }

  final destination = Redactable.host(request.destination).display;
  final key = request.key;
  return ZestDialogShell.showModal<bool>(
    context,
    size: ZestModalSize.standard,
    tone: ZestDialogTone.warning,
    icon: LucideIcons.shieldAlert,
    title: key ? l10n.teamRouteKeyTitle : l10n.teamRouteTitle,
    subtitle: key
        ? l10n.teamRouteKeyBody(request.vaultName, destination)
        : l10n.teamRouteBody(request.vaultName, destination),
    body: _ClosesWhenAnswered(
      request: request,
      child: Column(
        key: const ValueKey('team-route-setters'),
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in request.setters)
            Padding(padding: const EdgeInsets.only(bottom: 6), child: SelectableText(line(s))),
          const SizedBox(height: 6),
          ZestCallout(key ? l10n.teamRouteKeyHint : l10n.teamRouteHint),
        ],
      ),
    ),
    primaryAction: (
      label: key ? l10n.teamRouteKeySignIn : l10n.teamRouteSend,
      onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
      icon: key ? LucideIcons.keyRound : LucideIcons.send,
    ),
    secondaryAction: (
      label: key ? l10n.teamRouteKeyDontSignIn : l10n.teamRouteDontSend,
      onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
    ),
  );
}

/// Takes the dialog it is in off the screen once [request] has its answer
/// from anywhere but the dialog's own buttons.
class _ClosesWhenAnswered extends StatefulWidget {
  const _ClosesWhenAnswered({required this.request, required this.child});

  final TeamRouteRequest request;
  final Widget child;

  @override
  State<_ClosesWhenAnswered> createState() => _ClosesWhenAnsweredState();
}

class _ClosesWhenAnsweredState extends State<_ClosesWhenAnswered> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.request.answer.then((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      final navigator = route.navigator!;
      route.isCurrent ? navigator.pop() : navigator.removeRoute(route);
    }));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
