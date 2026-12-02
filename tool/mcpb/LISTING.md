# ZestSSH in Claude's directory: listing, privacy policy, submission

## Where it can be listed (checked 25 Nov 2026)

Anthropic's directory no longer takes desktop extensions (`.mcpb`). Its submission page says: "desktop extension listings in the directory are deprecated, and the directory no longer accepts local servers packaged as MCP Bundles (MCPB). To distribute a local server through the directory, include it in a plugin." So:

- **The directory:** submit `tool/mcpb/plugin/` as a **Plugin bundle** at claude.ai/directory/manage, from a public GitHub repository. It runs the same bridge (`node ${CLAUDE_PLUGIN_ROOT}/server/index.js`) and asks for the token through `userConfig` (marked sensitive). People add it from claude.ai and use it in Claude Desktop, Cowork and Claude Code.
- **The `.mcpb`:** still installs in Claude Desktop with a double-click, and Team and Enterprise admins can allow it for their organization. Offer it as a download on zestssh.com and in the docs, in place of the `mcp-remote` lines the docs give for Claude Desktop today.

Sources: claude.com/docs/connectors/building/submission, claude.com/docs/connectors/building/mcpb, claude.com/docs/plugins/submit, claude.com/docs/plugins/pre-submission-checklist, code.claude.com/docs/en/plugins/manifest-reference, github.com/modelcontextprotocol/mcpb (MANIFEST.md, CLI.md).

## Listing text

**Name** (up to 100 characters): ZestSSH

**One-liner** (up to 200 characters):
Let Claude work with your SSH hosts through ZestSSH on your computer: list hosts and sessions, read output, and run only the commands you allow, one at a time.

**Description** (up to 2,000 characters):

> ZestSSH is an SSH client for Windows, macOS, Linux, iOS and Android. This plugin lets Claude use ZestSSH on your computer: it can list the hosts in your own host list and the sessions open in ZestSSH, open a session, read what a session shows, run a command there, and run or propose your ZestSSH scripts.
>
> You stay in charge, in ZestSSH's own window. Every command Claude wants to run is shown to you in full, with a warning for commands such as rm -rf or reboot, and runs only when you click Run it. Opening a host and reading a session are asked once each. A script shows you its plan first, and you start it. A question nobody answers within 2 minutes counts as no. You choose which of your hosts Claude may see; until you do, it sees none. Saved passwords and keys are never given out, and team hosts are not offered.
>
> What you need: ZestSSH on a computer (Windows, macOS or Linux) with Squeezed or a team seat, and Settings > AI apps > Let AI apps use ZestSSH turned on. Choose Add an AI app there and paste that app's token when Claude asks for it. AI apps in ZestSSH are a preview.
>
> Everything stays on your computer: the plugin's small program talks only to ZestSSH at 127.0.0.1 and sends nothing anywhere else.

**Categories:** Developer tools; Productivity (or the nearest the portal offers).

**What users need before they connect:** ZestSSH installed on the same computer (Windows, macOS or Linux; not phones or tablets), the Squeezed plan or a team seat, Settings > AI apps > Let AI apps use ZestSSH turned on, and the token from that page. Preview.

**Reads or writes:** both. Reads: the host list, open sessions, a session's output (once allowed), scripts. Writes: opens sessions and types commands (each command allowed by the person in ZestSSH), runs scripts (plan shown, started by the person), saves script drafts (never run until saved).

**Links:**
- Documentation: https://docs.zestssh.com/features/automation/ai-apps-mcp/ (needs a section on the plugin and the extension; see below)
- Privacy policy: https://zestssh.com/privacy (needs the section below)
- Support: https://zestssh.com/support, support@zestssh.com
- Terms: https://zestssh.com/terms
- Icon: `tool/mcpb/plugin/icon.png` (512 x 512, from the app icon)

**Data handling answers (portal):** reads personal data: the person's own host names, addresses and user names, and what their sessions print, only to hand them to the AI app the person is using; stores none (the plugin keeps nothing; ZestSSH keeps its own activity list on the computer); sends data to no service other than ZestSSH on 127.0.0.1; keeps no data; intended for people under 18: no (a tool for people who run servers; ZestSSH's terms set the minimum age at 13, the owner to confirm the answer).

## The tools and their annotations

Every tool has a title and its hints (from `lib/features/scripting/script_api.dart`, checked by `test/features/mcp/mcp_tools_table_test.dart`):

| Tool | Title | readOnlyHint | destructiveHint | idempotentHint | openWorldHint |
|---|---|---|---|---|---|
| list_hosts | List hosts | true | false | true | false |
| list_sessions | List open sessions | true | false | true | false |
| open_session | Open a session | false | false | false | true |
| read_output | Read a session's output | true | false | false | true |
| run_command | Run a command | false | true | false | true |
| list_scripts | List scripts | true | false | true | false |
| run_script | Run a script | false | true | false | true |
| read_script | Read a script | true | false | false | false |
| propose_script | Propose a script | false | false | false | false |

open_session and propose_script add (a session, a draft) and change or remove nothing, so they are not destructive; run_command and run_script run what an AI app chose and are. openWorldHint is true where a tool reaches a host or gives back what one printed.

## What the privacy policy must say

The directory rejects a local server without a complete privacy policy: it must cover data collection, usage and storage, third-party sharing, retention, and contact, at an HTTPS URL, and the plugin's README needs a "Privacy Policy" section (`plugin/README.md` has one). zestssh.com/privacy says nothing about AI apps or the Claude plugin yet. A section to add (the owner's wording to settle):

> **ZestSSH for Claude (the Claude plugin and desktop extension).** With AI apps turned on in ZestSSH (Settings > AI apps), the ZestSSH plugin for Claude runs a small program on your computer that passes Claude's requests to ZestSSH on the same computer (127.0.0.1) and ZestSSH's answers back.
> - *What it collects:* nothing. It keeps nothing on disk and sends nothing to us or to any other service. Its status lines go to Claude's own log on your computer and never contain your token.
> - *Your token:* you paste it into Claude, which keeps it in its secure storage; the program sends it only to ZestSSH on your computer.
> - *What Claude receives:* what you let a tool return, such as your host names, addresses and user names and what a command printed, becomes part of your conversation with Claude and goes to Anthropic, which handles it under its own privacy policy. Passwords and keys saved in ZestSSH are never given to an AI app.
> - *What ZestSSH keeps:* a list of what AI apps did (the app's name, the host, the command, not what the host printed), on your computer, shown in Settings > AI apps. It is not sent to us.
> - *Retention:* the plugin keeps nothing. ZestSSH's list stays until you delete ZestSSH's data. Uninstalling the plugin removes it and its settings from Claude.
> - *Contact:* support@zestssh.com.

Check before publishing it: the activity list is the Tree database's automation history (`mcp_*` entries). No sync code in `lib/` reads that table today, so it stays on the computer; if that changes, the line must say so.

## Steps for the owner to submit

1. Settled: the plugin and the desktop extension are MIT (LICENSE in tool/mcpb, plugin/ and bundle/); the privacy section below is approved. Still to choose: whether the plugin is submitted from the public repository (`AffluentMods/ZestSSH`, plugin path `tool/mcpb/plugin`) or a small repository of its own (simpler review: only the plugin's files).
2. Publish the privacy policy section above on zestssh.com/privacy, and a docs section on the plugin and the `.mcpb` (replacing the `mcp-remote` setup for Claude Desktop).
3. Export `tool/mcpb/plugin/` to the public repository (or the plugin's own), and run `claude plugin validate ./plugin` there.
4. At claude.ai/directory/manage: Submit new > Plugin bundle; Repository and plugin path; Validate; fix any finding marked Blocking; fill in the data handling and compliance steps with the answers above; Submit for review. A reviewer looks at a plugin that runs a program (this one runs `server/index.js`), so expect a hold for review, not an automatic listing.
5. Optional: put `dist/zestssh-<version>.mcpb` on zestssh.com/downloads for Claude Desktop users, signed with the company's code signing certificate (`npx mcpb sign`).

Nothing here was submitted, pushed or published.
