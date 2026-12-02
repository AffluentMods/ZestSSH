import 'dart:convert';

import 'package:path/path.dart' as p;

/// Whether a host or a group writes a session log: as its group or the
/// app-wide setting says ([inherit]), always ([on]) or never ([off]).
enum HostLogMode { inherit, on, off }

/// What a session log holds: the text as the screen showed it ([plain], as
/// the app-wide log always has), or the bytes as they came from the host,
/// escape codes and all ([asReceived], a raw log), which a terminal can play
/// back.
enum HostLogFormat { plain, asReceived }

/// A host's or a group's own session log (5.0): whether it logs, the name of
/// its files, plain or raw, a new file each day, a timestamp on each line,
/// and a text written as the session connects and as it ends. A host's beats
/// its group's, which beats the app-wide setting ([resolveSessionLog]).
///
/// Kept as JSON in a column of the host's or the group's row, synced in the
/// Tree with it. The folder the files go in is not part of it: a folder is a
/// path on one device, which means nothing on another, so each device keeps
/// its own ([SessionLogFolders]) and uses the app-wide folder where it chose
/// none.
class HostLogSetting {
  const HostLogSetting({
    this.mode = HostLogMode.inherit,
    this.template = defaultTemplate,
    this.format = HostLogFormat.plain,
    this.daily = false,
    this.timestamps = false,
    this.onConnect = '',
    this.onDisconnect = '',
  });

  /// As its group or the app-wide setting says.
  static const inherit = HostLogSetting();

  /// The name the app-wide log has always given its files.
  static const defaultTemplate = '{label}_{date}_{time}';

  static const int maxTemplate = 200;
  static const int maxText = 2000;

  /// The placeholders a file name takes.
  static const namePlaceholders = ['host', 'label', 'user', 'date', 'time', 'session'];

  /// And those a text written on connect or disconnect takes.
  static const textPlaceholders = [...namePlaceholders, 'timestamp'];

  final HostLogMode mode;
  final String template;
  final HostLogFormat format;
  final bool daily;
  final bool timestamps;
  final String onConnect;
  final String onDisconnect;

  /// A raw log: the bytes as they came.
  bool get asReceived => format == HostLogFormat.asReceived;

  HostLogSetting copyWith({
    HostLogMode? mode,
    String? template,
    HostLogFormat? format,
    bool? daily,
    bool? timestamps,
    String? onConnect,
    String? onDisconnect,
  }) =>
      HostLogSetting(
        mode: mode ?? this.mode,
        template: template ?? this.template,
        format: format ?? this.format,
        daily: daily ?? this.daily,
        timestamps: timestamps ?? this.timestamps,
        onConnect: onConnect ?? this.onConnect,
        onDisconnect: onDisconnect ?? this.onDisconnect,
      );

  /// The JSON kept with the host or group: what differs from the defaults.
  String encode() => jsonEncode({
        'v': 1,
        'mode': mode.name,
        if (template.trim() != defaultTemplate) 'name': template.trim(),
        if (asReceived) 'format': 'raw',
        if (daily) 'daily': true,
        if (timestamps) 'stamps': true,
        if (onConnect.isNotEmpty) 'connect': onConnect,
        if (onDisconnect.isNotEmpty) 'disconnect': onDisconnect,
      });

  /// What [json] says, or null where it reads as nothing this version knows
  /// (empty, damaged, a mode or format it does not know, a value out of
  /// bounds).
  static HostLogSetting? decode(String? json) {
    if (json == null || json.isEmpty || json.length > 16 * 1024) return null;
    try {
      final v = jsonDecode(json);
      if (v is! Map) return null;
      final mode = HostLogMode.values.where((m) => m.name == v['mode']).firstOrNull;
      if (mode == null) return null;
      final name = v['name'] ?? defaultTemplate;
      if (name is! String || templateProblem(name) != null) return null;
      final format = v['format'] ?? 'plain';
      final f = switch (format) {
        'plain' => HostLogFormat.plain,
        'raw' => HostLogFormat.asReceived,
        _ => null,
      };
      if (f == null) return null;
      final connect = v['connect'] ?? '';
      final disconnect = v['disconnect'] ?? '';
      if (connect is! String || disconnect is! String) return null;
      if (connect.length > maxText || disconnect.length > maxText) return null;
      return HostLogSetting(
        mode: mode,
        template: name.trim(),
        format: f,
        daily: v['daily'] == true,
        timestamps: v['stamps'] == true,
        onConnect: cleanText(connect),
        onDisconnect: cleanText(disconnect),
      );
    } on FormatException {
      return null;
    }
  }

  /// A value from a synced blob, a restore or an import, as it may be kept:
  /// the JSON of what [decode] reads from it, or null.
  static String? sanitize(Object? value) => value is String ? decode(value)?.encode() : null;

  /// What a host or group keeps after its form is saved with [chosen] where
  /// it had [before] (its column as it was): nothing while nothing was ever
  /// set and nothing is chosen, so a host that never had one travels exactly
  /// as it did; [inherit] once one it had is taken away, so that its other
  /// devices take it away too (a value missing from what syncs changes
  /// nothing).
  static String? toKeep(HostLogSetting chosen, String? before) {
    if (chosen != inherit) return chosen.encode();
    if (before == null) return null;
    return inherit.encode();
  }

  /// What is wrong with [template] as a file name, or null: empty, too long,
  /// a control character, or a placeholder this version does not know.
  static String? templateProblem(String template) {
    final t = template.trim();
    if (t.isEmpty) return 'empty';
    if (t.length > maxTemplate) return 'long';
    if (t.codeUnits.any((c) => c < 0x20 || c == 0x7f)) return 'control';
    for (final m in _placeholder.allMatches(t)) {
      if (!namePlaceholders.contains(m.group(1))) return 'unknown';
    }
    return null;
  }

  /// [text] as a connect or disconnect text keeps it: line ends as `\n`,
  /// tabs kept, every other control character taken out.
  static String cleanText(String text) =>
      text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f]'), '');

  @override
  bool operator ==(Object other) =>
      other is HostLogSetting &&
      other.mode == mode &&
      other.template == template &&
      other.format == format &&
      other.daily == daily &&
      other.timestamps == timestamps &&
      other.onConnect == onConnect &&
      other.onDisconnect == onDisconnect;

  @override
  int get hashCode => Object.hash(mode, template, format, daily, timestamps, onConnect, onDisconnect);
}

final _placeholder = RegExp(r'\{(\w+)\}');

/// Where a session's log setting came from.
enum SessionLogSource { host, group, app }

/// The log setting a session uses, and where it came from (so that its
/// folder is the one this device chose for that host or group).
class EffectiveSessionLog {
  const EffectiveSessionLog(this.setting, this.source, {this.scopeId});

  final HostLogSetting setting;
  final SessionLogSource source;

  /// `host:<id>` or `group:<id>` where the setting is a host's or a group's.
  final String? scopeId;

  bool get on => setting.mode == HostLogMode.on;
}

/// A host's own setting beats its group's, which beats the app-wide one
/// ([appWideOn], [appWideTimestamps]). A setting that says inherit, or that
/// this version cannot read, passes to the next.
EffectiveSessionLog resolveSessionLog({
  String? hostId,
  String? hostSetting,
  String? groupId,
  String? groupSetting,
  required bool appWideOn,
  required bool appWideTimestamps,
}) {
  final host = HostLogSetting.decode(hostSetting);
  if (hostId != null && host != null && host.mode != HostLogMode.inherit) {
    return EffectiveSessionLog(host, SessionLogSource.host, scopeId: SessionLogFolders.hostScope(hostId));
  }
  final group = HostLogSetting.decode(groupSetting);
  if (groupId != null && group != null && group.mode != HostLogMode.inherit) {
    return EffectiveSessionLog(group, SessionLogSource.group, scopeId: SessionLogFolders.groupScope(groupId));
  }
  return EffectiveSessionLog(
    HostLogSetting(mode: appWideOn ? HostLogMode.on : HostLogMode.off, timestamps: appWideTimestamps),
    SessionLogSource.app,
  );
}

/// The folders this device chose for hosts' and groups' logs, by
/// [hostScope] or [groupScope]: kept on the device, never synced.
abstract final class SessionLogFolders {
  static String hostScope(String hostId) => 'host:$hostId';
  static String groupScope(String groupId) => 'group:$groupId';

  /// The map as the preference holds it, or empty.
  static Map<String, String> decode(String? json) {
    if (json == null || json.isEmpty) return const {};
    try {
      final v = jsonDecode(json);
      if (v is! Map) return const {};
      return {
        for (final e in v.entries)
          if (e.key is String && e.value is String && (e.value as String).isNotEmpty) e.key as String: e.value as String,
      };
    } on FormatException {
      return const {};
    }
  }

  static String encode(Map<String, String> folders) => jsonEncode(folders);
}

/// What a session's log names its files and texts by: the host's address,
/// its label, the account, and the session's own name. Every one of them can
/// come from somewhere else (a synced host, an import, a team), so none is
/// trusted in a file name ([LogFileName]).
class LogNameValues {
  const LogNameValues({this.host = '', this.label = '', this.user = '', this.session = ''});

  final String host;
  final String label;
  final String user;
  final String session;
}

/// File names from a template, and the texts written on connect and
/// disconnect.
abstract final class LogFileName {
  /// Longest a placeholder's value may make it into a name, and the name
  /// before its extension.
  static const int maxValue = 60;
  static const int maxName = 150;

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String date(DateTime t) => '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)}';
  static String fileTime(DateTime t) => '${_two(t.hour)}-${_two(t.minute)}-${_two(t.second)}';
  static String clockTime(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

  // Characters no file name may hold on one system or another, path
  // separators among them, and control characters.
  static final _reserved = RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]');

  // Characters that turn the direction of the text around, which can make a
  // name read as another (a label ending in an RLO and "gol.exe").
  static final _bidi = RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]');

  // A device name on Windows, whatever follows it after a dot.
  static final _windowsDevice = RegExp(r'^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]|conin\$|conout\$)$', caseSensitive: false);

  /// [value] made safe as a part of one file name: no path separator, no
  /// character a system refuses, no `..`, no leading or trailing dots or
  /// spaces, bounded in length.
  static String safePart(String value) {
    var s = _safe(value);
    if (s.length > maxValue) s = _safe(s.substring(0, maxValue));
    return s;
  }

  // [safePart] without its bound: what the whole name is made into as well.
  static String _safe(String value) => value
      .replaceAll(_bidi, '')
      .replaceAll(_reserved, '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'\.{2,}'), '_')
      .trim()
      .replaceAll(RegExp(r'^[. ]+'), '')
      .replaceAll(RegExp(r'[. ]+$'), '');

  /// The file name [template] gives for [values] at [at]: one name, never a
  /// path. A template or a value that tries to reach another folder (a
  /// separator, `..`, a drive) gives a name in the chosen folder all the
  /// same; a Windows device name is turned into an ordinary name; and the
  /// name ends in `.log`.
  static String expand(String template, LogNameValues values, DateTime at) {
    final t = HostLogSetting.templateProblem(template) == null ? template.trim() : HostLogSetting.defaultTemplate;
    final label = safePart(values.label);
    final parts = <String, String>{
      'host': safePart(values.host),
      'label': label.isEmpty ? 'session' : label,
      'user': safePart(values.user),
      'date': date(at),
      'time': fileTime(at),
      'session': safePart(values.session),
    };
    final expanded = t.replaceAllMapped(_placeholder, (m) => parts[m.group(1)] ?? m.group(0)!);
    var name = _safe(expanded);
    if (name.toLowerCase().endsWith('.log')) name = _safe(name.substring(0, name.length - 4));
    if (name.length > maxName) name = _safe(name.substring(0, maxName));
    if (name.isEmpty) name = 'session';
    if (_windowsDevice.hasMatch(name.split('.').first.trim())) name = '_$name';
    return '$name.log';
  }

  /// [name] in [folder], or null where the two together would be anywhere
  /// else (a name from [expand] never is: this is the last check before a
  /// file is opened).
  static String? within(String folder, String name) {
    final full = p.normalize(p.join(folder, name));
    if (!p.isWithin(p.normalize(folder), full)) return null;
    if (p.normalize(p.dirname(full)) != p.normalize(folder)) return null;
    return full;
  }

  /// A connect or disconnect [text] with its placeholders filled in for
  /// [values] at [at]. The values lose their control characters (a label
  /// with an escape code in it writes no escape code into a plain log).
  static String fillText(String text, LogNameValues values, DateTime at) {
    String clean(String v) => v.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').replaceAll(_bidi, '');
    final parts = <String, String>{
      'host': clean(values.host),
      'label': clean(values.label),
      'user': clean(values.user),
      'date': date(at),
      'time': clockTime(at),
      'session': clean(values.session),
      'timestamp': '${date(at)} ${clockTime(at)}',
    };
    return HostLogSetting.cleanText(text).replaceAllMapped(_placeholder, (m) => parts[m.group(1)] ?? m.group(0)!);
  }
}
