//! Native Local Serial Console UART backend (ZestSSH 6.0, A10).
//!
//! Uses direct OS system calls (Win32 kernel32 on Windows, POSIX termios on macOS/Linux) with
//! zero additional third-party crates. On unsupported targets (Android/iOS) returns an explicit
//! structured `unsupported` error cleanly.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

/// UART configuration passed from Dart for opening a local serial port.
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

/// Structured serial error returned across FFI as JSON so Dart maps busy, permission_denied,
/// not_found, unsupported, and io_error deterministically without fragile string matching.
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
        let trimmed = self.port_name.trim();
        if trimmed.is_empty() {
            return Err(SerialError::new("bad_config", "Serial port name is required."));
        }
        if self.baud_rate < 300 || self.baud_rate > 4_000_000 {
            return Err(SerialError::new("bad_config", "Baud rate out of range (300..4000000)."));
        }
        if !(5..=8).contains(&self.data_bits) {
            return Err(SerialError::new("bad_config", "Data bits must be 5..8."));
        }
        if self.parity > 4 {
            return Err(SerialError::new("bad_config", "Invalid parity code."));
        }
        if self.stop_bits > 2 {
            return Err(SerialError::new("bad_config", "Invalid stop bits code."));
        }
        if self.flow_control > 2 {
            return Err(SerialError::new("bad_config", "Invalid flow control code."));
        }
        Ok(())
    }
}

/// Normalizes a Windows COM port path to `\\.\COMn` so ports >= COM10 open reliably.
pub fn normalize_windows_port_path(port_name: &str) -> String {
    let trimmed = port_name.trim();
    if trimmed.starts_with(r"\\.\") {
        trimmed.to_string()
    } else {
        format!(r"\\.\{trimmed}")
    }
}

/// Natural numeric sort key so `COM2` sorts before `COM10` and `ttyUSB2` sorts before `ttyUSB10`.
pub fn sort_port_names(ports: &mut [String]) {
    fn split(s: &str) -> (&str, u64) {
        let idx = s.rfind(|c: char| !c.is_ascii_digit()).map(|i| i + 1).unwrap_or(0);
        let prefix = &s[..idx];
        let num = s[idx..].parse::<u64>().unwrap_or(u64::MAX);
        (prefix, num)
    }
    ports.sort_by(|a, b| {
        let (pa, na) = split(a);
        let (pb, nb) = split(b);
        pa.to_ascii_lowercase()
            .cmp(&pb.to_ascii_lowercase())
            .then_with(|| na.cmp(&nb))
            .then_with(|| a.cmp(b))
    });
}

#[cfg(windows)]
pub mod platform {
    use super::{SerialError, SerialOpenConfig, normalize_windows_port_path, sort_port_names};
    use std::ffi::{OsStr, c_void};
    use std::os::windows::ffi::OsStrExt;

    type HANDLE = *mut c_void;
    const INVALID_HANDLE_VALUE: HANDLE = -1isize as HANDLE;
    const GENERIC_READ: u32 = 0x8000_0000;
    const GENERIC_WRITE: u32 = 0x4000_0000;
    const OPEN_EXISTING: u32 = 3;

    #[repr(C)]
    #[derive(Default)]
    struct DCB {
        dcb_length: u32,
        baud_rate: u32,
        flags: u32,
        w_reserved: u16,
        xon_lim: u16,
        xoff_lim: u16,
        byte_size: u8,
        parity: u8,
        stop_bits: u8,
        xon_char: i8,
        xoff_char: i8,
        error_char: i8,
        eof_char: i8,
        evt_char: i8,
        w_reserved1: u16,
    }

    #[repr(C)]
    #[derive(Default)]
    struct COMMTIMEOUTS {
        read_interval_timeout: u32,
        read_total_timeout_multiplier: u32,
        read_total_timeout_constant: u32,
        write_total_timeout_multiplier: u32,
        write_total_timeout_constant: u32,
    }

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn CreateFileW(
            lp_file_name: *const u16,
            dw_desired_access: u32,
            dw_share_mode: u32,
            lp_security_attributes: *mut c_void,
            dw_creation_disposition: u32,
            dw_flags_and_attributes: u32,
            h_template_file: HANDLE,
        ) -> HANDLE;
        fn QueryDosDeviceW(lp_device_name: *const u16, lp_target_path: *mut u16, ucch_max: u32) -> u32;
        fn GetCommState(h_file: HANDLE, lp_dcb: *mut DCB) -> i32;
        fn SetCommState(h_file: HANDLE, lp_dcb: *const DCB) -> i32;
        fn SetCommTimeouts(h_file: HANDLE, lp_comm_timeouts: *const COMMTIMEOUTS) -> i32;
        fn ReadFile(
            h_file: HANDLE,
            lp_buffer: *mut u8,
            n_number_of_bytes_to_read: u32,
            lp_number_of_bytes_read: *mut u32,
            lp_overlapped: *mut c_void,
        ) -> i32;
        fn WriteFile(
            h_file: HANDLE,
            lp_buffer: *const u8,
            n_number_of_bytes_to_write: u32,
            lp_number_of_bytes_written: *mut u32,
            lp_overlapped: *mut c_void,
        ) -> i32;
        fn CloseHandle(h_object: HANDLE) -> i32;
        fn GetLastError() -> u32;
    }

    pub fn map_win32_error(port_name: &str, code: u32) -> SerialError {
        match code {
            2 | 3 => SerialError::new("not_found", format!("Serial port {port_name} was not found.")),
            5 | 32 => SerialError::new(
                "busy",
                format!("Serial port {port_name} is busy or access was denied (close any other app using it)."),
            ),
            _ => SerialError::new("io_error", format!("Failed to open {port_name} (Win32 error {code}).")),
        }
    }

    /// Computes Win32 DCB flags: binary mode enabled, DTR enabled (DTR_CONTROL_ENABLE),
    /// fParity enabled when parity != 0, and requested RTS/CTS or XON/XOFF flow control.
    pub fn build_dcb_flags(parity: u8, flow_control: u8) -> u32 {
        // Bit 0: fBinary = 1
        // Bits 4..5: fDtrControl = DTR_CONTROL_ENABLE (1)
        let mut flags: u32 = 0x0001 | (1 << 4);
        if parity != 0 {
            // Bit 1: fParity = 1
            flags |= 1 << 1;
        }
        if flow_control == 1 {
            // Bit 2: fOutxCtsFlow, Bits 12..13: fRtsControl = RTS_CONTROL_HANDSHAKE (2)
            flags |= (1 << 2) | (2 << 12);
        } else {
            // Bits 12..13: fRtsControl = RTS_CONTROL_ENABLE (1) when hardware handshake is off
            flags |= 1 << 12;
            if flow_control == 2 {
                // Bit 8: fOutX, Bit 9: fInX
                flags |= (1 << 8) | (1 << 9);
            }
        }
        flags
    }

    pub fn list_ports() -> Vec<String> {
        let mut buf_len: usize = 65_536;
        for _ in 0..4 {
            let mut buf = vec![0u16; buf_len];
            let written = unsafe { QueryDosDeviceW(std::ptr::null(), buf.as_mut_ptr(), buf.len() as u32) };
            if written == 0 {
                let err = unsafe { GetLastError() };
                if err == 122 {
                    // ERROR_INSUFFICIENT_BUFFER
                    buf_len *= 2;
                    continue;
                }
                return vec![];
            }
            let slice = &buf[..written as usize];
            let mut out = Vec::new();
            for part in slice.split(|&c| c == 0) {
                if part.is_empty() {
                    continue;
                }
                let name = String::from_utf16_lossy(part);
                if name.len() >= 4
                    && name[..3].eq_ignore_ascii_case("COM")
                    && name[3..].bytes().all(|b| b.is_ascii_digit())
                {
                    out.push(name);
                }
            }
            sort_port_names(&mut out);
            out.dedup();
            return out;
        }
        vec![]
    }

    pub struct NativeSerialPort {
        handle: HANDLE,
    }

    // SAFETY: Win32 file HANDLEs are process-wide kernel handles safe to transfer across threads.
    unsafe impl Send for NativeSerialPort {}

    impl NativeSerialPort {
        pub fn open(cfg: &SerialOpenConfig) -> Result<Self, SerialError> {
            cfg.validate()?;
            let path = normalize_windows_port_path(&cfg.port_name);
            let wide: Vec<u16> = OsStr::new(&path).encode_wide().chain(Some(0)).collect();
            let handle = unsafe {
                CreateFileW(
                    wide.as_ptr(),
                    GENERIC_READ | GENERIC_WRITE,
                    0,
                    std::ptr::null_mut(),
                    OPEN_EXISTING,
                    0,
                    std::ptr::null_mut(),
                )
            };
            if handle == INVALID_HANDLE_VALUE {
                let err = unsafe { GetLastError() };
                return Err(map_win32_error(&cfg.port_name, err));
            }
            let port = Self { handle };
            let mut dcb = DCB {
                dcb_length: std::mem::size_of::<DCB>() as u32,
                ..Default::default()
            };
            if unsafe { GetCommState(port.handle, &mut dcb) } == 0 {
                return Err(SerialError::new("io_error", "GetCommState failed."));
            }
            dcb.baud_rate = cfg.baud_rate;
            dcb.byte_size = cfg.data_bits;
            dcb.parity = cfg.parity;
            dcb.stop_bits = cfg.stop_bits;
            dcb.flags = build_dcb_flags(cfg.parity, cfg.flow_control);
            if unsafe { SetCommState(port.handle, &dcb) } == 0 {
                return Err(SerialError::new("io_error", "SetCommState failed."));
            }
            let timeouts = COMMTIMEOUTS {
                read_interval_timeout: 20,
                read_total_timeout_multiplier: 0,
                read_total_timeout_constant: 50,
                write_total_timeout_multiplier: 0,
                write_total_timeout_constant: 2000,
            };
            if unsafe { SetCommTimeouts(port.handle, &timeouts) } == 0 {
                return Err(SerialError::new("io_error", "SetCommTimeouts failed."));
            }
            Ok(port)
        }

        pub fn read(&self, buf: &mut [u8]) -> Result<usize, SerialError> {
            let mut read = 0u32;
            let ok = unsafe {
                ReadFile(
                    self.handle,
                    buf.as_mut_ptr(),
                    buf.len() as u32,
                    &mut read,
                    std::ptr::null_mut(),
                )
            };
            if ok == 0 {
                let err = unsafe { GetLastError() };
                return Err(SerialError::new("io_error", format!("Serial read failed (Win32 error {err}).")));
            }
            Ok(read as usize)
        }

        pub fn write(&self, data: &[u8]) -> Result<usize, SerialError> {
            let mut offset = 0usize;
            while offset < data.len() {
                let mut written = 0u32;
                let remaining = &data[offset..];
                let ok = unsafe {
                    WriteFile(
                        self.handle,
                        remaining.as_ptr(),
                        remaining.len() as u32,
                        &mut written,
                        std::ptr::null_mut(),
                    )
                };
                if ok == 0 {
                    let err = unsafe { GetLastError() };
                    return Err(SerialError::new("io_error", format!("Serial write failed (Win32 error {err}).")));
                }
                if written == 0 {
                    return Err(SerialError::new("io_error", "Serial write timed out before completing."));
                }
                offset += written as usize;
            }
            Ok(offset)
        }
    }

    impl Drop for NativeSerialPort {
        fn drop(&mut self) {
            if self.handle != INVALID_HANDLE_VALUE && !self.handle.is_null() {
                unsafe {
                    CloseHandle(self.handle);
                }
            }
        }
    }
}

#[cfg(unix)]
pub mod platform {
    use super::{SerialError, SerialOpenConfig, sort_port_names};
    use std::ffi::CString;
    use std::fs;
    use std::io;
    use std::os::raw::{c_int, c_uchar, c_uint, c_ulong, c_void};

    #[cfg(target_os = "macos")]
    type TcFlag = c_ulong;
    #[cfg(not(target_os = "macos"))]
    type TcFlag = c_uint;

    #[cfg(target_os = "macos")]
    type Speed = c_ulong;
    #[cfg(not(target_os = "macos"))]
    type Speed = c_uint;

    #[cfg(target_os = "macos")]
    const NCCS: usize = 20;
    #[cfg(not(target_os = "macos"))]
    const NCCS: usize = 32;

    #[repr(C)]
    struct Termios {
        c_iflag: TcFlag,
        c_oflag: TcFlag,
        c_cflag: TcFlag,
        c_lflag: TcFlag,
        #[cfg(not(target_os = "macos"))]
        c_line: c_uchar,
        c_cc: [c_uchar; NCCS],
        c_ispeed: Speed,
        c_ospeed: Speed,
    }

    const O_RDWR: c_int = 2;
    #[cfg(target_os = "macos")]
    const O_NOCTTY: c_int = 0x20000;
    #[cfg(not(target_os = "macos"))]
    const O_NOCTTY: c_int = 0o400;

    #[cfg(target_os = "macos")]
    const O_NONBLOCK: c_int = 0x0004;
    #[cfg(not(target_os = "macos"))]
    const O_NONBLOCK: c_int = 0o4000;

    const TCSANOW: c_int = 0;

    #[cfg(target_os = "macos")]
    const CSIZE: TcFlag = 0x0000_0300;
    #[cfg(target_os = "macos")]
    const CS5: TcFlag = 0x0000_0000;
    #[cfg(target_os = "macos")]
    const CS6: TcFlag = 0x0000_0100;
    #[cfg(target_os = "macos")]
    const CS7: TcFlag = 0x0000_0200;
    #[cfg(target_os = "macos")]
    const CS8: TcFlag = 0x0000_0300;
    #[cfg(target_os = "macos")]
    const CSTOPB: TcFlag = 0x0000_0400;
    #[cfg(target_os = "macos")]
    const CREAD: TcFlag = 0x0000_0800;
    #[cfg(target_os = "macos")]
    const PARENB: TcFlag = 0x0000_1000;
    #[cfg(target_os = "macos")]
    const PARODD: TcFlag = 0x0000_2000;
    #[cfg(target_os = "macos")]
    const CLOCAL: TcFlag = 0x0000_8000;
    #[cfg(target_os = "macos")]
    const CRTSCTS: TcFlag = 0x0003_0000;
    #[cfg(target_os = "macos")]
    const IXON: TcFlag = 0x0000_0200;
    #[cfg(target_os = "macos")]
    const IXOFF: TcFlag = 0x0000_0400;
    #[cfg(target_os = "macos")]
    const VMIN: usize = 16;
    #[cfg(target_os = "macos")]
    const VTIME: usize = 17;

    #[cfg(not(target_os = "macos"))]
    const CSIZE: TcFlag = 0o000060;
    #[cfg(not(target_os = "macos"))]
    const CS5: TcFlag = 0o000000;
    #[cfg(not(target_os = "macos"))]
    const CS6: TcFlag = 0o000020;
    #[cfg(not(target_os = "macos"))]
    const CS7: TcFlag = 0o000040;
    #[cfg(not(target_os = "macos"))]
    const CS8: TcFlag = 0o000060;
    #[cfg(not(target_os = "macos"))]
    const CSTOPB: TcFlag = 0o000100;
    #[cfg(not(target_os = "macos"))]
    const CREAD: TcFlag = 0o000200;
    #[cfg(not(target_os = "macos"))]
    const PARENB: TcFlag = 0o000400;
    #[cfg(not(target_os = "macos"))]
    const PARODD: TcFlag = 0o001000;
    #[cfg(not(target_os = "macos"))]
    const CLOCAL: TcFlag = 0o004000;
    #[cfg(not(target_os = "macos"))]
    const CRTSCTS: TcFlag = 0o20000000000;
    #[cfg(not(target_os = "macos"))]
    const IXON: TcFlag = 0o002000;
    #[cfg(not(target_os = "macos"))]
    const IXOFF: TcFlag = 0o010000;
    #[cfg(not(target_os = "macos"))]
    const VMIN: usize = 6;
    #[cfg(not(target_os = "macos"))]
    const VTIME: usize = 5;

    #[cfg(target_os = "macos")]
    const TIOCEXCL: std::ffi::c_ulong = 0x2000_740D;
    #[cfg(not(target_os = "macos"))]
    const TIOCEXCL: std::ffi::c_ulong = 0x540C;

    unsafe extern "C" {
        fn open(path: *const std::ffi::c_char, oflag: c_int, ...) -> c_int;
        fn close(fd: c_int) -> c_int;
        fn ioctl(fd: c_int, request: std::ffi::c_ulong, ...) -> c_int;
        fn read(fd: c_int, buf: *mut c_void, count: usize) -> isize;
        fn write(fd: c_int, buf: *const c_void, count: usize) -> isize;
        fn tcgetattr(fd: c_int, termios_p: *mut Termios) -> c_int;
        fn tcsetattr(fd: c_int, optional_actions: c_int, termios_p: *const Termios) -> c_int;
        fn cfmakeraw(termios_p: *mut Termios);
        fn cfsetispeed(termios_p: *mut Termios, speed: Speed) -> c_int;
        fn cfsetospeed(termios_p: *mut Termios, speed: Speed) -> c_int;
    }

    fn baud_to_speed(baud: u32) -> Option<Speed> {
        #[cfg(target_os = "macos")]
        {
            Some(baud as Speed)
        }
        #[cfg(not(target_os = "macos"))]
        {
            match baud {
                300 => Some(0o000007),
                1200 => Some(0o000011),
                2400 => Some(0o000013),
                4800 => Some(0o000014),
                9600 => Some(0o000015),
                19200 => Some(0o000016),
                38400 => Some(0o000017),
                57600 => Some(0o010001),
                115200 => Some(0o010002),
                230400 => Some(0o010003),
                460800 => Some(0o010004),
                921600 => Some(0o010007),
                _ => None,
            }
        }
    }

    fn map_errno(port_name: &str, err: io::Error) -> SerialError {
        match err.raw_os_error() {
            Some(2) => SerialError::new("not_found", format!("Serial port {port_name} was not found.")),
            Some(13) | Some(1) => SerialError::new(
                "permission_denied",
                format!("Permission denied opening {port_name}."),
            ),
            Some(16) => SerialError::new("busy", format!("Serial port {port_name} is busy.")),
            _ => SerialError::new("io_error", format!("Failed to open {port_name}: {err}")),
        }
    }

    pub fn list_ports() -> Vec<String> {
        let mut out = Vec::new();
        if let Ok(entries) = fs::read_dir("/dev") {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                let keep = if cfg!(target_os = "macos") {
                    name.starts_with("cu.") && !name.contains("Bluetooth")
                } else {
                    name.starts_with("ttyUSB") || name.starts_with("ttyACM") || name.starts_with("ttyS")
                };
                if keep {
                    out.push(format!("/dev/{name}"));
                }
            }
        }
        sort_port_names(&mut out);
        out.dedup();
        out
    }

    pub struct NativeSerialPort {
        fd: c_int,
    }

    impl NativeSerialPort {
        pub fn open(cfg: &SerialOpenConfig) -> Result<Self, SerialError> {
            cfg.validate()?;
            let speed = baud_to_speed(cfg.baud_rate)
                .ok_or_else(|| SerialError::new("bad_config", format!("Unsupported POSIX baud rate: {}", cfg.baud_rate)))?;
            let cpath = CString::new(cfg.port_name.trim())
                .map_err(|_| SerialError::new("bad_config", "Serial port name contains NUL byte."))?;
            let fd = unsafe { open(cpath.as_ptr(), O_RDWR | O_NOCTTY | O_NONBLOCK) };
            if fd < 0 {
                return Err(map_errno(&cfg.port_name, io::Error::last_os_error()));
            }
            let port = Self { fd };
            // Request exclusive access (TIOCEXCL) so concurrent processes fail cleanly with "busy".
            if unsafe { ioctl(port.fd, TIOCEXCL) } != 0 {
                let err = io::Error::last_os_error();
                if err.raw_os_error() == Some(16) {
                    return Err(SerialError::new("busy", format!("Serial port {} is busy.", cfg.port_name)));
                }
            }
            let mut tio: Termios = unsafe { std::mem::zeroed() };
            if unsafe { tcgetattr(port.fd, &mut tio) } != 0 {
                return Err(map_errno(&cfg.port_name, io::Error::last_os_error()));
            }
            unsafe { cfmakeraw(&mut tio) };
            tio.c_cflag |= CREAD | CLOCAL;
            tio.c_cflag &= !CSIZE;
            tio.c_cflag |= match cfg.data_bits {
                5 => CS5,
                6 => CS6,
                7 => CS7,
                _ => CS8,
            };
            tio.c_cflag &= !(PARENB | PARODD);
            if cfg.parity == 1 {
                tio.c_cflag |= PARENB | PARODD;
            } else if cfg.parity == 2 {
                tio.c_cflag |= PARENB;
            }
            if cfg.stop_bits == 2 {
                tio.c_cflag |= CSTOPB;
            } else {
                tio.c_cflag &= !CSTOPB;
            }
            tio.c_cflag &= !CRTSCTS;
            tio.c_iflag &= !(IXON | IXOFF);
            if cfg.flow_control == 1 {
                tio.c_cflag |= CRTSCTS;
            } else if cfg.flow_control == 2 {
                tio.c_iflag |= IXON | IXOFF;
            }
            tio.c_cc[VMIN] = 0;
            tio.c_cc[VTIME] = 1;
            unsafe {
                cfsetispeed(&mut tio, speed);
                cfsetospeed(&mut tio, speed);
            }
            if unsafe { tcsetattr(port.fd, TCSANOW, &tio) } != 0 {
                return Err(map_errno(&cfg.port_name, io::Error::last_os_error()));
            }
            Ok(port)
        }

        pub fn read(&self, buf: &mut [u8]) -> Result<usize, SerialError> {
            let n = unsafe { read(self.fd, buf.as_mut_ptr().cast(), buf.len()) };
            if n < 0 {
                let err = io::Error::last_os_error();
                if err.kind() == io::ErrorKind::WouldBlock {
                    return Ok(0);
                }
                return Err(SerialError::new("io_error", format!("Serial read failed: {err}")));
            }
            Ok(n as usize)
        }

        pub fn write(&self, data: &[u8]) -> Result<usize, SerialError> {
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
            let mut offset = 0usize;
            while offset < data.len() {
                let remaining = &data[offset..];
                let n = unsafe { write(self.fd, remaining.as_ptr().cast(), remaining.len()) };
                if n < 0 {
                    let err = io::Error::last_os_error();
                    if err.kind() == io::ErrorKind::Interrupted {
                        continue;
                    }
                    if err.kind() == io::ErrorKind::WouldBlock {
                        if std::time::Instant::now() >= deadline {
                            return Err(SerialError::new(
                                "timeout",
                                "Serial write timed out (hardware flow control / CTS may be blocking output).",
                            ));
                        }
                        std::thread::sleep(std::time::Duration::from_millis(5));
                        continue;
                    }
                    return Err(SerialError::new("io_error", format!("Serial write failed: {err}")));
                }
                if n == 0 {
                    return Err(SerialError::new("io_error", "Serial write made zero progress."));
                }
                offset += n as usize;
            }
            Ok(offset)
        }
    }

    impl Drop for NativeSerialPort {
        fn drop(&mut self) {
            if self.fd >= 0 {
                unsafe {
                    close(self.fd);
                }
            }
        }
    }
}

#[cfg(not(any(windows, unix)))]
pub mod platform {
    use super::{SerialError, SerialOpenConfig};

    pub fn list_ports() -> Vec<String> {
        vec![]
    }

    pub struct NativeSerialPort;

    impl NativeSerialPort {
        pub fn open(_cfg: &SerialOpenConfig) -> Result<Self, SerialError> {
            Err(SerialError::new("unsupported", "Local serial ports are not supported on this platform."))
        }
        pub fn read(&self, _buf: &mut [u8]) -> Result<usize, SerialError> {
            Err(SerialError::new("unsupported", "Local serial ports are not supported on this platform."))
        }
        pub fn write(&self, _data: &[u8]) -> Result<usize, SerialError> {
            Err(SerialError::new("unsupported", "Local serial ports are not supported on this platform."))
        }
    }
}

static NEXT_HANDLE: AtomicU64 = AtomicU64::new(1);
static PORTS: OnceLock<Mutex<HashMap<u64, Arc<Mutex<platform::NativeSerialPort>>>>> = OnceLock::new();

fn registry() -> &'static Mutex<HashMap<u64, Arc<Mutex<platform::NativeSerialPort>>>> {
    PORTS.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Lists detected local serial ports as JSON (`{"ports":["COM1","COM2"]}`).
pub fn list_ports_json() -> String {
    let ports = platform::list_ports();
    serde_json::json!({ "ports": ports }).to_string()
}

/// Opens a serial port from JSON [SerialOpenConfig], returning `{"handle":N}` or `{"error":{...}}`.
pub fn open_json(config_json: &str) -> String {
    let cfg: SerialOpenConfig = match serde_json::from_str(config_json) {
        Ok(c) => c,
        Err(e) => {
            return serde_json::json!({
                "error": SerialError::new("bad_config", format!("Invalid serial config JSON: {e}"))
            })
            .to_string();
        }
    };
    match platform::NativeSerialPort::open(&cfg) {
        Ok(port) => {
            let id = NEXT_HANDLE.fetch_add(1, Ordering::Relaxed);
            if let Ok(mut map) = registry().lock() {
                map.insert(id, Arc::new(Mutex::new(port)));
            }
            serde_json::json!({ "handle": id }).to_string()
        }
        Err(err) => serde_json::json!({ "error": err }).to_string(),
    }
}

/// Reads up to `buf.len()` bytes from [handle]. Returns `>= 0` bytes read, or `-1` on invalid handle/error.
pub fn read_bytes(handle: u64, buf: &mut [u8]) -> i32 {
    let port = match registry().lock().ok().and_then(|m| m.get(&handle).cloned()) {
        Some(p) => p,
        None => return -1,
    };
    let guard = match port.lock() {
        Ok(g) => g,
        Err(_) => return -1,
    };
    match guard.read(buf) {
        Ok(n) => n as i32,
        Err(_) => -1,
    }
}

/// Writes `data` to [handle]. Returns bytes written (`>= 0`), or `-1` on invalid handle/error.
pub fn write_bytes(handle: u64, data: &[u8]) -> i32 {
    let port = match registry().lock().ok().and_then(|m| m.get(&handle).cloned()) {
        Some(p) => p,
        None => return -1,
    };
    let guard = match port.lock() {
        Ok(g) => g,
        Err(_) => return -1,
    };
    match guard.write(data) {
        Ok(n) => n as i32,
        Err(_) => -1,
    }
}

/// Closes [handle] immediately, dropping the underlying OS handle/fd.
pub fn close_handle(handle: u64) {
    if let Ok(mut map) = registry().lock() {
        map.remove(&handle);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_config_normalizes_paths_and_sorts_com_ports_numerically() {
        let ok = SerialOpenConfig {
            port_name: "COM12".to_string(),
            baud_rate: 115200,
            data_bits: 8,
            parity: 2,
            stop_bits: 0,
            flow_control: 1,
        };
        assert!(ok.validate().is_ok());
        assert_eq!(normalize_windows_port_path("COM12"), r"\\.\COM12");
        assert_eq!(normalize_windows_port_path(r"\\.\COM3"), r"\\.\COM3");

        let mut ports = vec!["COM10".into(), "COM2".into(), "COM1".into(), "COM11".into()];
        sort_port_names(&mut ports);
        assert_eq!(ports, vec!["COM1", "COM2", "COM10", "COM11"]);

        #[cfg(windows)]
        {
            let flags_none = platform::build_dcb_flags(0, 0);
            // fBinary (bit 0) + fDtrControl enable (bit 4) + fRtsControl enable (bit 12), fParity off (bit 1 = 0)
            assert_eq!(flags_none & 1, 1);
            assert_eq!((flags_none >> 4) & 3, 1);
            assert_eq!((flags_none >> 1) & 1, 0);

            let flags_even_rts = platform::build_dcb_flags(2, 1);
            // fParity on (bit 1 = 1), fOutxCtsFlow (bit 2 = 1), fRtsControl handshake (bits 12..13 = 2)
            assert_eq!((flags_even_rts >> 1) & 1, 1);
            assert_eq!((flags_even_rts >> 2) & 1, 1);
            assert_eq!((flags_even_rts >> 12) & 3, 2);

            assert_eq!(platform::map_win32_error("COM9", 2).kind, "not_found");
            assert_eq!(platform::map_win32_error("COM9", 5).kind, "busy");
            assert_eq!(platform::map_win32_error("COM9", 32).kind, "busy");
        }

        let bad_baud = SerialOpenConfig { baud_rate: 10, ..ok.clone() };
        assert!(bad_baud.validate().is_err());
        let bad_bits = SerialOpenConfig { data_bits: 9, ..ok };
        assert!(bad_bits.validate().is_err());

        // Missing port returns structured not_found/error JSON (never panics).
        let open_res = open_json(
            r#"{"port_name":"COM255","baud_rate":9600,"data_bits":8,"parity":0,"stop_bits":0,"flow_control":0}"#,
        );
        assert!(open_res.contains("\"error\""), "{open_res}");
    }
}
