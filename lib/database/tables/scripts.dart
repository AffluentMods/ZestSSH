import 'package:drift/drift.dart';

/// The scripts a person keeps (5.0, step 3): JavaScript or TypeScript run on their hosts with the
/// scripting API (lib/features/scripting). Synced in the Tree as snippets are (`scripts` in the sync payload,
/// with tombstones); never in a team's record yet. In the app's database, which SQLCipher
/// encrypts with the rest. `updated_at` is set by whoever changes the script (as a snippet's),
/// never by a trigger: noting how its last run went is not a change of it.
@DataClassName('SavedScript')
class Scripts extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 255)();

  /// The script's text, JavaScript or TypeScript (its `// zest-language:` line): at most what the
  /// engine takes (kScriptSourceMax, 1 MiB of UTF-8).
  TextColumn get source => text()();

  TextColumn get description => text().nullable()();

  /// The hosts or group it is meant for, a hint the plan shows and nothing trusts: JSON,
  /// `{"hosts": [id, ...], "group": id}` (saved_scripts.dart, ScriptTargets).
  TextColumn get targets => text().nullable()();

  /// Which hosts it may reach (5.0, step 5.4: HostScope's JSON), held to before anything is asked;
  /// null: the hosts its plan names. Unlike [targets], a limit.
  TextColumn get scope => text().nullable()();

  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  /// How its last run on this device ended (ScriptRunRecord.endedAs: ok, error, stopped,
  /// timeout, cancelled, locked...), when it started and how long it took. Not its output. Never
  /// synced: each device keeps its own.
  TextColumn get lastEndedAs => text().nullable()();
  DateTimeColumn get lastRunAt => dateTime().nullable()();
  IntColumn get lastRunMs => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// What an AI app proposed as a script (5.0, step 5: MCP's propose_script): a draft in Scripts,
/// marked as that app's. A draft never runs, and is no kept script until the person saves it in the
/// editor (ScriptStore.keepDraft: it is then one of [Scripts], and the draft goes). On this device
/// only: never synced, never in a team's record; at most kScriptDraftsKept.
@DataClassName('ScriptDraft')
class ScriptDrafts extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 255)();

  /// The script's text (JavaScript or TypeScript), as the app wrote it (at most kScriptSourceMax).
  TextColumn get source => text()();
  TextColumn get description => text().nullable()();

  /// The AI app that proposed it, by the name it gave (McpCaller.shownName).
  TextColumn get proposedBy => text()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// The records of a script's last runs on this device (5.0, step 3): never synced, the last
/// [kScriptRecordsKept] of each script, each record's JSON cut to [kScriptRecordStoredMax]
/// (ScriptRunRecord never holds a password typed at a prompt). Deleted with their script, and one
/// by one.
@DataClassName('KeptScriptRecord')
@TableIndex(name: 'idx_script_records_script', columns: {#scriptId})
class ScriptRecords extends Table {
  TextColumn get id => text()();
  TextColumn get scriptId => text()();
  DateTimeColumn get startedAt => dateTime()();

  /// How it ended (as [Scripts.lastEndedAs]) and how long it took.
  TextColumn get endedAs => text()();
  IntColumn get durationMs => integer()();

  /// Who started it: person, ai_app, workflow or alert (ScriptStarter).
  TextColumn get startedBy => text()();

  /// The record (ScriptRunRecord.toJson), cut to [kScriptRecordStoredMax] characters.
  TextColumn get record => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// How many records of each script a device keeps: the newest.
const kScriptRecordsKept = 20;

/// The most of one record's JSON a device keeps (characters): past it, the calls at its end are
/// left out, and it says how many.
const kScriptRecordStoredMax = 512 << 10;
