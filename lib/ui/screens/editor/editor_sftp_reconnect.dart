import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/providers/sftp_sessions_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/session_ssh.dart';
import 'package:zestssh/services/sftp_service.dart';

/// A live file service for an editor tab of [sessionId]'s host, for its
/// Reconnect and a save after the connection's file service was closed.
///
/// The tab outlives the screen it was opened from (the files screen closes
/// the file services it opened when it goes), so this reads the app's
/// [container], never a widget's ref, which throws once its widget is gone.
/// In order: the session's registered service where it is open; a new one
/// on the session's live SSH connection (registered for the session, as a
/// file pane's is, where none open is); [old] opened again. Null where none
/// can be had: the session is gone or the host refuses.
Future<SftpService?> reconnectEditorSftp(
  ProviderContainer container,
  String sessionId,
  SftpService old,
) async {
  final sessions = container.read(sftpSessionsProvider.notifier);
  final registered = sessions.get(sessionId);
  if (registered != null && registered.isOpen) return registered;
  final live = sshServiceOfShell(container.read(activeSessionsProvider)[sessionId]?.session?.shell);
  if (live != null) {
    final fresh = SftpService(live.client);
    try {
      await fresh.open();
      if (fresh.isOpen) {
        final now = sessions.get(sessionId);
        if (now == null || !now.isOpen) sessions.register(sessionId, fresh);
        return fresh;
      }
    } catch (_) {
      // The live connection refused a file service: try the old one below.
    }
  }
  try {
    await old.open();
    return old.isOpen ? old : null;
  } catch (_) {
    return null;
  }
}
