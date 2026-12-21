import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';

/// Default minimum interval between automatic app-start blocklist checks.
const Duration kDefaultBlocklistSyncInterval = Duration(hours: 24);

/// Local-only file name inside the plugin storage directory recording the last
/// blocklist refresh attempt timestamp.
const String kBlocklistSyncStateFileName = 'blocklist_sync.json';

/// Outcome of a signed plugin blocklist refresh attempt.
enum BlocklistSyncStatus {
  /// No valid marketplace URL is configured (`ZEST_MARKETPLACE_URL` empty/invalid).
  skippedNotConfigured,

  /// A non-forced check occurred within [PluginBlocklistSyncService.minInterval]
  /// of the previous attempt.
  skippedThrottled,

  /// The network request failed, timed out, or returned a non-200 / empty body.
  fetchFailed,

  /// No plugin is installed on this device, so nothing was asked.
  skippedNoPlugins,

  /// The downloaded payload failed JSON, Ed25519 signature, or monotonic sequence checks.
  rejected,

  /// The signed blocklist update was verified, persisted, and applied to installed plugins.
  applied,
}

/// Result returned by [PluginBlocklistSyncService.sync].
class BlocklistSyncResult {
  const BlocklistSyncResult({
    required this.status,
    this.pausedPluginCount = 0,
    this.reason,
  });

  final BlocklistSyncStatus status;
  final int pausedPluginCount;
  final String? reason;
}

/// Fetches the signed marketplace revocation list (`/v1/blocklist.json`),
/// applies it through [PluginRuntimeManager.applyBlocklistUpdate], and pauses
/// any installed plugin that is now blocked.
///
/// Rules:
/// - Never fetches when [marketplaceConfigured] is false.
/// - Automatic startup checks are throttled to at most once every [minInterval]
///   (default 24 h), persisted in [stateFile] inside the plugin storage dir.
/// - All failures (offline, 5xx, timeout, bad signature, disk I/O) are silent
///   and leave existing blocklist state and installed plugins untouched.
/// - Never sends account, device, or installed plugin identifiers.
class PluginBlocklistSyncService {
  PluginBlocklistSyncService({
    required this.runtime,
    required this.marketplace,
    required this.marketplaceConfigured,
    this.stateFile,
    this.minInterval = kDefaultBlocklistSyncInterval,
    this.fetchTimeout = const Duration(seconds: 6),
    DateTime Function()? clock,
  }) : _clock = clock ?? _nowUtc;

  static DateTime _nowUtc() => DateTime.now().toUtc();

  final PluginRuntimeManager runtime;
  final MarketplaceClient marketplace;
  final bool marketplaceConfigured;
  final File? stateFile;
  final Duration minInterval;
  final Duration fetchTimeout;
  final DateTime Function() _clock;

  DateTime? _lastAttemptUtc;
  Future<BlocklistSyncResult>? _inFlight;

  /// Timestamp (UTC) of the most recent fetch attempt, restored lazily from [stateFile].
  DateTime? get lastAttemptUtc => _lastAttemptUtc ?? _readLastAttemptFromDisk();

  /// Fires a silent background refresh that never throws or blocks callers.
  void syncInBackground({bool force = false}) {
    unawaited(sync(force: force));
  }

  /// Fetches and applies the signed blocklist when configured and due (or [force] is true).
  /// Never throws; any network, timeout, verification, or I/O error returns a
  /// structured [BlocklistSyncResult] leaving existing state untouched.
  Future<BlocklistSyncResult> sync({bool force = false}) {
    if (!marketplaceConfigured) {
      return Future.value(const BlocklistSyncResult(status: BlocklistSyncStatus.skippedNotConfigured));
    }
    final active = _inFlight;
    if (active != null) return active;

    if (!force) {
      final last = lastAttemptUtc;
      final now = _clock().toUtc();
      if (last != null && !now.isBefore(last) && now.difference(last) < minInterval) {
        return Future.value(const BlocklistSyncResult(status: BlocklistSyncStatus.skippedThrottled));
      }
    }

    final future = _doSync(force: force);
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    });
  }

  Future<BlocklistSyncResult> _doSync({required bool force}) async {
    try {
      // The check at the app's start is for the plugins installed here: with
      // none, nothing is asked over the network, and no plugin key or file is
      // made. Opening the Plugins page asks in any case.
      if (!force) {
        if (runtime.installedPlugins.isEmpty && !(runtime.registryFile?.existsSync() ?? false)) {
          return const BlocklistSyncResult(status: BlocklistSyncStatus.skippedNoPlugins);
        }
        await runtime.initializeFromDisk();
        if (runtime.installedPlugins.isEmpty) {
          return const BlocklistSyncResult(status: BlocklistSyncStatus.skippedNoPlugins);
        }
      }
      final now = _clock().toUtc();
      _lastAttemptUtc = now;
      _writeLastAttemptToDisk(now);

      await runtime.initializeFromDisk();

      String? rawJson;
      try {
        rawJson = await marketplace.fetchSignedBlocklist().timeout(fetchTimeout);
      } catch (_) {
        return const BlocklistSyncResult(status: BlocklistSyncStatus.fetchFailed);
      }
      if (rawJson == null || rawJson.trim().isEmpty) {
        return const BlocklistSyncResult(status: BlocklistSyncStatus.fetchFailed);
      }

      final beforePausedIds = {
        for (final p in runtime.installedPlugins)
          if (!p.enabled) p.manifest.id,
      };
      final outcome = await runtime.applyBlocklistUpdate(rawJson);
      if (!outcome.accepted) {
        return BlocklistSyncResult(
          status: BlocklistSyncStatus.rejected,
          reason: outcome.reason,
        );
      }
      final newlyPaused = runtime.installedPlugins
          .where((p) => !p.enabled && !beforePausedIds.contains(p.manifest.id))
          .length;
      return BlocklistSyncResult(
        status: BlocklistSyncStatus.applied,
        pausedPluginCount: newlyPaused,
      );
    } catch (_) {
      return const BlocklistSyncResult(status: BlocklistSyncStatus.fetchFailed);
    }
  }

  DateTime? _readLastAttemptFromDisk() {
    final file = stateFile;
    if (file == null || !file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, Object?>) return null;
      final raw = decoded['lastAttemptUtc'] as String?;
      final parsed = raw != null ? DateTime.tryParse(raw) : null;
      if (parsed != null) {
        _lastAttemptUtc = parsed.toUtc();
      }
      return _lastAttemptUtc;
    } catch (_) {
      return null;
    }
  }

  void _writeLastAttemptToDisk(DateTime atUtc) {
    final file = stateFile;
    if (file == null) return;
    try {
      file.parent.createSync(recursive: true);
      final payload = jsonEncode({'lastAttemptUtc': atUtc.toUtc().toIso8601String()});
      final tmp = File('${file.path}.tmp');
      tmp.writeAsStringSync(payload, flush: true);
      if (file.existsSync()) {
        try {
          file.deleteSync();
        } catch (_) {}
      }
      tmp.renameSync(file.path);
    } catch (_) {
      // Best-effort persistence only: never interrupt startup or blocklist checks.
    }
  }
}
