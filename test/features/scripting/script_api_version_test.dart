import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';

/// The versioned scripting API (5.0, step 5.6): a script says the version it was written for (none: 1);
/// a call of a later version is refused it, saying which; a version this app does not know does not
/// run; every version shipped keeps working. MCP's server info and the reference say the version.
void main() {
  const timeout = Duration(seconds: 20);

  test('the version a script says: none is 1; a line among its first; what is not a version is none', () {
    expect(scriptApiVersionOf("zest.log('hi')"), 1);
    expect(scriptApiVersionOf("// zest-api: 2\nzest.log('hi')"), 2);
    expect(scriptApiVersionOf("'use strict';\r\n//zest-api:3\r\n"), 3);
    expect(scriptApiVersionOf('// zest-api: two'), isNull);
    expect(scriptApiVersionOf('// zest-api: 0'), isNull);
    expect(scriptApiVersionOf('${'\n' * kScriptApiVersionLines}// zest-api: 9'), 1, reason: 'past its first lines');
  });

  test('a script of version 1 behaves as before once a call of version 2 is added: that call is refused it, '
      'naming the version; the rest answers as it did', () async {
    // zest.sleep taken as a call version 2 added, in an app that knows version 2.
    final runner = ScriptRunner(apiVersion: 2, sinceOf: (c) => c.name == 'sleep' ? 2 : c.since);
    const source = '''
zest.log('before');
let code = 'ran';
try { await zest.sleep(10); } catch (e) { code = e.code + ': ' + e.message; }
code''';
    final host = FakeScriptHost({'log': (_) => null, 'sleep': (_) => null});
    final v1 = await runner.start(source, host, timeout: timeout).done;
    expect(v1.status, ScriptRunStatus.ok, reason: '${v1.error}');
    expect(v1.value, startsWith('newer_api: zest.sleep(ms) came in version 2'));
    expect(v1.value, contains('put "// zest-api: 2" at its top'));
    expect([for (final c in host.calls) c.$1], ['log'], reason: 'the version 1 call as before; the other never reached the host');

    final v2 = await runner.start('// zest-api: 2\n$source', FakeScriptHost({'log': (_) => null, 'sleep': (_) => null}), timeout: timeout).done;
    expect(v2.value, 'ran');
  });

  test('a script of a version this ZestSSH does not know does not run: it needs a newer ZestSSH', () async {
    final host = FakeScriptHost({'log': (_) => null});
    final printed = <String>[];
    final r = await ScriptRunner()
        .start("// zest-api: ${kScriptApiVersion + 1}\nzest.log('x')", host, timeout: timeout, onOutput: printed.add)
        .done;
    expect(r.status, ScriptRunStatus.refused);
    expect(r.error!.message, contains('needs a newer ZestSSH'));
    expect(host.calls, isEmpty);
    expect(printed, isEmpty);
    final bad = await ScriptRunner().start('// zest-api: soon\n1', FakeScriptHost(), timeout: timeout).done;
    expect(bad.status, ScriptRunStatus.refused);
    expect(bad.error!.message, contains('does not say a version'));
  });

  test("MCP's server info names the API version; the reference says each call's", () async {
    final protocol = McpProtocol(
        serverName: 'ZestSSH', serverVersion: '5.0.0', instructions: '', tools: () => const [], apiVersion: kScriptApiVersion);
    final res = await protocol.handle(
      'POST',
      const {'mcp-protocol-version': '2025-11-25'},
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-11-25', 'capabilities': {}, 'clientInfo': {'name': 'test', 'version': '1'}},
      }),
      newSessionId: () => 's',
    );
    final info = ((jsonDecode(res.body!) as Map)['result'] as Map)['serverInfo'] as Map;
    expect(info['zestsshApiVersion'], kScriptApiVersion);
    final reference = File('docs/scripting/api-reference.md').readAsStringSync();
    expect(reference, contains('This is version $kScriptApiVersion of the API'));
    expect('Since API version'.allMatches(reference).length, kScriptApi.where((c) => c.forScripts).length);
  });
}
