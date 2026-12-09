import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:share_plus/share_plus.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/run/install_key_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/core_providers.dart' show identitiesDaoProvider;
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/services/device_keys/device_key_words.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/services/device_keys/make_device_key.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/button_box.dart';
import 'package:zestssh/ui/widgets/button_spinner.dart';
import 'package:zestssh/ui/widgets/recording_reveal_gate.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/responsive_scaffold.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_modal.dart';
import 'package:zestssh/utils/redactor.dart';

/// What holds this device's keys, where it can make any (5.3): null where it
/// has no secure hardware for them (Windows and Linux in 5.3, a phone with
/// none), and then the choice is not offered.
final deviceKeyHardwareProvider = FutureProvider<DeviceKeyHardware?>((ref) => deviceKeyPlatform.hardware());

/// The name of what holds a device key, as the person knows it.
String deviceKeyHardwareName(AppLocalizations l10n, DeviceKeyHardware hardware) => switch (hardware) {
      DeviceKeyHardware.secureEnclave => 'Secure Enclave',
      DeviceKeyHardware.strongBox => 'StrongBox',
      DeviceKeyHardware.trustedEnvironment => l10n.deviceKeyHardwareTee,
    };

/// What a phone's route to [DeviceKeyScreen] is given: the name and user the
/// key editor had typed.
typedef DeviceKeyStart = ({String name, String username});

/// Makes an SSH key in this device's secure chip (5.3): its name and user,
/// what it means said before it is made (it never leaves the device, is not
/// synced or backed up, asks every time, and is lost with the device), then
/// its public key to copy, share or install on hosts, and what holds it.
/// Closes with the new key's id, or null where none was made.
class DeviceKeyScreen extends ConsumerStatefulWidget {
  const DeviceKeyScreen({super.key, this.start});

  final DeviceKeyStart? start;

  /// As a dialog on a wide window, a page on a phone.
  static Future<String?> showAdaptive(BuildContext context, {DeviceKeyStart? start}) {
    if (MediaQuery.of(context).size.width > 600) {
      return showZestModal<String>(
        context: context,
        size: ZestModalSize.standard,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 680),
          child: DeviceKeyScreen(start: start),
        ),
      );
    }
    return context.push<String?>(Routes.deviceKeyNew, extra: start);
  }

  @override
  ConsumerState<DeviceKeyScreen> createState() => _DeviceKeyScreenState();
}

class _DeviceKeyScreenState extends ConsumerState<DeviceKeyScreen> {
  final _name = TextEditingController();
  final _username = TextEditingController();
  bool _making = false;
  MadeDeviceKey? _made;
  bool _named = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_named) return;
    _named = true;
    final start = widget.start;
    _name.text = (start?.name.trim().isNotEmpty ?? false) ? start!.name.trim() : AppLocalizations.of(context)!.identityDeviceKey;
    _username.text = start?.username.trim() ?? '';
  }

  @override
  void dispose() {
    _name.dispose();
    _username.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).pop(_made?.id);

  Future<void> _make() async {
    final l10n = AppLocalizations.of(context)!;
    final typed = _username.text.trim();
    final username = typed.isNotEmpty ? typed : ref.read(defaultUsernameProvider);
    final label = _name.text.trim().isNotEmpty ? _name.text.trim() : l10n.identityDeviceKey;
    setState(() => _making = true);
    try {
      final made = await makeDeviceKey(ref.read(identityCrudProvider), label: label, username: username);
      if (!mounted) return;
      setState(() => _made = made);
    } on DeviceKeyFailure catch (failure) {
      if (mounted) showTopSnackBar(context, deviceKeyFailureText(l10n, failure), isError: true, details: failure.detail);
    } catch (e) {
      if (mounted) showTopSnackBar(context, l10n.zestKeysNotSaved, isError: true, details: '$e');
    } finally {
      if (mounted) setState(() => _making = false);
    }
  }

  Future<void> _copy() async {
    final made = _made;
    if (made == null) return;
    // A key goes to the clipboard: reveal gate (spec 5).
    if (!await confirmRevealWhileRecording(context, ref)) return;
    if (!mounted) return;
    await Clipboard.setData(ClipboardData(text: made.publicLine));
    if (mounted) showTopSnackBar(context, AppLocalizations.of(context)!.keyGenPublicKeyCopied);
  }

  Future<void> _share() async {
    final made = _made;
    if (made == null) return;
    if (!await confirmRevealWhileRecording(context, ref)) return;
    await Share.share(made.publicLine);
  }

  Future<void> _install() async {
    final made = _made;
    if (made == null) return;
    final Identity? key = (ref.read(identitiesProvider).valueOrNull ?? const <Identity>[])
            .where((i) => i.id == made.id)
            .firstOrNull ??
        await ref.read(identitiesDaoProvider).getById(made.id);
    if (key == null || !mounted) return;
    await showInstallKey(context, key);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return PopScope<String?>(
      // Back closes with the key made, where one was.
      canPop: _made == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: ResponsiveScaffold(
        title: _made == null ? l10n.deviceKeyCreateTitle : l10n.deviceKeyMadeTitle,
        body: _made == null ? _form(l10n) : _result(l10n, _made!),
      ),
    );
  }

  Widget _note(String text, {Key? key, IconData icon = LucideIcons.shieldCheck}) => Container(
        key: key,
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.brandOrange.withValues(alpha: 0.4)),
          borderRadius: BorderRadius.circular(12),
          color: AppColors.brandOrange.withValues(alpha: 0.06),
        ),
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: AppColors.accentInk),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: TextStyle(fontSize: 13, height: 1.45, color: AppColors.textSecondary))),
          ],
        ),
      );

  Widget _label(String text) =>
      Text(text, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13));

  Widget _form(AppLocalizations l10n) {
    final hardware = ref.watch(deviceKeyHardwareProvider).valueOrNull;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        _note(l10n.deviceKeyCreateExplain, key: const ValueKey('device-key-explain')),
        const SizedBox(height: 20),
        _label(l10n.keyGenKeyName),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('device-key-name'),
          controller: _name,
          decoration: const InputDecoration(
            prefixIcon: Icon(LucideIcons.tag, size: 20),
            isDense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          ),
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: 16),
        _label(l10n.identityUsername),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('device-key-username'),
          controller: _username,
          autocorrect: false,
          decoration: InputDecoration(
            hintText: ref.watch(defaultUsernameProvider),
            prefixIcon: const Icon(LucideIcons.user, size: 20),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          ),
        ),
        if (hardware != null) ...[
          const SizedBox(height: 16),
          Row(
            key: const ValueKey('device-key-held-by'),
            children: [
              Text('${l10n.deviceKeyHeldBy}: ', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
              Flexible(child: Text(deviceKeyHardwareName(l10n, hardware), style: const TextStyle(fontSize: 13))),
            ],
          ),
        ],
        const SizedBox(height: 28),
        ButtonBox(
          width: double.infinity,
          height: 48,
          child: FilledButton.icon(
            key: const ValueKey('device-key-make'),
            onPressed: _making ? null : _make,
            icon: _making
                ? const SizedBox(width: 20, height: 20, child: ButtonSpinner())
                : const Icon(LucideIcons.fingerprint),
            label: Text(l10n.deviceKeyCreateButton),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.brandOrange,
              foregroundColor: AppColors.onBrand(AppColors.brandOrange),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _result(AppLocalizations l10n, MadeDeviceKey made) {
    final mono = const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            const Icon(LucideIcons.checkCircle2, color: Colors.green, size: 26),
            const SizedBox(width: 12),
            Expanded(
              child: RedactedText(
                Redactable.keyName(_name.text.trim().isEmpty ? l10n.identityDeviceKey : _name.text.trim()),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text('${l10n.deviceKeyHeldBy}: ${deviceKeyHardwareName(l10n, made.hardware)}',
            key: const ValueKey('device-key-made-held-by'), style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
        const SizedBox(height: 16),
        _label(l10n.keyGenFingerprint),
        const SizedBox(height: 6),
        RedactedText(Redactable.fingerprint(made.fingerprint), style: mono),
        const SizedBox(height: 16),
        _label(l10n.keyGenPublicKey),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(8)),
          // While recording, its type and a stand-in, as the Keys page shows it.
          child: SelectableText(
            ref.watch(recordingModeProvider)
                ? '${made.publicLine.split(' ').first} ${Redactor.fingerprint(made.publicLine)}'
                : made.publicLine,
            key: const ValueKey('device-key-public-line'),
            style: mono,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('device-key-copy'),
              onPressed: _copy,
              icon: const Icon(LucideIcons.copy, size: 18),
              label: Text(l10n.keyGenCopyPublicKey),
            ),
            OutlinedButton.icon(
              onPressed: _share,
              icon: const Icon(LucideIcons.share2, size: 18),
              label: Text(l10n.keyGenSharePublicKey),
            ),
            OutlinedButton.icon(
              key: const ValueKey('device-key-install'),
              onPressed: _install,
              icon: const Icon(LucideIcons.upload, size: 18),
              label: Text(l10n.installKeyMenu),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _note(l10n.deviceKeyNextSteps, icon: LucideIcons.lightbulb),
        const SizedBox(height: 20),
        ButtonBox(
          width: double.infinity,
          height: 44,
          child: FilledButton(
            key: const ValueKey('device-key-done'),
            onPressed: _close,
            child: Text(l10n.keyGenDone),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}
