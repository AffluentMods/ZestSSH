# Team scripts: design

<!-- 5.0. Design only: decided before any of it is built. Facts are from
the code at the time of writing, with the file each is in. -->

## In short

A script becomes a Crate item of a new kind, `script`, synced like a snippet. That needs **no new
team record entry and nothing on the server**: the server never sees an item's kind. Who may edit one
follows the Crate's add, edit and delete switches, as a snippet does. Who may run one follows
**connect on every host the run opens**, checked at each open, so no new switch is needed for a first
version. A new switch (a Crate's setting that turns scripts off) would be a team record change, which
breaks every app before it, so it waits for the gate new record kinds use. A team run is recorded as
today's connect events and session logs, plus one new activity event naming the script.

## How a script becomes a team item

- **The kind:** `script`, its table `scripts` added to `orchardItemTables` (lib/database/database.dart,
  about line 973, where `snippets` is `snippet`). It is synced as every item is: one JSON `ItemRecord`,
  encrypted under the Crate's key and signed by its author (lib/features/orchards/crypto/orchard_crypto.dart,
  `sealItem`), its id an HMAC of kind and key that the server cannot read back.
- **What syncs:** id, name, source, description, targets (the hint "Meant for": team host or group ids).
  **What stays on the device:** `last_ended_as`, `last_run_at`, `last_run_ms` (each device's last
  outcome, as for a personal script), and `script_records` (records are not team items).
- **Size:** the server keeps an item's record in at most 262,144 bytes (`crate_items.record`,
  ZestSSH Cloud src/db/migrations/0006_orchards.sql, src/lib/orchard_wire.js). A personal script may be 1 MB. Proposed: a team
  script is at most 192 KB of source, said in the editor before saving; or the server's limit is raised
  for this kind (question 3).
- **Moving one in:** "Move to…" and "Copy to…" (lib/features/orchards/move/item_transfer.dart) gain
  `script`, as they handle host, key, snippet and forward today. Its targets are dropped on the way:
  a personal host id means nothing in a team.

## Who may edit, who may run

| Doing | Needs |
| --- | --- |
| See it, read its source | Opening the Crate (as a snippet; a script holds no secret: it never gets credentials) |
| Add, edit, delete it | add, edit, delete on its Crate (the database's write guards, as for every item) |
| Run it | Squeezed (as every script), and connect on each host it opens, checked at the open |

Running is in the team's space only, on that team's hosts: `hosts.list` there lists the team's hosts
the person may connect to, and never a personal one. One run never mixes spaces (as a watched Crate's
key is refused on another Crate's host today, lib/features/orchards/watch/watched_crates.dart).

## How a run on a team host is gated

Each `session.open` on a team host goes through openRunClient as a script's session does now, which
already:

- refuses a host whose Crate is watched ("commands run on it only in a watched session",
  lib/providers/terminal_providers.dart, openRunClient);
- signs in with the Crate's key or certificate as the team's rules allow, and records a connect event
  and a session log for the host (below).

Added for scripts, before the open:

- connect on the host's Crate (`hostAllowsIn`, lib/features/orchards/guardrails.dart), as SFTP checks
  `sftp` there; nothing while the Crate is closed offline (the same function says so);
- the plan, as for every script, now with the Crate of each host shown beside it;
- a team host's start-up command and environment never run in a script's session (they do not today:
  a script's session runs none).

**Not in the first version:** a capped switch `script`, a Crate's setting "Scripts may run here" (as
`sftp`, `forward` and `agent` are capped). It would be a new value in a team record entry (`crate.set`
allow, a member's switches). An app before it reads the entry as malformed (orchard_record.dart,
`stringSet`), stops syncing the team, and shows no update banner (`recordProblemIsNewer` only knows
"unknown type"). So it would go through the gate new record kinds use (design 66: refused by the server
until `NEW_TEAM_RECORD_KINDS` is on, then the first change by an owner), with the server's `SWITCHES` and
`CAPPED` (ZestSSH Cloud src/lib/orchard_record.js) and `levelSwitches` in both places.

## What the backend needs

For the first version, **nothing**. `POST /crates/:crateId/items` (src/routes/orchards.js) checks the
author's add, edit and delete switches and has no list of kinds; the items table has no kind column.
`NEW_TEAM_RECORD_KINDS` is not touched, since no record entry changes. Only if the server's 256 KB item
limit is raised (question 3), or the capped switch above is added later.

## How an older app treats it

- **The item:** skipped quietly (lib/features/orchards/sync/crate_sync_engine.dart, `isKind`), and its
  sync goes on past it. It holds no row of it, so it cannot write over it or delete it by mistake. The
  team's scripts simply do not show there.
- **The first 5.0 app on a device:** it skipped the team's scripts while it was older, so it reads its
  Crates again from the start once (the engine's own rule for a version that adds a kind, which today
  happens only when `readsFormat` goes up: 5.0 sets it, or resets `last_revision`).
- **The activity event below:** an older owner's app shows it as an event it cannot read, and an
  export sends it as `unreadable` (lib/features/orchards/export/event_export.dart). Acceptable, or the
  event waits until every member is on 5.0 (question 4).

## What the audit log records

A run on team hosts leaves, for owners who track activity:

- **Today's, unchanged:** a `connect` activity event for each host the run opens, and a session log
  for each of its sessions (`run_…`, sealed with the Crate key), with what was typed and printed.
- **New:** one activity event of a new kind `script` (lib/features/orchards/orchard_activity.dart:
  today `reveal, copy, export, connect`): who, when, the script's item and name, the SHA-256 of the text
  that ran, how many hosts, and how it ended. Sealed with the Orchard key like every event, well under
  the server's 2,048 bytes; the server cannot read its kind either.
- **Not:** the script's own record (kept on the device that ran it, as for a personal script).

## Not in the first version

Team scripts in team workflows (workflows run from Personal only today), runs with nobody there on team
hosts, AI apps running a team script, a script's own permission list.

## Open questions

1. Running follows connect on each host it opens, with no switch of its own (proposed), or wait for a
   capped `script` switch and its record gate?
2. Anyone who opens the Crate may read a script's source (proposed, as a snippet), or only those with
   edit?
3. Team scripts capped at 192 KB (proposed), or the server's 256 KB item limit raised for them?
4. The new `script` activity event from 5.0 on (older owners' apps show it as unreadable), or only once
   every member is on 5.0?
