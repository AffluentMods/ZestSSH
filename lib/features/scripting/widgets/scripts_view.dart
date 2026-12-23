import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart' show SavedScript, ScriptDraft;
import 'package:zestssh/database/daos/scripts_dao.dart' show ScriptsDao;
import 'package:zestssh/features/scripting/saved_scripts.dart' show scriptDraftWasRecorded;
import 'package:zestssh/features/scripting/script_api.dart' show scriptApiDeclarations;
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/script_password_note.dart';
import 'package:zestssh/features/scripting/script_service.dart';
import 'package:zestssh/features/scripting/widgets/script_code_field.dart';
import 'package:zestssh/features/scripting/widgets/script_run_panel.dart' show scriptEndedWords;
import 'package:zestssh/features/scripting/widgets/script_start_pane.dart';
import 'package:zestssh/features/scripting/widgets/vbscript_converter_dialog.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart' show treeDatabaseProvider;
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/edit_drafts.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_detail_scaffold.dart' show DiscardChoice, showZestDiscardDialog;
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_field.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';

/// What the Scripts page has open: a new script, a kept one, or an AI app's draft.
sealed class ScriptPick {
  const ScriptPick();
}

class NewScriptPick extends ScriptPick {
  const NewScriptPick({this.initialSource, this.initialName, this.template = false});

  /// One of the page's own scripts to start from: as it came, there is nothing of the person's in it.
  final bool template;
  final String? initialSource;
  final String? initialName;
  @override
  bool operator ==(Object other) =>
      other is NewScriptPick && other.initialSource == initialSource && other.initialName == initialName;
  @override
  int get hashCode => Object.hash(0, initialSource, initialName);
}

class KeptScriptPick extends ScriptPick {
  const KeptScriptPick(this.id);
  final String id;
  @override
  bool operator ==(Object other) => other is KeptScriptPick && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

class DraftScriptPick extends ScriptPick {
  const DraftScriptPick(this.id);
  final String id;
  @override
  bool operator ==(Object other) => other is DraftScriptPick && other.id == id;
  @override
  int get hashCode => Object.hash('draft', id);
}

/// A provider's `ref.read`, or a screen's.
typedef ScriptRead = T Function<T>(ProviderListenable<T> provider);

/// What the person chose where the script they are editing changed since they opened it.
enum _ChangedChoice { load, mine, cancel }

/// A script's form, as its editor holds it: the three texts, and the script or draft they were
/// filled from. It is held above the editor (the Scripts page, or the editor's own page), so the
/// same form is shown beside the list, on a page of its own, and again after the window was made
/// narrower or the page was away; and so the page can ask about unsaved text before it opens another.
///
/// What it was filled from is always a row read from the database by its id (never a list a
/// provider gave before a write), and after a save it is the row as it was just written: Run runs
/// that, and a second Save changes that one script.
class ScriptForm extends ChangeNotifier {
  ScriptForm(ScriptPick pick) : _pick = pick {
    loaded = pick is NewScriptPick;
    // A new script starts as the first script of the guide, in JavaScript,
    // or with converted code when opened from the VBScript converter (6.0 A8).
    if (pick is NewScriptPick && pick.initialSource != null && pick.initialSource!.isNotEmpty) {
      source.text = pick.initialSource!;
      if (pick.initialName != null && pick.initialName!.isNotEmpty) {
        name.text = pick.initialName!;
      }
    } else {
      source.text = scriptStarter(ScriptLanguage.javascript);
    }
    for (final c in [name, about, source]) {
      c.addListener(_typed);
    }
  }

  /// The form for [pick], filled at once from what the lists on screen hold of it (no empty frame
  /// where they have it), then from the database, which is what counts.
  factory ScriptForm.open(ScriptPick pick, ScriptRead read) {
    final form = ScriptForm(pick);
    if (pick is KeptScriptPick) {
      final row = (read(savedScriptsProvider).valueOrNull ?? const <SavedScript>[])
          .where((s) => s.id == pick.id)
          .firstOrNull;
      if (row != null) form.take(row);
    } else if (pick is DraftScriptPick) {
      final row =
          (read(scriptDraftsProvider).valueOrNull ?? const <ScriptDraft>[]).where((d) => d.id == pick.id).firstOrNull;
      if (row != null) form._takeDraft(row);
    }
    try {
      unawaited(form.refresh(read(treeDatabaseProvider).scriptsDao));
    } catch (_) {
      // No database (locked): nothing to open.
      form.missing = !form.loaded;
      form.loaded = true;
    }
    return form;
  }

  ScriptPick _pick;

  /// What it is the form of: a new script or a draft becomes the kept script once saved.
  ScriptPick get pick => _pick;

  final name = TextEditingController();
  final about = TextEditingController();
  final source = ScriptSourceController();

  /// The kept script it was filled from, as the database had it when it was last read or written.
  SavedScript? script;

  /// The draft it was filled from, until it is saved as a script.
  ScriptDraft? draft;

  /// Whether what [pick] names was read: nothing is editable before.
  bool loaded = false;

  /// What [pick] names is not there (deleted meanwhile): the editor closes.
  bool missing = false;

  /// A save is going.
  bool busy = false;

  /// The script as a sync or a restore changed it while this form held unsaved text of the one
  /// before: said in the editor, with Load, and asked about before a Save writes over it.
  SavedScript? changedSince;

  /// Its page went while the Scripts page no longer shows it: the page disposes it.
  bool abandoned = false;

  bool _gone = false;
  bool _dirtyWas = false;

  void _typed() {
    final now = dirty;
    if (now == _dirtyWas) return;
    _dirtyWas = now;
    notifyListeners();
  }

  static bool _isStarter(String text) =>
      text.trim().isEmpty || ScriptLanguage.values.any((l) => text.trim() == scriptStarter(l).trim());

  /// Whether it holds text that is not saved.
  bool get dirty {
    if (!loaded || missing) return false;
    final s = script;
    if (s != null) return !_formIs(s.name, s.description, s.source);
    final d = draft;
    if (d != null) return !_formIs(d.name, d.description, d.source);
    final p = _pick;
    if (p is NewScriptPick && p.template && _formIs(p.initialName ?? '', null, p.initialSource ?? '')) return false;
    return name.text.trim().isNotEmpty || about.text.trim().isNotEmpty || !_isStarter(source.text);
  }

  bool _formIs(String aName, String? aDescription, String aSource) =>
      name.text == aName && about.text == (aDescription ?? '') && source.text == aSource;

  static bool _sameText(SavedScript a, SavedScript b) =>
      a.name == b.name && a.description == b.description && a.source == b.source;

  void _fill(String aName, String? aDescription, String aSource) {
    // (A text that is already there is left alone: the caret stays where it is.)
    if (name.text != aName) name.text = aName;
    if (about.text != (aDescription ?? '')) about.text = aDescription ?? '';
    if (source.text != aSource) source.text = aSource;
  }

  /// Fills the form from [row]: it is the form of that kept script from here on, with nothing unsaved.
  void take(SavedScript row) {
    script = row;
    draft = null;
    _pick = KeptScriptPick(row.id);
    changedSince = null;
    loaded = true;
    missing = false;
    _fill(row.name, row.description, row.source);
    _dirtyWas = false;
    if (!_gone) notifyListeners();
  }

  void _takeDraft(ScriptDraft row) {
    draft = row;
    loaded = true;
    missing = false;
    _fill(row.name, row.description, row.source);
    _dirtyWas = false;
    if (!_gone) notifyListeners();
  }

  /// The kept script as the database has it [now]: a run's note on it is taken as it is; another
  /// text is loaded where nothing here is unsaved, and said ([changedSince]) where something is.
  void seen(SavedScript now) {
    final s = script;
    if (s == null || s.id != now.id || _gone) return;
    if (_sameText(now, s)) {
      script = now;
      return;
    }
    if (!dirty || _formIs(now.name, now.description, now.source)) {
      take(now);
      return;
    }
    changedSince = now;
    notifyListeners();
  }

  /// Reads what [pick] names from the database: the first fill of the form where the lists did not
  /// have it yet, and a look for a change since where they did.
  Future<void> refresh(ScriptsDao dao) async {
    final p = _pick;
    try {
      if (p is KeptScriptPick) {
        final row = await dao.getById(p.id);
        if (_gone) return;
        if (row == null) {
          if (!loaded || !dirty) missing = true;
        } else if (script == null) {
          take(row);
        } else {
          seen(row);
        }
      } else if (p is DraftScriptPick && draft == null) {
        final row = await dao.getDraft(p.id);
        if (_gone) return;
        if (row == null) {
          missing = true;
        } else {
          _takeDraft(row);
        }
      }
    } catch (_) {
      // The database closed meanwhile (ZestSSH locked): nothing to show.
      if (_gone) return;
      if (!loaded) missing = true;
    }
    loaded = true;
    notifyListeners();
  }

  /// Saves what the form holds (after the password note, where a line looks like one), and gives the
  /// script as it was written: its id, and its text as kept. Null where it was not saved. A script
  /// that changed since it was opened (a sync, a restore) is asked about first: load it, or save
  /// this text over it.
  Future<SavedScript?> save(BuildContext context, ScriptRead read) async {
    if (busy) return null;
    final l10n = AppLocalizations.of(context)!;
    final lines = scriptPasswordLines(source.text);
    if (lines.isNotEmpty) {
      final anyway = await ZestConfirmDialog.show(
        context,
        tone: ZestDialogTone.neutral,
        icon: LucideIcons.keyRound,
        title: l10n.scriptsPasswordTitle,
        body: l10n.scriptsPasswordBody(lines.join(', ')),
        confirmLabel: l10n.scriptsSaveAnyway,
      );
      if (anyway != true || !context.mounted || _gone) return null;
    }
    if (busy) return null;
    final store = ScriptStore(read);
    try {
      busy = true;
      notifyListeners();
      final dao = read(treeDatabaseProvider).scriptsDao;
      final String id;
      final wasDraft = draft;
      final was = script;
      if (wasDraft != null) {
        id = await store.keepDraft(wasDraft.id, name: name.text, source: source.text, description: about.text);
      } else if (was != null) {
        final now = await dao.getById(was.id);
        if (now == null) {
          // Deleted meanwhile (on another device): saving keeps it again.
          id = await store.add(name: name.text, source: source.text, description: about.text);
        } else {
          if (!_sameText(now, was) && !_formIs(now.name, now.description, now.source)) {
            if (!context.mounted) return null;
            final choice = await _askChanged(context);
            if (_gone) return null;
            if (choice == _ChangedChoice.load) take(now);
            if (choice != _ChangedChoice.mine) return null;
          }
          await store.change(now.id, name: name.text, source: source.text, description: about.text);
          id = now.id;
        }
      } else {
        id = await store.add(name: name.text, source: source.text, description: about.text);
      }
      final saved = await dao.getById(id);
      if (_gone) return saved;
      if (saved == null) return null;
      // (Its name and description are kept trimmed: the form shows them as kept.)
      take(saved);
      if (context.mounted) showTopSnackBar(context, l10n.scriptsSaved, isSuccess: true);
      return saved;
    } on ScriptsNeedSqueezed {
      if (context.mounted) await GoRouter.of(context).push<void>(Routes.upgrade);
      return null;
    } on ScriptCannotBeKept catch (e) {
      if (context.mounted) {
        showTopSnackBar(context, e.why == 'name' ? l10n.scriptsNameNeeded : l10n.scriptsSourceNeeded,
            isError: true, details: '$e');
      }
      return null;
    } finally {
      busy = false;
      if (!_gone) notifyListeners();
    }
  }

  static Future<_ChangedChoice> _askChanged(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    final choice = await showZestModal<_ChangedChoice>(
      context: context,
      size: ZestModalSize.compact,
      child: Builder(
        builder: (dialogContext) => ZestDialogShell(
          size: ZestModalSize.compact,
          tone: ZestDialogTone.neutral,
          title: l10n.scriptsChangedTitle,
          body: Text(
            l10n.scriptsChangedBody,
            style: TextStyle(color: ZestTokens.textSecondary, fontSize: 13, height: 1.45),
          ),
          primaryKey: const ValueKey('script-changed-load'),
          primaryAction: (
            label: l10n.scriptsChangedLoad,
            icon: null,
            onPressed: () => Navigator.of(dialogContext).pop(_ChangedChoice.load),
          ),
          secondaryAction: (
            label: l10n.cancel,
            onPressed: () => Navigator.of(dialogContext).pop(_ChangedChoice.cancel),
          ),
          tertiaryKey: const ValueKey('script-changed-mine'),
          tertiaryDanger: true,
          tertiaryAction: (
            label: l10n.scriptsChangedSaveMine,
            onPressed: () => Navigator.of(dialogContext).pop(_ChangedChoice.mine),
          ),
        ),
      ),
    );
    return choice ?? _ChangedChoice.cancel;
  }

  /// True to go on (to another script, back, away), false to stay: with unsaved text the app's
  /// discard question is asked first, and Save there goes on only where the save went through.
  Future<bool> confirmDiscardIfDirty(BuildContext context, ScriptRead read) async {
    if (!dirty) return true;
    switch (await showZestDiscardDialog(context)) {
      case DiscardChoice.cancel:
        return false;
      case DiscardChoice.discard:
        return true;
      case DiscardChoice.save:
        if (!context.mounted) return false;
        return await save(context, read) != null;
    }
  }

  @override
  void dispose() {
    if (_gone) return;
    _gone = true;
    name.dispose();
    about.dispose();
    source.dispose();
    super.dispose();
  }
}

/// The Scripts editor's unsaved text while its page is away ([EditDrafts]): the form itself, by
/// what it is the form of. In memory only; a change of profile lets it go.
final scriptEditsKeptProvider = editDraftsProvider<ScriptForm>(onForget: (form) => form.dispose());

String _keptKey(ScriptPick pick) => switch (pick) {
      NewScriptPick() => '__new__',
      KeptScriptPick(:final id) => 'script:$id',
      DraftScriptPick(:final id) => 'draft:$id',
    };

/// The Scripts page, first version (5.0, queue item 8), from the app's own patterns (the Snippets
/// and Automation pages): the drafts AI apps proposed, then the person's scripts, each with Run; New
/// script. On a wide screen the editor is beside the list; on a narrower one it is a page of its own.
/// A draft never runs: it is read, then kept as a script (ScriptStore.keepDraft) or deleted (a
/// security review). A script with a line that looks like a password gets a note as it is
/// saved (C1).
///
/// The editor's form is the page's ([ScriptForm]): opening another script, or a new one, asks about
/// unsaved text first; a window made narrower keeps the form behind the list; a page that goes
/// (a terminal shown in its place) keeps unsaved text for when it comes back; and a change of
/// profile closes what was open, which was the profile before's.
class ScriptsView extends ConsumerStatefulWidget {
  const ScriptsView({super.key});

  /// The width from which the editor is beside the list.
  static const wideFrom = 860.0;

  @override
  ConsumerState<ScriptsView> createState() => _ScriptsViewState();
}

class _ScriptsViewState extends ConsumerState<ScriptsView> with KeepsEditDrafts<ScriptsView, ScriptForm> {
  ScriptForm? _form;
  bool _wide = false;

  /// The editor's page on a narrower screen, while it is up.
  Route<void>? _page;
  NavigatorState? _pageNavigator;

  @override
  void initState() {
    super.initState();
    // Unsaved text kept as the page went: the same form again. A change of profile builds the
    // drafts anew, empty, and what is open here closes.
    final kept = takeEditDraft(scriptEditsKeptProvider, onRenewed: _forget);
    if (kept != null) {
      _form = kept..addListener(_formChanged);
      try {
        unawaited(kept.refresh(ref.read(treeDatabaseProvider).scriptsDao));
      } catch (_) {/* locked: it stays as it was kept */}
    }
  }

  @override
  void dispose() {
    final form = _form;
    if (form != null) {
      form.removeListener(_formChanged);
      if (_page != null) {
        // Its page is still up, and has it.
        form.abandoned = true;
      } else if (!(form.dirty && keepEditDraft(_keptKey(form.pick), form))) {
        form.dispose();
      }
    }
    super.dispose();
  }

  void _formChanged() {
    if (mounted) setState(() {});
  }

  /// Shows [next] in the place of the form that was open, which is let go once nothing draws it.
  void _show(ScriptForm? next) {
    final was = _form;
    if (identical(was, next)) return;
    was?.removeListener(_formChanged);
    next?.addListener(_formChanged);
    setState(() => _form = next);
    if (was != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => was.dispose());
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  void _closePage() {
    final page = _page, navigator = _pageNavigator;
    _page = null;
    _pageNavigator = null;
    if (page != null && navigator != null && navigator.mounted && page.isActive) navigator.removeRoute(page);
  }

  /// A change of profile: what was open was the profile before's.
  void _forget() {
    _closePage();
    _show(null);
  }

  Future<void> _open(ScriptPick pick) async {
    final form = _form;
    if (form != null && form.pick == pick) {
      // On a narrower screen it is open behind the list: its page again, as it was left.
      if (!_wide) await _showPage(form);
      return;
    }
    if (form != null && !await form.confirmDiscardIfDirty(context, ref.read)) return;
    if (!mounted) return;
    final next = ScriptForm.open(pick, ref.read);
    _show(next);
    if (!_wide) await _showPage(next);
  }

  Future<void> _showPage(ScriptForm form) async {
    if (_page != null) return;
    final navigator = Navigator.of(context);
    final route = MaterialPageRoute<void>(builder: (_) => ScriptEditorPage.of(form));
    _page = route;
    _pageNavigator = navigator;
    await navigator.push(route);
    if (!identical(_page, route)) return;
    _page = null;
    _pageNavigator = null;
    // Back on the list of a narrower screen: nothing is open, and the page lets the form go.
    if (!mounted) return;
    if (!_wide && identical(_form, form)) {
      form.removeListener(_formChanged);
      form.abandoned = true;
      setState(() => _form = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scripts = ref.watch(savedScriptsProvider).valueOrNull ?? const <SavedScript>[];
    final drafts = ref.watch(scriptDraftsProvider).valueOrNull ?? const <ScriptDraft>[];
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= ScriptsView.wideFrom;
      _wide = wide;
      final form = _form;
      void fresh() => _open(const NewScriptPick());
      void template(ScriptTemplate t) =>
          _open(NewScriptPick(initialSource: t.source, initialName: t.title(l10n), template: true));
      void convert() => showVbScriptConverter(context, onUse: (code, target) {
            _open(NewScriptPick(initialSource: code, initialName: l10n.vbScriptOutputLabel(target.label)));
          });
      final none = scripts.isEmpty && drafts.isEmpty;
      if (none && (!wide || form == null)) {
        return ScriptStartPane(
          key: const ValueKey('scripts-empty'),
          alone: true,
          onTemplate: template,
          onNew: fresh,
          onConvert: convert,
        );
      }
      final list = _ScriptList(
        scripts: scripts,
        drafts: drafts,
        picked: wide ? form?.pick : null,
        editorOpen: wide && form != null,
        onPick: _open,
        onConvert: convert,
      );
      if (!wide) return list;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: 340, child: list),
          VerticalDivider(width: 1, color: ZestTokens.border),
          Expanded(
            child: form == null
                ? ScriptStartPane(
                    key: const ValueKey('scripts-pick-one'),
                    onTemplate: template,
                    onNew: fresh,
                    onConvert: convert,
                  )
                : ScriptEditor(
                    key: ObjectKey(form),
                    form: form,
                    onClosed: () {
                      if (identical(_form, form)) _show(null);
                    },
                  ),
          ),
        ],
      );
    });
  }
}

class _ScriptList extends StatelessWidget {
  const _ScriptList({
    required this.scripts,
    required this.drafts,
    required this.picked,
    required this.editorOpen,
    required this.onPick,
    required this.onConvert,
  });

  final List<SavedScript> scripts;
  final List<ScriptDraft> drafts;
  final ScriptPick? picked;

  /// A script is open beside the list: its Save or Run is the page's one orange button.
  final bool editorOpen;
  final ValueChanged<ScriptPick> onPick;
  final VoidCallback onConvert;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget heading(String text, int count) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
          child: ZestSectionHeader(label: text, count: count),
        );
    return ListView(
      key: const ValueKey('scripts-list'),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ZestButton(
                key: const ValueKey('scripts-new'),
                label: l10n.scriptsNew,
                icon: LucideIcons.plus,
                variant: editorOpen ? ZestButtonVariant.secondary : ZestButtonVariant.primary,
                onPressed: () => onPick(const NewScriptPick()),
              ),
              ZestButton(
                key: const ValueKey('scripts-convert-vbs'),
                label: l10n.scriptsConvertVbScript,
                icon: LucideIcons.arrowLeftRight,
                variant: ZestButtonVariant.secondary,
                onPressed: onConvert,
              ),
            ],
          ),
        ),
        if (drafts.isNotEmpty) ...[
          heading(l10n.scriptsDrafts, drafts.length),
          for (final d in drafts)
            _ScriptRow(
              key: ValueKey('script-draft-${d.id}'),
              icon: LucideIcons.sparkles,
              fresh: true,
              selected: picked == DraftScriptPick(d.id),
              title: d.name,
              subtitle: _draftBy(l10n, d.proposedBy),
              onTap: () => onPick(DraftScriptPick(d.id)),
            ),
        ],
        if (scripts.isNotEmpty) ...[
          heading(l10n.scriptsTitle, scripts.length),
          for (final s in scripts)
            _ScriptRow(
              key: ValueKey('script-${s.id}'),
              icon: LucideIcons.fileCode,
              selected: picked == KeptScriptPick(s.id),
              title: s.name,
              subtitle: (s.description?.isNotEmpty ?? false) ? s.description! : _lastRun(l10n, s),
              language: scriptLanguageOf(s.source) ?? ScriptLanguage.javascript,
              endedAs: s.lastEndedAs,
              endedWords: _lastRun(l10n, s),
              onTap: () => onPick(KeptScriptPick(s.id)),
              run: IconButton(
                key: ValueKey('script-run-${s.id}'),
                tooltip: l10n.scriptsRun,
                icon: Icon(LucideIcons.play, size: 16, color: ZestTokens.textSecondary),
                onPressed: () => startScript(context, s),
              ),
            ),
        ],
      ],
    );
  }

  static String _lastRun(AppLocalizations l10n, SavedScript s) => s.lastEndedAs == null
      ? l10n.scriptsNeverRun
      : l10n.scriptsLastRun(scriptEndedWords(l10n, s.lastEndedAs!));
}

/// A script or a draft in the list: what it is called, what it does (or how it last ended), the
/// language it is in, and Run.
class _ScriptRow extends StatefulWidget {
  const _ScriptRow({
    super.key,
    required this.icon,
    required this.selected,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.language,
    this.endedAs,
    this.endedWords,
    this.fresh = false,
    this.run,
  });

  final IconData icon;
  final bool selected;

  /// Not kept yet: its icon in the brand's colour.
  final bool fresh;
  final String title;
  final String subtitle;

  /// Shown short in the icon's place.
  final ScriptLanguage? language;
  final String? endedAs;
  final String? endedWords;
  final VoidCallback onTap;
  final Widget? run;

  @override
  State<_ScriptRow> createState() => _ScriptRowState();
}

class _ScriptRowState extends State<_ScriptRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Container(
        decoration: BoxDecoration(
          color: w.selected
              ? ZestTokens.brandSubtle
              : _hover
                  ? ZestTokens.surfaceHover
                  : ZestTokens.surfaceRaised,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: w.selected ? ZestTokens.brandBorder : ZestTokens.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: ZestPressable(
                onTap: w.onTap,
                selected: w.selected,
                onHover: (h) => setState(() => _hover = h),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(11, 10, w.run == null ? 11 : 4, 10),
                  child: Row(
                    children: [
                      Semantics(
                        label: w.language?.label,
                        child: ExcludeSemantics(
                          child: ScriptIconTile(w.icon, tinted: w.fresh || w.selected, short: w.language?.short),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(w.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 13.5, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
                                ),
                                if (w.endedAs != null) ...[
                                  const SizedBox(width: 8),
                                  Tooltip(
                                    message: w.endedWords ?? '',
                                    child: Container(
                                      width: 7,
                                      height: 7,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color:
                                            w.endedAs == 'ok' ? ZestTokens.statusHealthy : ZestTokens.statusWarning,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(w.subtitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: ZestTokens.textSecondary)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (w.run != null) Padding(padding: const EdgeInsets.only(right: 4), child: w.run!),
          ],
        ),
      ),
    );
  }
}

/// The editor on a narrower screen: a page of its own. Opened for a [pick] (a recording's draft,
/// from its session), it reads that from the database itself; opened by the Scripts page
/// ([ScriptEditorPage.of]), it shows the page's form. Back asks about unsaved text first, and a
/// change of profile closes it.
class ScriptEditorPage extends ConsumerStatefulWidget {
  const ScriptEditorPage({super.key, required ScriptPick this.pick}) : form = null;

  const ScriptEditorPage.of(ScriptForm this.form, {super.key}) : pick = null;

  final ScriptPick? pick;
  final ScriptForm? form;

  @override
  ConsumerState<ScriptEditorPage> createState() => _ScriptEditorPageState();
}

class _ScriptEditorPageState extends ConsumerState<ScriptEditorPage> {
  late final ScriptForm _form;

  @override
  void initState() {
    super.initState();
    _form = widget.form ?? ScriptForm.open(widget.pick!, ref.read);
    // A change of profile: the script on this page was the profile before's.
    ref.listenManual<EditDrafts<ScriptForm>>(scriptEditsKeptProvider, (_, _) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
      });
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  @override
  void dispose() {
    if (widget.form == null || _form.abandoned) _form.dispose();
    super.dispose();
  }

  Future<void> _back() async {
    final go = await _form.confirmDiscardIfDirty(context, ref.read);
    if (go && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: _form,
      builder: (context, _) => PopScope<void>(
        canPop: !_form.dirty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_back());
        },
        child: Scaffold(
          appBar: AppBar(title: Text(l10n.scriptsTitle)),
          body: ScriptEditor(form: _form, onClosed: () => Navigator.of(context).pop()),
        ),
      ),
    );
  }
}

/// A script's editor: its name, what it does, its language (JavaScript or TypeScript: the picker writes
/// the script's "// zest-language:" line, script_language.dart) and its text; Save (a draft: Save as a script), Run
/// (a kept script: the text as saved, saved first where it was changed), Delete. [onClosed] is called
/// once there is nothing to show: the script was deleted, here or elsewhere.
class ScriptEditor extends ConsumerStatefulWidget {
  const ScriptEditor({super.key, required this.form, required this.onClosed});

  final ScriptForm form;
  final VoidCallback onClosed;

  @override
  ConsumerState<ScriptEditor> createState() => _ScriptEditorState();
}

class _ScriptEditorState extends ConsumerState<ScriptEditor> {
  ScriptForm get _f => widget.form;
  TextEditingController get _source => _f.source;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _language = scriptLanguageOf(_source.text);
    _source.addListener(_sourceChanged);
    _f.addListener(_formChanged);
    // The list changed (a sync, a restore, a run's note): the script is read again by its id, and a
    // change of its text is loaded, or said where this form holds unsaved text.
    ref.listenManual<AsyncValue<List<SavedScript>>>(savedScriptsProvider, (_, _) => unawaited(_readAgain()));
    if (_f.missing) _close();
  }

  Future<void> _readAgain() async {
    final f = _f;
    final was = f.script;
    if (was == null || f.busy) return;
    final SavedScript? now;
    try {
      now = await ref.read(treeDatabaseProvider).scriptsDao.getById(was.id);
    } catch (_) {
      return; // (Locked meanwhile.)
    }
    if (!mounted || f.busy || f.script?.id != was.id) return;
    if (now == null) {
      // Deleted elsewhere: with nothing unsaved the editor closes; unsaved text stays, and Save keeps it.
      if (!f.dirty) _close();
      return;
    }
    f.seen(now);
  }

  void _formChanged() {
    if (!mounted) return;
    if (_f.missing) _close();
    setState(() {});
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onClosed();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// The language the text says it is in (null: one this ZestSSH does not run).
  ScriptLanguage? _language;

  void _sourceChanged() {
    final now = scriptLanguageOf(_source.text);
    if (now != _language && mounted) setState(() => _language = now);
  }

  /// The picker: the text's language line written or taken out; a text still as the other
  /// language's starter (or empty) becomes this one's.
  void _setLanguage(ScriptLanguage language) {
    final text = _source.text;
    final untouched = text.trim().isEmpty ||
        ScriptLanguage.values.any((l) => l != language && text.trim() == scriptStarter(l).trim());
    _source.text = untouched ? scriptStarter(language) : withScriptLanguage(text, language);
  }

  Future<void> _copyTypes() async {
    final l10n = AppLocalizations.of(context)!;
    await Clipboard.setData(ClipboardData(text: scriptApiDeclarations()));
    if (mounted) showTopSnackBar(context, l10n.scriptsTypesCopied, isSuccess: true);
  }

  @override
  void dispose() {
    _f.removeListener(_formChanged);
    _source.removeListener(_sourceChanged);
    super.dispose();
  }

  Future<void> _save() => _f.save(context, ref.read);

  /// Runs the script as it is saved: with unsaved text (or a new script) it is saved first, and
  /// what runs is the row that save wrote. With nothing unsaved the row is read again by its id, and
  /// one that changed since (a sync) is loaded and said, not run unread.
  Future<void> _run() async {
    final f = _f;
    final l10n = AppLocalizations.of(context)!;
    SavedScript? script = f.script;
    if (script == null || f.dirty) {
      script = await f.save(context, ref.read);
      if (script == null || !mounted) return;
    } else {
      final was = script;
      final SavedScript? now;
      try {
        now = await ref.read(treeDatabaseProvider).scriptsDao.getById(was.id);
      } catch (_) {
        return; // (Locked meanwhile.)
      }
      if (!mounted) return;
      if (now == null) {
        showTopSnackBar(context, l10n.scriptsGone, isWarning: true);
        _close();
        return;
      }
      final same = now.name == was.name && now.description == was.description && now.source == was.source;
      f.seen(now);
      if (!same) {
        showTopSnackBar(context, l10n.scriptsChangedLoaded, isWarning: true);
        return;
      }
      script = now;
    }
    await startScript(context, script);
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context)!;
    final draft = _f.draft;
    final script = _f.script;
    final name = _f.name.text.trim().isEmpty ? l10n.scriptsNew : _f.name.text.trim();
    final yes = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: l10n.scriptsDeleteTitle(name),
      body: draft != null ? l10n.scriptsDeleteDraftBody : l10n.scriptsDeleteBody,
      confirmLabel: l10n.delete,
    );
    if (yes != true || !mounted) return;
    final store = ScriptStore(ref.read);
    if (draft != null) {
      await store.deleteDraft(draft.id);
    } else if (script != null) {
      await store.delete(script.id);
    }
    if (mounted) {
      _closed = true;
      widget.onClosed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final f = _f;
    if (!f.loaded || f.missing) {
      // Nothing editable until what was picked is read.
      return const Center(
        key: ValueKey('script-editor-loading'),
        child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final draft = f.draft;
    final busy = f.busy;
    final changed = f.changedSince;
    Widget note(Key key, List<Widget> children) => Container(
          key: key,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: ZestTokens.brandSubtle,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: ZestTokens.brandBorder),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        );
    // One orange button: Save while there is something to save, Run once there is not.
    final toSave = f.dirty || f.script == null;
    final body = LayoutBuilder(builder: (context, box) => ListView(
      key: const ValueKey('script-editor'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      children: [
        if (changed != null) ...[
          note(const ValueKey('script-changed-note'), [
            Text(l10n.scriptsChangedNote, style: TextStyle(fontSize: 12.5, color: ZestTokens.textPrimary)),
            const SizedBox(height: 8),
            ZestButton(
              key: const ValueKey('script-changed-note-load'),
              label: l10n.scriptsChangedLoad,
              icon: LucideIcons.refreshCw,
              onPressed: busy ? null : () => f.take(changed),
            ),
          ]),
          const SizedBox(height: 16),
        ],
        if (draft != null) ...[
          note(const ValueKey('script-draft-note'), [
            Text(_draftBy(l10n, draft.proposedBy),
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
            const SizedBox(height: 4),
            Text(l10n.scriptsDraftNote, style: TextStyle(fontSize: 12.5, color: ZestTokens.textSecondary)),
          ]),
          const SizedBox(height: 16),
        ],
        ZestFieldLabels(
          labels: [l10n.scriptsFieldName, l10n.scriptsFieldDescription],
          child: Column(
            children: [
              ZestField(key: const ValueKey('script-name'), controller: f.name, label: l10n.scriptsFieldName),
              const SizedBox(height: 10),
              ZestField(key: const ValueKey('script-about'), controller: f.about, label: l10n.scriptsFieldDescription),
            ],
          ),
        ),
        if (_language == null && isVbScript(_source.text)) ...[
          const SizedBox(height: 12),
          note(const ValueKey('script-vbscript-note'), [
            Text(l10n.scriptsVbScriptNote, style: TextStyle(fontSize: 12.5, color: ZestTokens.textPrimary)),
            const SizedBox(height: 8),
            ZestButton(
              key: const ValueKey('script-vbscript-convert'),
              label: l10n.scriptsConvertVbScript,
              icon: LucideIcons.arrowLeftRight,
              onPressed: busy
                  ? null
                  : () => showVbScriptConverter(context, source: _source.text, onUse: (code, _) => _source.text = code),
            ),
          ]),
        ],
        const SizedBox(height: 12),
        ScriptCodeField(
          fieldKey: const ValueKey('script-source'),
          controller: f.source,
          label: (_language ?? ScriptLanguage.javascript).label,
          // On a computer it fills what is left of the page.
          minLines: ((box.maxHeight - (draft == null ? 225 : 295)) / 19.5).floor().clamp(12, 60),
          header: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ZestSelect<ScriptLanguage>(
                key: const ValueKey('script-language'),
                width: 170,
                semanticLabel: l10n.scriptsLanguage,
                hint: scriptLanguageWords(_source.text) ?? l10n.scriptsLanguage,
                value: _language,
                items: [for (final l in ScriptLanguage.values) ZestSelectItem(l, l.label)],
                onChanged: _setLanguage,
              ),
              if (_language == ScriptLanguage.typescript)
                ZestButton(
                  key: const ValueKey('script-copy-types'),
                  label: l10n.scriptsCopyTypes,
                  icon: LucideIcons.copy,
                  variant: ZestButtonVariant.ghost,
                  onPressed: _copyTypes,
                ),
            ],
          ),
        ),
        if (_language == ScriptLanguage.typescript) ...[
          const SizedBox(height: 8),
          Text(l10n.scriptsTypeScriptNote,
              key: const ValueKey('script-typescript-note'),
              style: TextStyle(fontSize: 12, height: 1.45, color: ZestTokens.textSecondary)),
        ],
      ],
    ));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: body),
        // Its buttons stay in view however long the script is.
        Container(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: ZestTokens.border))),
          child: SafeArea(
            top: false,
            left: false,
            right: false,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (draft != null || f.script != null)
                  ZestButton(
                    key: const ValueKey('script-delete'),
                    label: l10n.delete,
                    icon: LucideIcons.trash2,
                    variant: ZestButtonVariant.ghost,
                    onPressed: busy ? null : _delete,
                  ),
                if (draft == null)
                  ZestButton(
                    key: const ValueKey('script-run'),
                    label: l10n.scriptsRun,
                    icon: LucideIcons.play,
                    variant: toSave ? ZestButtonVariant.secondary : ZestButtonVariant.primary,
                    onPressed: busy ? null : _run,
                  ),
                ZestButton(
                  key: const ValueKey('script-save'),
                  label: draft != null ? l10n.scriptsSaveDraft : l10n.save,
                  icon: LucideIcons.save,
                  variant: toSave ? ZestButtonVariant.primary : ZestButtonVariant.secondary,
                  isLoading: busy,
                  onPressed: busy ? null : _save,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Who a draft is from: the person, with Record as script, or an AI app by the name it gives itself.
String _draftBy(AppLocalizations l10n, String proposedBy) =>
    scriptDraftWasRecorded(proposedBy) ? l10n.scriptsDraftRecorded : l10n.scriptsDraftBy(proposedBy);
