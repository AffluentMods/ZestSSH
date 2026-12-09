// Local crash reports on Linux and macOS: see zest_crash_posix.h and
// docs/crash-reports.md.
//
// Everything the signal handler needs is prepared by
// zest_crash_reports_install: the folder, the report's first lines, the
// alternate stack, backtrace()'s own loading. The handler then uses only
// calls that are safe in a signal handler (open, read, write, close, mkdir,
// clock_gettime, sigaction, raise), plus backtrace() and, on macOS, dladdr(),
// which crash reporters use there the same way.
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif

#include "zest_crash_posix.h"

#include <dirent.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>

#if defined(__linux__)
#include <elf.h>
#include <link.h>
#include <sys/syscall.h>
#include <ucontext.h>
#endif

#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <mach-o/loader.h>
#include <pthread.h>
#include <sys/sysctl.h>
#endif

#ifdef ZEST_CRASH_TEST_TRIGGER
#include <pthread.h>
#endif

enum {
  kTextSize = 64 * 1024,
  kMaxFrames = 64,
  kKept = 10,
  kNameSize = 128,
  kPathSize = 1024,
};

static const int kSignals[] = {SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT};
#define kSignalCount ((int)(sizeof(kSignals) / sizeof(kSignals[0])))

// Prepared at start.
static char g_folder[kPathSize];
static char g_header[768];
static struct timespec g_started;
static struct sigaction g_previous[kSignalCount];
static char g_alt_stack[64 * 1024];

// Put together in the handler, never on the heap.
static char g_text[kTextSize];
static size_t g_len;
// The first crashing thread takes g_claimed with an atomic test-and-set (lock
// free, so safe in a signal handler): two threads crashing at once cannot
// both write the report. g_written is stored and loaded atomically too.
static unsigned char g_claimed;
static int g_written;

// One frame: its address, and where it is once known.
typedef struct {
  uintptr_t address;
  uintptr_t base;    // module or region start; 0: not known
  int is_region;     // a mapping that is no file
  char name[kNameSize];
} Frame;
static Frame g_frames[kMaxFrames];
static int g_frame_count;

// --- Text ---------------------------------------------------------------

static void put(const char* s) {
  while (*s != '\0' && g_len + 1 < sizeof(g_text)) g_text[g_len++] = *s++;
}

static void put_n(const char* s, size_t n) {
  for (size_t i = 0; i < n && s[i] != '\0' && g_len + 1 < sizeof(g_text); i++) {
    g_text[g_len++] = s[i];
  }
}

static void put_hex(uintptr_t value, int min_digits) {
  char digits[2 * sizeof(uintptr_t) + 1];
  int n = 0;
  do {
    digits[n++] = "0123456789abcdef"[value & 0xF];
    value >>= 4;
  } while (value != 0 && n < (int)(2 * sizeof(uintptr_t)));
  while (n < min_digits && n < (int)(2 * sizeof(uintptr_t))) digits[n++] = '0';
  put("0x");
  while (n > 0) {
    char c[2] = {digits[--n], '\0'};
    put(c);
  }
}

static void put_dec(unsigned long long value) {
  char digits[24];
  int n = 0;
  do {
    digits[n++] = (char)('0' + value % 10);
    value /= 10;
  } while (value != 0);
  while (n > 0) {
    char c[2] = {digits[--n], '\0'};
    put(c);
  }
}

static void put_two(int value) {
  char c[3] = {(char)('0' + value / 10 % 10), (char)('0' + value % 10), '\0'};
  put(c);
}

// Copies |src| into |dst| (|size| bytes with its end), file name only,
// spaces and control characters as _.
static void copy_file_name(char* dst, size_t size, const char* src, size_t src_len) {
  size_t start = 0;
  for (size_t i = 0; i < src_len && src[i] != '\0'; i++) {
    if (src[i] == '/') start = i + 1;
  }
  size_t k = 0;
  for (size_t i = start; i < src_len && src[i] != '\0' && k + 1 < size; i++) {
    const unsigned char c = (unsigned char)src[i];
    dst[k++] = (c == ' ' || c < 0x20 || c == 0x7f) ? '_' : (char)c;
  }
  dst[k] = '\0';
}

// Days since 1970-01-01 to a civil date (H. Hinnant's algorithm).
static void civil(long long days, int* y, int* m, int* d) {
  days += 719468;
  const long long era = (days >= 0 ? days : days - 146096) / 146097;
  const unsigned doe = (unsigned)(days - era * 146097);
  const unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  const long long year = (long long)yoe + era * 400;
  const unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  const unsigned mp = (5 * doy + 2) / 153;
  *d = (int)(doy - (153 * mp + 2) / 5 + 1);
  *m = (int)(mp < 10 ? mp + 3 : mp - 9);
  *y = (int)(year + (*m <= 2));
}

// --- Where an address is ----------------------------------------------------

#if defined(__linux__)
// Reads /proc/self/maps (open and read only) and names each frame's mapping:
// the file's name and the address its first mapping starts at, or the
// mapping's start where it is no file.
static void name_frames(void) {
  const int fd = open("/proc/self/maps", O_RDONLY | O_CLOEXEC);
  if (fd < 0) return;
  static char chunk[4096];
  static char line[kPathSize + 128];
  static char base_path[kPathSize];
  size_t line_len = 0;
  uintptr_t base_start = 0;
  base_path[0] = '\0';
  for (;;) {
    const ssize_t got = read(fd, chunk, sizeof(chunk));
    if (got <= 0) break;
    for (ssize_t i = 0; i < got; i++) {
      if (chunk[i] != '\n') {
        if (line_len + 1 < sizeof(line)) line[line_len++] = chunk[i];
        continue;
      }
      line[line_len] = '\0';
      line_len = 0;
      // start-end perms offset dev inode path
      const char* p = line;
      uintptr_t start = 0, end = 0, offset = 0;
      while (*p != '-' && *p != '\0') {
        const char c = *p++;
        start = start * 16 + (uintptr_t)(c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10);
      }
      if (*p == '-') p++;
      while (*p != ' ' && *p != '\0') {
        const char c = *p++;
        end = end * 16 + (uintptr_t)(c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10);
      }
      int field = 0;
      const char* path = NULL;
      while (*p != '\0') {
        while (*p == ' ') p++;
        if (*p == '\0') break;
        field++;  // 1 perms, 2 offset, 3 dev, 4 inode, 5 path
        if (field == 2) {
          while (*p != ' ' && *p != '\0') {
            const char c = *p++;
            offset = offset * 16 + (uintptr_t)(c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10);
          }
          continue;
        }
        if (field == 5) {
          path = p;
          break;
        }
        while (*p != ' ' && *p != '\0') p++;
      }
      const int named = path != NULL && path[0] == '/';
      if (named && offset == 0) {
        base_start = start;
        size_t k = 0;
        while (path[k] != '\0' && k + 1 < sizeof(base_path)) {
          base_path[k] = path[k];
          k++;
        }
        base_path[k] = '\0';
      }
      for (int f = 0; f < g_frame_count; f++) {
        Frame* frame = &g_frames[f];
        if (frame->base != 0 || frame->address < start || frame->address >= end) continue;
        if (named) {
          frame->base = strcmp(path, base_path) == 0 ? base_start : start - offset;
          copy_file_name(frame->name, sizeof(frame->name), path, strlen(path));
        } else if (path != NULL && path[0] == '[') {
          frame->base = start;
          copy_file_name(frame->name, sizeof(frame->name), path, strlen(path));
        } else {
          frame->base = start;
          frame->is_region = 1;
        }
      }
    }
  }
  close(fd);
}

// The GNU build id of the ELF image loaded at |base|, as hex into |out|.
static int build_id(uintptr_t base, char* out, size_t size) {
  const ElfW(Ehdr)* eh = (const ElfW(Ehdr)*)base;
  if (memcmp(eh->e_ident, ELFMAG, SELFMAG) != 0 || eh->e_phnum == 0 || eh->e_phnum > 128) {
    return 0;
  }
  const ElfW(Phdr)* ph = (const ElfW(Phdr)*)(base + eh->e_phoff);
  uintptr_t first_load = UINTPTR_MAX;
  for (int i = 0; i < eh->e_phnum; i++) {
    if (ph[i].p_type == PT_LOAD && ph[i].p_vaddr < first_load) {
      first_load = ph[i].p_vaddr & ~(uintptr_t)0xfff;
    }
  }
  if (first_load == UINTPTR_MAX) return 0;
  const uintptr_t bias = base - first_load;
  for (int i = 0; i < eh->e_phnum; i++) {
    if (ph[i].p_type != PT_NOTE) continue;
    uintptr_t note = bias + ph[i].p_vaddr;
    const uintptr_t note_end = note + ph[i].p_memsz;
    while (note + sizeof(ElfW(Nhdr)) <= note_end) {
      const ElfW(Nhdr)* nh = (const ElfW(Nhdr)*)note;
      const uintptr_t name_at = note + sizeof(ElfW(Nhdr));
      const uintptr_t desc_at = name_at + ((nh->n_namesz + 3) & ~3u);
      if (nh->n_type == NT_GNU_BUILD_ID && nh->n_namesz == 4 &&
          memcmp((const void*)name_at, "GNU", 4) == 0 && nh->n_descsz <= 64 &&
          desc_at + nh->n_descsz <= note_end) {
        const unsigned char* id = (const unsigned char*)desc_at;
        size_t k = 0;
        for (unsigned j = 0; j < nh->n_descsz && k + 2 < size; j++) {
          out[k++] = "0123456789abcdef"[id[j] >> 4];
          out[k++] = "0123456789abcdef"[id[j] & 0xF];
        }
        out[k] = '\0';
        return k > 0;
      }
      note = desc_at + ((nh->n_descsz + 3) & ~3u);
    }
  }
  return 0;
}
#endif  // __linux__

#if defined(__APPLE__)
static void name_frames(void) {
  for (int f = 0; f < g_frame_count; f++) {
    Dl_info info;
    if (dladdr((const void*)g_frames[f].address, &info) != 0 && info.dli_fbase != NULL) {
      g_frames[f].base = (uintptr_t)info.dli_fbase;
      if (info.dli_fname != NULL) {
        copy_file_name(g_frames[f].name, sizeof(g_frames[f].name), info.dli_fname,
                       strlen(info.dli_fname));
      }
    }
  }
}

// The LC_UUID of the Mach-O image loaded at |base|, as hex into |out|.
static int build_id(uintptr_t base, char* out, size_t size) {
  const struct mach_header_64* mh = (const struct mach_header_64*)base;
  if (mh->magic != MH_MAGIC_64 || mh->ncmds > 1024) return 0;
  uintptr_t cmd = base + sizeof(struct mach_header_64);
  for (uint32_t i = 0; i < mh->ncmds; i++) {
    const struct load_command* lc = (const struct load_command*)cmd;
    if (lc->cmd == LC_UUID) {
      const struct uuid_command* uc = (const struct uuid_command*)cmd;
      size_t k = 0;
      for (int j = 0; j < 16 && k + 2 < size; j++) {
        out[k++] = "0123456789abcdef"[uc->uuid[j] >> 4];
        out[k++] = "0123456789abcdef"[uc->uuid[j] & 0xF];
      }
      out[k] = '\0';
      return 1;
    }
    if (lc->cmdsize == 0) break;
    cmd += lc->cmdsize;
  }
  return 0;
}
#endif  // __APPLE__

static uintptr_t fault_pc(void* context) {
  if (context == NULL) return 0;
  const ucontext_t* uc = (const ucontext_t*)context;
#if defined(__linux__) && defined(__x86_64__)
  return (uintptr_t)uc->uc_mcontext.gregs[REG_RIP];
#elif defined(__linux__) && defined(__aarch64__)
  return (uintptr_t)uc->uc_mcontext.pc;
#elif defined(__APPLE__) && defined(__x86_64__)
  return (uintptr_t)uc->uc_mcontext->__ss.__rip;
#elif defined(__APPLE__) && defined(__arm64__)
#if defined(__darwin_arm_thread_state64_get_pc)
  return (uintptr_t)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
#else
  return (uintptr_t)uc->uc_mcontext->__ss.__pc;
#endif
#else
  (void)uc;
  return 0;
#endif
}

static unsigned long long thread_id(void) {
#if defined(__linux__)
  return (unsigned long long)syscall(SYS_gettid);
#elif defined(__APPLE__)
  uint64_t tid = 0;
  pthread_threadid_np(NULL, &tid);
  return (unsigned long long)tid;
#else
  return 0;
#endif
}

static const char* signal_name(int sig) {
  switch (sig) {
    case SIGSEGV: return "SIGSEGV";
    case SIGBUS: return "SIGBUS";
    case SIGILL: return "SIGILL";
    case SIGFPE: return "SIGFPE";
    case SIGABRT: return "SIGABRT";
    default: return "SIGNAL";
  }
}

static void put_place(const Frame* frame) {
  if (frame->base == 0) {
    put("?+");
    put_hex(frame->address, 16);
  } else if (frame->is_region || frame->name[0] == '\0') {
    put("[");
    put_hex(frame->base, 16);
    put("]+");
    put_hex(frame->address - frame->base, 1);
  } else {
    put(frame->name);
    put("+");
    put_hex(frame->address - frame->base, 1);
  }
}

// --- The handler ------------------------------------------------------------

static void write_report(int sig, siginfo_t* info, void* context) {
  if (g_folder[0] == '\0') return;
  struct timespec now, mono;
  clock_gettime(CLOCK_REALTIME, &now);
  clock_gettime(CLOCK_MONOTONIC, &mono);
  int year, month, day;
  const long long secs = (long long)now.tv_sec;
  civil(secs / 86400, &year, &month, &day);
  const int sod = (int)(secs % 86400);

  // The stack: backtrace() walks from here, through the signal's frame, into
  // the code that crashed; it starts at the crashing instruction when found.
  const uintptr_t pc = fault_pc(context);
  void* raw[kMaxFrames + 8];
  const int raw_count = backtrace(raw, kMaxFrames + 8);
  int first = -1;
  for (int i = 0; i < raw_count; i++) {
    if ((uintptr_t)raw[i] == pc) {
      first = i;
      break;
    }
  }
  g_frame_count = 0;
  if (first < 0 && pc != 0) g_frames[g_frame_count++].address = pc;
  for (int i = first < 0 ? 2 : first; i < raw_count && g_frame_count < kMaxFrames; i++) {
    g_frames[g_frame_count++].address = (uintptr_t)raw[i];
  }
  for (int i = 0; i < g_frame_count; i++) {
    g_frames[i].base = 0;
    g_frames[i].is_region = 0;
    g_frames[i].name[0] = '\0';
  }
  name_frames();

  // folder/report-<time>[-n].txt
  char stem[kPathSize + 64];
  char path[kPathSize + 80];
  int fd = -1;
  for (int n = 1; n <= 9 && fd < 0; n++) {
    g_len = 0;
    put(g_folder);
    put("/report-");
    put_dec((unsigned long long)year);
    put_two(month);
    put_two(day);
    put("T");
    put_two(sod / 3600);
    put_two(sod / 60 % 60);
    put_two(sod % 60);
    put("Z");
    if (n > 1) {
      put("-");
      put_dec((unsigned long long)n);
    }
    if (g_len + 5 >= sizeof(stem)) return;
    memcpy(stem, g_text, g_len);
    stem[g_len] = '\0';
    put(".txt");
    memcpy(path, g_text, g_len);
    path[g_len] = '\0';
    fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0 && errno != EEXIST) return;
  }
  if (fd < 0) return;

  g_len = 0;
  put("ZestSSH crash report 1\n");
  put(g_header);
  put("time: ");
  put_dec((unsigned long long)year);
  put("-");
  put_two(month);
  put("-");
  put_two(day);
  put("T");
  put_two(sod / 3600);
  put(":");
  put_two(sod / 60 % 60);
  put(":");
  put_two(sod % 60);
  put("Z\nuptime-ms: ");
  long long ms = (long long)(mono.tv_sec - g_started.tv_sec) * 1000 +
                 (mono.tv_nsec - g_started.tv_nsec) / 1000000;
  put_dec(ms > 0 ? (unsigned long long)ms : 0);
  put("\nthread: ");
  put_dec(thread_id());
  put("\nkind: ");
  put(signal_name(sig));
  put("\ncode: ");
  put_dec((unsigned long long)sig);
  put("/");
  if (info != NULL && info->si_code < 0) {
    put("-");
    put_dec((unsigned long long)(-(long long)info->si_code));
  } else {
    put_dec(info != NULL ? (unsigned long long)info->si_code : 0);
  }
  put("\n");
  if (info != NULL && sig != SIGABRT) {
    put("fault-address: ");
    put_hex((uintptr_t)info->si_addr, 16);
    put("\n");
  }
  if (g_frame_count > 0) {
    put("address: ");
    put_place(&g_frames[0]);
    put("\nframes:\n");
    for (int i = 0; i < g_frame_count; i++) {
      put("  ");
      put_dec((unsigned long long)i);
      put(" ");
      put_place(&g_frames[i]);
      put("\n");
    }
    int listed = 0;
    for (int i = 0; i < g_frame_count; i++) {
      const Frame* f = &g_frames[i];
      if (f->base == 0 || f->is_region || f->name[0] == '\0' || f->name[0] == '[') continue;
      int seen = 0;
      for (int j = 0; j < i; j++) seen = seen || g_frames[j].base == f->base;
      if (seen) continue;
      if (listed++ == 0) put("modules:\n");
      put("  ");
      put(f->name);
      char id[160];
      if (build_id(f->base, id, sizeof(id))) {
#if defined(__APPLE__)
        put(" uuid=");
#else
        put(" build-id=");
#endif
        put(id);
      }
      put("\n");
    }
  }
  put("end\n");

  size_t done = 0;
  while (done < g_len) {
    const ssize_t w = write(fd, g_text + done, g_len - done);
    if (w <= 0) {
      if (w < 0 && errno == EINTR) continue;
      break;
    }
    done += (size_t)w;
  }
  fsync(fd);
  close(fd);

  // Not yet shown: the app says so once on its next start.
  g_len = 0;
  put(stem);
  put(".new");
  memcpy(path, g_text, g_len);
  path[g_len] = '\0';
  const int marker = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  if (marker >= 0) close(marker);
}

static int index_of_signal(int sig) {
  for (int i = 0; i < kSignalCount; i++) {
    if (kSignals[i] == sig) return i;
  }
  return -1;
}

static void on_signal(int sig, siginfo_t* info, void* context) {
  const int saved_errno = errno;
  if (!__atomic_test_and_set(&g_claimed, __ATOMIC_ACQ_REL)) {
    write_report(sig, info, context);
    __atomic_store_n(&g_written, 1, __ATOMIC_RELEASE);
  } else {
    // Another thread is writing the first crash's report: give it time.
    for (int i = 0; i < 500 && !__atomic_load_n(&g_written, __ATOMIC_ACQUIRE); i++) {
      struct timespec wait = {0, 10 * 1000 * 1000};
      nanosleep(&wait, NULL);
    }
  }
  // The handler that was there before, then the signal again: a fault
  // happens again as the instruction is retried; a raised signal (abort(),
  // kill) is raised again here.
  const int i = index_of_signal(sig);
  if (i >= 0) {
    sigaction(sig, &g_previous[i], NULL);
  } else {
    signal(sig, SIG_DFL);
  }
  if (info == NULL || info->si_code <= 0 || sig == SIGABRT) raise(sig);
  errno = saved_errno;
}

// --- Setting up -------------------------------------------------------------

static int join(char* out, size_t size, const char* a, const char* b) {
  const size_t la = strlen(a), lb = strlen(b);
  if (la + lb + 1 > size) return 0;
  memcpy(out, a, la);
  memcpy(out + la, b, lb + 1);
  return 1;
}

#if !defined(__APPLE__)
static int is_dir(const char* path) {
  struct stat st;
  return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}
#endif

// The app's local data folder, as path_provider gives the app its own.
static int app_folder(char* out, size_t size) {
#if defined(__APPLE__)
  const char* home = getenv("HOME");
  if (home == NULL || home[0] != '/') return 0;
  char id[256] = "com.affluentlabs.zestssh";
  CFBundleRef bundle = CFBundleGetMainBundle();
  CFStringRef bundle_id = bundle != NULL ? CFBundleGetIdentifier(bundle) : NULL;
  if (bundle_id != NULL) {
    CFStringGetCString(bundle_id, id, sizeof(id), kCFStringEncodingUTF8);
  }
  char support[kPathSize];
  return join(support, sizeof(support), home, "/Library/Application Support/") &&
         join(out, size, support, id);
#else
  char data[kPathSize];
  const char* xdg = getenv("XDG_DATA_HOME");
  if (xdg != NULL && xdg[0] == '/') {
    if (!join(data, sizeof(data), xdg, "")) return 0;
  } else {
    const char* home = getenv("HOME");
    if (home == NULL || home[0] != '/' || !join(data, sizeof(data), home, "/.local/share")) {
      return 0;
    }
  }
  char current[kPathSize], legacy[kPathSize];
  if (!join(current, sizeof(current), data, "/com.affluentlabs.zestssh") ||
      !join(legacy, sizeof(legacy), data, "/zestssh")) {
    return 0;
  }
  return join(out, size, (!is_dir(current) && is_dir(legacy)) ? legacy : current, "");
#endif
}

static void describe_system(char* out, size_t size) {
#if defined(__APPLE__)
  char version[64] = "";
  size_t length = sizeof(version);
  if (sysctlbyname("kern.osproductversion", version, &length, NULL, 0) != 0) version[0] = '\0';
  join(out, size, "macOS ", version);
#else
  struct utsname u;
  char kernel[160] = "Linux";
  if (uname(&u) == 0) {
    join(kernel, sizeof(kernel), "Linux ", u.release);
  }
  // The distribution's name, from os-release; never the machine's name.
  char pretty[160] = "";
  const int fd = open("/etc/os-release", O_RDONLY | O_CLOEXEC);
  if (fd >= 0) {
    char buffer[4096];
    const ssize_t got = read(fd, buffer, sizeof(buffer) - 1);
    close(fd);
    if (got > 0) {
      buffer[got] = '\0';
      const char* at = strstr(buffer, "PRETTY_NAME=");
      if (at != NULL && (at == buffer || at[-1] == '\n')) {
        at += strlen("PRETTY_NAME=");
        if (*at == '"' || *at == '\'') at++;
        size_t k = 0;
        while (at[k] != '\0' && at[k] != '\n' && at[k] != '"' && at[k] != '\'' &&
               k + 1 < sizeof(pretty)) {
          pretty[k] = at[k];
          k++;
        }
        pretty[k] = '\0';
      }
    }
  }
  if (pretty[0] != '\0') {
    char with[400];
    char tail[200];
    join(tail, sizeof(tail), pretty, ")");
    join(with, sizeof(with), kernel, " (");
    join(out, size, with, tail);
  } else {
    join(out, size, kernel, "");
  }
#endif
  for (char* c = out; *c != '\0'; c++) {
    if ((unsigned char)*c < 0x20) *c = ' ';
  }
}

static int compare_names(const void* a, const void* b) {
  return strcmp((const char*)a, (const char*)b);
}

// Deletes all but the newest kKept reports, with their companions.
static void keep_newest(void) {
  DIR* dir = opendir(g_folder);
  if (dir == NULL) return;
  static char names[512][96];
  int count = 0;
  struct dirent* entry;
  while ((entry = readdir(dir)) != NULL && count < 512) {
    const char* n = entry->d_name;
    const size_t len = strlen(n);
    if (len < 12 || len >= sizeof(names[0]) || strncmp(n, "report-", 7) != 0 ||
        strcmp(n + len - 4, ".txt") != 0) {
      continue;
    }
    memcpy(names[count++], n, len + 1);
  }
  closedir(dir);
  if (count <= kKept) return;
  qsort(names, (size_t)count, sizeof(names[0]), compare_names);
  for (int i = 0; i + kKept < count; i++) {
    char folder_slash[kPathSize + 4], stem[kPathSize + 128], path[kPathSize + 160];
    const size_t len = strlen(names[i]);
    names[i][len - 4] = '\0';
    if (!join(folder_slash, sizeof(folder_slash), g_folder, "/") ||
        !join(stem, sizeof(stem), folder_slash, names[i])) {
      continue;
    }
    const char* suffixes[] = {".txt", ".new", ".dmp"};
    for (int s = 0; s < 3; s++) {
      if (join(path, sizeof(path), stem, suffixes[s])) unlink(path);
    }
  }
}

void zest_crash_reports_install(const char* app_version, const char* source,
                                const char* folder) {
  char base[kPathSize];
  if (folder != NULL) {
    if (!join(g_folder, sizeof(g_folder), folder, "")) return;
  } else if (!app_folder(base, sizeof(base)) ||
             !join(g_folder, sizeof(g_folder), base, "/crash-reports")) {
    g_folder[0] = '\0';
    return;
  }
  clock_gettime(CLOCK_MONOTONIC, &g_started);

  char system[400];
  describe_system(system, sizeof(system));
#if defined(__x86_64__)
  const char* arch = "x86_64";
#elif defined(__aarch64__) || defined(__arm64__)
  const char* arch = "arm64";
#else
  const char* arch = "unknown";
#endif
  char version[64];
  copy_file_name(version, sizeof(version), app_version != NULL ? app_version : "unknown", 63);
  g_len = 0;
  put("app: ");
  put(version);
  put("\nos: ");
  put(system);
  put("\narch: ");
  put(arch);
  put("\nsource: ");
  put_n(source != NULL ? source : "native", 32);
  put("\n");
  memcpy(g_header, g_text, g_len < sizeof(g_header) - 1 ? g_len : sizeof(g_header) - 1);
  g_header[g_len < sizeof(g_header) - 1 ? g_len : sizeof(g_header) - 1] = '\0';
  g_len = 0;

  // The folders, now (each one that is missing on the way): only the report
  // itself is written in the handler.
  char partial[kPathSize];
  join(partial, sizeof(partial), g_folder, "");
  for (char* c = partial + 1; *c != '\0'; c++) {
    if (*c != '/') continue;
    *c = '\0';
    mkdir(partial, 0700);
    *c = '/';
  }
  mkdir(g_folder, 0700);
  keep_newest();

  // backtrace() loads what it needs the first time it runs: now, not in the
  // handler.
  void* warm[4];
  backtrace(warm, 4);

  stack_t alt;
  memset(&alt, 0, sizeof(alt));
  alt.ss_sp = g_alt_stack;
  alt.ss_size = sizeof(g_alt_stack);
  sigaltstack(&alt, NULL);

  for (int i = 0; i < kSignalCount; i++) {
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = on_signal;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    sigaction(kSignals[i], &action, &g_previous[i]);
  }
}

#if defined(__APPLE__) && defined(ZEST_CRASH_AUTO_INSTALL)
// macOS: set up before main, from the app's own Info.plist, so the Swift
// runner needs no call.
__attribute__((constructor)) static void zest_crash_reports_auto_install(void) {
  char version[64] = "unknown";
  CFBundleRef bundle = CFBundleGetMainBundle();
  if (bundle != NULL) {
    char shortv[32] = "", build[32] = "";
    CFTypeRef s = CFBundleGetValueForInfoDictionaryKey(bundle, CFSTR("CFBundleShortVersionString"));
    CFTypeRef b = CFBundleGetValueForInfoDictionaryKey(bundle, CFSTR("CFBundleVersion"));
    if (s != NULL && CFGetTypeID(s) == CFStringGetTypeID()) {
      CFStringGetCString((CFStringRef)s, shortv, sizeof(shortv), kCFStringEncodingUTF8);
    }
    if (b != NULL && CFGetTypeID(b) == CFStringGetTypeID()) {
      CFStringGetCString((CFStringRef)b, build, sizeof(build), kCFStringEncodingUTF8);
    }
    if (shortv[0] != '\0') {
      char plus[40];
      join(plus, sizeof(plus), shortv, "+");
      join(version, sizeof(version), plus, build);
    }
  }
  zest_crash_reports_install(version, "macos-runner", NULL);
}
#endif

#ifdef ZEST_CRASH_TEST_TRIGGER
static void* crash_on_thread(void* unused) {
  (void)unused;
  volatile int* nowhere = (volatile int*)0x10;
  *nowhere = 1;
  return NULL;
}

void zest_crash_test_if_asked(int argc, char** argv) {
  const char* how = NULL;
  for (int i = 1; i < argc; i++) {
    if (strncmp(argv[i], "--zest-crash-test=", 18) == 0) how = argv[i] + 18;
  }
  if (how == NULL) return;
  if (strcmp(how, "segv") == 0) {
    volatile int* nowhere = (volatile int*)0x10;
    *nowhere = 1;
  } else if (strcmp(how, "thread-segv") == 0) {
    pthread_t thread;
    if (pthread_create(&thread, NULL, crash_on_thread, NULL) == 0) pthread_join(thread, NULL);
  } else if (strcmp(how, "abort") == 0) {
    abort();
  } else if (strcmp(how, "illegal") == 0) {
    __builtin_trap();
  } else if (strcmp(how, "fpe") == 0) {
    volatile int zero = 0;
    volatile int one = 1;
    one = one / zero;
  }
}
#endif
