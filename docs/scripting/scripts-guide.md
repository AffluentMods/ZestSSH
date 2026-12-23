# Scripts

<!-- Draft for docs.zestssh.com (5.0, step 4.5; the Scripts page, queue item 8). The labels in quotes are
the app's English, word for word. Demo data only: example.com names, 10.x addresses. -->

A script is a short piece of JavaScript or TypeScript that signs in to your saved hosts, types and runs commands
there, and reads what they print. It signs in the way ZestSSH does for a terminal (your key or saved
password, the jump hosts on the way, the network you are on), and it never sees your passwords or
keys. Before anything runs, ZestSSH shows you what the script will do, and you decide.

Keeping and running scripts is part of ZestSSH Squeezed. Your scripts sync on every plan.

## A first script

```js
const [web] = await zest.hosts.list({ query: "web-01" });
const s = await zest.session.open(web.id);
const { output, exitCode } = await s.run("df -h /");
if (exitCode !== 0) zest.fail("df failed on " + web.name);
console.log(output);
await s.close();
```

On a host named web-01 (web-01.example.com, 10.50.0.11), this prints how full its disk is. Everything
a script can call is in the [reference](api-reference.md).

## Your scripts

Your scripts are on the Scripts page: on a computer, Automation, then the "Scripts" tab; on a phone or
a tablet, More, then "Scripts" ("JavaScript or TypeScript that connects to your hosts and types commands").

The page lists:

- **"Drafts from AI apps"** first, where an AI app connected to ZestSSH proposed a script. Each says
  "Proposed by an app that calls itself" and the name the app gave itself (ZestSSH does not check it).
- **Your scripts**, each with what it does (or "Last run:" and how it ended, or "Never run"), and a Run
  button.

"New script" opens the editor, with the first script of this guide to start from. It has the script's
"Name", "What it does", its "Language" (JavaScript or TypeScript, see [TypeScript](#typescript)) and its
text. On a computer the editor is beside the list; on a phone it opens as a page of its own.

- **"Save"** keeps the script, and it syncs.
- **"Run"** runs it as every script runs: its plan first, then your Run. A script you changed is saved
  first.
- **"Delete"** asks first ("The script goes from every device it syncs to, with its run records here.
  This cannot be undone.").

A draft opened in the editor says who proposed it, and "A draft never runs. Read it, then save it to
keep it as a script, or delete it." It has no Run: "Save as a script" keeps it as one of yours (and the
draft goes), and only then can it run, its plan shown first as always.

**A password in a script.** When you save a script with a line that looks like it holds a password (a
password given to a name such as `password` or `token`, `mysql -p…`, `PGPASSWORD=…`, `curl -u user:…`,
a URL with a password in it, or text typed right after waiting for a password prompt), ZestSSH says
"This looks like a password" and names the lines. Keep the password in ZestSSH instead and type it with
`zest.secret('name')` (see Passwords): a script's text goes wherever the script does, AI apps that read
it included. "Save anyway" saves it as it is. This check is a help, not a guarantee: it finds the common
ways a password is written, not every one.

Your scripts sync with your other devices. Sync carries 4 MB of scripts, the most recently changed
first; if some do not fit, ZestSSH says "Some scripts are too large to sync" and names them. They stay
on this device and on any device that has them; nothing is deleted.

## Running a script

Open the command palette and choose "Run script…" ("Run one of your scripts on your hosts, after you
see its plan"), then the script. You can also type `!` in the palette to list your scripts alone: its
search says "Search hosts, snippets, actions, scripts (! for scripts alone)".

Scripts run on your personal hosts. With a team's space open, ZestSSH says "Scripts run on your
personal hosts, so only from Personal."

### The plan

First, ZestSSH runs the script without connecting to anything (a dry run) and shows you the result:
"Run this script?"

- "Meant for": the hosts or group the script says it is for.
- "Connects to": the hosts it opens, each with its address, so that two hosts of one name are two lines.
- "Types and runs, in order": every command, on its host.

Where the dangerous command check flags a command, the plan marks it and says "The dangerous command
check flags the marked commands. Each one is asked about again when the script reaches it." A script
that only reads your host list says "A dry run of it found that it sends nothing to any server: it only
reads your host list, waits or makes notes."

Choose "Run" or "Cancel". Run is never the button Enter presses: a script runs only by a click or a
deliberate Tab.

A script that decides what to type from what a server prints can do something the plan did not show.
The plan says "Anything the script does that this list does not show is asked about when the script
reaches it."

### Questions while it runs

The run is held to the plan you approved. When the script does something the plan did not show, or
reaches a flagged command, ZestSSH asks:

- "A script wants to open a session on web-01"
- "A script wants to run a command"
- "A script wants to type into a session"

The question says why ("This was not in the plan you approved."), and shows exactly what would be
typed, with what the line holds already. A line (what a script sends between two Enters) may be 4,096
characters at most, so that the check and the question always read it whole: a send that would make it
longer is refused (code limit), in the plan too. A question nobody answers in 2 minutes is a No. A No types nothing; the script is told and may
go on.

### Passwords

A script needs no password written in it. For a prompt that asks for one, name a password you saved in
ZestSSH: one of your keys (a sign-in) with its password saved, by its name.

```js
const [db] = await zest.hosts.list({ query: "db-01" });
const s = await zest.session.open(db.id);
await s.send("sudo systemctl restart postgresql\n");
await s.waitFor("password");
await s.send(zest.secret("db admin"));
```

`s.send(zest.secret("db admin"))` types that password, then Enter. ZestSSH looks it up and types it
itself: the script never has it. It is typed only at a prompt the session shows, on a line that holds
nothing the script sent and has not entered yet: wait for the prompt first, as above, or the send is
refused (code not_at_prompt) and nothing is typed. The plan lists it as "types the secret db admin";
the first time each run types it at a prompt you are asked ("Type a saved password?"), and the question
shows that prompt ("It is typed at this prompt, which the session shows now:"). Whether a name has a
password saved is told to the script only after your yes. The line it is typed on is never given to the
script: ******** stands there. Wherever the host prints it later, what the script reads or waits for has
******** in its place, so a wait cannot find it or a part of it (a host could still print it in another
form). The record keeps only its name. With
nobody there (a workflow), it is typed only if you ticked "Let these run when nobody is there" for it. A
run an AI app started types no saved password: what the host prints back goes to the app, so the call is
refused, and the script is yours to run from Scripts.

### The run

While it runs, ZestSSH shows "Running for 12s. Steps so far: 4.", its "Output", and "Stop". You can
close the panel; while the script is still running, ZestSSH asks "Stop the script?": "Stop" ends it,
"Keep watching" leaves it running.

When it ends, the panel says how: "Finished", "Ended with an error" (with "The script's error, in its
own words:"), "Stopped", "Ran out of time" or "Stopped when ZestSSH locked". Locking ZestSSH stops
every script.

## TypeScript

A script can be TypeScript. Choose TypeScript under "Language" in the editor: ZestSSH puts this line at
the script's top, which is how the script keeps its language wherever it goes (your other devices, a
backup, an AI app that reads it):

```ts
// zest-language: typescript
```

A script without the line is JavaScript. A new TypeScript script starts typed:

```ts
// zest-language: typescript
// zest-api: 1

const [web]: ZestHost[] = await zest.hosts.list({ query: "web-01" });
const s: ZestSession = await zest.session.open(web.id);
const { output, exitCode } = await s.run("df -h /");
if (exitCode !== 0) zest.fail(`df failed on ${web.name}`);
console.log(output);
await s.close();
```

ZestSSH takes the types out before the script runs and runs the rest as JavaScript: nothing is compiled
and nothing is type-checked. Each type is turned into blanks, so an error names the very line and
column you wrote. Everything else is as for JavaScript: the plan first, the questions, the record.

What TypeScript would have to write code for does not run, and the error says on which line: `enum`
(use an object, such as `const Color = { Red: "red" } as const`), a `namespace` that holds code (one of
types alone is fine), constructor parameters marked `public`, `private`, `protected`, `readonly` or
`override` (declare the field and set it in the constructor), `import x = require(...)`, `export =`,
decorators, and JSX. A type that ends a line where the next line starts with `(` or `[` needs a
semicolon after it: ZestSSH says so where it would change what the script does.

The API's types are zest.d.ts: "Copy the API's types" beside the language copies them, and the
[reference](api-reference.md) shows them. Keep the file beside your script in your editor, and it
knows every call and what it gives. A script imports nothing: `zest` is there.

### Which version a script is written for

The scripting API has a version (now 1). A script can say which one it was written for on a line near its
top:

```js
// zest-api: 1
```

A script that says none is of version 1. A later ZestSSH keeps every version working: a call that came in
a later version than the script's is refused with the code `newer_api`, saying which version it came in,
and a script written for a version this ZestSSH does not know yet does not run ("it needs a newer
ZestSSH").

### Records

Each run keeps a record on this device (the newest 20 of each script): when it ran, how it ended, every
call in order with its host, the questions asked and your answers. What was typed is kept only where
the server echoed it back, so a password typed at a prompt is never kept. A plan you cancelled is kept
as a record too, but only a run that started counts as the script's last outcome.

## Record as script

Instead of writing a script, you can do the job once by hand and let ZestSSH write it down. In a
session's menu (on a phone, the terminal's menu), or in the command palette, choose "Record as
script". ZestSSH says "Recording: what you type here becomes a draft script. Passwords are never
kept." and a strip under the session's header says "Recording as a script: 3 lines", with "Stop" and
"Discard".

Each line you type becomes a step: the script waits for the prompt you typed it at, then types the
line and Enter.

```js
await s.waitFor("deploy@web-01:~$");
await s.send("sudo systemctl restart nginx\n");

await s.waitFor("[sudo] password for deploy:");
// Typed here where the terminal did not show it: nothing of it was kept. Put the name of a password saved in ZestSSH in place of this one.
await s.send(zest.secret("saved password 1"));
```

What you type where the terminal does not show it (a password at sudo's prompt, a key's
passphrase), and anything typed at a prompt that asks for a password, a passphrase, a PIN or a code,
is never kept: not in the draft and not anywhere else. The draft names a saved password there
instead; change "saved password 1" to the name of one of your keys with its password saved. A line
that looks like it carries a password (such as `mysql -p...`) is left out too, with a comment that
says so.

Keys that edit the line (Tab completion, the arrows, the history) are fine: the line is taken as the
terminal showed it when you pressed Enter, and the draft says so. Ctrl+C, Ctrl+D and Ctrl+Z on an
empty line are steps of their own. The keys of a full-screen program (an editor, a pager, top) are not
recorded; the draft says one ran there.

"Stop" ends the recording and shows the draft: "Kept as a draft". It is in Scripts as a draft and,
like a draft an AI app writes, it never runs until you save it there; its plan is shown before every
run. "Discard" asks first and keeps nothing. A recording also stops when its session ends, after 30
minutes, or after 500 lines, and ZestSSH tells you where the draft is.

Record as script works in an SSH session to one of your personal saved hosts, which is what a script
can open. While ZestSSH is locked the recording pauses. Keeping scripts is part of ZestSSH Squeezed.

## Scripts in workflows

A workflow can run a script as one of its steps: "Add step", then "Script" ("Run one of your scripts").
"Choose a script" shows the script's plan first, with "Approve": the step keeps the script and the plan
you approved. The script's output goes into the workflow's run, and a later Notify step can send it.

If you edit the script afterwards, the step says "The script changed since its plan was approved. A
schedule, a link or another app runs it only after you look at the new plan." Choose "Look at the plan"
to approve the new one. When you run the workflow yourself, ZestSSH shows the new plan first; it does the
same where the script is unchanged but today's plan does something the approved one did not show (a
script can choose its commands as it runs), unless you said its commands change from run to run. A run
whose plan, when its turn comes, holds a step the approved one did not show does not run.

When a workflow runs with nobody there (on a schedule, from a link or from another app):

- its Script step runs only where every host in the plan signs in with a key that has "Allow unattended
  runs" on;
- nothing is asked, and it types only the commands and text the plan you approved showed, on the same
  hosts, exactly as shown and in the same order. If today's plan types anything else, leaves a piece out
  or types its pieces in another order (a script can choose its commands as it runs, and pieces put
  together otherwise make a line you never saw), nothing runs; if the run reaches something else, that is refused. Either way the workflow's
  run says so and a notice asks you to look at the plan;
- what a run with you there would ask about again is refused too: a command the dangerous command check
  flags, and text with editing keys in it (an arrow, a delete, a control key or Tab, and any letter past
  ASCII, which a shell in the C locale reads as keys). The plan you approve for the step lists these under "Asked
  about when reached", with a tick, "Let these run when nobody is there", off at first. Tick it and
  those very commands run with nobody there, each with what its line held before it as the plan showed
  it (nothing else that is flagged); the step then says "Flagged
  commands may run when nobody is there." Left off, each one is refused and the workflow's run says so.
  For a step that runs with nobody there, the check runs whatever the "Dangerous command protection"
  setting says. The check knows commands such as rm, crontab and shutdown; anything else in a step you
  approved runs with nobody there as you approved it. Read the plan as what will run with nobody there,
  not only for what the check marks.

What a plan holds a run to, and what it does not:

- what is typed, step by step, on which host. With you there, a run may type the steps you approved in
  another order, or one of them again, as long as each line it types is one the plan put together; with
  nobody there, the whole plan must type what the approved one did, in that order;
- an answer sent to a prompt (`y`, or a password through `zest.secret`) is held by its text, not by the
  question the server asks. If the server asks something else when the script runs, the same answer is
  typed. Wait for the very prompt you mean (`waitFor`) before you answer it.

A script whose commands change from run to run by design (one that types today's date, for example)
needs a second tick under its plan: "Its commands change from run to run: let it run when nobody is
there", off at first. With it, a run with nobody there may type what the plan did not show, on the
hosts you approved; flagged commands still run only as you ticked them. The step then says "Its
commands may change from run to run when nobody is there."

Editing the script clears the ticks with the plan: you look at the new plan and choose again. The run's
record says which approval it ran under: the plan's mark, when you approved it, whether on this device,
whether the tick was on, and whether its commands may change.

The hosts in the plan are the boundary. If a run would reach other hosts than the plan you approved (a
host joined or left a group the script uses), nothing runs, with you there or not: the workflow's run
says why, and a notice asks you to look at the plan. "Look at the plan" on the step shows it again
whenever you like.

A workflow made by a newer version of ZestSSH can have a step this version does not know. It says
"Needs a newer version of ZestSSH", and the workflow does not run here until that step is turned off:
it never runs with the step left out.

## AI apps

With Settings > AI > MCP server > "Let AI apps use ZestSSH" on, an AI app on your computer (Claude Code, Cursor,
VS Code and others) can list your hosts, open sessions you can see, read them and run commands, each
step asked of you as the reference describes.

Each AI app reaches only the hosts you choose for it, under "Hosts each AI app may use": "No hosts", "All
your hosts", "Hosts in these groups" or "These hosts" ("Choose hosts" beside each app). A new app reaches
none until you choose. A host outside an app's choice is never listed to it, and anything it asks of
that host is refused before you are asked, with the code `out_of_scope`. A change counts from the app's
next call, even one already waiting for your answer.

A script has hosts it may reach too: by default the hosts its plan names, so a host it did not open in
its dry run is refused (`out_of_scope`) rather than asked about. A script an AI app runs is held to the
app's hosts as well.

It can also run one of your scripts. It sees each script's name, description, the hosts it is meant for
and how its last run ended, never the script's text, and it picks one. Then, every time:

1. ZestSSH comes to the front with the script's plan, under "Claude Code wants to run the script Disk
   report" (the AI app's name and the script's). Nothing runs until you choose "Run"; "Cancel", or no
   answer in 2 minutes, runs nothing. Nothing the AI app sends can choose Run for you.
2. While it runs, you are asked before it opens the first session on each host ("A script wants to open a
   session on web-01": "Open it" or "Don't allow") and before every command it types or runs
   ("A script wants to run a command": "Run it" or "Don't allow"). A "Don't allow" refuses that one
   command; the script may go on.
3. The AI app gets back what the script printed and how it ended.

A run an AI app starts is held to the rules of its other tools: Squeezed only, your own (Personal) hosts
only, never a team's, and no command with a tab or a space other than the plain one. Its questions wait
in the same line as the AI app's other questions (at most 3 behind the one on screen), and the run stops
if ZestSSH locks, you turn AI apps off, or the AI app gives up on its call. Each run is listed in "What
AI apps did" as "Ran a script".

An AI app can also read a script and write one:

- **Reading** asks you once for each script ("Let Claude Code read the script Disk report?"), again
  after the script is edited, and after ZestSSH locks. The app gets the whole text as it is: nothing in
  it is masked, a password written in it included. Use zest.secret for passwords (see Passwords).
- **Writing** leaves the script as a draft in Scripts, marked as written by that app, in JavaScript or
  TypeScript (the app says which). A draft never runs:
  you open it, change what you like, and save it, or delete it. Only a saved script can run, and its plan
  is shown to you first, as always. At most 20 drafts wait at once.
