# Activity: one log of everything done through ZestSSH's API

<!-- Draft for docs.zestssh.com (5.0, step 5.7). Demo data only. -->

Activity is one list of everything done on this device through ZestSSH's API: by you through a link or
another app, by a script, by an AI app, by an alert that acts, by a workflow an event started, and by a
scheduled task. It is where Automation history was: Settings > Automation > Automation history, and the
command palette's Automation history, now open it.

## What each entry says

- **When** it was done.
- **Who or what did it**: You, a script, an AI app, an alert or a trigger (an alert that acted, or a
  workflow an event started: the filter calls both Alerts and triggers), a schedule, or a host's logon
  actions, with its name: the script's; an AI app's by the name you gave it when you added it, with the
  name the app gives itself after it; the alert's, the scheduled task's, the workflow's, or the label of
  the automation key a link or another app presented.
- **The host**, by the name it had then.
- **What ran**, as it was written: on one line, up to 512 characters. A command that looks like it
  carries a password or a token (the same rule as the command history's) is noted without its text.
- **The approval it ran under**:
  - *You allowed it*: you answered its question;
  - *Its approved plan*: a script's plan you approved;
  - *Unattended run*: with nobody there, on a key with "Allow unattended runs" on;
  - *Its automation key*: a link's or another app's key;
  - *Nothing asked*: nothing needed asking (a list of hosts, for example).
- **How it ended**: Success, Failed or Refused, and the exit code where there is one.

What a host printed is never in it. The run's output stays where it was: a workflow's run in
Automation, a script's in its own run record.

## Where entries come from

| From | One entry for |
|---|---|
| An AI app (MCP) | each tool it called: listing hosts, opening a session, reading one, running a command, running, reading or proposing a script |
| A script | each call of a host (opening a session, running, sending, reading, closing), the first 200 of a run |
| A workflow | the run, and each step that ran, with its host and command |
| An alert that acts | each time it acts in a session (a reply typed, a snippet, a script or a workflow started), with the host and how it ended, by the alert's name (never what it typed) |
| A link or another app | each request, by its key's label |
| A scheduled task | the task's run, by its name, and what it ran |
| A host's logon actions | each run as a session connects, with the host and how it ended (never what it typed) |

A request refused before anything ran is noted too: one with a key this device does not know, and one
with a key held to one host that named another.

## Finding something

Search matches what ran, the host and who did it. The filters narrow the list by who did it, by what
kind of thing it was (a command, a snippet, a batch, a connection, a session opened, a workflow, a script,
a scheduled task, or anything else) and by how it ended. The line under them counts what is shown.

Settings > AI > MCP server still lists what AI apps did last; **See all in Activity** under it opens this list
showing AI apps' entries.

## Where it is kept

On this device only: the newest 2,000 entries of each of two kinds, counted apart: what an AI app did
that nobody was asked about (listing hosts, a read already allowed, a refusal), and everything else. So
an AI app's many calls never push out what you did or allowed. It is not synced and not in a backup.
While ZestSSH is locked the list is empty. The bin at the top clears it, after asking.
