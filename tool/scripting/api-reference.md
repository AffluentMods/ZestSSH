# ZestSSH scripting API (5.0, step 2)

Written from lib/features/scripting/script_api.dart by test/features/scripting/script_api_reference_test.dart: do not edit by hand. Not reachable in the app yet.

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

## `zest.hosts.list({ query })`

The person's own hosts (Personal), as the MCP server's list_hosts gives them; a team's hosts are not offered yet.

- `query` (text, optional): Only hosts whose name, address, group or tags hold this text (any case).

Returns: An array of hosts: [{ id, name, address, port, user, protocol, group, tags }]; user and group may be null. Never a password, a key or a passphrase.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

## `zest.session.open(hostId)`

Connects to the host and opens a shell there, signed in as the app signs in to it (its key or password, the jump hosts on the way); a host's key that is new or changed, or a password that is not saved, is asked of the person. The script never gets the credentials. SSH hosts only for now.

- `hostId` (text): The id of one of the hosts zest.hosts.list gives.

Returns: A session object: { id, host: { id, name } } with the methods send, waitFor, read, run and close.

Reads only: no. Sends to a server: yes. May need the person's yes: yes. Since API version 1.

## `session.send(text)`

Types text into the session; or, given zest.secret('name'), the password saved in ZestSSH under that name, then Enter. A line (what is sent between two Enters) may be 4096 characters at most: a send that would make it longer is refused with code limit, in a dry run too.

- `text` (text, at most 4096 characters): What to type: an answer to a prompt (a command is run with run). Each line end in it is one Enter, and none is added at the end (end the text with "\n" for one).

Returns: { sent }: how many bytes were sent; { typed: true } for a zest.secret.

Reads only: no. Sends to a server: yes. May need the person's yes: yes. Since API version 1.

## `zest.secret(name)`

Names a password saved in ZestSSH, so that the script holds none: send(zest.secret('db')) types it, then Enter. It is typed only at a prompt the session shows, on a line that holds nothing sent and not entered yet: wait for the prompt first (waitFor), or the send is refused with code not_at_prompt. The person is asked the first time each run types it at that prompt, and the question shows the prompt; whether a name has a password saved is told (code no_secret) only after their yes. The script is given nothing of the line it is typed on: ******** stands there, up to the line's end, whatever the host printed. Wherever the host prints the password later, a read, a run's output and a waitFor are given ******** in its place, so that no wait finds it or a part of it (a host can still print it in another form). A run an AI app started types none: the call is refused (blocked).

- `name` (text, at most 255 characters): The name of a password saved in ZestSSH: a sign-in (a key) of yours with its password saved, by its name.

Returns: A secret for session.send to type. It holds the name, never the password, and is never text.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

## `session.waitFor(pattern, { timeoutMs })`

Waits until the session prints text that matches, across however many pieces it arrives in; looks only at what came after the last waitFor or run, as plain text (no colours, line ends as \n). On a timeout the session stays usable and nothing is taken from what it printed. A regular expression is matched in the script's own sandbox (under its limits and Stop); waits and runs on one session take their turns.

- `pattern` (text or RegExp): Text to find as it is, or a regular expression (/[$#] $/m), in what the session prints.
- `timeoutMs` (whole number, optional, 1 to 3600000): How long to wait before the call fails with code "timeout" (default 30000).

Returns: { match, groups, text }: the text that matched, its regular expression groups, and everything printed from where the last waitFor or run stopped up to the end of the match.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

## `session.read({ lines })`

Reads what the session printed last, without waiting and without moving where waitFor looks from.

- `lines` (whole number, optional, 1 to 2000): How many of the last lines to give (default 50).

Returns: Text: the last lines the session printed, as plain text.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

## `session.run(command, { timeoutMs })`

Types the command and Enter and waits for it to end. Needs a POSIX shell at a prompt (bash, zsh, sh): elsewhere use send and waitFor. A command with a character past ASCII is typed as a paste where the shell takes one (bash and zsh do at their prompt); where it does not, it is refused with code not_ascii, since a shell in the C locale can read such a character as other keys.

- `command` (text, at most 4096 characters): One line of shell, without its Enter.
- `timeoutMs` (whole number, optional, 1 to 3600000): How long to wait for the command to end before the call fails with code "timeout" (default 60000).

Returns: { output, exitCode }: what the command printed (without the line typed) and its exit status.

Reads only: no. Sends to a server: yes. May need the person's yes: yes. Since API version 1.

## `session.close()`

Closes the session. Every session a run opened is closed when the run ends, however it ends.

Returns: null.

Reads only: no. Sends to a server: no. May need the person's yes: no. Since API version 1.

## `zest.sleep(ms)`

Waits; the run's own time limit still holds.

- `ms` (whole number, 0 to 3600000): How long to wait, in milliseconds.

Returns: null, once the time has passed.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

## `zest.log(text)`

Notes a line in the run's record, which the person reads afterwards (console.log goes to the run's output instead).

- `text` (text): What to note.

Returns: null.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

## `zest.fail(message)`

Ends the run as failed, with the message in the run's record.

- `message` (text): Why the script stops.

Returns: Never returns: it throws a ZestFailure with the message, which ends the run as failed unless the script catches it.

Reads only: yes. Sends to a server: no. May need the person's yes: no. Since API version 1.

