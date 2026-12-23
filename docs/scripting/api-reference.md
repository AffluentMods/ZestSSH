# ZestSSH scripting and AI apps: reference

<!-- Written from lib/features/scripting/script_api.dart by test/features/scripting/script_api_reference_test.dart: do not edit by hand. -->

ZestSSH 5.0 runs scripts: JavaScript that signs in to your saved hosts and types and runs commands there, each run shown to you as a plan first. The first part of this page is what a script can call; the second, the tools an AI app on your computer gets when you let it use ZestSSH.

This is version 1 of the API. A script says the version it was written for on a line `// zest-api: N` among its first lines (none: version 1). Every version keeps working: a call of a later version than the script's is refused (code `newer_api`), and a script of a version this ZestSSH does not know yet does not run.

## Scripts

A script is JavaScript (QuickJS-ng, ES2023 and later: promises, async and await, top-level await; strict mode). It gets the language and the global `zest` below, and nothing else: no file system, no network, no processes, no timers, no modules. `console.log` (and info, warn, error, debug) writes to the run's own output. The value of the script's last expression is the run's value.

A script may be TypeScript instead: it says so on a line `// zest-language: typescript` among its first lines (none: JavaScript). Its types are taken out before it runs, each turned into blanks, so every line and column of an error is where it was written; nothing is compiled. What TypeScript would have to write code for does not run, and the error says where: `enum`, a `namespace` that holds code, constructor parameter properties (`constructor(private x)`), `import x = require()`, `export =`, decorators, and JSX. The API's types are in zest.d.ts (written from this table, below in the documentation and in the app); a script needs no import of them.

Every call returns a promise (await it), except `zest.fail`, which throws, and `zest.secret`, which gives a secret for send at once. A call the app refuses or that fails rejects with an Error named `ZestError` that has a `code`: unknown_call, bad_argument, unknown_host, unknown_session, not_supported, closed, timeout, connect_failed, busy, limit, stopped, blocked, refused, not_in_plan, not_ascii, no_secret, not_at_prompt, secret, failed (or the app's ZS code where it has one for the situation). connect_failed's message names the kind of failure (auth_failed, host_key_not_accepted, cancelled, timeout, refused...), never what the server said; where a terminal shows one of the app's codes for the same failure (a security key that did not sign, for one), the error also has it as `zsCode` ("ZS-" and four digits, as in the app's list of error codes). No error, and no value, ever holds a password, a key, a passphrase or a token.

Limits of a run: 64 MB of memory, 1 MB of stack, the time limit the app gives it, Stop from outside; a script of at most 1 MB; 64 calls waiting at once; 256 KB of output. A run that goes past one ends with a result that says which, and where in the script.

Flags of each call: reads only (changes nothing anywhere), sends to a server, may need the person's yes (what it sends can change a server). A dry run opens nothing and sends nothing, and lists what the script would have done, in order, with the host of each. Its answers look as a real session's do: a wait finds its text at once, a command prints nothing and ends with 0, a sleep waits (10 seconds in all at most).

Before a run, the person reads its dry run's plan (the hosts it connects to, each with its address, what it types and runs, or that it sends nothing) and says Run or Cancel. The run is held to that plan: a host it opens, or a send or run it types, that the plan did not show is asked about, and where the plan sent nothing, whatever would send is refused with code not_in_plan. What send and run would type is asked about again where the dangerous command check flags it (with what the line holds already, from sends before its Enter), and so is a send that holds editing keys or other control characters; send is for answering prompts, run for commands. A run an AI app started asks before every command and before the first session on each host, and its caller cannot turn that off; a run the person started asks before every command where they asked for that. A No rejects that call with code refused, nothing is typed, and the script may go on; a question nobody answers in 2 minutes is a No. Stop, the end of the run and ZestSSH locking answer a waiting question No; a locked ZestSSH starts no run, and refuses every call of one with code blocked.

Every run keeps a record: when it started and ended, the script's SHA-256, each call in order with its host, what was typed (kept only where the shell echoed it back, so never a password typed at a prompt, and never what looks like it carries a secret), each answer's size and outcome, the questions asked and their answers, the zest.log lines, and how the run ended.

```js
const [web] = await zest.hosts.list({ query: "web" });
const s = await zest.session.open(web.id);
await s.waitFor(/[$#] $/m);
const { output, exitCode } = await s.run("uptime");
if (exitCode !== 0) zest.fail("uptime failed");
await s.close();
output.trim()
```

### `zest.hosts.list({ query })`

The person's own hosts (Personal), as the MCP server's list_hosts gives them; a team's hosts are not offered yet.

- `query` (text, optional): Only hosts whose name, address, group or tags hold this text (any case).

Returns: An array of hosts: [{ id, name, address, port, user, protocol, group, tags }]; user and group may be null. Never a password, a key or a passphrase.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

### `zest.session.open(hostId)`

Connects to the host and opens a shell there, signed in as the app signs in to it (its key or password, the jump hosts on the way); a host's key that is new or changed, or a password that is not saved, is asked of the person. The script never gets the credentials. SSH hosts only for now.

- `hostId` (text): The id of one of the hosts zest.hosts.list gives.

Returns: A session object: { id, host: { id, name } } with the methods send, waitFor, read, run and close.

Reads only: no. Sends to a server: yes. May need the person's yes: yes. Since API version 1.

### `session.send(text)`

Types text into the session; or, given zest.secret('name'), the password saved in ZestSSH under that name, then Enter. A line (what is sent between two Enters) may be 4096 characters at most: a send that would make it longer is refused with code limit, in a dry run too.

- `text` (text, at most 4096 characters): What to type: an answer to a prompt (a command is run with run). Each line end in it is one Enter, and none is added at the end (end the text with "\n" for one).

Returns: { sent }: how many bytes were sent; { typed: true } for a zest.secret.

Reads only: no. Sends to a server: yes. May need the person's yes: yes. Since API version 1.

### `zest.secret(name)`

Names a password saved in ZestSSH, so that the script holds none: send(zest.secret('db')) types it, then Enter. It is typed only at a prompt the session shows, on a line that holds nothing sent and not entered yet: wait for the prompt first (waitFor), or the send is refused with code not_at_prompt. The person is asked the first time each run types it at that prompt, and the question shows the prompt; whether a name has a password saved is told (code no_secret) only after their yes. The script is given nothing of the line it is typed on: ******** stands there, up to the line's end, whatever the host printed. Wherever the host prints the password later, a read, a run's output and a waitFor are given ******** in its place, so that no wait finds it or a part of it (a host can still print it in another form). A run an AI app started types none: the call is refused (blocked).

- `name` (text, at most 255 characters): The name of a password saved in ZestSSH: a sign-in (a key) of yours with its password saved, by its name.

Returns: A secret for session.send to type. It holds the name, never the password, and is never text.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

### `session.waitFor(pattern, { timeoutMs })`

Waits until the session prints text that matches, across however many pieces it arrives in; looks only at what came after the last waitFor or run, as plain text (no colours, line ends as \n). On a timeout the session stays usable and nothing is taken from what it printed. A regular expression is matched in the script's own sandbox (under its limits and Stop); waits and runs on one session take their turns.

- `pattern` (text or RegExp): Text to find as it is, or a regular expression (/[$#] $/m), in what the session prints.
- `timeoutMs` (whole number, optional, 1 to 3600000): How long to wait before the call fails with code "timeout" (default 30000).

Returns: { match, groups, text }: the text that matched, its regular expression groups, and everything printed from where the last waitFor or run stopped up to the end of the match.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

### `session.read({ lines })`

Reads what the session printed last, without waiting and without moving where waitFor looks from.

- `lines` (whole number, optional, 1 to 2000): How many of the last lines to give (default 50).

Returns: Text: the last lines the session printed, as plain text.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

### `session.run(command, { timeoutMs })`

Types the command and Enter and waits for it to end. Needs a POSIX shell at a prompt (bash, zsh, sh): elsewhere use send and waitFor. A command with a character past ASCII is typed as a paste where the shell takes one (bash and zsh do at their prompt); where it does not, it is refused with code not_ascii, since a shell in the C locale can read such a character as other keys.

- `command` (text, at most 4096 characters): One line of shell, without its Enter.
- `timeoutMs` (whole number, optional, 1 to 3600000): How long to wait for the command to end before the call fails with code "timeout" (default 60000).

Returns: { output, exitCode }: what the command printed (without the line typed) and its exit status.

Reads only: no. Sends to a server: yes. May need the person's yes: yes. Since API version 1.

### `session.close()`

Closes the session. Every session a run opened is closed when the run ends, however it ends.

Returns: null.

Reads only: no. Sends to a server: no. May need the person's yes: no. Since API version 1.

### `zest.sleep(ms)`

Waits; the run's own time limit still holds.

- `ms` (whole number, 0 to 3600000): How long to wait, in milliseconds.

Returns: null, once the time has passed.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

### `zest.log(text)`

Notes a line in the run's record, which the person reads afterwards (console.log goes to the run's output instead).

- `text` (text): What to note.

Returns: null.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

### `zest.fail(message)`

Ends the run as failed, with the message in the run's record.

- `message` (text): Why the script stops.

Returns: Never returns: it throws a ZestFailure with the message, which ends the run as failed unless the script catches it.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

### TypeScript: zest.d.ts

The calls above as TypeScript declarations, for a script that says `// zest-language: typescript` and for the editor or AI app that writes it: keep it beside the script as zest.d.ts. The Scripts page gives it to copy, beside the language.

```ts
// zest.d.ts: the ZestSSH scripting API, version 1, as TypeScript declarations.
// Written from lib/features/scripting/script_api.dart by test/features/scripting/script_api_reference_test.dart: do not edit by hand.
// For a TypeScript script (a line "// zest-language: typescript" near its top) and the editor or AI app
// that writes one: keep this file beside the script. A script imports nothing: zest is a global.

/** One of your own saved hosts, as zest.hosts.list gives it: never a password, a key or a passphrase. */
interface ZestHost {
  id: string;
  name: string;
  address: string;
  port: number;
  user: string | null;
  protocol: string;
  group: string | null;
  tags: string[];
}

/** A password saved in ZestSSH, by its name (zest.secret): session.send types it. It is never text. */
interface ZestSecret {
  readonly __zestSecret: never;
}

/** What a call the app refuses, or that fails, rejects with: code is one of the reference's. */
interface ZestError extends Error {
  name: 'ZestError';
  code: string;
  zsCode?: string;
}

/** A shell on one of your hosts, as zest.session.open gives it. */
interface ZestSession {
  readonly id: string;
  readonly host: { readonly id: string; readonly name: string };
  /** Types text into the session; or, given zest.secret('name'), the password saved in ZestSSH under that name, then Enter. A line (what is sent between two Enters) may be 4096 characters at most: a send that would make it longer is refused with code limit, in a dry run too. */
  send(text: string | ZestSecret): Promise<{ sent: number } | { typed: true }>;
  /** Waits until the session prints text that matches, across however many pieces it arrives in; looks only at what came after the last waitFor or run, as plain text (no colours, line ends as \n). On a timeout the session stays usable and nothing is taken from what it printed. A regular expression is matched in the script's own sandbox (under its limits and Stop); waits and runs on one session take their turns. */
  waitFor(pattern: string | RegExp, options?: { timeoutMs?: number }): Promise<{ match: string; groups: (string | null)[]; text: string }>;
  /** Reads what the session printed last, without waiting and without moving where waitFor looks from. */
  read(options?: { lines?: number }): Promise<string>;
  /** Types the command and Enter and waits for it to end. Needs a POSIX shell at a prompt (bash, zsh, sh): elsewhere use send and waitFor. A command with a character past ASCII is typed as a paste where the shell takes one (bash and zsh do at their prompt); where it does not, it is refused with code not_ascii, since a shell in the C locale can read such a character as other keys. */
  run(command: string, options?: { timeoutMs?: number }): Promise<{ output: string; exitCode: number }>;
  /** Closes the session. Every session a run opened is closed when the run ends, however it ends. */
  close(): Promise<null>;
}

/** The scripting API: the one global a script gets beside the language and console. */
declare const zest: {
  readonly hosts: {
    /** The person's own hosts (Personal), as the MCP server's list_hosts gives them; a team's hosts are not offered yet. */
    list(options?: { query?: string }): Promise<ZestHost[]>;
  };
  readonly session: {
    /** Connects to the host and opens a shell there, signed in as the app signs in to it (its key or password, the jump hosts on the way); a host's key that is new or changed, or a password that is not saved, is asked of the person. The script never gets the credentials. SSH hosts only for now. */
    open(hostId: string): Promise<ZestSession>;
  };
  /** Names a password saved in ZestSSH, so that the script holds none: send(zest.secret('db')) types it, then Enter. It is typed only at a prompt the session shows, on a line that holds nothing sent and not entered yet: wait for the prompt first (waitFor), or the send is refused with code not_at_prompt. The person is asked the first time each run types it at that prompt, and the question shows the prompt; whether a name has a password saved is told (code no_secret) only after their yes. The script is given nothing of the line it is typed on: ******** stands there, up to the line's end, whatever the host printed. Wherever the host prints the password later, a read, a run's output and a waitFor are given ******** in its place, so that no wait finds it or a part of it (a host can still print it in another form). A run an AI app started types none: the call is refused (blocked). */
  secret(name: string): ZestSecret;
  /** Waits; the run's own time limit still holds. */
  sleep(ms: number): Promise<null>;
  /** Notes a line in the run's record, which the person reads afterwards (console.log goes to the run's output instead). */
  log(text: string): Promise<null>;
  /** Ends the run as failed, with the message in the run's record. */
  fail(message: string): never;
};
```

## AI apps (MCP)

With Settings > AI > MCP server > "Let AI apps use ZestSSH" on, ZestSSH serves these tools over MCP, at 127.0.0.1 on this computer only, to an AI app that sends its own access token: each AI app has a token of its own (Add an AI app), and Remove ends that app's access. The session tools work on the sessions you see, by their id; run_script runs one of your scripts, its plan shown to you first. What each app is allowed is kept only until ZestSSH locks, you turn AI apps off or you remove that app. A question nobody answers in 2 minutes is a No; at most 3 wait behind the one on screen.

### `list_hosts`: List hosts

Lists the SSH hosts in the person's own ZestSSH host list: id, name, address, port, user, protocol, group, tags, and whether a session is open. Optionally filtered by text in the name, address, group or tags. Never returns passwords or keys.

- `query` (text, optional): Only hosts whose name, address, group or tags contain this text.

Asks you: never. Reads only: yes. As a script calls it: `zest.hosts.list({ query })`.

### `list_sessions`: List open sessions

Lists the terminal sessions open in ZestSSH on the person's own hosts: session id, host id, host name, status (connecting, connected, disconnected, error) and when it started.

Asks you: never. Reads only: yes.

### `open_session`: Open a session

Opens a terminal session to a host (by its id from list_hosts) in ZestSSH, where the person can see it, or returns the session already open to it. The person allows opening each host once for this AI app, until ZestSSH locks, AI apps are turned off or the person removes this app (no answer in 2 minutes is no). Waits up to 30 seconds for it to connect; ZestSSH may ask the person something first (a host key, a password).

- `host_id` (text): The host's id, from list_hosts.

Asks you: once for each host and AI app. Reads only: no. As a script calls it: `zest.session.open(hostId)`.

### `read_output`: Read a session's output

Returns the last lines a session's terminal shows, scrollback included. The person is asked once per session to allow it.

- `session_id` (text): The session's id, from list_sessions or open_session.
- `lines` (whole number, optional, 1 to 2000): How many lines (default 100).

Asks you: once for each session and AI app. Reads only: yes. As a script calls it: `session.read({ lines })`.

### `run_command`: Run a command

Types one command line into a session's terminal and returns what it printed. The person must allow this exact command in ZestSSH first, every time; a refusal or no answer in 2 minutes means nothing was typed. Waits for the output to settle, up to wait_seconds. The person approves the exact text and cannot see what $NAME or $(...) become on the host, so send literal values, and read a value first with a command of its own.

- `session_id` (text): The session's id.
- `command` (text): One command line, no line breaks.
- `wait_seconds` (whole number, optional, 0 to 120): How long to wait for output (default 10).

Asks you: every time, for that exact command. Reads only: no. As a script calls it: `session.run(command, { timeoutMs })`.

### `list_scripts`: List scripts

Lists the scripts the person keeps in ZestSSH: id, name, description, its language (javascript or typescript), the hosts or group each says it is for, and how its last run on this computer ended. Never returns a script's text. Optionally filtered by text in the name or description.

- `query` (text, optional): Only scripts whose name or description contain this text.

Asks you: never. Reads only: yes.

### `run_script`: Run a script

Runs one of the person's scripts (by its id from list_scripts) on their own hosts and returns what it printed and how it ended (never the value its last line gave). ZestSSH first shows the person its plan (the hosts it opens and what it types, from a dry run that sends nothing), and only their Run starts it: nothing you send can approve it. While it runs, the person is asked before the first session on each host and before every command; a No, or no answer in 2 minutes, refuses that one. The run ends after 5 minutes at most. Needs ZestSSH Squeezed.

- `script_id` (text): The script's id, from list_scripts.

Asks you: every run: its plan, which only your Run starts, then before the first session on each host and before every command. Reads only: no.

### `read_script`: Read a script

Returns the whole text of one of the person's scripts (by its id from list_scripts), as it is, and its language (javascript or typescript): nothing in it is masked. The person is asked to allow it once per script, and again after it is edited.

- `script_id` (text): The script's id, from list_scripts.

Asks you: once for each script and AI app. Reads only: yes.

### `propose_script`: Propose a script

Leaves a script you wrote in the person's ZestSSH as a draft, marked as yours. A draft never runs: the person looks at it and saves it in Scripts, or deletes it, and only a saved script can be run (run_script, its plan shown to them first). The script is JavaScript, or TypeScript (language: typescript): types only, taken out before it runs, nothing compiled, so no enum, no namespace with code, no parameter properties, no import = require or export =, no decorators and no JSX; the API's types are zest.d.ts in the scripting reference. It has the global zest (the scripting reference in ZestSSH's documentation). Write no password in it: zest.secret('name') types one the person saved in ZestSSH, in a run the person starts (a run you start with run_script types none).

- `name` (text, at most 255 characters): What the script is called.
- `source` (text): The script, in its language.
- `language` (text, optional): javascript (the default) or typescript. A TypeScript script carries the line "// zest-language: typescript" near its top, which ZestSSH adds where it is not there.
- `description` (text, optional, at most 2000 characters): What it does, in a sentence or two.

Asks you: never. Reads only: no.

