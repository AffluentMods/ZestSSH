import 'package:xml/xml.dart';
import 'package:zestssh/features/serial/serial_config.dart';

/// Maximum input size accepted by [parseSecureCrtExport] (10 MiB).
const int kSecureCrtMaxInputBytes = 10 * 1024 * 1024;

/// Maximum folder nesting depth allowed when walking a SecureCRT XML tree (prevents DoS).
const int kSecureCrtMaxDepth = 64;

/// Regex detecting SecureCRT logon-action Expect prompts that ask for a password, PIN, or secret
/// (including truncated prompts like "assword:" and localized German/Spanish/French words).
final _kPasswordExpectPattern = RegExp(
  r'(?:ssword|passwort|kennwort|contrasen|contraseñ|mot\s+de\s+passe|passcode|passphrase|secret|enable\s*pass|\bpin\b|token|otp|mfa|2fa)',
  caseSensitive: false,
);

/// Regex matching benign non-secret username/login prompts that end in `:` so they are NOT
/// falsely emptied by the generic trailing-colon safety heuristic.
final _kBenignUsernamePromptPattern = RegExp(
  r'^(?:user(?:name|\s+name)?|login(?:\s+as)?|account)\s*:$',
  caseSensitive: false,
);

/// Regex matching unexpanded custom XML entities (e.g. `&xxe;`) that must be warned about.
final _kUnexpandedEntityPattern = RegExp(r'&(?!amp;|lt;|gt;|quot;|apos;|#\d+;|#x[0-9a-fA-F]+;)[A-Za-z_][A-Za-z0-9_.-]*;');

/// The SecureCRT session keys an import reads (any other non-empty key is listed in
/// `unmappedFields`, which the review says are left untouched). A password is never read and is
/// said so on its own. What the import brings in nowhere (port forwards, logon actions, emulation,
/// colors, font, the log file) is not here, so that the review does not pass over it.
const Set<String> _kMappedSessionKeys = {
  'Protocol Name',
  'Hostname',
  '[SSH2] Port',
  '[SSH1] Port',
  '[SFTP] Port',
  '[FTPS] Port',
  '[FTP/TLS] Port',
  '[Telnet] Port',
  '[FTP] Port',
  'Port',
  'Username',
  'Firewall Name',
  'Identity Filename V2',
  'Identity Filename',
  'Password V2',
  'Password',
  'Com Port',
  'Baud Rate',
  'Data Bits',
  'Parity',
  'Stop Bits',
  'RTS/CTS Flow Control',
  'XON/XOFF Flow Control',
};

/// A single SecureCRT Logon Action (Expect / Send pair) extracted during import (A1).
class SecureCrtLogonAction {
  const SecureCrtLogonAction({
    required this.expect,
    required this.send,
    required this.hideSend,
    required this.maskedSecret,
    this.canUnmaskInReview = false,
  });

  final String expect;

  /// Always empty when [maskedSecret] is true so passwords are NEVER imported in plaintext.
  final String send;
  final bool hideSend;

  /// True when the Expect prompt looked like a secret prompt, ended with `:`, or SecureCRT marked Hide=1.
  final bool maskedSecret;

  /// True when masked solely by the trailing-colon heuristic (not an explicit password keyword or Hide=1),
  /// allowing the user to explicitly review or unmask it before import.
  final bool canUnmaskInReview;
}

/// A SecureCRT SSH port forward entry (local, remote, or dynamic SOCKS5).
class SecureCrtPortForward {
  const SecureCrtPortForward({
    required this.kind,
    required this.name,
    required this.bindAddress,
    required this.bindPort,
    this.remoteHost,
    this.remotePort,
  });

  /// 'local', 'remote', or 'dynamic'
  final String kind;
  final String name;
  final String bindAddress;
  final int bindPort;
  final String? remoteHost;
  final int? remotePort;
}

/// A SecureCRT Button Bar entry (`SEND_STRING`, `RUN_SCRIPT`, `MENU_CLEAR_SCREEN`).
class SecureCrtButton {
  const SecureCrtButton({
    required this.barName,
    required this.label,
    required this.actionType,
    required this.argument,
    this.isVbScriptRef = false,
  });

  final String barName;
  final String label;

  /// 'send_string', 'run_script_ref', 'clear_screen', or 'unmapped'
  final String actionType;
  final String argument;

  /// True when a `RUN_SCRIPT` button points to a `.vbs` file (routed to A6 converter review).
  final bool isVbScriptRef;
}

/// A SecureCRT Keyword Highlighting set.
class SecureCrtKeywordSet {
  const SecureCrtKeywordSet({
    required this.name,
    required this.rules,
  });

  final String name;
  final List<SecureCrtKeywordRule> rules;
}

class SecureCrtKeywordRule {
  const SecureCrtKeywordRule({
    required this.pattern,
    required this.colorHex,
    this.isRegex = false,
    this.matchCase = false,
    this.bold = false,
  });

  final String pattern;
  final String colorHex;
  final bool isRegex;
  final bool matchCase;
  final bool bold;
}

/// A full SecureCRT session parsed by [parseSecureCrtExport] (A1).
class SecureCrtImportedSession {
  const SecureCrtImportedSession({
    required this.name,
    required this.protocol,
    required this.host,
    this.port,
    this.username,
    this.group,
    this.serialConfig,
    this.isPlainFtp = false,
    this.logonActions = const [],
    this.portForwards = const [],
    this.jumpHostName,
    this.proxySpec,
    this.identityKeyReference,
    this.emulation,
    this.colorScheme,
    this.fontSize,
    this.logFilenameReference,
    this.hasEncryptedPassword = false,
    this.unmappedFields = const [],
  });

  final String name;

  /// 'ssh', 'telnet', 'sftp', 'ftps', 'ftp_plain_review', or 'serial'
  final String protocol;
  final String host;
  final int? port;
  final String? username;
  final String? group;
  final SerialPortConfig? serialConfig;

  /// True when SecureCRT declared plain FTP. Never silently upgraded to FTPS; requires explicit user opt-in.
  final bool isPlainFtp;

  final List<SecureCrtLogonAction> logonActions;
  final List<SecureCrtPortForward> portForwards;
  final String? jumpHostName;
  final String? proxySpec;

  /// Consent-only reference path to a private key file on disk (never read or copied during import).
  final String? identityKeyReference;
  final String? emulation;
  final String? colorScheme;
  final int? fontSize;
  final String? logFilenameReference;
  final bool hasEncryptedPassword;
  final List<String> unmappedFields;
}

/// Complete parsed plan for the SecureCRT import review screen (A1).
class SecureCrtImportPlan {
  const SecureCrtImportPlan({
    required this.sessions,
    this.buttons = const [],
    this.keywordSets = const [],
    this.warnings = const [],
    this.skippedEncryptedPasswords = 0,
    this.hadEntities = false,
    this.skippedDeepFolders = 0,
  });

  final List<SecureCrtImportedSession> sessions;
  final List<SecureCrtButton> buttons;
  final List<SecureCrtKeywordSet> keywordSets;
  /// For the log and for tests; the review says these in the person's language, from the counts below.
  final List<String> warnings;
  final int skippedEncryptedPasswords;

  /// The XML had references of its own, which are never followed.
  final bool hadEntities;
  final int skippedDeepFolders;

  int get plainFtpCount => sessions.where((s) => s.isPlainFtp).length;
  int get serialCount => sessions.where((s) => s.protocol == 'serial').length;
  int get maskedLogonActionCount =>
      sessions.fold<int>(0, (sum, s) => sum + s.logonActions.where((a) => a.maskedSecret).length);
  int get vbScriptButtonCount => buttons.where((b) => b.isVbScriptRef).length;
}

/// Parses a full SecureCRT XML export (`Tools > Export Settings`) or single `.ini` session file,
/// plus optional `Button Bar.ini` and `Keywords/*.ini` texts, enforcing all A0/A1 security rules:
/// - Plain FTP is flagged (`isPlainFtp: true`, `protocol: 'ftp_plain_review'`) and NEVER silently upgraded.
/// - Encrypted `Password V2` blobs are NEVER read or decrypted (counted in `skippedEncryptedPasswords`).
/// - Password Expect/Send logon actions are detected, masked, and cleared of plaintext Send.
/// - `Identity Filename` and `RUN_SCRIPT` entries are stored strictly as references (never auto-read/run).
SecureCrtImportPlan parseSecureCrtExport(
  String text, {
  String? buttonBarIni,
  Map<String, String> keywordInis = const {},
}) {
  if (text.length > kSecureCrtMaxInputBytes) {
    return const SecureCrtImportPlan(
      sessions: [],
      warnings: ['SecureCRT export exceeds the 10 MB safety limit and was not parsed.'],
    );
  }
  final sessions = <SecureCrtImportedSession>[];
  final buttons = <SecureCrtButton>[];
  final keywordSets = <SecureCrtKeywordSet>[];
  final warnings = <String>[];
  var skippedPasswords = 0;
  var skippedDeepFolders = 0;
  final hadEntities = _kUnexpandedEntityPattern.hasMatch(text);

  if (hadEntities) {
    warnings.add('Unexpanded XML entity reference(s) detected and left as literal text for safety (XXE disabled).');
  }

  if (text.contains('<VanDyke')) {
    // Reject deeply nested XML before parsing so xml package cannot hit StackOverflowError.
    if (_exceedsXmlDepth(text, kSecureCrtMaxDepth)) {
      return const SecureCrtImportPlan(
        sessions: [],
        warnings: ['SecureCRT XML nesting exceeds the safe depth limit (64) and was rejected.'],
      );
    }
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(text);
    } on Object {
      return const SecureCrtImportPlan(
        sessions: [],
        warnings: ['Could not parse SecureCRT XML file.'],
      );
    }

    // 1. Parse Firewalls map (`name -> {type, host, port, user}`) for jump/proxy mapping.
    final firewalls = <String, Map<String, String>>{};
    final fwRoot = doc.findAllElements('key').where((k) => k.getAttribute('name') == 'Firewalls').firstOrNull;
    if (fwRoot != null) {
      for (final fwKey in fwRoot.childElements.where((e) => e.name.local == 'key')) {
        final fwName = fwKey.getAttribute('name') ?? '';
        if (fwName.isEmpty) continue;
        final vals = <String, String>{};
        for (final c in fwKey.childElements) {
          final k = c.getAttribute('name');
          if (k != null) vals[k] = c.innerText.trim();
        }
        firewalls[fwName] = vals;
      }
    }

    // 2. Parse Sessions tree iteratively (no call-stack recursion, exact document order).
    final sessionsRoot = doc.findAllElements('key').where((k) => k.getAttribute('name') == 'Sessions').firstOrNull;
    if (sessionsRoot != null) {
      final stack = <(XmlElement, List<String>, bool)>[(sessionsRoot, const <String>[], true)];
      while (stack.isNotEmpty) {
        final (node, path, isRoot) = stack.removeLast();
        if (path.length > kSecureCrtMaxDepth) {
          skippedDeepFolders++;
          warnings.add('Skipped session folder deeper than $kSecureCrtMaxDepth levels.');
          continue;
        }
        if (!isRoot) {
          final name = node.getAttribute('name') ?? '';
          final vals = _xmlKeyValues(node);
          final lists = _xmlKeyArrays(node);
          final isLeafSession = vals.containsKey('Hostname') ||
              vals.containsKey('Com Port') ||
              (vals['Protocol Name']?.toUpperCase() == 'SERIAL');
          if (isLeafSession) {
            if (name.toLowerCase() == 'default') continue;
            final parsed = _buildSession(
              name: name,
              group: path.isEmpty ? null : path.join(' / '),
              vals: vals,
              lists: lists,
              firewalls: firewalls,
              hexDwords: false,
            );
            if (parsed != null) {
              if (parsed.hasEncryptedPassword) skippedPasswords++;
              sessions.add(parsed);
            }
            continue;
          }
          final childPath = [...path, name];
          final children = node.childElements.where((e) => e.name.local == 'key').toList();
          for (var i = children.length - 1; i >= 0; i--) {
            stack.add((children[i], childPath, false));
          }
          continue;
        }
        final children = node.childElements.where((e) => e.name.local == 'key').toList();
        for (var i = children.length - 1; i >= 0; i--) {
          stack.add((children[i], path, false));
        }
      }
    }

    // 3. Parse Button Bar V4 in XML (if present).
    final bbKey = doc.findAllElements('key').where((k) => k.getAttribute('name') == 'Button Bar V4').firstOrNull;
    if (bbKey != null) {
      final arrays = _xmlKeyArrays(bbKey);
      for (final entry in arrays.entries) {
        buttons.addAll(_parseButtonLines(entry.key, entry.value));
      }
    }

    // 4. Parse Keyword Highlight Sets in XML (if present).
    final kwRoot = doc.findAllElements('key').where((k) => k.getAttribute('name') == 'Keywords').firstOrNull;
    if (kwRoot != null) {
      for (final setKey in kwRoot.childElements.where((e) => e.name.local == 'key')) {
        final setName = setKey.getAttribute('name') ?? '';
        if (setName.isEmpty) continue;
        final arrays = _xmlKeyArrays(setKey);
        final list = arrays['Match List V2'] ?? arrays['Match List'] ?? const [];
        final rules = _parseKeywordRules(list);
        if (rules.isNotEmpty) keywordSets.add(SecureCrtKeywordSet(name: setName, rules: rules));
      }
    }
  } else {
    // Single SecureCRT .ini session file
    final (vals, lists) = _parseIniKeyValues(text);
    final parsed = _buildSession(
      name: vals['Hostname']?.isNotEmpty == true ? vals['Hostname']! : (vals['Com Port'] ?? 'Imported Session'),
      group: null,
      vals: vals,
      lists: lists,
      firewalls: const {},
      hexDwords: true,
    );
    if (parsed != null) {
      if (parsed.hasEncryptedPassword) skippedPasswords++;
      sessions.add(parsed);
    }
  }

  if (buttonBarIni != null && buttonBarIni.trim().isNotEmpty) {
    final (_, lists) = _parseIniKeyValues(buttonBarIni);
    for (final entry in lists.entries) {
      buttons.addAll(_parseButtonLines(entry.key, entry.value));
    }
  }

  for (final entry in keywordInis.entries) {
    final (_, lists) = _parseIniKeyValues(entry.value);
    final list = lists['Match List V2'] ?? lists['Match List'] ?? const [];
    final rules = _parseKeywordRules(list);
    if (rules.isNotEmpty) {
      keywordSets.add(SecureCrtKeywordSet(name: entry.key, rules: rules));
    }
  }

  if (skippedPasswords > 0) {
    warnings.add('Skipped $skippedPasswords encrypted SecureCRT password(s); passwords stay in SecureCRT.');
  }
  final plainFtp = sessions.where((s) => s.isPlainFtp).length;
  if (plainFtp > 0) {
    warnings.add('$plainFtp plain FTP session(s) detected: plain FTP is not silently upgraded to FTPS. Review and opt in explicitly if needed.');
  }

  return SecureCrtImportPlan(
    sessions: sessions,
    buttons: buttons,
    keywordSets: keywordSets,
    warnings: warnings,
    skippedEncryptedPasswords: skippedPasswords,
    hadEntities: hadEntities,
    skippedDeepFolders: skippedDeepFolders,
  );
}

SecureCrtImportedSession? _buildSession({
  required String name,
  required String? group,
  required Map<String, String> vals,
  required Map<String, List<String>> lists,
  required Map<String, Map<String, String>> firewalls,
  required bool hexDwords,
}) {
  final rawProto = (vals['Protocol Name'] ?? 'SSH2').trim().toUpperCase();
  final hasPw = (vals['Password V2'] ?? '').isNotEmpty || (vals['Password'] ?? '').isNotEmpty;

  int? parseIntVal(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    return hexDwords ? int.tryParse(raw, radix: 16) : int.tryParse(raw);
  }

  // Serial session (A10)
  if (rawProto == 'SERIAL') {
    final comPort = (vals['Com Port'] ?? '').trim();
    if (comPort.isEmpty) return null;
    final baud = parseIntVal(vals['Baud Rate']) ?? 9600;
    final dataBits = parseIntVal(vals['Data Bits']) ?? 8;
    final parityCode = parseIntVal(vals['Parity']) ?? 0;
    final stopCode = parseIntVal(vals['Stop Bits']) ?? 0;
    final rtsCts = (parseIntVal(vals['RTS/CTS Flow Control']) ?? 0) != 0;
    final xonXoff = (parseIntVal(vals['XON/XOFF Flow Control']) ?? 0) != 0;
    final serialCfg = SerialPortConfig(
      portName: comPort,
      baudRate: baud,
      dataBits: dataBits.clamp(5, 8),
      parity: SerialParity.fromString('$parityCode'),
      stopBits: stopCode == 2
          ? SerialStopBits.two
          : (stopCode == 1 ? SerialStopBits.onePointFive : SerialStopBits.one),
      flowControl: rtsCts
          ? SerialFlowControl.rtsCts
          : (xonXoff ? SerialFlowControl.xonXoff : SerialFlowControl.none),
    );
    return SecureCrtImportedSession(
      name: name,
      protocol: 'serial',
      host: comPort,
      group: group,
      serialConfig: serialCfg,
      emulation: vals['Emulation'],
      colorScheme: vals['Color Scheme'],
      logFilenameReference: _nonEmpty(vals['Log Filename V2']),
      hasEncryptedPassword: hasPw,
    );
  }

  final host = (vals['Hostname'] ?? '').trim();
  if (host.isEmpty) return null;

  var isPlainFtp = false;
  final String protocol;
  if (rawProto.startsWith('SSH')) {
    protocol = 'ssh';
  } else if (rawProto == 'TELNET') {
    protocol = 'telnet';
  } else if (rawProto == 'SFTP') {
    protocol = 'sftp';
  } else if (rawProto == 'FTPS' || rawProto == 'FTP/TLS IMPLICIT' || rawProto == 'FTPS IMPLICIT') {
    protocol = 'ftpsImplicit';
  } else if (rawProto == 'FTP/TLS' || rawProto == 'FTPES' || rawProto == 'FTP OVER TLS') {
    protocol = 'ftps';
  } else if (rawProto == 'FTP') {
    protocol = 'ftp_plain_review';
    isPlainFtp = true;
  } else {
    return null;
  }

  final portKeyOrder = switch (protocol) {
    'telnet' => const ['Port'],
    'sftp' => const ['[SFTP] Port', '[SSH2] Port', 'Port'],
    'ftps' || 'ftpsImplicit' || 'ftp_plain_review' => const ['[FTPS] Port', '[FTP/TLS] Port', '[FTP] Port'],
    _ => const ['[SSH2] Port', '[SSH1] Port', 'Port'],
  };
  int? port;
  for (final k in portKeyOrder) {
    final v = parseIntVal(vals[k]);
    if (v != null && v > 0) {
      port = v;
      break;
    }
  }
  final effectiveProtocol = (protocol == 'ftps' && port == 990)
      ? 'ftpsImplicit'
      : (protocol == 'ftpsImplicit' && port == 21 ? 'ftps' : protocol);

  // Logon Actions (`Login Script V3` lines: `E:expect`, `S:send`, `H:hidden_send` or `expect,send,hide`)
  final logonActions = _parseLogonActions(lists['Login Script V3'] ?? lists['Login Script'] ?? const []);

  // Port Forwards (`Port Forward Table V2`, `Reverse Forward Table V2`)
  final forwards = <SecureCrtPortForward>[
    ..._parsePortForwards(lists['Port Forward Table V2'] ?? const [], isReverse: false),
    ..._parsePortForwards(lists['Reverse Forward Table V2'] ?? const [], isReverse: true),
  ];

  // Firewall / Jump / Proxy mapping
  String? jumpHostName;
  String? proxySpec;
  final fwName = _nonEmpty(vals['Firewall Name']);
  if (fwName != null && fwName.toLowerCase() != 'none') {
    final fw = firewalls[fwName];
    if (fw != null) {
      final fwType = (fw['Type'] ?? '').toLowerCase();
      final fwHost = (fw['Hostname'] ?? '').trim();
      final fwPort = fw['Port'] ?? '';
      if (fwType.contains('ssh') || fwType.contains('session')) {
        jumpHostName = fwHost.isNotEmpty ? fwHost : fwName;
      } else if (fwType.contains('socks')) {
        // "SOCKS version 4", "4A" and "5": another version is another
        // protocol, and the host is said not to go through it.
        final version = RegExp(r'[45]').firstMatch(fwType)?.group(0) ?? '5';
        proxySpec = 'socks$version://$fwHost${fwPort.isNotEmpty ? ':$fwPort' : ':1080'}';
      } else if (fwType.contains('http')) {
        proxySpec = 'http://$fwHost${fwPort.isNotEmpty ? ':$fwPort' : ':8080'}';
      }
    } else {
      jumpHostName = fwName;
    }
  }

  final fontRaw = vals['Normal Font V2'];
  int? fontSize;
  if (fontRaw != null) {
    final m = RegExp(r',(-?\d+),').firstMatch(fontRaw);
    if (m != null) fontSize = int.tryParse(m.group(1)!)?.abs();
  }

  final rawIdentity = _nonEmpty(vals['Identity Filename V2'] ?? vals['Identity Filename']);
  final cleanedIdentity = rawIdentity == null ? null : rawIdentity.replaceFirst(RegExp(r'::[A-Za-z0-9_-]+$'), '');
  final unmapped = <String>[
    for (final entry in vals.entries)
      if (!_kMappedSessionKeys.contains(entry.key) && entry.value.trim().isNotEmpty) entry.key,
    for (final key in lists.keys)
      if (!_kMappedSessionKeys.contains(key)) key,
  ]..sort();

  return SecureCrtImportedSession(
    name: name,
    protocol: effectiveProtocol,
    host: host,
    port: port,
    username: _nonEmpty(vals['Username']),
    group: group,
    isPlainFtp: isPlainFtp,
    logonActions: logonActions,
    portForwards: forwards,
    jumpHostName: jumpHostName,
    proxySpec: proxySpec,
    identityKeyReference: cleanedIdentity,
    emulation: _nonEmpty(vals['Emulation']),
    colorScheme: _nonEmpty(vals['Color Scheme']),
    fontSize: fontSize,
    logFilenameReference: _nonEmpty(vals['Log Filename V2']),
    hasEncryptedPassword: hasPw,
    unmappedFields: unmapped,
  );
}

bool _exceedsXmlDepth(String text, int maxDepth) {
  var depth = 0;
  var i = 0;
  while (i < text.length) {
    final lt = text.indexOf('<', i);
    if (lt < 0) break;
    final gt = text.indexOf('>', lt + 1);
    if (gt < 0) break;
    final inner = text.substring(lt + 1, gt).trim();
    if (inner.startsWith('/') ) {
      if (depth > 0) depth--;
    } else if (!inner.startsWith('?') && !inner.startsWith('!') && !inner.endsWith('/')) {
      depth++;
      if (depth > maxDepth) return true;
    }
    i = gt + 1;
  }
  return false;
}

List<SecureCrtLogonAction> _parseLogonActions(List<String> lines) {
  final out = <SecureCrtLogonAction>[];
  String? pendingExpect;
  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    // SecureCRT Login Script V3 lines often look like `E:login:` followed by `S:admin` or `H:secret`
    // or pipe/tab-delimited `expect|send|hide`.
    if (line.startsWith('E:')) {
      pendingExpect = line.substring(2);
      continue;
    }
    if (line.startsWith('S:') || line.startsWith('H:')) {
      final isHidden = line.startsWith('H:');
      final expect = pendingExpect ?? '';
      pendingExpect = null;
      final sendVal = line.substring(2);
      final keywordSecret = isHidden || _kPasswordExpectPattern.hasMatch(expect);
      final trimmedExpect = expect.trim();
      final colonPrompt = trimmedExpect.endsWith(':') && !_kBenignUsernamePromptPattern.hasMatch(trimmedExpect);
      final mask = keywordSecret || colonPrompt;
      out.add(SecureCrtLogonAction(
        expect: expect,
        send: mask ? '' : sendVal,
        hideSend: isHidden,
        maskedSecret: mask,
        canUnmaskInReview: !keywordSecret && colonPrompt,
      ));
      continue;
    }
    if (line.contains('|')) {
      final parts = line.split('|');
      final expect = parts[0];
      final sendVal = parts.length > 1 ? parts[1] : '';
      final isHidden = parts.length > 2 && (parts[2] == '1' || parts[2].toLowerCase() == 'true');
      final keywordSecret = isHidden || _kPasswordExpectPattern.hasMatch(expect);
      final trimmedExpect = expect.trim();
      final colonPrompt = trimmedExpect.endsWith(':') && !_kBenignUsernamePromptPattern.hasMatch(trimmedExpect);
      final mask = keywordSecret || colonPrompt;
      out.add(SecureCrtLogonAction(
        expect: expect,
        send: mask ? '' : sendVal,
        hideSend: isHidden,
        maskedSecret: mask,
        canUnmaskInReview: !keywordSecret && colonPrompt,
      ));
    }
  }
  return out;
}

List<SecureCrtPortForward> _parsePortForwards(List<String> lines, {required bool isReverse}) {
  final out = <SecureCrtPortForward>[];
  for (final raw in lines) {
    // Format: `name,bindAddr,bindPort,flags,destHost,destPort` (flags bit indicates dynamic SOCKS)
    final parts = raw.split(',');
    if (parts.length < 3) continue;
    final name = parts[0].trim();
    final bindAddr = parts[1].trim().isEmpty ? '127.0.0.1' : parts[1].trim();
    final bindPort = int.tryParse(parts[2].trim());
    if (bindPort == null || bindPort <= 0) continue;
    final destHost = parts.length >= 5 ? parts[4].trim() : '';
    final destPort = parts.length >= 6 ? int.tryParse(parts[5].trim()) : null;
    final isDynamic = !isReverse && (destHost.isEmpty || destPort == null || destPort == 0);
    out.add(SecureCrtPortForward(
      kind: isReverse ? 'remote' : (isDynamic ? 'dynamic' : 'local'),
      name: name,
      bindAddress: bindAddr,
      bindPort: bindPort,
      remoteHost: isDynamic ? null : destHost,
      remotePort: isDynamic ? null : destPort,
    ));
  }
  return out;
}

List<SecureCrtButton> _parseButtonLines(String barName, List<String> lines) {
  final out = <SecureCrtButton>[];
  for (final raw in lines) {
    // SecureCRT button entry format: `ACTION=arg,label,...` e.g. `SEND_STRING=show ver\r,Show Ver`
    final eq = raw.indexOf('=');
    if (eq <= 0) continue;
    final action = raw.substring(0, eq).trim().toUpperCase();
    final rest = raw.substring(eq + 1);
    final comma = rest.indexOf(',');
    final arg = (comma < 0 ? rest : rest.substring(0, comma)).trim();
    final label = (comma < 0 ? arg : rest.substring(comma + 1).split(',').first).trim();
    if (action == 'SEND_STRING') {
      out.add(SecureCrtButton(barName: barName, label: label.isEmpty ? 'Send' : label, actionType: 'send_string', argument: arg));
    } else if (action == 'RUN_SCRIPT') {
      out.add(SecureCrtButton(
        barName: barName,
        label: label.isEmpty ? 'Script' : label,
        actionType: 'run_script_ref',
        argument: arg,
        isVbScriptRef: arg.toLowerCase().endsWith('.vbs'),
      ));
    } else if (action == 'MENU_CLEAR_SCREEN' || action == 'MENU_CLEAR_SCREEN_AND_SCROLLBACK') {
      out.add(SecureCrtButton(barName: barName, label: label.isEmpty ? 'Clear' : label, actionType: 'clear_screen', argument: ''));
    } else {
      out.add(SecureCrtButton(barName: barName, label: label.isEmpty ? action : label, actionType: 'unmapped', argument: arg));
    }
  }
  return out;
}

List<SecureCrtKeywordRule> _parseKeywordRules(List<String> lines) {
  final out = <SecureCrtKeywordRule>[];
  for (final raw in lines) {
    // Format: `"pattern",colorHex,flags` (flags bitmask: 1=bold, 2=regex, 4=caseSensitive)
    final m = RegExp(r'^"?([^",]+)"?,([0-9a-fA-F]{6,8})(?:,(\d+))?').firstMatch(raw.trim());
    if (m == null) continue;
    final flags = int.tryParse(m.group(3) ?? '0') ?? 0;
    out.add(SecureCrtKeywordRule(
      pattern: m.group(1)!,
      colorHex: '#${m.group(2)!.substring(0, 6).toUpperCase()}',
      bold: (flags & 1) != 0,
      isRegex: (flags & 2) != 0,
      matchCase: (flags & 4) != 0,
    ));
  }
  return out;
}

Map<String, String> _xmlKeyValues(XmlElement key) {
  final out = <String, String>{};
  for (final c in key.childElements) {
    if (c.name.local == 'string' || c.name.local == 'dword') {
      final name = c.getAttribute('name');
      if (name != null) out[name] = c.innerText.trim();
    }
  }
  return out;
}

Map<String, List<String>> _xmlKeyArrays(XmlElement key) {
  final out = <String, List<String>>{};
  for (final c in key.childElements) {
    if (c.name.local == 'array') {
      final name = c.getAttribute('name');
      if (name == null) continue;
      out[name] = [
        for (final item in c.childElements) item.innerText,
      ];
    }
  }
  return out;
}

(Map<String, String>, Map<String, List<String>>) _parseIniKeyValues(String text) {
  final vals = <String, String>{};
  final lists = <String, List<String>>{};
  String? currentList;
  final lines = text.split(RegExp(r'\r\n|\r|\n'));
  for (final raw in lines) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    if (currentList != null && (raw.startsWith(' ') || raw.startsWith('\t'))) {
      lists[currentList]!.add(trimmed);
      continue;
    }
    currentList = null;
    final sMatch = RegExp(r'^S:"([^"]+)"=(.*)$').firstMatch(trimmed);
    if (sMatch != null) {
      vals[sMatch.group(1)!] = sMatch.group(2)!.trim();
      continue;
    }
    final dMatch = RegExp(r'^D:"([^"]+)"=([0-9a-fA-F]+)$').firstMatch(trimmed);
    if (dMatch != null) {
      vals[dMatch.group(1)!] = dMatch.group(2)!.trim();
      continue;
    }
    final zMatch = RegExp(r'^Z:"([^"]+)"=').firstMatch(trimmed);
    if (zMatch != null) {
      currentList = zMatch.group(1)!;
      lists[currentList] = <String>[];
    }
  }
  return (vals, lists);
}

String? _nonEmpty(String? v) => (v == null || v.trim().isEmpty) ? null : v.trim();
