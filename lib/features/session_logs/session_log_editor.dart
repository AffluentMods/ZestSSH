import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/team_write.dart';
import 'package:zestssh/features/session_logs/host_log_setting.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart' show ZestFieldLabel;
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';
import 'package:zestssh/utils/platform_utils.dart' show isDesktopPlatform;

/// One line saying what a host's or a group's session log is: as its group
/// or Settings say, logged to a file, or not logged.
String sessionLogSummary(AppLocalizations l10n, String? json, {bool group = false}) {
  final s = HostLogSetting.decode(json) ?? HostLogSetting.inherit;
  return switch (s.mode) {
    HostLogMode.inherit => group ? l10n.sessionLogModeInheritGroup : l10n.sessionLogModeInherit,
    HostLogMode.on => s.asReceived ? l10n.sessionLogSummaryRaw : l10n.sessionLogSummaryOn,
    HostLogMode.off => l10n.sessionLogModeOff,
  };
}

/// What a template's problem says, or null.
String? sessionLogTemplateProblemText(AppLocalizations l10n, String template) =>
    HostLogSetting.templateProblem(template) == null ? null : l10n.sessionLogFileNameProblem;

/// A list of placeholders as a template writes them: `{host} {label}`.
String _names(List<String> placeholders) => placeholders.map((p) => '{$p}').join(' ');

/// Whether folders are chosen here: on a computer. A phone keeps every log
/// in the app's own folder, where Settings lists them.
bool get sessionLogFoldersHere => isDesktopPlatform;

/// The fields of a host's or a group's session log (5.0): whether it logs,
/// the name of its files, plain or raw, daily files, timestamps, the texts on
/// connect and disconnect, and (on a computer) this device's folder for it.
/// The host form holds them under Advanced; a group's are in a dialog of
/// their own ([showGroupSessionLog]).
class SessionLogFields extends StatefulWidget {
  const SessionLogFields({
    super.key,
    required this.value,
    required this.onChanged,
    this.group = false,
    this.team = false,
    this.folder,
    this.onFolderChanged,
    this.templateFocus,
  });

  final HostLogSetting value;
  final ValueChanged<HostLogSetting> onChanged;

  /// A group's (its inherit choice says Settings, not its group).
  final bool group;

  /// A team's host or group: the team's own logging goes on whatever is
  /// chosen here, which is this device's alone.
  final bool team;

  /// The folder this device chose for it, or null for the app-wide one.
  final String? folder;

  /// Null where no folder is chosen here (a phone).
  final ValueChanged<String?>? onFolderChanged;

  /// The file name field's focus, for a form that takes the cursor to it
  /// when Save finds a problem there.
  final FocusNode? templateFocus;

  @override
  State<SessionLogFields> createState() => _SessionLogFieldsState();
}

class _SessionLogFieldsState extends State<SessionLogFields> {
  late final _template = TextEditingController(text: widget.value.template);
  late final _connect = TextEditingController(text: widget.value.onConnect);
  late final _disconnect = TextEditingController(text: widget.value.onDisconnect);

  @override
  void didUpdateWidget(SessionLogFields oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A value from outside (the host form reads its host after the fields
    // were first built): the fields show it. What is typed here comes back
    // as the same text, and is left alone.
    void follow(TextEditingController c, String text) {
      if (c.text != text && HostLogSetting.cleanText(c.text) != text) c.text = text;
    }

    follow(_template, widget.value.template);
    follow(_connect, widget.value.onConnect);
    follow(_disconnect, widget.value.onDisconnect);
  }

  @override
  void dispose() {
    _template.dispose();
    _connect.dispose();
    _disconnect.dispose();
    super.dispose();
  }

  void _set(HostLogSetting next) => widget.onChanged(next);

  Future<void> _pickFolder(AppLocalizations l10n) async {
    final picked = await FilePicker.platform.getDirectoryPath(
      dialogTitle: l10n.sessionLogFolderHere,
      initialDirectory: widget.folder,
    );
    if (picked == null || picked.isEmpty) return;
    widget.onFolderChanged?.call(picked);
  }

  Widget _switchRow(String label, String? help, bool value, ValueChanged<bool> onChanged, Key key) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(fontSize: 13.5, color: AppColors.v3TextPrimary)),
                  if (help != null) ...[
                    const SizedBox(height: 2),
                    Text(help, style: TextStyle(fontSize: 12, color: AppColors.v3TextTertiary)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            ZestSwitch(key: key, value: value, semanticLabel: label, onChanged: onChanged),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final v = widget.value;
    final help = TextStyle(fontSize: 12, color: AppColors.v3TextTertiary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ZestFieldLabel(l10n.sessionLogMode, color: AppColors.v3TextSecondary),
        const SizedBox(height: 6),
        ZestSelect<HostLogMode>(
          key: const ValueKey('session-log-mode'),
          value: v.mode,
          items: [
            ZestSelectItem(HostLogMode.inherit, widget.group ? l10n.sessionLogModeInheritGroup : l10n.sessionLogModeInherit),
            ZestSelectItem(HostLogMode.on, l10n.sessionLogModeOn),
            ZestSelectItem(HostLogMode.off, l10n.sessionLogModeOff),
          ],
          onChanged: (m) => _set(v.copyWith(mode: m)),
        ),
        if (widget.team) ...[
          const SizedBox(height: 8),
          Text(l10n.sessionLogTeamNote, key: const ValueKey('session-log-team-note'), style: help),
        ],
        if (v.mode == HostLogMode.on) ...[
          const SizedBox(height: 12),
          ZestTextField(
            key: const ValueKey('session-log-template'),
            controller: _template,
            focusNode: widget.templateFocus,
            label: l10n.sessionLogFileName,
            hintText: HostLogSetting.defaultTemplate,
            helperText: l10n.sessionLogFileNameHelp(_names(HostLogSetting.namePlaceholders)),
            errorText: sessionLogTemplateProblemText(l10n, _template.text),
            autofocus: false,
            literal: true,
            maxLength: HostLogSetting.maxTemplate,
            onChanged: (t) => _set(v.copyWith(template: t)),
          ),
          const SizedBox(height: 12),
          ZestFieldLabel(l10n.sessionLogFormat, color: AppColors.v3TextSecondary),
          const SizedBox(height: 6),
          ZestSelect<HostLogFormat>(
            key: const ValueKey('session-log-format'),
            value: v.format,
            items: [
              ZestSelectItem(HostLogFormat.plain, l10n.sessionLogFormatPlain),
              ZestSelectItem(HostLogFormat.asReceived, l10n.sessionLogFormatRaw),
            ],
            onChanged: (f) => _set(v.copyWith(format: f)),
          ),
          if (v.asReceived) ...[
            const SizedBox(height: 4),
            Text(l10n.sessionLogFormatRawHelp, style: help),
          ],
          _switchRow(l10n.sessionLogDaily, l10n.sessionLogDailyHelp, v.daily, (d) => _set(v.copyWith(daily: d)),
              const ValueKey('session-log-daily')),
          if (!v.asReceived)
            _switchRow(l10n.settingsSessionLogTimestamps, null, v.timestamps, (t) => _set(v.copyWith(timestamps: t)),
                const ValueKey('session-log-stamps')),
          const SizedBox(height: 12),
          ZestTextField(
            key: const ValueKey('session-log-connect'),
            controller: _connect,
            label: l10n.sessionLogOnConnect,
            autofocus: false,
            literal: true,
            minLines: 1,
            maxLines: 3,
            maxLength: HostLogSetting.maxText,
            onChanged: (t) => _set(v.copyWith(onConnect: HostLogSetting.cleanText(t))),
          ),
          const SizedBox(height: 8),
          ZestTextField(
            key: const ValueKey('session-log-disconnect'),
            controller: _disconnect,
            label: l10n.sessionLogOnDisconnect,
            helperText: l10n.sessionLogTextHelp(_names(HostLogSetting.textPlaceholders)),
            autofocus: false,
            literal: true,
            minLines: 1,
            maxLines: 3,
            maxLength: HostLogSetting.maxText,
            onChanged: (t) => _set(v.copyWith(onDisconnect: HostLogSetting.cleanText(t))),
          ),
          if (widget.onFolderChanged != null) ...[
            const SizedBox(height: 12),
            ZestFieldLabel(l10n.sessionLogFolderHere, color: AppColors.v3TextSecondary),
            const SizedBox(height: 4),
            widget.folder == null
                ? Text(l10n.sessionLogFolderAppWide, key: const ValueKey('session-log-folder'), style: help)
                : RedactedText(Redactable.freeText(widget.folder!),
                    key: const ValueKey('session-log-folder'),
                    style: TextStyle(fontSize: 12.5, fontFamily: 'JetBrainsMono', color: AppColors.v3TextSecondary)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('session-log-folder-change'),
                  onPressed: () => _pickFolder(l10n),
                  icon: const Icon(LucideIcons.folderOpen, size: 16),
                  label: Text(l10n.settingsSessionLogChangeFolder),
                ),
                if (widget.folder != null)
                  OutlinedButton.icon(
                    key: const ValueKey('session-log-folder-reset'),
                    onPressed: () => widget.onFolderChanged?.call(null),
                    icon: const Icon(LucideIcons.rotateCcw, size: 16),
                    label: Text(l10n.settingsSessionLogResetFolder),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(l10n.sessionLogFolderHelp, style: help),
          ],
          const SizedBox(height: 10),
          Text(l10n.sessionLogSecretsNote, style: help),
        ],
      ],
    );
  }
}

/// A group's session log for its hosts (5.0), in a dialog of its own: saved
/// with the group (synced in the Tree), its folder kept on this device.
Future<void> showGroupSessionLog(BuildContext context, ConnectionGroup group) => showZestModal<void>(
      context: context,
      size: ZestModalSize.large,
      child: _GroupSessionLogDialog(group: group),
    );

class _GroupSessionLogDialog extends ConsumerStatefulWidget {
  const _GroupSessionLogDialog({required this.group});

  final ConnectionGroup group;

  @override
  ConsumerState<_GroupSessionLogDialog> createState() => _GroupSessionLogDialogState();
}

class _GroupSessionLogDialogState extends ConsumerState<_GroupSessionLogDialog> {
  late HostLogSetting _value = HostLogSetting.decode(widget.group.sessionLog) ?? HostLogSetting.inherit;
  late String? _folder = ref.read(sessionLogFoldersProvider)[SessionLogFolders.groupScope(widget.group.id)];
  bool _saving = false;

  bool get _valid => _value.mode != HostLogMode.on || HostLogSetting.templateProblem(_value.template) == null;

  Future<void> _save() async {
    if (_saving || !_valid) return;
    setState(() => _saving = true);
    final l10n = AppLocalizations.of(context)!;
    final id = widget.group.id;
    final before = widget.group.sessionLog;
    final keep = HostLogSetting.decode(before) == _value ? before : HostLogSetting.toKeep(_value, before);
    final ok = await runTeamWrite(context, () => ref.read(groupCrudProvider).setSessionLog(id, keep),
        where: 'Group session log');
    if (ok && sessionLogFoldersHere) {
      await ref.read(settingsUpdaterProvider).setSessionLogFolder(SessionLogFolders.groupScope(id), _folder ?? '');
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      Navigator.of(context).pop();
      showTopSnackBar(context, l10n.sessionLogSaved, isSuccess: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final team = ref.watch(databaseProvider).isOrchard;
    return ZestDialogShell(
      size: ZestModalSize.large,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.fileText,
      title: l10n.sessionLogGroupTitle(Redactable.group(widget.group.name).displayIn(ref)),
      subtitle: l10n.sessionLogGroupHelp,
      body: SessionLogFields(
        value: _value,
        group: true,
        team: team,
        folder: _folder,
        onChanged: (v) => setState(() => _value = v),
        onFolderChanged: sessionLogFoldersHere ? (f) => setState(() => _folder = f) : null,
      ),
      primaryAction: (label: l10n.save, onPressed: _valid && !_saving ? _save : null, icon: null),
      secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context).pop()),
    );
  }
}

/// A group's session log in its editor (5.0): what it is now, and Edit,
/// which opens it in a dialog of its own ([showGroupSessionLog]).
class GroupSessionLogRow extends ConsumerWidget {
  const GroupSessionLogRow({super.key, required this.groupId});

  final String groupId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final group = (ref.watch(connectionGroupsProvider).valueOrNull ?? const <ConnectionGroup>[])
        .where((g) => g.id == groupId)
        .firstOrNull;
    if (group == null) return const SizedBox.shrink();
    return Row(
      key: const ValueKey('group-session-log'),
      children: [
        Icon(LucideIcons.fileText, size: 16, color: AppColors.v3TextTertiary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.sessionLogHostSection, style: TextStyle(fontSize: 13.5, color: AppColors.v3TextPrimary)),
              const SizedBox(height: 2),
              Text(sessionLogSummary(l10n, group.sessionLog, group: true),
                  style: TextStyle(fontSize: 12, color: AppColors.v3TextTertiary)),
            ],
          ),
        ),
        TextButton(
          key: const ValueKey('group-session-log-edit'),
          onPressed: () => showGroupSessionLog(context, group),
          child: Text(l10n.edit),
        ),
      ],
    );
  }
}
