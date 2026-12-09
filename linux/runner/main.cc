#include "my_application.h"
#include "zest_crash_posix.h"

int main(int argc, char** argv) {
  // Local crash reports (native/crash_reports), before anything else can
  // crash.
  zest_crash_reports_install(FLUTTER_VERSION, "linux-runner", nullptr);
#ifdef ZEST_CRASH_TEST_TRIGGER
  zest_crash_test_if_asked(argc, argv);
#endif
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
