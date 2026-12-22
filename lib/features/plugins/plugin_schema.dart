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
    title: 'See the hosts you choose for it',
    warning: 'Can see names, addresses, ports, groups, and tags of hosts you explicitly add to its scope (never passwords or private keys).',
    highestRisk: false,
    requiresPerActionConfirm: false,
  ),
  commandsRun(
    id: 'commands.run',
    title: 'Run commands on the hosts you choose',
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

  /// Whether this version of the app carries it out. The others can be
  /// declared, stay off, and are not offered to authors.
  bool get available => switch (this) {
        PluginPermission.sftpWrite || PluginPermission.portsManage || PluginPermission.keysManage => false,
        _ => true,
      };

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
    required this.props,
  });

  final String type;
  final String summary;
  final List<String> requiredProps;
  final List<String> optionalProps;

  /// Every property and what goes in it, as an author has to write it.
  final String props;
}

/// All 19 described-screen building blocks supported by [PluginPanelRenderer] (B3).
const List<PluginBlockSpec> kPluginPanelBlocks = [
  PluginBlockSpec(type: 'table', summary: 'A table. It scrolls sideways where it is wide.', requiredProps: ['columns', 'rows'], optionalProps: ['title'], props: 'columns: string[]; rows: string[][]; title?: string'),
  PluginBlockSpec(type: 'list', summary: 'A list, each item with a second line, a badge and an action where given.', requiredProps: ['items'], optionalProps: ['title'], props: 'items: { title: string; subtitle?: string; badge?: string; actionId?: string }[]; title?: string. A tap sends the item as the payload'),
  PluginBlockSpec(type: 'tree', summary: 'A tree, drawn open.', requiredProps: ['nodes'], optionalProps: ['title'], props: 'nodes: { label: string; children?: nodes }[]; title?: string'),
  PluginBlockSpec(type: 'form', summary: 'Text fields and a button that sends them.', requiredProps: ['id', 'fields', 'submitLabel'], optionalProps: ['title'], props: 'id: string; fields: { name: string; label: string; defaultValue?: string }[]; submitLabel: string; title?: string. Sends actionId "form:<id>" with { <name>: <text> } as the payload. Every field is a line of text'),
  PluginBlockSpec(type: 'chart', summary: 'Bars, one for each value.', requiredProps: ['series'], optionalProps: ['title'], props: 'series: { label: string; value: number }[]; title?: string'),
  PluginBlockSpec(type: 'stat_tiles', summary: 'A row of numbers with their names.', requiredProps: ['tiles'], optionalProps: [], props: 'tiles: { label: string; value: string }[]'),
  PluginBlockSpec(type: 'tabs', summary: 'Tabs, one block in each.', requiredProps: ['tabs'], optionalProps: ['activeIndex'], props: 'tabs: { label: string; content: block }[]; activeIndex?: number'),
  PluginBlockSpec(type: 'section', summary: 'A titled group of blocks: what a panel usually starts with.', requiredProps: ['title', 'children'], optionalProps: ['subtitle'], props: 'title: string; children: block[]; subtitle?: string'),
  PluginBlockSpec(type: 'code', summary: 'Text in a fixed-width font, which can be selected.', requiredProps: ['text'], optionalProps: ['title'], props: 'text: string; title?: string'),
  PluginBlockSpec(type: 'terminal_output', summary: 'Lines in a fixed-width font. Colour codes are not read.', requiredProps: ['lines'], optionalProps: ['title'], props: 'lines: string[]; title?: string'),
  PluginBlockSpec(type: 'diff', summary: 'One text before and after.', requiredProps: ['before', 'after'], optionalProps: ['title'], props: 'before: string; after: string; title?: string'),
  PluginBlockSpec(type: 'timeline', summary: 'What happened when.', requiredProps: ['events'], optionalProps: ['title'], props: 'events: { time: string; text: string }[]; title?: string'),
  PluginBlockSpec(type: 'progress', summary: 'A progress bar.', requiredProps: ['label'], optionalProps: ['value', 'detail'], props: 'label: string; value?: number from 0 to 1; detail?: string'),
  PluginBlockSpec(type: 'badge', summary: 'A short word in a colour.', requiredProps: ['text'], optionalProps: ['tone'], props: 'text: string; tone?: "info" | "ok" | "warn" | "critical"'),
  PluginBlockSpec(type: 'banner', summary: 'A notice, with a button where given.', requiredProps: ['message'], optionalProps: ['tone', 'actionLabel', 'actionId'], props: 'message: string; tone?: "info" | "warn" | "critical"; actionLabel?: string; actionId?: string'),
  PluginBlockSpec(type: 'dialog', summary: 'A question on a card in the panel.', requiredProps: ['title', 'message', 'confirmLabel', 'confirmAction'], optionalProps: ['cancelLabel'], props: 'title: string; message: string; confirmLabel: string; confirmAction: string, the actionId sent; cancelLabel?: string, which sends actionId "cancel"'),
  PluginBlockSpec(type: 'empty_state', summary: 'What to say where there is nothing to show.', requiredProps: ['title', 'message'], optionalProps: ['actionLabel', 'actionId'], props: 'title: string; message: string; actionLabel?: string; actionId?: string'),
  PluginBlockSpec(type: 'loading_state', summary: 'A spinner with a line of text.', requiredProps: ['message'], optionalProps: [], props: 'message: string'),
  PluginBlockSpec(type: 'error_state', summary: 'What went wrong, with a button where given.', requiredProps: ['message'], optionalProps: ['retryLabel', 'retryAction'], props: 'message: string; retryLabel?: string; retryAction?: string, the actionId sent'),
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

  bool get available => requiredPermission?.available ?? true;
}

/// Complete Plugin API v2 surface (B5).
const List<PluginApiCallSpec> kPluginApiV2Calls = [
  // Tier 0 - Default
  PluginApiCallSpec(name: 'panels.render', tsSignature: 'render(panelId: string, tree: PluginPanelNode): Promise<void>', about: 'Shows a panel made of the building blocks. The app shows the panel named "main" when the run ends; render it again to replace it.'),
  PluginApiCallSpec(name: 'storage.get', tsSignature: 'get(key: string): Promise<string | null>', about: 'Reads a value from this plugin\'s isolated local KV store (5 MB cap).'),
  PluginApiCallSpec(name: 'storage.set', tsSignature: 'set(key: string, value: string): Promise<void>', about: 'Writes a value (max 256 KB) into this plugin\'s isolated local KV store.'),
  PluginApiCallSpec(name: 'storage.delete', tsSignature: 'delete(key: string): Promise<void>', about: 'Deletes a key from this plugin\'s isolated local KV store.'),
  PluginApiCallSpec(name: 'storage.list', tsSignature: 'list(): Promise<string[]>', about: 'Lists all keys in this plugin\'s isolated local KV store.'),
  PluginApiCallSpec(name: 'events.on', tsSignature: 'on(event: "panel.action", handler: (action: PluginPanelAction) => void | Promise<void>): void', about: 'Sets what runs when a button or an item of the panel is used. The file is run again from its top for each one, then the handler is called: see zest.run.event.'),

  // Tier 1 - Risky (all OFF by default)
  PluginApiCallSpec(name: 'hosts.list', tsSignature: 'list(query?: string): Promise<ZestHost[]>', about: 'Lists the hosts the person chose for this plugin. Empty until they choose some.', requiredPermission: PluginPermission.hostsRead, requiresHostScope: true),
  PluginApiCallSpec(name: 'hosts.write', tsSignature: 'write(hostId: string, patch: HostPatch): Promise<void>', about: 'Changes a host\'s name or notes, asking the person first.', requiredPermission: PluginPermission.hostsWrite, requiresHostScope: true, requiresPerActionConfirm: true),
  PluginApiCallSpec(name: 'commands.run', tsSignature: 'run(hostId: string, command: string): Promise<{ output: string; stderr: string; exitCode: number }>', about: 'Runs one command on a host, asking the person first with the command shown. 15 seconds and 1 MiB of output at most. output is what it printed, stderr its errors; exitCode is -1 where there is none.', requiredPermission: PluginPermission.commandsRun, requiresHostScope: true, requiresPerActionConfirm: true),
  PluginApiCallSpec(name: 'terminal.sessions', tsSignature: 'sessions(): Promise<{ id: string; hostId: string; title: string }[]>', about: 'Lists the terminals open now on the hosts the person chose.', requiredPermission: PluginPermission.terminalRead, requiresHostScope: true),
  PluginApiCallSpec(name: 'terminal.read', tsSignature: 'read(hostId: string, sessionId: string, lines?: number): Promise<string>', about: 'Reads the last lines of an open terminal, 100 unless said. Passwords and keys it recognises are taken out.', requiredPermission: PluginPermission.terminalRead, requiresHostScope: true),
  PluginApiCallSpec(name: 'sftp.write', tsSignature: 'write(hostId: string, remotePath: string, content: string): Promise<void>', about: 'Writes a remote file over SFTP on a scoped host with per-action approval.', requiredPermission: PluginPermission.sftpWrite, requiresHostScope: true, requiresPerActionConfirm: true),
  PluginApiCallSpec(name: 'ports.manage', tsSignature: 'manage(hostId: string, spec: PortForwardSpec): Promise<void>', about: 'Opens or closes a port forward on a scoped host.', requiredPermission: PluginPermission.portsManage, requiresHostScope: true),
  PluginApiCallSpec(name: 'network.fetch', tsSignature: 'fetch(url: string, init?: { method?: string; headers?: Record<string, string>; body?: string }): Promise<{ status: number; body: string }>', about: 'Makes an HTTPS request to a domain named in the manifest, and no other. A redirect to another server goes without your own headers, such as Authorization, and is refused for a request with a body. 15 seconds and 2 MiB at most.', requiredPermission: PluginPermission.network),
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

/// Whether [raw] asks for a password, a PIN or a key ([_kCredentialSpoofPattern]), read as it is
/// and with its lookalike letters folded: folded alone, a word written in Cyrillic (пароль)
/// would be one in two alphabets that the pattern no longer finds.
bool _asksForCredentials(String raw) {
  final stripped = _stripInvisible(raw);
  return _kCredentialSpoofPattern.hasMatch(stripped) ||
      _kCredentialSpoofPattern.hasMatch(_normalizeForSpoofCheck(stripped));
}

String _stripInvisible(String raw) =>
    raw.replaceAll(RegExp(r'[\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF\u00AD]'), '');

/// Strips zero-width format characters and folds full-width letters and common Cyrillic/Greek
/// Latin lookalikes before credential-harvesting detection.
String _normalizeForSpoofCheck(String raw) {
  final stripped = _stripInvisible(raw);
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
    // Full-width forms (U+FF01 to U+FF5E) are the ASCII ones, drawn wider.
    final folded = r >= 0xFF01 && r <= 0xFF5E ? r - 0xFEE0 : r;
    buf.write(confusables[folded] ?? String.fromCharCode(folded));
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

/// What a panel's properties must be: 's' text, 'n' a number, 't' texts, 'r' rows of cells, 'c'
/// blocks, and a map the objects of a list with what each holds. A property that is not here may be
/// anything (it is not drawn). A cell and a tile's value may be a number as well: it is shown.
const Map<String, Map<String, Object>> _kBlockTypes = {
  'table': {'columns': 't', 'rows': 'r', 'title': 's'},
  'list': {
    'items': {'title': 's', 'subtitle': 's', 'badge': 's', 'actionId': 's'},
    'title': 's',
  },
  'tree': {'nodes': {'label': 's'}, 'title': 's'},
  'form': {
    'id': 's',
    'fields': {'name': 's', 'label': 's', 'defaultValue': 's'},
    'submitLabel': 's',
    'title': 's',
  },
  'chart': {'series': {'label': 's', 'value': 'n'}, 'title': 's'},
  'stat_tiles': {'tiles': {'label': 's', 'value': 's'}},
  'tabs': {'tabs': {'label': 's'}, 'activeIndex': 'n'},
  'section': {'title': 's', 'subtitle': 's', 'children': 'c'},
  'code': {'text': 's', 'title': 's'},
  'terminal_output': {'lines': 't', 'title': 's'},
  'diff': {'before': 's', 'after': 's', 'title': 's'},
  'timeline': {'events': {'time': 's', 'text': 's'}, 'title': 's'},
  'progress': {'label': 's', 'value': 'n', 'detail': 's'},
  'badge': {'text': 's', 'tone': 's'},
  'banner': {'message': 's', 'tone': 's', 'actionLabel': 's', 'actionId': 's'},
  'dialog': {'title': 's', 'message': 's', 'confirmLabel': 's', 'confirmAction': 's', 'cancelLabel': 's'},
  'empty_state': {'title': 's', 'message': 's', 'actionLabel': 's', 'actionId': 's'},
  'loading_state': {'message': 's'},
  'error_state': {'message': 's', 'retryLabel': 's', 'retryAction': 's'},
};

/// What is not of its type in a block, said so that its author finds it.
List<String> _wrongTypes(String type, Map<Object?, Object?> node) {
  final errors = <String>[];
  bool shown(Object? v) => v == null || v is String || v is num || v is bool;
  void check(String where, Object expected, Object? value) {
    if (value == null) return;
    switch (expected) {
      case 's' when !shown(value):
        errors.add('$where must be a text.');
      case 'n' when value is! num || !value.isFinite:
        errors.add('$where must be a number.');
      case 't' when value is! List || !value.every(shown):
        errors.add('$where must be a list of texts.');
      case 'r' when value is! List || !value.every((r) => r is List && r.every(shown)):
        errors.add('$where must be a list of rows, each a list of texts.');
      case 'c' when value is! List:
        errors.add('$where must be a list of blocks.');
      case final Map<String, Object> each:
        if (value is! List || !value.every((x) => x is Map)) {
          errors.add('$where must be a list of objects.');
          return;
        }
        for (final item in value) {
          for (final p in each.entries) {
            check('$where: ${p.key}', p.value, (item as Map)[p.key]);
          }
        }
    }
  }

  for (final p in (_kBlockTypes[type] ?? const <String, Object>{}).entries) {
    check('"$type" ${p.key}', p.value, node[p.key]);
  }
  return errors;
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
    if (_asksForCredentials(allText.toString())) {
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
  errors.addAll(_wrongTypes(type, node));
  if (type == 'form' || type == 'dialog') {
    final textBlob = '${node['title'] ?? ''} ${node['message'] ?? ''} ${jsonEncode(node['fields'] ?? const [])}';
    if (_asksForCredentials(textBlob)) {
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
    ..writeln(PluginPermission.values.where((p) => p.available).map((p) => "  | '${p.id}'").join('\n'))
    ..writeln(';')
    ..writeln()
    ..writeln('export type PluginBlockType =')
    ..writeln(kPluginPanelBlocks.map((blk) => "  | '${blk.type}'").join('\n'))
    ..writeln(';')
    ..writeln()
    ..writeln('export interface PluginPanelAction { actionId: string; payload: Record<string, unknown>; }')
    ..writeln()
    ..writeln('export interface PluginPanelNode {')
    ..writeln('  type: PluginBlockType;')
    ..writeln('  [prop: string]: unknown;')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface ZestHost {')
    ..writeln('  id: string; name: string; address: string; port: number; protocol: string; user: string; group: string | null;')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface HostPatch { name?: string; notes?: string; }')
    ..writeln()
    ..writeln('declare const zest: {')
    ..writeln('  readonly run: {')
    ..writeln('    /** null when the person chose Run; "panel.action" when a button of the panel started this run. */')
    ..writeln('    readonly event: "panel.action" | null;')
    ..writeln('  };');

  final byNs = <String, List<PluginApiCallSpec>>{};
  for (final c in kPluginApiV2Calls.where((c) => c.available)) {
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
              'enum': [for (final p in PluginPermission.values) if (p.available) p.id],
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
    ..writeln('# ZestSSH Plugin Builder Reference (API v$kPluginApiVersion)')
    ..writeln()
    ..writeln('Generated from `lib/features/plugins/plugin_schema.dart`. Do not edit by hand.')
    ..writeln()
    ..write(_authorGuide())
    ..writeln()
    ..writeln('## Types (`zest-plugin.d.ts`)')
    ..writeln()
    ..writeln('```ts')
    ..write(generatePluginTypeScriptDeclarations())
    ..writeln('```');
  return b.toString();
}

/// What an author, a person or an AI app, has to know to write a plugin that
/// works: said once, for the reference and for the prompt.
String _authorGuide() {
  final b = StringBuffer()
    ..writeln('## The two files')
    ..writeln()
    ..writeln('- `manifest.json`: `id` (like `org.example.my-plugin`: lower case, at least three parts; `com.affluentlabs.*` is reserved), `name`, `version` (like `1.0.0`), `apiVersion` ($kPluginApiVersion), `entry` (`main.js` or `main.ts`), `description`, `author`, `permissions` (each `{ "name", "reason" }`, the reason at least 10 letters, in plain words, shown to the person), and `domains` (exact names such as `api.example.com`, no wildcards) where it uses the network. Nothing else.')
    ..writeln('- `main.js` or `main.ts`: one file, plain JavaScript or TypeScript. There is no import, no `require`, no DOM, no `setTimeout`, no Node.js and no `fetch`: only the language and `zest`.')
    ..writeln()
    ..writeln('To try it: put both files in a ZIP file, not in a folder inside it, and choose **Plugins > Install local file**. At most 64 files and 4 MB.')
    ..writeln()
    ..writeln('## How it runs')
    ..writeln()
    ..writeln('- **Run** runs the whole file once, from its top. When it ends, the app shows the panel named `main`. Nothing runs in the background, and there is no panel without `await zest.panels.render("main", ...)`.')
    ..writeln('- When the person uses a button or an item of the panel, the file is run again from its top, and then the handler given to `zest.events.on("panel.action", ...)` is called with `{ actionId, payload }`. Nothing is left from the run before: keep what is needed in `zest.storage`. `zest.run.event` is `"panel.action"` in such a run and `null` after Run, so that work meant for Run is not done twice.')
    ..writeln('- Await every call. A call that is refused, not allowed or fails throws an Error whose message says why: catch it for each host, so that one host does not end the rest.')
    ..writeln('- A run has 2 seconds of its own time. Waiting for the person, a server or the network does not count.')
    ..writeln('- The person is asked before every command, so do all that is needed on a host in one readable command, and only read unless the plugin is for changing something.')
    ..writeln()
    ..writeln('## Permissions')
    ..writeln()
    ..writeln('All are off, and no host is chosen, until the person changes that. Declare only what is used.')
    ..writeln();
  for (final p in PluginPermission.values.where((p) => p.available)) {
    b.writeln('- `${p.id}`: ${p.warning}');
  }
  b
    ..writeln()
    ..writeln('## Calls')
    ..writeln();
  for (final c in kPluginApiV2Calls.where((c) => c.available)) {
    final perm = c.requiredPermission == null ? 'No permission needed.' : 'Needs `${c.requiredPermission!.id}`.';
    b.writeln('- `zest.${c.name.split('.').first}.${c.tsSignature}`: ${c.about} $perm');
  }
  b
    ..writeln()
    ..writeln('A host is `{ id, name, address, port, protocol, user, group }`, the group by its name. Commands run only on hosts whose `protocol` is `"ssh"`.')
    ..writeln()
    ..writeln('## Blocks')
    ..writeln()
    ..writeln('A panel is one block, `{ "type": ..., ... }`, usually a `section` with others in its `children`. Values are shown as text. Images and links to other sites are not shown, and a form must not ask for a password, a PIN or a key.')
    ..writeln();
  for (final blk in kPluginPanelBlocks) {
    b.writeln('- `${blk.type}`: ${blk.summary} `${blk.props}`.');
  }
  b
    ..writeln()
    ..writeln('## A whole plugin')
    ..writeln()
    ..writeln('```json')
    ..writeln(kPluginExampleManifest.trim())
    ..writeln('```')
    ..writeln()
    ..writeln('```js')
    ..writeln(kPluginExampleSource.trim())
    ..writeln('```');
  return b.toString();
}

/// The example the guide gives, which a test installs and runs.
const String kPluginExampleManifest = r"""
{
  "id": "org.example.kernel-versions",
  "name": "Kernel versions",
  "version": "1.0.0",
  "apiVersion": 2,
  "entry": "main.js",
  "description": "Shows which kernel each of your servers runs.",
  "author": "Example",
  "permissions": [
    { "name": "hosts.read", "reason": "Know the names of the servers you chose." },
    { "name": "commands.run", "reason": "Ask each server for its kernel with uname." }
  ],
  "domains": []
}
""";

const String kPluginExampleSource = r"""
async function check() {
  const hosts = (await zest.hosts.list()).filter((h) => h.protocol === 'ssh');
  if (hosts.length === 0) {
    await zest.panels.render('main', {
      type: 'empty_state',
      title: 'No servers chosen',
      message: 'Choose the servers under Host access, then run it again.',
    });
    return;
  }
  const rows = [];
  for (const host of hosts) {
    try {
      const result = await zest.commands.run(host.id, 'uname -sr');
      rows.push([host.name, result.exitCode === 0 ? result.output.trim() : result.stderr.trim()]);
    } catch (error) {
      rows.push([host.name, error.message]);
    }
  }
  await zest.panels.render('main', {
    type: 'section',
    title: 'Kernel versions',
    children: [
      { type: 'table', columns: ['Server', 'Kernel'], rows },
      { type: 'banner', message: 'All of them were asked.', actionLabel: 'Check again', actionId: 'again' },
    ],
  });
}

zest.events.on('panel.action', async (action) => {
  if (action.actionId === 'again') await check();
});

if (zest.run.event === null) await check();
""";

/// Generates the ready-to-paste AI Prompt Page text (B13) strictly from the single-source tables.
String generateAiBuilderPrompt() => """
Write a plugin for ZestSSH, an SSH app. Give me two files, manifest.json and main.js, complete and ready to use, and nothing I have to fill in. Use only what is described below: a call, a permission or a block that is not listed does not exist. If what I ask for cannot be done with it, say so instead of inventing something.

${_authorGuide()}
What I want the plugin to do:
""";
