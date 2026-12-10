import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/widgets/os_icon.dart';
import 'package:zestssh/database/daos/connections_dao.dart' show ConnectionWithDetails;
import 'package:zestssh/features/hosts/host_list_layout.dart' show hostsByIdProvider;
import 'package:zestssh/features/hosts/sign_in_username.dart' show savedHostUser;
import 'package:zestssh/features/mcp/command_host_parts.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/widgets/mcp_app_mark.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show McpCommandBox, mcpAppHeading, mcpAppSaysOf;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/host_row.dart' show HostGlyph;
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/host_address.dart' show hostWithPort;

/// The question an AI app (or ZestSSH's own AI) waits on (5.5): may it open a session, read a
/// terminal, run a command, read a script. One dialog for the four, read in the order who, what,
/// where:
///
///  * the head: the asker's mark ([McpCallerMark], chosen by the person's own name for the app,
///    never by what the app calls itself) and the question, which names the app by that name alone;
///    what the app says it is stands under it in a quiet line, only where it differs;
///  * where: the host in a box of its own, with its own icon as the host lists draw it and
///    user@address (a script by its name);
///  * a warning, where the dangerous command check flags the command or part of it is produced on
///    the host as it runs ([hostProducesPartOf]): before the command, never scrolled away under
///    it, and the main button in the warning colour;
///  * what allowing means, and for a command the command as it will be typed ([McpCommandBox]),
///    the parts the host fills in marked.
///
/// It keeps what the question always had: the main button is never focused as it opens, so Enter
/// allows nothing; Escape, the X and a click outside are no answer (taken as no); it closes by
/// itself when the question is taken back.
class McpQuestionDialog extends StatelessWidget {
  const McpQuestionDialog(this.request, {super.key});

  final McpRequest request;

  /// The dialog for [request]: true when allowed, false when refused, null when closed without an
  /// answer or taken back.
  static Future<bool?> show(BuildContext context, McpRequest request) =>
      ZestDialogShell.showQuestion<bool>(context, McpQuestionDialog(request), closeWhen: request.answer);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final r = request;
    final app = mcpAppHeading(l10n, r.caller);
    final says = mcpAppSaysOf(r.caller);
    final host = r.hostName;
    final (title, body, allow) = switch (r) {
      McpOpenRequest() => (l10n.mcpOpenTitle(app, host), l10n.mcpOpenBody, l10n.mcpOpenAllow),
      McpReadRequest() => (l10n.mcpReadTitle(app), l10n.mcpReadBody(host), l10n.mcpReadAllow),
      // (The host is named in its row, right above: the sentence does not say it again.)
      McpRunRequest() => (l10n.mcpRunTitle(app), l10n.mcpRunBodyHere, l10n.mcpRunAllow),
      McpReadScriptRequest(:final scriptName) =>
        (l10n.mcpReadScriptTitle(app, scriptName), l10n.mcpReadScriptWhole(app), l10n.mcpReadAllow),
      _ => throw ArgumentError('not a question of this dialog'),
    };
    final flagged = r is McpRunRequest && r.dangers.isNotEmpty;
    final hidden = r is McpRunRequest && hostProducesPartOf(r.command);
    final helper = TextStyle(fontFamily: 'GeistSans', fontSize: 12, height: 1.5, color: ZestTokens.textFaint);
    return ZestDialogShell(
      tone: flagged || hidden ? ZestDialogTone.warning : ZestDialogTone.neutral,
      title: title,
      maxWidth: 500,
      bodyKey: const ValueKey('mcp-question-body'),
      // Enter allows nothing: the main button is reached by a click or a deliberate Tab.
      autofocusPrimary: false,
      onClose: () => zestDialogPop(context),
      leading: McpCallerMark(r.caller, size: 44, name: app),
      titleNote: says == null
          ? null
          : Text(
              l10n.mcpSaysItIs(says),
              key: const ValueKey('mcp-question-says'),
              style: TextStyle(fontFamily: 'GeistSans', fontSize: 12, height: 1.4, color: AppColors.v3TextTertiary),
            ),
      // The main button in the warning colour while the question warns.
      primaryWarning: flagged || hidden,
      sheetButtonsBeside: true,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (r is McpReadScriptRequest)
            _Where(key: const ValueKey('mcp-question-script'), name: r.scriptName)
          else
            _Where(key: const ValueKey('mcp-question-host'), name: host, connectionId: r.connectionId),
          if (flagged || hidden) ...[
            const SizedBox(height: 12),
            // The warning before the sentence and the command: under a long command it was
            // scrolled away. One amber box, the only one the question has.
            ZestCallout([
              if (flagged) l10n.mcpRunDanger,
              if (hidden) l10n.mcpRunHidden(host),
            ].join('\n')),
          ],
          const SizedBox(height: 12),
          Text(body, style: helper),
          if (r is McpRunRequest) ...[
            const SizedBox(height: 8),
            McpCommandBox(r.command, filledBy: host),
          ],
        ],
      ),
      primaryAction: (label: allow, icon: null, onPressed: () => zestDialogPop(context, true)),
      secondaryAction: (label: l10n.mcpDeny, onPressed: () => zestDialogPop(context, false)),
    );
  }
}

/// Where a question is about, in a box of its own: the host with its own icon as the host lists
/// draw it ([HostGlyph]) and its name, and user@address beside it in the terminal's font (under it
/// where the box is narrow, a phone); a script by its name. The name and the address are shown as
/// they are, recording mode or not: they are what is being allowed.
///
/// A host the question gives no id for, or that the list does not hold (or cannot be read), has
/// the plain host icon and its name alone: the question is asked all the same.
class _Where extends ConsumerWidget {
  const _Where({super.key, required this.name, this.connectionId});

  final String name;

  /// The host's id; null for a script, or a host named only.
  final String? connectionId;

  static const double _glyph = 24;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final script = key == const ValueKey('mcp-question-script');
    ConnectionWithDetails? found;
    final id = connectionId;
    if (id != null) {
      try {
        found = ref.watch(hostsByIdProvider)[id];
      } catch (_) {
        // (The list cannot be read: the plain icon.)
      }
    }
    final host = found?.connection;
    final Widget glyph;
    if (script) {
      glyph = SizedBox(
        width: _glyph,
        height: _glyph,
        child: Icon(LucideIcons.fileCode, size: 18, color: AppColors.v3TextSecondary),
      );
    } else if (host != null) {
      glyph = HostGlyph(host: host, group: found?.group, size: _glyph);
    } else {
      glyph = const OsIcon(osId: null, size: _glyph, cornerRadius: _glyph / 4);
    }
    String? endpoint;
    if (host != null) {
      final user = savedHostUser(host, found?.identity?.username);
      final at = host.port == 22 ? host.host : hostWithPort(host.host, host.port);
      endpoint = user == null || user.isEmpty ? at : '$user@$at';
      if (endpoint == name) endpoint = null;
    }
    // A long name wraps; one longer than three lines is cut, and whole under the pointer.
    final nameText = Tooltip(
      message: name,
      excludeFromSemantics: true,
      waitDuration: const Duration(milliseconds: 600),
      child: Text(
        name,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: 'GeistSans',
          fontSize: 14,
          height: 1.35,
          fontWeight: FontWeight.w500,
          color: AppColors.v3TextPrimary,
        ),
      ),
    );
    final at = endpoint;
    final endpointText = at == null
        ? null
        : Directionality(
            // An address reads from the left in every language.
            textDirection: TextDirection.ltr,
            child: Text(
              at,
              key: const ValueKey('mcp-question-endpoint'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, height: 1.35, color: AppColors.v3TextTertiary),
            ),
          );
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: ZestTokens.surfaceSunken,
        borderRadius: BorderRadius.circular(ZestSizing.fieldRadius),
        border: Border.all(color: AppColors.v3BorderSubtle),
      ),
      child: LayoutBuilder(builder: (context, box) {
        // Beside the name where there is room for both, else under it.
        final beside = endpointText != null && box.maxWidth >= 380;
        return Row(
          children: [
            ExcludeSemantics(child: glyph),
            const SizedBox(width: 10),
            Expanded(
              child: beside || endpointText == null
                  ? nameText
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [nameText, const SizedBox(height: 1), endpointText],
                    ),
            ),
            if (beside) ...[
              const SizedBox(width: 12),
              ConstrainedBox(constraints: BoxConstraints(maxWidth: box.maxWidth * 0.45), child: endpointText),
            ],
          ],
        );
      }),
    );
  }
}
