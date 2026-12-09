//! Local crash reports (docs/crash-reports.md at the top of the repository): a panic hook that
//! writes the library's panics in the app's crash report format, in the folder the app names, on
//! the device only. Then the panic goes on as before: the hook that was there runs, the panic
//! unwinds, and where nothing catches it the process ends (an `extern "C"` edge). On Windows that
//! end is a fast fail no exception handler sees, which is why the report is written here.
//!
//! A report holds the panic's place (its file from the crate's folder on, line, column), the
//! stack as module+offset, and the panic's message only where it is one of the standard library's
//! own whose variable parts are numbers ([standard_message]): a message can carry data (an
//! error's value, a string's contents), and the report must not.

use std::ffi::{CStr, c_char};
use std::fmt::Write as _;
use std::fs::{self, OpenOptions};
use std::io::Write as _;
use std::panic::{self, PanicHookInfo};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, Once};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

/// How many reports the folder keeps.
const KEPT: usize = 10;
/// The most frames a report lists.
const MAX_FRAMES: usize = 64;
/// The longest value a report keeps, in bytes.
const MAX_VALUE: usize = 512;

struct Setup {
    folder: PathBuf,
    app: String,
    os: String,
    started: Instant,
}

static SETUP: Mutex<Option<Setup>> = Mutex::new(None);
static HOOK: Once = Once::new();

/// Sets crash reports up: panics are written to [folder] from now on, naming the app as [app]
/// ("5.0.1+327") and the system as [os]. The hook is installed once; a later call changes the
/// folder and names. Deletes all but the newest reports in [folder].
pub fn install(folder: &Path, app: &str, os: &str) {
    if let Ok(mut setup) = SETUP.lock() {
        *setup = Some(Setup {
            folder: folder.to_path_buf(),
            app: clean(app),
            os: clean(os),
            started: Instant::now(),
        });
    }
    keep_newest(folder);
    HOOK.call_once(|| {
        let previous = panic::take_hook();
        panic::set_hook(Box::new(move |info| {
            report_panic(info);
            previous(info);
        }));
    });
}

/// No more reports (a test's own folder is done with). The hook stays and does nothing.
#[cfg(test)]
pub(crate) fn stop() {
    if let Ok(mut setup) = SETUP.lock() {
        *setup = None;
    }
}

/// `zest_crash_reports_install`: [install] with NUL-terminated UTF-8 strings. 1 when set up, 0
/// when a string is missing or not UTF-8.
///
/// # Safety
/// Each pointer is null or a valid NUL-terminated string.
pub unsafe fn install_c(folder: *const c_char, app: *const c_char, os: *const c_char) -> i32 {
    // SAFETY: the caller hands null or valid NUL-terminated strings.
    let read = |p: *const c_char| (!p.is_null()).then(|| unsafe { CStr::from_ptr(p) }.to_str().ok()).flatten();
    match (read(folder), read(app), read(os)) {
        (Some(folder), Some(app), Some(os)) if !folder.is_empty() => {
            install(Path::new(folder), app, os);
            1
        }
        _ => 0,
    }
}

thread_local! {
    /// This thread is writing a report: a panic in the hook's own writing writes nothing more.
    static IN_HOOK: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Clears [IN_HOOK] when the hook is done, however it ends.
struct HookDone;

impl Drop for HookDone {
    fn drop(&mut self) {
        let _ = IN_HOOK.try_with(|f| f.set(false));
    }
}

fn report_panic(info: &PanicHookInfo<'_>) {
    // Only a panic within this thread's own report is skipped: two threads that panic at once
    // each write theirs, one after the other (a try_lock here dropped the second).
    match IN_HOOK.try_with(|f| f.replace(true)) {
        Ok(false) => {}
        _ => return,
    }
    let _done = HookDone;
    let setup = SETUP.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    let Some(setup) = setup.as_ref() else { return };
    let frames = capture_frames();
    let message = info.payload_as_str().map(standard_message).unwrap_or_else(|| "(not text)".to_string());
    let location = info.location().map(|l| format!("{}:{}:{}", crate_relative(l.file()), l.line(), l.column()));
    let _ = write_report(setup, &message, location.as_deref(), &frames);
}

fn write_report(setup: &Setup, message: &str, location: Option<&str>, frames: &[usize]) -> std::io::Result<()> {
    fs::create_dir_all(&setup.folder)?;
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let (stamp, iso) = times(now);
    let mut text = String::with_capacity(4096);
    let _ = write!(
        text,
        "ZestSSH crash report 1\napp: {}\nos: {}\narch: {}\nsource: rust-panic\ntime: {}\nuptime-ms: {}\nthread: {}\nkind: panic\nmessage: {}\n",
        setup.app,
        setup.os,
        arch(),
        iso,
        setup.started.elapsed().as_millis(),
        thread_id(),
        clean(message),
    );
    if let Some(location) = location {
        let _ = writeln!(text, "location: {}", clean(location));
    }
    let places: Vec<(String, Option<usize>)> = frames.iter().map(|&a| place(a)).collect();
    if !places.is_empty() {
        text.push_str("frames:\n");
        for (i, (p, _)) in places.iter().enumerate() {
            let _ = writeln!(text, "  {i} {p}");
        }
        let mut seen: Vec<usize> = Vec::new();
        let mut modules = String::new();
        for (p, base) in &places {
            let Some(base) = *base else { continue };
            if seen.contains(&base) {
                continue;
            }
            seen.push(base);
            let name = p.rsplit_once("+0x").map(|(n, _)| n).unwrap_or(p);
            let _ = writeln!(modules, "  {name}{}", module_facts(base));
        }
        if !modules.is_empty() {
            text.push_str("modules:\n");
            text.push_str(&modules);
        }
    }
    text.push_str("end\n");

    for n in 1..=9 {
        let stem = if n == 1 { format!("report-{stamp}") } else { format!("report-{stamp}-{n}") };
        let path = setup.folder.join(format!("{stem}.txt"));
        match OpenOptions::new().write(true).create_new(true).open(&path) {
            Ok(mut file) => {
                file.write_all(text.as_bytes())?;
                file.sync_all()?;
                drop(file);
                // Not yet shown: the app says so once on its next start.
                fs::write(setup.folder.join(format!("{stem}.new")), b"")?;
                return Ok(());
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

/// One line, at most [MAX_VALUE] bytes (cut at a character's start), control characters as
/// spaces.
fn clean(value: &str) -> String {
    let mut out = String::with_capacity(value.len().min(MAX_VALUE));
    for c in value.chars() {
        let c = if c.is_control() { ' ' } else { c };
        if out.len() + c.len_utf8() > MAX_VALUE {
            break;
        }
        out.push(c);
    }
    out
}

/// The panic's message as a report keeps it: the standard library's own messages, their numbers
/// kept; the standard part of one that goes on with a value; otherwise only how long it was.
pub fn standard_message(message: &str) -> String {
    // The whole message, its {} parts numbers only.
    const WHOLE: &[&str] = &[
        "called `Option::unwrap()` on a `None` value",
        "index out of bounds: the len is {} but the index is {}",
        "range end index {} out of range for slice of length {}",
        "range start index {} out of range for slice of length {}",
        "slice index starts at {} but ends at {}",
        "attempt to add with overflow",
        "attempt to subtract with overflow",
        "attempt to multiply with overflow",
        "attempt to divide with overflow",
        "attempt to calculate the remainder with overflow",
        "attempt to negate with overflow",
        "attempt to shift left with overflow",
        "attempt to shift right with overflow",
        "attempt to divide by zero",
        "attempt to calculate the remainder with a divisor of zero",
        "capacity overflow",
        "explicit panic",
        "internal error: entered unreachable code",
        "not implemented",
        "not yet implemented",
        "panic in a function that cannot unwind",
        "panic in a destructor during cleanup",
        "already borrowed: BorrowMutError",
        "already mutably borrowed: BorrowError",
    ];
    // The standard part; what follows can be a value.
    const START: &[&str] = &[
        "called `Result::unwrap()` on an `Err` value",
        "called `Result::unwrap_err()` on an `Ok` value",
        "assertion `left == right` failed",
        "assertion `left != right` failed",
        "assertion `left matches right` failed",
        "byte index {} is not a char boundary",
        "byte index {} is out of bounds",
        "misaligned pointer dereference",
        "unsafe precondition(s) violated",
    ];
    for t in WHOLE {
        if template_match(t, message) == Some(message.len()) {
            return message.to_string();
        }
    }
    for t in START {
        if let Some(end) = template_match(t, message) {
            return if end == message.len() {
                message.to_string()
            } else {
                format!("{} (the value left out)", &message[..end])
            };
        }
    }
    // `assert!(condition)` without a message of its own: the condition's source text.
    if let Some(rest) = message.strip_prefix("assertion failed: ") {
        if !rest.contains('\n') {
            return message.to_string();
        }
    }
    format!("(left out, {} characters)", message.chars().count())
}

/// How much of the start of [text] [template] matches, `{}` standing for one or more ASCII digits.
fn template_match(template: &str, text: &str) -> Option<usize> {
    let t = template.as_bytes();
    let s = text.as_bytes();
    let (mut i, mut j) = (0, 0);
    while i < t.len() {
        if t[i..].starts_with(b"{}") {
            let start = j;
            while j < s.len() && s[j].is_ascii_digit() {
                j += 1;
            }
            if j == start {
                return None;
            }
            i += 2;
        } else {
            if j >= s.len() || s[j] != t[i] {
                return None;
            }
            i += 1;
            j += 1;
        }
    }
    Some(j)
}

/// A panic's file from its crate's folder on: `ironrdp-session-0.13.0/src/x224/mod.rs` for a
/// crate from the registry, `zest_native/src/screen/mod.rs` for this one (whose files rustc names
/// from the crate's folder). The folders before it (the build machine's) are left out.
pub fn crate_relative(file: &str) -> String {
    let parts: Vec<&str> = file.split(['/', '\\']).collect();
    match parts.iter().rposition(|p| *p == "src") {
        Some(0) => format!("zest_native/{}", parts.join("/")),
        Some(i) => parts[i - 1..].join("/"),
        None => parts.last().copied().unwrap_or("").to_string(),
    }
}

/// The report's file name stamp (`20261202T150405Z`) and its `time:` value.
fn times(secs: u64) -> (String, String) {
    let days = (secs / 86_400) as i64;
    let sod = secs % 86_400;
    let (y, m, d) = civil(days);
    let (hh, mm, ss) = (sod / 3600, sod / 60 % 60, sod % 60);
    (
        format!("{y:04}{m:02}{d:02}T{hh:02}{mm:02}{ss:02}Z"),
        format!("{y:04}-{m:02}-{d:02}T{hh:02}:{mm:02}:{ss:02}Z"),
    )
}

/// Days since 1970-01-01 to a civil date (H. Hinnant's algorithm).
fn civil(days: i64) -> (i64, u32, u32) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (yoe + era * 400 + i64::from(m <= 2), m, d)
}

fn arch() -> &'static str {
    match std::env::consts::ARCH {
        "x86_64" => "x86_64",
        "aarch64" => "arm64",
        "arm" => "arm",
        other => other,
    }
}

/// Deletes all but the newest [KEPT] reports in [folder], with their companions.
fn keep_newest(folder: &Path) {
    let Ok(entries) = fs::read_dir(folder) else { return };
    let mut names: Vec<String> = entries
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter(|n| n.starts_with("report-") && n.ends_with(".txt"))
        .collect();
    if names.len() <= KEPT {
        return;
    }
    names.sort();
    let old = names.len() - KEPT;
    for name in &names[..old] {
        let stem = &name[..name.len() - 4];
        for suffix in [".txt", ".new", ".dmp"] {
            let _ = fs::remove_file(folder.join(format!("{stem}{suffix}")));
        }
    }
}

// --- The stack, as module+offset ---------------------------------------------------------------

#[cfg(windows)]
mod native {
    use std::ffi::c_void;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn RtlCaptureStackBackTrace(skip: u32, count: u32, frames: *mut *mut c_void, hash: *mut u32) -> u16;
        fn GetModuleHandleExW(flags: u32, address: *const u16, module: *mut *mut c_void) -> i32;
        fn GetModuleFileNameW(module: *mut c_void, name: *mut u16, size: u32) -> u32;
        fn GetCurrentThreadId() -> u32;
    }

    const FROM_ADDRESS: u32 = 0x4;
    const UNCHANGED_REFCOUNT: u32 = 0x2;

    pub fn frames(max: usize) -> Vec<usize> {
        let mut buf = [std::ptr::null_mut::<c_void>(); 64];
        let want = max.min(buf.len()) as u32;
        // SAFETY: the buffer holds [want] pointers.
        let n = unsafe { RtlCaptureStackBackTrace(0, want, buf.as_mut_ptr(), std::ptr::null_mut()) };
        buf[..n as usize].iter().map(|p| *p as usize).collect()
    }

    /// The file name of the module holding [address], and where it is loaded.
    pub fn module_of(address: usize) -> Option<(String, usize)> {
        let mut module = std::ptr::null_mut();
        // SAFETY: with FROM_ADDRESS the "name" is an address inside the module; the module's
        // reference count is left as it is.
        let ok = unsafe { GetModuleHandleExW(FROM_ADDRESS | UNCHANGED_REFCOUNT, address as *const u16, &mut module) };
        if ok == 0 || module.is_null() {
            return None;
        }
        let mut name = [0u16; 1024];
        // SAFETY: the buffer holds name.len() characters.
        let len = unsafe { GetModuleFileNameW(module, name.as_mut_ptr(), name.len() as u32) } as usize;
        if len == 0 {
            return None;
        }
        let path = String::from_utf16_lossy(&name[..len.min(name.len())]);
        let file = path.rsplit(['\\', '/']).next().unwrap_or("").replace(' ', "_");
        Some((file, module as usize))
    }

    /// The PE header's facts of the module loaded at [base]: its PDB's name and id, its time
    /// stamp and size, as a report's `modules:` entry has them ([super::pe_facts]).
    pub fn module_facts(base: usize) -> String {
        const PAGE: usize = 0x1000;
        // SAFETY: [base] is a loaded module's base (from GetModuleHandleExW): its first page (the
        // headers) is always mapped, and the image is mapped for the SizeOfImage those headers
        // give, which bounds every read pe_facts makes.
        unsafe {
            let head = std::slice::from_raw_parts(base as *const u8, PAGE);
            let Some(size) = super::pe_size_of_image(head) else {
                return String::new();
            };
            let image = std::slice::from_raw_parts(base as *const u8, size.max(PAGE));
            super::pe_facts(image).unwrap_or_default()
        }
    }

    pub fn thread_id() -> u64 {
        // SAFETY: no arguments, no state.
        u64::from(unsafe { GetCurrentThreadId() })
    }
}

#[cfg(unix)]
mod native {
    use std::ffi::{CStr, c_char, c_int, c_void};

    #[repr(C)]
    struct DlInfo {
        fname: *const c_char,
        fbase: *mut c_void,
        sname: *const c_char,
        saddr: *mut c_void,
    }

    type UnwindTraceFn = extern "C" fn(ctx: *mut c_void, arg: *mut c_void) -> c_int;

    unsafe extern "C" {
        fn _Unwind_Backtrace(trace: UnwindTraceFn, arg: *mut c_void) -> c_int;
        fn dladdr(address: *const c_void, info: *mut DlInfo) -> c_int;
    }

    #[cfg(not(all(target_arch = "arm", not(target_vendor = "apple"))))]
    unsafe fn instruction_pointer(ctx: *mut c_void) -> usize {
        unsafe extern "C" {
            fn _Unwind_GetIP(ctx: *mut c_void) -> usize;
        }
        // SAFETY: [ctx] is the unwinder's context for the frame being visited.
        unsafe { _Unwind_GetIP(ctx) }
    }

    /// 32-bit ARM's unwinder (EHABI) has no _Unwind_GetIP to link against: the program counter
    /// is read as its register, the Thumb bit taken off.
    #[cfg(all(target_arch = "arm", not(target_vendor = "apple")))]
    unsafe fn instruction_pointer(ctx: *mut c_void) -> usize {
        unsafe extern "C" {
            fn _Unwind_VRS_Get(ctx: *mut c_void, class: c_int, regno: u32, representation: c_int, value: *mut c_void) -> c_int;
        }
        const CORE: c_int = 0;
        const PC: u32 = 15;
        const UINT32: c_int = 0;
        let mut value: u32 = 0;
        // SAFETY: [ctx] is the unwinder's context; [value] holds one 32-bit register.
        unsafe { _Unwind_VRS_Get(ctx, CORE, PC, UINT32, &mut value as *mut u32 as *mut c_void) };
        (value & !1) as usize
    }

    struct Trace {
        frames: Vec<usize>,
        max: usize,
    }

    extern "C" fn step(ctx: *mut c_void, arg: *mut c_void) -> c_int {
        // SAFETY: [arg] is the Trace [frames] passes, alive for the walk.
        let trace = unsafe { &mut *(arg as *mut Trace) };
        // SAFETY: [ctx] is the unwinder's context for this frame.
        let ip = unsafe { instruction_pointer(ctx) };
        if ip != 0 {
            trace.frames.push(ip);
        }
        // _URC_NO_REASON goes on; _URC_END_OF_STACK stops.
        if trace.frames.len() >= trace.max { 5 } else { 0 }
    }

    pub fn frames(max: usize) -> Vec<usize> {
        let mut trace = Trace { frames: Vec::with_capacity(max), max };
        // SAFETY: [step] reads only the context it is given and the Trace passed here.
        unsafe { _Unwind_Backtrace(step, &mut trace as *mut Trace as *mut c_void) };
        trace.frames
    }

    pub fn module_of(address: usize) -> Option<(String, usize)> {
        let mut info = DlInfo {
            fname: std::ptr::null(),
            fbase: std::ptr::null_mut(),
            sname: std::ptr::null(),
            saddr: std::ptr::null_mut(),
        };
        // SAFETY: dladdr only fills [info]; the name it gives is the loader's, read at once.
        if unsafe { dladdr(address as *const c_void, &mut info) } == 0 || info.fbase.is_null() || info.fname.is_null() {
            return None;
        }
        // SAFETY: a NUL-terminated string the loader owns.
        let path = unsafe { CStr::from_ptr(info.fname) }.to_string_lossy();
        let file = path.rsplit('/').next().unwrap_or("").replace(' ', "_");
        Some((file, info.fbase as usize))
    }

    pub fn module_facts(_base: usize) -> String {
        String::new()
    }

    #[cfg(any(target_os = "linux", target_os = "android"))]
    pub fn thread_id() -> u64 {
        unsafe extern "C" {
            fn gettid() -> i32;
        }
        // SAFETY: no arguments, no state.
        unsafe { gettid() as u64 }
    }

    #[cfg(any(target_os = "macos", target_os = "ios"))]
    pub fn thread_id() -> u64 {
        unsafe extern "C" {
            fn pthread_threadid_np(thread: *mut c_void, id: *mut u64) -> c_int;
        }
        let mut id = 0u64;
        // SAFETY: a null thread is the calling one; [id] is written.
        unsafe { pthread_threadid_np(std::ptr::null_mut(), &mut id) };
        id
    }
}

fn capture_frames() -> Vec<usize> {
    native::frames(MAX_FRAMES)
}

fn thread_id() -> u64 {
    native::thread_id()
}

fn module_facts(base: usize) -> String {
    native::module_facts(base)
}

fn le16(b: &[u8], at: usize) -> Option<u16> {
    Some(u16::from_le_bytes(b.get(at..at.checked_add(2)?)?.try_into().ok()?))
}

fn le32(b: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_le_bytes(b.get(at..at.checked_add(4)?)?.try_into().ok()?))
}

/// Where a PE image's optional header is, and its magic (0x10B or 0x20B), if [image] starts with
/// an MZ header whose NT header is inside [image].
fn pe_optional_header(image: &[u8]) -> Option<(usize, u16)> {
    if le16(image, 0)? != 0x5A4D {
        return None;
    }
    let nt = le32(image, 0x3C)? as usize;
    if le32(image, nt)? != 0x0000_4550 {
        return None;
    }
    let optional = nt.checked_add(24)?;
    let magic = le16(image, optional)?;
    if magic != 0x10B && magic != 0x20B {
        return None;
    }
    Some((optional, magic))
}

/// SizeOfImage from a loaded PE image's headers ([head]: its first bytes), or None where they are
/// not a PE image's or the field is not inside [head].
#[cfg_attr(not(windows), allow(dead_code))]
fn pe_size_of_image(head: &[u8]) -> Option<usize> {
    let (optional, _) = pe_optional_header(head)?;
    Some(le32(head, optional.checked_add(56)?)? as usize)
}

/// The facts of a PE image as loaded in memory ([image], addressed by RVA): its CodeView PDB's
/// name, GUID and age where it has one, its time stamp and SizeOfImage. None where anything the
/// headers point at (a data directory past NumberOfRvaAndSizes, the debug directory, its CodeView
/// record) is outside [image] or past SizeOfImage.
#[cfg_attr(not(windows), allow(dead_code))]
fn pe_facts(image: &[u8]) -> Option<String> {
    let (optional, magic) = pe_optional_header(image)?;
    let nt = optional - 24;
    let time = le32(image, nt + 8)?;
    let (count_at, dirs_at) = if magic == 0x20B { (optional + 108, optional + 112) } else { (optional + 92, optional + 96) };
    let size = le32(image, optional + 56)? as usize;
    // Everything an RVA names must be inside the image as mapped and as its header says.
    let limit = size.min(image.len());
    let within = |rva: usize, len: usize| rva.checked_add(len).is_some_and(|end| end <= limit);
    let mut out = String::new();
    // The debug directory is data directory 6: only where the header says there are that many.
    if le32(image, count_at)? > 6 {
        let debug_rva = le32(image, dirs_at + 6 * 8)? as usize;
        let debug_size = le32(image, dirs_at + 6 * 8 + 4)? as usize;
        if debug_rva != 0 && debug_size != 0 {
            if !within(debug_rva, debug_size) {
                return None;
            }
            for i in 0..(debug_size / 28).min(16) {
                let entry = debug_rva + i * 28;
                let kind = le32(image, entry + 12)?;
                let data_size = le32(image, entry + 16)? as usize;
                let data_rva = le32(image, entry + 20)? as usize;
                if kind != 2 || data_rva == 0 || data_size < 25 {
                    continue;
                }
                if !within(data_rva, data_size) {
                    return None;
                }
                let cv = &image[data_rva..data_rva + data_size];
                if le32(cv, 0)? != 0x5344_5352 {
                    continue;
                }
                let guid = &cv[4..20];
                let age = le32(cv, 20)?;
                let path = &cv[24..];
                let path = &path[..path.iter().position(|&b| b == 0).unwrap_or(path.len())];
                let path = String::from_utf8_lossy(path);
                let pdb = path.rsplit(['\\', '/']).next().unwrap_or("").replace(' ', "_");
                let d1 = u32::from_le_bytes([guid[0], guid[1], guid[2], guid[3]]);
                let d2 = u16::from_le_bytes([guid[4], guid[5]]);
                let d3 = u16::from_le_bytes([guid[6], guid[7]]);
                let mut id = format!("{d1:08X}{d2:04X}{d3:04X}");
                for b in &guid[8..] {
                    let _ = write!(id, "{b:02X}");
                }
                out = format!(" pdb={pdb}:{id}:{age}");
                break;
            }
        }
    }
    Some(format!("{out} time=0x{time:08x} size=0x{size:x}"))
}

/// A frame's place: `module+0x<offset>` (and the module's base), or `?+0x<address>`.
fn place(address: usize) -> (String, Option<usize>) {
    match native::module_of(address) {
        Some((name, base)) if address >= base && !name.is_empty() => {
            (format!("{name}+0x{:x}", address - base), Some(base))
        }
        _ => (format!("?+0x{address:016x}"), None),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn standard_messages_keep_their_numbers() {
        assert_eq!(
            standard_message("index out of bounds: the len is 3 but the index is 7"),
            "index out of bounds: the len is 3 but the index is 7"
        );
        assert_eq!(standard_message("attempt to subtract with overflow"), "attempt to subtract with overflow");
        assert_eq!(
            standard_message("called `Option::unwrap()` on a `None` value"),
            "called `Option::unwrap()` on a `None` value"
        );
        assert_eq!(
            standard_message("range end index 90 out of range for slice of length 64"),
            "range end index 90 out of range for slice of length 64"
        );
        assert_eq!(standard_message("assertion failed: n < buf.len()"), "assertion failed: n < buf.len()");
    }

    #[test]
    fn a_value_after_a_standard_message_is_left_out() {
        let m = standard_message(r#"called `Result::unwrap()` on an `Err` value: Auth("password hunter2 refused")"#);
        assert_eq!(m, "called `Result::unwrap()` on an `Err` value (the value left out)");
        assert!(!m.contains("hunter2"));
        let m = standard_message("byte index 3 is not a char boundary; it is inside 'é' (bytes 2..4) of `alex@192.168.10.5`");
        assert_eq!(m, "byte index 3 is not a char boundary (the value left out)");
        let m = standard_message("assertion `left == right` failed\n  left: \"deploy\"\n right: \"demo\"");
        assert_eq!(m, "assertion `left == right` failed (the value left out)");
    }

    #[test]
    fn any_other_message_is_left_out() {
        assert_eq!(standard_message("connecting to 10.50.0.4 as alex"), "(left out, 31 characters)");
        // A standard message's words with something that is not a number in place of one.
        assert_eq!(
            standard_message("index out of bounds: the len is x but the index is 7"),
            "(left out, 52 characters)"
        );
        // Numbers then more text: the whole must match.
        assert_eq!(standard_message("attempt to subtract with overflow: secret"), "(left out, 41 characters)");
        assert_eq!(standard_message("assertion failed: x\nsecret"), "(left out, 26 characters)");
    }

    #[test]
    fn a_location_starts_at_its_crate() {
        assert_eq!(
            crate_relative("/cargo/registry/src/index.crates.io-1949cf8c6b5b557f/ironrdp-session-0.13.0/src/x224/mod.rs"),
            "ironrdp-session-0.13.0/src/x224/mod.rs"
        );
        assert_eq!(crate_relative("src/screen/mod.rs"), "zest_native/src/screen/mod.rs");
        assert_eq!(crate_relative(r"C:\Users\alex\zest\rust\src\lib.rs"), "rust/src/lib.rs");
        assert_eq!(crate_relative("/home/alex/build/vendor/ironrdp-session/src/lib.rs"), "ironrdp-session/src/lib.rs");
        assert_eq!(
            crate_relative("/rustc/0123456789abcdef/library/core/src/panicking.rs"),
            "core/src/panicking.rs"
        );
    }

    /// A made-up PE32+ image as loaded (0x2000 bytes): a debug directory at 0x1000 with one
    /// CodeView entry whose RSDS record is at 0x1100.
    fn fake_pe() -> Vec<u8> {
        let mut b = vec![0u8; 0x2000];
        let put16 = |b: &mut Vec<u8>, at: usize, v: u16| b[at..at + 2].copy_from_slice(&v.to_le_bytes());
        let put32 = |b: &mut Vec<u8>, at: usize, v: u32| b[at..at + 4].copy_from_slice(&v.to_le_bytes());
        put16(&mut b, 0, 0x5A4D);
        put32(&mut b, 0x3C, 0x80);
        put32(&mut b, 0x80, 0x0000_4550);
        put32(&mut b, 0x88, 0x6543_2100);
        let optional = 0x98;
        put16(&mut b, optional, 0x20B);
        put32(&mut b, optional + 56, 0x2000);
        put32(&mut b, optional + 108, 16);
        put32(&mut b, optional + 112 + 48, 0x1000);
        put32(&mut b, optional + 112 + 52, 28);
        put32(&mut b, 0x1000 + 12, 2);
        let path = b"C:\\build\\zest native.pdb\0";
        put32(&mut b, 0x1000 + 16, (24 + path.len()) as u32);
        put32(&mut b, 0x1000 + 20, 0x1100);
        put32(&mut b, 0x1100, 0x5344_5352);
        for i in 0..16 {
            b[0x1104 + i] = i as u8 + 1;
        }
        put32(&mut b, 0x1114, 7);
        b[0x1118..0x1118 + path.len()].copy_from_slice(path);
        b
    }

    #[test]
    fn pe_facts_reads_a_well_formed_image() {
        let pe = fake_pe();
        assert_eq!(pe_size_of_image(&pe[..0x1000]), Some(0x2000));
        assert_eq!(
            pe_facts(&pe).as_deref(),
            Some(" pdb=zest_native.pdb:0403020106050807090A0B0C0D0E0F10:7 time=0x65432100 size=0x2000")
        );
        // Fewer data directories than the debug one: the time and size, no PDB.
        let mut few = pe.clone();
        few[0x98 + 108..0x98 + 112].copy_from_slice(&6u32.to_le_bytes());
        assert_eq!(pe_facts(&few).as_deref(), Some(" time=0x65432100 size=0x2000"));
    }

    #[cfg(windows)]
    #[test]
    fn a_loaded_module_gives_its_pdb_time_and_size() {
        let here = a_loaded_module_gives_its_pdb_time_and_size as fn() as usize;
        let (_, base) = native::module_of(here).expect("the test's own module");
        let facts = module_facts(base);
        assert!(facts.starts_with(" pdb="), "{facts}");
        assert!(facts.contains(" time=0x") && facts.contains(" size=0x"), "{facts}");
    }

    #[test]
    fn pe_facts_refuses_what_points_outside_the_image() {
        let set = |at: usize, v: u32| {
            let mut pe = fake_pe();
            pe[at..at + 4].copy_from_slice(&v.to_le_bytes());
            pe
        };
        let optional = 0x98;
        // The NT header past the buffer.
        assert_eq!(pe_facts(&set(0x3C, 0xFFFF_FFF0)), None);
        assert_eq!(pe_size_of_image(&set(0x3C, 0x1FFE)), None);
        // The debug directory past SizeOfImage, or running past it, or wrapping around.
        assert_eq!(pe_facts(&set(optional + 112 + 48, 0x3000)), None);
        assert_eq!(pe_facts(&set(optional + 112 + 52, 0x1001)), None);
        assert_eq!(pe_facts(&set(optional + 112 + 48, 0xFFFF_FFFF)), None);
        // SizeOfImage smaller than where the debug directory is, though the buffer holds it.
        assert_eq!(pe_facts(&set(optional + 56, 0x1000)), None);
        // The CodeView record past the image, or longer than what is left of it.
        assert_eq!(pe_facts(&set(0x1000 + 20, 0x1FF0)), None);
        assert_eq!(pe_facts(&set(0x1000 + 16, 0xFFFF_FFFF)), None);
        // A buffer cut short inside the headers.
        assert_eq!(pe_facts(&fake_pe()[..0xA0]), None);
        assert_eq!(pe_facts(&[]), None);
    }

    #[test]
    fn times_are_utc() {
        // 2026-12-02 15:04:05 UTC
        assert_eq!(times(1_796_223_845), ("20261202T150405Z".to_string(), "2026-12-02T15:04:05Z".to_string()));
        assert_eq!(times(0).1, "1970-01-01T00:00:00Z");
        assert_eq!(times(951_782_400).1, "2000-02-29T00:00:00Z");
    }

    #[test]
    fn a_panic_writes_a_report_and_goes_on_as_before() {
        let folder = std::env::temp_dir().join(format!("zest-crash-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&folder);
        // Older reports beyond the newest ten go at install.
        fs::create_dir_all(&folder).unwrap();
        for d in 10..22 {
            fs::write(folder.join(format!("report-202611{d}T120000Z.txt")), "x").unwrap();
            fs::write(folder.join(format!("report-202611{d}T120000Z.new")), "").unwrap();
        }
        install(&folder, "9.8.7+654", "TestOS 1.0");
        let count = |ext: &str| {
            fs::read_dir(&folder).unwrap().filter(|e| e.as_ref().unwrap().file_name().to_string_lossy().ends_with(ext)).count()
        };
        assert_eq!(count(".txt"), 10);
        assert!(!folder.join("report-20261110T120000Z.txt").exists());
        assert!(!folder.join("report-20261111T120000Z.new").exists());
        for d in 10..22 {
            let _ = fs::remove_file(folder.join(format!("report-202611{d}T120000Z.txt")));
            let _ = fs::remove_file(folder.join(format!("report-202611{d}T120000Z.new")));
        }

        // A panic whose message carries data: caught as the library catches a session's.
        let secret = "alex:hunter2@192.168.10.5";
        let caught = std::panic::catch_unwind(|| {
            let v: Vec<u8> = Vec::new();
            if v.is_empty() {
                panic!("cannot log in as {secret}");
            }
        });
        assert!(caught.is_err(), "the panic unwinds as before");
        stop();

        let reports: Vec<PathBuf> = fs::read_dir(&folder)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|x| x == "txt"))
            .collect();
        let ours: Vec<String> = reports
            .iter()
            .map(|p| fs::read_to_string(p).unwrap())
            .filter(|t| t.contains("zest_native/src/crash.rs"))
            .collect();
        assert_eq!(ours.len(), 1, "one report: {reports:?}");
        let text = &ours[0];
        println!("{text}");
        let report = reports.iter().find(|p| fs::read_to_string(p).unwrap() == *text).unwrap();
        assert!(report.with_extension("new").exists(), "the .new marker");
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(lines[0], "ZestSSH crash report 1");
        assert_eq!(*lines.last().unwrap(), "end");
        for want in ["app: 9.8.7+654", "os: TestOS 1.0", "source: rust-panic", "kind: panic", "message: (left out, 42 characters)"] {
            assert!(lines.contains(&want), "{want} in {text}");
        }
        assert!(lines.iter().any(|l| l.starts_with("location: zest_native/src/crash.rs:")), "{text}");
        assert!(lines.iter().any(|l| l.starts_with("thread: ")) && lines.iter().any(|l| l.starts_with("uptime-ms: ")));
        assert!(lines.contains(&"frames:"), "{text}");
        assert!(lines.iter().any(|l| l.starts_with("  0 ")), "{text}");
        // Nothing of the panic's data, nor of the machine's folders.
        assert!(!text.contains("hunter2") && !text.contains("192.168.10.5") && !text.contains("alex"), "{text}");
        let home = std::env::var("HOME").or_else(|_| std::env::var("USERPROFILE")).unwrap_or_default();
        assert!(home.is_empty() || !text.contains(&home), "{text}");
        assert!(!text.contains(&*folder.to_string_lossy()), "{text}");
        let _ = fs::remove_dir_all(&folder);
    }
}
