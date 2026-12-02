import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/button_bar.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';

/// The person's button bars (their Tree's, whichever space is on screen), by
/// id, each with its buttons; none while ZestSSH is locked.
final buttonBarsProvider = StreamProvider<Map<String, List<BarButton>>>((ref) {
  if (!ref.watch(dbReadyProvider)) return Stream.value(const {});
  return ref
      .watch(treeDatabaseProvider)
      .buttonBarsDao
      .watchAll()
      .map((rows) => {for (final r in rows) r.id: decodeButtons(r.buttons)});
});

/// Writes and deletes bars, in the Tree's database (a bar is the person's, as
/// a snippet is). Every write syncs as snippets do.
class ButtonBarStore {
  ButtonBarStore(this._db);

  final AppDatabase _db;

  Future<List<BarButton>> buttonsOf(ButtonBarScope scope) async =>
      decodeButtons((await _db.buttonBarsDao.getById(scope.id))?.buttons);

  Future<void> save(ButtonBarScope scope, List<BarButton> buttons) =>
      _db.buttonBarsDao.put(scope.id, encodeButtons(buttons));

  /// The bar of a host or a group goes, and its sessions show the next one
  /// (the group's, the default bar). The default bar is emptied instead.
  Future<void> remove(ButtonBarScope scope) => scope == ButtonBarScope.defaultBar
      ? _db.buttonBarsDao.put(scope.id, encodeButtons(const []))
      : _db.buttonBarsDao.deleteBar(scope.id);

  /// Adds [button] at the end of the bar of [scope] (made where it is not).
  Future<void> add(ButtonBarScope scope, BarButton button) async {
    final buttons = [...await buttonsOf(scope)];
    if (buttons.length >= kButtonBarMax) return;
    await save(scope, [...buttons, button]);
  }

  /// Writes [button] over the one of its id in the bar of [scope].
  Future<void> replace(ButtonBarScope scope, BarButton button) async {
    final buttons = [for (final b in await buttonsOf(scope)) b.id == button.id ? button : b];
    await save(scope, buttons);
  }

  /// Takes the button [buttonId] out of the bar of [scope].
  Future<void> delete(ButtonBarScope scope, String buttonId) async {
    final buttons = [for (final b in await buttonsOf(scope)) if (b.id != buttonId) b];
    await save(scope, buttons);
  }
}

final buttonBarStoreProvider = Provider<ButtonBarStore>((ref) => ButtonBarStore(ref.watch(treeDatabaseProvider)));

/// The bar a session shows: whose it is (null where the person has none),
/// and its buttons.
typedef SessionButtonBar = ({ButtonBarScope? scope, List<BarButton> buttons, String? connectionId, String? groupId});

/// The bar the session [sessionId] shows ([barScopeFor]): its host's, else
/// its group's, else the default bar.
final sessionButtonBarProvider = Provider.family<SessionButtonBar, String>((ref, sessionId) {
  final bars = ref.watch(buttonBarsProvider).valueOrNull ?? const <String, List<BarButton>>{};
  final connectionId = ref.watch(activeSessionsProvider.select((m) => m[sessionId]?.connectionId));
  String? groupId;
  if (connectionId != null && ref.watch(dbReadyProvider)) {
    groupId = ref.watch(allConnectionsProvider.select((v) {
      for (final c in v.valueOrNull ?? const <Connection>[]) {
        if (c.id == connectionId) return c.groupId;
      }
      return null;
    }));
  }
  final scope = barScopeFor(bars, connectionId: connectionId, groupId: groupId);
  return (
    scope: scope,
    buttons: scope == null ? const <BarButton>[] : bars[scope.id] ?? const <BarButton>[],
    connectionId: connectionId,
    groupId: groupId,
  );
});

/// Whether a computer shows the bar under the session's header: null (as it
/// was never chosen), shown where the bar has buttons; true or false as the
/// person chose in the session's menu, the palette or View. This device's
/// (`button_bar_shown`), as the window's layout is.
final buttonBarShownProvider = StateNotifierProvider<ButtonBarShownNotifier, bool?>(
  (ref) => ButtonBarShownNotifier(ref.read(sharedPreferencesProvider)),
);

class ButtonBarShownNotifier extends StateNotifier<bool?> {
  ButtonBarShownNotifier(this._prefs) : super(_prefs.getBool(kKey));

  final SharedPreferences _prefs;

  static const kKey = 'button_bar_shown';

  void set(bool shown) {
    state = shown;
    _prefs.setBool(kKey, shown);
  }
}

/// Whether the bar shows, by [chosen] ([buttonBarShownProvider]) and whether
/// the bar has buttons.
bool buttonBarShows(bool? chosen, {required bool hasButtons}) => chosen ?? hasButtons;

/// What calls one of the app's own actions for a button or a key: the screen
/// in front adds its handler as it comes up (a computer's shell, a phone's
/// terminal), and takes it away as it goes. A terminal's handler acts on its
/// own session and says which ([add]'s `session`); the shell's acts on any.
/// False where none takes the action.
class AppActionRunner {
  final List<({bool Function(ShortcutAction action) handler, String Function()? session})> _handlers = [];

  /// [session]: the session [handler] acts on, read when an action comes (a
  /// screen can be handed another); none for one that acts on any.
  void add(bool Function(ShortcutAction action) handler, {String Function()? session}) =>
      _handlers.add((handler: handler, session: session));

  void remove(bool Function(ShortcutAction action) handler) => _handlers.removeWhere((h) => h.handler == handler);

  /// Runs [action]. For [sessionId] (a button of that session's bar), only a
  /// handler of that session or of any answers, from the last added until one
  /// takes it: with two panes up (a tablet's split view), the other pane's
  /// screen, added last, took the action and did it to its own session (Paste
  /// typed into the other host, Disconnect ended the other session). With no
  /// session, the last added answers.
  bool run(ShortcutAction action, {String? sessionId}) {
    if (sessionId == null) return _handlers.isNotEmpty && _handlers.last.handler(action);
    for (final h in _handlers.reversed.toList()) {
      final own = h.session?.call();
      if (own != null && own != sessionId) continue;
      if (h.handler(action)) return true;
    }
    return false;
  }
}

final appActionRunnerProvider = Provider<AppActionRunner>((ref) => AppActionRunner());

/// What runs an action for a session shown in a terminal window of its own
/// (a button of its bar, a key that sends, pressed there): the computer's
/// shell in the main window, which has the screen its questions open on
/// (runZestAction). It tells [onRefused] why where nothing ran, which
/// answers whether the window still takes that (false once the window was
/// told a question is open in the main window: the main window says it
/// then). Null while no shell is up.
class SessionActionRunner {
  Future<bool> Function(ZestAction action, String sessionId, bool Function(String why) onRefused)? handler;

  /// Sends files to the server of the session [sessionId], as a drop on its
  /// terminal, Send a file or a pasted image does in the main window: the
  /// files at [paths] (dropped on the window's terminal), the image on the
  /// clipboard ([image]), or files picked now (neither). [say] has what
  /// there is to say of it.
  Future<void> Function(String sessionId,
      {List<String>? paths, bool image, required void Function(String text) say})? sendFiles;

  /// Speech to text for the session [sessionId], started or stopped as its
  /// key does it in the main window (Squeezed's question first where the
  /// account has not got it). [say] has why not, where it cannot.
  Future<void> Function(String sessionId, {required void Function(String text) say})? dictate;
}

final sessionActionRunnerProvider = Provider<SessionActionRunner>((ref) => SessionActionRunner());
