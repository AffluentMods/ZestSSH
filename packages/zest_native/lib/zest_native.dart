/// ZestSSH's native library, written in Rust (3.4). Built for each platform by hook/build.dart
/// and loaded by Dart's native assets; see BUILDING.md at the top of the repository.
library;

import 'package:ffi/ffi.dart';

import 'src/bindings.dart';

/// The native library's name and version, for example "zest_native 0.1.0". Calling it loads the
/// library: it throws where the library is not part of this build.
String zestNativeVersion() => zestNativeVersionC().toDartString();

/// Local crash reports (docs/crash-reports.md at the top of the repository): from now on a panic
/// in the library is written as a report to [folder] (the app's `crash-reports` folder), naming
/// the app as [app] (its version and build, "5.0.1+327") and the system as [os] (without the
/// machine's name). Nothing is sent anywhere. Call it once, early; a later call changes the folder
/// and names. True when set up. Loads the library: it throws where the library is not part of
/// this build.
bool installCrashReports(String folder, {required String app, required String os}) {
  final f = folder.toNativeUtf8();
  final a = app.toNativeUtf8();
  final o = os.toNativeUtf8();
  try {
    return zestCrashReportsInstallC(f, a, o) == 1;
  } finally {
    malloc
      ..free(f)
      ..free(a)
      ..free(o);
  }
}
