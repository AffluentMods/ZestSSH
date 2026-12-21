import 'dart:convert';

/// Authoritative single source of truth for the ZestSSH 6.0 Plugin Platform (B1, B3, B5, B6, B12, B13).
///
/// Every described-screen building block (19 total), every permission tier, and every Plugin API v2
/// call is declared ONCE here. Automated generators emit `zest-plugin.d.ts`, `plugin-schema.json`,
/// the Builder Kit whole-file reference, and the AI Prompt Page directly from these tables, with
/// release-gate drift tests guaranteeing zero divergence.
const int kPluginApiVersion = 2;

/// Reserved reverse-DNS namespace prefix exclusively for Official Affluent Labs plugins.
const String kOfficialPluginNamespacePrefix = 'com.affluentlabs.';

/// Official publisher ID bound to the pinned Affluent Labs root key chain.
const String kOfficialPublisherId = 'affluentlabs';

/// The three security tiers of plugin capabilities (B14).
enum PluginPermissionTier {
  /// Default capabilities enabled on install (zero host visibility).
  tier0Default,

  /// Opt-in risky capabilities; all OFF by default, bold red warning, require local step-up.
  tier1Risky,
}

/// Every opt-in risky permission a plugin manifest may declare (Tier 1).
enum PluginPermission {
  hostsRead(
    id: 'hosts.read',
    title: 'Read scoped host list',
    warning: 'Can see names, addresses, ports, groups, and tags of hosts you explicitly add to its scope (never passwords or private keys).',
    highestRisk: false,
    requiresPerActionConfirm: false,
  ),
  commandsRun(
    id: 'commands.run',
    title: 'Run commands on scoped hosts',
    warning: 'HIGHEST RISK: Can run shell commands on scoped hosts. Remote commands can themselves read or send data over the network. Every command requires your approval.',
    highestRisk: true,
    requiresPerActionConfirm: true,
  ),
  terminalRead(
    id: 'terminal.read',
    title: 'Read terminal output',
    warning: 'Can read text printed on terminals in its host scope, which may include sensitive command output.',
    highestRisk: false,
    requiresPerActionConfirm: false,
  ),
  sftpWrite(
    id: 'sftp.write',
    title: 'Write remote files over SFTP',
    warning: 'Can upload, modify, or delete files on scoped hosts over SFTP. Every write requires your approval.',
    highestRisk: false,
    requiresPerActionConfirm: true,
  ),
  portsManage(
    id: 'ports.manage',
    title: 'Manage port forwards',
    warning: 'Can open and close SSH port forwards on scoped hosts.',
    highestRisk: false,
    requiresPerActionConfirm: false,
  ),
  network(
    id: 'network',
    title: 'Connect to declared HTTPS domains',
    warning: 'Can send HTTPS requests to the exact public domains listed in the manifest (private/local IPs and wildcards are always blocked).',
    highestRisk: false,
    requiresPerActionConfirm: false,
  ),
  hostsWrite(
    id: 'hosts.write',
    title: 'Edit host entries',
    warning: 'HIGHEST RISK: Can edit the name and notes of a scoped host, with per-change approval. Address, port, username, jump host, proxy, key, and host key trust fields are always refused.',
    highestRisk: true,
    requiresPerActionConfirm: true,
  ),
  keysManage(
    id: 'keys.manage',
    title: 'Install or rotate public SSH keys',
    warning: 'HIGHEST RISK: Can add or remove public keys in authorized_keys on scoped hosts (never reads private keys). Every key change requires your explicit approval showing the key fingerprint and host.',
    highestRisk: true,
    requiresPerActionConfirm: true,
  );

  const PluginPermission({
    required this.id,
    required this.title,
    required this.warning,
    required this.highestRisk,
    required this.requiresPerActionConfirm,
  });

  final String id;
  final String title;
  final String warning;
  final bool highestRisk;
  final bool requiresPerActionConfirm;

  static PluginPermission? byId(String id) {
    for (final p in PluginPermission.values) {
      if (p.id == id) return p;
    }
    return null;
  }
}

/// Exfiltration permission pairs flagged in install UI, B12 checklist, and B11 team policy.
const List<(PluginPermission, PluginPermission)> kFlaggedExfiltrationPairs = [
  (PluginPermission.terminalRead, PluginPermission.network),
  (PluginPermission.hostsRead, PluginPermission.network),
];

/// Returns all flagged exfiltration pairs present in [permissions].
List<(PluginPermission, PluginPermission)> detectExfiltrationPairs(Set<PluginPermission> permissions) => [
      for (final pair in kFlaggedExfiltrationPairs)
        if (permissions.contains(pair.$1) && permissions.contains(pair.$2)) pair,
    ];

/// Specification of one described-screen UI building block (19 total, B3).
class PluginBlockSpec {
  const PluginBlockSpec({
    required this.type,
    required this.summary,
    required this.requiredProps,
    required this.optionalProps,
  });

  final String type;
  final String summary;
  final List<String> requiredProps;
  final List<String> optionalProps;
}

/// All 19 described-screen building blocks supported by [PluginPanelRenderer] (B3).
const List<PluginBlockSpec> kPluginPanelBlocks = [
  PluginBlockSpec(type: 'table', summary: 'Sortable/filterable data table with row actions.', requiredProps: ['columns', 'rows'], optionalProps: ['title', 'searchable', 'rowActions']),
  PluginBlockSpec(type: 'list', summary: 'Structured list of items with subtitle, badge, and tap action.', requiredProps: ['items'], optionalProps: ['title']),
  PluginBlockSpec(type: 'tree', summary: 'Expandable hierarchical tree view.', requiredProps: ['nodes'], optionalProps: ['title']),
  PluginBlockSpec(type: 'form', summary: 'Input form with text, toggle, and select fields submitting an action event.', requiredProps: ['id', 'fields', 'submitLabel'], optionalProps: ['title']),
  PluginBlockSpec(type: 'chart', summary: 'Lightweight bar or sparkline metric chart.', requiredProps: ['series'], optionalProps: ['title', 'kind']),
  PluginBlockSpec(type: 'stat_tiles', summary: 'Row of KPI metric summary tiles.', requiredProps: ['tiles'], optionalProps: ['title']),
  PluginBlockSpec(type: 'tabs', summary: 'Tabbed sub-views containing child blocks.', requiredProps: ['tabs'], optionalProps: ['activeIndex']),
  PluginBlockSpec(type: 'section', summary: 'Titled container grouping child blocks.', requiredProps: ['title', 'children'], optionalProps: ['subtitle', 'collapsible']),
  PluginBlockSpec(type: 'code', summary: 'Monospace syntax/snippet block with copy button.', requiredProps: ['text'], optionalProps: ['language', 'title']),
  PluginBlockSpec(type: 'terminal_output', summary: 'Read-only ANSI/plain terminal output transcript.', requiredProps: ['lines'], optionalProps: ['title']),
  PluginBlockSpec(type: 'diff', summary: 'Unified or side-by-side text diff block.', requiredProps: ['before', 'after'], optionalProps: ['title']),
  PluginBlockSpec(type: 'timeline', summary: 'Chronological event timeline.', requiredProps: ['events'], optionalProps: ['title']),
  PluginBlockSpec(type: 'progress', summary: 'Determinate or indeterminate progress bar with caption.', requiredProps: ['label'], optionalProps: ['value', 'detail']),
  PluginBlockSpec(type: 'badge', summary: 'Status badge pill (info, ok, warn, critical).', requiredProps: ['text'], optionalProps: ['tone']),
  PluginBlockSpec(type: 'banner', summary: 'Notice banner (info, warn, critical) with optional action.', requiredProps: ['message'], optionalProps: ['tone', 'actionLabel', 'actionId']),
  PluginBlockSpec(type: 'dialog', summary: 'In-panel confirmation card (never spoofs app/OS auth modal).', requiredProps: ['title', 'message', 'confirmLabel', 'confirmAction'], optionalProps: ['cancelLabel']),
  PluginBlockSpec(type: 'empty_state', summary: 'Empty placeholder with title, description, and optional action.', requiredProps: ['title', 'message'], optionalProps: ['actionLabel', 'actionId']),
  PluginBlockSpec(type: 'loading_state', summary: 'Loading indicator with caption.', requiredProps: ['message'], optionalProps: []),
  PluginBlockSpec(type: 'error_state', summary: 'Error display with message and optional retry action.', requiredProps: ['message'], optionalProps: ['retryLabel', 'retryAction']),
];

final Map<String, PluginBlockSpec> kPluginPanelBlocksByType = {
  for (final b in kPluginPanelBlocks) b.type: b,
};

/// Specification of one Plugin API v2 method (B5).
class PluginApiCallSpec {
  const PluginApiCallSpec({
    required this.name,
    required this.tsSignature,
    required this.about,
    this.requiredPermission,
    this.requiresHostScope = false,
    this.requiresPerActionConfirm = false,
  });

  final String name;
  final String tsSignature;
  final String about;
  final PluginPermission? requiredPermission;
  final bool requiresHostScope;
  final bool requiresPerActionConfirm;
}

/// Complete Plugin API v2 surface (B5).
const List<PluginApiCallSpec> kPluginApiV2Calls = [
  // Tier 0 - Default
  PluginApiCallSpec(name: 'panels.render', tsSignature: 'render(panelId: string, tree: PluginPanelNode): Promise<void>', about: 'Renders a described-screen panel from the 19 allowed building blocks.'),
  PluginApiCallSpec(name: 'storage.get', tsSignature: 'get(key: string): Promise<string | null>', about: 'Reads a value from this plugin\'s isolated local KV store (5 MB cap).'),
  PluginApiCallSpec(name: 'storage.set', tsSignature: 'set(key: string, value: string): Promise<void>', about: 'Writes a value (max 256 KB) into this plugin\'s isolated local KV store.'),
  PluginApiCallSpec(name: 'storage.delete', tsSignature: 'delete(key: string): Promise<void>', about: 'Deletes a key from this plugin\'s isolated local KV store.'),
  PluginApiCallSpec(name: 'storage.list', tsSignature: 'list(): Promise<string[]>', about: 'Lists all keys in this plugin\'s isolated local KV store.'),
  PluginApiCallSpec(name: 'events.on', tsSignature: 'on(event: PluginEventName, handler: (payload: unknown) => void): void', about: 'Subscribes to panel action or lifecycle events (2,000 ms per-event CPU cap).'),
  PluginApiCallSpec(name: 'commands.register', tsSignature: 'register(id: string, title: string, handler: () => void): void', about: 'Registers a command palette entry declared in manifest.json.'),
  PluginApiCallSpec(name: 'settings.get', tsSignature: 'get(key: string): Promise<unknown>', about: 'Reads a plugin-declared setting value.'),

  // Tier 1 - Risky (all OFF by default)
  PluginApiCallSpec(name: 'hosts.list', tsSignature: 'list(query?: string): Promise<ZestHost[]>', about: 'Lists hosts inside this plugin\'s granted HostScope.', requiredPermission: PluginPermission.hostsRead, requiresHostScope: true),
  PluginApiCallSpec(name: 'hosts.write', tsSignature: 'write(hostId: string, patch: HostPatch): Promise<void>', about: 'Edits allowed host metadata (never host key pins or known_hosts).', requiredPermission: PluginPermission.hostsWrite, requiresHostScope: true, requiresPerActionConfirm: true),
  PluginApiCallSpec(name: 'commands.run', tsSignature: 'run(hostId: string, command: string): Promise<{ output: string; exitCode: number }>', about: 'Runs a shell command on a scoped host with per-action confirmation.', requiredPermission: PluginPermission.commandsRun, requiresHostScope: true, requiresPerActionConfirm: true),
  PluginApiCallSpec(name: 'terminal.read', tsSignature: 'read(sessionId: string, lines?: number): Promise<string>', about: 'Reads recent plain-text lines from a scoped terminal session.', requiredPermission: PluginPermission.terminalRead, requiresHostScope: true),
  PluginApiCallSpec(name: 'sftp.write', tsSignature: 'write(hostId: string, remotePath: string, content: string): Promise<void>', about: 'Writes a remote file over SFTP on a scoped host with per-action approval.', requiredPermission: PluginPermission.sftpWrite, requiresHostScope: true, requiresPerActionConfirm: true),
  PluginApiCallSpec(name: 'ports.manage', tsSignature: 'manage(hostId: string, spec: PortForwardSpec): Promise<void>', about: 'Opens or closes a port forward on a scoped host.', requiredPermission: PluginPermission.portsManage, requiresHostScope: true),
  PluginApiCallSpec(name: 'network.fetch', tsSignature: 'fetch(url: string, init?: { method?: string; headers?: Record<string, string>; body?: string }): Promise<{ status: number; body: string }>', about: 'Makes an HTTPS request strictly to an exact declared domain (SSRF/rebind guarded).', requiredPermission: PluginPermission.network),
  PluginApiCallSpec(name: 'keys.manage', tsSignature: 'manage(hostId: string, action: KeyManageAction): Promise<{ backedUpPath?: string; ok: boolean }>', about: 'Installs or removes public keys in authorized_keys with backup and per-key confirmation.', requiredPermission: PluginPermission.keysManage, requiresHostScope: true, requiresPerActionConfirm: true),
];

final Map<String, PluginApiCallSpec> kPluginApiV2ByName = {
  for (final c in kPluginApiV2Calls) c.name: c,
};

/// Regex catching remote URLs forbidden in panel icons/images (Tier 2 anti-tracking/anti-exfil).
final _kRemoteUrlPattern = RegExp(r'https?://', caseSensitive: false);

/// Multi-language regex catching plugin trees that pair inputs/dialogs with credential,
/// password, PIN, sudo, or ZestSSH unlock/re-auth phrasing (B1/B3 anti-phishing).
final _kCredentialSpoofPattern = RegExp(
  r'(?:'
  r'app[-\s]*lock|applock|master\s*password|vault\s*password|recovery\s*key|private\s*key|'
  r'passphrase|passcode|unlock\s*(?:pin|code|zestssh|app)|zestssh\s*password|'
  r'sudo\s*password|pass\s*word|\bpwd\b|\bpasswort\b|\bkennwort\b|mot\s+de\s+passe|'
  r'contrase(?:n|ñ)a|\bsenha\b|\bwachtwoord\b|\bhas(?:l|ł)o\b|\bparola\b|'
  r'пароль|كلمة\s*المرور|पासवर्ड|'
  r'パスワード|密码|密碼|비밀번호|\bpin\b|verify\s+it\s+is\s+you|confirm\s+your\s+identity|'
  r'login\s+credentials|re-?authenticate|sign\s+in\s+again'
  r')',
  caseSensitive: false,
);

/// Strips zero-width format characters and folds common Cyrillic/Greek Latin lookalikes
/// before credential-harvesting detection.
String _normalizeForSpoofCheck(String raw) {
  final stripped = raw.replaceAll(RegExp(r'[\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF\u00AD]'), '');
  const confusables = <int, String>{
    0x0430: 'a', 0x0410: 'A', // Cyrillic a/A
    0x0435: 'e', 0x0415: 'E', // Cyrillic e/E
    0x043E: 'o', 0x041E: 'O', // Cyrillic o/O
    0x0440: 'p', 0x0420: 'P', // Cyrillic r/p
    0x0441: 'c', 0x0421: 'C', // Cyrillic s/c
    0x0445: 'x', 0x0425: 'X', // Cyrillic kh/x
    0x0443: 'y', 0x0423: 'Y', // Cyrillic u/y
    0x0456: 'i', 0x0406: 'I', // Cyrillic i/I
    0x03B1: 'a', 0x03BF: 'o', 0x03C1: 'p', // Greek alpha/omicron/rho
  };
  final buf = StringBuffer();
  for (final r in stripped.runes) {
    buf.write(confusables[r] ?? String.fromCharCode(r));
  }
  return buf.toString();
}

bool _panelTreeHasFormOrDialog(Object? node, {int depth = 0}) {
  if (depth > 16 || node is! Map) return false;
  final type = node['type'];
  if (type == 'form' || type == 'dialog') return true;
  if (node['children'] is List) {
    for (final c in node['children'] as List) {
      if (_panelTreeHasFormOrDialog(c, depth: depth + 1)) return true;
    }
  }
  if (type == 'tabs' && node['tabs'] is List) {
    for (final tab in node['tabs'] as List) {
      if (tab is Map && _panelTreeHasFormOrDialog(tab['content'], depth: depth + 1)) {
        return true;
      }
    }
  }
  return false;
}

void _collectPanelText(Object? node, StringBuffer out, {int depth = 0}) {
  if (depth > 20 || node == null) return;
  if (node is String) {
    if (node.isNotEmpty) {
      out.write(node);
      out.write(' ');
    }
    return;
  }
  if (node is List) {
    for (final item in node) {
      _collectPanelText(item, out, depth: depth + 1);
    }
    return;
  }
  if (node is Map) {
    for (final entry in node.entries) {
      if (entry.key == 'type') continue;
      _collectPanelText(entry.value, out, depth: depth + 1);
    }
  }
}

/// Validates a described-screen panel tree against [kPluginPanelBlocks] and anti-spoofing rules.
/// Returns a list of validation error strings (empty means valid).
List<String> validatePluginPanelTree(Object? node, {int depth = 0}) {
  final errors = <String>[];
  if (depth > 16) {
    return ['Panel tree exceeds maximum nesting depth (16).'];
  }
  if (node is! Map) {
    return ['Panel node must be a JSON object.'];
  }
  if (depth == 0 && _panelTreeHasFormOrDialog(node)) {
    final allText = StringBuffer();
    _collectPanelText(node, allText);
    final normalized = _normalizeForSpoofCheck(allText.toString());
    if (_kCredentialSpoofPattern.hasMatch(normalized)) {
      errors.add('Plugin panels with forms or dialogs cannot solicit passwords, PINs, sudo credentials, or ZestSSH app-lock/vault unlocks.');
    }
  }
  final type = node['type'];
  if (type is! String || !kPluginPanelBlocksByType.containsKey(type)) {
    return ['Unsupported panel block type "$type". Allowed: ${kPluginPanelBlocks.map((b) => b.type).join(', ')}.'];
  }
  final spec = kPluginPanelBlocksByType[type]!;
  for (final req in spec.requiredProps) {
    if (!node.containsKey(req) || node[req] == null) {
      errors.add('Block "$type" is missing required property "$req".');
    }
  }
  if (type == 'form' || type == 'dialog') {
    final textBlob = '${node['title'] ?? ''} ${node['message'] ?? ''} ${jsonEncode(node['fields'] ?? const [])}';
    if (_kCredentialSpoofPattern.hasMatch(textBlob)) {
      errors.add('Block "$type" cannot solicit ZestSSH app lock, vault, or private key credentials.');
    }
  }
  // Reject remote image/icon URLs anywhere in panel properties (Tier 2 never-available rule).
  for (final entry in node.entries) {
    final k = '${entry.key}'.toLowerCase();
    final v = entry.value;
    if ((k.contains('image') || k.contains('icon') || k.contains('avatar') || k.contains('src')) &&
        v is String &&
        _kRemoteUrlPattern.hasMatch(v)) {
      errors.add('Block "$type" property "${entry.key}" must not contain a remote image URL.');
    }
    if (k == 'style' && v is String && (v.toLowerCase().contains('system_auth') || v.toLowerCase().contains('app_modal'))) {
      errors.add('Block "$type" cannot spoof system or app authentication dialogs.');
    }
  }
  // Recurse into children / tabs
  if (node['children'] is List) {
    for (final child in node['children'] as List) {
      errors.addAll(validatePluginPanelTree(child, depth: depth + 1));
    }
  }
  if (type == 'tabs' && node['tabs'] is List) {
    for (final tab in node['tabs'] as List) {
      if (tab is Map && tab['content'] != null) {
        errors.addAll(validatePluginPanelTree(tab['content'], depth: depth + 1));
      }
    }
  }
  return errors;
}

/// Generates TypeScript declarations (`zest-plugin.d.ts`) from the single-source tables (B5).
String generatePluginTypeScriptDeclarations() {
  final b = StringBuffer()
    ..writeln('// Generated from lib/features/plugins/plugin_schema.dart (API v$kPluginApiVersion). Do not edit by hand.')
    ..writeln()
    ..writeln('export type PluginPermission =')
    ..writeln(PluginPermission.values.map((p) => "  | '${p.id}'").join('\n'))
    ..writeln(';')
    ..writeln()
    ..writeln('export type PluginBlockType =')
    ..writeln(kPluginPanelBlocks.map((blk) => "  | '${blk.type}'").join('\n'))
    ..writeln(';')
    ..writeln()
    ..writeln('export type PluginEventName = "panel.action" | "plugin.start" | "plugin.stop";')
    ..writeln()
    ..writeln('export interface PluginPanelNode {')
    ..writeln('  type: PluginBlockType;')
    ..writeln('  [prop: string]: unknown;')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface ZestHost {')
    ..writeln('  id: string; name: string; address: string; port: number; protocol: string; user: string | null; group: string | null; tags: string[];')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface HostPatch { name?: string; notes?: string; }')
    ..writeln('export interface PortForwardSpec { kind: "local" | "remote" | "dynamic"; bindPort: number; remoteHost?: string; remotePort?: number; }')
    ..writeln('export interface KeyManageAction { op: "add" | "remove" | "rotate"; username: string; publicKey: string; fingerprint: string; }')
    ..writeln()
    ..writeln('declare const zest: {');

  final byNs = <String, List<PluginApiCallSpec>>{};
  for (final c in kPluginApiV2Calls) {
    final ns = c.name.split('.').first;
    (byNs[ns] ??= []).add(c);
  }
  for (final entry in byNs.entries) {
    b.writeln('  readonly ${entry.key}: {');
    for (final c in entry.value) {
      final permNote = c.requiredPermission == null ? '' : ' [Requires permission: ${c.requiredPermission!.id}]';
      b.writeln('    /** ${c.about}$permNote */');
      b.writeln('    ${c.tsSignature};');
    }
    b.writeln('  };');
  }
  b.writeln('};');
  return b.toString();
}

/// Generates JSON Schema (`plugin-schema.json`) describing manifest + 19 panel blocks (B6).
String generatePluginJsonSchema() {
  final schema = {
    r'$schema': 'https://json-schema.org/draft/2020-12/schema',
    'title': 'ZestSSH Plugin Manifest & Panel Schema (API v$kPluginApiVersion)',
    'type': 'object',
    'required': ['id', 'name', 'version', 'apiVersion', 'entry', 'description', 'author'],
    'properties': {
      'id': {'type': 'string', 'pattern': r'^[a-z0-9-]+(\.[a-z0-9-]+){2,}$'},
      'name': {'type': 'string', 'minLength': 1, 'maxLength': 80},
      'version': {'type': 'string', 'pattern': r'^\d+\.\d+\.\d+$'},
      'apiVersion': {'type': 'integer', 'const': kPluginApiVersion},
      'entry': {'type': 'string', 'enum': ['main.js', 'main.ts']},
      'description': {'type': 'string', 'maxLength': 500},
      'author': {'type': 'string', 'minLength': 1, 'maxLength': 100},
      'permissions': {
        'type': 'array',
        'items': {
          'type': 'object',
          'required': ['name', 'reason'],
          'properties': {
            'name': {
              'type': 'string',
              'enum': [for (final p in PluginPermission.values) p.id],
            },
            'reason': {'type': 'string', 'minLength': 10, 'maxLength': 300},
          },
        },
      },
      'domains': {
        'type': 'array',
        'items': {'type': 'string'},
      },
    },
    'definitions': {
      'panelBlockTypes': [for (final b in kPluginPanelBlocks) b.type],
      'panelBlocks': {
        for (final b in kPluginPanelBlocks)
          b.type: {
            'summary': b.summary,
            'required': b.requiredProps,
            'optional': b.optionalProps,
          },
      },
    },
  };
  return const JsonEncoder.withIndent('  ').convert(schema);
}

/// Generates the single-file AI Builder Kit reference (`ZESTSSH-PLUGIN-REFERENCE.md`, B6).
String generateAiBuilderReference() {
  final b = StringBuffer()
    ..writeln('# ZestSSH 6.0 Plugin Builder Reference (API v$kPluginApiVersion)')
    ..writeln()
    ..writeln('Generated automatically from `lib/features/plugins/plugin_schema.dart`. Do not edit by hand.')
    ..writeln()
    ..writeln('## 1. Package Layout (.zestplugin)')
    ..writeln('- `manifest.json`: plugin id (reverse-DNS; `com.affluentlabs.*` reserved for Official), name, SemVer version, `apiVersion: $kPluginApiVersion`, `entry` (`main.js` or `main.ts`), `description`, `author`, `permissions` (each with plain-word `reason`), optional `domains` (exact HTTPS hostnames, no wildcards), `panels`, `commands`, `settings`.')
    ..writeln('- `main.js` or `main.ts`: runs in ZestSSH QuickJS-ng sandbox (64 MB RAM, 2,000 ms per-event CPU cap).')
    ..writeln('- Max archive size: 4 MB uncompressed, max 64 files. No symlinks, no `..`, no duplicate entries.')
    ..writeln()
    ..writeln('## 2. Permissions (Tier 1 - All OFF by default, local step-up required)')
    ..writeln();
  for (final p in PluginPermission.values) {
    b.writeln('- `${p.id}` (${p.title}): ${p.warning}');
  }
  b
    ..writeln()
    ..writeln('## 3. Described-Screen Panel Blocks (${kPluginPanelBlocks.length} blocks)')
    ..writeln();
  for (final blk in kPluginPanelBlocks) {
    b.writeln('- `${blk.type}`: ${blk.summary} Required: `${blk.requiredProps.join(', ')}`.');
  }
  b
    ..writeln()
    ..writeln('## 4. Plugin API v$kPluginApiVersion Calls')
    ..writeln();
  for (final c in kPluginApiV2Calls) {
    final perm = c.requiredPermission == null ? 'Tier 0 (default)' : 'Requires `${c.requiredPermission!.id}`';
    b.writeln('- `zest.${c.name}` (`${c.tsSignature}`): ${c.about} ($perm)');
  }
  b
    ..writeln()
    ..writeln('## 5. TypeScript Declarations (`zest-plugin.d.ts`)')
    ..writeln()
    ..writeln('```ts')
    ..write(generatePluginTypeScriptDeclarations())
    ..writeln('```');
  return b.toString();
}

/// Generates the ready-to-paste AI Prompt Page text (B13) strictly from the single-source tables.
String generateAiBuilderPrompt() {
  final permList = PluginPermission.values.map((p) => p.id).join(', ');
  final blockList = kPluginPanelBlocks.map((b) => b.type).join(', ');
  final callList = kPluginApiV2Calls.map((c) => 'zest.${c.name}').join(', ');
  return '''Build a ZestSSH 6.0 plugin (API v$kPluginApiVersion) as two files: manifest.json and main.js (or main.ts).

Hard constraints:
- Manifest must include id (reverse-DNS, never com.affluentlabs.*), name, version (SemVer), apiVersion: $kPluginApiVersion, entry ("main.js" or "main.ts"), description, author, and permissions (each with a plain-English reason).
- Allowed Tier 1 permissions (request only what is strictly needed; all start OFF): $permList.
- Allowed described-screen panel blocks (${kPluginPanelBlocks.length} total): $blockList.
- Never use remote image URLs in panels, never request wildcards in domains, never store secrets in plugin storage, and never spoof system/auth dialogs.
- Allowed API calls: $callList.
- Test locally with the ZestSSH Plugin Checker CLI before packaging as a .zestplugin ZIP archive.
''';
}
