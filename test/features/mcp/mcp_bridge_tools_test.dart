import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_service.dart' show kMcpInstructions, mcpToolOf;
import 'package:zestssh/features/scripting/script_api.dart' show kMcpTools;

/// The Claude extension and plugin (tool/mcpb) carry a copy of the server's tool list and
/// instructions: what they show while ZestSSH is not running, so that an AI app still sees the
/// tools, and each call says ZestSSH is not answering. The copy must be the server's own, word for
/// word. Written again with ZEST_WRITE_MCPB_TOOLS=true.
const _copies = ['tool/mcpb/bundle/server/tools.json', 'tool/mcpb/plugin/server/tools.json'];

String mcpBridgeToolsJson() {
  final tools = [for (final t in kMcpTools) mcpToolOf(t, (_, _) async => const McpToolResult('')).toJson()];
  return '${const JsonEncoder.withIndent('  ').convert({
    'note': 'Written from lib/features/scripting/script_api.dart by test/features/mcp/mcp_bridge_tools_test.dart: '
        'do not edit by hand.',
    'serverName': 'ZestSSH',
    'instructions': kMcpInstructions,
    'tools': tools,
  })}\n';
}

void main() {
  test("the extension's copy of the tool list is the server's", () {
    final expected = mcpBridgeToolsJson();
    if (Platform.environment['ZEST_WRITE_MCPB_TOOLS'] == 'true') {
      for (final path in _copies) {
        File(path).writeAsStringSync(expected);
      }
    }
    for (final path in _copies) {
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: '$path is missing: run with ZEST_WRITE_MCPB_TOOLS=true');
      expect(file.readAsStringSync().replaceAll('\r\n', '\n'), expected,
          reason: '$path differs from the server: run with ZEST_WRITE_MCPB_TOOLS=true');
    }
  });
}
