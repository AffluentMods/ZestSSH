# Logon actions

<!-- Draft for docs.zestssh.com (5.0). Demo data only. The release pass moves it to the docs site. -->

Logon actions are what a host's session waits for and types as it connects, and again each time it
connects again: a login prompt on a Telnet switch, an `enable` password on a router, a console server's
menu. Each host has its own list of steps; ZestSSH runs them in order against what the host prints, in
the terminal you are looking at.

They are for SSH, Telnet and Serial hosts (a serial console is reached over SSH at its console server).
Mosh, Eternal Terminal, local shells, files-only hosts and remote screens run none.

## Setting them up

Edit the host, open **Advanced**, and find **Logon actions**. **Add step** adds one at the end; each step
can be moved up or down, or removed.

| Step | What it does |
|---|---|
| **Wait for** | Waits until the host prints a text, then goes on. **Timeout (s)** says how long it waits (1 to 3600 seconds, 30 by default). **Any case** ignores upper and lower case. **Regular expression** reads the text as a pattern. |
| **Send text** | Types the text as you would. **Then press Enter** presses Enter after it (on by default). |
| **Send saved password** | Types the password saved with one of your keys, chosen by its name. **Then press Enter** presses Enter after it. |
| **Press Enter** | Presses Enter, for a console that says "Press RETURN to get started". |

An example for a Telnet switch:

1. Wait for `Username:`
2. Send text `admin`, then Enter
3. Wait for `Password:`
4. Send saved password `switch admin`, then Enter
5. Wait for `>`
6. Send text `enable`, then Enter
7. Wait for `Password:`
8. Send saved password `switch enable`, then Enter

A text holds no line break, tab or hidden character: a line end is **Then press Enter** or a **Press
Enter** step, so what is typed is always what you see. Save refuses a step that cannot run and says why.

### Patterns

A **Wait for** step with **Regular expression** on is matched as alert rules are matched, under the same
checks: a pattern whose shape could hold up the app (`(a+)+$`, for example) is refused where you type it.
It is matched against the end of what the host printed since the last wait, with line ends read as
blanks, so `[$#] $` finds a shell's prompt.

## How they run

- The steps start as soon as the session connects. A wait looks only at what the host printed after the
  previous wait found its text, so a prompt that was already answered is not taken for the next one. The
  first step, if it waits, also reads the line on screen, for a prompt printed before it began.
- A send types the way you type: it goes into the session's command history as your typing would, and a
  tab that broadcasts does not pass it on.
- A saved password is typed the way **Type a saved password** types one: the host gets it, and nothing of
  ZestSSH's keeps it. It is never in the command history, Copy details or the Activity log. The session's
  log holds what the host shows, so the password stays out of it at a prompt that does not show what is
  typed, as a password prompt does not; a prompt that echoes it puts it on screen, and in the log. ZestSSH
  reads it from your key at the moment the step types it; the host's logon actions only hold the key's
  name.
- What the host types as a session starts (its startup command, snippet and variables) waits until the
  logon actions are done. If they stop before the end, none of it is typed: it would go into the wrong
  prompt.
- After a reconnect they run again from the first step.

### The strip

While they run, a thin line under the session's header (on a phone, above the terminal) says what they do:

- Waiting for 'Password:' (12 s)
- Sent 'admin'
- Sent saved password 'switch admin'
- Logon actions done

**Stop** ends them; nothing more is typed. If a step stops them, the strip says why, with an error code
and **Copy details**, and offers **Run again**. In recording mode the texts and the key's name in the strip
are masked.

| Code | What happened |
|---|---|
| ZS-1021 | A wait's text did not come in its time. Check what the host printed: its prompt may read differently. |
| ZS-1022 | A saved password was not typed: no key of yours by that name keeps one, two keys have that name, the host is a team's, it is Telnet without the tick below, or ZestSSH was locked or in recording mode. |
| ZS-1023 | A step cannot run: a pattern ZestSSH does not run, or a step written by a later version. Nothing was typed. |

## Telnet and saved passwords

Telnet sends what is typed unencrypted: anyone on the network between your device and the host can read
it. So a logon action types a saved password into a Telnet session only where that host's **Type saved
passwords over Telnet** is ticked. It is off unless you tick it, it shows only on a Telnet host with a
password step, and ZestSSH's own **Type a saved password** never types one over Telnet.

## Logon actions from somewhere else

Logon actions you write or change in the host form on a device run there without a question. Logon
actions that reach a device from somewhere else (sync from another device, a backup restored, an import,
a team's host) are shown once on that device, every step and every character as it is, before they first
run: **Run** or **Cancel**. They are asked about again after any change. With nobody there to answer (an
automation run, a scheduled task) they do not run, and the strip says so.

Nothing runs while ZestSSH is locked. In recording mode, logon actions that type a saved password do not
run: the strip says why, and **Run again** runs them once recording mode is off.

## Teams

A team's host can have logon actions that wait, send text and press Enter. It never has a step that types
a saved password, and never the Telnet tick: a team's host is written by whoever may edit it, and such a
step would have every member's device type a password into wherever it says. Each member's device asks
before the team's logon actions first run there, and again after a change.

## Where they are kept

With the host: they travel with it in sync and backups, as the host's other settings do. A saved password
stays with its key, synced and backed up as your keys are; the logon actions only name it. Every run is
noted in **Activity** as Logon actions, with the host and how it ended, never what it typed.

## Groups

A group does not hold logon actions for its hosts yet: each host has its own.
