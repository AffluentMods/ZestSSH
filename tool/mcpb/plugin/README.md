# ZestSSH for Claude

Let Claude use [ZestSSH](https://zestssh.com), the SSH client, on your own computer. Claude can list the hosts in your ZestSSH host list and the sessions open in ZestSSH, open a session, read what a session shows, run commands there, and run or propose your ZestSSH scripts. You stay in charge: every command is shown to you in ZestSSH's own window, in full, and runs only after you click **Run it**.

## What you need

- ZestSSH on Windows, macOS or Linux, with **Squeezed** (or a team seat, which has the full app). Phones and tablets do not have it.
- In ZestSSH, **Settings > AI apps > Let AI apps use ZestSSH** turned on. AI apps in ZestSSH are a preview.
- Node.js 18 or later on this computer (Claude Desktop includes it).

## Set it up

1. In ZestSSH, open **Settings > AI apps** and turn on **Let AI apps use ZestSSH**.
2. Choose **Add an AI app**, name it (for example Claude on this PC), and copy its token (it starts with `zmcp_`). Each AI app gets its own token; **Remove** ends it at once.
3. Install this plugin and paste the token when Claude asks for the **ZestSSH token**. Leave the port at 47390 unless you changed it in ZestSSH.
4. In ZestSSH, under **Settings > AI apps**, choose which of your hosts Claude may see. Until you do, Claude sees none.

## What Claude can do, and what you decide

| Tool | What it does | What you decide in ZestSSH |
|---|---|---|
| `list_hosts` | Lists the hosts of your own list that you let Claude see: name, address, port, user, protocol, group, tags. | Nothing to allow. Passwords and keys are never given out. |
| `list_sessions` | Lists the terminal sessions open in ZestSSH on those hosts. | Nothing to allow. |
| `open_session` | Opens a session to a host in ZestSSH, where you see it. | Asked once for each host. |
| `read_output` | Returns the last lines a session shows. | Asked once for each session. |
| `run_command` | Types one command into a session and returns what it printed. | Asked every time, with the command shown in full. |
| `list_scripts` | Lists your ZestSSH scripts (never their text). | Nothing to allow. |
| `run_script` | Runs one of your scripts. | You see its plan and start it; then each host and command is asked. |
| `read_script` | Returns a script's text. | Asked once for each script. |
| `propose_script` | Leaves a script Claude wrote as a draft. | A draft never runs until you save it. |

A question nobody answers in 2 minutes counts as no. Team hosts are not offered.

## How it works

This plugin runs one small program, `server/index.js` (Node.js, no dependencies), which Claude starts on your computer. It passes Claude's requests to ZestSSH's own MCP server at `http://127.0.0.1:<port>/mcp` on this computer, with your token, and passes ZestSSH's answers back. It connects to nothing else. When ZestSSH is not running, Claude still sees the tools, and each one answers that ZestSSH is not answering and what to do.

## Privacy Policy

This plugin collects no data. The program it runs keeps nothing on disk, writes no logs other than status lines to Claude's own MCP log (which never contain your token), and sends nothing to Affluent Labs or to any other service: it talks only to ZestSSH at 127.0.0.1 on your computer. Your token stays in Claude's secure storage and is sent only to ZestSSH on this computer.

What a tool returns (for example host names, addresses and what a command printed) becomes part of your conversation with Claude, which Anthropic handles under [its own privacy policy](https://www.anthropic.com/legal/privacy). ZestSSH keeps a list of what AI apps did on your computer (Settings > AI apps), which stays on your computer.

Full policy: [zestssh.com/privacy](https://zestssh.com/privacy). Questions: [support@zestssh.com](mailto:support@zestssh.com).

## Support

- Documentation: [docs.zestssh.com: AI apps (MCP)](https://docs.zestssh.com/features/automation/ai-apps-mcp/)
- Support: [zestssh.com/support](https://zestssh.com/support) or [support@zestssh.com](mailto:support@zestssh.com)

## License

MIT (see LICENSE). This plugin only; ZestSSH itself is GPL-3.0.

© 2026 Affluent Labs LLC. All rights reserved.
