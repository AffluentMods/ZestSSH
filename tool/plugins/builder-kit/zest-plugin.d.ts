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
