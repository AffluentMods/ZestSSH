import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart';

/// What the main window does for every window of the app's own at once: it
/// tells them whether the app is locked, and closes them as the app closes
/// or the profile changes. (It also opened the tear-off's detached terminal
/// windows until 5.0: terminals in windows of their own are TerminalWindows',
/// lib/features/terminal_windows.)
class MultiWindowService {
  MultiWindowService._();

  static final MultiWindowService instance = MultiWindowService._();

  /// Tells every pop-out window whether the app is locked (3.0):
  /// they run apart from the main window and cover themselves while it is.
  Future<void> broadcastAppLock(bool locked) async {
    List<int> ids;
    try {
      ids = await DesktopMultiWindow.getAllSubWindowIds();
    } catch (_) {
      return; // No windows, or none can be reached.
    }
    for (final id in ids) {
      try {
        await DesktopMultiWindow.invokeMethod(id, 'appLock', locked ? '1' : '0');
      } catch (_) {
        // A window closing as this goes out.
      }
    }
  }

  /// Closes the terminal windows (called as the app closes and as the
  /// profile changes). The editor's and the screens' windows are closed by
  /// who keeps them.
  Future<void> closeAllWindows() => TerminalWindows.instance.closeAll();
}
