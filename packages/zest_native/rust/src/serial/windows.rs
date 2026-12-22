//! Serial ports on Windows: overlapped reads and writes on one handle, waited for together with a
//! wake-up, so that reading and writing hold neither each other nor a close back.
//!
//! DTR and RTS: both are switched on in the one call that sets the port up, as PuTTY and Tera Term
//! do (many adapters and boards send nothing until DTR is on), and never touched again while the
//! port is open. A board that resets on DTR resets once per open; Windows lowers both on close.

use super::{Progress, SerialError, SerialOpenConfig, Shared, Sink, windows_port_path, sort_port_names};
use std::ffi::c_void;
use std::io;
use std::time::Duration;

type Handle = *mut c_void;
const INVALID_HANDLE_VALUE: Handle = -1isize as Handle;
const GENERIC_READ_WRITE: u32 = 0xC000_0000;
const OPEN_EXISTING: u32 = 3;
const FILE_FLAG_OVERLAPPED: u32 = 0x4000_0000;

const ERROR_INVALID_PARAMETER: u32 = 87;
const ERROR_INSUFFICIENT_BUFFER: u32 = 122;
const ERROR_OPERATION_ABORTED: u32 = 995;
const ERROR_IO_INCOMPLETE: u32 = 996;
const ERROR_IO_PENDING: u32 = 997;
const WAIT_FAILED: u32 = 0xFFFF_FFFF;
const INFINITE: u32 = 0xFFFF_FFFF;

#[repr(C)]
#[derive(Default)]
struct Dcb {
    length: u32,
    baud_rate: u32,
    flags: u32,
    reserved: u16,
    xon_lim: u16,
    xoff_lim: u16,
    byte_size: u8,
    parity: u8,
    stop_bits: u8,
    xon_char: u8,
    xoff_char: u8,
    error_char: u8,
    eof_char: u8,
    evt_char: u8,
    reserved1: u16,
}

#[repr(C)]
struct CommTimeouts {
    read_interval: u32,
    read_total_multiplier: u32,
    read_total_constant: u32,
    write_total_multiplier: u32,
    write_total_constant: u32,
}

#[repr(C)]
struct Overlapped {
    internal: usize,
    internal_high: usize,
    offset: u32,
    offset_high: u32,
    event: Handle,
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn CreateFileW(name: *const u16, access: u32, share: u32, security: *mut c_void, disposition: u32, flags: u32, template: Handle) -> Handle;
    fn QueryDosDeviceW(device: *const u16, target: *mut u16, max: u32) -> u32;
    fn GetCommState(file: Handle, dcb: *mut Dcb) -> i32;
    fn SetCommState(file: Handle, dcb: *const Dcb) -> i32;
    fn SetCommTimeouts(file: Handle, timeouts: *const CommTimeouts) -> i32;
    fn ClearCommError(file: Handle, errors: *mut u32, stat: *mut c_void) -> i32;
    fn CreateEventW(security: *mut c_void, manual: i32, initial: i32, name: *const u16) -> Handle;
    fn SetEvent(event: Handle) -> i32;
    fn ReadFile(file: Handle, buf: *mut u8, len: u32, read: *mut u32, overlapped: *mut Overlapped) -> i32;
    fn WriteFile(file: Handle, buf: *const u8, len: u32, written: *mut u32, overlapped: *mut Overlapped) -> i32;
    fn GetOverlappedResult(file: Handle, overlapped: *mut Overlapped, moved: *mut u32, wait: i32) -> i32;
    fn CancelIoEx(file: Handle, overlapped: *mut Overlapped) -> i32;
    fn WaitForMultipleObjects(count: u32, handles: *const Handle, all: i32, ms: u32) -> u32;
    fn CloseHandle(object: Handle) -> i32;
    fn GetLastError() -> u32;
}

fn last_error() -> u32 {
    // SAFETY: no arguments.
    unsafe { GetLastError() }
}

/// [code] with the system's own words for it.
fn words(code: u32) -> String {
    io::Error::from_raw_os_error(code as i32).to_string()
}

/// Why [port] did not open. Windows says "access denied" for a port another program has open: a
/// port has no permissions of its own.
pub fn map_win32_error(port: &str, code: u32) -> SerialError {
    let kind = match code {
        2 | 3 | 15 | 20 | 21 | 53 | 67 | 123 | 433 | 1167 => "not_found",
        5 | 32 | 33 | 170 => "busy",
        ERROR_INVALID_PARAMETER => "bad_settings",
        _ => "io_error",
    };
    SerialError::new(kind, format!("{port}: {}", words(code)))
}

/// The DCB's flags: binary, DTR on, RTS on or driven by the hardware handshake, and the flow
/// control asked for.
pub fn build_dcb_flags(parity: u8, flow_control: u8) -> u32 {
    const BINARY: u32 = 1;
    const PARITY: u32 = 1 << 1;
    const OUTX_CTS_FLOW: u32 = 1 << 2;
    const DTR_ENABLE: u32 = 1 << 4;
    const OUT_X: u32 = 1 << 8;
    const IN_X: u32 = 1 << 9;
    const RTS_ENABLE: u32 = 1 << 12;
    const RTS_HANDSHAKE: u32 = 2 << 12;
    BINARY
        | DTR_ENABLE
        | if parity == 0 { 0 } else { PARITY }
        | match flow_control {
            1 => OUTX_CTS_FLOW | RTS_HANDSHAKE,
            2 => RTS_ENABLE | OUT_X | IN_X,
            _ => RTS_ENABLE,
        }
}

pub fn list_ports() -> Vec<String> {
    let mut buf = vec![0u16; 65_536];
    let written = loop {
        // SAFETY: the buffer's own length.
        let n = unsafe { QueryDosDeviceW(std::ptr::null(), buf.as_mut_ptr(), buf.len() as u32) };
        if n != 0 {
            break n as usize;
        }
        if last_error() != ERROR_INSUFFICIENT_BUFFER || buf.len() >= 1 << 20 {
            return vec![];
        }
        buf = vec![0u16; buf.len() * 2];
    };
    let mut out: Vec<String> = buf[..written.min(buf.len())]
        .split(|&c| c == 0)
        .map(String::from_utf16_lossy)
        .filter(|name| {
            name.get(..3).is_some_and(|p| p.eq_ignore_ascii_case("COM")) && name.len() > 3 && name[3..].bytes().all(|b| b.is_ascii_digit())
        })
        .collect();
    sort_port_names(&mut out);
    out.dedup();
    out
}

/// An event object: what a wait ends on.
struct Event(Handle);

// SAFETY: an event's handle is the process's, usable from any thread.
unsafe impl Send for Event {}
// SAFETY: as above; the calls made on it are the system's own and safe together.
unsafe impl Sync for Event {}

impl Event {
    fn new(manual: bool) -> io::Result<Self> {
        // SAFETY: no name, default security.
        let h = unsafe { CreateEventW(std::ptr::null_mut(), i32::from(manual), 0, std::ptr::null()) };
        if h.is_null() { Err(io::Error::last_os_error()) } else { Ok(Self(h)) }
    }
}

impl Drop for Event {
    fn drop(&mut self) {
        // SAFETY: made in [new], closed once.
        unsafe { CloseHandle(self.0) };
    }
}

/// Ends the thread's wait.
pub struct Waker(Event);

impl Waker {
    pub fn new() -> io::Result<Self> {
        Event::new(false).map(Self)
    }

    pub fn wake(&self) {
        // SAFETY: the event lives as long as this.
        unsafe { SetEvent(self.0.0) };
    }
}

/// One read or write under way. The system writes to [state] and the buffer until it is done, so
/// both stay where they are (boxed) and are given up only once it is.
struct Operation {
    state: Box<Overlapped>,
    event: Event,
    buf: Box<[u8]>,
    pending: bool,
}

/// How an operation stands.
enum Outcome {
    Pending,
    Done(usize),
    Failed(u32),
}

impl Operation {
    fn new(len: usize) -> io::Result<Self> {
        let event = Event::new(true)?;
        let state = Box::new(Overlapped { internal: 0, internal_high: 0, offset: 0, offset_high: 0, event: event.0 });
        Ok(Self { state, event, buf: vec![0; len].into_boxed_slice(), pending: false })
    }

    /// Starts one with [call], given the buffer and the state. Fails with the system's code.
    fn start(&mut self, call: impl FnOnce(*mut u8, *mut Overlapped) -> i32) -> Result<(), u32> {
        debug_assert!(!self.pending);
        (self.state.internal, self.state.internal_high) = (0, 0);
        if call(self.buf.as_mut_ptr(), &mut *self.state) == 0 {
            let code = last_error();
            if code != ERROR_IO_PENDING {
                return Err(code);
            }
        }
        self.pending = true;
        Ok(())
    }

    fn outcome(&mut self, file: Handle, wait: bool) -> Outcome {
        let mut moved = 0u32;
        // SAFETY: the state of an operation on this file.
        if unsafe { GetOverlappedResult(file, &mut *self.state, &mut moved, i32::from(wait)) } != 0 {
            self.pending = false;
            return Outcome::Done(moved as usize);
        }
        match last_error() {
            ERROR_IO_INCOMPLETE => Outcome::Pending,
            code => {
                self.pending = false;
                Outcome::Failed(code)
            }
        }
    }
}

pub struct NativeSerialPort {
    file: Handle,
    chunk: usize,
    /// Whether the port still answers; a pipe standing in for one in the tests always does.
    alive: fn(Handle) -> bool,
}

// SAFETY: a file's handle is the process's, usable from any thread.
unsafe impl Send for NativeSerialPort {}

fn answers(file: Handle) -> bool {
    let mut errors = 0u32;
    // SAFETY: the errors go to a u32, no state asked for.
    unsafe { ClearCommError(file, &mut errors, std::ptr::null_mut()) != 0 }
}

impl NativeSerialPort {
    pub fn open(cfg: &SerialOpenConfig) -> Result<Self, SerialError> {
        let name = cfg.port_name.trim();
        let failed = || map_win32_error(name, last_error());
        let Some(path) = windows_port_path(name) else {
            return Err(SerialError::new("not_found", format!("{name}: not the name of a port")));
        };
        let path: Vec<u16> = path.encode_utf16().chain([0]).collect();
        // SAFETY: a valid NUL-terminated name; no template, default security (not inherited).
        let file = unsafe {
            CreateFileW(path.as_ptr(), GENERIC_READ_WRITE, 0, std::ptr::null_mut(), OPEN_EXISTING, FILE_FLAG_OVERLAPPED, std::ptr::null_mut())
        };
        if file == INVALID_HANDLE_VALUE {
            return Err(failed());
        }
        let port = Self { file, chunk: cfg.chunk(), alive: answers };
        let mut dcb = Dcb { length: std::mem::size_of::<Dcb>() as u32, ..Default::default() };
        // SAFETY: a DCB of the length it says.
        if unsafe { GetCommState(file, &mut dcb) } == 0 {
            return Err(failed());
        }
        dcb.baud_rate = cfg.baud_rate;
        dcb.byte_size = cfg.data_bits;
        dcb.parity = cfg.parity;
        dcb.stop_bits = cfg.stop_bits;
        dcb.flags = build_dcb_flags(cfg.parity, cfg.flow_control);
        // Some drivers start with both characters 0, which no port takes.
        dcb.xon_char = 0x11;
        dcb.xoff_char = 0x13;
        // SAFETY: as above.
        if unsafe { SetCommState(file, &dcb) } == 0 {
            return Err(failed());
        }
        // A read returns with what is there, else with the first bytes that come, else empty after
        // a second. A write waits for the device; [Progress] says when it takes nothing.
        let timeouts = CommTimeouts {
            read_interval: u32::MAX,
            read_total_multiplier: u32::MAX,
            read_total_constant: 1000,
            write_total_multiplier: 0,
            write_total_constant: 0,
        };
        // SAFETY: a valid struct.
        if unsafe { SetCommTimeouts(file, &timeouts) } == 0 {
            return Err(failed());
        }
        Ok(port)
    }

    /// Reads and writes until the port is closed (Ok) or ends by itself (Err).
    pub fn run(self, shared: &Shared, sink: &impl Sink) -> Result<(), SerialError> {
        let events = |e: io::Error| SerialError::new("io_error", e.to_string());
        let mut read = Operation::new(4096).map_err(events)?;
        let mut write = Operation::new(self.chunk).map_err(events)?;
        let ended = self.serve(shared, sink, &mut read, &mut write);
        // The system is done with both buffers before they go.
        for op in [&mut read, &mut write] {
            if op.pending {
                // SAFETY: an operation of this file, waited for below.
                unsafe { CancelIoEx(self.file, &mut *op.state) };
                op.outcome(self.file, true);
            }
        }
        ended
    }

    fn serve(&self, shared: &Shared, sink: &impl Sink, read: &mut Operation, write: &mut Operation) -> Result<(), SerialError> {
        let mut progress = Progress::default();
        let mut failures = 0u32;
        loop {
            // Read before the queue: nothing is queued after it is set, so a queue seen empty then
            // is empty for good.
            let closing = shared.is_closing();
            if !read.pending {
                let len = read.buf.len() as u32;
                // SAFETY: the operation's own buffer and state.
                if let Err(code) = read.start(|buf, state| unsafe { ReadFile(self.file, buf, len, std::ptr::null_mut(), state) }) {
                    self.failed(code, "read", &mut failures)?;
                    continue;
                }
            }
            if !write.pending {
                let next = shared.peek(self.chunk);
                if next.is_empty() {
                    progress.moved(sink);
                } else {
                    write.buf[..next.len()].copy_from_slice(&next);
                    let len = next.len() as u32;
                    // SAFETY: as above.
                    if let Err(code) = write.start(|buf, state| unsafe { WriteFile(self.file, buf, len, std::ptr::null_mut(), state) }) {
                        self.failed(code, "write", &mut failures)?;
                        continue;
                    }
                }
            }
            if closing && (!write.pending || progress.close_now()) {
                return Ok(());
            }
            let timeout = match (closing, write.pending) {
                (true, _) => 20,
                (false, true) => 200,
                (false, false) => INFINITE,
            };
            let mut waits = vec![shared.waker.0.0, read.event.0];
            if write.pending {
                waits.push(write.event.0);
            }
            // SAFETY: events that live as long as this.
            if unsafe { WaitForMultipleObjects(waits.len() as u32, waits.as_ptr(), 0, timeout) } == WAIT_FAILED {
                return Err(SerialError::new("io_error", format!("wait: {}", words(last_error()))));
            }
            match read.outcome(self.file, false) {
                Outcome::Pending => {}
                Outcome::Done(0) if !(self.alive)(self.file) => {
                    return Err(SerialError::new("unplugged", words(last_error())));
                }
                Outcome::Done(n) => {
                    failures = 0;
                    if n > 0 {
                        sink.data(&read.buf[..n]);
                    }
                }
                Outcome::Failed(code) => self.failed(code, "read", &mut failures)?,
            }
            if write.pending {
                match write.outcome(self.file, false) {
                    Outcome::Pending => progress.waiting(sink),
                    Outcome::Done(n) => {
                        shared.took(n);
                        if n > 0 {
                            progress.moved(sink);
                        }
                    }
                    Outcome::Failed(code) => self.failed(code, "write", &mut failures)?,
                }
            }
        }
    }

    /// Ok where [code] passes by itself: a driver gives up what is under way when the line is
    /// reset, and the port still answers.
    fn failed(&self, code: u32, what: &str, failures: &mut u32) -> Result<(), SerialError> {
        *failures += 1;
        if code == ERROR_OPERATION_ABORTED && *failures < 20 && (self.alive)(self.file) {
            std::thread::sleep(Duration::from_millis(20));
            return Ok(());
        }
        // What the drivers say once the adapter is pulled out; an unknown code, only where the
        // port no longer answers.
        let gone = matches!(code, 1 | 2 | 5 | 6 | 21 | 22 | 31 | 55 | 109 | 232 | 233 | 433 | 995 | 1167) || !(self.alive)(self.file);
        Err(SerialError::new(if gone { "unplugged" } else { "io_error" }, format!("{what}: {}", words(code))))
    }

    /// A pipe in the place of a port, to run the thread's loop without one.
    #[cfg(test)]
    pub fn over(file: Handle, chunk: usize) -> Self {
        Self { file, chunk, alive: |_| true }
    }
}

impl Drop for NativeSerialPort {
    fn drop(&mut self) {
        // SAFETY: opened in [open], closed once.
        unsafe { CloseHandle(self.file) };
    }
}
