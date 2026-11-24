import 'dart:convert';

/// What a saved transcript's text holds, read back: its header (which host,
/// where, when, how long, whether it can be played back), the text a person
/// reads, and the timed pieces of output that Replay plays.
///
/// A recording saved encrypted keeps its output's timing after the text, below
/// [replayMarker]: one `[milliseconds, output]` JSON array per line. A file
/// that is only text (a snapshot of the terminal, one saved as plain text, or
/// one saved before the timing was kept) has none, and opens as text.
class TranscriptFile {
  TranscriptFile._();

  /// The line every transcript the app writes starts with (a recording's and
  /// a snapshot's).
  static const firstLine = 'ZestSSH Session Transcript';

  /// The line between a recording's text and its timed output.
  static const replayMarker =
      'ZestSSH replay frames v1: what follows is for the app\'s Replay, one [milliseconds, output] per line';

  /// The header line that says the timed output follows the text.
  static const replayHeader = 'Replay: frames at the end of the file';

  /// [whole] without its timed output: the text a person reads.
  static String text(String whole) {
    final at = _markerAt(whole);
    return at < 0 ? whole : whole.substring(0, at).trimRight();
  }

  /// The timed output of [whole], oldest first, or null when it has none. A
  /// line that does not read as `[milliseconds, output]` is left out.
  static List<(Duration, String)>? frames(String whole) {
    final at = _markerAt(whole);
    if (at < 0) return null;
    final start = whole.indexOf('\n', at + 1);
    if (start < 0) return const [];
    final out = <(Duration, String)>[];
    for (final line in const LineSplitter().convert(whole.substring(start + 1))) {
      if (line.isEmpty) continue;
      try {
        final item = jsonDecode(line);
        if (item is List && item.length == 2 && item[0] is int && item[1] is String) {
          out.add((Duration(milliseconds: item[0] as int), item[1] as String));
        }
      } on FormatException {
        // A cut or damaged line: the rest still plays.
      }
    }
    return out;
  }

  /// [frames] written as the lines that follow [replayMarker].
  static void writeFrames(StringSink out, Iterable<(Duration, String)> frames) {
    out.write('\n\n$replayMarker\n');
    for (final (at, data) in frames) {
      out.writeln(jsonEncode([at.inMilliseconds, data]));
    }
  }

  /// Where the marker line starts in [whole], or -1. The last one counts: a
  /// session that printed the marker's words put them in the text above it,
  /// and inside the timed output every line is JSON, whose strings hold no
  /// line breaks.
  static int _markerAt(String whole) {
    final at = whole.lastIndexOf('\n$replayMarker\n');
    return at < 0 ? -1 : at + 1;
  }
}

/// A transcript's header: the lines before its row of `=`.
class TranscriptHeader {
  const TranscriptHeader({
    this.host = '',
    this.address = '',
    this.startedAt,
    this.savedAt,
    this.duration,
    this.hasReplay = false,
    this.snapshot = false,
  });

  /// The connection's name, as its session was labelled.
  final String host;

  /// Where it was connected (user@host, with the port when not 22); empty
  /// when the file does not say.
  final String address;

  /// When the recording started.
  final DateTime? startedAt;

  /// When a snapshot was taken.
  final DateTime? savedAt;

  /// How long the recording ran.
  final Duration? duration;

  /// The file keeps its output's timing ([TranscriptFile.frames]).
  final bool hasReplay;

  /// A snapshot of what the terminal held, not a recording.
  final bool snapshot;

  /// When it was recorded or taken, as far as the header says.
  DateTime? get when => startedAt ?? savedAt;

  /// The header of [text] (the whole file or its first few kilobytes), or
  /// null when it does not start as a transcript the app wrote.
  static TranscriptHeader? parse(String text) {
    if (!text.startsWith(TranscriptFile.firstLine)) return null;
    var host = '', address = '';
    DateTime? started, saved;
    Duration? duration;
    var replay = false;
    final lines = const LineSplitter().convert(text.length > 8192 ? text.substring(0, 8192) : text);
    for (final line in lines.take(40)) {
      if (line.startsWith('=====')) break;
      final colon = line.indexOf(': ');
      if (colon < 0) continue;
      final value = line.substring(colon + 2).trim();
      switch (line.substring(0, colon)) {
        case 'Connection':
          host = value;
        case 'Address':
          address = value;
        case 'Started':
          started = DateTime.tryParse(value);
        case 'Saved':
          saved = DateTime.tryParse(value);
        case 'Duration':
          duration = _duration(value);
        case 'Replay':
          replay = true;
      }
    }
    return TranscriptHeader(
      host: host,
      address: address,
      startedAt: started,
      savedAt: saved,
      duration: duration,
      hasReplay: replay,
      snapshot: lines.first.contains('snapshot'),
    );
  }

  /// "0:04:31" (as a recording writes its length), or "0s" for one with no
  /// output.
  static Duration? _duration(String value) {
    if (value == '0s') return Duration.zero;
    final parts = value.split(':');
    if (parts.length != 3) return null;
    final h = int.tryParse(parts[0]), m = int.tryParse(parts[1]), s = int.tryParse(parts[2]);
    if (h == null || m == null || s == null) return null;
    return Duration(hours: h, minutes: m, seconds: s);
  }
}
