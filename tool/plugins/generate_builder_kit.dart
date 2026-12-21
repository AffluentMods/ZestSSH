// Generates the AI-first Plugin Builder Kit reference files from the single source of truth
// in lib/features/plugins/plugin_schema.dart (6.0 plan items B6, B13).
//
// Run from the repository root:
//   dart run tool/plugins/generate_builder_kit.dart
import 'dart:io';

import 'package:zestssh/features/plugins/plugin_schema.dart';

void main() {
  final dir = Directory('tool/plugins/builder-kit');
  if (!dir.existsSync()) dir.createSync(recursive: true);

  final files = <String, String>{
    'ZESTSSH-PLUGIN-REFERENCE.md': generateAiBuilderReference(),
    'zest-plugin.d.ts': generatePluginTypeScriptDeclarations(),
    'plugin-schema.json': generatePluginJsonSchema(),
    'AI-PROMPT.md': generateAiBuilderPrompt(),
  };

  for (final entry in files.entries) {
    final file = File('${dir.path}${Platform.pathSeparator}${entry.key}');
    file.writeAsStringSync(entry.value);
    stdout.writeln('Wrote ${file.path} (${entry.value.length} chars)');
  }
}
