import 'dart:convert';

import 'package:zestssh/features/script_recorder/script_recorder.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/utils/hidden_characters.dart' show visibleCharacter, visibleCommand;

/// A recording (script_recorder.dart) written as a draft script of the 5.0 engine: it opens the
/// host's session, and for each line waits for the prompt it was typed at
/// (`await s.waitFor(...)`), then types it and Enter (`await s.send("...\n")`). A line typed where
/// the terminal did not show it is a saved password, named by a placeholder the person changes
/// (`await s.send(zest.secret("..."))`, which types it and Enter); what the draft cannot replay is
/// a comment that says what happened there. The comments are in the person's language.

/// The comments a draft is written with, in one language.
class ScriptDraftWords {
  const ScriptDraftWords({
    required this.header,
    required this.draftNote,
    required this.secret,
    required this.secretName,
    required this.edited,
    required this.key,
    required this.fullScreen,
    required this.looksSecret,
    required this.tooLong,
    required this.notFollowed,
  });

  factory ScriptDraftWords.of(AppLocalizations l10n) => ScriptDraftWords(
        header: l10n.recordDraftHeader,
        draftNote: l10n.recordDraftNote,
        secret: l10n.recordDraftSecret,
        secretName: l10n.recordDraftSecretName,
        edited: l10n.recordDraftEdited,
        key: l10n.recordDraftKey,
        fullScreen: l10n.recordDraftFullScreen,
        looksSecret: l10n.recordDraftLooksSecret,
        tooLong: l10n.recordDraftTooLong,
        notFollowed: l10n.recordDraftNotFollowed,
      );

  /// The first comment: the host's name and when.
  final String Function(String host, String when) header;
  final String draftNote;
  final String secret;

  /// A saved password's placeholder name, by its number in the draft.
  final String Function(int number) secretName;
  final String edited;
  final String Function(String key) key;
  final String fullScreen;
  final String looksSecret;
  final String tooLong;
  final String notFollowed;
}

/// [text] as a JavaScript string literal: quoted and escaped as JSON is (control characters as
/// \uXXXX), and every character that would draw wrongly or draw nothing (a direction override, a
/// zero-width space) by its number, so that the draft reads as it runs.
String jsStringLiteral(String text) {
  final out = StringBuffer();
  for (final rune in jsonEncode(text).runes) {
    final shown = visibleCharacter(rune);
    out.write(rune >= 0x80 && shown != String.fromCharCode(rune) ? shown : String.fromCharCode(rune));
  }
  return out.toString();
}

/// [at] as a draft's first comment says when it was recorded: 2026-11-24 09:05, in every language.
String scriptDraftTime(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${at.year}-${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
}

/// A clock in a prompt (12:04, 12:04:31): its time changes from run to run.
final RegExp _clock = RegExp(r'\b\d{1,2}:\d{2}(?::\d{2})?\b');

/// What `session.waitFor` is given for [prompt]: the prompt as a literal, or where it holds a
/// clock, a regular expression with any time there.
String waitForArgument(String prompt) {
  if (!_clock.hasMatch(prompt)) return jsStringLiteral(prompt);
  final out = StringBuffer('/');
  var at = 0;
  for (final m in _clock.allMatches(prompt)) {
    out.write(_regexLiteral(prompt.substring(at, m.start)));
    out.write(r'\d{1,2}:\d{2}(?::\d{2})?');
    at = m.end;
  }
  out
    ..write(_regexLiteral(prompt.substring(at)))
    ..write('/');
  return out.toString();
}

String _regexLiteral(String text) {
  final out = StringBuffer();
  for (final rune in text.runes) {
    final c = String.fromCharCode(rune);
    if (r'\^$.|?*+()[]{}/-'.contains(c)) {
      out.write('\\$c');
    } else if (rune < 0x20 || rune == 0x7f || visibleCharacter(rune) != c) {
      out.write(rune > 0xffff ? '\\u{${rune.toRadixString(16)}}' : '\\u${rune.toRadixString(16).padLeft(4, '0')}');
    } else {
      out.write(c);
    }
  }
  return out.toString();
}

/// [text] as one comment line: its line breaks as spaces, every character shown as what it is.
String _comment(String text) =>
    '// ${visibleCommand(text.replaceAll(RegExp(r'[\r\n]+'), ' '))}';

/// The wait before a line, where it took long enough to need more than the engine's 30 seconds: at
/// least twice as long as it took, up to an hour.
String _waitOptions(int waitedMs) {
  if (waitedMs <= 15000) return '';
  final ms = ((waitedMs * 2 + 999) ~/ 1000) * 1000;
  return ', { timeoutMs: ${ms > 3600000 ? 3600000 : ms} }';
}

/// The draft of [steps], recorded in a session of the host [hostId] (named [hostName]) at [when]
/// (as the person reads a date and time), ending at [endPrompt] where the session was still at
/// one. Gives its text, and how many saved passwords it names.
({String source, int secrets}) writeScriptDraft({
  required List<RecordedStep> steps,
  required String hostId,
  required String hostName,
  required String when,
  required ScriptDraftWords words,
  String endPrompt = '',
}) {
  final out = StringBuffer()
    ..writeln('// zest-api: 1')
    ..writeln(_comment(words.header(hostName, when)))
    ..writeln(_comment(words.draftNote))
    ..writeln('const s = await zest.session.open(${jsStringLiteral(hostId)}); ${_comment(hostName)}');
  var secrets = 0;
  void wait(String prompt, int waitedMs) {
    if (prompt.isEmpty) return;
    out.writeln('await s.waitFor(${waitForArgument(prompt)}${_waitOptions(waitedMs)});');
  }

  for (final step in steps) {
    out.writeln();
    switch (step) {
      case RecordedLine(:final prompt, :final text, :final edited, :final waitedMs):
        wait(prompt, waitedMs);
        if (edited) out.writeln(_comment(words.edited));
        out.writeln('await s.send(${jsStringLiteral('$text\n')});');
      case RecordedSecret(:final prompt, :final waitedMs):
        wait(prompt, waitedMs);
        secrets++;
        out
          ..writeln(_comment(words.secret))
          ..writeln('await s.send(zest.secret(${jsStringLiteral(words.secretName(secrets))}));');
      case RecordedKey(:final key):
        out
          ..writeln(_comment(words.key(key.label)))
          ..writeln('await s.send(${jsStringLiteral(String.fromCharCode(key.code))});');
      case RecordedNote(:final kind):
        // Nothing is typed here: the next step's prompt is the one on screen now.
        out.writeln(_comment(switch (kind) {
          RecordedNoteKind.fullScreen => words.fullScreen,
          RecordedNoteKind.looksSecret => words.looksSecret,
          RecordedNoteKind.tooLong => words.tooLong,
          RecordedNoteKind.notFollowed => words.notFollowed,
        }));
    }
  }
  out.writeln();
  if (endPrompt.isNotEmpty) wait(endPrompt, 0);
  out.writeln('await s.close();');
  return (source: out.toString(), secrets: secrets);
}
