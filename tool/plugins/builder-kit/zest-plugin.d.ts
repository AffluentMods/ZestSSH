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
