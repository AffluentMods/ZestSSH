/// The in-app AI's tools (5.0): the MCP server's tools ([kMcpTools]), told to the model in its
/// provider's form, and each call answered by the same handler an AI app's call over MCP is
/// ([McpTools], through [runMcpTool]), for the caller [McpCaller.inApp] ("ZestSSH AI").
///
/// There is no second permission system: what an AI app may do over MCP is what the in-app AI may do.
/// Its questions are the same questions in the same line ([askMcp]); its hosts are the scope the
/// person set for "ZestSSH AI" (none until they do); team hosts and hidden spaces are refused as for
/// any AI app; a lock takes every question back; and what it did is in the one activity log under its
/// name. Nothing the model writes decides any of that: it is all held in [McpTools] before anything
/// is asked or done.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_service.dart' show McpTools;
import 'package:zestssh/features/scripting/script_api.dart' show kMcpTools, ScriptMcpAsks;

/// The in-app AI's own set of the MCP tools: what the person allowed it (reading a session, opening
/// a host, reading a script) lasts as long as this set, which a new conversation, a lock or the end
/// of the database puts away.
final aiMcpToolsProvider = Provider<McpTools>((ref) {
  final tools = McpTools(ref);
  ref.onDispose(tools.close);
  return tools;
});

/// The tools as the model is told of them: their names, what each does and its arguments' schema,
/// in [kMcpTools]'s order (the same bytes every request, so a provider's cache keeps them).
final List<AiToolSpec> kAiToolSpecs = List.unmodifiable([
  for (final t in kMcpTools) AiToolSpec(name: t.name, description: t.about, inputSchema: t.inputSchema),
]);

/// Whether the tool [name] sends what a session or a script holds to the provider, once the person
/// allows it (what the panel's notice is about, before the first such call).
bool aiToolReads(String name) {
  final tool = kMcpTools.where((t) => t.name == name).firstOrNull;
  if (tool == null) return false;
  return switch (tool.asks) {
    ScriptMcpAsks.onceASession || ScriptMcpAsks.everyTime || ScriptMcpAsks.planThenEveryCall || ScriptMcpAsks.onceAScript =>
      true,
    _ => false,
  };
}

/// What is wrong with [input] for the tool [name] ([kMcpTools]' schema: an object of the listed
/// properties, the required ones there, strings and whole numbers in their bounds, nothing else), or
/// null where it fits. A call whose input does not fit is not run: the model reads why.
String? aiToolInputProblem(String name, Map<String, Object?>? input) {
  final tool = kMcpTools.where((t) => t.name == name).firstOrNull;
  if (tool == null) return 'There is no tool named "$name".';
  if (input == null) return 'The arguments are not a JSON object.';
  final params = {for (final p in tool.params) p.name: p};
  for (final key in input.keys) {
    if (!params.containsKey(key)) return 'Unknown argument "$key".';
  }
  for (final p in tool.params) {
    final v = input[p.name];
    if (v == null) {
      if (p.required) return '"${p.name}" is required.';
      continue;
    }
    final schema = p.jsonSchema;
    switch (schema['type']) {
      case 'string':
        if (v is! String) return '"${p.name}" must be a string.';
        final max = schema['maxLength'];
        if (max is int && v.length > max) return '"${p.name}" is longer than $max characters.';
      case 'integer':
        if (v is! num || v != v.roundToDouble()) return '"${p.name}" must be a whole number.';
        final min = schema['minimum'];
        final max = schema['maximum'];
        if (min is int && v < min) return '"${p.name}" must be at least $min.';
        if (max is int && v > max) return '"${p.name}" must be at most $max.';
    }
  }
  return null;
}

/// Runs the model's [call] through [tools] for [caller], or says why it is not run (its input does
/// not fit the tool's schema). The same handler, questions and refusals as a call over MCP.
Future<McpToolResult> runAiTool(McpTools tools, AiToolCall call, McpCaller caller) async {
  final problem = call.inputProblem ?? aiToolInputProblem(call.name, call.input);
  if (problem != null) return McpToolResult.error('Not run: $problem Nothing was asked or done.');
  final tool = tools.all().where((t) => t.name == call.name).firstOrNull;
  if (tool == null) return McpToolResult.error('Not run: there is no tool named "${call.name}".');
  return runMcpTool(tool, call.input!, caller);
}
