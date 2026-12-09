import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/config/official_identity.dart' show zestHasCloud;
import 'package:zestssh/features/notifications/models/app_notification.dart';
import 'package:zestssh/features/tickets/ticket_models.dart' show TicketType;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_text.dart';
import 'package:zestssh/providers/help_dock_provider.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/router/router.dart' show routerProvider;
import 'package:zestssh/services/connection_share_service.dart';
import 'package:zestssh/services/crash_report_file.dart' show CrashReport;
import 'package:zestssh/services/crash_reports/crash_report_store.dart';
import 'package:zestssh/services/crash_reports/crash_reports_start.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/file_saved_dialog.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// What the crash reports' buttons do beyond showing and copying: save a
/// report as a file, and open the bug report form with it attached. A test's
/// own stand in.
class CrashReportActions {
  const CrashReportActions({required this.save, this.report});

  /// Save file: a save dialog on a computer, the share sheet on a phone.
  final Future<void> Function(BuildContext context, StoredCrashReport report) save;

  /// Report it: the bug report form with [report] attached, shown first and
  /// sent only if the person sends it. Null where the build has no form.
  final void Function(BuildContext context, StoredCrashReport report, String text)? report;

  /// The app's own: [saveCrashReportFile], and the Support Hub where the
  /// build has one ([openCrashReportInSupport]).
  static CrashReportActions of(ProviderContainer container) => CrashReportActions(
        save: saveCrashReportFile,
        report: zestHasCloud ? (context, report, text) => openCrashReportInSupport(container, report, text) : null,
      );
}

/// Says once, as the app starts, that it closed unexpectedly last time: the
/// reports marked new in [store] (one notice, however many), with View,
/// Report it and Copy details, then takes their marks. Nothing where there
/// is none. [context] is asked for when a button is pressed.
void tellNewCrashReports({
  required CrashReportStore store,
  required AppLocalizations l10n,
  required void Function(AppNotification notice) show,
  required BuildContext? Function() context,
  required CrashReportActions actions,
}) {
  final fresh = store.unseen();
  if (fresh.isEmpty) return;
  store.markSeen(fresh);
  // A report of the app's own error that nothing caught is no crash: the app
  // may not have closed.
  final dartOnly = fresh.every((r) => r.read()?.source == 'dart');
  final newest = fresh.first;
  final text = newest.text();
  final reportIt = actions.report;
  show(AppNotification(
    id: crashNoticeId,
    title: dartOnly ? l10n.crashReportNoticeErrorTitle : l10n.crashReportNoticeTitle,
    body: l10n.crashReportNoticeBody(fresh.length),
    severity: NotificationSeverity.warning,
    dismissAfter: Duration.zero,
    actionLabel: l10n.crashReportView,
    onAction: () {
      final c = context();
      if (c != null && c.mounted) unawaited(showCrashReportsDialog(c, store: store, actions: actions, only: fresh));
    },
    secondaryActionLabel: reportIt == null || text == null ? null : l10n.crashReportReportIt,
    onSecondaryAction: reportIt == null || text == null
        ? null
        : () {
            final c = context();
            if (c != null && c.mounted) reportIt(c, newest, text);
          },
    // The newest report as it was written: it holds nothing of the person's,
    // and scrubbing would take its build ids for data.
    details: text,
    detailsAsItIs: true,
  ));
}

/// The id of the notice [tellNewCrashReports] shows.
const String crashNoticeId = 'crash-reports-new';

/// The crash reports: [only] those (the notice's View), or every report in
/// [store] with Delete and Delete all ([manage], Settings). One report opens
/// at once; several are listed by date, kind and version, and each opens to
/// its text as written, with Copy details, Save file and Report it.
Future<void> showCrashReportsDialog(
  BuildContext context, {
  required CrashReportStore store,
  required CrashReportActions actions,
  List<StoredCrashReport>? only,
  bool manage = false,
}) {
  return showZestModal<void>(
    context: context,
    size: ZestModalSize.large,
    child: CrashReportsPanel(store: store, actions: actions, only: only, manage: manage),
  );
}

class CrashReportsPanel extends StatefulWidget {
  const CrashReportsPanel({super.key, required this.store, required this.actions, this.only, this.manage = false});

  final CrashReportStore store;
  final CrashReportActions actions;
  final List<StoredCrashReport>? only;
  final bool manage;

  @override
  State<CrashReportsPanel> createState() => _CrashReportsPanelState();
}

class _CrashReportsPanelState extends State<CrashReportsPanel> {
  late List<StoredCrashReport> _reports;
  StoredCrashReport? _open;

  @override
  void initState() {
    super.initState();
    _reload();
    if (_reports.length == 1) _open = _reports.first;
  }

  void _reload() {
    final here = widget.store.list();
    final only = widget.only;
    _reports = only == null ? here : [for (final r in here) if (only.any((o) => o.name == r.name)) r];
  }

  Future<void> _delete(StoredCrashReport report) async {
    widget.store.delete(report);
    setState(() {
      _reload();
      _open = null;
    });
  }

  Future<void> _deleteAll() async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: l10n.crashReportsDeleteAllTitle,
      body: l10n.crashReportsDeleteAllBody,
      confirmLabel: l10n.crashReportsDeleteAll,
    );
    if (ok != true || !mounted) return;
    widget.store.deleteAll();
    setState(() {
      _reload();
      _open = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final open = _open;
    final text = open?.text();
    final reportIt = widget.actions.report;
    return ZestDialogShell(
      size: ZestModalSize.large,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.fileWarning,
      title: l10n.crashReportsTitle,
      subtitle: l10n.crashReportsDesc,
      body: open == null ? _list(l10n) : _one(l10n, open, text),
      primaryKey: const ValueKey('crash-report-report-it'),
      primaryAction: open != null && text != null && reportIt != null
          ? (
              label: l10n.crashReportReportIt,
              icon: LucideIcons.bug,
              onPressed: () {
                final root = Navigator.of(context, rootNavigator: true).context;
                Navigator.of(context).pop();
                reportIt(root, open, text);
              },
            )
          : null,
      secondaryKey: const ValueKey('crash-report-close'),
      secondaryAction: (label: l10n.close, onPressed: () => Navigator.of(context).pop()),
      tertiaryKey: const ValueKey('crash-reports-delete-all'),
      tertiaryAction: widget.manage && open == null && _reports.isNotEmpty
          ? (label: l10n.crashReportsDeleteAll, onPressed: () => unawaited(_deleteAll()))
          : null,
      tertiaryDanger: true,
    );
  }

  Widget _list(AppLocalizations l10n) {
    if (_reports.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(l10n.crashReportsNone,
            key: const ValueKey('crash-reports-none'), style: TextStyle(fontSize: 13.5, color: AppColors.v3TextSecondary)),
      );
    }
    final when = DateFormat.yMMMd(l10n.localeName).add_Hm();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final r in _reports)
          Builder(builder: (context) {
            final read = r.read();
            return ListTile(
              key: ValueKey('crash-report-row-${r.name}'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(LucideIcons.fileText, size: 18, color: AppColors.v3TextSecondary),
              title: Text(when.formatPlain(r.time.toLocal()),
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
              subtitle: Text(
                l10n.crashReportRowDetail(read?.kind ?? '?', read?.app ?? '?'),
                textDirection: TextDirection.ltr,
                style: TextStyle(fontSize: 12.5, color: AppColors.v3TextSecondary),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    key: ValueKey('crash-report-view-${r.name}'),
                    onPressed: () => setState(() => _open = r),
                    child: Text(l10n.crashReportView),
                  ),
                  if (widget.manage)
                    IconButton(
                      key: ValueKey('crash-report-delete-${r.name}'),
                      tooltip: l10n.delete,
                      icon: Icon(LucideIcons.trash2, size: 16, color: AppColors.v3TextSecondary),
                      onPressed: () => unawaited(_delete(r)),
                    ),
                ],
              ),
              onTap: () => setState(() => _open = r),
            );
          }),
      ],
    );
  }

  Widget _one(AppLocalizations l10n, StoredCrashReport report, String? text) {
    final read = text == null ? null : report.read();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_reports.length > 1)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('crash-reports-back'),
              onPressed: () => setState(() => _open = null),
              icon: const Icon(LucideIcons.arrowLeft, size: 14),
              label: Text(l10n.crashReportsAll),
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (text != null)
              CopyDetailsButton(key: const ValueKey('crash-report-copy'), detail: text, asItIs: true),
            TextButton.icon(
              key: const ValueKey('crash-report-save'),
              onPressed: () => unawaited(widget.actions.save(context, report)),
              icon: const Icon(LucideIcons.download, size: 14),
              label: Text(l10n.crashReportSaveFile),
            ),
            if (widget.manage)
              TextButton.icon(
                key: const ValueKey('crash-report-delete'),
                onPressed: () => unawaited(_delete(report)),
                icon: Icon(LucideIcons.trash2, size: 14, color: AppColors.v3Error),
                label: Text(l10n.delete, style: TextStyle(color: AppColors.v3Error)),
              ),
          ],
        ),
        if (read != null && !read.complete) ...[
          const SizedBox(height: 8),
          ZestCallout(l10n.crashReportCutShort),
        ],
        if (report.dumpName != null) ...[
          const SizedBox(height: 8),
          Text(l10n.crashReportDumpKept, style: TextStyle(fontSize: 12.5, color: AppColors.v3TextSecondary)),
        ],
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.v3Background,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: AppColors.v3BorderSubtle),
          ),
          child: SelectableText(
            text ?? '',
            key: const ValueKey('crash-report-text'),
            textDirection: TextDirection.ltr,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, height: 1.4),
          ),
        ),
      ],
    );
  }
}

/// Save file: on a computer, a save dialog and then where it went; on a
/// phone, the share sheet with the report (a copy in a folder of its own,
/// deleted once the sheet closes). A file not written says so, with the
/// details to copy.
Future<void> saveCrashReportFile(BuildContext context, StoredCrashReport report) async {
  final l10n = AppLocalizations.of(context)!;
  try {
    final text = report.text();
    if (text == null) throw FileSystemException('The report could not be read', report.name);
    if (isMobilePlatform) {
      await ConnectionShareService.shareFiles({report.name: utf8.encode(text)}, subject: l10n.crashReportsTitle);
      return;
    }
    final path = await FilePicker.platform.saveFile(
      dialogTitle: l10n.crashReportSaveFile,
      fileName: report.name,
      lockParentWindow: true,
    );
    if (path == null) return;
    final file = File(path);
    await file.writeAsString(text, flush: true);
    if (!context.mounted) return;
    await showFileSavedDialog(context, title: l10n.crashReportSavedTitle, message: l10n.crashReportSavedBody, path: file.path);
  } catch (e) {
    if (context.mounted) showTopSnackBar(context, l10n.crashReportNotSaved, isError: true, details: '$e');
  }
}

/// Report it: the Support Hub's New report, a bug, with [report] attached
/// (shown first in what is sent, and sent only with the report). On a computer
/// the hub over the shell; on a phone its own page.
void openCrashReportInSupport(ProviderContainer container, StoredCrashReport report, String text) {
  container.read(supportHubCrashReportProvider.notifier).state = CrashAttachment(name: report.name, text: text);
  container.read(supportHubTabProvider.notifier).state = HubTab.myTickets;
  container.read(supportHubComposeProvider.notifier).state = TicketType.bug;
  if (isMobilePlatform) {
    unawaited(container.read(routerProvider).push(Routes.supportHub));
  } else {
    container.read(supportHubOpenProvider.notifier).state = true;
  }
}

/// This device's crash reports' folder, for Settings: the one the app set up
/// as it started ([startCrashReports]); a test's own stands in.
final crashReportStoreProvider = Provider<CrashReportStore?>((ref) => CrashReportsHere.current?.store);

/// Settings' "Crash reports": every report on this device, with Delete and
/// Delete all.
Future<void> openCrashReports(BuildContext context, WidgetRef ref) async {
  final store = ref.read(crashReportStoreProvider) ?? await CrashReportStore.onThisDevice();
  if (!context.mounted) return;
  final container = ProviderScope.containerOf(context, listen: false);
  await showCrashReportsDialog(context, store: store, actions: CrashReportActions.of(container), manage: true);
}

/// Windows' "Keep a full dump with each crash report": makes or removes the
/// folder's `keep-dumps`, which the crash handler reads at the moment of a
/// crash. [builder] draws the switch in the page's own style. A change that
/// could not be made says so, with the details to copy.
class KeepDumpsSwitch extends ConsumerStatefulWidget {
  const KeepDumpsSwitch({super.key, required this.builder});

  final Widget Function(bool value, ValueChanged<bool>? onChanged) builder;

  @override
  ConsumerState<KeepDumpsSwitch> createState() => _KeepDumpsSwitchState();
}

class _KeepDumpsSwitchState extends ConsumerState<KeepDumpsSwitch> {
  @override
  Widget build(BuildContext context) {
    final store = ref.watch(crashReportStoreProvider);
    if (store == null) return widget.builder(false, null);
    return widget.builder(store.keepDumps, (on) {
      if (!store.setKeepDumps(on)) {
        showTopSnackBar(context, AppLocalizations.of(context)!.crashReportsKeepDumpsFailed,
            isError: true,
            details: 'The file ${CrashReport.keepDumpsFile} in the crash reports folder could not be ${on ? 'made' : 'removed'}.');
      }
      setState(() {});
    });
  }
}
