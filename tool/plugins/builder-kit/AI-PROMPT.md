Build a ZestSSH 6.0 plugin (API v2) as two files: manifest.json and main.js (or main.ts).

Hard constraints:
- Manifest must include id (reverse-DNS, never com.affluentlabs.*), name, version (SemVer), apiVersion: 2, entry ("main.js" or "main.ts"), description, author, and permissions (each with a plain-English reason).
- Allowed Tier 1 permissions (request only what is strictly needed; all start OFF): hosts.read, commands.run, terminal.read, sftp.write, ports.manage, network, hosts.write, keys.manage.
- Allowed described-screen panel blocks (19 total): table, list, tree, form, chart, stat_tiles, tabs, section, code, terminal_output, diff, timeline, progress, badge, banner, dialog, empty_state, loading_state, error_state.
- Never use remote image URLs in panels, never request wildcards in domains, never store secrets in plugin storage, and never spoof system/auth dialogs.
- Allowed API calls: zest.panels.render, zest.storage.get, zest.storage.set, zest.storage.delete, zest.storage.list, zest.events.on, zest.commands.register, zest.settings.get, zest.hosts.list, zest.hosts.write, zest.commands.run, zest.terminal.read, zest.sftp.write, zest.ports.manage, zest.network.fetch, zest.keys.manage.
- Test locally with the ZestSSH Plugin Checker CLI before packaging as a .zestplugin ZIP archive.
