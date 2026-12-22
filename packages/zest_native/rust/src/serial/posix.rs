//! Serial ports on Linux and macOS: termios, and one `poll` over the port and a wake-up.
//!
//! DTR and RTS: the system raises both as it opens the port, before any program can ask otherwise,
//! and lowers them as it closes it (HUPCL, left as it is). A board that resets on DTR resets once
//! per open, as with screen, picocom and minicom; nothing here touches the lines beyond that.

use super::{Progress, SerialError, SerialOpenConfig, Shared, Sink, posix_terminal_not_port, sort_port_names};
use std::ffi::{CString, c_char, c_int, c_short, c_ulong, c_void};
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::ffi::OsStringExt;
use std::os::unix::fs::FileTypeExt;
use std::os::unix::net::UnixStream;
use std::time::Duration;

#[cfg(target_os = "linux")]
mod sys {
    use super::{EINVAL, SerialOpenConfig, c_int, c_ulong, io, ioctl};

    pub const O_NOCTTY: c_int = 0o400;
    pub const O_NONBLOCK: c_int = 0o4000;
    pub const O_CLOEXEC: c_int = 0o2000000;
    pub const TIOCEXCL: c_ulong = 0x540C;
    pub const TIOCNXCL: c_ulong = 0x540D;
    pub const TIOCOUTQ: c_ulong = 0x5411;
    pub const EWOULDBLOCK: i32 = 11;
    pub const TCIOFLUSH: c_int = 2;
    pub type NFds = c_ulong;

    const TCGETS2: c_ulong = 0x802C_542A;
    const TCSETS2: c_ulong = 0x402C_542B;

    /// The kernel's struct termios2 (asm-generic/termbits.h), whose speeds are plain numbers.
    #[repr(C)]
    #[derive(Default, Clone, Copy)]
    struct Termios2 {
        iflag: u32,
        oflag: u32,
        cflag: u32,
        lflag: u32,
        line: u8,
        cc: [u8; 19],
        ispeed: u32,
        ospeed: u32,
    }

    const CSTOPB: u32 = 0o100;
    const CREAD: u32 = 0o200;
    const PARENB: u32 = 0o400;
    const PARODD: u32 = 0o1000;
    const HUPCL: u32 = 0o2000;
    const CLOCAL: u32 = 0o4000;
    const CMSPAR: u32 = 0o10000000000;
    const CRTSCTS: u32 = 0o20000000000;
    const BOTHER: u32 = 0o10000;
    const IXON: u32 = 0o2000;
    const IXOFF: u32 = 0o10000;
    const VTIME: usize = 5;
    const VMIN: usize = 6;
    const VSTART: usize = 8;
    const VSTOP: usize = 9;

    /// The kernel's number for a speed it has one for; any other is set as a plain number.
    fn speed_flag(baud: u32) -> u32 {
        match baud {
            300 => 0o7,
            600 => 0o10,
            1200 => 0o11,
            1800 => 0o12,
            2400 => 0o13,
            4800 => 0o14,
            9600 => 0o15,
            19200 => 0o16,
            38400 => 0o17,
            57600 => 0o10001,
            115_200 => 0o10002,
            230_400 => 0o10003,
            460_800 => 0o10004,
            500_000 => 0o10005,
            576_000 => 0o10006,
            921_600 => 0o10007,
            1_000_000 => 0o10010,
            1_152_000 => 0o10011,
            1_500_000 => 0o10012,
            2_000_000 => 0o10013,
            2_500_000 => 0o10014,
            3_000_000 => 0o10015,
            3_500_000 => 0o10016,
            4_000_000 => 0o10017,
            _ => BOTHER,
        }
    }

    pub fn configure(fd: c_int, cfg: &SerialOpenConfig) -> io::Result<()> {
        let mut tio = Termios2::default();
        // SAFETY: the kernel fills a struct of this very size (it is in the request's number).
        if unsafe { ioctl(fd, TCGETS2, &mut tio) } != 0 {
            return Err(io::Error::last_os_error());
        }
        tio.iflag = if cfg.flow_control == 2 { IXON | IXOFF } else { 0 };
        tio.oflag = 0;
        tio.lflag = 0;
        tio.cflag = (tio.cflag & HUPCL)
            | CREAD
            | CLOCAL
            | speed_flag(cfg.baud_rate)
            | (u32::from(cfg.data_bits - 5) << 4)
            | if cfg.stop_bits == 0 { 0 } else { CSTOPB }
            | match cfg.parity {
                1 => PARENB | PARODD,
                2 => PARENB,
                3 => PARENB | PARODD | CMSPAR,
                4 => PARENB | CMSPAR,
                _ => 0,
            }
            | if cfg.flow_control == 1 { CRTSCTS } else { 0 };
        tio.ispeed = cfg.baud_rate;
        tio.ospeed = cfg.baud_rate;
        tio.cc[VMIN] = 1;
        tio.cc[VTIME] = 0;
        tio.cc[VSTART] = 0x11;
        tio.cc[VSTOP] = 0x13;
        // SAFETY: as above.
        if unsafe { ioctl(fd, TCSETS2, &tio) } != 0 {
            return Err(io::Error::last_os_error());
        }
        // The driver writes back what the adapter really does: one that cannot do a speed takes
        // another one, which would show as nothing but garbage.
        let mut now = Termios2::default();
        // SAFETY: as above.
        if unsafe { ioctl(fd, TCGETS2, &mut now) } == 0 {
            let off = u64::from(now.ospeed.abs_diff(cfg.baud_rate));
            if (now.ospeed != 0 && off * 20 > u64::from(cfg.baud_rate)) || (cfg.parity > 2 && now.cflag & CMSPAR == 0) {
                return Err(io::Error::from_raw_os_error(EINVAL));
            }
        }
        Ok(())
    }

    /// Whether /dev/[name] is a port a person can use. The kernel makes some ttyS for ports that
    /// may be there; one with no hardware behind it says type 0.
    pub fn is_port(name: &str) -> bool {
        if ["ttyUSB", "ttyACM", "ttyAMA", "ttyXRUSB", "rfcomm"].iter().any(|p| name.starts_with(p)) {
            return true;
        }
        name.starts_with("ttyS")
            && name[4..].bytes().all(|b| b.is_ascii_digit())
            && std::fs::read_to_string(format!("/sys/class/tty/{name}/type")).is_ok_and(|t| t.trim() != "0")
    }
}

#[cfg(target_os = "macos")]
mod sys {
    use super::{EINVAL, SerialOpenConfig, c_int, c_ulong, io, ioctl};

    pub const O_NOCTTY: c_int = 0x20000;
    pub const O_NONBLOCK: c_int = 0x4;
    pub const O_CLOEXEC: c_int = 0x100_0000;
    pub const TIOCEXCL: c_ulong = 0x2000_740D;
    pub const TIOCNXCL: c_ulong = 0x2000_740E;
    pub const TIOCOUTQ: c_ulong = 0x4004_7473;
    pub const EWOULDBLOCK: i32 = 35;
    pub const TCIOFLUSH: c_int = 3;
    pub type NFds = std::ffi::c_uint;

    /// IOKit's: any speed the driver can do, where termios takes only the standard ones.
    const IOSSIOSPEED: c_ulong = 0x8008_5402;

    #[repr(C)]
    #[derive(Default, Clone, Copy)]
    struct Termios {
        iflag: c_ulong,
        oflag: c_ulong,
        cflag: c_ulong,
        lflag: c_ulong,
        cc: [u8; 20],
        ispeed: c_ulong,
        ospeed: c_ulong,
    }

    const CSTOPB: c_ulong = 0x400;
    const CREAD: c_ulong = 0x800;
    const PARENB: c_ulong = 0x1000;
    const PARODD: c_ulong = 0x2000;
    const HUPCL: c_ulong = 0x4000;
    const CLOCAL: c_ulong = 0x8000;
    const CRTSCTS: c_ulong = 0x3_0000;
    const IXON: c_ulong = 0x200;
    const IXOFF: c_ulong = 0x400;
    const VSTART: usize = 12;
    const VSTOP: usize = 13;
    const VMIN: usize = 16;
    const VTIME: usize = 17;

    unsafe extern "C" {
        fn tcgetattr(fd: c_int, tio: *mut Termios) -> c_int;
        fn tcsetattr(fd: c_int, actions: c_int, tio: *const Termios) -> c_int;
    }

    pub fn configure(fd: c_int, cfg: &SerialOpenConfig) -> io::Result<()> {
        // macOS has no mark or space parity.
        if cfg.parity > 2 {
            return Err(io::Error::from_raw_os_error(EINVAL));
        }
        let standard = matches!(
            cfg.baud_rate,
            300 | 600 | 1200 | 1800 | 2400 | 4800 | 9600 | 19200 | 38400 | 57600 | 115_200 | 230_400
        );
        let mut tio = Termios::default();
        // SAFETY: the system fills its own struct termios, which this is.
        if unsafe { tcgetattr(fd, &mut tio) } != 0 {
            return Err(io::Error::last_os_error());
        }
        tio.iflag = if cfg.flow_control == 2 { IXON | IXOFF } else { 0 };
        tio.oflag = 0;
        tio.lflag = 0;
        tio.cflag = (tio.cflag & HUPCL)
            | CREAD
            | CLOCAL
            | (c_ulong::from(cfg.data_bits - 5) << 8)
            | if cfg.stop_bits == 0 { 0 } else { CSTOPB }
            | match cfg.parity {
                1 => PARENB | PARODD,
                2 => PARENB,
                _ => 0,
            }
            | if cfg.flow_control == 1 { CRTSCTS } else { 0 };
        tio.ispeed = if standard { c_ulong::from(cfg.baud_rate) } else { 9600 };
        tio.ospeed = tio.ispeed;
        tio.cc[VMIN] = 1;
        tio.cc[VTIME] = 0;
        tio.cc[VSTART] = 0x11;
        tio.cc[VSTOP] = 0x13;
        // SAFETY: as above.
        if unsafe { tcsetattr(fd, 0, &tio) } != 0 {
            return Err(io::Error::last_os_error());
        }
        if !standard {
            let speed = c_ulong::from(cfg.baud_rate);
            // SAFETY: IOSSIOSPEED reads one speed_t.
            if unsafe { ioctl(fd, IOSSIOSPEED, &speed) } != 0 {
                return Err(io::Error::from_raw_os_error(EINVAL));
            }
        }
        Ok(())
    }

    /// The call-out ports, without the system's own that are no console.
    pub fn is_port(name: &str) -> bool {
        name.starts_with("cu.") && !name.contains("Bluetooth") && name != "cu.debug-console" && name != "cu.wlan-debug"
    }
}

const O_RDWR: c_int = 2;
const EINVAL: i32 = 22;
const POLLIN: c_short = 1;
const POLLOUT: c_short = 4;
/// LOCK_EX | LOCK_NB.
const LOCK_NOW: c_int = 2 | 4;

#[repr(C)]
struct PollFd {
    fd: c_int,
    events: c_short,
    revents: c_short,
}

unsafe extern "C" {
    fn open(path: *const c_char, oflag: c_int, ...) -> c_int;
    fn close(fd: c_int) -> c_int;
    fn ioctl(fd: c_int, request: c_ulong, ...) -> c_int;
    fn read(fd: c_int, buf: *mut c_void, count: usize) -> isize;
    fn write(fd: c_int, buf: *const c_void, count: usize) -> isize;
    fn poll(fds: *mut PollFd, count: sys::NFds, timeout: c_int) -> c_int;
    fn tcflush(fd: c_int, queue: c_int) -> c_int;
    fn flock(fd: c_int, operation: c_int) -> c_int;
}

/// Ends the thread's wait: one end written by whoever has something for it.
pub struct Waker {
    tx: UnixStream,
    rx: UnixStream,
}

impl Waker {
    pub fn new() -> io::Result<Self> {
        let (tx, rx) = UnixStream::pair()?;
        tx.set_nonblocking(true)?;
        rx.set_nonblocking(true)?;
        Ok(Self { tx, rx })
    }

    pub fn wake(&self) {
        // Full: the thread is woken already.
        let _ = (&self.tx).write(&[1]);
    }

    fn clear(&self) {
        let mut buf = [0u8; 256];
        while matches!((&self.rx).read(&mut buf), Ok(n) if n == buf.len()) {}
    }
}

fn open_error(port: &str, err: &io::Error) -> SerialError {
    let kind = match err.raw_os_error() {
        // No such file, no such device or address, no such device, not a terminal.
        Some(2 | 6 | 19 | 25) => "not_found",
        Some(1 | 13) => "permission_denied",
        Some(16) => "busy",
        Some(EINVAL) => "bad_settings",
        _ => "io_error",
    };
    SerialError::new(kind, format!("{port}: {err}"))
}

pub fn list_ports() -> Vec<String> {
    let mut out: Vec<String> = std::fs::read_dir("/dev")
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|name| sys::is_port(name))
        .map(|name| format!("/dev/{name}"))
        .collect();
    sort_port_names(&mut out);
    out
}

pub struct NativeSerialPort {
    fd: c_int,
    chunk: usize,
}

impl NativeSerialPort {
    pub fn open(cfg: &SerialOpenConfig) -> Result<Self, SerialError> {
        let name = cfg.port_name.trim();
        if name.contains('\0') {
            return Err(SerialError::new("bad_config", "Serial port name contains a NUL."));
        }
        // Only a serial device is opened: a saved host may come from somebody else's file, and name
        // any other, another program's terminal among them (posix_terminal_not_port). Its links
        // followed (/dev/serial/by-id), and what they lead to opened.
        let real = std::fs::canonicalize(name).map_err(|e| open_error(name, &e))?;
        let kind = std::fs::metadata(&real).map_err(|e| open_error(name, &e))?.file_type();
        let is_port = !posix_terminal_not_port(&real.to_string_lossy(), cfg!(target_os = "macos"));
        // The tests' stand-in for a device is a pseudo-terminal they made themselves.
        #[cfg(test)]
        let is_port = is_port || super::tests::is_stand_in(&real.to_string_lossy());
        if !kind.is_char_device() || !is_port {
            return Err(SerialError::new("not_found", format!("{name}: not a serial port")));
        }
        let path = CString::new(real.into_os_string().into_vec())
            .map_err(|_| SerialError::new("bad_config", "Serial port name contains a NUL."))?;
        // Not waiting for a carrier (O_NONBLOCK), and not passed on to the programs of a local
        // terminal, which would keep the port busy after it is closed here (O_CLOEXEC).
        // SAFETY: a valid C string.
        let fd = unsafe { open(path.as_ptr(), O_RDWR | sys::O_NOCTTY | sys::O_NONBLOCK | sys::O_CLOEXEC) };
        if fd < 0 {
            return Err(open_error(name, &io::Error::last_os_error()));
        }
        let port = Self { fd, chunk: cfg.chunk() };
        // Two programs reading one port each get half of it. A lock for those that ask for one
        // (picocom, tio, pyserial), and the port's own flag, which refuses any later open.
        // SAFETY: plain calls on an open descriptor.
        unsafe {
            if flock(fd, LOCK_NOW) != 0 && io::Error::last_os_error().raw_os_error() == Some(sys::EWOULDBLOCK) {
                return Err(SerialError::new("busy", format!("{name}: another program has it locked")));
            }
            ioctl(fd, sys::TIOCEXCL);
        }
        sys::configure(fd, cfg).map_err(|e| open_error(name, &e))?;
        Ok(port)
    }

    /// What the system holds that the device has not taken yet.
    fn unsent(&self) -> usize {
        let mut n: c_int = 0;
        // SAFETY: TIOCOUTQ writes one int.
        if unsafe { ioctl(self.fd, sys::TIOCOUTQ, &mut n) } == 0 { n.max(0) as usize } else { 0 }
    }

    /// Reads and writes until the port is closed (Ok) or ends by itself (Err).
    pub fn run(self, shared: &Shared, sink: &impl Sink) -> Result<(), SerialError> {
        let mut progress = Progress::default();
        let mut buf = [0u8; 4096];
        let mut unsent = 0;
        loop {
            // Read before the queue: nothing is queued after it is set, so a queue seen empty then
            // is empty for good.
            let closing = shared.is_closing();
            let queued = shared.has_queued();
            let now_unsent = self.unsent();
            let waiting = queued || now_unsent > 0;
            if !waiting || now_unsent < unsent {
                progress.moved(sink);
            } else {
                progress.waiting(sink);
            }
            unsent = now_unsent;
            if closing && (!waiting || progress.close_now()) {
                return Ok(());
            }
            let mut fds = [
                PollFd { fd: self.fd, events: if queued { POLLIN | POLLOUT } else { POLLIN }, revents: 0 },
                PollFd { fd: shared.waker.rx.as_raw_fd(), events: POLLIN, revents: 0 },
            ];
            let timeout = match (closing, waiting) {
                (true, _) => 20,
                (false, true) => 200,
                (false, false) => -1,
            };
            // SAFETY: two valid entries.
            if unsafe { poll(fds.as_mut_ptr(), fds.len() as sys::NFds, timeout) } < 0 {
                let err = io::Error::last_os_error();
                if err.kind() == io::ErrorKind::Interrupted {
                    continue;
                }
                return Err(SerialError::new("io_error", format!("poll: {err}")));
            }
            if fds[1].revents != 0 {
                shared.waker.clear();
            }
            let ready = fds[0].revents;
            // Anything but room to write is read: a hang-up and an error show as the end of the
            // data (0) or an error of the read, once what came before them was taken.
            if ready & !POLLOUT != 0 {
                // SAFETY: the buffer's own length.
                let n = unsafe { read(self.fd, buf.as_mut_ptr().cast(), buf.len()) };
                if n > 0 {
                    sink.data(&buf[..n as usize]);
                } else if n == 0 {
                    return Err(SerialError::new("unplugged", "the port hung up"));
                } else {
                    check(&io::Error::last_os_error(), "read")?;
                    if ready & POLLIN == 0 {
                        // An error poll sees and read does not: not asked again without a pause.
                        std::thread::sleep(Duration::from_millis(50));
                    }
                }
            }
            if ready & POLLOUT != 0 {
                let next = shared.peek(self.chunk);
                // SAFETY: the bytes' own length.
                let n = unsafe { write(self.fd, next.as_ptr().cast(), next.len()) };
                if n > 0 {
                    shared.took(n as usize);
                    unsent += n as usize;
                    progress.moved(sink);
                } else if n < 0 {
                    check(&io::Error::last_os_error(), "write")?;
                }
            }
        }
    }
}

/// Ok where [err] passes by itself.
fn check(err: &io::Error, what: &str) -> Result<(), SerialError> {
    if matches!(err.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted) {
        return Ok(());
    }
    // I/O error, no such device or address, bad descriptor, no such device: the device went.
    let kind = if matches!(err.raw_os_error(), Some(5 | 6 | 9 | 19)) { "unplugged" } else { "io_error" };
    Err(SerialError::new(kind, format!("{what}: {err}")))
}

impl Drop for NativeSerialPort {
    fn drop(&mut self) {
        // SAFETY: the descriptor is this port's, closed once.
        unsafe {
            // What a held line keeps from going out: a close would wait up to 30 seconds for it.
            tcflush(self.fd, sys::TCIOFLUSH);
            ioctl(self.fd, sys::TIOCNXCL);
            close(self.fd);
        }
    }
}
