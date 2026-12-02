import 'dart:convert';
import 'dart:io' show Platform;

import 'package:crypto/crypto.dart';

/// Scripts a person keeps (5.0, step 3): what one is made of, and the limits every place that
/// writes one holds it to (the editor, a sync restore, a backup). The table is
/// lib/database/tables/scripts.dart; keeping, editing and running one is Squeezed's
/// (script_service.dart).

/// The most JavaScript a script holds: what the engine takes (MAX_SOURCE in zest_native's
/// script module), in UTF-8 bytes.
const kScriptSourceMax = 1 << 20;

/// The longest name and description.
const kScriptNameMax = 255;
const kScriptDescriptionMax = 2000;

/// The most hosts a script's hint names.
const kScriptTargetHostsMax = 64;

/// The most drafts AI apps may leave in Scripts at once (5.0, step 5: propose_script): past it, an
/// app is told the person has drafts to look at first.
const kScriptDraftsKept = 20;

/// What a draft's `proposedBy` holds where the person recorded it in a session (Record as script,
/// lib/features/script_recorder) rather than an AI app proposing it: a name no AI app can give
/// itself (McpCaller.shownName takes control characters out of every name). Counted among
/// [kScriptDraftsKept] as an AI app's drafts are.
const kRecordedDraftBy = '\u0001recorded';

/// Whether a draft's `proposedBy` says the person recorded it ([kRecordedDraftBy]).
bool scriptDraftWasRecorded(String proposedBy) => proposedBy == kRecordedDraftBy;

/// What tells one text of a script from another: what a workflow's Script step keeps of the
/// script whose plan its person said yes to (ScriptStepApproval.source), and what a run's record
/// says it ran (its SHA-256, as ScriptRunRecord.scriptSha256).
String scriptSourceMark(String source) => sha256.convert(utf8.encode(source)).toString();

/// This device's name, as an approval of a workflow's Script step notes where it was given (as
/// known hosts name one): empty where the system does not say, which is never this device.
String scriptDeviceName() {
  try {
    return Platform.localHostname;
  } catch (_) {
    return '';
  }
}

/// Whether [source] is one the engine takes: not empty, and no longer than [kScriptSourceMax].
bool scriptSourceFits(String source) => source.trim().isNotEmpty && utf8.encode(source).length <= kScriptSourceMax;

/// The hosts or group a script is meant for: a hint the plan shows, never a limit anything
/// trusts (what a run may reach is the person's hosts and the plan they approved).
class ScriptTargets {
  const ScriptTargets({this.hosts = const [], this.group});

  /// Host ids, in the order chosen.
  final List<String> hosts;

  /// A group's id.
  final String? group;

  bool get isEmpty => hosts.isEmpty && (group == null || group!.isEmpty);

  /// As the column keeps it: null where it names nothing.
  String? encode() => isEmpty
      ? null
      : jsonEncode({
          if (hosts.isNotEmpty) 'hosts': hosts,
          if (group != null && group!.isNotEmpty) 'group': group,
        });

  /// From the column, or from what a sync or a backup brought: anything that is not the shape
  /// above, or holds more than its limits, is taken as far as it is (ids that are text of 1 to 128
  /// characters, [kScriptTargetHostsMax] of them).
  static ScriptTargets decode(Object? raw) {
    Object? value = raw;
    if (raw is String) {
      if (raw.length > 64 << 10) return const ScriptTargets();
      try {
        value = jsonDecode(raw);
      } catch (_) {
        return const ScriptTargets();
      }
    }
    if (value is! Map) return const ScriptTargets();
    bool isId(Object? v) => v is String && v.isNotEmpty && v.length <= 128;
    final hosts = value['hosts'];
    final group = value['group'];
    return ScriptTargets(
      hosts: [
        if (hosts is List)
          for (final h in hosts.where(isId).take(kScriptTargetHostsMax)) h as String,
      ],
      group: isId(group) ? group as String : null,
    );
  }

  /// [raw] as the column keeps it (null where it names nothing): [decode], then [encode].
  static String? sanitize(Object? raw) => decode(raw).encode();
}
