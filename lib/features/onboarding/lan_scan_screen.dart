import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/onboarding/data/lan_scan_service.dart';
import 'package:zestssh/features/onboarding/widgets/lan_scan_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

/// Standalone local-network scan screen - the same [LanScanView] the first-run
/// flow uses, reachable from the empty host grid so the "scan" path is
/// available after onboarding too. Scan again is in its header, so that the
/// one button at the bottom is Add.
class LanScanScreen extends StatefulWidget {
  const LanScanScreen({super.key, this.service});

  /// What finds the network and probes it; a test's own stands in.
  final LanScanService? service;

  @override
  State<LanScanScreen> createState() => _LanScanScreenState();
}

class _LanScanScreenState extends State<LanScanScreen> {
  final _rescan = LanScanRescan();

  @override
  void dispose() {
    _rescan.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(l10n.networkScanTitle),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          ListenableBuilder(
            listenable: _rescan,
            builder: (context, _) {
              final action = _rescan.action;
              if (action == null) return const SizedBox.shrink();
              return IconButton(
                key: const ValueKey('lan-rescan-header'),
                tooltip: l10n.networkScanRescan,
                icon: const Icon(LucideIcons.refreshCw, size: 20),
                onPressed: action,
              );
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width =
                constraints.maxWidth < 560 ? constraints.maxWidth : 560.0;
            return Center(
              child: SizedBox(
                width: width,
                height: constraints.maxHeight,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: LanScanView(
                    service: widget.service,
                    rescan: _rescan,
                    onAdded: (added, failedLimit) {
                      if (added > 0) {
                        showTopSnackBar(
                          context,
                          l10n.sshImportImportedCount(added),
                          isSuccess: true,
                        );
                        if (context.mounted) context.pop();
                      } else if (failedLimit > 0) {
                        showTopSnackBar(
                          context,
                          l10n.sshImportSomeFailed(failedLimit),
                          isError: true,
                        );
                      }
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
