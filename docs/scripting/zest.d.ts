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
