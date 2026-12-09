#ifndef ZEST_CRASH_POSIX_H_
#define ZEST_CRASH_POSIX_H_

// Local crash reports on Linux and macOS (docs/crash-reports.md): on SIGSEGV,
// SIGBUS, SIGILL, SIGFPE or SIGABRT a short text file about the crash is
// written in the app's local data folder's crash-reports, and nothing is sent
// anywhere. The report holds where it crashed as module+offset per frame,
// never memory contents, paths, the command line or the environment. The
// handler runs on an alternate signal stack, writes with write(2) from
// buffers prepared at start, then raises the signal again with the handler
// that was there before, so the crash ends the process as it did.

#ifdef __cplusplus
extern "C" {
#endif

// Sets everything up; first thing in main. |app_version| is the app's
// version and build ("5.0.1+327"), |source| the writer ("linux-runner",
// "macos-runner"). Deletes all but the newest reports. A |folder| other than
// NULL is used in place of the app's own (a test's).
void zest_crash_reports_install(const char* app_version, const char* source,
                                const char* folder);

#ifdef ZEST_CRASH_TEST_TRIGGER
// Debug builds and the test program only (never compiled into a release):
// crashes on purpose when |argv| has --zest-crash-test=<how>, so a test can
// check that a report is written. <how>: segv, thread-segv, abort, illegal,
// fpe.
void zest_crash_test_if_asked(int argc, char** argv);
#endif

#ifdef __cplusplus
}
#endif

#endif  // ZEST_CRASH_POSIX_H_
