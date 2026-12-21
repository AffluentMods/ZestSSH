# ZestSSH 6.0 Plugin Builder Reference (API v2)

Generated automatically from `lib/features/plugins/plugin_schema.dart`. Do not edit by hand.

## 1. Package Layout (.zestplugin)
- `manifest.json`: plugin id (reverse-DNS; `com.affluentlabs.*` reserved for Official), name, SemVer version, `apiVersion: 2`, `entry` (`main.js` or `main.ts`), `description`, `author`, `permissions` (each with plain-word `reason`), optional `domains` (exact HTTPS hostnames, no wildcards), `panels`, `commands`, `settings`.
- `main.js` or `main.ts`: runs in ZestSSH QuickJS-ng sandbox (64 MB RAM, 2,000 ms per-event CPU cap).
- Max archive size: 4 MB uncompressed, max 64 files. No symlinks, no `..`, no duplicate entries.

## 2. Permissions (Tier 1 - All OFF by default, local step-up required)

- `hosts.read` (Read scoped host list): Can see names, addresses, ports, groups, and tags of hosts you explicitly add to its scope (never passwords or private keys).
- `commands.run` (Run commands on scoped hosts): HIGHEST RISK: Can run shell commands on scoped hosts. Remote commands can themselves read or send data over the network. Every command requires your approval.
- `terminal.read` (Read terminal output): Can read text printed on terminals in its host scope, which may include sensitive command output.
- `sftp.write` (Write remote files over SFTP): Can upload, modify, or delete files on scoped hosts over SFTP. Every write requires your approval.
- `ports.manage` (Manage port forwards): Can open and close SSH port forwards on scoped hosts.
- `network` (Connect to declared HTTPS domains): Can send HTTPS requests to the exact public domains listed in the manifest (private/local IPs and wildcards are always blocked).
- `hosts.write` (Edit host entries): HIGHEST RISK: Can edit the name and notes of a scoped host, with per-change approval. Address, port, username, jump host, proxy, key, and host key trust fields are always refused.
- `keys.manage` (Install or rotate public SSH keys): HIGHEST RISK: Can add or remove public keys in authorized_keys on scoped hosts (never reads private keys). Every key change requires your explicit approval showing the key fingerprint and host.

## 3. Described-Screen Panel Blocks (19 blocks)

- `table`: Sortable/filterable data table with row actions. Required: `columns, rows`.
- `list`: Structured list of items with subtitle, badge, and tap action. Required: `items`.
- `tree`: Expandable hierarchical tree view. Required: `nodes`.
- `form`: Input form with text, toggle, and select fields submitting an action event. Required: `id, fields, submitLabel`.
- `chart`: Lightweight bar or sparkline metric chart. Required: `series`.
- `stat_tiles`: Row of KPI metric summary tiles. Required: `tiles`.
- `tabs`: Tabbed sub-views containing child blocks. Required: `tabs`.
- `section`: Titled container grouping child blocks. Required: `title, children`.
- `code`: Monospace syntax/snippet block with copy button. Required: `text`.
- `terminal_output`: Read-only ANSI/plain terminal output transcript. Required: `lines`.
- `diff`: Unified or side-by-side text diff block. Required: `before, after`.
- `timeline`: Chronological event timeline. Required: `events`.
- `progress`: Determinate or indeterminate progress bar with caption. Required: `label`.
- `badge`: Status badge pill (info, ok, warn, critical). Required: `text`.
- `banner`: Notice banner (info, warn, critical) with optional action. Required: `message`.
- `dialog`: In-panel confirmation card (never spoofs app/OS auth modal). Required: `title, message, confirmLabel, confirmAction`.
- `empty_state`: Empty placeholder with title, description, and optional action. Required: `title, message`.
- `loading_state`: Loading indicator with caption. Required: `message`.
- `error_state`: Error display with message and optional retry action. Required: `message`.

## 4. Plugin API v2 Calls

- `zest.panels.render` (`render(panelId: string, tree: PluginPanelNode): Promise<void>`): Renders a described-screen panel from the 19 allowed building blocks. (Tier 0 (default))
- `zest.storage.get` (`get(key: string): Promise<string | null>`): Reads a value from this plugin's isolated local KV store (5 MB cap). (Tier 0 (default))
- `zest.storage.set` (`set(key: string, value: string): Promise<void>`): Writes a value (max 256 KB) into this plugin's isolated local KV store. (Tier 0 (default))
- `zest.storage.delete` (`delete(key: string): Promise<void>`): Deletes a key from this plugin's isolated local KV store. (Tier 0 (default))
- `zest.storage.list` (`list(): Promise<string[]>`): Lists all keys in this plugin's isolated local KV store. (Tier 0 (default))
- `zest.events.on` (`on(event: PluginEventName, handler: (payload: unknown) => void): void`): Subscribes to panel action or lifecycle events (2,000 ms per-event CPU cap). (Tier 0 (default))
- `zest.commands.register` (`register(id: string, title: string, handler: () => void): void`): Registers a command palette entry declared in manifest.json. (Tier 0 (default))
- `zest.settings.get` (`get(key: string): Promise<unknown>`): Reads a plugin-declared setting value. (Tier 0 (default))
- `zest.hosts.list` (`list(query?: string): Promise<ZestHost[]>`): Lists hosts inside this plugin's granted HostScope. (Requires `hosts.read`)
- `zest.hosts.write` (`write(hostId: string, patch: HostPatch): Promise<void>`): Edits allowed host metadata (never host key pins or known_hosts). (Requires `hosts.write`)
- `zest.commands.run` (`run(hostId: string, command: string): Promise<{ output: string; exitCode: number }>`): Runs a shell command on a scoped host with per-action confirmation. (Requires `commands.run`)
- `zest.terminal.read` (`read(sessionId: string, lines?: number): Promise<string>`): Reads recent plain-text lines from a scoped terminal session. (Requires `terminal.read`)
- `zest.sftp.write` (`write(hostId: string, remotePath: string, content: string): Promise<void>`): Writes a remote file over SFTP on a scoped host with per-action approval. (Requires `sftp.write`)
- `zest.ports.manage` (`manage(hostId: string, spec: PortForwardSpec): Promise<void>`): Opens or closes a port forward on a scoped host. (Requires `ports.manage`)
- `zest.network.fetch` (`fetch(url: string, init?: { method?: string; headers?: Record<string, string>; body?: string }): Promise<{ status: number; body: string }>`): Makes an HTTPS request strictly to an exact declared domain (SSRF/rebind guarded). (Requires `network`)
- `zest.keys.manage` (`manage(hostId: string, action: KeyManageAction): Promise<{ backedUpPath?: string; ok: boolean }>`): Installs or removes public keys in authorized_keys with backup and per-key confirmation. (Requires `keys.manage`)

## 5. TypeScript Declarations (`zest-plugin.d.ts`)

```ts
// Generated from lib/features/plugins/plugin_schema.dart (API v2). Do not edit by hand.

export type PluginPermission =
  | 'hosts.read'
  | 'commands.run'
  | 'terminal.read'
  | 'sftp.write'
  | 'ports.manage'
  | 'network'
  | 'hosts.write'
  | 'keys.manage'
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

export type PluginEventName = "panel.action" | "plugin.start" | "plugin.stop";

export interface PluginPanelNode {
  type: PluginBlockType;
  [prop: string]: unknown;
}

export interface ZestHost {
  id: string; name: string; address: string; port: number; protocol: string; user: string | null; group: string | null; tags: string[];
}

export interface HostPatch { name?: string; notes?: string; }
export interface PortForwardSpec { kind: "local" | "remote" | "dynamic"; bindPort: number; remoteHost?: string; remotePort?: number; }
export interface KeyManageAction { op: "add" | "remove" | "rotate"; username: string; publicKey: string; fingerprint: string; }

declare const zest: {
  readonly panels: {
    /** Renders a described-screen panel from the 19 allowed building blocks. */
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
    /** Subscribes to panel action or lifecycle events (2,000 ms per-event CPU cap). */
    on(event: PluginEventName, handler: (payload: unknown) => void): void;
  };
  readonly commands: {
    /** Registers a command palette entry declared in manifest.json. */
    register(id: string, title: string, handler: () => void): void;
    /** Runs a shell command on a scoped host with per-action confirmation. [Requires permission: commands.run] */
    run(hostId: string, command: string): Promise<{ output: string; exitCode: number }>;
  };
  readonly settings: {
    /** Reads a plugin-declared setting value. */
    get(key: string): Promise<unknown>;
  };
  readonly hosts: {
    /** Lists hosts inside this plugin's granted HostScope. [Requires permission: hosts.read] */
    list(query?: string): Promise<ZestHost[]>;
    /** Edits allowed host metadata (never host key pins or known_hosts). [Requires permission: hosts.write] */
    write(hostId: string, patch: HostPatch): Promise<void>;
  };
  readonly terminal: {
    /** Reads recent plain-text lines from a scoped terminal session. [Requires permission: terminal.read] */
    read(sessionId: string, lines?: number): Promise<string>;
  };
  readonly sftp: {
    /** Writes a remote file over SFTP on a scoped host with per-action approval. [Requires permission: sftp.write] */
    write(hostId: string, remotePath: string, content: string): Promise<void>;
  };
  readonly ports: {
    /** Opens or closes a port forward on a scoped host. [Requires permission: ports.manage] */
    manage(hostId: string, spec: PortForwardSpec): Promise<void>;
  };
  readonly network: {
    /** Makes an HTTPS request strictly to an exact declared domain (SSRF/rebind guarded). [Requires permission: network] */
    fetch(url: string, init?: { method?: string; headers?: Record<string, string>; body?: string }): Promise<{ status: number; body: string }>;
  };
  readonly keys: {
    /** Installs or removes public keys in authorized_keys with backup and per-key confirmation. [Requires permission: keys.manage] */
    manage(hostId: string, action: KeyManageAction): Promise<{ backedUpPath?: string; ok: boolean }>;
  };
};
```
