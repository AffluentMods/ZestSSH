# ZestSSH Plugin Builder Reference (API v2)

Generated from `lib/features/plugins/plugin_schema.dart`. Do not edit by hand.

## The two files

- `manifest.json`: `id` (like `org.example.my-plugin`: lower case, at least three parts; `com.affluentlabs.*` is reserved), `name`, `version` (like `1.0.0`), `apiVersion` (2), `entry` (`main.js` or `main.ts`), `description`, `author`, `permissions` (each `{ "name", "reason" }`, the reason at least 10 letters, in plain words, shown to the person), and `domains` (exact names such as `api.example.com`, no wildcards) where it uses the network. Nothing else.
- `main.js` or `main.ts`: one file, plain JavaScript or TypeScript. There is no import, no `require`, no DOM, no `setTimeout`, no Node.js and no `fetch`: only the language and `zest`.

To try it: put both files in a ZIP file, not in a folder inside it, and choose **Plugins > Install local file**. At most 64 files and 4 MB.

## How it runs

- **Run** runs the whole file once, from its top. When it ends, the app shows the panel named `main`. Nothing runs in the background, and there is no panel without `await zest.panels.render("main", ...)`.
- When the person uses a button or an item of the panel, the file is run again from its top, and then the handler given to `zest.events.on("panel.action", ...)` is called with `{ actionId, payload }`. Nothing is left from the run before: keep what is needed in `zest.storage`. `zest.run.event` is `"panel.action"` in such a run and `null` after Run, so that work meant for Run is not done twice.
- Await every call. A call that is refused, not allowed or fails throws an Error whose message says why: catch it for each host, so that one host does not end the rest.
- A run has 2 seconds of its own time. Waiting for the person, a server or the network does not count.
- The person is asked before every command, so do all that is needed on a host in one readable command, and only read unless the plugin is for changing something.

## Permissions

All are off, and no host is chosen, until the person changes that. Declare only what is used.

- `hosts.read`: Can see names, addresses, ports, groups, and tags of hosts you explicitly add to its scope (never passwords or private keys).
- `commands.run`: HIGHEST RISK: Can run shell commands on scoped hosts. Remote commands can themselves read or send data over the network. Every command requires your approval.
- `terminal.read`: Can read text printed on terminals in its host scope, which may include sensitive command output.
- `network`: Can send HTTPS requests to the exact public domains listed in the manifest (private/local IPs and wildcards are always blocked).
- `hosts.write`: HIGHEST RISK: Can edit the name and notes of a scoped host, with per-change approval. Address, port, username, jump host, proxy, key, and host key trust fields are always refused.

## Calls

- `zest.panels.render(panelId: string, tree: PluginPanelNode): Promise<void>`: Shows a panel made of the building blocks. The app shows the panel named "main" when the run ends; render it again to replace it. No permission needed.
- `zest.storage.get(key: string): Promise<string | null>`: Reads a value from this plugin's isolated local KV store (5 MB cap). No permission needed.
- `zest.storage.set(key: string, value: string): Promise<void>`: Writes a value (max 256 KB) into this plugin's isolated local KV store. No permission needed.
- `zest.storage.delete(key: string): Promise<void>`: Deletes a key from this plugin's isolated local KV store. No permission needed.
- `zest.storage.list(): Promise<string[]>`: Lists all keys in this plugin's isolated local KV store. No permission needed.
- `zest.events.on(event: "panel.action", handler: (action: PluginPanelAction) => void | Promise<void>): void`: Sets what runs when a button or an item of the panel is used. The file is run again from its top for each one, then the handler is called: see zest.run.event. No permission needed.
- `zest.hosts.list(query?: string): Promise<ZestHost[]>`: Lists the hosts the person chose for this plugin. Empty until they choose some. Needs `hosts.read`.
- `zest.hosts.write(hostId: string, patch: HostPatch): Promise<void>`: Changes a host's name or notes, asking the person first. Needs `hosts.write`.
- `zest.commands.run(hostId: string, command: string): Promise<{ output: string; stderr: string; exitCode: number }>`: Runs one command on a host, asking the person first with the command shown. 15 seconds and 1 MiB of output at most. output is what it printed, stderr its errors; exitCode is -1 where there is none. Needs `commands.run`.
- `zest.terminal.sessions(): Promise<{ id: string; hostId: string; title: string }[]>`: Lists the terminals open now on the hosts the person chose. Needs `terminal.read`.
- `zest.terminal.read(hostId: string, sessionId: string, lines?: number): Promise<string>`: Reads the last lines of an open terminal, 100 unless said. Passwords and keys it recognises are taken out. Needs `terminal.read`.
- `zest.network.fetch(url: string, init?: { method?: string; headers?: Record<string, string>; body?: string }): Promise<{ status: number; body: string }>`: Makes an HTTPS request to a domain named in the manifest, and no other. A redirect to another server goes without your own headers, such as Authorization, and is refused for a request with a body. 15 seconds and 2 MiB at most. Needs `network`.

A host is `{ id, name, address, port, protocol, user, group }`, the group by its name. Commands run only on hosts whose `protocol` is `"ssh"`.

## Blocks

A panel is one block, `{ "type": ..., ... }`, usually a `section` with others in its `children`. Values are shown as text. Images and links to other sites are not shown, and a form must not ask for a password, a PIN or a key.

- `table`: A table. It scrolls sideways where it is wide. `columns: string[]; rows: string[][]; title?: string`.
- `list`: A list, each item with a second line, a badge and an action where given. `items: { title: string; subtitle?: string; badge?: string; actionId?: string }[]; title?: string. A tap sends the item as the payload`.
- `tree`: A tree, drawn open. `nodes: { label: string; children?: nodes }[]; title?: string`.
- `form`: Text fields and a button that sends them. `id: string; fields: { name: string; label: string; defaultValue?: string }[]; submitLabel: string; title?: string. Sends actionId "form:<id>" with { <name>: <text> } as the payload. Every field is a line of text`.
- `chart`: Bars, one for each value. `series: { label: string; value: number }[]; title?: string`.
- `stat_tiles`: A row of numbers with their names. `tiles: { label: string; value: string }[]`.
- `tabs`: Tabs, one block in each. `tabs: { label: string; content: block }[]; activeIndex?: number`.
- `section`: A titled group of blocks: what a panel usually starts with. `title: string; children: block[]; subtitle?: string`.
- `code`: Text in a fixed-width font, which can be selected. `text: string; title?: string`.
- `terminal_output`: Lines in a fixed-width font. Colour codes are not read. `lines: string[]; title?: string`.
- `diff`: One text before and after. `before: string; after: string; title?: string`.
- `timeline`: What happened when. `events: { time: string; text: string }[]; title?: string`.
- `progress`: A progress bar. `label: string; value?: number from 0 to 1; detail?: string`.
- `badge`: A short word in a colour. `text: string; tone?: "info" | "ok" | "warn" | "critical"`.
- `banner`: A notice, with a button where given. `message: string; tone?: "info" | "warn" | "critical"; actionLabel?: string; actionId?: string`.
- `dialog`: A question on a card in the panel. `title: string; message: string; confirmLabel: string; confirmAction: string, the actionId sent; cancelLabel?: string, which sends actionId "cancel"`.
- `empty_state`: What to say where there is nothing to show. `title: string; message: string; actionLabel?: string; actionId?: string`.
- `loading_state`: A spinner with a line of text. `message: string`.
- `error_state`: What went wrong, with a button where given. `message: string; retryLabel?: string; retryAction?: string, the actionId sent`.

## A whole plugin

```json
{
  "id": "org.example.kernel-versions",
  "name": "Kernel versions",
  "version": "1.0.0",
  "apiVersion": 2,
  "entry": "main.js",
  "description": "Shows which kernel each of your servers runs.",
  "author": "Example",
  "permissions": [
    { "name": "hosts.read", "reason": "Know the names of the servers you chose." },
    { "name": "commands.run", "reason": "Ask each server for its kernel with uname." }
  ],
  "domains": []
}
```

```js
async function check() {
  const hosts = (await zest.hosts.list()).filter((h) => h.protocol === 'ssh');
  if (hosts.length === 0) {
    await zest.panels.render('main', {
      type: 'empty_state',
      title: 'No servers chosen',
      message: 'Choose the servers under Host access, then run it again.',
    });
    return;
  }
  const rows = [];
  for (const host of hosts) {
    try {
      const result = await zest.commands.run(host.id, 'uname -sr');
      rows.push([host.name, result.exitCode === 0 ? result.output.trim() : result.stderr.trim()]);
    } catch (error) {
      rows.push([host.name, error.message]);
    }
  }
  await zest.panels.render('main', {
    type: 'section',
    title: 'Kernel versions',
    children: [
      { type: 'table', columns: ['Server', 'Kernel'], rows },
      { type: 'banner', message: 'All of them were asked.', actionLabel: 'Check again', actionId: 'again' },
    ],
  });
}

zest.events.on('panel.action', async (action) => {
  if (action.actionId === 'again') await check();
});

if (zest.run.event === null) await check();
```

## Types (`zest-plugin.d.ts`)

```ts
// Generated from lib/features/plugins/plugin_schema.dart (API v2). Do not edit by hand.

export type PluginPermission =
  | 'hosts.read'
  | 'commands.run'
  | 'terminal.read'
  | 'network'
  | 'hosts.write'
;

export type PluginBlockType =
  | 'table'
  | 'list'
  | 'tree'
  | 'form'
  | 'chart'
  | 'stat_tiles'
  | 'tabs'
  | 'section'
  | 'code'
  | 'terminal_output'
  | 'diff'
  | 'timeline'
  | 'progress'
  | 'badge'
  | 'banner'
  | 'dialog'
  | 'empty_state'
  | 'loading_state'
  | 'error_state'
;

export interface PluginPanelAction { actionId: string; payload: Record<string, unknown>; }

export interface PluginPanelNode {
  type: PluginBlockType;
  [prop: string]: unknown;
}

export interface ZestHost {
  id: string; name: string; address: string; port: number; protocol: string; user: string; group: string | null;
}

export interface HostPatch { name?: string; notes?: string; }

declare const zest: {
  readonly run: {
    /** null when the person chose Run; "panel.action" when a button of the panel started this run. */
    readonly event: "panel.action" | null;
  };
  readonly panels: {
    /** Shows a panel made of the building blocks. The app shows the panel named "main" when the run ends; render it again to replace it. */
    render(panelId: string, tree: PluginPanelNode): Promise<void>;
  };
  readonly storage: {
    /** Reads a value from this plugin's isolated local KV store (5 MB cap). */
    get(key: string): Promise<string | null>;
    /** Writes a value (max 256 KB) into this plugin's isolated local KV store. */
    set(key: string, value: string): Promise<void>;
    /** Deletes a key from this plugin's isolated local KV store. */
    delete(key: string): Promise<void>;
    /** Lists all keys in this plugin's isolated local KV store. */
    list(): Promise<string[]>;
  };
  readonly events: {
    /** Sets what runs when a button or an item of the panel is used. The file is run again from its top for each one, then the handler is called: see zest.run.event. */
    on(event: "panel.action", handler: (action: PluginPanelAction) => void | Promise<void>): void;
  };
  readonly hosts: {
    /** Lists the hosts the person chose for this plugin. Empty until they choose some. [Requires permission: hosts.read] */
    list(query?: string): Promise<ZestHost[]>;
    /** Changes a host's name or notes, asking the person first. [Requires permission: hosts.write] */
    write(hostId: string, patch: HostPatch): Promise<void>;
  };
  readonly commands: {
    /** Runs one command on a host, asking the person first with the command shown. 15 seconds and 1 MiB of output at most. output is what it printed, stderr its errors; exitCode is -1 where there is none. [Requires permission: commands.run] */
    run(hostId: string, command: string): Promise<{ output: string; stderr: string; exitCode: number }>;
  };
  readonly terminal: {
    /** Lists the terminals open now on the hosts the person chose. [Requires permission: terminal.read] */
    sessions(): Promise<{ id: string; hostId: string; title: string }[]>;
    /** Reads the last lines of an open terminal, 100 unless said. Passwords and keys it recognises are taken out. [Requires permission: terminal.read] */
    read(hostId: string, sessionId: string, lines?: number): Promise<string>;
  };
  readonly network: {
    /** Makes an HTTPS request to a domain named in the manifest, and no other. A redirect to another server goes without your own headers, such as Authorization, and is refused for a request with a body. 15 seconds and 2 MiB at most. [Requires permission: network] */
    fetch(url: string, init?: { method?: string; headers?: Record<string, string>; body?: string }): Promise<{ status: number; body: string }>;
  };
};
```
