# Crash reports (local only)

When ZestSSH closes because of a crash, a short text file about the crash is
written on the device, in a folder of the app's own. Nothing is ever sent: the
app reads the folder on its next start to say that it closed unexpectedly, and
a person can attach a report to a bug report themselves. There is no logging,
no tracking and no identifier of anyone or of the device in a report.

This page is the contract between the writers (the desktop runners, the Rust
library, the app's Dart side) and the readers (the app, and
`tool/crash/symbolize.dart`, which turns a report into function names with the
symbols kept for that build). `lib/services/crash_report_file.dart` reads and
writes the format in Dart; its tests hold the examples below.

## Where reports are written

One folder, `crash-reports`, inside the app's local data folder, the one
`ProfilePaths.base()` returns (`lib/services/profiles/active_profile.dart`):

| Platform | Folder |
|---|---|
| Windows | `%LOCALAPPDATA%\com.affluentlabs.zestssh\crash-reports` (`LOCALAPPDATA` as the process's environment has it; not written when it is unset) |
| macOS | `~/Library/Application Support/com.affluentlabs.zestssh/crash-reports` (inside the app's container when sandboxed: the native side asks the system for Application Support, as path_provider does) |
| Linux | `$XDG_DATA_HOME/com.affluentlabs.zestssh/crash-reports`, `$XDG_DATA_HOME` being `~/.local/share` when unset or not absolute. As path_provider_linux does: where `com.affluentlabs.zestssh` does not exist but the older `zestssh` folder does, that one |
| Android, iOS | the app's support folder (`ProfilePaths.base()`), given to the Rust library by `installCrashReports`; the platforms' own crash records are read by the app into reports here (the in-app side) |

The folder is made when the first report is written. Every writer keeps at
most the newest 10 reports: the desktop runners delete the oldest (with their
companion files) when they start, so the folder holds 10 between starts and at
most 11 just after a crash.

## Files

| File | What it is |
|---|---|
| `report-<time>.txt` | one report. `<time>` is the UTC time of the crash in ISO 8601's basic form, `20261202T150405Z`, so names sort by time. Two crashes in the same second: `report-20261202T150405Z-2.txt` and so on |
| `report-<time>.new` | empty; written after the report is complete. It means "not yet shown": the app says once that it closed unexpectedly, then deletes the `.new` files |
| `report-<time>.dmp` | Windows only, and only when `keep-dumps` exists: a minidump (MiniDumpNormal with thread info: the threads' stacks and registers, never the whole memory) |
| `keep-dumps` | empty; made and removed by the app's Settings switch (off by default). Its presence is the switch. Read at the moment of the crash |

## The report

UTF-8 text with LF line ends (ASCII in practice), at most 64 KB. A first line
naming the format and its version, `key: value` lines, then two lists whose
entries are indented by two spaces, then `end`. A report without the `end`
line was cut short (the process died while writing it); a reader shows what it
has and says so.

```
ZestSSH crash report 1
app: 5.0.1+327
os: Windows 10.0.26300
arch: x86_64
source: windows-runner
time: 2026-12-02T15:04:05Z
uptime-ms: 734512
thread: 18244
kind: EXCEPTION_ACCESS_VIOLATION
code: 0xc0000005
access: read 0x0000000000000010
address: flutter_windows.dll+0x3a1f2c
frames:
  0 flutter_windows.dll+0x3a1f2c
  1 flutter_windows.dll+0x3a0e11
  2 zestssh.exe+0x1b2c4
  3 [0x0000020a51200000]+0x8a1c0
  4 ?+0x00007ffb12345678
modules:
  flutter_windows.dll pdb=flutter_windows.dll.pdb:5E1A3C77B0D84E1B9A0C2D4E6F708192:1 time=0x6744a1b2 size=0x1c3e000
  zestssh.exe pdb=zestssh.pdb:0A1B2C3D4E5F60718293A4B5C6D7E8F9:1 time=0x674dd001 size=0x3c000
end
```

### Keys

Unknown keys are ignored by readers, so a writer may add one without a new
format version. Values are one line: a writer turns control characters into
spaces and cuts a value at 512 bytes.

| Key | Always | Value |
|---|---|---|
| `app` | yes | the app's version and build, `5.0.1+327` (the pubspec's `version`) |
| `os` | yes | the system and its version, without the machine's name: `Windows 10.0.26300`, `macOS 15.1`, `Linux 6.6.87 (Ubuntu 24.04.1 LTS)` |
| `arch` | yes | `x86_64` or `arm64` (`arm` for 32-bit Android) |
| `source` | yes | who wrote it: `windows-runner`, `linux-runner`, `macos-runner`, `rust-panic`, `dart`, `android`, `ios` |
| `time` | yes | UTC, `2026-12-02T15:04:05Z` |
| `uptime-ms` | runners, rust-panic, dart; android where the tombstone says | how long the app had been running, in milliseconds (for `rust-panic` and `dart`: since the app set crash reports up, a moment after it started) |
| `thread` | runners, rust-panic; android where the record says | the system's id of the thread that crashed (a number) |
| `thread-start` | Windows runner, where Windows says (5.4) | where the crashing thread was started (its Win32 start address), as a frame: names whose thread it is (a graphics driver's worker, the engine's, the app's) even where its stack cannot be walked |
| `kind` | yes | Windows: the exception's name (`EXCEPTION_ACCESS_VIOLATION`, `EXCEPTION_STACK_OVERFLOW`, `STATUS_HEAP_CORRUPTION`, `EXCEPTION_ILLEGAL_INSTRUCTION`, ... or `EXCEPTION_UNKNOWN`). Linux and macOS: the signal's name (`SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGFPE`, `SIGABRT`). Rust: `panic`. Dart: the error's type name (`RemoteError` for what ended an isolate). Android: the signal's name for a native crash (`NATIVE_CRASH` without a tombstone), `ANR`, a Java crash's exception class (`JAVA_CRASH` where none is named). iOS: the Mach exception's name (`EXC_BAD_ACCESS`, `EXC_CRASH`, ...) |
| `code` | native | Windows: the exception code, `0xc0000005` (`0x40000015` for the CRT's `abort()`, whose `kind` is `SIGABRT`). Linux, macOS and Android: the signal's number and its `si_code`, `11/1`. iOS: the Mach exception's code, `0x1` |
| `access` | Windows access violations | `read`, `write` or `execute`, and the address that was touched (an address, never what is there) |
| `fault-address` | Linux, macOS, Android | the address the signal names (`si_addr`) |
| `signal` | iOS | the signal's name, `SIGSEGV` |
| `address` | native, android, ios | where it crashed, as a frame (below) |
| `message` | rust-panic, dart | Rust: only the panic's standard text, its numbers kept (below); otherwise `(left out, N characters)`. Dart: the error's message after `ReportScrub` |
| `location` | rust-panic | the file, line and column of the panic, the file from its crate's folder on (`ironrdp-session-0.13.0/src/x224/mod.rs:212:31`, `zest_native/src/screen/mod.rs:88:14`) |
| `dump` | when written | the minidump's file name, `report-20261202T150405Z.dmp` |

### Frames

`frames:` lists the stack, the crashing frame first, at most 64. Each entry is
an index and a place (a module's name never holds a space: a writer puts `_`
for one). Every frame after the first is a return address, the instruction
after its call: a symbolizer looks one byte before it. A crash that jumped to
an address with no code (a call through a null or freed function pointer) has
that address as frame 0 (`?+0x0000000000000000`) and its caller as frame 1:
from 5.4 the Windows runner walks on from there, where it stopped before.

| Place | Meaning |
|---|---|
| `zestssh.exe+0x1b2c4` | inside a module (an executable or library, named by its file name only, never its folder); the offset from where the module is loaded. On Windows the offset is the RVA (what `ln zestssh+0x1b2c4` takes in cdb); on Linux and macOS the offset from the module's load address (what `addr2line -e` and `atos -l 0` take for a library or a position-independent executable) |
| `[0x0000020a51200000]+0x8a1c0` | inside memory that is no module, given by where that memory's allocation starts (Windows: `AllocationBase`). Dart's AOT code on Windows is here: Dart maps `app.so` itself, so the offset is the address inside `app.so` |
| `?+0x00007ffb12345678` | an address in nothing that could be named |

For `dart`, the entries of `frames:` are the lines of the Dart stack trace as
an obfuscated release prints it (the `*** *** ***` header with `build_id`,
`isolate_dso_base` and `isolate_instructions`, then `#00 abs ... virt ...`
lines), without the `pid:` line: that is what `flutter symbolize` reads.

### Threads

`threads:` (optional; the Windows runner from 5.4) lists every other thread of
the process at the moment of the crash, at most 128, the crashing one and the
thread writing the report left out: for each, `<id> start <place>` (where the
thread was started), then `<id> <index> <place>` for its frames, at most 12,
newest first, as `frames:` has them. A crash on a thread the app does not own
(a graphics driver's worker) is caused by what another thread did, and this
is where that thread's stack is. Addresses only, as in `frames:`: nothing a
thread held in memory. Where the report would run out of room the list stops
and `threads-left-out: <n>` says how many were left out.

The report is written first without the list, so that it is there whatever
happens next; then each thread is held only while its registers are read and
its stack walked, one at a time, and the report is written again with the
list. The modules are named after every thread runs again (naming takes the
loader's lock, which a held thread could have).

### Modules

`modules:` (optional) names each module the frames name (and the threads list's, from 5.4), with what tells which
build it is, so that the symbols can be checked against it: `pdb=<name>:<guid>:<age>`
(Windows, from the module's CodeView record; the name without its folder),
`build-id=<hex>` (Linux, the GNU build id), `uuid=<hex>` (macOS, LC_UUID),
`time=0x...` and `size=0x...` (Windows: the PE header's TimeDateStamp and
SizeOfImage, what a symbol server keys a binary by).

## What a report never holds

- No memory contents: no registers' values, no bytes from the stack or heap.
  Addresses are offsets into modules (the access violation's address is an
  address, not what is at it).
- No path that names the person: modules by file name only, a Rust panic's
  file from its crate's folder on. A Dart message goes through `ReportScrub`.
- No command line, no environment, no host name, user name, server, key,
  password or terminal text. A Rust panic's message is kept only where it is
  one of the standard library's own (below).
- The optional minidump does hold the threads' stacks: that is why it is off
  unless the person turns it on, and why the switch's text must say so.

### Rust panic messages

A panic's message can carry data: `called Result::unwrap() on an Err value`
followed by the error, `assert_eq!`'s two values, a string slice's contents,
or anything a crate formats into `panic!`. The library keeps only the standard
messages whose variable parts are numbers, and for the ones that go on with a
value it keeps the standard part and says the rest was left out:

```
message: index out of bounds: the len is 3 but the index is 7
message: called `Result::unwrap()` on an `Err` value (the value left out)
message: (left out, 48 characters)
```

## Who writes what

| Writer | Catches | Where |
|---|---|---|
| Windows runner | an unhandled exception filter (every crash that nothing handled, on any thread, the raster thread among them) and a vectored handler for the codes nothing handles on purpose (stack overflow, heap corruption); a guard thread writes the report, so a thread out of stack still gets one. Then Windows handles the crash as before | `windows/runner/crash_report.cpp` |
| Linux and macOS runners | SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT on an alternate signal stack, written with write(2) from buffers prepared at start; then the signal is raised again with the handler that was there before | `native/crash_reports/zest_crash_posix.c` |
| Rust library | a panic hook (before the panic goes on as before: unwound and caught where the library catches, else the process ends) | `packages/zest_native/rust/src/crash.rs` |
| Dart (the in-app side) | errors Flutter reports and the zones and the platform dispatcher are left with, and what ends an SSH worker isolate | `lib/services/crash_reports/dart_crash_capture.dart` |
| Android (the in-app side, at the next start) | a crash, a native crash and an ANR as `ApplicationExitInfo` records them (Android 11 and later) | `android/app/src/main/kotlin/com/affluentlabs/zestssh/CrashRecordsChannel.kt`, `lib/services/crash_reports/phone_crash_records.dart` |
| iOS (the in-app side, when MetricKit hands them over) | `MXCrashDiagnostic` | `ios/Runner/AppDelegate.swift` (`CrashRecordsChannel`), `lib/services/crash_reports/phone_crash_records.dart` |

Not caught: a fast fail (`__fastfail`, 0xc0000409: the CRT's `abort()`, a
Dart VM assertion, Rust's own abort) ends a Windows process without running any
handler, which is why the Rust library writes its report in the panic hook.
The Windows runner catches `abort()` through SIGABRT only in modules on the
shared CRT (the runner itself); the Flutter engine, and the Dart VM in it,
carries its own CRT, so a Dart VM abort on Windows leaves no report (Windows
Error Reporting's own record is all there is; catching it would take a WER
runtime exception module, a DLL Windows loads into its own reporting process). A stack overflow on a Linux or macOS thread other
than the main one ends the process without a report (the alternate stack is
the main thread's).

## The in-app side (what the app does)

`lib/services/crash_reports/` and `lib/ui/widgets/crash_reports_view.dart`.

1. At start (`startCrashReports`, from `main.dart`, on computers and phones),
   `installCrashReports(folder, app: '<version>+<build>', os: ErrorReport.systemLabel())`
   with the folder above (`ProfilePaths.base()`/`crash-reports`, on a phone
   the app's support folder), so a Rust panic is written too.
2. The app's own errors that nothing caught are written with `source: dart`
   (`DartCrashCapture`): `FlutterError.onError` (not the ones Flutter calls
   silent), the main zone's and the pop-out windows' zones' handlers,
   `PlatformDispatcher.onError`, and what ends an SSH worker isolate. In a
   release or profile build only; at most 5 a run, the same error once. How
   an error is logged or shown does not change.
3. On a phone, at start, the system's own records of the app's crashes are
   read into reports (`PhoneCrashRecords`): Android 11 and later's
   `ApplicationExitInfo` (`source: android`) and iOS's MetricKit crash
   diagnostics (`source: ios`). Each once: what was read is noted in the
   folder (`android-exits-seen`, the time of the newest exit read;
   `ios-seen`, a hash of each diagnostic read). A start that finds no note
   reads nothing and notes what is there.
4. On start, the reports with a `.new` are said once, in one notice
   ("ZestSSH closed unexpectedly last time"; "ran into an error" when every
   one is the app's own Dart error), with View, Report it and Copy details;
   then the `.new` files are deleted.
5. Settings, About: Crash reports (the list, each with View, Copy details,
   Save file, Report it and Delete, and Delete all) and, on Windows, the switch
   that makes and removes `keep-dumps`. Reset all settings removes
   `keep-dumps`.
6. Report it opens the bug report form with the report attached: it is shown
   first in "See exactly what's sent", can be unticked, and goes (as the
   ticket's diagnostics, never in a public post) only when Send is pressed.
7. Delete all local data deletes the folder: on a phone always, on a computer
   with Everything (every profile goes). The folder is the device's, beside
   the profiles, not a profile's: a change of profile shows the same reports.

### What a phone's record keeps

| Record | Kept | Never kept |
|---|---|---|
| Android native crash (`REASON_CRASH_NATIVE`, its tombstone: a protocol buffer from Android 12, text before) | the signal's number, name and code, the fault address, the crashing thread's id and frames (the library's file name and the offset, `libflutter.so+0x3a1f2c`), each library's build id, the process's uptime, the architecture | registers, memory, the other threads, open files, logs, the command line, the abort message, function names |
| Android ANR (`REASON_ANR`, its thread dump) | the main thread's system id and its native frames | Java frames, other threads, every other line |
| Android Java crash (`REASON_CRASH`) | the exception's class, where the description begins with one (`java.lang.IllegalStateException`) | the message |
| iOS (`MXCrashDiagnostic`) | the app's version and build, the system's version, the Mach exception's name and code, the signal, the attributed thread's call stack as module and offset into its text segment, each module's UUID | the device's type, the termination reason, the memory regions, the exception's reason or message |

An exit from before the app's last update names `app: an earlier version than <version>`.
iOS hands its diagnostics over at most once a day: a crash may be told a start later.

## Symbols

A release keeps, never ships and never publishes the symbols that turn a
report into function names: the Dart split debug info of each platform, the
Windows runner's and `zest_native.dll`'s PDBs (with the shipped `.exe` and
`.dll` beside them), Linux's `libzest_native.so.debug`, and macOS's dSYMs.
A release build makes them outside what ships: the runner's PDB in
`build/windows/x64/runner-symbols/Release` (windows/runner/CMakeLists.txt), the
Rust library's in cargo's folder under `.dart_tool/hooks_runner/shared/zest_native`
(`symbolsEnvironment` in packages/zest_native/hook/build.dart: a PDB on
Windows, a `.debug` file split off with objcopy on Linux, a dSYM on macOS).
`dart run tool/crash/symbolize.dart <report.txt> <symbols folder>` prints a
function and line per frame with whatever tools are installed (cdb or
llvm-symbolizer on Windows, addr2line or llvm-symbolizer elsewhere,
`flutter symbolize` for Dart).
