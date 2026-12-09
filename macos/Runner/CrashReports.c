// Local crash reports on macOS (docs/crash-reports.md): the shared POSIX
// handler, set up before main from the app's Info.plist (its version and
// build), writing to Application Support/<bundle id>/crash-reports. Compiled
// here as one file so the Swift runner needs no call and no bridging header.
#define ZEST_CRASH_AUTO_INSTALL 1
#include "../../native/crash_reports/zest_crash_posix.c"
