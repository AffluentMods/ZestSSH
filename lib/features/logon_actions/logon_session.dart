import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/logon_actions/logon_run.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/identity_providers.dart' show passwordInUseBy;
import 'package:zestssh/router/router.dart' show routerProvider;
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// What the strip of the session [sessionId] shows of its logon actions
/// (5.0); null where none run or ran there since it connected.
final logonRunViewProvider = StateProvider.family<LogonRunView?, String>((ref, sessionId) => null);

/// Asks whether a host's logon actions, which arrived from somewhere else,
/// may run on this device (5.0): true for yes. (A provider, so that a test can
/// answer in the person's place.)
typedef LogonActionsConfirm = Future<bool> Function(String hostLabel, LogonActions actions, {required bool telnet});

/// The question's lines, a step each, every character shown as what it is,
/// in [l10n]'s words.
List<String> logonActionsShown(AppLocalizations l10n, LogonActions actions) => actions.visibleSteps(
      wait: l10n.logonAskWait,
      send: l10n.logonAskSend,
      password: l10n.logonAskPassword,
      enter: l10n.logonStepEnter,
      andEnter: l10n.logonAskAndEnter,
    );

final logonActionsConfirmProvider = Provider<LogonActionsConfirm>((ref) {
  return (hostLabel, actions, {required telnet}) async {
    // Providers have no BuildContext of their own: the router's navigator
    // has one.
    final ctx = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    final l10n = AppLocalizations.of(ctx)!;
    final yes = await ZestConfirmDialog.show(
      ctx,
      tone: ZestDialogTone.warning,
      title: l10n.logonAskTitle,
      body: l10n.logonAskBody(hostLabel),
      bullets: logonActionsShown(l10n, actions),
      warning: telnet && actions.typesPasswords && actions.passwordsOverTelnet ? l10n.logonAskTelnet : null,
      confirmLabel: l10n.logonAskRun,
      // Enter, or what was being typed as it came up, answers nothing.
      autofocusConfirm: false,
    );
    return yes == true;
  };
});

/// The saved password of the person's own sign-in called [name] in [tree]
/// (their Personal space), as a logon action types it; with why not where
/// there is none: none by that name keeps one ([LogonPasswordTyped.missing]),
/// or more than one has that name ([LogonPasswordTyped.ambiguous]).
Future<({String? password, LogonPasswordTyped why})> logonPasswordOf(
    AppDatabase tree, IdentitySecretStore store, String name) async {
  final named = [
    for (final identity in await tree.identitiesDao.getAll())
      if (identity.label == name && passwordInUseBy(identity)) identity,
  ];
  if (named.isEmpty) return (password: null, why: LogonPasswordTyped.missing);
  if (named.length > 1) return (password: null, why: LogonPasswordTyped.ambiguous);
  try {
    final password = await store.read(named.single.id, IdentitySecret.password);
    if (password == null || password.isEmpty) return (password: null, why: LogonPasswordTyped.missing);
    return (password: password, why: LogonPasswordTyped.typed);
  } catch (_) {
    return (password: null, why: LogonPasswordTyped.missing);
  }
}
