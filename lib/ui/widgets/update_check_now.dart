import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/update_providers.dart';
import 'package:zestssh/services/update_check_service.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/update_dialog.dart';
import 'package:zestssh/utils/help_links.dart' show kZestChangelogUrl;

/// Checks for a newer release now, because the person asked (clicked the
/// version in the status bar, or "Check for updates" in About), and says
/// what it found: a newer version with an Update action (the update's
/// dialog, as the title bar's pill opens it) and Details (its notes on the
/// website, [openReleaseNotes]), "this is the latest", or that
/// the check could not reach the site, or found a release not signed by
/// ZestSSH (ZS-1902).
Future<UpdateCheckOutcome> checkForUpdatesNow(
    BuildContext context, WidgetRef ref) async {
  final outcome = await ref.read(updateBannerProvider.notifier).checkNow();
  if (!context.mounted) return outcome;
  final l10n = AppLocalizations.of(context)!;
  switch (outcome) {
    case UpdateAvailable(:final info):
      // Read now: the notice can outlast the widget that asked (Settings
      // closed meanwhile).
      final openNotes = ref.read(releaseNotesOpenerProvider);
      final hasNotes = releaseNotesUrl(info.version).isNotEmpty;
      showTopSnackBar(
        context,
        info.critical
            ? l10n.updateBannerImportantUpdate(info.version)
            : l10n.updateBannerVersionAvailable(info.version),
        isInfo: true,
        duration: const Duration(seconds: 8),
        actionLabel: l10n.updateBannerUpdateAction,
        onAction: () => openUpdate(context, ref, info),
        secondaryActionLabel: hasNotes ? l10n.updateNoticeDetails : null,
        onSecondaryAction: hasNotes ? () => openReleaseNotes(context, openNotes, info.version) : null,
      );
    case UpdateCheckUpToDate(:final current):
      showTopSnackBar(context, l10n.updateCheckUpToDate(current),
          isSuccess: true);
    case UpdateCheckFailed(refused: true):
      showTopSnackBar(
        context,
        ErrorCodes.withCode(l10n.appUpdateErrNotSigned, ErrorCodes.updateNotSigned),
        isError: true,
        details: 'The manifest at $kBuildUpdateManifestUrl names a newer version, and its signature is missing or does not verify with the release key.',
      );
    case UpdateCheckFailed():
      showTopSnackBar(context, l10n.updateCheckFailed, isError: true);
  }
  return outcome;
}

/// What "Update" does for [info]: the update's dialog where this copy
/// updates itself (a computer's build from the website), else the download
/// page.
Future<void> openUpdate(BuildContext context, WidgetRef ref, UpdateInfo info) async {
  if (ref.read(inAppUpdateSupportedProvider)) return showUpdateDialog(context, info);
  return openUpdateDownload(context, info.downloadUrl);
}

/// Where a release's notes are read: the website's changelog at that
/// release's own entry (the page gives each version the id `v` and its
/// numbers joined by dashes, so 5.0.1 is `#v5-0-1`), or the page itself for
/// a version that is not plain numbers. Empty where the build has no website
/// (a community build), which shows no Details then.
String releaseNotesUrl(String version) {
  final page = kZestChangelogUrl;
  if (page.isEmpty) return '';
  final plain = version.split('+').first.trim();
  if (!RegExp(r'^\d+(\.\d+)*$').hasMatch(plain)) return page;
  return '$page#v${plain.replaceAll('.', '-')}';
}

/// Opens a page in the browser outside the app, and says whether it opened.
/// Tests stand in.
final releaseNotesOpenerProvider = Provider<Future<bool> Function(Uri page)>(
    (ref) => (page) => launchUrl(page, mode: LaunchMode.externalApplication));

/// Details, beside Update: the notes of [version] on the website's changelog,
/// in the browser ([releaseNotesUrl]), opened with [open]. A browser that
/// does not open is said, with the link in Copy details.
Future<void> openReleaseNotes(BuildContext context, Future<bool> Function(Uri page) open, String version) async {
  final url = releaseNotesUrl(version);
  if (url.isEmpty) return;
  Object? error;
  var opened = false;
  try {
    opened = await open(Uri.parse(url));
  } catch (e) {
    error = e;
  }
  if (opened || !context.mounted) return;
  showTopSnackBar(context, AppLocalizations.of(context)!.signInLinkNotOpened,
      isError: true, details: error == null ? url : '$url, $error');
}

/// Opens a release's download page in the browser. Only an https link is
/// ever opened (the manifest is remote input), and it never throws into the
/// UI.
Future<void> openUpdateDownload(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https') return;
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (e) {
    if (context.mounted) {
      final l10n = AppLocalizations.of(context)!;
      showTopSnackBar(context, l10n.desktopStatusDownloadPageError,
          isError: true, details: '$url, $e');
    }
  }
}
