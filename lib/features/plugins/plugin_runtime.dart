import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' hide Hmac;

import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_network_guard.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/utils/error_kind.dart';

/// Default per-event CPU budget for plugin execution (B1/B2 watchdog).
const Duration kPluginEventCpuBudget = Duration(milliseconds: 2000);

/// What a plugin call answers where the plan has no plugins: every plugin is
/// free, using them is part of Personal Pro - Squeezed.
const String kPluginsNeedSqueezed = 'Using plugins needs Personal Pro - Squeezed.';

/// Whether version [a] of a plugin comes after version [b].
bool isNewerPluginVersion(String a, String b) => _compareSemver(a, b) > 0;

/// How long a run may last with the waits on the person and on servers.
const Duration kPluginRunLimit = Duration(hours: 1);

/// Consecutive watchdog violations before a plugin is automatically disabled.
const int kPluginMaxWatchdogViolations = 3;

/// Strict ALLOWLIST of host metadata fields editable by plugins via `hosts.write`.
/// Everything else (`hostKeyPin`, `known_hosts`, `strictHostKeyChecking`, `jumpHost`,
/// `identityFile`, `proxy`, `host`, `port`, `username`, `password`, etc.) is refused by default!
const Set<String> _kAllowedHostPatchKeys = {
  'name',
  'notes',
};

/// Canonical OpenSSH SHA-256 fingerprint syntax (`SHA256:<43 base64 chars>`).
final _kCanonicalSshFingerprint = RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$');

/// Activity log entry emitted on every host-touching plugin call (`actor: "plugin:<id>"`).
class PluginActivityEntry {
  const PluginActivityEntry({
    required this.timestampUtc,
    required this.actor,
    required this.callName,
    this.hostId,
    required this.outcome,
    this.summary = '',
  });

  final DateTime timestampUtc;
  final String actor;
  final String callName;
  final String? hostId;
  final String outcome;
  final String summary;
}

/// App-owned confirmation delegate for highest-risk per-action calls (`commands.run`,
/// `sftp.write`, `hosts.write`, `keys.manage`).
abstract interface class PluginActionApprover {
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  });
}

/// Backend executor for authorized Tier 1 plugin actions (real SSH/SFTP/HTTP in app, fakes in tests).
abstract interface class PluginHostBackend {
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query});
  Future<Map<String, Object?>> runCommand(String hostId, String command);

  /// Trusted session registry lookup: returns the actual hostId bound to [sessionId], or null
  /// if [sessionId] does not exist. Authorization for `terminal.read` ALWAYS binds to this
  /// trusted hostId rather than trusting any caller-supplied hostId argument.
  Future<String?> hostIdForSession(String sessionId);

  /// The terminals open now on [allowedHostIds], and no others.
  Future<List<Map<String, Object?>>> listSessions(Set<String> allowedHostIds);
  Future<String> readTerminal(String sessionId, {required int lines});
  Future<void> writeSftp(String hostId, String remotePath, String content);
  Future<void> managePortForward(String hostId, Map<String, Object?> spec);
  Future<void> writeHost(String hostId, Map<String, Object?> patch);
  Future<Map<String, Object?>> manageKey(String hostId, Map<String, Object?> action);

  /// Performs an HTTPS fetch using the pre-vetted [vettedAddresses] from [PluginNetworkGuard]
  /// and re-validating every redirect hop through [validateRedirect] before dialing.
  Future<Map<String, Object?>> fetchHttps(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    List<InternetAddress> vettedAddresses = const [],
    Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri redirectTarget)? validateRedirect,
  });
}

/// What changed between an installed plugin and an incoming update (driving fresh consent + step-up).
class PluginUpdateConsentDiff {
  const PluginUpdateConsentDiff({
    required this.downgradedFromVerified,
    required this.addedPermissions,
    required this.addedDomains,
  });

  final bool downgradedFromVerified;
  final Set<PluginPermission> addedPermissions;
  final Set<String> addedDomains;

  bool get requiresFreshConsent =>
      downgradedFromVerified || addedPermissions.isNotEmpty || addedDomains.isNotEmpty;
}

/// Runtime state of one installed plugin.
class InstalledPlugin {
  InstalledPlugin({
    required this.package,
    this.enabled = true,
    Set<PluginPermission>? grantedPermissions,
    Set<String>? grantedHostIds,
    Set<String>? approvedDomains,
  })  : grantedPermissions = grantedPermissions ?? <PluginPermission>{},
        grantedHostIds = grantedHostIds ?? <String>{},
        approvedDomains = approvedDomains ?? <String>{};

  /// Whether it was off, and why, in what was saved, where that could not be
  /// checked ([PluginRuntimeManager.startConsentOver] keeps it off).
  bool savedAsOff = false;
  String? savedOffReason;

  VerifiedPluginPackage package;
  bool enabled;

  /// Tier 1 permissions explicitly toggled ON by user with step-up (all OFF by default on install!).
  final Set<PluginPermission> grantedPermissions;

  /// Explicit HostScope IDs granted to this plugin (empty by default: zero host visibility!).
  final Set<String> grantedHostIds;

  /// Approved HTTPS domains (subset of manifest.domains explicitly consented to).
  final Set<String> approvedDomains;

  int watchdogViolations = 0;
  String? disabledReason;

  /// Monotonic authorization revision bumped on every state/permission/HostScope/policy/blocklist
  /// mutation so pending per-action confirmation prompts are invalidated if authorization changes.
  int authRevision = 0;

  final renderedPanels = <String, Map<String, Object?>>{};

  PluginManifest get manifest => package.manifest;
  PluginLineageKey get lineage => package.lineage;
  PluginTrustTier get trustTier => package.trustTier;
}

/// Host-side calls exposed to the plugin QuickJS-ng prelude (`zest.*` API v2).
const List<ScriptCall> kPluginBridgeCalls = [
  ScriptCall(
    name: 'plugin.panels.render',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('panelId', ScriptParamType.string, 'Panel id.', maxLength: 128),
      ScriptParam('treeJson', ScriptParamType.string, 'JSON described-screen panel tree.', maxLength: 512 * 1024),
    ],
    returns: 'null',
    about: 'Renders a validated described-screen panel.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'plugin.storage.get',
    kind: ScriptCallKind.function,
    params: [ScriptParam('key', ScriptParamType.string, 'Key name.', maxLength: 256)],
    returns: 'string | null',
    about: 'Reads a local plugin KV value.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'plugin.storage.set',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('key', ScriptParamType.string, 'Key name.', maxLength: 256),
      ScriptParam('value', ScriptParamType.string, 'Value text.', maxLength: 300 * 1024),
    ],
    returns: 'null',
    about: 'Writes a local plugin KV value.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'plugin.storage.delete',
    kind: ScriptCallKind.function,
    params: [ScriptParam('key', ScriptParamType.string, 'Key name.', maxLength: 256)],
    returns: 'null',
    about: 'Deletes a local plugin KV value.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'plugin.storage.list',
    kind: ScriptCallKind.function,
    params: [],
    returns: 'string[]',
    about: 'Lists local plugin KV keys.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'plugin.hosts.list',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('query', ScriptParamType.string, 'Optional filter.', required: false, positional: false, maxLength: 256),
    ],
    returns: 'ZestHost[]',
    about: 'Lists scoped hosts.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'plugin.commands.run',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('hostId', ScriptParamType.string, 'Scoped host id.', maxLength: 128),
      ScriptParam('command', ScriptParamType.string, 'Command line.', maxLength: 4096),
    ],
    returns: '{ output, exitCode }',
    about: 'Runs a command on a scoped host with per-action confirmation.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  ScriptCall(
    name: 'plugin.terminal.sessions',
    kind: ScriptCallKind.function,
    params: [],
    returns: '{ id, hostId, title }[]',
    about: 'Lists the terminals open on scoped hosts.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'plugin.terminal.read',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('hostId', ScriptParamType.string, 'Scoped host id.', maxLength: 128),
      ScriptParam('sessionId', ScriptParamType.string, 'Session id.', maxLength: 128),
      ScriptParam('lines', ScriptParamType.integer, 'Lines count.', required: false, positional: false, min: 1, max: 2000),
    ],
    returns: 'string',
    about: 'Reads terminal output for a scoped session.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'plugin.sftp.write',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('hostId', ScriptParamType.string, 'Scoped host id.', maxLength: 128),
      ScriptParam('remotePath', ScriptParamType.string, 'Remote file path.', maxLength: 1024),
      ScriptParam('content', ScriptParamType.string, 'File text.', maxLength: 2 * 1024 * 1024),
    ],
    returns: 'null',
    about: 'Writes a remote file over SFTP with per-action confirmation.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  ScriptCall(
    name: 'plugin.hosts.write',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('hostId', ScriptParamType.string, 'Scoped host id.', maxLength: 128),
      ScriptParam('patchJson', ScriptParamType.string, 'JSON host patch.', maxLength: 16384),
    ],
    returns: 'null',
    about: 'Edits allowed host fields (never host key pins or secrets).',
    readsOnly: false,
    sendsToServer: false,
    needsYes: true,
  ),
  ScriptCall(
    name: 'plugin.keys.manage',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('hostId', ScriptParamType.string, 'Scoped host id.', maxLength: 128),
      ScriptParam('actionJson', ScriptParamType.string, 'JSON public key action.', maxLength: 32768),
    ],
    returns: '{ ok, backedUpPath? }',
    about: 'Manages authorized_keys public keys with backup and per-key confirmation.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  ScriptCall(
    name: 'plugin.network.fetch',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('url', ScriptParamType.string, 'HTTPS URL.', maxLength: 2048),
      ScriptParam('method', ScriptParamType.string, 'HTTP method.', required: false, positional: false, maxLength: 16),
      ScriptParam('body', ScriptParamType.string, 'Optional request body.', required: false, positional: false, maxLength: 512 * 1024),
      ScriptParam('headersJson', ScriptParamType.string, 'JSON request headers.', required: false, positional: false, maxLength: 16384),
    ],
    returns: '{ status, body }',
    about: 'Makes an SSRF-guarded HTTPS call strictly to an approved domain.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: false,
  ),
];

final Map<String, ScriptCall> kPluginBridgeCallsByName = {
  for (final c in kPluginBridgeCalls) c.name: c,
};

/// JavaScript API v2 prelude injected inside the plugin QuickJS-ng sandbox.
/// Notice `pluginId` is NEVER passed from JS: the host derives identity strictly from the handle!
/// [event]: the panel action that started this run, null for the person's Run.
String pluginSandboxPrelude({String? event}) => '''
(function() {
  const __runEvent = ${jsonEncode(event)};
''' + r'''
  const __callPlugin = (name, args) => __zestCall(name, __stringify(args || {}));
  const __handlers = new Map();
  globalThis.__zestDispatchEvent = async (eventName, payload) => {
    const list = __handlers.get(eventName) || [];
    let last = null;
    for (const fn of list) {
      last = await fn(payload);
    }
    return last;
  };

  globalThis.zest = __freeze({
    panels: __freeze({
      render: (panelId, tree) => __callPlugin('plugin.panels.render', { panelId: __String(panelId), treeJson: __stringify(tree) }),
    }),
    storage: __freeze({
      get: (key) => __callPlugin('plugin.storage.get', { key: __String(key) }),
      set: (key, value) => __callPlugin('plugin.storage.set', { key: __String(key), value: __String(value) }),
      delete: (key) => __callPlugin('plugin.storage.delete', { key: __String(key) }),
      list: () => __callPlugin('plugin.storage.list', {}),
    }),
    run: __freeze({ event: __runEvent }),
    events: __freeze({
      on: (event, fn) => {
        const k = __String(event);
        if (!__handlers.has(k)) __handlers.set(k, []);
        __handlers.get(k).push(fn);
      },
    }),
    commands: __freeze({
      register: () => {},
      run: (hostId, command) => __callPlugin('plugin.commands.run', { hostId: __String(hostId), command: __String(command) }),
    }),
    hosts: __freeze({
      list: (query) => __callPlugin('plugin.hosts.list', query ? { query: __String(query) } : {}),
      write: (hostId, patch) => __callPlugin('plugin.hosts.write', { hostId: __String(hostId), patchJson: __stringify(patch) }),
    }),
    terminal: __freeze({
      sessions: () => __callPlugin('plugin.terminal.sessions', {}),
      read: (hostId, sessionId, lines) => __callPlugin('plugin.terminal.read', {
        hostId: __String(hostId),
        sessionId: __String(sessionId),
        ...(lines !== undefined ? { lines: Number(lines) } : {}),
      }),
    }),
    sftp: __freeze({
      write: (hostId, remotePath, content) => __callPlugin('plugin.sftp.write', {
        hostId: __String(hostId),
        remotePath: __String(remotePath),
        content: __String(content),
      }),
    }),
    keys: __freeze({
      manage: (hostId, action) => __callPlugin('plugin.keys.manage', {
        hostId: __String(hostId),
        actionJson: __stringify(action),
      }),
    }),
    network: __freeze({
      fetch: (url, init) => __callPlugin('plugin.network.fetch', {
        url: __String(url),
        ...(init && init.method ? { method: __String(init.method) } : {}),
        ...(init && init.body ? { body: __String(init.body) } : {}),
        ...(init && init.headers ? { headersJson: __stringify(init.headers) } : {}),
      }),
    }),
  });
})();
''';

/// Central manager for installing, updating, granting permissions, enforcing policy/blocklist,
/// and executing plugins inside QuickJS-ng through ONE host-side authorization gate (B2, B11, B14).
class PluginRuntimeManager {
  PluginRuntimeManager({
    required this.verifier,
    required this.blocklist,
    required this.kvStore,
    required this.stepUp,
    required this.approver,
    required this.backend,
    this.registryFile,
    this.consentMacKeyLoader,
    this.dnsLookup,
    this.eventCpuBudget = kPluginEventCpuBudget,
    this.mayUsePlugins,
    ScriptRunner? runner,
  }) : _runner = runner ?? ScriptRunner();

  final PluginPackageVerifier verifier;
  final PluginBlocklistStore blocklist;
  final PluginKvStore kvStore;
  final StepUpAuthenticator stepUp;
  final PluginActionApprover approver;
  final PluginHostBackend backend;

  /// Optional local-only registry file persisting installed `.zestplugin` archives, grants,
  /// HostScope, and enabled state across offline restarts.
  final File? registryFile;

  /// Profile-bound OS-keychain-backed secret key loader used to HMAC-SHA256 authenticate
  /// persisted user consent records (`grantedPermissions`, `grantedHostIds`, `approvedDomains`)
  /// bound to each plugin's lineage so tampering on disk cannot silently elevate grants.
  final Future<SecretKey> Function()? consentMacKeyLoader;
  final DnsLookupFn? dnsLookup;
  final Duration eventCpuBudget;

  /// Whether the person's plan has plugins, asked at every install, run and
  /// call. Without it nothing is installed or run; what is installed stays,
  /// and can be turned off, have its permissions taken back and be removed.
  final bool Function()? mayUsePlugins;
  final ScriptRunner _runner;

  final _packageBytesById = <String, Uint8List>{};
  final _sideloadIdsById = <String, String>{};
  Future<void> _registryWriteChain = Future<void>.value();
  Future<void>? _initFuture;
  var _consentUnverified = false;
  var _closed = false;
  final _runs = <String, ScriptRun>{};

  /// What of the saved file could not be read as a plugin this app may run
  /// (a package this build does not trust): kept in the file as it was.
  final _kept = <Map<String, Object?>>[];

  /// Why what was changed last is not saved, null where it is.
  String? get saveError => _saveError;
  String? _saveError;

  /// Whether [pluginId] is running now.
  bool isRunning(String pluginId) => _runs.containsKey(pluginId);

  /// Ends this runtime (the profile closed, ZestSSH locked): what runs is
  /// stopped, and nothing is saved by it any more.
  void close() {
    _closed = true;
    for (final run in _runs.values.toList()) {
      run.stop();
    }
  }

  /// Reads the saved plugins again after [consentUnverified]: the keychain may
  /// be open now. True where what was allowed could be checked.
  Future<bool> retryConsent() async {
    if (!_consentUnverified) return true;
    _consentUnverified = false;
    _installed.clear();
    _packageBytesById.clear();
    _sideloadIdsById.clear();
    await kvStore.loadFromDisk();
    await loadInstalledFromDisk();
    return !_consentUnverified;
  }

  /// Gives up on what was allowed before, where its key is gone for good: the
  /// plugins stay, with every permission off, no host chosen and no data.
  /// [newKey] puts a new key in the place of the lost one.
  Future<void> startConsentOver(Future<void> Function() newKey) async {
    await newKey();
    await kvStore.startOver();
    for (final p in _installed.values) {
      // (One that was off before stays off.)
      p.enabled = !p.savedAsOff;
      p.disabledReason = p.savedAsOff ? p.savedOffReason : null;
      p.watchdogViolations = 0;
      p.grantedPermissions.clear();
      p.grantedHostIds.clear();
      p.approvedDomains.clear();
      p.authRevision++;
    }
    _consentUnverified = false;
    recheckInstalledAgainstBlocklist(persist: false);
    _persistRegistrySync();
    await flushRegistry();
  }

  /// True when persisted plugin consent could not be authenticated (e.g. keychain locked or
  /// replaced key). While true, persisted records on disk are preserved untouched and plugins
  /// start with ZERO risky permissions and EMPTY HostScope.
  bool get consentUnverified => _consentUnverified;

  /// Restores persisted blocklist watermark, encrypted KV store, and authenticated plugin
  /// installations on startup (safe and idempotent; concurrent callers await the same load).
  Future<void> initializeFromDisk() {
    return _initFuture ??= _doInitializeFromDisk();
  }

  Future<void> _doInitializeFromDisk() async {
    await blocklist.loadFromStateFile();
    await kvStore.loadFromDisk();
    await loadInstalledFromDisk();
    // The key opened what was allowed, and not the plugins' data: that file is
    // damaged, and would refuse everything a plugin keeps from now on.
    if (kvStore.isDamaged && !_consentUnverified && _installed.values.any((p) => p.enabled)) {
      await kvStore.startOver();
    }
  }

  /// Waits for all pending authenticated registry writes to finish flushing to disk.
  Future<void> flushRegistry() => _registryWriteChain;

  TeamPluginPolicy? _teamPolicy;
  int _lastTeamPolicySeq = 0;

  /// Current verified Team Plugin Policy (read-only; can ONLY be attached via [applySignedTeamPolicy]).
  TeamPluginPolicy? get teamPolicy => _teamPolicy;

  final _installed = <String, InstalledPlugin>{};
  final activityLog = <PluginActivityEntry>[];

  /// Verifies the Ed25519 signature and monotonic sequence of [policy] before attaching it.
  /// Bumps `authRevision` on every installed plugin so pending confirmations are re-validated.
  Future<({bool accepted, String? reason})> applySignedTeamPolicy(
    TeamPluginPolicy policy,
    SimplePublicKey teamPublicKey,
  ) async {
    if (policy.seq < _lastTeamPolicySeq) {
      return (
        accepted: false,
        reason: 'Team plugin policy rollback rejected (seq ${policy.seq} < $_lastTeamPolicySeq).',
      );
    }
    final valid = await policy.verifySignature(teamPublicKey);
    if (!valid) {
      return (accepted: false, reason: 'Team plugin policy Ed25519 signature verification failed.');
    }
    _teamPolicy = policy;
    _lastTeamPolicySeq = policy.seq;
    _bumpAllAuthRevisions();
    return (accepted: true, reason: null);
  }

  /// Applies a signed blocklist update, bumps `authRevision` on all installed plugins so
  /// any in-flight confirmation prompt is immediately invalidated, and immediately pauses
  /// any installed plugin that is now blocked by the updated revocation list.
  Future<({bool accepted, String? reason})> applyBlocklistUpdate(String rawJson) async {
    final res = await blocklist.applyUpdate(rawJson);
    // Only a plugin the list now stops has its open questions voided: the same
    // list again, fetched as the page opens, changes nothing for the others.
    if (res.accepted) recheckInstalledAgainstBlocklist();
    return res;
  }

  /// Re-checks every installed plugin against the current [blocklist] via
  /// `checkAllowed` and pauses any that are blocked. Does NOT pause plugins
  /// when a blocklist is merely expired; an expired list keeps applying its
  /// existing revocations until a newer signed list arrives.
  int recheckInstalledAgainstBlocklist({bool persist = true}) {
    var pausedCount = 0;
    var backOn = false;
    for (final plugin in _installed.values) {
      final blocked = blocklist.checkAllowed(
        pluginId: plugin.manifest.id,
        trustTier: plugin.trustTier,
        packageDigestSha256: plugin.package.packageDigestSha256,
        publisherKeyId: plugin.package.publisherKeyId,
        publisherPublicKeySha256: plugin.package.publisherPublicKeySha256,
        marketplaceKeyId: plugin.package.marketplaceKeyId,
        officialKeyId: plugin.package.officialKeyId,
      );
      if (blocked != null && (plugin.enabled || plugin.disabledReason != blocked)) {
        plugin.enabled = false;
        plugin.disabledReason = blocked;
        plugin.authRevision++;
        pausedCount++;
      } else if (blocked == null && !plugin.enabled && plugin.disabledReason == kPluginBlocklistUnreadable) {
        // Off only because the list could not be read: it can be now.
        plugin.enabled = true;
        plugin.disabledReason = null;
        backOn = true;
      }
    }
    if ((pausedCount > 0 || backOn) && persist) {
      _persistRegistrySync();
    }
    return pausedCount;
  }

  void _bumpAllAuthRevisions() {
    for (final p in _installed.values) {
      p.authRevision++;
    }
  }

  List<InstalledPlugin> get installedPlugins => List.unmodifiable(_installed.values);
  InstalledPlugin? getPlugin(String pluginId) => _installed[pluginId];

  /// A random id for a sideloaded plugin's own lineage (16 random bytes, hex).
  static String newSideloadInstallId() {
    final rnd = Random.secure();
    return 'local-${List<int>.generate(16, (_) => rnd.nextInt(256)).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }

  /// Whether a download is the plugin the person chose ([expectId]).
  static void _isThe(String? expectId, VerifiedPluginPackage pkg) {
    if (expectId == null || expectId == pkg.manifest.id) return;
    throw PluginVerificationException('other_plugin', 'The marketplace answered with another plugin (${pkg.manifest.id}).');
  }

  /// Installs a verified `.zestplugin` archive. ALL Tier 1 risky permissions start OFF and
  /// `HostScope` starts empty (zero host visibility).
  Future<InstalledPlugin> install(
    Uint8List zipBytes, {
    bool allowSideload = false,
    String? sideloadInstallId,
    String? expectId,
  }) async {
    if (!(mayUsePlugins?.call() ?? true)) {
      throw const PluginVerificationException('needs_squeezed', kPluginsNeedSqueezed);
    }
    if (_initFuture != null) {
      await _initFuture;
    }
    // A sideload's lineage id is made here when none is given and kept in the
    // registry below: without it the next start would verify the package into
    // a new lineage, its consent record would no longer match, and the plugin
    // would come back off with its stored data under the old lineage.
    if (allowSideload && (sideloadInstallId == null || sideloadInstallId.isEmpty)) {
      sideloadInstallId = newSideloadInstallId();
    }
    final pkg = await verifier.verify(
      zipBytes,
      allowSideload: allowSideload,
      sideloadInstallId: sideloadInstallId,
      revokedKeyIds: blocklist.current?.revokedKeyIds ?? const {},
    );

    _isThe(expectId, pkg);

    if (_installed.containsKey(pkg.manifest.id)) {
      throw PluginVerificationException(
        'already_installed',
        'Plugin "${pkg.manifest.id}" is already installed. Use update() for signed updates or uninstall first.',
      );
    }

    final blocked = blocklist.checkAllowed(
      pluginId: pkg.manifest.id,
      trustTier: pkg.trustTier,
      packageDigestSha256: pkg.packageDigestSha256,
      publisherKeyId: pkg.publisherKeyId,
      publisherPublicKeySha256: pkg.publisherPublicKeySha256,
      marketplaceKeyId: pkg.marketplaceKeyId,
      officialKeyId: pkg.officialKeyId,
    );
    if (blocked != null) {
      throw PluginVerificationException('blocklisted', blocked);
    }

    final policyErr = teamPolicy?.evaluate(
      manifest: pkg.manifest,
      tier: pkg.trustTier,
      effectivePermissions: const {},
    );
    if (policyErr != null) {
      throw PluginVerificationException('policy_blocked', policyErr);
    }

    final entry = InstalledPlugin(package: pkg);
    _installed[pkg.manifest.id] = entry;
    _packageBytesById[pkg.manifest.id] = Uint8List.fromList(zipBytes);
    if (allowSideload && sideloadInstallId != null) {
      _sideloadIdsById[pkg.manifest.id] = sideloadInstallId;
    }
    _persistRegistrySync();
    return entry;
  }

  /// What was allowed, and to exactly which package: one put in its place in
  /// the saved file is another, though the same publisher signed it.
  static String _canonicalConsentRecord({
    required String lineageKey,
    required String packageDigest,
    required String tier,
    required bool enabled,
    required List<String> grantedPermissions,
    required List<String> grantedHostIds,
    required List<String> approvedDomains,
  }) =>
      jsonEncode({
        'domain': 'zestssh-plugin-consent-v2',
        'lineage': lineageKey,
        'package': packageDigest,
        'tier': tier,
        'enabled': enabled,
        'grantedPermissions': [...grantedPermissions]..sort(),
        'grantedHostIds': [...grantedHostIds]..sort(),
        'approvedDomains': [...approvedDomains]..sort(),
      });

  Future<String?> _computeConsentMac(String canonicalJson) async {
    final loader = consentMacKeyLoader;
    if (loader == null) return null;
    try {
      final key = await loader();
      final keyBytes = await key.extractBytes();
      final mac = Hmac(sha256, keyBytes).convert(utf8.encode(canonicalJson));
      return base64Encode(mac.bytes);
    } catch (_) {
      return null;
    }
  }

  /// Persists installed plugin archives and HMAC-SHA256-authenticated consent records atomically
  /// to [registryFile]. Refuses to overwrite [registryFile] while [consentUnverified] is true
  /// so a locked keychain never wipes saved plugin consent records.
  void _persistRegistrySync() {
    final file = registryFile;
    if (file == null || _closed) return;
    if (_consentUnverified) {
      // Kept as it was, and what was just changed is not: said, not lost in silence.
      _saveError = 'KeychainLocked';
      return;
    }
    final snapshot = <Map<String, Object?>>[];
    for (final p in _installed.values) {
      final zipBytes = _packageBytesById[p.manifest.id];
      if (zipBytes == null) continue;
      final perms = [for (final perm in p.grantedPermissions) perm.id]..sort();
      final hosts = p.grantedHostIds.toList()..sort();
      final domains = p.approvedDomains.toList()..sort();
      snapshot.add({
        'id': p.manifest.id,
        'lineage': p.lineage.storageKey,
        'package': p.package.packageDigestSha256,
        'tier': p.trustTier.name,
        'zipBase64': base64Encode(zipBytes),
        'allowSideload': p.trustTier == PluginTrustTier.sideload,
        if (_sideloadIdsById[p.manifest.id] != null) 'sideloadInstallId': _sideloadIdsById[p.manifest.id],
        'enabled': p.enabled,
        'disabledReason': p.disabledReason,
        'watchdogViolations': p.watchdogViolations,
        'grantedPermissions': perms,
        'grantedHostIds': hosts,
        'approvedDomains': domains,
      });
    }
    final kept = [..._kept];
    _registryWriteChain = _registryWriteChain.then((_) async {
      try {
        for (final item in snapshot) {
          final canonical = _canonicalConsentRecord(
            lineageKey: item['lineage'] as String,
            packageDigest: item['package'] as String,
            tier: item['tier'] as String,
            enabled: item['enabled'] == true,
            grantedPermissions: (item['grantedPermissions'] as List).cast<String>(),
            grantedHostIds: (item['grantedHostIds'] as List).cast<String>(),
            approvedDomains: (item['approvedDomains'] as List).cast<String>(),
          );
          final mac = await _computeConsentMac(canonical);
          if (mac != null) {
            item['consentMac'] = mac;
          }
        }
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode({'v': 1, 'plugins': [...snapshot, ...kept]}), flush: true);
        // (In the old one's place at once: never a moment with neither.)
        await tmp.rename(file.path);
        _saveError = null;
      } catch (e) {
        _saveError = errorKind(e);
      }
    });
  }

  /// Restores previously installed plugins from [registryFile] offline, re-verifying every
  /// archive's cryptographic signatures AND authenticating the consent record via HMAC-SHA256
  /// bound to the plugin's verified lineage. If consent integrity fails, restores ZERO risky
  /// permissions and EMPTY HostScope!
  Future<int> loadInstalledFromDisk() async {
    final file = registryFile;
    _kept.clear();
    if (file == null || !file.existsSync()) return 0;
    try {
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map<String, Object?>) return 0;
      final plugins = raw['plugins'];
      if (plugins is! List) return 0;
      var loaded = 0;
      for (final item in plugins) {
        if (item is! Map) continue;
        final zipB64 = item['zipBase64'] as String?;
        if (zipB64 == null || zipB64.isEmpty) continue;
        final zipBytes = base64Decode(zipB64);
        final allowSideload = item['allowSideload'] == true;
        final sideloadId = item['sideloadInstallId'] as String?;
        try {
          final pkg = await verifier.verify(
            zipBytes,
            allowSideload: allowSideload,
            sideloadInstallId: sideloadId,
            // A revoked key pauses the plugin below, with the reason shown;
            // left out here it would be gone from the page without a word.
            alreadyInstalled: true,
          );
          final rawPerms = [for (final r in (item['grantedPermissions'] as List? ?? const [])) '$r'];
          final rawHosts = [for (final h in (item['grantedHostIds'] as List? ?? const [])) '$h'];
          final rawDomains = [for (final d in (item['approvedDomains'] as List? ?? const [])) '$d'];
          final enabled = item['enabled'] != false;

          // Verify HMAC-SHA256 integrity of consent record bound to verified pkg.lineage!
          var consentAuthentic = false;
          if (consentMacKeyLoader != null) {
            final expectedMac = await _computeConsentMac(
              _canonicalConsentRecord(
                lineageKey: pkg.lineage.storageKey,
                packageDigest: pkg.packageDigestSha256,
                tier: pkg.trustTier.name,
                enabled: enabled,
                grantedPermissions: rawPerms,
                grantedHostIds: rawHosts,
                approvedDomains: rawDomains,
              ),
            );
            final storedMac = item['consentMac'] as String?;
            // No key: nothing can be checked, and nothing is saved over it. A
            // key, and a record it did not make: that one plugin starts from
            // nothing allowed, and the others are not held up by it.
            if (expectedMac == null) _consentUnverified = true;
            consentAuthentic = expectedMac != null && storedMac != null && storedMac == expectedMac;
          }

          final grantedPerms = <PluginPermission>{};
          final grantedHosts = <String>{};
          final approvedDomains = <String>{};
          if (consentAuthentic) {
            for (final rawPerm in rawPerms) {
              final p = PluginPermission.values.where((x) => x.id == rawPerm).firstOrNull;
              if (p != null && pkg.manifest.permissionSet.contains(p)) {
                grantedPerms.add(p);
              }
            }
            grantedHosts.addAll(rawHosts);
            approvedDomains.addAll(rawDomains.toSet().intersection(pkg.manifest.domains.toSet()));
          }

          final entry = InstalledPlugin(
            package: pkg,
            enabled: consentAuthentic ? enabled : false,
            grantedPermissions: grantedPerms,
            grantedHostIds: grantedHosts,
            approvedDomains: approvedDomains,
          )
            ..disabledReason = consentAuthentic
                ? (item['disabledReason'] as String?)
                : 'What you allowed it could not be checked, so it starts with nothing allowed. Turn it on and choose again.'
            ..savedAsOff = !enabled
            ..savedOffReason = item['disabledReason'] as String?
            ..watchdogViolations = (item['watchdogViolations'] as num?)?.toInt() ?? 0;

          _installed[pkg.manifest.id] = entry;
          _packageBytesById[pkg.manifest.id] = zipBytes;
          if (sideloadId != null) _sideloadIdsById[pkg.manifest.id] = sideloadId;
          loaded++;
        } catch (_) {
          // Not one this app may run (changed, or signed for another build).
          _kept.add(Map<String, Object?>.from(item));
        }
      }
      if (loaded > 0) {
        recheckInstalledAgainstBlocklist(persist: false);
      }
      return loaded;
    } catch (_) {
      return 0;
    }
  }

  /// Updates an existing installed plugin, strictly verifying publisher-bound lineage.
  /// - Refuses sideloads overwriting an existing ID.
  /// - Refuses any package from a DIFFERENT `publisherId` (zero inherited grants or KV).
  /// - Where it goes from Verified to Unverified, or its manifest names a permission or a domain the
  ///   installed one does not, [askConsent] is asked with that ([PluginUpdateConsentDiff], read from
  ///   the verified package itself); without a yes nothing changes. What is new starts off.
  Future<({InstalledPlugin plugin, PluginUpdateConsentDiff diff})> update(
    Uint8List zipBytes, {
    Future<bool> Function(PluginUpdateConsentDiff diff)? askConsent,
    String? expectId,
  }) async {
    final pkg = await verifier.verify(
      zipBytes,
      allowSideload: false,
      revokedKeyIds: blocklist.current?.revokedKeyIds ?? const {},
    );
    _isThe(expectId, pkg);
    final existing = _installed[pkg.manifest.id];
    if (existing == null) {
      throw PluginVerificationException('not_installed', 'Plugin "${pkg.manifest.id}" is not installed.');
    }
    if (existing.trustTier == PluginTrustTier.sideload) {
      throw const PluginVerificationException(
        'sideload_update_refused',
        'Sideloaded plugins cannot be updated in place; uninstall and reinstall cleanly.',
      );
    }
    if (pkg.lineage.publisherId != existing.lineage.publisherId) {
      throw const PluginVerificationException(
        'publisher_mismatch',
        'Update rejected: publisher identity does not match the installed plugin. Grants and storage cannot transfer to another publisher.',
      );
    }

    void notBlocked() {
      final blocked = blocklist.checkAllowed(
        pluginId: pkg.manifest.id,
        trustTier: pkg.trustTier,
        packageDigestSha256: pkg.packageDigestSha256,
        publisherKeyId: pkg.publisherKeyId,
        publisherPublicKeySha256: pkg.publisherPublicKeySha256,
        marketplaceKeyId: pkg.marketplaceKeyId,
        officialKeyId: pkg.officialKeyId,
      );
      if (blocked != null) throw PluginVerificationException('blocklisted', blocked);
    }

    void notDenied() {
      final policyErr = teamPolicy?.evaluate(
        manifest: pkg.manifest,
        tier: pkg.trustTier,
        effectivePermissions: existing.grantedPermissions.intersection(pkg.manifest.permissionSet),
      );
      if (policyErr != null) throw PluginVerificationException('team_policy_denied', policyErr);
    }

    notBlocked();
    notDenied();

    if (_compareSemver(pkg.manifest.version, existing.manifest.version) < 0) {
      throw PluginVerificationException(
        'version_downgrade',
        'Update rejected: version ${pkg.manifest.version} is older than installed ${existing.manifest.version}.',
      );
    }

    final diff = PluginUpdateConsentDiff(
      downgradedFromVerified:
          existing.trustTier == PluginTrustTier.verified && pkg.trustTier == PluginTrustTier.unverified,
      addedPermissions: pkg.manifest.permissionSet.difference(existing.manifest.permissionSet),
      addedDomains: pkg.manifest.domains.toSet().difference(existing.manifest.domains.toSet()),
    );
    if (diff.requiresFreshConsent) {
      final from = existing.package;
      if (askConsent == null || !await askConsent(diff)) {
        throw const PluginVerificationException(
          'consent_required',
          'Update requires fresh explicit consent (trust tier changed or new permissions/domains requested).',
        );
      }
      // It may have been removed, updated, blocked or denied by a team's policy while the question was open.
      if (_closed || !identical(_installed[pkg.manifest.id], existing) || !identical(existing.package, from)) {
        throw const PluginVerificationException('changed_meanwhile', 'The plugin was changed meanwhile. Try the update again.');
      }
      notBlocked();
      notDenied();
    }

    // Revoke any previously granted permissions that are no longer declared in the new manifest.
    existing.grantedPermissions.retainAll(pkg.manifest.permissionSet);
    existing.approvedDomains.retainAll(pkg.manifest.domains.toSet());
    existing.package = pkg;
    existing.authRevision++;
    _packageBytesById[pkg.manifest.id] = Uint8List.fromList(zipBytes);
    _persistRegistrySync();
    return (plugin: existing, diff: diff);
  }

  /// Enables or disables [pluginId], bumping `authRevision` to invalidate pending confirmations.
  void setEnabled(String pluginId, bool enabled, {String? reason}) {
    final plugin = _installed[pluginId];
    if (plugin == null) return;
    if (enabled) {
      final blocked = blocklist.checkAllowed(
        pluginId: plugin.manifest.id,
        trustTier: plugin.trustTier,
        packageDigestSha256: plugin.package.packageDigestSha256,
        publisherKeyId: plugin.package.publisherKeyId,
        publisherPublicKeySha256: plugin.package.publisherPublicKeySha256,
        marketplaceKeyId: plugin.package.marketplaceKeyId,
        officialKeyId: plugin.package.officialKeyId,
      );
      if (blocked != null) {
        plugin.enabled = false;
        plugin.disabledReason = blocked;
        plugin.authRevision++;
        _persistRegistrySync();
        return;
      }
    }
    plugin.enabled = enabled;
    plugin.disabledReason = enabled ? null : reason;
    if (enabled) {
      plugin.watchdogViolations = 0;
    }
    plugin.authRevision++;
    _persistRegistrySync();
  }

  /// Uninstalls a plugin, invalidates any pending confirmations, and atomically wipes its KV store.
  void uninstall(String pluginId) {
    final removed = _installed.remove(pluginId);
    _packageBytesById.remove(pluginId);
    _sideloadIdsById.remove(pluginId);
    if (removed != null) {
      removed.enabled = false;
      removed.authRevision++;
      kvStore.wipe(removed.lineage);
    }
    _persistRegistrySync();
  }

  /// Grants a single Tier 1 risky permission after enforcing Team Policy and local step-up auth.
  Future<StepUpOutcome> grantPermission(
    String pluginId,
    PluginPermission permission, {
    Set<String>? approveDomains,
  }) async {
    final plugin = _installed[pluginId];
    if (plugin == null) {
      return const StepUpOutcome(approved: false, verifiedByOsOrLock: false, refusalReason: 'Plugin not installed.');
    }
    if (!plugin.manifest.permissionSet.contains(permission)) {
      return const StepUpOutcome(
        approved: false,
        verifiedByOsOrLock: false,
        refusalReason: 'Permission is not declared in the plugin manifest.',
      );
    }

    final nextPerms = {...plugin.grantedPermissions, permission};
    final policyErr = teamPolicy?.evaluate(
      manifest: plugin.manifest,
      tier: plugin.trustTier,
      effectivePermissions: nextPerms,
    );
    if (policyErr != null) {
      return StepUpOutcome(approved: false, verifiedByOsOrLock: false, refusalReason: policyErr);
    }

    final outcome = await stepUp.verifyStepUp(
      pluginId: plugin.manifest.id,
      permission: permission,
      teamRequiresStepUp: teamPolicy?.requireStepUpAuth ?? false,
    );
    if (!outcome.approved) return outcome;

    plugin.grantedPermissions.add(permission);
    if (permission == PluginPermission.network) {
      final domainsToApprove = approveDomains ?? plugin.manifest.domains.toSet();
      plugin.approvedDomains.addAll(domainsToApprove.intersection(plugin.manifest.domains.toSet()));
    }
    _persistRegistrySync();
    return outcome;
  }

  /// Revokes a single Tier 1 permission immediately and invalidates any pending confirmations.
  void revokePermission(String pluginId, PluginPermission permission) {
    final plugin = _installed[pluginId];
    if (plugin == null) return;
    plugin.grantedPermissions.remove(permission);
    if (permission == PluginPermission.network) {
      plugin.approvedDomains.clear();
    }
    plugin.authRevision++;
    _persistRegistrySync();
  }

  /// Updates the explicit HostScope IDs granted to [pluginId] and invalidates any pending confirmations.
  void setHostScope(String pluginId, Set<String> hostIds) {
    final plugin = _installed[pluginId];
    if (plugin == null) return;
    plugin.grantedHostIds
      ..clear()
      ..addAll(hostIds);
    plugin.authRevision++;
    _persistRegistrySync();
  }

  /// Runs a plugin's entrypoint (and optional event dispatch) under the 2,000 ms CPU watchdog
  /// through the centralized host-side authorization gate.
  Future<ScriptRunResult> runPlugin(
    String pluginId, {
    String? dispatchEvent,
    Object? eventPayload,
  }) async {
    // The plugins' data could not be read as ZestSSH started (a file held by
    // another program, a keychain that did not answer): it may be now.
    if (kvStore.isLockedOrCorrupted && !kvStore.isDamaged) await kvStore.loadFromDisk();
    final plugin = _installed[pluginId];
    if (plugin == null) {
      return const ScriptRunResult(
        status: ScriptRunStatus.refused,
        error: ScriptRunError(name: 'ZestError', message: 'Plugin not installed.'),
      );
    }
    final gateErr = _checkPluginRunnable(plugin);
    if (gateErr != null) {
      return ScriptRunResult(
        status: ScriptRunStatus.refused,
        error: ScriptRunError(name: 'ZestError', message: gateErr),
      );
    }

    // One at a time: two would share the panel and the person's questions.
    if (_runs.containsKey(pluginId)) {
      return const ScriptRunResult(
        status: ScriptRunStatus.refused,
        error: ScriptRunError(name: 'ZestError', message: 'It is still running.'),
      );
    }
    // What Run shows is this run's: never the last one's panel after a failure.
    if (dispatchEvent == null) plugin.renderedPanels.clear();

    final host = _PluginDispatchHost(manager: this, plugin: plugin);
    final rawSrc = plugin.package.entrySource;
    final eventCall = dispatchEvent == null
        ? ''
        : '\nawait globalThis.__zestDispatchEvent(${jsonEncode(dispatchEvent)}, ${jsonEncode(eventPayload)});';
    final isTs = plugin.manifest.entry.endsWith('.ts');
    final source = '${isTs ? '// zest-language: typescript\n' : ''}$rawSrc$eventCall';

    // Watchdog enforces CPU execution budget while EXCLUDING time paused on user confirmation dialogs.
    var watchdogTimedOut = false;
    final run = _runner.start(
      source,
      host,
      // Its own time is measured below. This is the end of a run nobody
      // answers: the questions of a long list of servers fit well inside it.
      timeout: kPluginRunLimit,
      extraPrelude: pluginSandboxPrelude(event: dispatchEvent),
      extraCalls: kPluginBridgeCallsByName,
      allowExtraLanguages: true,
    );
    // Measured, not counted in ticks: a tick the app misses (a busy screen, a
    // computer that slept) during a wait is not the plugin's time.
    _runs[pluginId] = run;
    host.activeTime.start();
    final ticker = Timer.periodic(const Duration(milliseconds: 25), (t) {
      if (host.awaitingApproval) return;
      if (host.activeTime.elapsed >= eventCpuBudget) {
        watchdogTimedOut = true;
        t.cancel();
        run.stop();
      }
    });
    final ScriptRunResult rawRes;
    try {
      rawRes = await run.done;
    } finally {
      _runs.remove(pluginId);
    }
    ticker.cancel();
    host.activeTime.stop();

    final res = watchdogTimedOut
        ? const ScriptRunResult(
            status: ScriptRunStatus.timeout,
            error: ScriptRunError(name: 'TimeoutError', message: 'It took more than its 2 seconds, and was stopped.'),
          )
        : rawRes;

    if (watchdogTimedOut) {
      plugin.watchdogViolations++;
      if (plugin.watchdogViolations >= kPluginMaxWatchdogViolations) {
        plugin.enabled = false;
        plugin.disabledReason =
            'Switched off after it took more than its 2 seconds $kPluginMaxWatchdogViolations times.';
      }
      _persistRegistrySync();
    }
    // Strikes intentionally do NOT reset on a single ok run (prevents alternating hang/ok evasion);
    // only an explicit user re-enable via setEnabled(id, true) clears accumulated strikes.
    return res;
  }

  String? _checkPluginRunnable(InstalledPlugin plugin) {
    if (!(mayUsePlugins?.call() ?? true)) return kPluginsNeedSqueezed;
    if (!plugin.enabled) {
      return plugin.disabledReason ?? 'Plugin "${plugin.manifest.name}" is disabled.';
    }
    final blocked = blocklist.checkAllowed(
      pluginId: plugin.manifest.id,
      trustTier: plugin.trustTier,
      packageDigestSha256: plugin.package.packageDigestSha256,
      publisherKeyId: plugin.package.publisherKeyId,
      publisherPublicKeySha256: plugin.package.publisherPublicKeySha256,
      marketplaceKeyId: plugin.package.marketplaceKeyId,
      officialKeyId: plugin.package.officialKeyId,
    );
    if (blocked != null) {
      plugin.enabled = false;
      plugin.disabledReason = blocked;
      return blocked;
    }
    final policyErr = teamPolicy?.evaluate(
      manifest: plugin.manifest,
      tier: plugin.trustTier,
      effectivePermissions: plugin.grantedPermissions,
    );
    if (policyErr != null) return policyErr;
    return null;
  }

  void _recordActivity({
    required String pluginId,
    required String callName,
    String? hostId,
    required String outcome,
    String summary = '',
  }) {
    activityLog.add(PluginActivityEntry(
      timestampUtc: DateTime.now().toUtc(),
      actor: 'plugin:$pluginId',
      callName: callName,
      hostId: hostId,
      outcome: outcome,
      summary: summary,
    ));
  }
}

/// Centralized host-side authorization gate for a single plugin runtime handle (B1/B2).
/// Derives `(pluginId, publisherId)` strictly from [plugin] (never from JS payload).
class _PluginDispatchHost implements ScriptHost {
  _PluginDispatchHost({required this.manager, required this.plugin});

  final PluginRuntimeManager manager;
  final InstalledPlugin plugin;
  var _stopped = false;

  @override
  Future<Object?> call(ScriptCall call, Map<String, Object?> args, [ScriptCallNote? note]) async {
    if (_stopped) throw const ScriptCallError('stopped', 'Plugin execution stopped.');

    // Re-check enabled, blocklist, and cached signed Team Policy on EVERY call!
    final runnableErr = manager._checkPluginRunnable(plugin);
    if (runnableErr != null) {
      throw ScriptCallError('blocked', runnableErr);
    }

    switch (call.name) {
      // ---- Tier 0: Default ----
      case 'plugin.panels.render':
        final panelId = args['panelId'] as String;
        final tree = jsonDecode(args['treeJson'] as String);
        final errors = validatePluginPanelTree(tree);
        if (errors.isNotEmpty) {
          throw ScriptCallError('bad_panel', errors.join(' '));
        }
        plugin.renderedPanels[panelId] = Map<String, Object?>.from(tree as Map);
        return null;

      case 'plugin.storage.get':
        return _kvCall(() => manager.kvStore.get(plugin.lineage, args['key'] as String));

      case 'plugin.storage.set':
        _kvCall(() => manager.kvStore.set(plugin.lineage, args['key'] as String, args['value'] as String));
        await _awaitExternalIo(manager.kvStore.flush);
        return null;

      case 'plugin.storage.delete':
        _kvCall(() => manager.kvStore.delete(plugin.lineage, args['key'] as String));
        await _awaitExternalIo(manager.kvStore.flush);
        return null;

      case 'plugin.storage.list':
        return manager.kvStore.listKeys(plugin.lineage);

      // ---- Tier 1: Risky (strict permission + HostScope + per-action confirmation) ----
      case 'plugin.hosts.list':
        _requirePermission(PluginPermission.hostsRead);
        // (Waits on the database: like a server's, not the plugin's time.)
        return _awaitExternalIo(() => manager.backend.listHosts(plugin.grantedHostIds, query: args['query'] as String?));

      case 'plugin.commands.run':
        _requirePermission(PluginPermission.commandsRun);
        final hostId = _requireHostInScope(args['hostId'] as String);
        final cmd = args['command'] as String;
        final snapRev = plugin.authRevision;
        await _requirePerActionApproval('commands.run', hostId, cmd);
        _reverifyAfterApproval(
          permission: PluginPermission.commandsRun,
          hostId: hostId,
          snapshotRevision: snapRev,
          callName: 'commands.run',
        );
        final out = await _awaitExternalIo(() => manager.backend.runCommand(hostId, cmd));
        manager._recordActivity(
          pluginId: plugin.manifest.id,
          callName: 'commands.run',
          hostId: hostId,
          outcome: 'ok',
          summary: cmd,
        );
        return out;

      case 'plugin.terminal.sessions':
        _requirePermission(PluginPermission.terminalRead);
        return _awaitExternalIo(() => manager.backend.listSessions(plugin.grantedHostIds));

      case 'plugin.terminal.read':
        _requirePermission(PluginPermission.terminalRead);
        final sessionId = args['sessionId'] as String;
        final claimedHostId = args['hostId'] as String?;
        final resolvedHostId = await _awaitExternalIo(() => manager.backend.hostIdForSession(sessionId));
        if (resolvedHostId == null || resolvedHostId.isEmpty) {
          throw ScriptCallError(
            'session_not_found',
            'Terminal session "$sessionId" is not bound to an active host.',
          );
        }
        if (claimedHostId != null && claimedHostId.isNotEmpty && claimedHostId != resolvedHostId) {
          throw ScriptCallError(
            'session_host_mismatch',
            'Terminal session "$sessionId" does not belong to host "$claimedHostId".',
          );
        }
        // Re-check runnable, permission, and HostScope against the TRUSTED resolved hostId!
        final postLookupErr = manager._checkPluginRunnable(plugin);
        if (postLookupErr != null) {
          throw ScriptCallError('blocked', postLookupErr);
        }
        _requirePermission(PluginPermission.terminalRead);
        _requireHostInScope(resolvedHostId);
        final text = await _awaitExternalIo(
          () => manager.backend.readTerminal(
            sessionId,
            lines: (args['lines'] as int?) ?? 100,
          ),
        );
        manager._recordActivity(
          pluginId: plugin.manifest.id,
          callName: 'terminal.read',
          hostId: resolvedHostId,
          outcome: 'ok',
          summary: 'session=$sessionId',
        );
        return text;

      case 'plugin.sftp.write':
        _requirePermission(PluginPermission.sftpWrite);
        final hostId = _requireHostInScope(args['hostId'] as String);
        final path = args['remotePath'] as String;
        final snapRev = plugin.authRevision;
        await _requirePerActionApproval('sftp.write', hostId, 'Write remote file: $path');
        _reverifyAfterApproval(
          permission: PluginPermission.sftpWrite,
          hostId: hostId,
          snapshotRevision: snapRev,
          callName: 'sftp.write',
        );
        await _awaitExternalIo(() => manager.backend.writeSftp(hostId, path, args['content'] as String));
        manager._recordActivity(
          pluginId: plugin.manifest.id,
          callName: 'sftp.write',
          hostId: hostId,
          outcome: 'ok',
          summary: path,
        );
        return null;

      case 'plugin.hosts.write':
        _requirePermission(PluginPermission.hostsWrite);
        final hostId = _requireHostInScope(args['hostId'] as String);
        final patch = jsonDecode(args['patchJson'] as String);
        if (patch is! Map<String, Object?>) {
          throw const ScriptCallError('bad_argument', 'hosts.write patch must be a JSON object.');
        }
        if (patch.isEmpty) {
          throw const ScriptCallError('bad_argument', 'hosts.write patch must include at least one allowed field.');
        }
        for (final k in patch.keys) {
          if (!_kAllowedHostPatchKeys.contains(k)) {
            throw ScriptCallError(
              'permission_denied',
              'hosts.write field "$k" is not in the allowed metadata fields (${_kAllowedHostPatchKeys.join(', ')}). Security, connection, and credential fields are immutable to plugins.',
            );
          }
        }
        final name = patch['name'];
        final notes = patch['notes'];
        if (patch.containsKey('name') &&
            (name is! String || name.trim().isEmpty || name.length > 200 || _containsControlOrNewline(name))) {
          throw const ScriptCallError('bad_argument', 'hosts.write: the name must be one line of 1 to 200 characters.');
        }
        if (patch.containsKey('notes') && (notes is! String || notes.length > 10000)) {
          throw const ScriptCallError('bad_argument', 'hosts.write: the notes must be a text of at most 10000 characters.');
        }
        final snapRev = plugin.authRevision;
        await _requirePerActionApproval(
          'hosts.write',
          hostId,
          [
            if (name != null) 'Change its name to: $name',
            if (notes != null) 'Replace its notes with: $notes',
          ].join('\n'),
        );
        _reverifyAfterApproval(
          permission: PluginPermission.hostsWrite,
          hostId: hostId,
          snapshotRevision: snapRev,
          callName: 'hosts.write',
        );
        await _awaitExternalIo(() => manager.backend.writeHost(hostId, patch));
        manager._recordActivity(
          pluginId: plugin.manifest.id,
          callName: 'hosts.write',
          hostId: hostId,
          outcome: 'ok',
          summary: patch.keys.join(', '),
        );
        return null;

      case 'plugin.keys.manage':
        _requirePermission(PluginPermission.keysManage);
        final hostId = _requireHostInScope(args['hostId'] as String);
        final action = jsonDecode(args['actionJson'] as String);
        if (action is! Map<String, Object?>) {
          throw const ScriptCallError('bad_argument', 'keys.manage action must be a JSON object.');
        }
        final op = '${action['op'] ?? ''}'.trim().toLowerCase();
        if (op != 'add' && op != 'remove' && op != 'rotate') {
          throw ScriptCallError('bad_argument', 'Unsupported keys.manage op "$op" (expected add, remove, or rotate).');
        }
        final user = '${action['username'] ?? ''}'.trim();
        if (user.isEmpty || _containsControlOrNewline(user)) {
          throw const ScriptCallError('bad_argument', 'keys.manage requires a clean single-line username.');
        }
        final rawPubKey = action['publicKey'] as String?;
        final claimedFp = '${action['fingerprint'] ?? ''}'.trim();
        if (_containsControlOrNewline(claimedFp)) {
          throw const ScriptCallError('bad_argument', 'keys.manage fingerprint must not contain newlines or control characters.');
        }
        final String verifiedFingerprint;
        String? canonicalPubKey;
        if (rawPubKey != null && rawPubKey.trim().isNotEmpty) {
          // Strictly parse ONE OpenSSH public key line, refusing CR/LF/NUL smuggling, and rebuild
          // the canonical "<type> <blob>[ <comment>]" so no second key can ever smuggle past the prompt!
          final parsedKey = _parseCanonicalSingleOpenSshKey(rawPubKey);
          if (parsedKey == null) {
            throw const ScriptCallError(
              'bad_argument',
              'keys.manage publicKey must be a single clean OpenSSH public key line with no newlines or control characters.',
            );
          }
          if (claimedFp.isNotEmpty && claimedFp != parsedKey.fingerprint) {
            throw const ScriptCallError(
              'fingerprint_mismatch',
              'keys.manage supplied fingerprint does not match the actual publicKey material.',
            );
          }
          verifiedFingerprint = parsedKey.fingerprint;
          canonicalPubKey = parsedKey.canonicalLine;
        } else if (op == 'remove' && _kCanonicalSshFingerprint.hasMatch(claimedFp)) {
          verifiedFingerprint = claimedFp;
        } else {
          throw const ScriptCallError(
            'bad_argument',
            'keys.manage requires a valid OpenSSH publicKey (or canonical SHA256 fingerprint for remove).',
          );
        }
        final sanitizedAction = <String, Object?>{
          'op': op,
          'username': user,
          'fingerprint': verifiedFingerprint,
          if (canonicalPubKey != null) 'publicKey': canonicalPubKey,
        };
        final snapRev = plugin.authRevision;
        await _requirePerActionApproval(
          'keys.manage',
          hostId,
          '$op public key $verifiedFingerprint for user $user',
        );
        _reverifyAfterApproval(
          permission: PluginPermission.keysManage,
          hostId: hostId,
          snapshotRevision: snapRev,
          callName: 'keys.manage',
        );
        final res = await _awaitExternalIo(() => manager.backend.manageKey(hostId, sanitizedAction));
        manager._recordActivity(
          pluginId: plugin.manifest.id,
          callName: 'keys.manage',
          hostId: hostId,
          outcome: 'ok',
          summary: '$op $verifiedFingerprint ($user)',
        );
        return res;

      case 'plugin.network.fetch':
        _requirePermission(PluginPermission.network);
        final headers = _requestHeaders(args['headersJson'] as String?);
        final snapRev = plugin.authRevision;
        // Asked again after every wait: turned off or taken back meanwhile, it
        // sends nothing.
        void stillAllowed() {
          final stopped = manager._checkPluginRunnable(plugin);
          if (stopped != null ||
              _stopped ||
              plugin.authRevision != snapRev ||
              !identical(manager.getPlugin(plugin.manifest.id), plugin)) {
            throw ScriptCallError('authorization_changed', stopped ?? 'What the plugin may do was changed meanwhile.');
          }
        }

        final guard = PluginNetworkGuard(
          allowedDomains: plugin.approvedDomains,
          lookup: manager.dnsLookup,
        );
        final ({Uri uri, List<InternetAddress> addresses}) validated;
        try {
          validated = await _awaitExternalIo(() => guard.validateAndResolve(args['url'] as String));
        } on PluginNetworkBlockedException catch (e) {
          throw ScriptCallError(e.code, e.message);
        }
        stillAllowed();
        final resp = await _awaitExternalIo(
          () => manager.backend.fetchHttps(
            validated.uri,
            method: (args['method'] as String?) ?? 'GET',
            headers: headers,
            body: args['body'] as String?,
            vettedAddresses: validated.addresses,
            validateRedirect: (nextTarget) async {
              final next = await guard.validateAndResolve(nextTarget.toString());
              stillAllowed();
              return next;
            },
          ),
        );
        manager._recordActivity(
          pluginId: plugin.manifest.id,
          callName: 'network.fetch',
          hostId: validated.uri.host,
          outcome: 'ok',
          summary: '${(args['method'] as String?) ?? 'GET'} ${validated.uri.host}',
        );
        return resp;
    }

    throw ScriptCallError('unknown_call', 'Unsupported plugin call "${call.name}".');
  }

  /// The headers of a plugin's request: names and values in one line each, and
  /// none that says where the request goes or how it is framed.
  Map<String, String>? _requestHeaders(String? json) {
    if (json == null) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException {
      throw const ScriptCallError('bad_headers', 'network.fetch headers must be an object of names and texts.');
    }
    if (decoded is! Map || decoded.length > 32) {
      throw const ScriptCallError('bad_headers', 'network.fetch headers must be an object of at most 32 names and texts.');
    }
    final out = <String, String>{};
    for (final entry in decoded.entries) {
      final name = '${entry.key}'.toLowerCase();
      final value = entry.value;
      if (value is! String ||
          !RegExp(r"^[a-z0-9!#$%&'*+.^_`|~-]{1,64}$").hasMatch(name) ||
          RegExp(r'[\x00-\x08\x0A-\x1F\x7F]').hasMatch(value)) {
        throw ScriptCallError('bad_headers', 'network.fetch: the header "$name" cannot be sent.');
      }
      const framing = {'host', 'content-length', 'transfer-encoding', 'connection', 'upgrade', 'te', 'trailer', 'expect', 'keep-alive'};
      if (framing.contains(name) || name.startsWith('proxy-')) {
        throw ScriptCallError('bad_headers', 'network.fetch: a plugin cannot set the header "$name".');
      }
      out[name] = value;
    }
    return out;
  }

  T _kvCall<T>(T Function() fn) {
    try {
      return fn();
    } on PluginKvQuotaException catch (e) {
      throw ScriptCallError(e.code, e.message);
    }
  }

  void _requirePermission(PluginPermission p) {
    if (!plugin.grantedPermissions.contains(p)) {
      throw ScriptCallError(
        'permission_denied',
        'Plugin "${plugin.manifest.name}" does not have permission "${p.id}". Enable it in Plugins settings.',
      );
    }
  }

  String _requireHostInScope(String hostId) {
    if (!plugin.grantedHostIds.contains(hostId)) {
      throw ScriptCallError(
        'out_of_scope',
        'Host "$hostId" is not in the granted HostScope for plugin "${plugin.manifest.name}".',
      );
    }
    return hostId;
  }

  int _approvalDepth = 0;
  bool get awaitingApproval => _approvalDepth > 0;

  /// The run's own time: stopped while it waits on the person or on a server.
  final Stopwatch activeTime = Stopwatch();

  void _waitBegins() {
    if (_approvalDepth++ == 0) activeTime.stop();
  }

  void _waitEnds() {
    if (--_approvalDepth == 0) activeTime.start();
  }

  Future<T> _awaitExternalIo<T>(Future<T> Function() fn) async {
    _waitBegins();
    try {
      return await fn();
    } finally {
      _waitEnds();
    }
  }

  /// The question open now: the next waits for its answer. Calls made at once
  /// would otherwise put up a dialog each, one on top of the other.
  Future<void> _asking = Future<void>.value();

  /// Whether the person said no in this run: what it asks after that is
  /// refused without a question, so that it cannot ask again and again.
  var _declined = false;

  Future<void> _requirePerActionApproval(String callName, String hostId, String summary) async {
    _waitBegins();
    final before = _asking;
    final answered = Completer<void>();
    _asking = answered.future;
    var approved = false;
    var asked = false;
    try {
      await before;
      if (!_declined && !_stopped) {
        asked = true;
        approved = await manager.approver.confirmAction(
          pluginId: plugin.manifest.id,
          pluginName: plugin.manifest.name,
          trustTier: plugin.trustTier,
          callName: callName,
          hostId: hostId,
          summary: summary,
        );
        if (!approved) _declined = true;
      }
    } finally {
      answered.complete();
      _waitEnds();
    }
    if (!approved) {
      manager._recordActivity(
        pluginId: plugin.manifest.id,
        callName: callName,
        hostId: hostId,
        outcome: 'refused',
        summary: summary,
      );
      throw ScriptCallError(
        'refused',
        asked
            ? 'User declined plugin action "$callName" on host "$hostId".'
            : 'Not asked: the person said no to this plugin earlier in this run ("$callName" on host "$hostId").',
      );
    }
  }

  /// Re-checks plugin installation, enabled state, monotonic [authRevision], blocklist,
  /// team policy, permission grant, and HostScope AFTER an asynchronous confirmation prompt
  /// resolves so obsolete approvals produce ZERO backend side effects.
  void _reverifyAfterApproval({
    required PluginPermission permission,
    required String hostId,
    required int snapshotRevision,
    required String callName,
  }) {
    if (_stopped) {
      throw const ScriptCallError('stopped', 'Plugin execution stopped while awaiting confirmation.');
    }
    if (!identical(manager.getPlugin(plugin.manifest.id), plugin)) {
      manager._recordActivity(
        pluginId: plugin.manifest.id,
        callName: callName,
        hostId: hostId,
        outcome: 'revoked',
        summary: 'Plugin was uninstalled while confirmation was open.',
      );
      throw const ScriptCallError('authorization_changed', 'Plugin was uninstalled while awaiting confirmation.');
    }
    if (plugin.authRevision != snapshotRevision) {
      manager._recordActivity(
        pluginId: plugin.manifest.id,
        callName: callName,
        hostId: hostId,
        outcome: 'revoked',
        summary: 'Plugin authorization state changed while confirmation was open.',
      );
      throw const ScriptCallError(
        'authorization_changed',
        'Plugin permissions, scope, policy, or enabled state changed while confirmation was open.',
      );
    }
    final runnableErr = manager._checkPluginRunnable(plugin);
    if (runnableErr != null) {
      throw ScriptCallError('blocked', runnableErr);
    }
    _requirePermission(permission);
    _requireHostInScope(hostId);
  }

  @override
  void stop() => _stopped = true;

  @override
  Future<void> runEnded() async => _stopped = true;
}

bool _containsControlOrNewline(String s) {
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c < 0x20 || c == 0x7F) return true;
  }
  return false;
}

int _compareSemver(String a, String b) {
  final pa = a.split('.').map((x) => int.tryParse(x) ?? 0).toList();
  final pb = b.split('.').map((x) => int.tryParse(x) ?? 0).toList();
  for (var i = 0; i < 3; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}

/// Strictly parses ONE OpenSSH public key line (`<key-type> <base64-blob>[ <single-line-comment>]`).
/// Refuses CR, LF, NUL, control characters, key options, or multiple embedded keys, returning
/// both the host-computed SHA-256 fingerprint and the rebuilt canonical single-line string.
({String fingerprint, String canonicalLine})? _parseCanonicalSingleOpenSshKey(String rawLine) {
  if (_containsControlOrNewline(rawLine)) return null;
  final trimmed = rawLine.trim();
  if (trimmed.isEmpty) return null;
  final tokens = trimmed.split(RegExp(r'[ \t]+'));
  if (tokens.length < 2) return null;
  final keyType = tokens[0];
  if (!RegExp(r'^(?:ssh-|ecdsa-sha2-|sk-ssh-|sk-ecdsa-)[A-Za-z0-9@._-]+$').hasMatch(keyType)) {
    return null;
  }
  final blobB64 = tokens[1];
  if (!RegExp(r'^[A-Za-z0-9+/]+=*$').hasMatch(blobB64)) return null;
  final Uint8List blob;
  try {
    blob = base64Decode(blobB64);
  } catch (_) {
    return null;
  }
  if (blob.isEmpty) return null;
  // Reject any second key type token hidden in the comment field.
  final commentTokens = tokens.sublist(2);
  for (final tok in commentTokens) {
    if (RegExp(r'^(?:ssh-|ecdsa-sha2-|sk-ssh-|sk-ecdsa-)').hasMatch(tok)) {
      return null;
    }
  }
  final comment = commentTokens.join(' ').trim();
  final digest = sha256.convert(blob).bytes;
  final fp = 'SHA256:${base64Encode(digest).replaceAll('=', '')}';
  final canonical = comment.isEmpty ? '$keyType $blobB64' : '$keyType $blobB64 $comment';
  return (fingerprint: fp, canonicalLine: canonical);
}
