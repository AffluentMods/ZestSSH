import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The tray's Quit while the shell is up had a way out of its own: it ended
/// the sessions without keeping the open tabs for the next start (nor the
/// last session), and a second Quit meanwhile (the tray's, then the window's
/// close) ran the whole way out again. It now takes the shell's way out, as
/// the window's close and Cmd+Q do. The shell's own lines are not run here
/// (the whole shell would have to be pumped): this holds the tray to them.
void main() {
  test('the tray\'s Quit ends the app the way the window\'s close does', () {
    final shell = File('lib/ui/screens/desktop/desktop_shell.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final start = shell.indexOf('TrayService.instance?.onQuit = () ');
    expect(start, greaterThan(0));
    final end = shell.indexOf('};', start);
    final handler = shell.substring(start, end);
    expect(handler, contains('_endTheApp('), reason: 'the way out that keeps the tabs and guards a second Quit');
    for (final own in ['endAllSessions', 'closeAllWindows', 'destroyAppWindow', 'QuitUpdate.run']) {
      expect(handler, isNot(contains(own)), reason: '$own is a step of the shared way out, not the tray\'s own');
    }
    // The shared way out keeps the open tabs and the last session.
    final endOnce = shell.substring(shell.indexOf('Future<bool> _endOnce('), shell.indexOf('final _closingStep = '));
    expect(endOnce, contains('await saveOpenTabs(ref, sessions)'));
    expect(endOnce, contains('await autoSaveLastSession(ref)'));
  });
}
