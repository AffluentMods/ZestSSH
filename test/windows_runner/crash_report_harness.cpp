// The harness of crash_report_runner_test.dart: sets crash reports up as the
// runner's wWinMain does, then crashes as its command line asks
// (--zest-crash-test=<how>), or ends at once without it.
#include <windows.h>

#include "crash_report.h"

int wmain() {
  crash_report::Install();
  crash_report::CrashForTestIfAsked();
  return 0;
}
