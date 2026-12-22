//! Local serial ports (6.0): a console cable, a USB adapter or a built-in port, opened with the
//! system's own calls (Win32 on Windows, termios on Linux and macOS) and no crate of its own.
//!
//! Each open port has one thread. It opens the port, reads it, writes what was queued for it and
//! closes it, so nothing Dart calls here ever waits for a device: [start], [write] and [close]
//! return at once, and what happens comes back through the callback ([event]), CLOSED last.
//!
//! The files:
//! - this one: the settings, the handles the C functions of lib.rs (zest_serial_*) use, the queue;
//! - windows.rs: overlapped reads and writes on one handle;
//! - posix.rs: one `poll` over the port and a wake-up.

use crate::callback::Family;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[path = "posix.rs"]
pub mod platform;
#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
#[path = "unsupported.rs"]
pub mod platform;
#[cfg(windows)]
#[path = "windows.rs"]
pub mod platform;

#[cfg(test)]
mod tests;

/// What Rust tells Dart, through the callback's `kind`.
pub mod event {
    /// The port is open with the settings asked for.
    pub const OPENED: u32 = 1;
    /// Bytes the device sent: `data` (free with `zest_serial_free_bytes`).
    pub const DATA: u32 = 2;
    /// What was written is not going out: the device, or its flow control, has taken nothing for
    /// [super::STALLED_AFTER]. The bytes stay queued and go when it takes them.
    pub const WRITE_STALLED: u32 = 3;
    /// After WRITE_STALLED: bytes go out again.
    pub const WRITE_RESUMED: u32 = 4;
    /// The port is closed, and may be opened again: `data` is JSON,
    /// `{"kind": "...", "message": "..."}`, kind `local` (the app closed it), `unplugged` (the
    /// device went away) or one of [super::SerialError]'s. Nothing follows.
    pub const CLOSED: u32 = 5;
}

/// How long nothing written may go out before it is said.
pub const STALLED_AFTER: Duration = Duration::from_secs(2);

/// How long a close waits for what was typed just before it.
const CLOSE_GRACE: Duration = Duration::from_millis(300);

/// The most that waits to be written. A paste is a few hundred kilobytes at most; past this the
/// write is refused, and all after it until the device has taken what waits.
const MAX_QUEUED: usize = 16 << 20;

/// A port's settings, JSON from Dart.
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct SerialOpenConfig {
    pub port_name: String,
    pub baud_rate: u32,
    pub data_bits: u8,
    /// 0=none, 1=odd, 2=even, 3=mark, 4=space
    pub parity: u8,
    /// 0=1 stop bit, 1=1.5 stop bits, 2=2 stop bits
    pub stop_bits: u8,
    /// 0=none, 1=RTS/CTS, 2=XON/XOFF
    pub flow_control: u8,
}

/// Why a port did not open or ended: a kind Dart has words for (`bad_config`, `bad_settings`,
/// `not_found`, `busy`, `permission_denied`, `unplugged`, `io_error`, `unsupported`) and the
/// system's own reason, for the details.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct SerialError {
    pub kind: &'static str,
    pub message: String,
}

impl SerialError {
    pub fn new(kind: &'static str, message: impl Into<String>) -> Self {
        Self { kind, message: message.into() }
    }
}

impl SerialOpenConfig {
    pub fn validate(&self) -> Result<(), SerialError> {
        let bad = |message: &str| Err(SerialError::new("bad_config", message));
        if self.port_name.trim().is_empty() {
            return bad("Serial port name is required.");
        }
        if self.port_name.contains('\0') {
            return bad("Serial port name contains a NUL.");
        }
        if !(300..=4_000_000).contains(&self.baud_rate) {
            return bad("Baud rate out of range (300..4000000).");
        }
        if !(5..=8).contains(&self.data_bits) {
            return bad("Data bits must be 5..8.");
        }
        if self.parity > 4 {
            return bad("Invalid parity code.");
        }
        if self.stop_bits > 2 {
            return bad("Invalid stop bits code.");
        }
        if self.flow_control > 2 {
            return bad("Invalid flow control code.");
        }
        // A UART sends 1.5 stop bits with 5 data bits only, and 2 with more than 5 only.
        if self.stop_bits != 0 && (self.stop_bits == 1) != (self.data_bits == 5) {
            return bad("1.5 stop bits go with 5 data bits, and 2 with 6 to 8.");
        }
        Ok(())
    }

    /// How much is written at once: a tenth of a second's worth, so that a stall and a close are
    /// noticed soon at any speed.
    pub fn chunk(&self) -> usize {
        (self.baud_rate as usize / 100).clamp(16, 4096)
    }
}

/// `\\.\COMn`, which opens every port; the bare name opens only COM1 to COM9. None where the name is
/// not that of one device: a path in it would open something else (`\\.\pipe\x` a program's pipe,
/// `\\.\UNC\server\share` another computer, with a sign-in of the person's Windows account), and
/// a saved host may come from somebody else's file.
pub fn windows_port_path(port_name: &str) -> Option<String> {
    let trimmed = port_name.trim();
    let name = trimmed.strip_prefix(r"\\.\").unwrap_or(trimmed);
    let plain = !name.is_empty() && !name.contains(['\\', '/', ':']) && name != "." && name != "..";
    plain.then(|| format!(r"\\.\{name}"))
}

/// Whether [path], a device's own path on Linux or macOS (its links followed), is a terminal of this
/// computer rather than a serial port: another program's terminal (a pseudo-terminal, whose typing
/// would be read here and whose settings changed), the terminal the app was started from, the
/// console or a virtual console. Each of them takes a serial port's settings, so only the name tells
/// them apart, and a saved host may come from somebody else's file. On macOS every serial port is
/// `cu.*` or `tty.*` in /dev.
pub fn posix_terminal_not_port(path: &str, macos: bool) -> bool {
    let Some(name) = path.strip_prefix("/dev/") else { return true };
    // /dev/pts/N: a port's own name is in no folder of /dev once its links are followed.
    if name.contains('/') {
        return true;
    }
    if macos {
        return !(name.starts_with("cu.") || name.starts_with("tty."));
    }
    let b = name.as_bytes();
    let virtual_console = name.len() > 3 && name.starts_with("tty") && b[3..].iter().all(u8::is_ascii_digit);
    // The pseudo-terminals of old (ptyp0, ttyp0): two characters after the prefix.
    let old_pty = b.len() == 5
        && (name.starts_with("tty") || name.starts_with("pty"))
        && matches!(b[3], b'p'..=b'z' | b'a'..=b'e')
        && b[4].is_ascii_hexdigit();
    matches!(name, "tty" | "ptmx" | "console") || virtual_console || old_pty
}

/// Sorts ports for a person: USB adapters before built-in ports, and COM2 before COM10.
pub fn sort_port_names(ports: &mut [String]) {
    fn key(s: &str) -> (bool, String, u64) {
        let name = s.trim_end_matches(|c: char| c.is_ascii_digit());
        let built_in = name == "/dev/ttyS" || name == "/dev/ttyAMA";
        (built_in, name.to_ascii_lowercase(), s[name.len()..].parse::<u64>().unwrap_or(u64::MAX))
    }
    ports.sort_by_cached_key(|s| (key(s), s.clone()));
}

/// What waits to be written.
#[derive(Default)]
struct Queue {
    bytes: VecDeque<u8>,
    /// A write was refused: until the device has taken what waits, so is what follows it, or the
    /// device would get the end of a paste without its middle.
    refusing: bool,
}

/// What Dart and a port's thread share.
pub struct Shared {
    queue: Mutex<Queue>,
    /// Set with [queue] held, so that nothing is taken once it is set.
    closing: AtomicBool,
    waker: platform::Waker,
}

fn held<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

impl Shared {
    pub fn new() -> std::io::Result<Self> {
        Ok(Self { queue: Mutex::default(), closing: AtomicBool::new(false), waker: platform::Waker::new()? })
    }

    pub fn is_closing(&self) -> bool {
        self.closing.load(Ordering::SeqCst)
    }

    /// Queues all of [data], or none of it (false): the port is being closed, too much waits
    /// already, or a write before it was refused and what waited then has not gone out.
    pub fn push(&self, data: &[u8]) -> bool {
        let mut queue = held(&self.queue);
        if self.is_closing() {
            return false;
        }
        queue.refusing &= !queue.bytes.is_empty();
        if queue.refusing || queue.bytes.len() + data.len() > MAX_QUEUED {
            queue.refusing = true;
            return false;
        }
        queue.bytes.extend(data);
        drop(queue);
        self.waker.wake();
        true
    }

    /// The next [max] bytes to write, left in the queue until [took].
    pub fn peek(&self, max: usize) -> Vec<u8> {
        held(&self.queue).bytes.iter().take(max).copied().collect()
    }

    /// The first [n] bytes were written.
    pub fn took(&self, n: usize) {
        let mut queue = held(&self.queue);
        let n = n.min(queue.bytes.len());
        queue.bytes.drain(..n);
    }

    pub fn has_queued(&self) -> bool {
        !held(&self.queue).bytes.is_empty()
    }

    pub fn close(&self) {
        let queue = held(&self.queue);
        self.closing.store(true, Ordering::SeqCst);
        drop(queue);
        self.waker.wake();
    }
}

/// Where a port's thread reports to.
pub trait Sink {
    fn data(&self, bytes: &[u8]);
    fn stalled(&self, stalled: bool);
}

/// Whether what was written goes out, from what the port's thread sees of it.
pub struct Progress {
    since: Instant,
    stalled: bool,
    closing: Option<Instant>,
}

impl Default for Progress {
    fn default() -> Self {
        Self { since: Instant::now(), stalled: false, closing: None }
    }
}

impl Progress {
    /// Something went out, or nothing waits.
    pub fn moved(&mut self, sink: &impl Sink) {
        self.since = Instant::now();
        if std::mem::take(&mut self.stalled) {
            sink.stalled(false);
        }
    }

    /// Something waits to go out and did not since the last [moved].
    pub fn waiting(&mut self, sink: &impl Sink) {
        if !self.stalled && self.since.elapsed() >= STALLED_AFTER {
            self.stalled = true;
            sink.stalled(true);
        }
    }

    /// Whether a port being closed has waited long enough for what was typed just before: at once
    /// where that was not going out anyway.
    pub fn close_now(&mut self) -> bool {
        self.stalled || self.closing.get_or_insert_with(Instant::now).elapsed() >= CLOSE_GRACE
    }
}

/// The most a device's bytes handed to Dart and not freed yet: while Dart is this far behind, the port
/// is not read, so a device that sends without end fills its own line and not the app's memory.
const MAX_UNREAD: usize = 4 << 20;

/// The device's bytes handed to Dart and not freed yet: by port, and each buffer by its address
/// (what [free_bytes] is given).
#[derive(Default)]
struct Unread {
    by_port: HashMap<u64, usize>,
    buffers: HashMap<usize, u64>,
}

fn unread() -> MutexGuard<'static, Unread> {
    static UNREAD: OnceLock<Mutex<Unread>> = OnceLock::new();
    held(UNREAD.get_or_init(Default::default))
}

fn unread_of(h: u64) -> usize {
    unread().by_port.get(&h).copied().unwrap_or(0)
}

/// Calls Dart from a port's thread, through the port's guarded callback (crate::callback).
struct Notifier {
    handle: u64,
    shared: Arc<Shared>,
}

impl Notifier {
    fn bytes(&self, kind: u32, bytes: &[u8]) {
        let len = bytes.len();
        let ptr = Box::into_raw(bytes.to_vec().into_boxed_slice()).cast::<u8>();
        if kind == event::DATA && len > 0 {
            let mut unread = unread();
            unread.buffers.insert(ptr as usize, self.handle);
            *unread.by_port.entry(self.handle).or_insert(0) += len;
        }
        if !crate::callback::call(Family::Serial, self.handle, kind, 0, ptr, len) {
            // SAFETY: made just above, and handed to no one.
            unsafe { free_bytes(ptr, len) };
        }
    }

    fn say(&self, kind: u32) {
        crate::callback::call(Family::Serial, self.handle, kind, 0, std::ptr::null_mut(), 0);
    }

    fn closed(&self, why: &SerialError) {
        self.bytes(event::CLOSED, serde_json::json!(why).to_string().as_bytes());
    }
}

impl Sink for Notifier {
    fn data(&self, bytes: &[u8]) {
        self.bytes(event::DATA, bytes);
        while unread_of(self.handle) >= MAX_UNREAD && !self.shared.is_closing() {
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    fn stalled(&self, stalled: bool) {
        self.say(if stalled { event::WRITE_STALLED } else { event::WRITE_RESUMED });
    }
}

/// Frees bytes handed to Dart.
///
/// # Safety
/// [ptr] and [len] must be one pair the callback gave, freed once.
pub unsafe fn free_bytes(ptr: *mut u8, len: usize) {
    if !ptr.is_null() {
        let mut unread = unread();
        if let Some(h) = unread.buffers.remove(&(ptr as usize)) {
            if let Some(left) = unread.by_port.get_mut(&h) {
                *left = left.saturating_sub(len);
                if *left == 0 {
                    unread.by_port.remove(&h);
                }
            }
        }
        drop(unread);
        // SAFETY: made by Box::into_raw of a boxed slice of this length.
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) });
    }
}

fn ports() -> &'static Mutex<HashMap<u64, Arc<Shared>>> {
    static PORTS: OnceLock<Mutex<HashMap<u64, Arc<Shared>>>> = OnceLock::new();
    PORTS.get_or_init(Default::default)
}

/// The ports found, as JSON (`{"ports":["COM1","COM2"]}`).
pub fn list_ports_json() -> String {
    serde_json::json!({ "ports": platform::list_ports() }).to_string()
}

/// Opens a port on a thread of its own. Returns its handle, or 0 where no thread could start.
/// Everything later comes through [callback], what is wrong with the settings included; CLOSED last.
pub fn start(config_json: &str, callback: crate::callback::Callback) -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let config = serde_json::from_str::<SerialOpenConfig>(config_json)
        .map_err(|e| SerialError::new("bad_config", format!("Invalid serial config: {e}")))
        .and_then(|c| c.validate().map(|()| c));
    let Ok(shared) = Shared::new() else { return 0 };
    let shared = Arc::new(shared);
    let handle = NEXT.fetch_add(1, Ordering::Relaxed);
    crate::callback::set(Family::Serial, handle, callback);
    held(ports()).insert(handle, shared.clone());
    let started = std::thread::Builder::new().name(format!("zest-serial-{handle}")).spawn(move || {
        let notifier = Notifier { handle, shared: shared.clone() };
        let ended = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let port = platform::NativeSerialPort::open(&config?)?;
            notifier.say(event::OPENED);
            // The port is closed when this returns, before CLOSED says so.
            port.run(&shared, &notifier)
        }))
        .unwrap_or_else(|_| Err(SerialError::new("io_error", "The serial port's thread failed.")));
        held(ports()).remove(&handle);
        notifier.closed(&ended.err().unwrap_or_else(|| SerialError::new("local", "")));
        release(handle);
    });
    if started.is_err() {
        held(ports()).remove(&handle);
        release(handle);
        return 0;
    }
    handle
}

/// Queues [data] for port [h]; false where none of it was taken ([Shared::push]).
pub fn write(h: u64, data: &[u8]) -> bool {
    let port = held(ports()).get(&h).cloned();
    port.is_some_and(|p| p.push(data))
}

/// Closes port [h]: returns at once, CLOSED comes when the system has it back.
pub fn close(h: u64) {
    if let Some(p) = held(ports()).get(&h) {
        p.close();
    }
}

/// Dart is done with port [h]'s callback: nothing calls it from now on. Returns once no call to
/// it is under way. Twice is once.
pub fn release(h: u64) {
    crate::callback::clear(Family::Serial, h);
}

/// The isolate that made port [h]'s callback is gone: nothing calls it again, and the port is
/// closed.
pub fn forget(h: u64) {
    release(h);
    close(h);
}
