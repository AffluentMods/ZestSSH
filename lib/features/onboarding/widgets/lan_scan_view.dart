import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/core/widgets/os_icon.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/cloud_import/ui/import_pick_list.dart' show ImportFilterChip;
import 'package:zestssh/features/onboarding/data/lan_scan_service.dart';
import 'package:zestssh/core/latency_format.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart' show RedactableDisplay;

/// Lets the screen around a [LanScanView] offer Scan again in its own header:
/// [action] is what scans again, null while it cannot (before a first scan,
/// and while one runs).
class LanScanRescan extends ChangeNotifier {
  VoidCallback? _action;
  VoidCallback? get action => _action;

  void _set(VoidCallback? value) {
    if (_action == value) return;
    _action = value;
    notifyListeners();
  }
}

/// Explicit, bounded, cancellable scan of the current /24 for SSH servers.
///
/// Nothing is probed until the user taps Start; the scope is shown up-front.
/// Found hosts are shown by the names the network gives them and what answered
/// on port 22; the ones saved already are marked and cannot be added again.
/// The others can be selected and added as connections. Designed to sit in a
/// bounded box (uses an [Expanded] results list).
class LanScanView extends ConsumerStatefulWidget {
  const LanScanView({super.key, required this.onAdded, this.service, this.rescan});

  /// Called after connections are created from the selected hits.
  /// [added] = created, [failedLimit] = blocked by the free-tier limit.
  final void Function(int added, int failedLimit) onAdded;

  /// What finds the network and probes it; a test's own stands in.
  final LanScanService? service;

  /// Where given, Scan again is the screen's (in its header); else a quiet
  /// button under Add.
  final LanScanRescan? rescan;

  @override
  ConsumerState<LanScanView> createState() => _LanScanViewState();
}

enum _Phase { resolving, ready, scanning, done, unavailable }

class _LanScanViewState extends ConsumerState<LanScanView> {
  late final _service = widget.service ?? LanScanService();
  _Phase _phase = _Phase.resolving;
  LanScanScope? _scope;
  final List<LanScanHit> _hits = [];
  final Set<String> _selected = {};
  int _scanned = 0;
  int _total = 0;
  bool _adding = false;

  /// The saved hosts, by address (and by name), when the scan started.
  Map<String, Connection> _saved = const {};

  /// How long the last scan took.
  Duration? _took;

  var _showNew = true;
  var _showSaved = true;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void dispose() {
    _service.cancel();
    super.dispose();
  }

  void _offerRescan() => widget.rescan?._set(_phase == _Phase.done ? _startScan : null);

  Future<void> _resolve() async {
    final scope = await _service.resolveScope();
    if (!mounted) return;
    setState(() {
      _scope = scope;
      _phase = scope == null ? _Phase.unavailable : _Phase.ready;
    });
    _offerRescan();
  }

  /// The saved host [hit] is, where it is one: the same address, or the name
  /// the network gives it.
  Connection? _savedAs(LanScanHit hit) =>
      _saved[hit.host] ?? (hit.name == null ? null : _saved[hit.name!.toLowerCase()]);

  Future<void> _startScan() async {
    final scope = _scope;
    if (scope == null) return;
    List<Connection> saved;
    try {
      saved = await ref.read(connectionsDaoProvider).getAll();
    } catch (_) {
      saved = const [];
    }
    if (!mounted) return;
    setState(() {
      _phase = _Phase.scanning;
      _hits.clear();
      _selected.clear();
      _scanned = 0;
      _total = scope.hostCount;
      _saved = {for (final c in saved) c.host.toLowerCase(): c};
    });
    _offerRescan();
    final clock = Stopwatch()..start();
    await _service.scan(
      scope: scope,
      onHit: (hit) {
        if (!mounted) return;
        setState(() {
          _hits.add(hit);
          // A saved host is not added twice; what looks like a router is
          // there to see, not ticked by itself.
          if (_savedAs(hit) == null && !(describeSshBanner(hit.banner)?.routerGuess ?? false)) {
            _selected.add(hit.host);
          }
        });
      },
      onProgress: (scanned, total) {
        if (!mounted) return;
        setState(() {
          _scanned = scanned;
          _total = total;
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _phase = _Phase.done;
      _took = clock.elapsed;
    });
    _offerRescan();
  }

  void _stopScan() {
    _service.cancel();
    setState(() => _phase = _Phase.done);
    _offerRescan();
  }

  Future<void> _addSelected() async {
    if (_selected.isEmpty || _adding) return;
    setState(() => _adding = true);
    final crud = ref.read(connectionCrudProvider);
    var added = 0;
    var failedLimit = 0;
    var limitHit = false;
    for (final hit in _hits.where((h) => _selected.contains(h.host))) {
      if (limitHit) {
        failedLimit++;
        continue;
      }
      try {
        // Named as the network names it, with the icon of what it runs.
        await crud.create(
          label: hit.name ?? hit.host,
          host: hit.host,
          port: 22,
          iconId: describeSshBanner(hit.banner)?.osIcon,
        );
        added++;
      } on StateError {
        limitHit = true;
        failedLimit++;
      }
    }
    if (!mounted) return;
    setState(() => _adding = false);
    widget.onAdded(added, failedLimit);
  }

  /// [a] before [b]: what looks like a router after the rest, then by the
  /// last part of their addresses.
  static int _byAddress(LanScanHit a, LanScanHit b) {
    int router(LanScanHit h) => (describeSshBanner(h.banner)?.routerGuess ?? false) ? 1 : 0;
    int last(String ip) => int.tryParse(ip.split('.').last) ?? 0;
    final r = router(a) - router(b);
    return r != 0 ? r : last(a.host).compareTo(last(b.host));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    if (_phase == _Phase.resolving) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_phase == _Phase.unavailable) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.wifiOff, size: 44, color: AppColors.textSecondary.withValues(alpha: 0.5)),
              const SizedBox(height: 12),
              Text(
                l10n.networkScanUnavailable,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
      );
    }

    final scope = _scope!;
    final fresh = [for (final h in _hits) if (_savedAs(h) == null) h]..sort(_byAddress);
    final saved = [for (final h in _hits) if (_savedAs(h) != null) h]..sort(_byAddress);
    final shown = [if (_showNew) ...fresh, if (_showSaved) ...saved];
    final done = _phase == _Phase.done;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_phase == _Phase.ready)
          // Before Start: exactly what will be touched, and that nothing is
          // until Start is tapped.
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.divider, width: 0.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(LucideIcons.network, size: 18, color: ZestTokens.textSecondary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.networkScanScope(scope.cidr),
                        style: TextStyle(fontSize: 13, color: AppColors.onSurface, height: 1.3),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.networkScanExplainAction,
                  style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ],
            ),
          )
        else
          // Which network, which range and port; how long the scan took.
          Row(
            key: const ValueKey('lan-scope-line'),
            children: [
              Icon(scope.networkName == null ? LucideIcons.network : LucideIcons.wifi,
                  size: 15, color: ZestTokens.textTertiary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  [
                    if (scope.networkName case final ssid?) Redactable.network(ssid).displayIn(ref),
                    scope.cidr,
                    l10n.networkScanPort,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: ZestTokens.textTertiary),
                ),
              ),
              if (done && _took != null) ...[
                const SizedBox(width: 8),
                Text(l10n.networkScanDoneIn((_took!.inMilliseconds / 1000).ceil()),
                    key: const ValueKey('lan-done-in'),
                    style: TextStyle(fontSize: 12.5, color: ZestTokens.textTertiary)),
              ],
            ],
          ),
        const SizedBox(height: 10),

        if (_phase == _Phase.scanning)
          _ProgressRow(
            label: l10n.networkScanProgress(_scanned, _total),
            onStop: _stopScan,
            stopLabel: l10n.networkScanStop,
          )
        else if (done && _hits.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ImportFilterChip(
                key: const ValueKey('lan-chip-new'),
                label: l10n.importPickNewCount(fresh.length),
                selected: _showNew,
                onTap: () => setState(() => _showNew = !_showNew),
              ),
              ImportFilterChip(
                key: const ValueKey('lan-chip-saved'),
                label: l10n.networkScanSavedCount(saved.length),
                selected: _showSaved,
                onTap: () => setState(() => _showSaved = !_showSaved),
              ),
            ],
          ),
        const SizedBox(height: 10),

        Expanded(
          child: _hits.isEmpty
              ? Center(
                  child: Text(
                    done ? l10n.networkScanEmpty : '',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                )
              : ListView(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: ZestTokens.surfaceRaised,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: ZestTokens.borderSubtle, width: 0.5),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          for (final (i, hit) in shown.indexed)
                            _HitRow(
                              key: ValueKey('lan-hit-${hit.host}'),
                              hit: hit,
                              saved: _savedAs(hit),
                              divider: i < shown.length - 1,
                              selected: _selected.contains(hit.host),
                              onChanged: _adding
                                  ? null
                                  : (on) => setState(() => on ? _selected.add(hit.host) : _selected.remove(hit.host)),
                            ),
                        ],
                      ),
                    ),
                    if (done)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                        child: Text(
                          l10n.networkScanHow,
                          key: const ValueKey('lan-how'),
                          style: TextStyle(fontSize: 12.5, height: 1.5, color: ZestTokens.textTertiary),
                        ),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 12),

        if (_phase == _Phase.ready)
          FilledButton.icon(
            onPressed: _startScan,
            icon: const Icon(LucideIcons.radar),
            label: Text(l10n.networkScanStart),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.brandOrange,
              minimumSize: const Size(double.infinity, 48),
            ),
          )
        else if (done) ...[
          // The one orange button: what the person came for.
          if (fresh.isNotEmpty)
            FilledButton.icon(
              key: const ValueKey('lan-add'),
              onPressed: _adding || _selected.isEmpty ? null : _addSelected,
              icon: _adding
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(LucideIcons.plus),
              label: Text(l10n.networkScanAddN(_selected.length)),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.brandOrange,
                minimumSize: const Size(double.infinity, 48),
              ),
            ),
          if (widget.rescan == null) ...[
            if (fresh.isNotEmpty) const SizedBox(height: 4),
            TextButton.icon(
              key: const ValueKey('lan-rescan'),
              onPressed: _startScan,
              icon: const Icon(LucideIcons.refreshCw, size: 16),
              label: Text(l10n.networkScanRescan),
              style: TextButton.styleFrom(foregroundColor: ZestTokens.textSecondary),
            ),
          ],
        ],
      ],
    );
  }
}

/// One host that answered: its system's icon in a neutral tile, the name the
/// network gives it (else its address) over what answered on port 22, and its
/// tick; a saved host says so, with a check in place of the tick.
class _HitRow extends ConsumerWidget {
  const _HitRow({
    super.key,
    required this.hit,
    required this.saved,
    required this.divider,
    required this.selected,
    required this.onChanged,
  });

  final LanScanHit hit;
  final Connection? saved;
  final bool divider;
  final bool selected;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final info = describeSshBanner(hit.banner);
    final address = Redactable.address(hit.host).displayIn(ref);
    final saved = this.saved;
    final String title;
    final bool titleIsAddress;
    final List<String> line;
    if (saved != null) {
      title = Redactable.host(saved.label).displayIn(ref);
      titleIsAddress = false;
      line = [address, l10n.networkScanAlreadySaved];
    } else {
      final name = hit.name;
      title = name == null ? address : Redactable.host(name).displayIn(ref);
      titleIsAddress = name == null;
      line = [
        if (name != null) address,
        if (info != null) info.summary else '${latencyText(hit.latencyMs)} ms',
        if (info?.routerGuess ?? false) l10n.networkScanRouterGuess,
      ];
    }
    final row = Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        border: divider ? Border(bottom: BorderSide(color: ZestTokens.borderSubtle, width: 0.5)) : null,
      ),
      child: Row(
        children: [
          OsIcon(osId: info?.osIcon ?? 'server', size: 34, color: ZestTokens.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: titleIsAddress ? 'JetBrainsMono' : null,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: ZestTokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  line.join(' · '),
                  key: ValueKey('lan-line-${hit.host}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: ZestTokens.textTertiary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 40,
            height: 40,
            child: saved != null
                ? Icon(LucideIcons.checkCircle2, key: ValueKey('lan-saved-${hit.host}'), size: 18, color: ZestTokens.statusHealthy)
                : Checkbox(
                    value: selected,
                    activeColor: ZestTokens.brand,
                    checkColor: const Color(0xFF1A0D04),
                    side: BorderSide(color: ZestTokens.borderStrong, width: 1.5),
                    onChanged: onChanged == null ? null : (v) => onChanged!(v ?? false),
                  ),
          ),
        ],
      ),
    );
    return Opacity(
      opacity: saved != null ? 0.6 : 1,
      child: saved != null || onChanged == null
          ? row
          : InkWell(onTap: () => onChanged!(!selected), child: row),
    );
  }
}

class _ProgressRow extends StatelessWidget {
  const _ProgressRow({
    required this.label,
    required this.onStop,
    required this.stopLabel,
  });
  final String label;
  final VoidCallback onStop;
  final String stopLabel;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: AppColors.onSurface,
            ),
          ),
        ),
        TextButton(onPressed: onStop, child: Text(stopLabel)),
      ],
    );
  }
}
