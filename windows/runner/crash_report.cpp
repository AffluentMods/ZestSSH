#include "crash_report.h"

#include <windows.h>

#include <dbghelp.h>
#include <tlhelp32.h>
#include <intrin.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#include <algorithm>
#include <string>
#include <vector>

namespace crash_report {
namespace {

// The format (docs/crash-reports.md).
constexpr char kMagic[] = "ZestSSH crash report 1\n";
constexpr size_t kTextSize = 64 * 1024;
constexpr int kMaxFrames = 64;
// The other threads (5.4): how many are listed, how deep, and the room the
// report keeps for its modules and its end however many there are.
constexpr int kMaxThreads = 128;
constexpr int kThreadFrames = 12;
constexpr size_t kModulesRoom = 12 * 1024;
constexpr size_t kKept = 10;
// How long a crashing thread waits for the guard thread to write the report.
// Past it the crash goes on to Windows without the report (the guard thread
// is stuck, on a lock the crashing thread holds, say).
constexpr DWORD kWaitMs = 10000;
// STATUS_HEAP_CORRUPTION and the code Windows records for abort().
constexpr DWORD kHeapCorruption = 0xC0000374;
constexpr DWORD kFatalAppExit = 0x40000015;

// Prepared at start: the folder and the lines every report begins with.
wchar_t g_folder[MAX_PATH + 64];
char g_header[512];
ULONGLONG g_started = 0;  // the process's start, in FILETIME units

// The report is put together here, never on the heap.
char g_text[kTextSize];
size_t g_len = 0;

// The crash the guard thread writes.
struct Request {
  EXCEPTION_RECORD* record;
  CONTEXT* context;
  DWORD thread;
  bool abort;
};
Request g_request = {};
HANDLE g_go = nullptr;
HANDLE g_done = nullptr;
volatile LONG g_claimed = 0;
volatile DWORD g_claimer = 0;

LPTOP_LEVEL_EXCEPTION_FILTER g_previous_filter = nullptr;
LONG WINAPI Filter(EXCEPTION_POINTERS* pointers);

// --- Text, without the heap ---------------------------------------------

void Put(const char* s) {
  while (*s != '\0' && g_len + 1 < kTextSize) {
    g_text[g_len++] = *s++;
  }
}

void PutHex(ULONG64 value, int min_digits) {
  char digits[17];
  int n = 0;
  do {
    digits[n++] = "0123456789abcdef"[value & 0xF];
    value >>= 4;
  } while (value != 0 && n < 16);
  while (n < min_digits && n < 16) {
    digits[n++] = '0';
  }
  char out[19] = {'0', 'x'};
  int k = 2;
  while (n > 0) {
    out[k++] = digits[--n];
  }
  out[k] = '\0';
  Put(out);
}

void PutDec(ULONG64 value) {
  char digits[21];
  int n = 0;
  do {
    digits[n++] = static_cast<char>('0' + value % 10);
    value /= 10;
  } while (value != 0);
  char out[21];
  int k = 0;
  while (n > 0) {
    out[k++] = digits[--n];
  }
  out[k] = '\0';
  Put(out);
}

void PutTwo(WORD value) {
  char out[3] = {static_cast<char>('0' + value / 10 % 10),
                 static_cast<char>('0' + value % 10), '\0'};
  Put(out);
}

// --- What an address is --------------------------------------------------

// The file name (UTF-8, no folder, spaces as _) and load address of the
// module holding |address|; false when no module does.
bool ModuleOf(ULONG64 address, char* name, int name_size, ULONG64* base) {
  HMODULE module = nullptr;
  if (!::GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            reinterpret_cast<LPCWSTR>(address), &module) ||
      module == nullptr) {
    return false;
  }
  wchar_t path[MAX_PATH + 1];
  const DWORD length = ::GetModuleFileNameW(module, path, MAX_PATH);
  if (length == 0) {
    return false;
  }
  path[std::min<DWORD>(length, MAX_PATH)] = L'\0';
  const wchar_t* file = path;
  for (const wchar_t* c = path; *c != L'\0'; ++c) {
    if (*c == L'\\' || *c == L'/') {
      file = c + 1;
    }
  }
  if (::WideCharToMultiByte(CP_UTF8, 0, file, -1, name, name_size, nullptr,
                            nullptr) <= 0) {
    return false;
  }
  for (char* c = name; *c != '\0'; ++c) {
    if (*c == ' ' || static_cast<unsigned char>(*c) < 0x20) {
      *c = '_';
    }
  }
  *base = reinterpret_cast<ULONG64>(module);
  return true;
}

// A frame's place: module+offset, [allocation]+offset, or ?+address.
void PutPlace(ULONG64 address) {
  char name[MAX_PATH * 3];
  ULONG64 base = 0;
  if (ModuleOf(address, name, static_cast<int>(sizeof(name)), &base)) {
    Put(name);
    Put("+");
    PutHex(address - base, 1);
    return;
  }
  MEMORY_BASIC_INFORMATION info = {};
  if (::VirtualQuery(reinterpret_cast<LPCVOID>(address), &info,
                     sizeof(info)) == sizeof(info) &&
      info.State == MEM_COMMIT && info.AllocationBase != nullptr) {
    const ULONG64 region = reinterpret_cast<ULONG64>(info.AllocationBase);
    Put("[");
    PutHex(region, 16);
    Put("]+");
    PutHex(address - region, 1);
    return;
  }
  Put("?+");
  PutHex(address, 16);
}

struct PeFacts {
  DWORD time;
  DWORD size;
  bool has_pdb;
  GUID guid;
  DWORD age;
  char pdb[96];
};

// The PE header's facts of the module loaded at |base| (its time stamp, its
// size, its PDB's id and file name). False where they cannot be read.
bool ReadPeFacts(ULONG64 base, PeFacts* out) {
  __try {
    const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) {
      return false;
    }
    const auto* nt =
        reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) {
      return false;
    }
    out->time = nt->FileHeader.TimeDateStamp;
    out->size = nt->OptionalHeader.SizeOfImage;
    out->has_pdb = false;
    const IMAGE_DATA_DIRECTORY& dir =
        nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_DEBUG];
    if (dir.VirtualAddress == 0 || dir.Size == 0) {
      return true;
    }
    const auto* entries =
        reinterpret_cast<const IMAGE_DEBUG_DIRECTORY*>(base + dir.VirtualAddress);
    const DWORD count = dir.Size / sizeof(IMAGE_DEBUG_DIRECTORY);
    for (DWORD i = 0; i < count && i < 16; ++i) {
      const IMAGE_DEBUG_DIRECTORY& entry = entries[i];
      if (entry.Type != IMAGE_DEBUG_TYPE_CODEVIEW ||
          entry.AddressOfRawData == 0 || entry.SizeOfData < 25) {
        continue;
      }
      const auto* cv =
          reinterpret_cast<const unsigned char*>(base + entry.AddressOfRawData);
      if (cv[0] != 'R' || cv[1] != 'S' || cv[2] != 'D' || cv[3] != 'S') {
        continue;
      }
      memcpy(&out->guid, cv + 4, sizeof(GUID));
      memcpy(&out->age, cv + 20, sizeof(DWORD));
      // The PDB's file name only: the path it was built at is no business
      // of a report.
      const char* path = reinterpret_cast<const char*>(cv + 24);
      const DWORD room = entry.SizeOfData - 24;
      DWORD start = 0;
      DWORD end = 0;
      while (end < room && path[end] != '\0') {
        if (path[end] == '\\' || path[end] == '/') {
          start = end + 1;
        }
        ++end;
      }
      DWORD k = 0;
      for (DWORD j = start; j < end && k + 1 < sizeof(out->pdb); ++j) {
        const char c = path[j];
        out->pdb[k++] = (c == ' ' || static_cast<unsigned char>(c) < 0x20) ? '_' : c;
      }
      out->pdb[k] = '\0';
      out->has_pdb = k > 0;
      break;
    }
    return true;
  } __except (EXCEPTION_EXECUTE_HANDLER) {
    return false;
  }
}

// Where the thread |id| was started (its Win32 start address), or 0: names
// whose thread it is (a graphics driver's worker, the engine's, the app's)
// where its stack cannot be walked.
ULONG64 StartOf(HANDLE thread) {
  using QueryFn = LONG(NTAPI*)(HANDLE, ULONG, PVOID, ULONG, PULONG);
  HMODULE ntdll = ::GetModuleHandleW(L"ntdll.dll");
  if (ntdll == nullptr || thread == nullptr) {
    return 0;
  }
  auto query = reinterpret_cast<QueryFn>(
      ::GetProcAddress(ntdll, "NtQueryInformationThread"));
  if (query == nullptr) {
    return 0;
  }
  // ThreadQuerySetWin32StartAddress.
  constexpr ULONG kStartAddress = 9;
  ULONG64 start = 0;
  const LONG status = query(thread, kStartAddress, &start, sizeof(start), nullptr);
  return status >= 0 ? start : 0;
}

ULONG64 ThreadStart(DWORD id) {
  HANDLE thread = ::OpenThread(THREAD_QUERY_INFORMATION, FALSE, id);
  if (thread == nullptr) {
    thread = ::OpenThread(THREAD_QUERY_LIMITED_INFORMATION, FALSE, id);
  }
  if (thread == nullptr) {
    return 0;
  }
  const ULONG64 start = StartOf(thread);
  ::CloseHandle(thread);
  return start;
}

// Walks the stack from |context| (a copy, changed as it goes) into |frames|.
int Walk(CONTEXT* context, ULONG64* frames, int max);

// Another thread of the process at the moment of the crash: where it was
// started and its stack, as addresses only (5.4).
struct ThreadStack {
  DWORD id;
  ULONG64 start;
  int count;
  ULONG64 frames[kThreadFrames];
};
ThreadStack g_threads[kMaxThreads];

void PutModulesAndEnd(const ULONG64* frames, int frame_count, int threads);

// Every thread of the process but |skip_a| and |skip_b| (the crashing one,
// listed already, and the guard thread writing): each held for as long as its
// registers are read and its stack walked, then let go, one at a time. Only
// addresses are kept here: naming their modules takes the loader's lock,
// which a thread held could have, so that waits until every one runs again.
int CaptureThreads(DWORD skip_a, DWORD skip_b) {
  const DWORD me = ::GetCurrentProcessId();
  HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
  if (snap == INVALID_HANDLE_VALUE) {
    return 0;
  }
  int count = 0;
  THREADENTRY32 entry = {};
  entry.dwSize = sizeof(entry);
  for (BOOL more = ::Thread32First(snap, &entry); more && count < kMaxThreads;
       more = ::Thread32Next(snap, &entry)) {
    if (entry.th32OwnerProcessID != me || entry.th32ThreadID == skip_a ||
        entry.th32ThreadID == skip_b) {
      continue;
    }
    HANDLE thread = ::OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT |
                                     THREAD_QUERY_INFORMATION,
                                 FALSE, entry.th32ThreadID);
    if (thread == nullptr) {
      continue;
    }
    ThreadStack& t = g_threads[count];
    t.id = entry.th32ThreadID;
    t.start = StartOf(thread);
    t.count = 0;
    if (::SuspendThread(thread) != static_cast<DWORD>(-1)) {
      CONTEXT context = {};
      context.ContextFlags = CONTEXT_FULL;
      if (::GetThreadContext(thread, &context)) {
        t.count = Walk(&context, t.frames, kThreadFrames);
      }
      ::ResumeThread(thread);
    }
    ::CloseHandle(thread);
    ++count;
  }
  ::CloseHandle(snap);
  return count;
}

// Walks the stack from |context| (a copy, changed as it goes) into |frames|.
int Walk(CONTEXT* context, ULONG64* frames, int max) {
  int count = 0;
  __try {
#if defined(_M_X64)
    while (count < max) {
      const ULONG64 pc = context->Rip;
      const ULONG64 sp = context->Rsp;
      // A zero after the first frame is the stack's end. As the first, it is
      // a call through a null pointer: the caller's return address is on top
      // of the stack, as for a leaf function (below), so the walk goes on to
      // name who called it.
      if (pc == 0 && count > 0) {
        break;
      }
      frames[count++] = pc;
      ULONG64 image_base = 0;
      PRUNTIME_FUNCTION entry = ::RtlLookupFunctionEntry(pc, &image_base, nullptr);
      if (entry != nullptr) {
        PVOID handler_data = nullptr;
        ULONG64 establisher = 0;
        ::RtlVirtualUnwind(UNW_FLAG_NHANDLER, image_base, pc, entry, context,
                           &handler_data, &establisher, nullptr);
      } else {
        // A leaf function: the return address is at the top of the stack.
        context->Rip = *reinterpret_cast<const ULONG64*>(sp);
        context->Rsp = sp + 8;
      }
      if (context->Rip == pc && context->Rsp == sp) {
        break;
      }
    }
#elif defined(_M_ARM64)
    if (max > 0 && context->Pc != 0) {
      frames[count++] = context->Pc;
    }
#endif
  } __except (EXCEPTION_EXECUTE_HANDLER) {
  }
  return count;
}

const char* KindName(DWORD code, bool abort) {
  if (abort) {
    return "SIGABRT";
  }
  switch (code) {
    case EXCEPTION_ACCESS_VIOLATION: return "EXCEPTION_ACCESS_VIOLATION";
    case EXCEPTION_IN_PAGE_ERROR: return "EXCEPTION_IN_PAGE_ERROR";
    case EXCEPTION_STACK_OVERFLOW: return "EXCEPTION_STACK_OVERFLOW";
    case kHeapCorruption: return "STATUS_HEAP_CORRUPTION";
    case EXCEPTION_ILLEGAL_INSTRUCTION: return "EXCEPTION_ILLEGAL_INSTRUCTION";
    case EXCEPTION_PRIV_INSTRUCTION: return "EXCEPTION_PRIV_INSTRUCTION";
    case EXCEPTION_INT_DIVIDE_BY_ZERO: return "EXCEPTION_INT_DIVIDE_BY_ZERO";
    case EXCEPTION_INT_OVERFLOW: return "EXCEPTION_INT_OVERFLOW";
    case EXCEPTION_DATATYPE_MISALIGNMENT: return "EXCEPTION_DATATYPE_MISALIGNMENT";
    case EXCEPTION_ARRAY_BOUNDS_EXCEEDED: return "EXCEPTION_ARRAY_BOUNDS_EXCEEDED";
    case EXCEPTION_FLT_DENORMAL_OPERAND: return "EXCEPTION_FLT_DENORMAL_OPERAND";
    case EXCEPTION_FLT_DIVIDE_BY_ZERO: return "EXCEPTION_FLT_DIVIDE_BY_ZERO";
    case EXCEPTION_FLT_INEXACT_RESULT: return "EXCEPTION_FLT_INEXACT_RESULT";
    case EXCEPTION_FLT_INVALID_OPERATION: return "EXCEPTION_FLT_INVALID_OPERATION";
    case EXCEPTION_FLT_OVERFLOW: return "EXCEPTION_FLT_OVERFLOW";
    case EXCEPTION_FLT_STACK_CHECK: return "EXCEPTION_FLT_STACK_CHECK";
    case EXCEPTION_FLT_UNDERFLOW: return "EXCEPTION_FLT_UNDERFLOW";
    case EXCEPTION_NONCONTINUABLE_EXCEPTION: return "EXCEPTION_NONCONTINUABLE_EXCEPTION";
    case EXCEPTION_INVALID_DISPOSITION: return "EXCEPTION_INVALID_DISPOSITION";
    case EXCEPTION_BREAKPOINT: return "EXCEPTION_BREAKPOINT";
    case 0xE06D7363: return "CPP_EXCEPTION";
    case 0xC0000409: return "STATUS_STACK_BUFFER_OVERRUN";
    case 0xC0000420: return "STATUS_ASSERTION_FAILURE";
    case 0xC0000602: return "STATUS_FAIL_FAST_EXCEPTION";
    default: return "EXCEPTION_UNKNOWN";
  }
}

// --- Files ----------------------------------------------------------------

// |out| = folder\report-<time>[-n]; false when nothing more fits.
bool Stem(const SYSTEMTIME& t, int n, wchar_t* out, size_t size) {
  int written = 0;
  if (n <= 1) {
    written = _snwprintf_s(out, size, _TRUNCATE,
                           L"%s\\report-%04u%02u%02uT%02u%02u%02uZ", g_folder,
                           t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute,
                           t.wSecond);
  } else {
    written = _snwprintf_s(out, size, _TRUNCATE,
                           L"%s\\report-%04u%02u%02uT%02u%02u%02uZ-%d", g_folder,
                           t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute,
                           t.wSecond, n);
  }
  return written > 0;
}

bool WithSuffix(const wchar_t* stem, const wchar_t* suffix, wchar_t* out,
                size_t size) {
  return _snwprintf_s(out, size, _TRUNCATE, L"%s%s", stem, suffix) > 0;
}

void MakeFolders() {
  // Each folder on the way that is missing (the app's local data folder on
  // a first crash), then crash-reports.
  wchar_t partial[MAX_PATH + 64];
  wcscpy_s(partial, g_folder);
  for (wchar_t* c = partial + 1; *c != L'\0'; ++c) {
    if (*c != L'\\' || c[-1] == L':' || c[-1] == L'\\') {
      continue;
    }
    *c = L'\0';
    ::CreateDirectoryW(partial, nullptr);
    *c = L'\\';
  }
  ::CreateDirectoryW(g_folder, nullptr);
}

bool KeepDumps() {
  wchar_t marker[MAX_PATH + 96];
  if (_snwprintf_s(marker, _TRUNCATE, L"%s\\keep-dumps", g_folder) <= 0) {
    return false;
  }
  return ::GetFileAttributesW(marker) != INVALID_FILE_ATTRIBUTES;
}

using MiniDumpWriteDumpFn = BOOL(WINAPI*)(HANDLE, DWORD, HANDLE, MINIDUMP_TYPE,
                                          PMINIDUMP_EXCEPTION_INFORMATION,
                                          PMINIDUMP_USER_STREAM_INFORMATION,
                                          PMINIDUMP_CALLBACK_INFORMATION);

// A minidump of the threads (their stacks and registers), never the whole
// memory: MiniDumpNormal with thread info.
bool WriteDump(const wchar_t* path, DWORD thread, EXCEPTION_POINTERS* pointers) {
  HMODULE dbghelp =
      ::LoadLibraryExW(L"dbghelp.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (dbghelp == nullptr) {
    return false;
  }
  auto write = reinterpret_cast<MiniDumpWriteDumpFn>(
      ::GetProcAddress(dbghelp, "MiniDumpWriteDump"));
  if (write == nullptr) {
    return false;
  }
  HANDLE file = ::CreateFileW(path, GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                              FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  MINIDUMP_EXCEPTION_INFORMATION info = {};
  info.ThreadId = thread;
  info.ExceptionPointers = pointers;
  info.ClientPointers = FALSE;
  const BOOL ok = write(
      ::GetCurrentProcess(), ::GetCurrentProcessId(), file,
      static_cast<MINIDUMP_TYPE>(MiniDumpNormal | MiniDumpWithThreadInfo),
      &info, nullptr, nullptr);
  ::CloseHandle(file);
  if (!ok) {
    ::DeleteFileW(path);
  }
  return ok != FALSE;
}

// --- The report -----------------------------------------------------------

void WriteReport(const Request& request) {
  if (g_folder[0] == L'\0' || request.context == nullptr) {
    return;
  }
  SYSTEMTIME now = {};
  ::GetSystemTime(&now);
  FILETIME now_file = {};
  ::GetSystemTimeAsFileTime(&now_file);
  const ULONGLONG now_units =
      (static_cast<ULONGLONG>(now_file.dwHighDateTime) << 32) |
      now_file.dwLowDateTime;

  MakeFolders();
  wchar_t stem[MAX_PATH + 96];
  wchar_t path[MAX_PATH + 128];
  HANDLE file = INVALID_HANDLE_VALUE;
  for (int n = 1; n <= 9 && file == INVALID_HANDLE_VALUE; ++n) {
    if (!Stem(now, n, stem, _countof(stem)) ||
        !WithSuffix(stem, L".txt", path, _countof(path))) {
      return;
    }
    file = ::CreateFileW(path, GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                         FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE && ::GetLastError() != ERROR_FILE_EXISTS) {
      return;
    }
  }
  if (file == INVALID_HANDLE_VALUE) {
    return;
  }

  const DWORD code =
      request.record != nullptr ? request.record->ExceptionCode : 0;
  CONTEXT context = *request.context;
  ULONG64 frames[kMaxFrames];
  const int frame_count = Walk(&context, frames, kMaxFrames);
  ULONG64 fault = 0;
  if (request.record != nullptr && !request.abort) {
    fault = reinterpret_cast<ULONG64>(request.record->ExceptionAddress);
  } else if (frame_count > 0) {
    fault = frames[0];
  }

  // The minidump, when the person turned it on, before the report that
  // names it.
  bool dumped = false;
  wchar_t dump_path[MAX_PATH + 128];
  if (KeepDumps() && WithSuffix(stem, L".dmp", dump_path, _countof(dump_path))) {
    EXCEPTION_POINTERS pointers = {request.record, request.context};
    dumped = WriteDump(dump_path, request.thread, &pointers);
  }

  g_len = 0;
  Put(kMagic);
  Put(g_header);
  Put("time: ");
  PutDec(now.wYear);
  Put("-");
  PutTwo(now.wMonth);
  Put("-");
  PutTwo(now.wDay);
  Put("T");
  PutTwo(now.wHour);
  Put(":");
  PutTwo(now.wMinute);
  Put(":");
  PutTwo(now.wSecond);
  Put("Z\nuptime-ms: ");
  PutDec(g_started != 0 && now_units > g_started ? (now_units - g_started) / 10000
                                                 : 0);
  Put("\nthread: ");
  PutDec(request.thread);
  const ULONG64 started = ThreadStart(request.thread);
  if (started != 0) {
    Put("\nthread-start: ");
    PutPlace(started);
  }
  Put("\nkind: ");
  Put(KindName(code, request.abort));
  Put("\ncode: ");
  PutHex(request.abort ? kFatalAppExit : code, 8);
  Put("\n");
  if (request.record != nullptr &&
      (code == EXCEPTION_ACCESS_VIOLATION || code == EXCEPTION_IN_PAGE_ERROR) &&
      request.record->NumberParameters >= 2) {
    const ULONG_PTR how = request.record->ExceptionInformation[0];
    Put("access: ");
    Put(how == 0 ? "read " : (how == 1 ? "write " : (how == 8 ? "execute " : "unknown ")));
    PutHex(request.record->ExceptionInformation[1], 16);
    Put("\n");
  }
  Put("address: ");
  PutPlace(fault);
  Put("\n");
  if (dumped) {
    const wchar_t* name = wcsrchr(dump_path, L'\\');
    char dump_name[96];
    if (name != nullptr &&
        ::WideCharToMultiByte(CP_UTF8, 0, name + 1, -1, dump_name,
                              static_cast<int>(sizeof(dump_name)), nullptr,
                              nullptr) > 0) {
      Put("dump: ");
      Put(dump_name);
      Put("\n");
    }
  }
  if (frame_count > 0) {
    Put("frames:\n");
    for (int i = 0; i < frame_count; ++i) {
      Put("  ");
      PutDec(static_cast<ULONG64>(i));
      Put(" ");
      PutPlace(frames[i]);
      Put("\n");
    }
  }
  // Written once as it is, so that a report is there whatever happens next;
  // then again with the other threads (5.4).
  const size_t start_len = g_len;
  PutModulesAndEnd(frames, frame_count, 0);
  DWORD written = 0;
  ::WriteFile(file, g_text, static_cast<DWORD>(g_len), &written, nullptr);
  ::FlushFileBuffers(file);

  const int thread_count =
      CaptureThreads(request.thread, ::GetCurrentThreadId());
  if (thread_count > 0) {
    g_len = start_len;
    int listed = 0;
    for (int i = 0; i < thread_count; ++i) {
      if (g_len + kModulesRoom >= kTextSize) {
        break;
      }
      if (i == 0) {
        Put("threads:\n");
      }
      const ThreadStack& t = g_threads[i];
      Put("  ");
      PutDec(t.id);
      Put(" start ");
      PutPlace(t.start);
      Put("\n");
      for (int f = 0; f < t.count; ++f) {
        Put("  ");
        PutDec(t.id);
        Put(" ");
        PutDec(static_cast<ULONG64>(f));
        Put(" ");
        PutPlace(t.frames[f]);
        Put("\n");
      }
      ++listed;
    }
    if (listed < thread_count) {
      Put("threads-left-out: ");
      PutDec(static_cast<ULONG64>(thread_count - listed));
      Put("\n");
    }
    PutModulesAndEnd(frames, frame_count, listed);
    if (::SetFilePointer(file, 0, nullptr, FILE_BEGIN) == 0) {
      ::WriteFile(file, g_text, static_cast<DWORD>(g_len), &written, nullptr);
      ::SetEndOfFile(file);
      ::FlushFileBuffers(file);
    }
  }
  ::CloseHandle(file);

  // Not yet shown: the app says so once on its next start.
  wchar_t marker[MAX_PATH + 128];
  if (WithSuffix(stem, L".new", marker, _countof(marker))) {
    HANDLE m = ::CreateFileW(marker, GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                             FILE_ATTRIBUTE_NORMAL, nullptr);
    if (m != INVALID_HANDLE_VALUE) {
      ::CloseHandle(m);
    }
  }
}

// The modules the crashing thread's frames and the first |threads| other
// threads name (their start and their frames), each once, with what
// identifies the build; then the end.
void PutModulesAndEnd(const ULONG64* frames, int frame_count, int threads) {
  constexpr int kMaxModules = 96;
  ULONG64 bases[kMaxModules];
  int base_count = 0;
  const int places = frame_count + threads * (kThreadFrames + 1);
  for (int k = 0; k < places && base_count < kMaxModules; ++k) {
    ULONG64 address = 0;
    if (k < frame_count) {
      address = frames[k];
    } else {
      const int at = k - frame_count;
      const ThreadStack& t = g_threads[at / (kThreadFrames + 1)];
      const int f = at % (kThreadFrames + 1);
      if (f == 0) {
        address = t.start;
      } else if (f - 1 < t.count) {
        address = t.frames[f - 1];
      }
    }
    if (address == 0) {
      continue;
    }
    char name[MAX_PATH * 3];
    ULONG64 base = 0;
    if (!ModuleOf(address, name, static_cast<int>(sizeof(name)), &base)) {
      continue;
    }
    bool seen = false;
    for (int j = 0; j < base_count; ++j) {
      seen = seen || bases[j] == base;
    }
    if (seen) {
      continue;
    }
    bases[base_count++] = base;
    if (base_count == 1) {
      Put("modules:\n");
    }
    Put("  ");
    Put(name);
    PeFacts facts = {};
    if (ReadPeFacts(base, &facts)) {
      if (facts.has_pdb) {
        char guid[33];
        const unsigned char* b = facts.guid.Data4;
        _snprintf_s(guid, _TRUNCATE,
                    "%08lX%04X%04X%02X%02X%02X%02X%02X%02X%02X%02X",
                    facts.guid.Data1, facts.guid.Data2, facts.guid.Data3, b[0],
                    b[1], b[2], b[3], b[4], b[5], b[6], b[7]);
        Put(" pdb=");
        Put(facts.pdb);
        Put(":");
        Put(guid);
        Put(":");
        PutDec(facts.age);
      }
      Put(" time=");
      PutHex(facts.time, 8);
      Put(" size=");
      PutHex(facts.size, 1);
    }
    Put("\n");
  }
  Put("end\n");
}

DWORD WINAPI GuardThread(LPVOID) {
  ::WaitForSingleObject(g_go, INFINITE);
  WriteReport(g_request);
  ::SetEvent(g_done);
  return 0;
}

// Called on the crashing thread: the guard thread writes, this one waits.
// The first crash is written; one on another thread meanwhile waits for it.
void HandOver(EXCEPTION_RECORD* record, CONTEXT* context, bool abort) {
  const DWORD me = ::GetCurrentThreadId();
  if (::InterlockedCompareExchange(&g_claimed, 1, 0) != 0) {
    if (g_claimer != me && g_done != nullptr) {
      ::WaitForSingleObject(g_done, kWaitMs);
    }
    return;
  }
  g_claimer = me;
  g_request.record = record;
  g_request.context = context;
  g_request.thread = me;
  g_request.abort = abort;
  if (g_go != nullptr && g_done != nullptr) {
    ::SetEvent(g_go);
    ::WaitForSingleObject(g_done, kWaitMs);
  } else {
    WriteReport(g_request);
  }
}

// First chance, for the codes nothing handles on purpose: a thread out of
// stack is reported while it still has the little room it was given. Every
// other exception waits for the unhandled exception filter: system and driver
// code handles access violations of its own at their first chance.
LONG CALLBACK Vectored(EXCEPTION_POINTERS* pointers) {
  const DWORD code = pointers->ExceptionRecord->ExceptionCode;
  if (code == EXCEPTION_STACK_OVERFLOW || code == kHeapCorruption) {
    HandOver(pointers->ExceptionRecord, pointers->ContextRecord, false);
  }
  return EXCEPTION_CONTINUE_SEARCH;
}

LONG WINAPI Filter(EXCEPTION_POINTERS* pointers) {
  HandOver(pointers->ExceptionRecord, pointers->ContextRecord, false);
  if (g_previous_filter != nullptr && g_previous_filter != Filter) {
    return g_previous_filter(pointers);
  }
  return EXCEPTION_CONTINUE_SEARCH;
}

// abort() of a module on the shared CRT raises SIGABRT before it ends the
// process with a fast fail, which no exception handler sees.
void OnAbort(int) {
  CONTEXT context = {};
  ::RtlCaptureContext(&context);
  EXCEPTION_RECORD record = {};
  record.ExceptionCode = kFatalAppExit;
  HandOver(&record, &context, true);
}

// The lines every report begins with, from what is known at start.
void PrepareHeader() {
  using RtlGetVersionFn = LONG(WINAPI*)(OSVERSIONINFOW*);
  OSVERSIONINFOW version = {};
  version.dwOSVersionInfoSize = sizeof(version);
  HMODULE ntdll = ::GetModuleHandleW(L"ntdll.dll");
  auto get_version =
      ntdll != nullptr ? reinterpret_cast<RtlGetVersionFn>(
                             ::GetProcAddress(ntdll, "RtlGetVersion"))
                       : nullptr;
  if (get_version == nullptr || get_version(&version) != 0) {
    version.dwMajorVersion = 0;
  }
#if defined(_M_X64)
  const char* arch = "x86_64";
#elif defined(_M_ARM64)
  const char* arch = "arm64";
#else
  const char* arch = "unknown";
#endif
  _snprintf_s(g_header, _TRUNCATE,
              "app: %s\nos: Windows %lu.%lu.%lu\narch: %s\nsource: windows-runner\n",
              FLUTTER_VERSION, version.dwMajorVersion, version.dwMinorVersion,
              version.dwBuildNumber, arch);
}

// Deletes all but the newest kKept reports, with their companions.
void KeepNewest() {
  std::wstring pattern = std::wstring(g_folder) + L"\\report-*.txt";
  WIN32_FIND_DATAW found = {};
  HANDLE search = ::FindFirstFileW(pattern.c_str(), &found);
  if (search == INVALID_HANDLE_VALUE) {
    return;
  }
  std::vector<std::wstring> names;
  do {
    if ((found.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
      names.emplace_back(found.cFileName);
    }
  } while (::FindNextFileW(search, &found));
  ::FindClose(search);
  if (names.size() <= kKept) {
    return;
  }
  std::sort(names.begin(), names.end());
  for (size_t i = 0; i + kKept < names.size(); ++i) {
    const std::wstring stem =
        std::wstring(g_folder) + L"\\" + names[i].substr(0, names[i].size() - 4);
    ::DeleteFileW((stem + L".txt").c_str());
    ::DeleteFileW((stem + L".new").c_str());
    ::DeleteFileW((stem + L".dmp").c_str());
  }
}

}  // namespace

void Install() {
  // The app's local data folder, as the app has it (ProfilePaths.base()).
  wchar_t local[MAX_PATH];
  const DWORD length = ::GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
  if (length == 0 || length >= MAX_PATH ||
      _snwprintf_s(g_folder, _TRUNCATE,
                   L"%s\\com.affluentlabs.zestssh\\crash-reports", local) <= 0) {
    g_folder[0] = L'\0';
    return;
  }
  FILETIME created = {};
  FILETIME unused1 = {};
  FILETIME unused2 = {};
  FILETIME unused3 = {};
  if (::GetProcessTimes(::GetCurrentProcess(), &created, &unused1, &unused2,
                        &unused3)) {
    g_started = (static_cast<ULONGLONG>(created.dwHighDateTime) << 32) |
                created.dwLowDateTime;
  }
  PrepareHeader();
  KeepNewest();

  // Room for the handler on the main thread once its stack has run out.
  ULONG guarantee = 64 * 1024;
  ::SetThreadStackGuarantee(&guarantee);

  g_go = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  g_done = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (g_go != nullptr && g_done != nullptr) {
    HANDLE thread = ::CreateThread(nullptr, 256 * 1024, GuardThread, nullptr,
                                   STACK_SIZE_PARAM_IS_A_RESERVATION, nullptr);
    if (thread != nullptr) {
      ::CloseHandle(thread);
    } else {
      ::CloseHandle(g_go);
      ::CloseHandle(g_done);
      g_go = nullptr;
      g_done = nullptr;
    }
  }

  ::AddVectoredExceptionHandler(1, Vectored);
  g_previous_filter = ::SetUnhandledExceptionFilter(Filter);
  signal(SIGABRT, OnAbort);
}

void Reassert() {
  if (g_folder[0] == L'\0') {
    return;
  }
  LPTOP_LEVEL_EXCEPTION_FILTER current = ::SetUnhandledExceptionFilter(Filter);
  if (current != Filter && current != nullptr) {
    g_previous_filter = current;
  }
}

#ifdef ZEST_CRASH_TEST_TRIGGER
namespace {

__declspec(noinline) int Recurse(volatile int depth) {
  volatile char pad[4096];
  pad[0] = static_cast<char>(depth);
  if (depth < 0) {
    return 0;
  }
  return Recurse(depth + 1) + pad[0];
}

DWORD WINAPI CrashOnThread(LPVOID) {
  volatile int* nowhere = reinterpret_cast<volatile int*>(0x10);
  return static_cast<DWORD>(*nowhere);
}

}  // namespace

void CrashForTestIfAsked() {
  const wchar_t* line = ::GetCommandLineW();
  const wchar_t* flag = wcsstr(line, L"--zest-crash-test=");
  if (flag == nullptr) {
    return;
  }
  flag += wcslen(L"--zest-crash-test=");
  // No Windows error dialog and no CRT message box: the test runs unattended.
  ::SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
  _set_abort_behavior(0, _WRITE_ABORT_MSG | _CALL_REPORTFAULT);
  if (wcsncmp(flag, L"access-violation", 16) == 0) {
    volatile int* nowhere = reinterpret_cast<volatile int*>(0x10);
    *nowhere = 1;
  } else if (wcsncmp(flag, L"thread-access-violation", 23) == 0) {
    HANDLE thread = ::CreateThread(nullptr, 0, CrashOnThread, nullptr, 0, nullptr);
    if (thread != nullptr) {
      ::WaitForSingleObject(thread, INFINITE);
    }
  } else if (wcsncmp(flag, L"null-call", 9) == 0) {
    using Fn = void (*)();
    volatile Fn nothing = nullptr;
    nothing();
  } else if (wcsncmp(flag, L"stack-overflow", 14) == 0) {
    Recurse(1);
  } else if (wcsncmp(flag, L"abort", 5) == 0) {
    abort();
  } else if (wcsncmp(flag, L"illegal-instruction", 19) == 0) {
    __ud2();
  }
}
#endif  // ZEST_CRASH_TEST_TRIGGER

}  // namespace crash_report
