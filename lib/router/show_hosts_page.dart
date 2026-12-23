import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/utils/platform_utils.dart' show desktopShellInUse;

/// Asks a phone's Home for its list of hosts: read once, and cleared, by Home.
final hostsTabWanted = ValueNotifier<bool>(false);

/// Shows the list of hosts from wherever [context] is, in front of any window,
/// page or session: a computer's Hosts page, a phone's Hosts tab. ("Show its
/// hosts" and the team's count of hosts chose the page and left what covered
/// it in place, so nothing was seen to happen.)
void showHostsPage(BuildContext context) {
  final container = ProviderScope.containerOf(context, listen: false);
  final router = GoRouter.maybeOf(context);
  Navigator.of(context, rootNavigator: true).popUntil((route) => route is! PopupRoute);
  if (desktopShellInUse) {
    container.read(v3ActiveSessionTabProvider.notifier).state = null;
    container.read(activeSidebarNavProvider.notifier).state = NavSection.hosts;
    container.read(workTabsProvider.notifier).clearActiveTab();
  } else {
    hostsTabWanted.value = true;
    router?.go(Routes.home);
  }
}
