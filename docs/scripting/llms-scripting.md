<!-- Draft section for docs.zestssh.com/llms.txt (5.0, steps 4.5 and 5), to be moved there. -->

## Scripts (ZestSSH 5.0)

- A ZestSSH script is JavaScript (QuickJS-ng, ES2023, top-level await) with one global, `zest`: list
  the person's saved hosts, open a session on one (signed in as ZestSSH signs in; the script never sees
  a password or key), type, wait for text, read, run a command and get its output and exit status,
  close, sleep, log, fail. No file system, network, processes or modules. Every call is in the
  scripting reference on docs.zestssh.com.
- A script may be TypeScript instead: a line `// zest-language: typescript` among its first lines (none:
  JavaScript). TypeScript is accepted type-only: its types are taken out before it runs (each turned into
  blanks, so errors keep their lines and columns), nothing is compiled or type-checked. Not supported, and
  refused with the line: enum, a namespace with code, constructor parameter properties, import x =
  require(), export =, decorators, JSX. The API's types are zest.d.ts (docs.zestssh.com, scripting
  reference); a script imports nothing, zest is a global.
- Before every run the person sees its plan, from a dry run that connects to nothing: the hosts it
  opens and each command it runs. They choose Run or Cancel. The run is held to that plan: anything off
  it, and any command the dangerous command check flags, is asked of the person; a No types nothing.
  A line (what is sent between two Enters) may be 4,096 characters at most (code limit), so the check
  and the question read it whole. Every run keeps a record that never holds a password.
- Scripts can be a step of a workflow. Run with nobody there (a schedule, a link, another app), such a
  step runs only on hosts whose key allows unattended runs, and anything off its approved plan (a line
  it does not type, or its lines in another order) is refused; so is any command the dangerous command check flags, unless the person ticked "Let these
  run when nobody is there" when they approved the plan.
- The person's own AI app can use ZestSSH through MCP (Settings > AI > MCP server, on this computer only, with
  an access token): list hosts, list and open sessions, read a session's output, run a command. Opening a
  host is asked once per host, reading once per session, and every command every time.
- Through MCP the person's AI app can also list their scripts (list_scripts: names and descriptions,
  never a script's text) and run one (run_script). Every run shows its plan on the person's device first
  and only their Run starts it; nothing the AI app sends approves it. While it runs, the person is asked
  before the first session on each host and before every command. The AI app gets back what the script
  printed and how it ended.
- read_script gives a script's whole text as it is and its language, nothing masked (asked once per script
  and its text, again after an edit); list_scripts gives each script's language. propose_script takes
  language (javascript, the default, or typescript) and leaves a
  script the AI app wrote as a draft, marked as its own: a draft never runs until the person saves it on
  the Scripts page (Automation > Scripts on a computer, More > Scripts on a phone or tablet), where it
  says which app proposed it (the name the app gave itself), and then runs only with its plan shown.
- When the person saves a script with a line that looks like a password, ZestSSH notes it and suggests
  zest.secret instead (a help, not a guarantee).
- A script needs no password written in it, and should have none: s.send(zest.secret("name")) types a
  password the person saved in ZestSSH (one of their keys with its password saved, by its name), then
  Enter. ZestSSH types it itself, so the script never has it. It is typed only at a prompt, on a line that
  holds nothing sent and not entered yet: waitFor the prompt first, or it is refused (code not_at_prompt).
  The person is asked the first time each run types it at that prompt (the question shows the prompt);
  whether a name has a password saved (code no_secret) is told only after their yes. The line it is typed
  on reads ******** to the script, and wherever the host prints it later a read or a waitFor gets ********
  in its place (a host can print it in another form). A run an AI app started (run_script) types none: the call is refused (blocked), since
  what the host prints back goes to the app.
- The person chooses which of their hosts each AI app may use (Settings > AI > MCP server), and a script reaches
  only its own hosts (by default the hosts its plan names). A host outside is never listed and is refused
  with the code out_of_scope before anyone is asked. A new AI app reaches no host until the person chooses.
- The scripting API is versioned (now version 1). A script says the version it was written for on a line
  `// zest-api: N` near its top (none: 1); a call of a later version is refused it (code newer_api), and a
  script of a version the app does not know does not run. MCP's server info gives the version
  (zestsshApiVersion).
- Keeping and running scripts needs ZestSSH Squeezed; scripts sync on every plan.
