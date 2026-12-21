import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/wake_through.dart';
import 'package:zestssh/features/orchards/rules/crate_offline.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart' show connectionFailureText;
import 'package:zestssh/services/wol_remote_command.dart';
import 'package:zestssh/services/wol_service.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/error_translator.dart';
import 'package:zestssh/utils/logger.dart';

/// Waking a saved host with Wake-on-LAN (3.0): one action for every place
/// that offers it, on a phone and on a computer. Until this was here only a
/// phone's host cards could send the packet, though the host editor saves
/// the address to wake on every device.
///
/// What it says is what it knows: that the packet was sent, never that the
/// machine is up (nothing answers a magic packet), or why it was not sent.

/// How one packet is sent for a host: its address to wake, where to send it
/// and on which port. [WolService.send] in the app; a test puts its own
/// here.
typedef WolSender = Future<WolResult> Function({
  required String macAddress,
  required String broadcastAddress,
  required int port,
});

final wolSenderProvider = Provider<WolSender>((ref) => ({
      required String macAddress,
      required String broadcastAddress,
      required int port,
    }) =>
        WolService.send(macAddress: macAddress, broadcastAddress: broadcastAddress, port: port));

/// Whether the host [hostId] of the space on screen is in a Crate that is
/// closed on this device, with the Crate's own words for it; null where it
/// is not (always, in your Tree). A test puts its own here.
final hostClosedProvider = Provider<Future<CrateClosedOffline?> Function(String hostId)>(
    (ref) => (hostId) => itemClosedIn(ref.read(databaseProvider), 'host', hostId));

/// Whether [connection] has an address to wake saved: what decides, in every
/// menu, whether Wake is offered for it.
bool canWake(Connection connection) => (connection.wolMacAddress ?? '').trim().isNotEmpty;

/// What is said of how sending went for the host shown as [label].
/// [address] is where the packet was to go and [port] on which port, as the
/// host has them; [section] the host editor's own name for where they are
/// changed.
String wakeResultText(
  AppLocalizations l10n,
  WolResult result, {
  required String label,
  required String address,
  required int port,
}) {
  final section = l10n.connectionWakeOnLan;
  return switch (result.problem) {
    null => l10n.homeWolSent(label),
    WolProblem.badMacAddress => l10n.wolNotSentBadMac(label, section),
    WolProblem.badAddress => l10n.wolNotSentBadAddress(address, section),
    WolProblem.badPort => l10n.wolNotSentBadPort(label, '$port'),
    WolProblem.notSent => l10n.wolNotSentNoNetwork(label),
  };
}

/// Sends a Wake-on-LAN packet for [connection] and says how that went.
///
/// A host whose Crate is closed on this device (its offline limit, or
/// access given for a time that has ended) is not woken: what a closed
/// Crate holds is not used, here as everywhere, and the reason is said in
/// the Crate's own words.
Future<void> wakeHost(BuildContext context, WidgetRef ref, Connection connection) async {
  final mac = (connection.wolMacAddress ?? '').trim();
  if (mac.isEmpty) return;
  final address = (connection.wolBroadcastAddress ?? '').trim();
  final broadcast = address.isEmpty ? WolService.defaultBroadcast : address;
  final port = connection.wolPort ?? WolService.defaultPort;

  try {
    final closed = await ref.read(hostClosedProvider)(connection.id);
    if (closed != null) {
      if (context.mounted) showTopSnackBar(context, closed.message, isWarning: true);
      return;
    }
  } catch (e) {
    // The database closed under the screen (the app locked): nothing is
    // sent for a host that cannot be asked about, and that is said (it
    // returned with nothing said).
    AppLogger.warning('WoL: the host could not be asked about ($e)');
    if (context.mounted) {
      showTopSnackBar(context, AppLocalizations.of(context)!.devicesActionFailed, isError: true, details: '$e');
    }
    return;
  }

  // Sent by another host where one is chosen (Wake through, 5.5); from
  // this device, as before, where none is.
  final viaId = wolViaOf(connection);
  if (viaId != null) {
    if (!context.mounted) return;
    final ({String text, _Said kind, String? details}) said;
    try {
      said = await _wakeThrough(AppLocalizations.of(context)!, ref, connection, viaId,
          mac: mac, address: address, port: port);
    } catch (e) {
      // The other host could not be read or asked about (the app locked
      // under the screen): nothing is sent, and that is said, as above.
      AppLogger.warning('WoL: the host to send through could not be read (${errorKind(e)})');
      if (context.mounted) {
        showTopSnackBar(context, AppLocalizations.of(context)!.devicesActionFailed, isError: true, details: '$e');
      }
      return;
    }
    if (!context.mounted) return;
    showTopSnackBar(
      context,
      said.text,
      isSuccess: said.kind == _Said.sent,
      isWarning: said.kind == _Said.warning,
      isError: said.kind == _Said.error,
      details: said.details,
    );
    return;
  }

  final result = await ref.read(wolSenderProvider)(macAddress: mac, broadcastAddress: broadcast, port: port);
  if (!context.mounted) return;
  showTopSnackBar(
    context,
    wakeResultText(
      AppLocalizations.of(context)!,
      result,
      label: Redactable.host(connection.label).display,
      address: Redactable.address(broadcast).display,
      port: port,
    ),
    isSuccess: result.sent,
    isError: !result.sent,
    details: result.detail,
  );
}

enum _Said { sent, warning, error }

/// Sends [connection]'s packet through the host [viaId] and says how that
/// went. Nothing connects anywhere before the values that go into the
/// command are checked ([WolRemoteCommand.build]: the MAC address, an IPv4
/// address where a name is refused, the port) and before the other host is
/// found to be an SSH host that is not [connection] itself and is in no Crate
/// that is closed on this device. "Sent" is said only where its command ended
/// with 0 and said which program sent the packet.
Future<({String text, _Said kind, String? details})> _wakeThrough(
  AppLocalizations l10n,
  WidgetRef ref,
  Connection connection,
  String viaId, {
  required String mac,
  required String address,
  required int port,
}) async {
  final section = l10n.connectionWakeOnLan;
  final label = Redactable.host(connection.label).display;
  final built = WolRemoteCommand.build(
    macAddress: mac,
    address: address.isEmpty ? WolService.defaultBroadcast : address,
    port: port,
  );
  switch (built.problem) {
    case WolRemoteProblem.badMacAddress:
      return (text: l10n.wolNotSentBadMac(label, section), kind: _Said.error, details: null);
    case WolRemoteProblem.notAnIpv4Address:
      return (
        text: l10n.wolThroughNotIpv4(Redactable.address(address).display, section),
        kind: _Said.error,
        details: null,
      );
    case WolRemoteProblem.badPort:
      return (text: l10n.wolNotSentBadPort(label, '$port'), kind: _Said.error, details: null);
    case null:
      break;
  }

  // What cannot be read throws, and is said by the caller.
  final via = await ref.read(wolViaHostProvider)(viaId);
  if (via == null) return (text: l10n.wolThroughViaGone(label, section), kind: _Said.error, details: null);
  final viaLabel = Redactable.host(via.label.isNotEmpty ? via.label : via.host).display;
  if (via.id == connection.id) return (text: l10n.wolThroughViaIsSelf(label, section), kind: _Said.error, details: null);
  if (!canWakeThrough(via)) {
    return (text: l10n.wolThroughViaNotSsh(viaLabel, section), kind: _Said.error, details: null);
  }
  // What a closed Crate holds is not used: not to sign in with, and not as
  // the host that sends.
  final closed = await ref.read(hostClosedProvider)(via.id);
  if (closed != null) return (text: closed.message, kind: _Said.warning, details: null);

  final WakeThroughRun run;
  try {
    run = await ref.read(wakeThroughRunnerProvider)(via, built.command!);
  } catch (e) {
    AppLogger.warning('WoL: not sent through another host (${errorKind(e)})');
    final said = e is TimeoutException
        ? null
        : ConnectionError.translate(connectionFailureText(e), host: via.host, port: via.port);
    final reason = said == null ? l10n.wolThroughTookTooLong(kWakeThroughTimeout.inSeconds) : said.description;
    return (
      text: l10n.wolThroughCouldNotRun(viaLabel, Redactable.freeText(reason).display),
      kind: _Said.error,
      details: [
        ?said?.title,
        ?said?.tip,
        '$e',
      ].join('\n'),
    );
  }
  final end = WolRemoteCommand.endOf(exitCode: run.exitCode, output: run.output);
  AppLogger.info('WoL: sent through another host: ${end.end.name}${end.tool == null ? '' : ' (${end.tool})'}');
  final details = [
    'Command: ${built.command}',
    'Exit status: ${run.exitCode ?? 'none'}',
    if (run.errors.trim().isNotEmpty) 'Errors:\n${run.errors.trim()}',
    if (run.output.trim().isNotEmpty) 'Output:\n${run.output.trim()}',
  ].join('\n');
  return switch (end.end) {
    WolRemoteEnd.sent => (text: l10n.wolThroughSent(viaLabel, label), kind: _Said.sent, details: null),
    WolRemoteEnd.noTool => (text: l10n.wolThroughNoTool(viaLabel), kind: _Said.error, details: details),
    WolRemoteEnd.notRun => (text: l10n.wolThroughNotRun(viaLabel), kind: _Said.error, details: details),
    WolRemoteEnd.failed =>
      (text: l10n.wolThroughFailed(viaLabel, '${run.exitCode ?? '?'}'), kind: _Said.error, details: details),
  };
}
