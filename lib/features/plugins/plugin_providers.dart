import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:zest_ssh_core/dartssh2.dart' show SSHSession;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart' show TreeSpace;
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_blocklist_sync.dart';
import 'package:zestssh/features/plugins/plugin_host_scope.dart';
import 'package:zestssh/utils/host_address.dart' show hostWithPort;
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_network_guard.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/providers/core_providers.dart' show treeDatabaseProvider;
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/providers/terminal_providers.dart' show activeSessionsProvider;
import 'package:zestssh/services/profiles/active_profile.dart';
import 'package:zestssh/services/profiles/keychain.dart';
import 'package:zestssh/services/ssh_connection_factory.dart' show MonitorExecOutcome;
import 'package:zestssh/utils/command_text.dart' show CommandText;

/// Keychain entry name storing the per-profile random 256-bit AES-GCM key for [PluginKvStore].
const String kPluginKvKeychainEntry = 'plugin_kv_aes256_key_v1';

/// Compile-time pinned offline Ed25519 root public key (32 raw bytes, base64).
/// When unset or invalid, [parsePinnedPluginRootPublicKey] fails closed to the
/// all-zero placeholder key so no marketplace plugin or blocklist can verify.
const String _kEnvPluginRootPubKeyB64 = String.fromEnvironment('ZEST_PLUGIN_ROOT_PUBKEY_B64');

/// Placeholder offline root Ed25519 public key (32 zero bytes until release signing ceremony
/// provisions the production Affluent Labs offline root key). The all-zero key is a point of
/// small order, under which a made-up signature would pass the plain verifier; every plugin
/// signature check goes through verifyEd25519Strict (ed25519_strict.dart), which refuses such a
/// key before checking, so nothing verifies under this placeholder.
final SimplePublicKey _kPlaceholderRootPublicKey = SimplePublicKey(
  List<int>.filled(32, 0),
  type: KeyPairType.ed25519,
);

/// Parses a base64-encoded 32-byte Ed25519 root public key from build configuration.
/// Always fails closed to [_kPlaceholderRootPublicKey] if empty, malformed, or wrong length.
SimplePublicKey parsePinnedPluginRootPublicKey(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return _kPlaceholderRootPublicKey;
  try {
    final decoded = base64Decode(trimmed);
    if (decoded.length != 32) return _kPlaceholderRootPublicKey;
    if (decoded.every((b) => b == 0)) return _kPlaceholderRootPublicKey;
    return SimplePublicKey(decoded, type: KeyPairType.ed25519);
  } catch (_) {
    return _kPlaceholderRootPublicKey;
  }
}

/// Resolves a durable, profile-scoped local-only directory for plugin state (blocklist high-water
/// mark + encrypted KV store). NEVER uses temporary OS directories (`Directory.systemTemp`).
Directory resolveDurablePluginStorageDir() {
  final active = Profiles.current;
  if (active != null) {
    return Directory(p.join(active.dir.path, 'plugins'));
  }
  if (Platform.isWindows) {
    final localAppData = Platform.environment['LOCALAPPDATA'] ?? Platform.environment['APPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      return Directory(p.join(localAppData, 'ZestSSH', 'plugins'));
    }
  } else if (Platform.isMacOS) {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return Directory(p.join(home, 'Library', 'Application Support', 'ZestSSH', 'plugins'));
    }
  } else {
    final xdg = Platform.environment['XDG_DATA_HOME'];
    if (xdg != null && xdg.isNotEmpty) {
      return Directory(p.join(xdg, 'zestssh', 'plugins'));
    }
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return Directory(p.join(home, '.local', 'share', 'zestssh', 'plugins'));
    }
  }
  throw StateError('No durable profile or application support directory available for plugin state.');
}

/// Loads or generates a cryptographically random 256-bit AES-GCM key stored in the profile's
/// OS-backed [appKeychain] (Windows DPAPI / macOS Keychain / Linux secret service / mobile keystore).
Future<SecretKey> loadOrCreatePluginKvSecretKey({FlutterSecureStorage? keychain}) async {
  final store = keychain ?? appKeychain;
  final existing = await store.read(key: kPluginKvKeychainEntry);
  if (existing != null && existing.isNotEmpty) {
    final bytes = base64Decode(existing);
    if (bytes.length == 32) {
      return SecretKey(bytes);
    }
  }
  final rng = Random.secure();
  final fresh = List<int>.generate(32, (_) => rng.nextInt(256));
  await store.write(key: kPluginKvKeychainEntry, value: base64Encode(fresh));
  return SecretKey(fresh);
}

/// Derives an independent 256-bit domain-separated subkey using HKDF-SHA256 so KV encryption
/// and persisted consent HMAC verification NEVER reuse the same raw key material.
Future<SecretKey> derivePluginSubkey(SecretKey masterKey, String infoLabel) async {
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  return hkdf.deriveKey(
    secretKey: masterKey,
    nonce: const <int>[],
    info: utf8.encode(infoLabel),
  );
}

final _kTerminalSecretLine = RegExp(
  r'((?:password|passphrase|passwd|secret|api[_-]?key|access[_-]?token|authorization)\s*[:=]\s*(?:bearer\s+|basic\s+)?|\bbearer\s+)(\S+)',
  caseSensitive: false,
);
final _kTerminalPemPrivateBlock = RegExp(
  r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----',
);

/// Redacts obvious secrets and private key blocks from terminal scrollback before handing
/// lines to a plugin via `terminal.read`.
String redactPluginTerminalOutput(String raw) {
  var out = raw.replaceAll(_kTerminalPemPrivateBlock, '[REDACTED PRIVATE KEY]');
  out = out.replaceAllMapped(_kTerminalSecretLine, (m) => '${m.group(1)}[REDACTED]');
  return out;
}

/// Overrideable durable, profile-scoped directory storing persisted plugin blocklist watermarks
/// and encrypted plugin KV state (excluded from vault sync).
final pluginStorageDirProvider = Provider<Directory>((ref) => resolveDurablePluginStorageDir());

/// Overrideable async loader for the per-profile random 256-bit AES-GCM key protecting
/// [PluginKvStore] at rest via OS-backed [appKeychain] (zero hardcoded key material).
final pluginKvKeyLoaderProvider = Provider<Future<SecretKey> Function()>((ref) {
  return () => loadOrCreatePluginKvSecretKey();
});

/// Overrideable pinned offline Ed25519 root public key for package & blocklist verification.
final pluginRootPublicKeyProvider = Provider<SimplePublicKey>(
  (ref) => parsePinnedPluginRootPublicKey(_kEnvPluginRootPubKeyB64),
);

/// Interactive confirmation & step-up delegate bridge for [pluginRuntimeProvider].
/// Defaults strictly to FAIL-CLOSED (`false`) whenever no UI surface is attached.
class PluginUiApprovalBridge implements PluginActionApprover {
  Future<bool> Function({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  })? _confirmActionHandler;

  Future<bool> Function(String pluginId, PluginPermission permission)? _personalStepUpHandler;
  Future<bool> Function(String pluginId, PluginPermission permission)? _osAuthStepUpHandler;

  bool get hasOsAuthHandler => _osAuthStepUpHandler != null;

  void attach({
    required Future<bool> Function({
      required String pluginId,
      required String pluginName,
      required PluginTrustTier trustTier,
      required String callName,
      required String hostId,
      required String summary,
    }) confirmAction,
    required Future<bool> Function(String pluginId, PluginPermission permission) personalStepUp,
    Future<bool> Function(String pluginId, PluginPermission permission)? osAuthStepUp,
  }) {
    _confirmActionHandler = confirmAction;
    _personalStepUpHandler = personalStepUp;
    _osAuthStepUpHandler = osAuthStepUp;
  }

  void detach() {
    _confirmActionHandler = null;
    _personalStepUpHandler = null;
    _osAuthStepUpHandler = null;
  }

  Future<bool> requestPersonalStepUp(String pluginId, PluginPermission permission) async {
    final handler = _personalStepUpHandler;
    if (handler == null) return false;
    return handler(pluginId, permission);
  }

  Future<bool> requestOsStepUp(String pluginId, PluginPermission permission) async {
    final handler = _osAuthStepUpHandler;
    if (handler == null) return false;
    return handler(pluginId, permission);
  }

  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async {
    final handler = _confirmActionHandler;
    if (handler == null) return false;
    return handler(
      pluginId: pluginId,
      pluginName: pluginName,
      trustTier: trustTier,
      callName: callName,
      hostId: hostId,
      summary: summary,
    );
  }
}

/// Shared fail-closed interactive approval/step-up bridge attached by [PluginsPage] while visible.
final pluginUiApprovalBridgeProvider = Provider<PluginUiApprovalBridge>((ref) {
  return PluginUiApprovalBridge();
});

/// Production plugin host backend wired to the open [AppDatabase] for scoped `hosts.list` and
/// safe `hosts.write` updates, to live SSH exec sessions for `commands.run` and `terminal.read`,
/// and to [GuardedPluginHttpClient] for pinned-IP HTTPS fetches.
class ZestAppPluginBackend implements PluginHostBackend {
  ZestAppPluginBackend({
    AppDatabase? Function()? readDatabase,
    Future<Map<String, Object?>> Function(String hostId, String command)? runSshCommand,
    String? Function(String sessionId)? readSessionHostId,
    String Function(String sessionId, int lines)? readSessionTerminal,
    GuardedPluginHttpClient? httpClient,
  })  : _readDatabase = readDatabase,
        _runSshCommand = runSshCommand,
        _readSessionHostId = readSessionHostId,
        _readSessionTerminal = readSessionTerminal,
        _http = httpClient ?? GuardedPluginHttpClient();

  final AppDatabase? Function()? _readDatabase;
  final Future<Map<String, Object?>> Function(String hostId, String command)? _runSshCommand;
  final String? Function(String sessionId)? _readSessionHostId;
  final String Function(String sessionId, int lines)? _readSessionTerminal;
  final GuardedPluginHttpClient _http;

  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async {
    if (allowedHostIds.isEmpty) return const [];
    final db = _readDatabase?.call();
    if (db == null) return const [];
    final all = await db.connectionsDao.getAll();
    final q = query?.trim().toLowerCase();
    final out = <Map<String, Object?>>[];
    for (final c in all) {
      if (!allowedHostIds.contains(c.id)) continue;
      if (q != null && q.isNotEmpty) {
        final hay = '${c.label} ${c.host} ${c.username ?? ''}'.toLowerCase();
        if (!hay.contains(q)) continue;
      }
      out.add({
        'id': c.id,
        'name': c.label,
        'address': c.host,
        'port': c.port,
        'protocol': c.protocol,
        'user': c.username ?? '',
        'group': c.groupId,
      });
    }
    return out;
  }

  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async {
    final runner = _runSshCommand;
    if (runner == null) {
      throw StateError('No active SSH command runner attached to this plugin context.');
    }
    return runner(hostId, command);
  }

  @override
  Future<String?> hostIdForSession(String sessionId) async => _readSessionHostId?.call(sessionId);

  @override
  Future<String> readTerminal(String sessionId, {required int lines}) async =>
      _readSessionTerminal?.call(sessionId, lines) ?? '';

  @override
  Future<void> writeSftp(String hostId, String remotePath, String content) async =>
      throw StateError('No active SFTP session attached to this plugin context.');

  @override
  Future<void> managePortForward(String hostId, Map<String, Object?> spec) async =>
      throw StateError('No active port forward controller attached to this plugin context.');

  @override
  Future<void> writeHost(String hostId, Map<String, Object?> patch) async {
    final db = _readDatabase?.call();
    if (db == null) throw StateError('No open profile database available.');
    final existing = await db.connectionsDao.getById(hostId);
    if (existing == null) throw StateError('Host "$hostId" not found.');
    final name = patch['name'] is String ? patch['name'] as String : null;
    final notes = patch['notes'] is String ? patch['notes'] as String : null;
    if (name != null) {
      await db.connectionsDao.updateConnection(
        existing
            .copyWith(
              label: name,
              note: notes != null ? Value(notes) : Value(existing.note),
              updatedAt: DateTime.now().toUtc(),
            )
            .toCompanion(true),
      );
    } else if (notes != null) {
      await db.connectionsDao.updateNote(hostId, notes);
    }
  }

  @override
  Future<Map<String, Object?>> manageKey(String hostId, Map<String, Object?> action) async =>
      throw StateError('No active SSH key management transport attached to this plugin context.');

  @override
  Future<Map<String, Object?>> fetchHttps(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    List<InternetAddress> vettedAddresses = const [],
    Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri redirectTarget)? validateRedirect,
  }) async {
    if (validateRedirect == null || vettedAddresses.isEmpty) {
      throw const PluginNetworkBlockedException(
        'dns_failed',
        'Refused HTTPS fetch without vetted addresses and redirect guard.',
      );
    }
    return _http.fetch(
      initialUri: uri,
      initialAddresses: vettedAddresses,
      validateRedirect: validateRedirect,
      method: method,
      headers: headers,
      body: body,
    );
  }
}

/// Collects capped stdout/stderr and the REAL SSH process exit status from an [SSHSession]
/// (or test stream pair). NEVER manufactures exit code `0` when the exit status is missing,
/// timed out, or non-zero.
Future<Map<String, Object?>> collectPluginCommandOutput({
  required Stream<Uint8List> stdout,
  required Stream<Uint8List> stderr,
  required Future<void> done,
  required int? Function() readExitCode,
  Duration timeout = const Duration(seconds: 15),
  int maxBytes = 1024 * 1024,
}) async {
  final outBuf = BytesBuilder(copy: false);
  final errBuf = BytesBuilder(copy: false);
  var outTotal = 0;
  var errTotal = 0;

  Future<void> drain(Stream<Uint8List> stream, BytesBuilder target, int Function() getTotal, void Function(int) setTotal) async {
    await for (final chunk in stream) {
      final remaining = maxBytes - getTotal();
      if (remaining <= 0) continue;
      final take = chunk.length <= remaining ? chunk : Uint8List.sublistView(chunk, 0, remaining);
      target.add(take);
      setTotal(getTotal() + take.length);
    }
  }

  try {
    await Future.wait([
      drain(stdout, outBuf, () => outTotal, (v) => outTotal = v),
      drain(stderr, errBuf, () => errTotal, (v) => errTotal = v),
      done,
    ]).timeout(timeout);
  } on TimeoutException {
    return {
      'output': utf8.decode(outBuf.takeBytes(), allowMalformed: true),
      'stderr': utf8.decode(errBuf.takeBytes(), allowMalformed: true),
      'exitCode': -1,
      'timedOut': true,
    };
  }

  final rawCode = readExitCode();
  return {
    'output': utf8.decode(outBuf.takeBytes(), allowMalformed: true),
    'stderr': utf8.decode(errBuf.takeBytes(), allowMalformed: true),
    'exitCode': rawCode ?? -1,
  };
}

/// Runs a single command on an open [SSHSession] and returns real exit status + output.
Future<Map<String, Object?>> collectPluginSshSession(
  SSHSession session, {
  Duration timeout = const Duration(seconds: 15),
  int maxBytes = 1024 * 1024,
}) =>
    collectPluginCommandOutput(
      stdout: session.stdout,
      stderr: session.stderr,
      done: session.done,
      readExitCode: () => session.exitCode,
      timeout: timeout,
      maxBytes: maxBytes,
    );

/// Shared local-first [PluginRuntimeManager] provider for the ZestSSH 6.0 Plugin Platform.
/// Wires durable profile-scoped blocklist watermarks, OS-keychain-backed AES-256-GCM KV storage,
/// live database host access, and pinned-IP guarded HTTPS transport.
final pluginRuntimeProvider = Provider<PluginRuntimeManager>((ref) {
  final dir = ref.watch(pluginStorageDirProvider);
  final rootKey = ref.watch(pluginRootPublicKeyProvider);
  final masterKeyLoader = ref.watch(pluginKvKeyLoaderProvider);
  final bridge = ref.watch(pluginUiApprovalBridgeProvider);
  final blocklistFile = File(p.join(dir.path, 'blocklist_state.json'));
  final kvFile = File(p.join(dir.path, 'plugin_kv.enc.json'));
  final registryFile = File(p.join(dir.path, 'installed_plugins.json'));
  Future<SecretKey> kvSubkeyLoader() async => derivePluginSubkey(await masterKeyLoader(), 'zestssh-plugin-kv-v1');
  Future<SecretKey> consentMacSubkeyLoader() async =>
      derivePluginSubkey(await masterKeyLoader(), 'zestssh-plugin-consent-mac-v1');
  AppDatabase? readDb() {
    try {
      return ref.read(treeDatabaseProvider);
    } catch (_) {
      return null;
    }
  }

  return PluginRuntimeManager(
    // Every plugin is free; using them is part of Squeezed.
    mayUsePlugins: () => ref.read(isProProvider),
    verifier: PluginPackageVerifier(pinnedRootPublicKey: rootKey),
    blocklist: PluginBlocklistStore(
      pinnedRootPublicKey: rootKey,
      stateFile: blocklistFile,
    ),
    kvStore: PluginKvStore(
      backingFile: kvFile,
      encryptionKeyLoader: kvSubkeyLoader,
    ),
    registryFile: registryFile,
    consentMacKeyLoader: consentMacSubkeyLoader,
    stepUp: StandardStepUpAuthenticator(
      hasOsOrAppLockAuth: bridge.hasOsAuthHandler,
      onOsAuth: bridge.requestOsStepUp,
      onPersonalLocalConfirm: bridge.requestPersonalStepUp,
    ),
    approver: bridge,
    backend: ZestAppPluginBackend(
      readDatabase: readDb,
      readSessionHostId: (sessionId) {
        try {
          final connId = ref.read(activeSessionsProvider)[sessionId]?.connectionId;
          if (connId == null) return null;
          final space = ref.read(activeSessionsProvider.notifier).spaceOfConnection(connId);
          // Plugins are personal-space only in 6.0; refuse team-space sessions.
          if (space != null && space is! TreeSpace) return null;
          return connId;
        } catch (_) {
          return null;
        }
      },
      readSessionTerminal: (sessionId, lines) {
        try {
          final term = ref.read(activeSessionsProvider)[sessionId]?.session?.terminal;
          if (term == null) return '';
          final buf = term.buffer;
          final total = buf.lines.length;
          final start = (total - lines).clamp(0, total);
          final out = <String>[];
          for (var i = start; i < total; i++) {
            out.add(buf.lines[i].getText().trimRight());
          }
          return redactPluginTerminalOutput(out.join('\n'));
        } catch (_) {
          return '';
        }
      },
      runSshCommand: (hostId, command) async {
        final db = readDb();
        if (db == null) {
          throw StateError('No open profile database available.');
        }
        final conn = await db.connectionsDao.getById(hostId);
        if (conn == null) {
          throw StateError('Host "$hostId" not found.');
        }
        final opened = await ref.read(activeSessionsProvider.notifier).openExecClient(conn);
        if (opened.outcome != MonitorExecOutcome.ok || opened.service == null) {
          throw StateError('Could not open SSH exec session for "${conn.label}" (${opened.outcome.name}).');
        }
        final svc = opened.service!;
        try {
          final session = await svc.client.execute(CommandText.script(command));
          try {
            return await collectPluginSshSession(session);
          } finally {
            session.close();
          }
        } finally {
          try {
            await svc.disconnect();
          } catch (_) {/* best-effort teardown */}
        }
      },
    ),
  );
});

/// Configured Marketplace Worker base URL (`--dart-define=ZEST_MARKETPLACE_URL=https://...`).
/// Empty until the production Cloudflare Worker deployment ceremony populates it.
final pluginMarketplaceBaseUrlProvider = Provider<String>((ref) {
  return const String.fromEnvironment('ZEST_MARKETPLACE_URL', defaultValue: '');
});

/// Returns true when [rawUrl] is a non-empty HTTPS URL (or localhost HTTP for tests).
bool isValidMarketplaceBaseUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return false;
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null) return false;
  return parsed.scheme == 'https' ||
      (parsed.scheme == 'http' && (parsed.host == '127.0.0.1' || parsed.host == 'localhost'));
}

/// Marketplace client provider: wires real [HttpMarketplaceClient] whenever
/// [pluginMarketplaceBaseUrlProvider] is configured, and falls back cleanly to offline mode
/// when no marketplace URL is provisioned.
final pluginMarketplaceProvider = Provider<MarketplaceClient>((ref) {
  final rawUrl = ref.watch(pluginMarketplaceBaseUrlProvider).trim();
  if (isValidMarketplaceBaseUrl(rawUrl)) {
    return HttpMarketplaceClient(baseUrl: Uri.parse(rawUrl));
  }
  return StandInMarketplaceClient(simulateOffline: true);
});

/// Loads personal-space hosts and groups (`treeDatabaseProvider` only, never team/Orchard
/// databases) for the PluginsPage host scope picker.
final pluginPersonalHostCatalogLoaderProvider = Provider<Future<PluginHostScopeCatalog> Function()>((ref) {
  return () async {
    try {
      final db = ref.read(treeDatabaseProvider);
      final connections = await db.connectionsDao.getAll();
      final groups = await db.connectionGroupsDao.getAll();
      return PluginHostScopeCatalog(
        hosts: [
          for (final c in connections)
            PluginScopeHost(
              id: c.id,
              label: c.label,
              address: hostWithPort(c.host, c.port),
              groupId: c.groupId,
            ),
        ],
        groups: [
          for (final g in groups) PluginScopeGroup(id: g.id, name: g.name),
        ],
      );
    } catch (_) {
      return const PluginHostScopeCatalog();
    }
  };
});

/// Signed plugin blocklist refresh service wired to the active profile's plugin storage dir.
final pluginBlocklistSyncProvider = Provider<PluginBlocklistSyncService>((ref) {
  final rawUrl = ref.watch(pluginMarketplaceBaseUrlProvider).trim();
  final configured = isValidMarketplaceBaseUrl(rawUrl);
  final dir = ref.watch(pluginStorageDirProvider);
  return PluginBlocklistSyncService(
    runtime: ref.watch(pluginRuntimeProvider),
    marketplace: ref.watch(pluginMarketplaceProvider),
    marketplaceConfigured: configured,
    stateFile: File(p.join(dir.path, kBlocklistSyncStateFileName)),
  );
});
