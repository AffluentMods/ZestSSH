import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart';

/// Scripts to start from: each runs as it is once its host's name is changed.
enum ScriptTemplate { diskSpace, restartService, askSwitch }

extension ScriptTemplateWords on ScriptTemplate {
  String title(AppLocalizations l10n) => switch (this) {
        ScriptTemplate.diskSpace => l10n.scriptsTplDiskTitle,
        ScriptTemplate.restartService => l10n.scriptsTplServiceTitle,
        ScriptTemplate.askSwitch => l10n.scriptsTplSwitchTitle,
      };

  String body(AppLocalizations l10n) => switch (this) {
        ScriptTemplate.diskSpace => l10n.scriptsTplDiskBody,
        ScriptTemplate.restartService => l10n.scriptsTplServiceBody,
        ScriptTemplate.askSwitch => l10n.scriptsTplSwitchBody,
      };

  IconData get icon => switch (this) {
        ScriptTemplate.diskSpace => LucideIcons.hardDrive,
        ScriptTemplate.restartService => LucideIcons.refreshCw,
        ScriptTemplate.askSwitch => LucideIcons.network,
      };

  String get source => switch (this) {
        ScriptTemplate.diskSpace => '''// zest-api: 1
// How full the disk is, on every saved host that "web" matches. Change it to yours.

for (const host of await zest.hosts.list({ query: "web" })) {
  const s = await zest.session.open(host.id);
  const { output } = await s.run("df -h /");
  console.log(host.name);
  console.log(output);
  await s.close();
}
''',
        ScriptTemplate.restartService => '''// zest-api: 1
// Restarts a service on one host, then checks that it runs again. Change both names to yours.
// The account needs sudo without a password for it.

const service = "nginx";
const [host] = await zest.hosts.list({ query: "web-01" });
if (!host) zest.fail("No saved host matches web-01");

const s = await zest.session.open(host.id);
const restart = await s.run("sudo -n systemctl restart " + service);
if (restart.exitCode !== 0) zest.fail(restart.output);

const { output } = await s.run("systemctl is-active " + service);
await s.close();

if (output.trim() !== "active") zest.fail(service + " is " + output.trim());
console.log(service + " runs on " + host.name);
''',
        ScriptTemplate.askSwitch => '''$kPythonLine
# zest-api: 1
# Shows the version of a switch. Change switch-01 to the name of one you saved.

prompt = [">", "#"]

crt.Session.Connect("/SSH2 switch-01")
crt.Screen.Synchronous = True
crt.Screen.WaitForStrings(prompt, 10)

crt.Screen.Send("terminal length 0\\r")
crt.Screen.WaitForStrings(prompt, 10)

crt.Screen.Send("show version\\r")
print(crt.Screen.ReadString(prompt, 10))
''',
      };
}

/// What the Scripts page shows while no script is open: what a script is, a few to start from,
/// and the way in for VBScript. With no script yet ([alone]) it is the whole page and has New
/// script itself.
class ScriptStartPane extends StatelessWidget {
  const ScriptStartPane({
    super.key,
    required this.onTemplate,
    required this.onNew,
    required this.onConvert,
    this.alone = false,
  });

  final ValueChanged<ScriptTemplate> onTemplate;
  final VoidCallback onNew;
  final VoidCallback onConvert;
  final bool alone;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return LayoutBuilder(builder: (context, box) {
      final side = box.maxWidth >= 700 ? 40.0 : 16.0;
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(side, 28, side, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                l10n.scriptsStartTitle,
                style: TextStyle(
                    fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.2, height: 1.25, color: ZestTokens.textPrimary),
              ),
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Text(l10n.scriptsEmptyBody,
                  style: TextStyle(fontSize: 14, height: 1.5, color: ZestTokens.textSecondary)),
            ),
            if (alone) ...[
              const SizedBox(height: 20),
              ZestButton(
                key: const ValueKey('scripts-new'),
                label: l10n.scriptsNew,
                icon: LucideIcons.plus,
                variant: ZestButtonVariant.primary,
                onPressed: onNew,
              ),
            ],
            const SizedBox(height: 20),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Container(
                decoration: BoxDecoration(
                  color: ZestTokens.surfaceRaised,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: ZestTokens.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final t in ScriptTemplate.values) ...[
                      _StartRow(
                        key: ValueKey('scripts-template-${t.name}'),
                        icon: t.icon,
                        title: t.title(l10n),
                        body: t.body(l10n),
                        language: scriptLanguageOf(t.source)!.label,
                        onTap: () => onTemplate(t),
                      ),
                      Divider(height: 1, thickness: 1, indent: 62, color: ZestTokens.borderSubtle),
                    ],
                    _StartRow(
                      key: ValueKey(alone ? 'scripts-convert-vbs' : 'scripts-start-convert-vbs'),
                      icon: LucideIcons.arrowLeftRight,
                      title: l10n.scriptsConvertVbScript,
                      body: l10n.scriptsStartConvertBody,
                      onTap: onConvert,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    });
  }
}

class _StartRow extends StatefulWidget {
  const _StartRow({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.onTap,
    this.language,
  });

  final IconData icon;
  final String title;
  final String body;
  final String? language;
  final VoidCallback onTap;

  @override
  State<_StartRow> createState() => _StartRowState();
}

class _StartRowState extends State<_StartRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return ZestPressable(
      onTap: widget.onTap,
      onHover: (h) => setState(() => _hover = h),
      borderRadius: 0,
      child: Container(
        color: _hover ? ZestTokens.surfaceHover : null,
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        child: Row(
          children: [
            ScriptIconTile(widget.icon, tinted: true),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(widget.title,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
                      if (widget.language != null) ScriptLanguageTag(widget.language!),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(widget.body, style: TextStyle(fontSize: 12.5, height: 1.4, color: ZestTokens.textSecondary)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Icon(LucideIcons.chevronRight, size: 16, color: ZestTokens.textTertiary),
          ],
        ),
      ),
    );
  }
}

/// A script's icon in its tile, as the app's lists have them.
class ScriptIconTile extends StatelessWidget {
  const ScriptIconTile(this.icon, {super.key, this.tinted = false, this.short});

  final IconData icon;

  /// Letters in the icon's place: the short name of a script's language.
  final String? short;

  /// In the brand's colour: what is new or picked.
  final bool tinted;

  @override
  Widget build(BuildContext context) => Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tinted ? ZestTokens.brandIconBg : ZestTokens.surfaceChip,
          borderRadius: BorderRadius.circular(8),
        ),
        child: short == null
            ? Icon(icon, size: 16, color: tinted ? ZestTokens.brandInk : ZestTokens.textSecondary)
            : Text(short!,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 12,
                    height: 1,
                    fontWeight: FontWeight.w700,
                    color: tinted ? ZestTokens.brandInk : ZestTokens.textSecondary)),
      );
}

/// The language a script is in, as a small tag.
class ScriptLanguageTag extends StatelessWidget {
  const ScriptLanguageTag(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(color: ZestTokens.surfaceChip, borderRadius: BorderRadius.circular(5)),
        child: Text(label,
            style: TextStyle(fontSize: 11, height: 1.2, fontWeight: FontWeight.w500, color: ZestTokens.textSecondary)),
      );
}
