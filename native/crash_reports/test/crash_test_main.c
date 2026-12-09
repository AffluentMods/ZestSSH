// The test program of native/crash_reports/test/run_posix_test.sh: sets
// crash reports up as the Linux runner does, then crashes as its command
// line asks (--zest-crash-test=<how>), or ends at once without it.
#include "../zest_crash_posix.h"

int main(int argc, char** argv) {
  zest_crash_reports_install("9.8.7+654", "linux-runner", 0);
  zest_crash_test_if_asked(argc, argv);
  return 0;
}
