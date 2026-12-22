import 'dart:io' show Platform;

import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/database/database.dart' show Connection;
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/enums.dart' show ConnectionProtocol;

/// What the ids of a console begin with that was opened from the serial
/// sheet and is saved nowhere.
const kUnsavedSerialPrefix = 'local_serial_';

/// What the ids of this device's own terminals begin with
/// (localTerminalConnection): opened for the moment and saved nowhere.
const kLocalTerminalPrefix = 'local_';

/// Whether [connectionId] is of a connection that is not a saved host: a
/// Quick connect, or a serial console opened from its sheet.
bool isUnsavedConnection(String connectionId) =>
    connectionId.startsWith('quick_') || connectionId.startsWith(kUnsavedSerialPrefix);

/// How the serial port [host] is opened ([SerialPortConfig.ofHost]).
SerialPortConfig serialConfigOf(Connection host) => SerialPortConfig.ofHost(
      host: host.host,
      port: host.port,
      localProgram: host.localProgram,
      envVars: host.envVars,
      note: host.note,
    );

/// The settings of an unsaved serial console, for an editor that is to save
/// it as a host; null for any other connection.
SerialPortConfig? unsavedSerialConfig(Connection? connection) =>
    connection == null ||
            connection.protocol != ConnectionProtocol.local_serial.name ||
            !isUnsavedConnection(connection.id)
        ? null
        : serialConfigOf(connection);

String serialParityName(AppLocalizations l10n, SerialParity parity) => switch (parity) {
      SerialParity.none => l10n.serialParityNone,
      SerialParity.odd => l10n.serialParityOdd,
      SerialParity.even => l10n.serialParityEven,
      SerialParity.mark => l10n.serialParityMark,
      SerialParity.space => l10n.serialParitySpace,
    };

String serialFlowName(AppLocalizations l10n, SerialFlowControl flow) => switch (flow) {
      SerialFlowControl.none => l10n.serialFlowNone,
      SerialFlowControl.rtsCts => l10n.serialFlowRtsCts,
      SerialFlowControl.xonXoff => l10n.serialFlowXonXoff,
    };

/// What is said of a port that cannot be opened as it is filled in.
String serialProblemText(AppLocalizations l10n, SerialConfigProblem problem) => switch (problem) {
      SerialConfigProblem.port => l10n.serialProblemPort,
      SerialConfigProblem.speed =>
        l10n.serialProblemSpeed(SerialPortConfig.minBaudRate, SerialPortConfig.maxBaudRate),
      SerialConfigProblem.dataBits || SerialConfigProblem.stopBits => l10n.serialProblemStopBits,
    };

/// Why this device opens no serial ports, or null where it does.
String? serialUnavailableText(AppLocalizations l10n, SerialPlatformStatus status) => status.supported
    ? null
    : status.isMacAppStoreSandbox
        ? l10n.serialMacStoreNotice
        : l10n.serialUnavailableNotice;

/// The code a serial port that did not open is named by.
ErrorCode serialFailureCode(SerialPortException e) => switch (e.code) {
      'not_found' || 'unplugged' => ErrorCodes.serialPortNotFound,
      'busy' => ErrorCodes.serialPortBusy,
      'permission_denied' => ErrorCodes.serialPortNotAllowed,
      _ => ErrorCodes.serialPortNotOpened,
    };

/// What is said of [port] that did not open with [e], in the person's
/// language, with its code.
String serialFailureText(AppLocalizations l10n, SerialPortException e, {String port = ''}) {
  final name = port.isEmpty ? l10n.serialPortLabel : port;
  final said = switch (e.code) {
    'not_found' || 'unplugged' => l10n.serialNotFound(name),
    'busy' => l10n.serialBusy(name),
    'permission_denied' =>
      Platform.isLinux ? '${l10n.serialNotAllowed(name)} ${l10n.serialLinuxDialoutHint}' : l10n.serialNotAllowed(name),
    'bad_settings' || 'bad_config' => l10n.serialBadSettings(name),
    'unsupported' => serialUnavailableText(l10n, detectSerialPlatformStatus()) ?? l10n.serialUnavailableNotice,
    _ => l10n.serialNotOpened(name, e.message),
  };
  return ErrorCodes.withCode(said, serialFailureCode(e));
}
