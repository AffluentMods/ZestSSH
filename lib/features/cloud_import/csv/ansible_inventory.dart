/// Ansible inventory reader (5.3): reads INI and YAML inventory files into
/// [CsvHostFile] rows for the shared host import review flow.
///
/// Supported:
/// - INI and YAML inventories (hosts, groups, `:children` / `children:`,
///   `:vars` / `vars:`, and the `all` group).
/// - Host and group variables `ansible_host`, `ansible_port`, `ansible_user`
///   and legacy `ansible_ssh_host`, `ansible_ssh_port`, `ansible_ssh_user`.
/// - Host range patterns (`web[01:20].example.com`, `db-[a:c]`, step syntax
///   `[01:10:2]`) expanded up to [kAnsibleMaxRangeExpand] per pattern and
///   [kCsvMaxHosts] per file.
/// - Passwords and other secrets (`ansible_password`, `ansible_ssh_pass`,
///   `ansible_become_pass`, `!vault` / `$ANSIBLE_VAULT;`) are skipped,
///   discarded immediately, and counted in [CsvHostFile.secretsSkipped].
library;

import 'package:zestssh/features/cloud_import/cloud_machine.dart' show cleanCloudText;
import 'package:zestssh/features/cloud_import/csv/csv_hosts.dart';

/// Maximum hosts expanded from a single range pattern such as `web[01:500]`.
const kAnsibleMaxRangeExpand = 200;

/// Maximum single line length inspected during detection and parsing.
const _kMaxLineLength = 64 * 1024;

/// Maximum YAML group nesting depth to guard against hostile files.
const _kMaxYamlDepth = 32;

final _lineSplit = RegExp(r'\r\n|\r|\n');

/// Keys treated as secrets and never read or stored.
const _kExactSecretKeys = {
  'ansible_password',
  'ansible_ssh_pass',
  'ansible_become_pass',
  'ansible_become_password',
  'ansible_sudo_pass',
  'ansible_su_pass',
  'ansible_winrm_password',
  'ansible_httpapi_pass',
  'ansible_ssh_private_key',
  'password',
  'passwd',
  'secret',
  'token',
  'api_key',
  'vault_password',
};

const _kSecretKeySuffixes = [
  '_pass',
  '_password',
  '_passwd',
  '_secret',
  '_token',
  '_api_key',
  '_private_key',
];

const _kAnsibleVarMarker = [
  'ansible_host',
  'ansible_port',
  'ansible_user',
  'ansible_ssh_host',
  'ansible_ssh_port',
  'ansible_ssh_user',
  'ansible_connection',
  'ansible_python_interpreter',
  'ansible_become',
  'ansible_password',
  'ansible_ssh_pass',
];

/// Whether [key] names a password or other secret variable.
bool isAnsibleSecretKey(String key) {
  final k = key.trim().toLowerCase();
  if (k.isEmpty) return false;
  if (_kExactSecretKeys.contains(k)) return true;
  for (final suffix in _kSecretKeySuffixes) {
    if (k.endsWith(suffix)) return true;
  }
  return false;
}

/// Whether [value] holds an Ansible Vault tag or encrypted payload.
bool isAnsibleVaultValue(String value) {
  final v = value.trim();
  if (v.isEmpty) return false;
  if (v == '!vault' || v.startsWith('!vault ') || v.startsWith('!vault\t')) return true;
  if (v.contains(r'$ANSIBLE_VAULT;')) return true;
  return false;
}

/// Whether [text] looks like an Ansible inventory (INI or YAML).
///
/// Linear time over [text] so hostile files cannot stall the detector.
/// App-specific formats (WinSCP, PuTTY, MobaXterm, SecureCRT, Remmina, RDP)
/// are checked before this in [importLookAt] and [hostFileKindOf].
bool isAnsibleInventory(String text) {
  if (text.isEmpty || text.length > kCsvMaxBytes) return false;
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final trimmed = text.trimLeft();
  if (trimmed.isEmpty) return false;
  // Plain JSON is not an Ansible inventory here.
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    if (trimmed.startsWith('{')) return false;
  }
  return _looksLikeAnsibleYaml(text) || _looksLikeAnsibleIni(text);
}

bool _looksLikeAnsibleIni(String text) {
  final lines = text.split(_lineSplit);
  var hasGroupSection = false;
  var hasHostInGroup = false;
  var inSection = false;
  var sectionIsVarsOrChildren = false;
  var checked = 0;

  for (final raw in lines) {
    if (raw.length > _kMaxLineLength) continue;
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) continue;
    checked++;
    if (checked > 400 && !hasGroupSection) break;

    if (line.startsWith('[') && line.endsWith(']') && line.length > 2) {
      final header = line.substring(1, line.length - 1).trim();
      if (header.isEmpty || header.contains('[') || header.contains(']')) continue;
      final lower = header.toLowerCase();
      if (lower == 'remmina' ||
          lower.startsWith('bookmarks') ||
          lower.startsWith(r'sessions\') ||
          lower.startsWith('hkey_')) {
        return false;
      }
      if (lower.endsWith(':vars') || lower.endsWith(':children')) {
        final base = header.substring(0, header.lastIndexOf(':')).trim();
        if (_isValidIniGroupName(base)) return true;
      }
      if (_isValidIniGroupName(header)) {
        hasGroupSection = true;
        inSection = true;
        sectionIsVarsOrChildren = false;
      } else {
        inSection = false;
      }
      continue;
    }

    // Explicit ansible_* variable on a line is a strong signal even without a group header.
    if (_lineHasAnsibleVar(line)) return true;

    if (inSection && !sectionIsVarsOrChildren) {
      final firstToken = _firstNonSpaceToken(line);
      if (firstToken.isNotEmpty && !firstToken.contains('=')) {
        // Looks like a host entry (possibly followed by k=v vars) rather than key=value INI config.
        if (_looksLikeHostToken(firstToken)) {
          hasHostInGroup = true;
        }
      }
    }
  }
  return hasGroupSection && hasHostInGroup;
}

bool _isValidIniGroupName(String name) {
  if (name.isEmpty || name.length > 128) return false;
  for (var i = 0; i < name.length; i++) {
    final c = name.codeUnitAt(i);
    final ok = (c >= 0x41 && c <= 0x5A) || // A-Z
        (c >= 0x61 && c <= 0x7A) || // a-z
        (c >= 0x30 && c <= 0x39) || // 0-9
        c == 0x5F || // _
        c == 0x2D || // -
        c == 0x2E; // .
    if (!ok) return false;
  }
  return true;
}

bool _lineHasAnsibleVar(String line) {
  final lower = line.toLowerCase();
  for (final marker in _kAnsibleVarMarker) {
    final idx = lower.indexOf(marker);
    if (idx >= 0) {
      final beforeOk = idx == 0 || lower.codeUnitAt(idx - 1) <= 0x20;
      final after = idx + marker.length;
      if (beforeOk && after < lower.length && (lower[after] == '=' || lower[after] == ' ' || lower[after] == '\t')) {
        if (lower.indexOf('=', after) >= 0) return true;
      }
    }
  }
  return false;
}

String _firstNonSpaceToken(String line) {
  var end = 0;
  while (end < line.length && line.codeUnitAt(end) > 0x20) {
    end++;
  }
  return line.substring(0, end);
}

bool _looksLikeHostToken(String token) {
  if (token.isEmpty || token.length > 255) return false;
  if (token.startsWith('-') || token.contains('/') || token.contains('\\')) return false;
  // Exclude obvious prose punctuation.
  if (token.endsWith(',') || token.endsWith(';') || token.endsWith('?') || token.endsWith('!')) return false;
  return true;
}

bool _looksLikeAnsibleYaml(String text) {
  final lines = text.split(_lineSplit);
  var sawTopGroup = false;
  var sawHostsOrChildren = false;
  var sawAll = false;
  var sawAnsibleKey = false;
  var checked = 0;

  for (final raw in lines) {
    if (raw.length > _kMaxLineLength) continue;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#') || trimmed == '---' || trimmed == '...') continue;
    checked++;
    if (checked > 400 && !sawTopGroup) break;

    final indent = _leadingSpaces(raw);
    if (indent == 0) {
      // Top-level YAML mapping key: `all:` or `webservers:` (no value after colon, except comment).
      final colon = _findYamlColon(trimmed);
      if (colon <= 0) {
        // Non-YAML line at top level (e.g. `[group]`, CSV, SSH config).
        if (!sawTopGroup) return false;
        continue;
      }
      final key = _unquoteScalar(trimmed.substring(0, colon).trim());
      final rest = _stripYamlComment(trimmed.substring(colon + 1)).trim();
      if (key.isEmpty || key.contains(' ') || key.contains(',')) continue;
      if (rest.isEmpty || rest.startsWith('{')) {
        sawTopGroup = true;
        if (key == 'all') sawAll = true;
      }
    } else if (sawTopGroup) {
      final colon = _findYamlColon(trimmed);
      if (colon > 0) {
        final key = _unquoteScalar(trimmed.substring(0, colon).trim());
        if (key == 'hosts' || key == 'children') {
          sawHostsOrChildren = true;
          if (sawAll) return true;
        } else if (key == 'vars' && sawAll) {
          sawHostsOrChildren = true;
        }
        final lower = key.toLowerCase();
        if (_kAnsibleVarMarker.contains(lower)) {
          sawAnsibleKey = true;
        }
      }
    }
  }
  return sawTopGroup && (sawHostsOrChildren || sawAnsibleKey);
}

/// Expands an Ansible host pattern such as `web[01:20].example.com` or
/// `db-[a:c].example.com` into individual hostnames, stopping at [cap].
///
/// IPv6 bracket literals like `[2001:db8::1]` are left intact.
({List<String> hosts, bool capped, bool invalid}) expandAnsibleRange(
  String pattern, {
  int cap = kAnsibleMaxRangeExpand,
}) {
  if (!pattern.contains('[')) {
    return (hosts: [pattern], capped: false, invalid: false);
  }

  final parts = <List<String>>[];
  var capped = false;
  var pos = 0;

  while (pos < pattern.length) {
    final open = pattern.indexOf('[', pos);
    if (open < 0) {
      parts.add([pattern.substring(pos)]);
      break;
    }
    if (open > pos) {
      parts.add([pattern.substring(pos, open)]);
    }
    final close = pattern.indexOf(']', open + 1);
    if (close < 0) {
      return (hosts: const [], capped: false, invalid: true);
    }
    final inside = pattern.substring(open + 1, close);
    final expanded = _expandSingleBracket(inside, cap: cap);
    if (expanded == null) {
      // Not a range (for example an IPv6 address `[2001:db8::1]`): keep literal.
      parts.add([pattern.substring(open, close + 1)]);
    } else if (expanded.invalid) {
      return (hosts: const [], capped: false, invalid: true);
    } else {
      if (expanded.capped) capped = true;
      parts.add(expanded.values);
    }
    pos = close + 1;
  }

  // Cartesian product bounded by [cap].
  var current = <String>[''];
  for (final segment in parts) {
    final next = <String>[];
    for (final prefix in current) {
      for (final piece in segment) {
        if (next.length >= cap) {
          capped = true;
          break;
        }
        next.add('$prefix$piece');
      }
      if (next.length >= cap) break;
    }
    current = next;
  }
  return (hosts: current, capped: capped, invalid: false);
}

final _numRange = RegExp(r'^(\d+):(\d+)(?::(\d+))?$');
final _lowerRange = RegExp(r'^([a-z]):([a-z])(?::(\d+))?$');
final _upperRange = RegExp(r'^([A-Z]):([A-Z])(?::(\d+))?$');

({List<String> values, bool capped, bool invalid})? _expandSingleBracket(String inside, {required int cap}) {
  // IPv6 addresses contain `::` or hex letters of length > 1; they never match
  // the strict numeric or single-letter range patterns below.
  final numMatch = _numRange.firstMatch(inside);
  if (numMatch != null) {
    final startStr = numMatch.group(1)!;
    final endStr = numMatch.group(2)!;
    final stepStr = numMatch.group(3);
    if (startStr.length > 9 || endStr.length > 9 || (stepStr != null && stepStr.length > 9)) {
      return (values: const [], capped: false, invalid: true);
    }
    final start = int.tryParse(startStr);
    final end = int.tryParse(endStr);
    final step = stepStr == null ? 1 : int.tryParse(stepStr);
    if (start == null || end == null || step == null || step <= 0 || start > end) {
      return (values: const [], capped: false, invalid: true);
    }
    final padWidth = startStr.length > 1 && startStr.startsWith('0') ? startStr.length : 0;
    final out = <String>[];
    var capped = false;
    for (var n = start; n <= end; n += step) {
      if (out.length >= cap) {
        capped = true;
        break;
      }
      final s = n.toString();
      out.add(padWidth > 0 ? s.padLeft(padWidth, '0') : s);
    }
    return (values: out, capped: capped, invalid: false);
  }

  final alphaMatch = _lowerRange.firstMatch(inside) ?? _upperRange.firstMatch(inside);
  if (alphaMatch != null) {
    final start = alphaMatch.group(1)!.codeUnitAt(0);
    final end = alphaMatch.group(2)!.codeUnitAt(0);
    final stepStr = alphaMatch.group(3);
    final step = stepStr == null ? 1 : int.tryParse(stepStr);
    if (step == null || step <= 0 || start > end) {
      return (values: const [], capped: false, invalid: true);
    }
    final out = <String>[];
    var capped = false;
    for (var c = start; c <= end; c += step) {
      if (out.length >= cap) {
        capped = true;
        break;
      }
      out.add(String.fromCharCode(c));
    }
    return (values: out, capped: capped, invalid: false);
  }

  // If it looks like a broken range (contains a single colon and no hex IPv6 shape),
  // leave it null so it is either kept as IPv6 or caught by address validation.
  return null;
}

/// Reads an Ansible inventory (INI or YAML) into [CsvHostFile].
CsvHostFile readAnsibleInventory(String text) {
  if (text.length > kCsvMaxBytes) return const CsvHostFile(problem: CsvFileProblem.tooLarge);
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  if (text.trim().isEmpty) return const CsvHostFile(problem: CsvFileProblem.empty);

  final model = _looksLikeAnsibleYaml(text) ? _parseYamlInventory(text) : _parseIniInventory(text);
  return _resolveModel(model);
}

// ── Shared Intermediate Model ────────────────────────────────────────────────

class _VarBag {
  String? ansibleHost;
  String? sshHost;
  String? ansiblePort;
  String? sshPort;
  String? ansibleUser;
  String? sshUser;

  void setVar(String key, String value) {
    switch (key.trim().toLowerCase()) {
      case 'ansible_host':
        ansibleHost = value;
      case 'ansible_ssh_host':
        sshHost = value;
      case 'ansible_port':
        ansiblePort = value;
      case 'ansible_ssh_port':
        sshPort = value;
      case 'ansible_user':
        ansibleUser = value;
      case 'ansible_ssh_user':
        sshUser = value;
    }
  }

  String? get host => ansibleHost ?? sshHost;
  String? get port => ansiblePort ?? sshPort;
  String? get user => ansibleUser ?? sshUser;

  void mergeLayer(_VarBag moreSpecific) {
    if (moreSpecific.host != null) {
      ansibleHost = moreSpecific.host;
      sshHost = null;
    }
    if (moreSpecific.port != null) {
      ansiblePort = moreSpecific.port;
      sshPort = null;
    }
    if (moreSpecific.user != null) {
      ansibleUser = moreSpecific.user;
      sshUser = null;
    }
  }
}

class _HostEntry {
  _HostEntry({required this.name, required this.line});

  final String name;
  final int line;
  String? inlinePort;
  final List<String> groups = [];
  final _VarBag vars = _VarBag();
}

class _MalformedEntry {
  const _MalformedEntry({required this.line, required this.text});
  final int line;
  final String text;
}

class _AnsibleModel {
  final Map<String, _VarBag> groupVars = {};
  final Map<String, List<String>> groupParents = {};
  final Map<String, _HostEntry> hosts = {};
  final List<String> hostOrder = [];
  final List<_MalformedEntry> malformed = [];
  int secretsSkipped = 0;
  bool rangeCapped = false;
  bool cut = false;

  _VarBag varsOf(String group) => groupVars.putIfAbsent(group, _VarBag.new);

  void addChild(String parent, String child) {
    if (parent == child) return;
    final parents = groupParents.putIfAbsent(child, () => []);
    if (!parents.contains(parent)) parents.add(parent);
  }

  _HostEntry hostEntry(String name, int line) {
    return hosts.putIfAbsent(name, () {
      hostOrder.add(name);
      return _HostEntry(name: name, line: line);
    });
  }
}

/// Resolves group inheritance, variable precedence, and converts [_AnsibleModel]
/// into a [CsvHostFile] with unique line numbers per emitted row.
CsvHostFile _resolveModel(_AnsibleModel model) {
  if (model.hostOrder.isEmpty && model.malformed.isEmpty) {
    return CsvHostFile(
      problem: CsvFileProblem.empty,
      secretsSkipped: model.secretsSkipped,
      rangeCapped: model.rangeCapped,
    );
  }

  // Collect ancestors for a group with cycle protection, ordered from
  // outermost ancestor down to the group itself.
  List<String> ancestorChain(String group) {
    final visited = <String>{};
    final result = <String>[];

    void walk(String g) {
      if (!visited.add(g)) return;
      final parents = model.groupParents[g];
      if (parents != null) {
        for (final p in parents) {
          walk(p);
        }
      }
      result.add(g);
    }

    walk(group);
    return result;
  }

  final combined = <({int sortLine, CsvHostRow row})>[];

  for (final name in model.hostOrder) {
    final entry = model.hosts[name]!;
    // Variable precedence: all < ancestor groups < direct group < host vars.
    final resolved = _VarBag();
    final allVars = model.groupVars['all'];
    if (allVars != null) resolved.mergeLayer(allVars);

    String? displayGroup;
    for (final g in entry.groups) {
      if (g != 'all' && g != 'ungrouped') {
        displayGroup ??= g;
      }
      for (final anc in ancestorChain(g)) {
        if (anc == 'all') continue;
        final gv = model.groupVars[anc];
        if (gv != null) resolved.mergeLayer(gv);
      }
    }
    resolved.mergeLayer(entry.vars);

    final effectiveHost = (resolved.host ?? entry.name).trim();
    final portText = (resolved.port ?? entry.inlinePort)?.trim();
    int? port;
    if (portText != null && portText.isNotEmpty) {
      // Pass 0 for non-numeric ports so importedHostRow flags CsvRowProblem.badPort.
      port = int.tryParse(portText) ?? 0;
    }

    final row = importedHostRow(
      line: entry.line,
      name: entry.name,
      host: effectiveHost,
      port: port,
      user: resolved.user,
      group: displayGroup,
    );
    combined.add((sortLine: entry.line, row: row));
  }

  for (final bad in model.malformed) {
    combined.add((
      sortLine: bad.line,
      row: CsvHostRow(
        line: bad.line,
        name: cleanCloudText(bad.text, max: 255),
        host: '',
        problem: CsvRowProblem.badHost,
      ),
    ));
  }

  combined.sort((a, b) => a.sortLine.compareTo(b.sortLine));

  // Ensure every emitted row has a strictly unique `line` identifier (required
  // by CsvImportDialog's ValueKey('csv-row-${row.line}') and checkbox tracking,
  // especially when a single range line expands to multiple hosts).
  final rows = <CsvHostRow>[];
  var lastLine = 0;
  var cut = model.cut;
  for (final item in combined) {
    if (rows.length >= kCsvMaxHosts) {
      cut = true;
      break;
    }
    final uniqueLine = item.row.line > lastLine ? item.row.line : lastLine + 1;
    lastLine = uniqueLine;
    if (uniqueLine == item.row.line) {
      rows.add(item.row);
    } else {
      final r = item.row;
      rows.add(CsvHostRow(
        line: uniqueLine,
        name: r.name,
        host: r.host,
        port: r.port,
        user: r.user,
        group: r.group,
        tags: r.tags,
        key: r.key,
        protocol: r.protocol,
        note: r.note,
        problem: r.problem,
      ));
    }
  }

  return CsvHostFile(
    rows: rows,
    cut: cut,
    secretsSkipped: model.secretsSkipped,
    rangeCapped: model.rangeCapped,
  );
}

// ── INI Parser ───────────────────────────────────────────────────────────────

enum _IniMode { hosts, vars, children }

_AnsibleModel _parseIniInventory(String text) {
  final model = _AnsibleModel();
  final lines = text.split(_lineSplit);
  var currentGroup = 'ungrouped';
  var mode = _IniMode.hosts;

  for (var i = 0; i < lines.length; i++) {
    final lineNo = i + 1;
    final raw = lines[i];
    if (raw.length > _kMaxLineLength) {
      model.malformed.add(_MalformedEntry(line: lineNo, text: raw.substring(0, 120)));
      continue;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#') || trimmed.startsWith(';')) continue;

    if (trimmed.startsWith('[')) {
      final headerBody = _stripIniComment(trimmed).trim();
      if (!headerBody.endsWith(']') || headerBody.length <= 2) {
        model.malformed.add(_MalformedEntry(line: lineNo, text: trimmed));
        continue;
      }
      final inside = headerBody.substring(1, headerBody.length - 1).trim();
      if (inside.isEmpty || inside.contains('[') || inside.contains(']')) {
        model.malformed.add(_MalformedEntry(line: lineNo, text: trimmed));
        continue;
      }
      final colon = inside.indexOf(':');
      if (colon >= 0) {
        final groupName = inside.substring(0, colon).trim();
        final kind = inside.substring(colon + 1).trim().toLowerCase();
        if (groupName.isEmpty) {
          model.malformed.add(_MalformedEntry(line: lineNo, text: trimmed));
          continue;
        }
        currentGroup = groupName;
        if (kind == 'vars') {
          mode = _IniMode.vars;
        } else if (kind == 'children') {
          mode = _IniMode.children;
        } else {
          model.malformed.add(_MalformedEntry(line: lineNo, text: trimmed));
        }
      } else {
        currentGroup = inside;
        mode = _IniMode.hosts;
      }
      continue;
    }

    switch (mode) {
      case _IniMode.children:
        final clean = _stripIniComment(trimmed).trim();
        if (clean.isEmpty) continue;
        if (clean.contains(' ') || clean.contains('\t')) {
          model.malformed.add(_MalformedEntry(line: lineNo, text: trimmed));
        } else {
          model.addChild(currentGroup, clean);
        }

      case _IniMode.vars:
        final clean = _stripIniComment(trimmed).trim();
        final eq = clean.indexOf('=');
        if (eq <= 0) {
          model.malformed.add(_MalformedEntry(line: lineNo, text: trimmed));
          continue;
        }
        final key = clean.substring(0, eq).trim();
        final value = _unquoteScalar(clean.substring(eq + 1).trim());
        if (isAnsibleSecretKey(key) || isAnsibleVaultValue(value)) {
          model.secretsSkipped++;
        } else {
          model.varsOf(currentGroup).setVar(key, value);
        }

      case _IniMode.hosts:
        final tokenized = _tokenizeIniHostLine(trimmed);
        if (tokenized == null || tokenized.isEmpty) {
          model.malformed.add(_MalformedEntry(line: lineNo, text: trimmed));
          continue;
        }
        final hostToken = tokenized.first;
        final hostVars = _VarBag();
        var lineBad = false;
        for (var t = 1; t < tokenized.length; t++) {
          final tok = tokenized[t];
          final eq = tok.indexOf('=');
          if (eq <= 0) {
            lineBad = true;
            break;
          }
          final key = tok.substring(0, eq).trim();
          final value = _unquoteScalar(tok.substring(eq + 1).trim());
          if (isAnsibleSecretKey(key) || isAnsibleVaultValue(value)) {
            model.secretsSkipped++;
          } else {
            hostVars.setVar(key, value);
          }
        }
        if (lineBad) {
          model.malformed.add(_MalformedEntry(line: lineNo, text: trimmed));
          continue;
        }
        final split = _splitHostAndPort(hostToken);
        final expanded = expandAnsibleRange(split.host);
        if (expanded.invalid) {
          model.malformed.add(_MalformedEntry(line: lineNo, text: hostToken));
          continue;
        }
        if (expanded.capped) model.rangeCapped = true;
        for (final h in expanded.hosts) {
          if (model.hostOrder.length >= kCsvMaxHosts && !model.hosts.containsKey(h)) {
            model.cut = true;
            break;
          }
          final entry = model.hostEntry(h, lineNo);
          if (!entry.groups.contains(currentGroup)) entry.groups.add(currentGroup);
          if (split.port != null) entry.inlinePort = split.port;
          entry.vars.mergeLayer(hostVars);
        }
    }
  }
  return model;
}

/// Strips inline `#` or `;` comments outside single or double quotes.
String _stripIniComment(String line) {
  var inSingle = false;
  var inDouble = false;
  var escaped = false;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (c == '\\' && inDouble) {
      escaped = true;
      continue;
    }
    if (c == "'" && !inDouble) {
      inSingle = !inSingle;
      continue;
    }
    if (c == '"' && !inSingle) {
      inDouble = !inDouble;
      continue;
    }
    if (!inSingle && !inDouble && (c == '#' || c == ';')) {
      if (i == 0 || line.codeUnitAt(i - 1) <= 0x20) {
        return line.substring(0, i);
      }
    }
  }
  return line;
}

/// Tokenizes an INI host line into whitespace-separated tokens, respecting
/// quotes. Returns null on an unclosed quote.
List<String>? _tokenizeIniHostLine(String line) {
  final tokens = <String>[];
  final buf = StringBuffer();
  var inSingle = false;
  var inDouble = false;
  var escaped = false;

  void flush() {
    if (buf.isNotEmpty) {
      tokens.add(buf.toString());
      buf.clear();
    }
  }

  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (escaped) {
      buf.write(c);
      escaped = false;
      continue;
    }
    if (c == '\\' && inDouble) {
      escaped = true;
      continue;
    }
    if (c == "'" && !inDouble) {
      inSingle = !inSingle;
      buf.write(c);
      continue;
    }
    if (c == '"' && !inSingle) {
      inDouble = !inDouble;
      buf.write(c);
      continue;
    }
    if (!inSingle && !inDouble) {
      if ((c == '#' || c == ';') && (i == 0 || line.codeUnitAt(i - 1) <= 0x20)) {
        break;
      }
      if (c == ' ' || c == '\t') {
        flush();
        continue;
      }
    }
    buf.write(c);
  }
  if (inSingle || inDouble) return null;
  flush();
  return tokens;
}

/// Splits an INI host token into `(host, port?)`, handling `[ipv6]:port`,
/// `web[01:10].example.com:2222`, and `host:2222`.
({String host, String? port}) _splitHostAndPort(String token) {
  // Check bracketed IPv6 with port: `[2001:db8::1]:2222`.
  if (token.startsWith('[')) {
    final close = token.indexOf(']');
    if (close > 0 && close + 1 < token.length && token[close + 1] == ':') {
      final candidate = token.substring(close + 2);
      return (host: token.substring(1, close), port: candidate);
    }
    if (close == token.length - 1) {
      // Bare bracketed IPv6 `[2001:db8::1]` without port.
      final inside = token.substring(1, close);
      if (inside.contains('::') || ':'.allMatches(inside).length >= 2) {
        return (host: inside, port: null);
      }
    }
  }
  // Find a trailing `:port` outside any `[...]` range expression.
  var depth = 0;
  var lastColon = -1;
  var colonCountOutside = 0;
  for (var i = 0; i < token.length; i++) {
    final c = token[i];
    if (c == '[') {
      depth++;
    } else if (c == ']' && depth > 0) {
      depth--;
    } else if (c == ':' && depth == 0) {
      colonCountOutside++;
      lastColon = i;
    }
  }
  if (colonCountOutside == 1 && lastColon > 0) {
    return (host: token.substring(0, lastColon), port: token.substring(lastColon + 1));
  }
  return (host: token, port: null);
}

// ── YAML Parser ──────────────────────────────────────────────────────────────

class _YamlLine {
  const _YamlLine({required this.lineNo, required this.indent, required this.text});
  final int lineNo;
  final int indent;
  final String text;
}

_AnsibleModel _parseYamlInventory(String text) {
  final model = _AnsibleModel();
  final rawLines = text.split(_lineSplit);
  final lines = <_YamlLine>[];
  for (var i = 0; i < rawLines.length; i++) {
    final raw = rawLines[i];
    if (raw.length > _kMaxLineLength) {
      model.malformed.add(_MalformedEntry(line: i + 1, text: raw.substring(0, 120)));
      continue;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#') || trimmed == '---' || trimmed == '...') continue;
    lines.add(_YamlLine(lineNo: i + 1, indent: _leadingSpaces(raw), text: trimmed));
  }

  var index = 0;

  /// Skips any lines indented strictly deeper than [parentIndent].
  void skipBlock(int parentIndent) {
    while (index < lines.length && lines[index].indent > parentIndent) {
      index++;
    }
  }

  void parseVarsMap(int mapIndent, void Function(String key, String value) onVar) {
    while (index < lines.length && lines[index].indent >= mapIndent) {
      final line = lines[index];
      if (line.indent > mapIndent) {
        index++;
        continue;
      }
      final colon = _findYamlColon(line.text);
      if (colon <= 0) {
        model.malformed.add(_MalformedEntry(line: line.lineNo, text: line.text));
        index++;
        continue;
      }
      final key = _unquoteScalar(line.text.substring(0, colon).trim());
      final rawVal = _stripYamlComment(line.text.substring(colon + 1)).trim();
      index++;

      if (isAnsibleVaultValue(rawVal) || isAnsibleSecretKey(key)) {
        model.secretsSkipped++;
        // Consume any indented block scalar (e.g. `!vault |` payload).
        skipBlock(line.indent);
        continue;
      }
      if (_isYamlBlockScalar(rawVal)) {
        // Multi-line block scalar for a non-secret var: collect or skip safely.
        final buf = StringBuffer();
        while (index < lines.length && lines[index].indent > line.indent) {
          if (buf.isNotEmpty) buf.write('\n');
          buf.write(lines[index].text);
          index++;
        }
        final val = buf.toString();
        if (isAnsibleVaultValue(val)) {
          model.secretsSkipped++;
        } else {
          onVar(key, val);
        }
        continue;
      }
      if (rawVal.isEmpty) {
        // Nested map or null value for an unrelated var: skip nested block,
        // still scanning for any vault values inside it.
        while (index < lines.length && lines[index].indent > line.indent) {
          final sub = lines[index];
          final subColon = _findYamlColon(sub.text);
          if (subColon > 0) {
            final subKey = _unquoteScalar(sub.text.substring(0, subColon).trim());
            final subVal = _stripYamlComment(sub.text.substring(subColon + 1)).trim();
            if (isAnsibleSecretKey(subKey) || isAnsibleVaultValue(subVal)) {
              model.secretsSkipped++;
              index++;
              skipBlock(sub.indent);
              continue;
            }
          }
          index++;
        }
        continue;
      }
      if (rawVal.startsWith('{')) {
        // Flow map as a var value (not an SSH host/port/user scalar): skip any nested secrets.
        final flow = _parseFlowMap(rawVal);
        if (flow != null) {
          for (final e in flow.entries) {
            if (isAnsibleSecretKey(e.key) || isAnsibleVaultValue(e.value)) {
              model.secretsSkipped++;
            }
          }
        }
        continue;
      }
      final unquoted = _unquoteScalar(rawVal);
      if (!_isYamlNull(rawVal)) {
        onVar(key, unquoted);
      }
    }
  }

  void parseHostsMap(int mapIndent, String groupName) {
    while (index < lines.length && lines[index].indent >= mapIndent) {
      final line = lines[index];
      if (line.indent > mapIndent) {
        index++;
        continue;
      }
      final colon = _findYamlColon(line.text);
      if (colon <= 0) {
        model.malformed.add(_MalformedEntry(line: line.lineNo, text: line.text));
        index++;
        continue;
      }
      final hostPattern = _unquoteScalar(line.text.substring(0, colon).trim());
      final rawVal = _stripYamlComment(line.text.substring(colon + 1)).trim();
      final hostLineNo = line.lineNo;
      final hostIndent = line.indent;
      index++;

      final hostVars = _VarBag();
      var hostBad = false;
      if (rawVal.startsWith('{')) {
        final flow = _parseFlowMap(rawVal);
        if (flow == null) {
          hostBad = true;
        } else {
          for (final e in flow.entries) {
            if (isAnsibleSecretKey(e.key) || isAnsibleVaultValue(e.value)) {
              model.secretsSkipped++;
            } else {
              hostVars.setVar(e.key, e.value);
            }
          }
        }
      } else if (rawVal.isEmpty && index < lines.length && lines[index].indent > hostIndent) {
        parseVarsMap(lines[index].indent, hostVars.setVar);
      } else if (rawVal.isNotEmpty && !_isYamlNull(rawVal)) {
        // Scalar value where a host mapping was expected.
        hostBad = true;
      }

      if (hostBad || hostPattern.isEmpty) {
        model.malformed.add(_MalformedEntry(line: hostLineNo, text: line.text));
        continue;
      }

      final split = _splitHostAndPort(hostPattern);
      final expanded = expandAnsibleRange(split.host);
      if (expanded.invalid) {
        model.malformed.add(_MalformedEntry(line: hostLineNo, text: hostPattern));
        continue;
      }
      if (expanded.capped) model.rangeCapped = true;
      for (final h in expanded.hosts) {
        if (model.hostOrder.length >= kCsvMaxHosts && !model.hosts.containsKey(h)) {
          model.cut = true;
          break;
        }
        final entry = model.hostEntry(h, hostLineNo);
        if (!entry.groups.contains(groupName)) entry.groups.add(groupName);
        if (split.port != null) entry.inlinePort = split.port;
        entry.vars.mergeLayer(hostVars);
      }
    }
  }

  void parseGroupBody(int bodyIndent, String groupName, int depth) {
    if (depth > _kMaxYamlDepth) {
      skipBlock(bodyIndent - 1);
      return;
    }
    while (index < lines.length && lines[index].indent >= bodyIndent) {
      final line = lines[index];
      if (line.indent > bodyIndent) {
        index++;
        continue;
      }
      final colon = _findYamlColon(line.text);
      if (colon <= 0) {
        model.malformed.add(_MalformedEntry(line: line.lineNo, text: line.text));
        index++;
        continue;
      }
      final key = _unquoteScalar(line.text.substring(0, colon).trim());
      final rawVal = _stripYamlComment(line.text.substring(colon + 1)).trim();
      final sectionIndent = line.indent;
      index++;

      if (key == 'hosts') {
        if (rawVal.startsWith('{')) {
          // Inline empty or flow hosts map like `hosts: {web-01: {ansible_host: 10.0.0.1}}`.
          final flow = _parseFlowMap(rawVal);
          if (flow != null) {
            for (final e in flow.entries) {
              final hVars = _VarBag();
              if (e.value.startsWith('{')) {
                final inner = _parseFlowMap(e.value);
                if (inner != null) {
                  for (final v in inner.entries) {
                    if (isAnsibleSecretKey(v.key) || isAnsibleVaultValue(v.value)) {
                      model.secretsSkipped++;
                    } else {
                      hVars.setVar(v.key, v.value);
                    }
                  }
                }
              }
              final split = _splitHostAndPort(e.key);
              final expanded = expandAnsibleRange(split.host);
              if (expanded.invalid) {
                model.malformed.add(_MalformedEntry(line: line.lineNo, text: e.key));
              } else {
                if (expanded.capped) model.rangeCapped = true;
                for (final h in expanded.hosts) {
                  if (model.hostOrder.length >= kCsvMaxHosts && !model.hosts.containsKey(h)) {
                    model.cut = true;
                    break;
                  }
                  final entry = model.hostEntry(h, line.lineNo);
                  if (!entry.groups.contains(groupName)) entry.groups.add(groupName);
                  if (split.port != null) entry.inlinePort = split.port;
                  entry.vars.mergeLayer(hVars);
                }
              }
            }
          }
        } else if (rawVal.isEmpty && index < lines.length && lines[index].indent > sectionIndent) {
          parseHostsMap(lines[index].indent, groupName);
        }
      } else if (key == 'vars') {
        if (rawVal.startsWith('{')) {
          final flow = _parseFlowMap(rawVal);
          if (flow != null) {
            for (final e in flow.entries) {
              if (isAnsibleSecretKey(e.key) || isAnsibleVaultValue(e.value)) {
                model.secretsSkipped++;
              } else {
                model.varsOf(groupName).setVar(e.key, e.value);
              }
            }
          }
        } else if (rawVal.isEmpty && index < lines.length && lines[index].indent > sectionIndent) {
          parseVarsMap(lines[index].indent, model.varsOf(groupName).setVar);
        }
      } else if (key == 'children') {
        if (rawVal.isEmpty && index < lines.length && lines[index].indent > sectionIndent) {
          final childIndent = lines[index].indent;
          while (index < lines.length && lines[index].indent >= childIndent) {
            final childLine = lines[index];
            if (childLine.indent > childIndent) {
              index++;
              continue;
            }
            final cColon = _findYamlColon(childLine.text);
            if (cColon <= 0) {
              model.malformed.add(_MalformedEntry(line: childLine.lineNo, text: childLine.text));
              index++;
              continue;
            }
            final childName = _unquoteScalar(childLine.text.substring(0, cColon).trim());
            final cVal = _stripYamlComment(childLine.text.substring(cColon + 1)).trim();
            index++;
            if (childName.isNotEmpty) {
              model.addChild(groupName, childName);
              if (cVal.isEmpty && index < lines.length && lines[index].indent > childLine.indent) {
                parseGroupBody(lines[index].indent, childName, depth + 1);
              }
            }
          }
        }
      } else {
        // Unknown key under a group: skip its nested block safely.
        skipBlock(sectionIndent);
      }
    }
  }

  // Top-level groups (`all:`, `webservers:`, etc.).
  while (index < lines.length) {
    final line = lines[index];
    final colon = _findYamlColon(line.text);
    if (colon <= 0) {
      model.malformed.add(_MalformedEntry(line: line.lineNo, text: line.text));
      index++;
      continue;
    }
    final groupName = _unquoteScalar(line.text.substring(0, colon).trim());
    final rawVal = _stripYamlComment(line.text.substring(colon + 1)).trim();
    final groupIndent = line.indent;
    index++;
    if (groupName.isEmpty) {
      model.malformed.add(_MalformedEntry(line: line.lineNo, text: line.text));
      skipBlock(groupIndent);
      continue;
    }
    if (rawVal.isEmpty && index < lines.length && lines[index].indent > groupIndent) {
      parseGroupBody(lines[index].indent, groupName, 1);
    } else if (rawVal.isNotEmpty && !_isYamlNull(rawVal) && rawVal != '{}') {
      model.malformed.add(_MalformedEntry(line: line.lineNo, text: line.text));
    }
  }

  return model;
}

int _leadingSpaces(String raw) {
  var count = 0;
  while (count < raw.length) {
    final c = raw.codeUnitAt(count);
    if (c == 0x20) {
      count++;
    } else if (c == 0x09) {
      count += 2;
    } else {
      break;
    }
  }
  return count;
}

/// Finds the mapping separator `:` (at end of line or followed by whitespace)
/// outside quotes and `[...]` brackets (so `web[01:10]:` and `[2001:db8::1]:`
/// find the trailing YAML colon rather than a colon inside brackets).
int _findYamlColon(String line) {
  var inSingle = false;
  var inDouble = false;
  var escaped = false;
  var bracketDepth = 0;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (c == '\\' && inDouble) {
      escaped = true;
      continue;
    }
    if (c == "'" && !inDouble) {
      inSingle = !inSingle;
      continue;
    }
    if (c == '"' && !inSingle) {
      inDouble = !inDouble;
      continue;
    }
    if (!inSingle && !inDouble) {
      if (c == '[') {
        bracketDepth++;
      } else if (c == ']' && bracketDepth > 0) {
        bracketDepth--;
      } else if (c == ':' && bracketDepth == 0) {
        if (i + 1 == line.length || line.codeUnitAt(i + 1) <= 0x20) {
          return i;
        }
      } else if (c == '#' && (i == 0 || line.codeUnitAt(i - 1) <= 0x20)) {
        return -1;
      }
    }
  }
  return -1;
}

String _stripYamlComment(String text) {
  var inSingle = false;
  var inDouble = false;
  var escaped = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (c == '\\' && inDouble) {
      escaped = true;
      continue;
    }
    if (c == "'" && !inDouble) {
      inSingle = !inSingle;
      continue;
    }
    if (c == '"' && !inSingle) {
      inDouble = !inDouble;
      continue;
    }
    if (!inSingle && !inDouble && c == '#' && (i == 0 || text.codeUnitAt(i - 1) <= 0x20)) {
      return text.substring(0, i);
    }
  }
  return text;
}

bool _isYamlBlockScalar(String val) {
  if (val.isEmpty) return false;
  final first = val[0];
  if (first != '|' && first != '>') return false;
  // Valid block scalar headers: `|`, `|-`, `|+`, `|2`, `>-`, etc.
  for (var i = 1; i < val.length; i++) {
    final c = val[i];
    if (c != '-' && c != '+' && (c.codeUnitAt(0) < 0x31 || c.codeUnitAt(0) > 0x39)) return false;
  }
  return true;
}

bool _isYamlNull(String raw) {
  final t = raw.trim().toLowerCase();
  return t == 'null' || t == '~';
}

String _unquoteScalar(String raw) {
  final s = raw.trim();
  if (s.length >= 2 && s.startsWith("'") && s.endsWith("'")) {
    return s.substring(1, s.length - 1).replaceAll("''", "'");
  }
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    final buf = StringBuffer();
    var escaped = false;
    for (var i = 1; i < s.length - 1; i++) {
      final c = s[i];
      if (escaped) {
        switch (c) {
          case 'n':
            buf.write('\n');
          case 't':
            buf.write('\t');
          case 'r':
            buf.write('\r');
          default:
            buf.write(c);
        }
        escaped = false;
      } else if (c == '\\') {
        escaped = true;
      } else {
        buf.write(c);
      }
    }
    return buf.toString();
  }
  return s;
}

/// Parses a single-line YAML flow mapping like
/// `{ansible_host: 10.50.0.10, ansible_port: 2222}`. Returns null if malformed.
Map<String, String>? _parseFlowMap(String raw) {
  final s = raw.trim();
  if (!s.startsWith('{') || !s.endsWith('}')) return null;
  final inner = s.substring(1, s.length - 1).trim();
  if (inner.isEmpty) return const {};

  final entries = <String>[];
  final buf = StringBuffer();
  var inSingle = false;
  var inDouble = false;
  var escaped = false;
  var depth = 0;

  for (var i = 0; i < inner.length; i++) {
    final c = inner[i];
    if (escaped) {
      buf.write(c);
      escaped = false;
      continue;
    }
    if (c == '\\' && inDouble) {
      escaped = true;
      buf.write(c);
      continue;
    }
    if (c == "'" && !inDouble) {
      inSingle = !inSingle;
      buf.write(c);
      continue;
    }
    if (c == '"' && !inSingle) {
      inDouble = !inDouble;
      buf.write(c);
      continue;
    }
    if (!inSingle && !inDouble) {
      if (c == '{' || c == '[') {
        depth++;
      } else if (c == '}' || c == ']') {
        depth--;
        if (depth < 0) return null;
      } else if (c == ',' && depth == 0) {
        entries.add(buf.toString().trim());
        buf.clear();
        continue;
      }
    }
    buf.write(c);
  }
  if (inSingle || inDouble || depth != 0) return null;
  final tail = buf.toString().trim();
  if (tail.isNotEmpty) entries.add(tail);

  final out = <String, String>{};
  for (final item in entries) {
    if (item.isEmpty) continue;
    final colon = _findYamlColon(item);
    if (colon <= 0) return null;
    final k = _unquoteScalar(item.substring(0, colon).trim());
    final vRaw = item.substring(colon + 1).trim();
    out[k] = _isYamlNull(vRaw) ? '' : _unquoteScalar(vRaw);
  }
  return out;
}
