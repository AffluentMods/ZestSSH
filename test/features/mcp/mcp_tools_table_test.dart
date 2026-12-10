import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_service.dart' show mcpToolOf;
import 'package:zestssh/features/scripting/script_api.dart';

/// The MCP server's tools come from the API's table (5.0, step 4: kMcpTools beside kScriptApi in
/// script_api.dart): each one of the API's calls as an AI app gets it, or the one only the app has
/// (list_sessions). What an AI app is given did not change when the list moved into the table: the
/// list below is the one 4.3 gives, word for word. (That McpTools gives the table's list, and that
/// each tool the table says asks still asks: mcp_tools_test.dart.)
void main() {
  // The tools/list of 4.3 (lib/features/mcp/mcp_service.dart before step 4), as McpTool.toJson
  // writes it.
  const before = [
    {
      'name': 'list_hosts',
      'title': 'List hosts',
      'description': "Lists the SSH hosts in the person's own ZestSSH host list: id, name, address, port, user, "
          'protocol, group, tags, and whether a session is open. Optionally filtered by text in the name, '
          'address, group or tags. Never returns passwords or keys.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': 'Only hosts whose name, address, group or tags contain this text.'},
        },
        'additionalProperties': false,
      },
      'hints': (readOnly: true, destructive: false, idempotent: true),
    },
    {
      'name': 'list_sessions',
      'title': 'List open sessions',
      'description': "Lists the terminal sessions open in ZestSSH on the person's own hosts: session id, host id, "
          'host name, status (connecting, connected, disconnected, error) and when it started.',
      'inputSchema': {'type': 'object', 'additionalProperties': false},
      'hints': (readOnly: true, destructive: false, idempotent: true),
    },
    {
      'name': 'open_session',
      'title': 'Open a session',
      'description': 'Opens a terminal session to a host (by its id from list_hosts) in ZestSSH, where the person '
          'can see it, or returns the session already open to it. The person allows opening each host once for '
          'this AI app, until ZestSSH locks, AI apps are turned off or the person removes this app (no answer in 2 '
          'minutes is no). Waits up to 30 seconds for it to connect; ZestSSH may ask the person something first (a '
          'host key, a password).',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'host_id': {'type': 'string', 'description': "The host's id, from list_hosts."},
        },
        'required': ['host_id'],
        'additionalProperties': false,
      },
      'hints': (readOnly: false, destructive: false, idempotent: false),
    },
    {
      'name': 'read_output',
      'title': "Read a session's output",
      'description': "Returns the last lines a session's terminal shows, scrollback included. The person is asked "
          'once per session to allow it.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'session_id': {'type': 'string', 'description': "The session's id, from list_sessions or open_session."},
          'lines': {'type': 'integer', 'minimum': 1, 'maximum': 2000, 'description': 'How many lines (default 100).'},
        },
        'required': ['session_id'],
        'additionalProperties': false,
      },
      'hints': (readOnly: true, destructive: false, idempotent: false),
    },
    {
      'name': 'run_command',
      'title': 'Run a command',
      'description': "Types one command line into a session's terminal and returns what it printed. The person "
          'must allow this exact command in ZestSSH first, every time; a refusal or no answer in 2 minutes '
          'means nothing was typed. Waits for the output to settle, up to wait_seconds. The person approves the '
          r'exact text and cannot see what $NAME or $(...) become on the host, so send literal values, and read a '
          'value first with a command of its own.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'session_id': {'type': 'string', 'description': "The session's id."},
          'command': {'type': 'string', 'description': 'One command line, no line breaks.'},
          'wait_seconds': {
            'type': 'integer',
            'minimum': 0,
            'maximum': 120,
            'description': 'How long to wait for output (default 10).',
          },
        },
        'required': ['session_id', 'command'],
        'additionalProperties': false,
      },
      'hints': (readOnly: false, destructive: true, idempotent: false),
    },
  ];

  test("the table's tools are 4.3's, word for word: names, titles, descriptions, arguments, hints", () {
    // Then 5.0's: the person's scripts (step 5; mcp_run_script_test.dart).
    expect([for (final t in kMcpTools.skip(before.length)) t.name], ['list_scripts', 'run_script', 'read_script', 'propose_script']);
    expect([
      for (final t in kMcpTools.take(before.length))
        {
          'name': t.name,
          'title': t.title,
          'description': t.about,
          'inputSchema': t.inputSchema,
          'hints': (readOnly: t.readsOnly, destructive: t.destructive, idempotent: t.idempotent),
        },
    ], before);
  });

  test("each tool is one of the API's calls, and asks the person where that call needs their yes", () {
    for (final t in kMcpTools) {
      final call = t.apiCall;
      if (t.call == null) {
        // The app's own: what is open on screen and the person's scripts, read with no question;
        // or a script run, its plan asked every run and then every host and command.
        if (t.name == 'run_script') {
          expect((t.readsOnly, t.destructive, t.asks), (false, true, ScriptMcpAsks.planThenEveryCall));
        } else if (t.name == 'read_script') {
          // A script's text is the person's own code: asked once for each script and app.
          expect((t.readsOnly, t.destructive, t.asks), (true, false, ScriptMcpAsks.onceAScript));
        } else if (t.name == 'propose_script') {
          // It writes a draft, which runs nowhere: nothing to ask.
          expect((t.readsOnly, t.destructive, t.asks), (false, false, ScriptMcpAsks.never));
        } else {
          expect((t.readsOnly, t.asks), (true, ScriptMcpAsks.never), reason: t.name);
        }
        continue;
      }
      expect(call, isNotNull, reason: '${t.name}: ${t.call} is in kScriptApi');
      expect(t.readsOnly, call!.readsOnly, reason: t.name);
      if (call.needsYes) expect(t.asks, isNot(ScriptMcpAsks.never), reason: t.name);
      // What types what an AI app wrote is asked every time, and hinted so.
      expect(t.destructive, call.name == 'session.run' || call.name == 'session.send', reason: t.name);
    }
    // Reading a terminal reads only, and still asks: it shows what it scrolled past, secrets too.
    final read = kMcpTools.singleWhere((t) => t.name == 'read_output');
    expect((read.readsOnly, read.asks), (true, ScriptMcpAsks.onceASession));
    expect({for (final t in kMcpTools) t.name}, hasLength(kMcpTools.length), reason: 'one tool a name');
  });

  test('every tool goes out with a title and its hints, as directories of AI apps review them', () {
    // What tools/list gives for each tool (McpTool.toJson): readOnlyHint where it changes nothing;
    // destructiveHint where it types or runs what an AI app chose (opening a session and leaving a
    // draft add, never change or remove); openWorldHint where it reaches a host or gives back what
    // one printed (the others work with what ZestSSH keeps on this computer).
    const expected = {
      'list_hosts': ('List hosts', true, false, true, false),
      'list_sessions': ('List open sessions', true, false, true, false),
      'open_session': ('Open a session', false, false, false, true),
      'read_output': ("Read a session's output", true, false, false, true),
      'run_command': ('Run a command', false, true, false, true),
      'list_scripts': ('List scripts', true, false, true, false),
      'run_script': ('Run a script', false, true, false, true),
      'read_script': ('Read a script', true, false, false, false),
      'propose_script': ('Propose a script', false, false, false, false),
    };
    final sent = {
      for (final t in kMcpTools)
        t.name: () {
          final json = mcpToolOf(t, (_, _) async => const McpToolResult('')).toJson();
          final a = json['annotations'] as Map;
          expect(a['title'], json['title'], reason: t.name);
          expect(json['title'], isA<String>().having((s) => s.isNotEmpty, 'not empty', isTrue), reason: t.name);
          return (
            a['title'] as String,
            a['readOnlyHint'] as bool,
            a['destructiveHint'] as bool,
            a['idempotentHint'] as bool,
            a['openWorldHint'] as bool,
          );
        }(),
    };
    expect(sent, expected);
    for (final t in kMcpTools) {
      // A tool that reads only is never also destructive.
      if (t.readsOnly) expect(t.destructive, isFalse, reason: t.name);
      expect(t.name.length, lessThanOrEqualTo(64), reason: t.name);
    }
  });
}
