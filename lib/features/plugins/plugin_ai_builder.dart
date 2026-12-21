import 'dart:convert';

import 'package:zestssh/features/plugins/plugin_checker.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';

/// Generated plugin draft ready for human inspection, static checks, and optional sideloading (B15).
class AiPluginDraft {
  const AiPluginDraft({
    required this.manifestJson,
    required this.entrySource,
    required this.checkReport,
    required this.systemPrompt,
  });

  final String manifestJson;
  final String entrySource;
  final PluginCheckReport checkReport;
  final String systemPrompt;

  /// True only when [PluginChecker] passed with zero errors.
  bool get readyToInstall => checkReport.passed;
}

/// Callback that invokes an AI model with `(systemPrompt, userGoal)` and returns raw text containing
/// `manifest.json` and `main.js` fenced blocks (or JSON with `manifest` and `mainJs`).
typedef AiPluginGeneratorFn = Future<String> Function(String systemPrompt, String userGoal);

/// Guided in-app AI Plugin Builder (6.0 plan item B15).
///
/// Every generated draft MUST pass [PluginChecker.checkFiles] before the user is allowed to
/// preview or sideload it. Community namespace restrictions, banned APIs (`eval`, remote images,
/// `known_hosts` edits), and undeclared permissions are strictly blocked; exfiltration pairs and
/// highest-risk permissions are surfaced explicitly.
class PluginAiBuilder {
  PluginAiBuilder({this.generator});

  final AiPluginGeneratorFn? generator;

  /// Generates a draft from [goal] (using [generator] if provided, else a deterministic offline
  /// compliant scaffold) and validates it through [PluginChecker].
  Future<AiPluginDraft> buildDraft({
    required String goal,
    required String pluginId,
    required String name,
    String author = 'Local Author',
    List<PluginPermission> requestedPermissions = const [],
    List<String> allowedDomains = const [],
  }) async {
    final systemPrompt = generateAiBuilderPrompt();
    if (generator != null) {
      final raw = await generator!(systemPrompt, goal);
      final parsed = _extractFilesFromAiOutput(raw);
      if (parsed != null) {
        final report = PluginChecker.checkFiles(
          manifestJson: parsed.$1,
          entrySource: parsed.$2,
          allowOfficialNamespace: false,
        );
        return AiPluginDraft(
          manifestJson: parsed.$1,
          entrySource: parsed.$2,
          checkReport: report,
          systemPrompt: systemPrompt,
        );
      }
    }

    // Deterministic offline scaffold that strictly respects the requested permissions & schema.
    final safeId = _sanitizePluginId(pluginId);
    final manifestMap = <String, Object?>{
      'id': safeId,
      'name': name.trim().isEmpty ? 'Custom Plugin' : name.trim(),
      'version': '0.1.0',
      'apiVersion': kPluginApiVersion,
      'author': author.trim().isEmpty ? 'Local Author' : author.trim(),
      'description': goal.trim().isEmpty ? 'Custom ZestSSH plugin' : goal.trim(),
      'entry': 'main.js',
      'permissions': [
        for (final p in requestedPermissions)
          {
            'name': p.id,
            'reason': 'Requested by plugin author for: ${p.title}.',
          },
      ],
      if (requestedPermissions.contains(PluginPermission.network)) 'domains': allowedDomains,
    };
    final manifestJson = const JsonEncoder.withIndent('  ').convert(manifestMap);
    final entrySource = _buildScaffoldJs(
      name: manifestMap['name']! as String,
      goal: manifestMap['description']! as String,
      permissions: requestedPermissions.toSet(),
      domains: allowedDomains,
    );
    final report = PluginChecker.checkFiles(
      manifestJson: manifestJson,
      entrySource: entrySource,
      allowOfficialNamespace: false,
    );
    return AiPluginDraft(
      manifestJson: manifestJson,
      entrySource: entrySource,
      checkReport: report,
      systemPrompt: systemPrompt,
    );
  }

  /// Validates arbitrary user-edited `manifest.json` + `main.js` before install.
  static PluginCheckReport validateDraft({
    required String manifestJson,
    required String entrySource,
  }) =>
      PluginChecker.checkFiles(
        manifestJson: manifestJson,
        entrySource: entrySource,
        allowOfficialNamespace: false,
      );

  static String _sanitizePluginId(String raw) {
    final lower = raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9.-]'), '-');
    final stripped = lower.startsWith('com.affluentlabs.')
        ? 'local.custom.${lower.substring('com.affluentlabs.'.length)}'
        : lower;
    final parts = stripped.split('.').where((p) => p.isNotEmpty).toList();
    if (parts.length >= 3) return parts.join('.');
    if (parts.length == 2) return 'local.${parts[0]}.${parts[1]}';
    if (parts.length == 1) return 'local.custom.${parts[0]}';
    return 'local.custom.plugin';
  }

  static (String, String)? _extractFilesFromAiOutput(String raw) {
    final trimmed = raw.trim();
    // 1. JSON envelope: {"manifest": {...}|"...", "mainJs": "..."}
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          final m = decoded['manifest'];
          final js = decoded['mainJs'] ?? decoded['main.js'];
          if (m != null && js is String) {
            final manifestStr = m is String ? m : const JsonEncoder.withIndent('  ').convert(m);
            return (manifestStr, js);
          }
        }
      } catch (_) {}
    }
    // 2. Markdown fenced blocks: ```json ... ``` and ```js/javascript ... ```
    final jsonMatch = RegExp(r'```json\s*\n([\s\S]*?)```', caseSensitive: false).firstMatch(raw);
    final jsMatch = RegExp(r'```(?:js|javascript)\s*\n([\s\S]*?)```', caseSensitive: false).firstMatch(raw);
    if (jsonMatch != null && jsMatch != null) {
      return (jsonMatch.group(1)!.trim(), jsMatch.group(1)!.trim());
    }
    return null;
  }

  static String _buildScaffoldJs({
    required String name,
    required String goal,
    required Set<PluginPermission> permissions,
    required List<String> domains,
  }) {
    final escapedName = jsonEncode(name);
    final escapedGoal = jsonEncode(goal);
    final buf = StringBuffer()
      ..writeln('// Auto-generated ZestSSH Plugin API v$kPluginApiVersion draft.')
      ..writeln('function renderPanel(status) {')
      ..writeln('  return {')
      ..writeln('    type: "section",')
      ..writeln('    title: $escapedName,')
      ..writeln('    subtitle: $escapedGoal,')
      ..writeln('    children: [')
      ..writeln('      { type: "badge", text: status || "Ready", tone: "info" },')
      ..writeln('      { type: "banner", tone: "info", message: $escapedGoal, actionLabel: "Run Action", actionId: "run" },')
      ..writeln('    ],')
      ..writeln('  };')
      ..writeln('}')
      ..writeln('')
      ..writeln('zest.events.on("action", async function (payload) {')
      ..writeln('  if (payload && payload.actionId === "run") {');
    if (permissions.contains(PluginPermission.hostsRead)) {
      buf.writeln('    const hosts = (await zest.hosts.list()) || [];');
      buf.writeln('    await zest.panels.render("main", renderPanel("Hosts visible: " + hosts.length));');
    } else if (permissions.contains(PluginPermission.network) && domains.isNotEmpty) {
      buf.writeln('    const res = await zest.network.fetch("https://${domains.first}/");');
      buf.writeln('    await zest.panels.render("main", renderPanel("HTTP " + String((res && res.status) || 0)));');
    } else {
      buf.writeln('    const count = Number((await zest.storage.get("runs")) || "0") + 1;');
      buf.writeln('    await zest.storage.set("runs", String(count));');
      buf.writeln('    await zest.panels.render("main", renderPanel("Runs: " + count));');
    }
    buf
      ..writeln('    return;')
      ..writeln('  }')
      ..writeln('  await zest.panels.render("main", renderPanel("Idle"));')
      ..writeln('});')
      ..writeln('')
      ..writeln('await zest.panels.render("main", renderPanel("Ready"));')
      ..writeln('"ok";');
    return buf.toString();
  }
}
