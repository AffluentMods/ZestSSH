#ifndef RUNNER_CRASH_REPORT_H_
#define RUNNER_CRASH_REPORT_H_

// Local crash reports (docs/crash-reports.md): when the app crashes, a short
// text file about it is written in
// %LOCALAPPDATA%\com.affluentlabs.zestssh\crash-reports, and nothing is sent
// anywhere. The report holds where it crashed as module+offset per frame,
// never memory contents, paths, the command line or the environment. A
// minidump is written beside it only when crash-reports\keep-dumps exists
// (the app's Settings switch, off by default).
//
// Caught: every exception nothing handled, on any thread (an unhandled
// exception filter), and the codes nothing handles on purpose at their first
// chance (a vectored handler: stack overflow, heap corruption), and the shared
// CRT's abort() (SIGABRT). A guard thread made at start writes the report,
// so a thread out of stack still gets one. Windows then handles the crash as
// it did before: nothing is swallowed.
namespace crash_report {

// Sets everything up; first thing in wWinMain. Deletes all but the newest
// reports.
void Install();

// Puts the unhandled exception filter back if something replaced it since
// Install (it calls whatever replaced it after writing).
void Reassert();

#ifdef ZEST_CRASH_TEST_TRIGGER
// Debug builds only (never compiled into a release): crashes on purpose when
// the command line has --zest-crash-test=<how>, so a test can check that a
// report is written. <how>: access-violation, thread-access-violation,
// stack-overflow, abort, illegal-instruction.
void CrashForTestIfAsked();
#endif

}  // namespace crash_report

#endif  // RUNNER_CRASH_REPORT_H_
