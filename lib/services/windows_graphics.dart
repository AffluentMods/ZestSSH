import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/profiles/active_profile.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/logger.dart';

/// Windows' opt-in software rendering (WARP) marker file and startup D3D11
/// diagnostics.
///
/// The marker file `software-graphics` lives inside [ProfilePaths.base]
/// (`%LOCALAPPDATA%\com.affluentlabs.zestssh\software-graphics`), beside
/// `crash-reports`, so `windows/runner/main.cpp` can read it before the
/// Flutter engine starts (and `--hardware-graphics` can delete it to recover
/// without opening Settings).
class WindowsGraphicsStore {
  WindowsGraphicsStore(this.folder);

  static const String markerFile = 'software-graphics';

  final Directory folder;

  static Future<WindowsGraphicsStore> onThisDevice() async =>
      WindowsGraphicsStore(await ProfilePaths.base());

  /// Whether software graphics (WARP) will be used on the next start of ZestSSH.
  bool get softwareGraphics {
    try {
      return File(p.join(folder.path, markerFile)).existsSync();
    } on FileSystemException {
      return false;
    }
  }

  /// Creates or removes the `software-graphics` marker file. Returns false if
  /// the file could not be changed.
  bool setSoftwareGraphics(bool on) {
    final marker = File(p.join(folder.path, markerFile));
    try {
      if (on) {
        folder.createSync(recursive: true);
        marker.writeAsStringSync('');
      } else if (marker.existsSync()) {
        marker.deleteSync();
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }
}

/// Device-wide Windows graphics store and runner summary initialized at start.
class WindowsGraphicsHere {
  static const MethodChannel _channel = MethodChannel('zestssh/windows_graphics');

  static WindowsGraphicsStore? current;
  static String? lastSummaryLine;

  /// Reads the runner's actual created D3D11 device summary line and logs it
  /// locally (Windows only; safe no-op in tests or other platforms).
  static Future<String?> logStartupSummary({MethodChannel? channel}) async {
    if (channel == null && (kIsWeb || !Platform.isWindows)) return null;
    try {
      final map = await (channel ?? _channel).invokeMapMethod<String, Object?>('summary');
      final line = map?['line'];
      if (line is String && line.isNotEmpty) {
        lastSummaryLine = line;
        AppLogger.info(line);
        return line;
      }
    } on MissingPluginException {
      // Runner without this channel (tests, older runner).
    } on PlatformException {
      // Non-fatal: startup continues without the diagnostic line.
    }
    return null;
  }
}

/// Initializes [WindowsGraphicsHere.current] and logs the Windows D3D11 device
/// summary on startup. Never throws.
Future<WindowsGraphicsStore?> startWindowsGraphics() async {
  if (kIsWeb || !Platform.isWindows) return null;
  try {
    final store = await WindowsGraphicsStore.onThisDevice();
    WindowsGraphicsHere.current = store;
    await WindowsGraphicsHere.logStartupSummary();
    return store;
  } catch (_) {
    return null;
  }
}

/// The Windows graphics store initialized at startup; tests override this with
/// a temporary directory.
final windowsGraphicsStoreProvider = Provider<WindowsGraphicsStore?>((ref) => WindowsGraphicsHere.current);

/// Windows' "Draw with software (for graphics driver crashes)" toggle: makes
/// or removes `software-graphics`, read by `windows/runner/main.cpp` before
/// the Flutter engine starts.
class SoftwareGraphicsSwitch extends ConsumerStatefulWidget {
  const SoftwareGraphicsSwitch({super.key, required this.builder});

  final Widget Function(bool value, ValueChanged<bool>? onChanged) builder;

  @override
  ConsumerState<SoftwareGraphicsSwitch> createState() => _SoftwareGraphicsSwitchState();
}

class _SoftwareGraphicsSwitchState extends ConsumerState<SoftwareGraphicsSwitch> {
  @override
  Widget build(BuildContext context) {
    final store = ref.watch(windowsGraphicsStoreProvider);
    if (store == null) return widget.builder(false, null);
    return widget.builder(store.softwareGraphics, (on) {
      final l10n = AppLocalizations.of(context)!;
      if (!store.setSoftwareGraphics(on)) {
        showTopSnackBar(
          context,
          l10n.settingsWindowsSoftwareGraphicsFailed,
          isError: true,
          details:
              'The file ${WindowsGraphicsStore.markerFile} could not be ${on ? 'made' : 'removed'}.',
        );
      } else {
        showTopSnackBar(context, l10n.settingsWindowsSoftwareGraphicsRestart);
      }
      setState(() {});
    });
  }
}
