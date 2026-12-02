# Approval levels, guard rules, one-click AI app setup: proposal

<!-- 5.0. A proposal, confirmed before anything is built. Nothing here is built. -->

## Where we are

- **AI apps (MCP):** opening a host asks once for each host and app; reading a session once for each
  session and app; every command every time, with the dangerous command check's warning above it.
- **Scripts:** the plan first (Run or Cancel); the run is held to it; a flagged command is asked again;
  a run an AI app starts asks every command and each host.
- **Workflows:** a person's run asks about flagged commands once at the start; a run with nobody there
  asks nothing (a Script step: its approved plan only, the rest refused).

So today is close to Strict for AI apps. The question is how to let a person ask less, safely.

## Levels

One setting under Settings > AI apps: "How much AI apps may do without asking", with three choices.
The same three are offered for scripts the person starts (Settings > Scripts, once that page exists).

| Level | Goes without asking | Asks |
| --- | --- | --- |
| **Strict** (default for AI apps) | Listing hosts and sessions | Opening each host, reading each session, every command (today) |
| **Balanced** | Listing; opening a host; reading; commands that only read (below) | Anything else: deletes, writes, installs, changes keys, services, users, shuts down or reboots |
| **Auto** | Everything but what a guard rule catches | Only guard rules |

**What "only reads" means in Balanced:** a list the app ships (the program and its words): `ls`,
`cat`, `head`, `tail`, `grep`, `df`, `du`, `free`, `uptime`, `ps`, `top -b -n 1`, `systemctl status`,
`journalctl` (without `--vacuum`), `docker ps`, `docker logs`, `git status`, `git log`, `kubectl get`,
and the like; no `>` or `>>`, no `sudo`, no `$(...)` or backticks, and each part of a `|`, `;` or `&&`
chain on the list. Everything else asks. A list of reads is safer than a list of dangers: a dangerous
command the list never heard of still asks.

**Auto** is never the default. Choosing it says what it means ("An AI app can run any command on your
hosts without asking you"), lasts until ZestSSH locks, and shows a mark on the AI apps status while on.

**Scripts:** the plan is always shown, at every level. The level decides what is asked while the run
goes: Strict asks every command, Balanced asks what does not only read, Auto asks nothing past the plan.
A workflow run with nobody there stays as it is (its approved plan only).

## Guard rules

Settings > AI apps > "Guard rules": a list of patterns, each "Always ask" or "Always refuse", for all
hosts or a group. They win over the level, refuse over ask: Auto with `rm -rf *` set to "Always refuse"
never runs one.

- A pattern is the command as typed, with `*` for any text: `systemctl restart *`, `* > /etc/*`,
  `shutdown*`. Each part of a chain is matched on its own.
- Ships with: Always ask for `shutdown*`, `reboot*`, `halt*`, `poweroff*`, `rm -rf *`, `mkfs*`, `dd *`,
  `* authorized_keys*`, `passwd*`, `userdel *`.
- Applies to AI apps and scripts; in a workflow with nobody there, "Always ask" refuses.
- Said plainly on the page: a rule is a tripwire, not a wall (`r''m` gets past `rm *`). Strict is the
  only level that shows every command.

## One-click setup

Today, "Set up an AI app" copies a "Claude Code command" or a "JSON setup" with the token in it, which
the person pastes. Proposed, on the computer only (Windows, macOS, Linux):

- Buttons "Add to Claude Code", "Add to Cursor", "Add to VS Code", each shown where that app is found.
- Each shows exactly what will be written, and where, before writing it; keeps a copy of the file as it
  was; adds ZestSSH's server beside the others and never changes them.
- "New token" offers to write the new token where ZestSSH wrote the old one; "Remove" takes it out.
- Claude Code through its own command (`claude mcp add`), the others by their settings files. Each
  app's file and format are checked against its current documentation before this is built.
- The token is then in that app's settings file, as it is today when pasted; the page says so.

## Open questions

1. Balanced from a list of reads (proposed) or from the dangerous command check's list?
2. Auto for AI apps at all? If yes, until ZestSSH locks (proposed) or until turned off?
3. Guard rules for scripts and workflows too (proposed), or AI apps only?
4. One-click: write the files ourselves (proposed for Cursor and VS Code) or only copy, as today?
