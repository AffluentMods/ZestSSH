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
import 'package:zestssh/features/scripting/script_api.dart' show ScriptCallError;
import 'package:zestssh/providers/core_providers.dart' show databaseSessionProvider, treeDatabaseProvider;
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

/// A phone's own folder for the app, which only the system can name ([preparePluginStorage]).
Directory? _phoneBase;

/// Finds where plugins are kept on a device without profiles (a phone or a tablet). Awaited before
/// the Plugins page is shown and before the check at the app's start.
Future<void> preparePluginStorage() async {
  if (Profiles.current == null) _phoneBase = await ProfilePaths.base();
}

/// Where the plugins of the open profile are kept: their packages, what was allowed, their data and
/// the blocklist. In the profile's own folder on a computer, in the app's on a phone; never a
/// temporary folder. Never synced.
Directory resolveDurablePluginStorageDir() {
  final base = Profiles.current?.dir ?? _phoneBase;
  if (base == null) throw StateError('The folder for plugins was not looked up yet.');
  return Directory(p.join(base.path, kPluginFolderName));
}

/// The folder's name, which the wipe of this device's data goes by too.
const String kPluginFolderName = 'plugins';

/// Loads or generates a cryptographically random 256-bit AES-GCM key stored in the profile's
/// OS-backed [appKeychain] (Windows DPAPI / macOS Keychain / Linux secret service / mobile keystore).
///
/// With [mayCreate] false (there are files the key made) a key that is not there is an error, never
/// a new key: a new one would open nothing, and what the lost one opens may come back with a
/// keychain that was locked.
Future<SecretKey> loadOrCreatePluginKvSecretKey({FlutterSecureStorage? keychain, bool mayCreate = true}) async {
  final store = keychain ?? appKeychain;
  final existing = await store.read(key: kPluginKvKeychainEntry);
  if (existing != null && existing.isNotEmpty) {
    final bytes = base64Decode(existing);
    if (bytes.length == 32) {
      return SecretKey(bytes);
    }
  }
  if (!mayCreate) throw StateError('The key of the plugin files is not in the keychain.');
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
///
/// It follows the open profile: another account's plugins are another folder.
final pluginStorageDirProvider = Provider<Directory>((ref) {
  ref.watch(databaseSessionProvider);
  return resolveDurablePluginStorageDir();
});

/// Done once the folder for plugins is known ([preparePluginStorage]).
final pluginStorageReadyProvider = FutureProvider<void>((ref) {
  ref.watch(databaseSessionProvider);
  return preparePluginStorage();
});

/// The files the key in the keychain made.
const _kKeyedFiles = ['installed_plugins.json', 'plugin_kv.enc.json'];

/// Overrideable async loader for the per-profile random 256-bit AES-GCM key protecting
/// [PluginKvStore] at rest via OS-backed [appKeychain] (zero hardcoded key material).
final pluginKvKeyLoaderProvider = Provider<Future<SecretKey> Function()>((ref) {
  final dir = ref.watch(pluginStorageDirProvider);
  return () => loadOrCreatePluginKvSecretKey(
        mayCreate: !_kKeyedFiles.any((f) => File(p.join(dir.path, f)).existsSync()),
      );
});

/// Puts a new key in the keychain where the plugins' key is gone for good.
final pluginConsentKeyResetProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    await loadOrCreatePluginKvSecretKey();
  };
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

  Object? _attached;

  /// Gives what [detach] takes: a page that goes away after another took its
  /// place must not take that one's questions with it.
  Object attach({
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
    return _attached = Object();
  }

  void detach(Object attached) {
    if (!identical(attached, _attached)) return;
    _attached = null;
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
    List<({String id, String title})> Function()? readSessions,
    String Function(String sessionId, int lines)? readSessionTerminal,
    GuardedPluginHttpClient? httpClient,
  })  : _readDatabase = readDatabase,
        _runSshCommand = runSshCommand,
        _readSessionHostId = readSessionHostId,
        _readSessions = readSessions,
        _readSessionTerminal = readSessionTerminal,
        _http = httpClient ?? GuardedPluginHttpClient();

  final AppDatabase? Function()? _readDatabase;
  final Future<Map<String, Object?>> Function(String hostId, String command)? _runSshCommand;
  final String? Function(String sessionId)? _readSessionHostId;
  final List<({String id, String title})> Function()? _readSessions;
  final String Function(String sessionId, int lines)? _readSessionTerminal;
  final GuardedPluginHttpClient _http;

  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async {
    if (allowedHostIds.isEmpty) return const [];
    final db = _readDatabase?.call();
    if (db == null) return const [];
    final all = await db.connectionsDao.getAll();
    final groups = {for (final g in await db.connectionGroupsDao.getAll()) g.id: g.name};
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
        'group': groups[c.groupId],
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
  Future<List<Map<String, Object?>>> listSessions(Set<String> allowedHostIds) async => [
        for (final s in _readSessions?.call() ?? const <({String id, String title})>[])
          // The host is asked for as terminal.read does: by the app's own record of the session.
          if (_readSessionHostId?.call(s.id) case final String hostId when allowedHostIds.contains(hostId))
            {'id': s.id, 'hostId': hostId, 'title': s.title},
      ];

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

/// Why no command was run on a host, in words a plugin can show.
String pluginConnectProblem(MonitorExecOutcome outcome, {String? detail}) => switch (outcome) {
      MonitorExecOutcome.needsCredentials =>
        'It needs a password or a key that is not saved. Save it in the host, or connect to it once.',
      MonitorExecOutcome.needsHostKeyReview => 'Its host key is new or has changed. Connect to it once to look at it.',
      MonitorExecOutcome.signInRefused => 'It refused the saved sign-in.',
      MonitorExecOutcome.notEligible when detail != null && detail.startsWith('protocol=') => 'It is not an SSH host.',
      MonitorExecOutcome.notEligible => 'It may not be connected to from here${detail == null ? '' : ' ($detail)'}.',
      _ => 'It could not be reached.',
    };

/// Shared local-first [PluginRuntimeManager] provider for the ZestSSH 6.0 Plugin Platform.
/// Wires durable profile-scoped blocklist watermarks, OS-keychain-backed AES-256-GCM KV storage,
/// live database host access, and pinned-IP guarded HTTPS transport.
final pluginRuntimeProvider = Provider<PluginRuntimeManager>((ref) {
  final dir = ref.watch(pluginStorageDirProvider);
  final rootKey = ref.watch(pluginRootPublicKeyProvider);
  // Read once for this runtime: after a switch of account the keychain gives
  // another profile's key, and nothing of this one's may be signed with it.
  final loadMasterKey = ref.watch(pluginKvKeyLoaderProvider);
  Future<SecretKey>? masterKey;
  Future<SecretKey> masterKeyLoader() async {
    final loading = masterKey ??= loadMasterKey();
    try {
      return await loading;
    } catch (_) {
      if (identical(masterKey, loading)) masterKey = null;
      rethrow;
    }
  }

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

  final runtime = PluginRuntimeManager(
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
      readSessions: () => [
        for (final s in ref.read(activeSessionsProvider).entries)
          if (s.value.session?.terminal != null) (id: s.key, title: s.value.connectionLabel),
      ],
      readSessionTerminal: (sessionId, lines) {
        try {
          final term = ref.read(activeSessionsProvider)[sessionId]?.session?.terminal;
          if (term == null) return '';
          final buf = term.buffer;
          // The rows under the last line printed are empty: not part of what is on it.
          var total = buf.lines.length;
          while (total > 0 && buf.lines[total - 1].getText().trim().isEmpty) {
            total--;
          }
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
          throw const ScriptCallError('failed', 'ZestSSH is locked.');
        }
        final conn = await db.connectionsDao.getById(hostId);
        if (conn == null) {
          throw const ScriptCallError('unknown_host', 'The host is no longer saved.');
        }
        final opened = await ref.read(activeSessionsProvider.notifier).openExecClient(conn);
        if (opened.outcome != MonitorExecOutcome.ok || opened.service == null) {
          throw ScriptCallError('connect_failed', pluginConnectProblem(opened.outcome, detail: opened.detail));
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
  ref.onDispose(runtime.close);
  return runtime;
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
