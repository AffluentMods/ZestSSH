import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugin_words.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart';

/// Callback fired when a user clicks an action or submits a form inside a plugin panel.
typedef PluginPanelActionCallback = void Function(String actionId, Map<String, Object?> payload);

/// A property that is a text, a number shown as one, null where it is not there.
String? _text(Object? value) => value == null ? null : '$value';

/// Renders any valid described-screen panel tree (all 19 building blocks from [kPluginPanelBlocks])
/// using ZestSSH's own design tokens (`ZestTokens`), strictly inside an anti-spoofing labelled
/// plugin container (6.0 plan item B3).
///
/// Rejects invalid trees, remote image URLs, and spoofed system auth dialog blocks via
/// [validatePluginPanelTree] before rendering.
class PluginPanelRenderer extends StatelessWidget {
  const PluginPanelRenderer({
    super.key,
    required this.pluginName,
    required this.trustTier,
    required this.tree,
    this.onAction,
  });

  final String pluginName;
  final PluginTrustTier trustTier;
  final Map<String, Object?> tree;
  final PluginPanelActionCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final errors = validatePluginPanelTree(tree);
    return Material(
      color: ZestTokens.surfaceBase,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Anti-spoofing header clearly identifying this surface as a plugin container (B1/B3).
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: ZestTokens.surfaceElevated,
              border: Border(bottom: BorderSide(color: ZestTokens.border)),
            ),
            child: Row(
              children: [
                Icon(LucideIcons.puzzle, size: 15, color: ZestTokens.brandInk),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Plugin: $pluginName',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                _tierPill(context, trustTier),
              ],
            ),
          ),
          // As tall as it is: the dialog around it scrolls.
          Padding(
            padding: const EdgeInsets.all(14),
            child: errors.isNotEmpty
                ? _renderErrorState({'message': 'The plugin made a panel that cannot be shown. ${errors.join(' ')}'})
                // A whole panel that is one section is no box in a box.
                : tree['type'] == 'section'
                    ? _renderSection(context, tree, boxed: false)
                    : _renderBlock(context, tree),
          ),
        ],
      ),
    );
  }

  Widget _tierPill(BuildContext context, PluginTrustTier tier) {
    final l10n = AppLocalizations.of(context);
    final color = switch (tier) {
      PluginTrustTier.official => ZestTokens.brandInk,
      PluginTrustTier.verified => ZestTokens.statusHealthy,
      PluginTrustTier.unverified => ZestTokens.statusWarning,
      PluginTrustTier.sideload => ZestTokens.statusCritical,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        l10n == null ? tier.label : tier.labelIn(l10n),
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }

  Widget _renderBlock(BuildContext context, Map<String, Object?> node) {
    final type = '${node['type']}';
    return switch (type) {
      'table' => _renderTable(node),
      'list' => _renderList(node),
      'tree' => _renderTree(node),
      // Another form is another set of fields: nothing typed in the last one goes along.
      'form' => _PluginFormBlock(
          key: ValueKey(jsonEncode([node['id'], node['fields']])),
          pluginName: pluginName,
          node: node,
          onAction: onAction,
        ),
      'chart' => _renderChart(node),
      'stat_tiles' => _renderStatTiles(node),
      'tabs' => _PluginTabsBlock(node: node, renderChild: (c) => _renderBlock(context, c)),
      'section' => _renderSection(context, node),
      'code' => _renderCode(node),
      'terminal_output' => _renderTerminalOutput(node),
      'diff' => _renderDiff(node),
      'timeline' => _renderTimeline(node),
      'progress' => _renderProgress(node),
      'badge' => Align(alignment: AlignmentDirectional.centerStart, child: _renderBadge(node)),
      'banner' => _renderBanner(node),
      'dialog' => _renderDialogCard(node),
      'empty_state' => _renderEmptyState(node),
      'loading_state' => _renderLoadingState(node),
      'error_state' => _renderErrorState(node),
      _ => _renderErrorState({'message': 'Unknown block "$type".'}),
    };
  }

  Widget _renderTable(Map<String, Object?> node) {
    final cols = [for (final c in (node['columns'] as List? ?? const [])) '$c'];
    final rows = [
      for (final r in (node['rows'] as List? ?? const []))
        if (r is List) [for (final cell in r) '$cell'],
    ];
    final title = _text(node['title']);
    return _card(
      title: title,
      // As wide as the panel, and scrolled sideways where it needs more.
      child: LayoutBuilder(builder: (_, c) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(constraints: BoxConstraints(minWidth: c.maxWidth), child: DataTable(
          horizontalMargin: 4,
          columnSpacing: 28,
          headingRowHeight: 36,
          dataRowMinHeight: 34,
          dataRowMaxHeight: 44,
          columns: [for (final c in cols) DataColumn(label: Text(c, style: TextStyle(color: ZestTokens.textPrimary, fontWeight: FontWeight.w600)))],
          rows: [
            for (final r in rows)
              DataRow(cells: [
                for (var i = 0; i < cols.length; i++)
                  DataCell(Text(i < r.length ? r[i] : '', style: TextStyle(color: ZestTokens.textSecondary))),
              ]),
          ],
        )),
      )),
    );
  }

  Widget _renderList(Map<String, Object?> node) {
    final items = (node['items'] as List? ?? const []);
    return _card(
      title: _text(node['title']),
      child: Column(
        children: [
          for (final item in items)
            if (item is Map)
              ListTile(
                dense: true,
                title: Text('${item['title'] ?? ''}', style: TextStyle(color: ZestTokens.textPrimary)),
                subtitle: item['subtitle'] != null
                    ? Text('${item['subtitle']}', style: TextStyle(color: ZestTokens.textSecondary))
                    : null,
                trailing: item['badge'] != null ? _renderBadge({'text': '${item['badge']}'}) : null,
                onTap: item['actionId'] != null
                    ? () => onAction?.call('${item['actionId']}', Map<String, Object?>.from(item))
                    : null,
              ),
        ],
      ),
    );
  }

  Widget _renderTree(Map<String, Object?> node) {
    Widget buildNode(Map item, int depth) {
      final children = item['children'] as List? ?? const [];
      return Padding(
        padding: EdgeInsets.only(left: depth * 16.0, top: 4, bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${item['label'] ?? ''}', style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13)),
            for (final c in children)
              if (c is Map) buildNode(c, depth + 1),
          ],
        ),
      );
    }

    final nodes = (node['nodes'] as List? ?? const []);
    return _card(
      title: _text(node['title']),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [for (final n in nodes) if (n is Map) buildNode(n, 0)],
      ),
    );
  }

  Widget _renderChart(Map<String, Object?> node) {
    final series = (node['series'] as List? ?? const []);
    var maxVal = 1.0;
    for (final pt in series) {
      if (pt is Map && pt['value'] is num) {
        final v = (pt['value'] as num).toDouble();
        if (v > maxVal) maxVal = v;
      }
    }
    return _card(
      title: _text(node['title']),
      child: Column(
        children: [
          for (final pt in series)
            if (pt is Map)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 110,
                      child: Text('${pt['label'] ?? ''}', style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12.5)),
                    ),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: (((pt['value'] as num?)?.toDouble() ?? 0) / maxVal).clamp(0.0, 1.0),
                        backgroundColor: ZestTokens.surfaceChip,
                        color: ZestTokens.brand,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${pt['value'] ?? 0}', style: TextStyle(color: ZestTokens.textPrimary, fontSize: 12.5)),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Widget _renderStatTiles(Map<String, Object?> node) {
    final tiles = (node['tiles'] as List? ?? const []);
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final tile in tiles)
          if (tile is Map)
            Container(
              width: 160,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ZestTokens.surfaceRaised,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ZestTokens.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${tile['label'] ?? ''}', style: TextStyle(fontSize: 12, color: ZestTokens.textSecondary)),
                  const SizedBox(height: 4),
                  Text('${tile['value'] ?? ''}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: ZestTokens.textPrimary)),
                ],
              ),
            ),
      ],
    );
  }

  Widget _renderSection(BuildContext context, Map<String, Object?> node, {bool boxed = true}) {
    final children = (node['children'] as List? ?? const []);
    return _card(
      boxed: boxed,
      title: '${node['title'] ?? ''}',
      subtitle: _text(node['subtitle']),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            if (children[i] is Map) _renderBlock(context, Map<String, Object?>.from(children[i] as Map)),
          ],
        ],
      ),
    );
  }

  Widget _renderCode(Map<String, Object?> node) => _card(
        title: _text(node['title']),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: ZestTokens.surfaceSunken,
            borderRadius: BorderRadius.circular(8),
          ),
          child: SelectableText(
            '${node['text'] ?? ''}',
            style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, color: ZestTokens.textPrimary),
          ),
        ),
      );

  Widget _renderTerminalOutput(Map<String, Object?> node) {
    final lines = [for (final l in (node['lines'] as List? ?? const [])) '$l'];
    return _renderCode({'title': node['title'], 'text': lines.join('\n')});
  }

  Widget _renderDiff(Map<String, Object?> node) => _card(
        title: _text(node['title']),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('- ${node['before'] ?? ''}', style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: ZestTokens.statusCritical)),
            const SizedBox(height: 4),
            Text('+ ${node['after'] ?? ''}', style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: Color(0xFF4CC38A))),
          ],
        ),
      );

  Widget _renderTimeline(Map<String, Object?> node) {
    final events = (node['events'] as List? ?? const []);
    return _card(
      title: _text(node['title']),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final ev in events)
            if (ev is Map)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${ev['time'] ?? ''}', style: TextStyle(fontSize: 12, color: ZestTokens.textMuted)),
                    const SizedBox(width: 10),
                    Expanded(child: Text('${ev['text'] ?? ''}', style: TextStyle(fontSize: 13, color: ZestTokens.textPrimary))),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Widget _renderProgress(Map<String, Object?> node) {
    final val = (node['value'] as num?)?.toDouble();
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${node['label'] ?? ''}', style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13)),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: val?.clamp(0.0, 1.0), color: ZestTokens.brand, backgroundColor: ZestTokens.surfaceChip),
          if (node['detail'] != null) ...[
            const SizedBox(height: 4),
            Text('${node['detail']}', style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12)),
          ],
        ],
      ),
    );
  }

  Widget _renderBadge(Map<String, Object?> node) {
    final tone = '${node['tone'] ?? 'info'}'.toLowerCase();
    final color = switch (tone) {
      'critical' || 'error' => ZestTokens.statusCritical,
      'warn' || 'warning' => ZestTokens.statusWarning,
      'ok' || 'success' => ZestTokens.statusHealthy,
      _ => ZestTokens.brandInk,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text('${node['text'] ?? ''}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
    );
  }

  Widget _renderBanner(Map<String, Object?> node) {
    final tone = '${node['tone'] ?? 'info'}'.toLowerCase();
    final color = tone == 'critical'
        ? ZestTokens.statusCritical
        : (tone == 'warn' ? ZestTokens.statusWarning : ZestTokens.brand);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Expanded(child: Text('${node['message'] ?? ''}', style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13))),
          if (node['actionLabel'] != null && node['actionId'] != null)
            ZestButton(
              label: '${node['actionLabel']}',
              variant: ZestButtonVariant.secondary,
              onPressed: () => onAction?.call('${node['actionId']}', const {}),
            ),
        ],
      ),
    );
  }

  Widget _renderDialogCard(Map<String, Object?> node) => _card(
        title: '${node['title'] ?? ''}',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${node['message'] ?? ''}', style: TextStyle(color: ZestTokens.textSecondary, fontSize: 13)),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (node['cancelLabel'] != null)
                  ZestButton(
                    label: '${node['cancelLabel']}',
                    variant: ZestButtonVariant.ghost,
                    onPressed: () => onAction?.call('cancel', const {}),
                  ),
                const SizedBox(width: 8),
                ZestButton(
                  label: '${node['confirmLabel'] ?? 'Confirm'}',
                  variant: ZestButtonVariant.primary,
                  onPressed: () => onAction?.call('${node['confirmAction'] ?? 'confirm'}', const {}),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _renderEmptyState(Map<String, Object?> node) => _card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Column(
            children: [
              Text('${node['title'] ?? ''}', style: TextStyle(color: ZestTokens.textPrimary, fontWeight: FontWeight.w600, fontSize: 15)),
              const SizedBox(height: 6),
              Text('${node['message'] ?? ''}', style: TextStyle(color: ZestTokens.textSecondary, fontSize: 13)),
              if (node['actionLabel'] != null && node['actionId'] != null) ...[
                const SizedBox(height: 12),
                ZestButton(
                  label: '${node['actionLabel']}',
                  variant: ZestButtonVariant.primary,
                  onPressed: () => onAction?.call('${node['actionId']}', const {}),
                ),
              ],
            ],
          ),
        ),
      );

  Widget _renderLoadingState(Map<String, Object?> node) => _card(
        child: Row(
          children: [
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 12),
            Expanded(child: Text('${node['message'] ?? 'Loading...'}', style: TextStyle(color: ZestTokens.textSecondary))),
          ],
        ),
      );

  Widget _renderErrorState(Map<String, Object?> node) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: ZestTokens.statusCritical.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: ZestTokens.statusCritical.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Icon(LucideIcons.alertTriangle, size: 18, color: ZestTokens.statusCritical),
            const SizedBox(width: 10),
            Expanded(child: Text('${node['message'] ?? 'Error'}', style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13))),
            if (node['retryLabel'] != null && node['retryAction'] != null)
              ZestButton(
                label: '${node['retryLabel']}',
                variant: ZestButtonVariant.secondary,
                onPressed: () => onAction?.call('${node['retryAction']}', const {}),
              ),
          ],
        ),
      );

  Widget _card({String? title, String? subtitle, bool boxed = true, required Widget child}) => Container(
        padding: boxed ? const EdgeInsets.all(12) : null,
        decoration: boxed
            ? BoxDecoration(
                color: ZestTokens.surfaceRaised,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ZestTokens.border),
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null && title.isNotEmpty) ...[
              Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
              if (subtitle != null && subtitle.isNotEmpty)
                Text(subtitle, style: TextStyle(fontSize: 12, color: ZestTokens.textSecondary)),
              const SizedBox(height: 8),
            ],
            child,
          ],
        ),
      );
}

class _PluginFormBlock extends StatefulWidget {
  const _PluginFormBlock({super.key, required this.pluginName, required this.node, this.onAction});
  final String pluginName;
  final Map<String, Object?> node;
  final PluginPanelActionCallback? onAction;

  @override
  State<_PluginFormBlock> createState() => _PluginFormBlockState();
}

class _PluginFormBlockState extends State<_PluginFormBlock> {
  final _controllers = <String, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    for (final f in (widget.node['fields'] as List? ?? const [])) {
      if (f is Map) {
        final name = '${f['name'] ?? ''}';
        if (name.isNotEmpty) {
          _controllers[name] = TextEditingController(text: '${f['defaultValue'] ?? ''}');
        }
      }
    }
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final fields = (widget.node['fields'] as List? ?? const []);
    final bannerText = l10n?.pluginsFormWarningBanner(widget.pluginName) ??
        'Plugin form (${widget.pluginName}) - never enter passwords, PINs, or ZestSSH unlock codes.';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: ZestTokens.surfaceRaised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ZestTokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: ZestTokens.surfaceSunken,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: ZestTokens.border),
            ),
            child: Row(
              children: [
                Icon(LucideIcons.shieldAlert, size: 14, color: ZestTokens.statusWarning),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    bannerText,
                    style: TextStyle(fontSize: 11.5, color: ZestTokens.textSecondary),
                  ),
                ),
              ],
            ),
          ),
          if (widget.node['title'] != null) ...[
            Text('${widget.node['title']}', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
            const SizedBox(height: 8),
          ],
          for (final f in fields)
            if (f is Map)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: ZestLabelled(label: '${f['label'] ?? f['name'] ?? ''}', child: TextField(
                  controller: _controllers['${f['name'] ?? ''}'],
                  decoration: const InputDecoration(),
                )),
              ),
          Align(
            alignment: Alignment.centerRight,
            child: ZestButton(
              label: '${widget.node['submitLabel'] ?? 'Submit'}',
              variant: ZestButtonVariant.primary,
              onPressed: () {
                final payload = <String, Object?>{
                  for (final e in _controllers.entries) e.key: e.value.text,
                };
                widget.onAction?.call('form:${widget.node['id']}', payload);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PluginTabsBlock extends StatefulWidget {
  const _PluginTabsBlock({required this.node, required this.renderChild});
  final Map<String, Object?> node;
  final Widget Function(Map<String, Object?>) renderChild;

  @override
  State<_PluginTabsBlock> createState() => _PluginTabsBlockState();
}

class _PluginTabsBlockState extends State<_PluginTabsBlock> {
  var _active = 0;

  @override
  void initState() {
    super.initState();
    _active = (widget.node['activeIndex'] as num?)?.toInt() ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [
      for (final t in (widget.node['tabs'] as List? ?? const []))
        if (t is Map) Map<String, Object?>.from(t),
    ];
    if (tabs.isEmpty) return const SizedBox.shrink();
    final idx = _active.clamp(0, tabs.length - 1);
    final content = tabs[idx]['content'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          children: [
            for (var i = 0; i < tabs.length; i++)
              ChoiceChip(
                label: Text('${tabs[i]['label'] ?? 'Tab ${i + 1}'}'),
                selected: i == idx,
                onSelected: (_) => setState(() => _active = i),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (content is Map) widget.renderChild(Map<String, Object?>.from(content)),
      ],
    );
  }
}
