use super::*;
use std::sync::mpsc::{Receiver, Sender, channel};

/// The pseudo-terminals the tests made to stand in for a device: opened as a port, which no other
/// terminal of this computer is.
#[cfg(unix)]
static STAND_INS: Mutex<std::collections::BTreeSet<String>> = Mutex::new(std::collections::BTreeSet::new());

#[cfg(unix)]
pub(super) fn is_stand_in(name: &str) -> bool {
    held(&STAND_INS).contains(name)
}

fn config(port: &str) -> SerialOpenConfig {
    SerialOpenConfig { port_name: port.into(), baud_rate: 115_200, data_bits: 8, parity: 0, stop_bits: 0, flow_control: 0 }
}

/// What a port's thread said, in order.
struct Heard {
    tx: Sender<Said>,
}

#[derive(Debug, PartialEq)]
enum Said {
    Data(Vec<u8>),
    Stalled(bool),
    Ended(Result<(), SerialError>),
}

impl Sink for Heard {
    fn data(&self, bytes: &[u8]) {
        self.tx.send(Said::Data(bytes.to_vec())).unwrap();
    }

    fn stalled(&self, stalled: bool) {
        self.tx.send(Said::Stalled(stalled)).unwrap();
    }
}

/// Runs [port] on a thread, as [start] does, telling the receiver what it says.
fn run(port: platform::NativeSerialPort) -> (Arc<Shared>, Receiver<Said>) {
    let shared = Arc::new(Shared::new().unwrap());
    let (tx, rx) = channel();
    let its = shared.clone();
    std::thread::spawn(move || {
        let ended = port.run(&its, &Heard { tx: tx.clone() });
        let _ = tx.send(Said::Ended(ended));
    });
    (shared, rx)
}

const SOON: Duration = Duration::from_secs(10);

fn next(rx: &Receiver<Said>) -> Said {
    rx.recv_timeout(SOON).expect("the port said nothing")
}

fn read_text(rx: &Receiver<Said>, len: usize) -> String {
    let mut out = vec![];
    while out.len() < len {
        match next(rx) {
            Said::Data(d) => out.extend(d),
            other => panic!("{other:?} after {} bytes", out.len()),
        }
    }
    String::from_utf8(out).unwrap()
}

fn unplugged(said: Said) {
    assert!(matches!(&said, Said::Ended(Err(e)) if e.kind == "unplugged"), "{said:?}");
}

#[test]
fn settings_that_no_port_takes_are_refused() {
    let ok = config("COM12");
    assert!(ok.validate().is_ok());
    let refused = |c: SerialOpenConfig| assert_eq!(c.validate().unwrap_err().kind, "bad_config", "{c:?}");
    refused(config("  "));
    refused(config("COM1\0"));
    refused(SerialOpenConfig { baud_rate: 10, ..ok.clone() });
    refused(SerialOpenConfig { baud_rate: 5_000_000, ..ok.clone() });
    refused(SerialOpenConfig { data_bits: 9, ..ok.clone() });
    refused(SerialOpenConfig { parity: 5, ..ok.clone() });
    refused(SerialOpenConfig { flow_control: 3, ..ok.clone() });
    refused(SerialOpenConfig { stop_bits: 1, ..ok.clone() });
    refused(SerialOpenConfig { data_bits: 5, stop_bits: 2, ..ok.clone() });
    assert!(SerialOpenConfig { data_bits: 5, stop_bits: 1, ..ok.clone() }.validate().is_ok());
    assert!(SerialOpenConfig { data_bits: 7, stop_bits: 2, ..ok }.validate().is_ok());
}

#[test]
fn ports_are_named_and_sorted_for_a_person() {
    assert_eq!(windows_port_path(" COM12 ").as_deref(), Some(r"\\.\COM12"));
    assert_eq!(windows_port_path(r"\\.\COM3").as_deref(), Some(r"\\.\COM3"));
    for other in [
        r"\\.\pipe\x", r"pipe\x", r"\\.\UNC\files.example.com\share\x", r"\\files.example.com\share\x", "C:", r"\\.\C:",
        r"\\.\COM1\..\UNC\files.example.com\x", "COM1/../UNC/files.example.com/x", r"\\?\COM3", "", r"\\.\", "..",
    ] {
        assert_eq!(windows_port_path(other), None, "{other}");
    }
    let sorted = |names: &[&str]| {
        let mut ports: Vec<String> = names.iter().map(|s| s.to_string()).collect();
        sort_port_names(&mut ports);
        ports
    };
    assert_eq!(sorted(&["COM10", "COM2", "COM1", "COM11"]), ["COM1", "COM2", "COM10", "COM11"]);
    assert_eq!(
        sorted(&["/dev/ttyS0", "/dev/ttyUSB10", "/dev/ttyUSB2", "/dev/ttyACM0", "/dev/ttyS4"]),
        ["/dev/ttyACM0", "/dev/ttyUSB2", "/dev/ttyUSB10", "/dev/ttyS0", "/dev/ttyS4"]
    );
}

#[test]
fn a_terminal_of_this_computer_is_no_serial_port() {
    for port in ["/dev/ttyUSB0", "/dev/ttyACM1", "/dev/ttyS0", "/dev/ttyAMA0", "/dev/ttymxc2", "/dev/ttyTHS1", "/dev/rfcomm0"] {
        assert!(!posix_terminal_not_port(port, false), "{port}");
    }
    for other in [
        "/dev/pts/0", "/dev/pts/12", "/dev/ptmx", "/dev/tty", "/dev/console", "/dev/tty1", "/dev/tty63", "/dev/ttyp0",
        "/dev/ptyp0", "/dev/ttyea", "/tmp/ttyUSB0", "ttyUSB0", "",
    ] {
        assert!(posix_terminal_not_port(other, false), "{other}");
    }
    for port in ["/dev/cu.usbserial-A10K", "/dev/tty.usbmodem14101", "/dev/cu.SLAB_USBtoUART"] {
        assert!(!posix_terminal_not_port(port, true), "{port}");
    }
    for other in ["/dev/ttys000", "/dev/ttys012", "/dev/tty", "/dev/ptmx", "/dev/console", "/dev/ttyp0", "/dev/pts/1", "/tmp/cu.x"] {
        assert!(posix_terminal_not_port(other, true), "{other}");
    }
}

#[test]
fn nothing_is_said_of_a_write_that_goes_out_and_a_stall_is_said_once() {
    let (tx, rx) = channel();
    let sink = Heard { tx };
    let mut p = Progress { since: Instant::now(), stalled: false, closing: None };
    p.waiting(&sink);
    p.moved(&sink);
    assert!(rx.try_recv().is_err());
    p.since = Instant::now() - STALLED_AFTER;
    p.waiting(&sink);
    p.waiting(&sink);
    assert_eq!(rx.try_recv().unwrap(), Said::Stalled(true));
    assert!(rx.try_recv().is_err());
    assert!(p.close_now(), "a close does not wait for a line that takes nothing");
    p.moved(&sink);
    assert_eq!(rx.try_recv().unwrap(), Said::Stalled(false));
    assert!(!p.close_now());
}

#[test]
fn a_write_too_many_is_refused_whole_and_so_is_what_follows_until_the_rest_has_gone() {
    let shared = Shared::new().unwrap();
    assert!(shared.push(&vec![b'x'; MAX_QUEUED - 1]));
    assert!(!shared.push(b"ab"));
    // It would fit, and would be the end of a paste without its middle.
    assert!(!shared.push(b"c"));
    shared.took(MAX_QUEUED - 2);
    assert!(!shared.push(b"c"));
    assert_eq!(shared.peek(8), b"x");
    shared.took(1);
    assert!(shared.push(b"d"));
    assert_eq!(shared.peek(8), b"d");
}

#[test]
fn nothing_is_taken_once_a_close_has_begun_and_what_was_taken_stays_to_go_out() {
    let shared = Shared::new().unwrap();
    assert!(shared.push(b"reload"));
    shared.close();
    assert!(!shared.push(b"late"));
    assert_eq!(shared.peek(64), b"reload");
}

/// The way the app takes: [start], and what the callback gets.
mod through_the_callback {
    use super::*;

    type Event = (u32, String);

    fn heard() -> &'static Mutex<HashMap<u64, Vec<Event>>> {
        static HEARD: OnceLock<Mutex<HashMap<u64, Vec<Event>>>> = OnceLock::new();
        HEARD.get_or_init(Default::default)
    }

    extern "C" fn hear(handle: u64, kind: u32, _: i64, data: *mut u8, len: usize) {
        let text = if data.is_null() {
            String::new()
        } else {
            // SAFETY: the callback's own pair, freed once.
            unsafe {
                let text = String::from_utf8_lossy(std::slice::from_raw_parts(data, len)).into_owned();
                free_bytes(data, len);
                text
            }
        };
        held(heard()).entry(handle).or_default().push((kind, text));
    }

    fn wait_for(handle: u64, kind: u32) -> Vec<Event> {
        let start = Instant::now();
        loop {
            let events = held(heard()).get(&handle).cloned().unwrap_or_default();
            if events.iter().any(|e| e.0 == kind) {
                return events;
            }
            assert!(start.elapsed() < SOON, "no event {kind}: {events:?}");
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    /// What Dart was handed and has not freed.
    static KEPT: Mutex<Vec<(usize, usize)>> = Mutex::new(Vec::new());

    extern "C" fn keep(_: u64, _: u32, _: i64, data: *mut u8, len: usize) {
        held(&KEPT).push((data as usize, len));
    }

    #[test]
    fn a_device_that_sends_without_end_is_not_read_while_dart_is_behind() {
        const H: u64 = u64::MAX - 1;
        crate::callback::set(Family::Serial, H, keep);
        let shared = Arc::new(Shared::new().unwrap());
        let notifier = Notifier { handle: H, shared: shared.clone() };
        let sent = Arc::new(AtomicU64::new(0));
        let its = sent.clone();
        let device = std::thread::spawn(move || {
            for _ in 0..3 * MAX_UNREAD / 4096 {
                notifier.data(&[b'x'; 4096]);
                its.fetch_add(4096, Ordering::SeqCst);
            }
        });
        let settled = || {
            let start = Instant::now();
            while unread_of(H) < MAX_UNREAD {
                assert!(start.elapsed() < SOON);
                std::thread::sleep(Duration::from_millis(5));
            }
            std::thread::sleep(Duration::from_millis(100));
            assert_eq!(unread_of(H), MAX_UNREAD);
        };
        settled();
        // Read: as much again comes, and no more.
        for (ptr, len) in std::mem::take(&mut *held(&KEPT)) {
            // SAFETY: the callback's own pairs, freed once.
            unsafe { free_bytes(ptr as *mut u8, len) };
        }
        settled();
        assert!(!device.is_finished());
        // A close does not wait for Dart.
        shared.close();
        device.join().unwrap();
        crate::callback::clear(Family::Serial, H);
        for (ptr, len) in std::mem::take(&mut *held(&KEPT)) {
            // SAFETY: as above.
            unsafe { free_bytes(ptr as *mut u8, len) };
        }
        assert_eq!(unread_of(H), 0);
        assert!(sent.load(Ordering::SeqCst) > 0);
    }

    #[test]
    fn what_is_not_a_port_is_not_opened() {
        let file = std::env::temp_dir().join(format!("zest-serial-not-a-port-{}", std::process::id()));
        std::fs::write(&file, "x").unwrap();
        let h = start(&serde_json::to_string(&config(file.to_str().unwrap())).unwrap(), hear);
        let events = wait_for(h, event::CLOSED);
        assert!(events[0].1.contains(r#""kind":"not_found""#), "{events:?}");
        std::fs::remove_file(&file).unwrap();
    }

    #[test]
    fn a_port_that_does_not_open_says_why_and_is_forgotten() {
        let missing = if cfg!(windows) { "COM255" } else { "/dev/ttyUSB255" };
        let h = start(&serde_json::to_string(&config(missing)).unwrap(), hear);
        let events = wait_for(h, event::CLOSED);
        assert_eq!(events.len(), 1, "{events:?}");
        assert!(events[0].1.contains(r#""kind":"not_found""#), "{events:?}");
        assert!(!write(h, b"x"));
        close(h);

        let h = start("{}", hear);
        assert!(wait_for(h, event::CLOSED)[0].1.contains("bad_config"));
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn a_port_opens_talks_and_closes_and_can_be_opened_again_at_once() {
        let pty = super::linux::Pty::new();
        let json = serde_json::to_string(&config(&pty.name)).unwrap();
        for _ in 0..3 {
            let h = start(&json, hear);
            assert_eq!(wait_for(h, event::OPENED), [(event::OPENED, String::new())]);
            pty.send(b"login: ");
            wait_for(h, event::DATA);
            assert!(write(h, b"root\r"));
            assert_eq!(pty.take(5), b"root\r");
            close(h);
            let events = wait_for(h, event::CLOSED);
            assert!(events.last().unwrap().1.contains(r#""kind":"local""#), "{events:?}");
        }
    }
}

#[cfg(target_os = "linux")]
mod linux {
    use super::*;
    use std::ffi::{CStr, c_char, c_int};
    use std::fs::File;
    use std::io::{Read, Write};
    use std::os::fd::{AsRawFd, FromRawFd};
    use std::os::unix::fs::PermissionsExt;

    unsafe extern "C" {
        fn posix_openpt(flags: c_int) -> c_int;
        fn grantpt(fd: c_int) -> c_int;
        fn unlockpt(fd: c_int) -> c_int;
        fn ptsname_r(fd: c_int, buf: *mut c_char, len: usize) -> c_int;
        fn geteuid() -> u32;
        fn fcntl(fd: c_int, cmd: c_int, ...) -> c_int;
    }

    /// The device's end of a pseudo-terminal; the port opens [name].
    pub struct Pty {
        master: File,
        pub name: String,
    }

    impl Pty {
        pub fn new() -> Self {
            // SAFETY: the C library's own way to make a pseudo-terminal.
            unsafe {
                let fd = posix_openpt(0o2 | 0o400 | 0o2000000);
                assert!(fd >= 0 && grantpt(fd) == 0 && unlockpt(fd) == 0);
                let mut buf = [0 as c_char; 64];
                assert_eq!(ptsname_r(fd, buf.as_mut_ptr(), buf.len()), 0);
                let name: String = CStr::from_ptr(buf.as_ptr()).to_str().unwrap().into();
                held(&STAND_INS).insert(name.clone());
                Self { master: File::from_raw_fd(fd), name }
            }
        }

        pub fn send(&self, bytes: &[u8]) {
            (&self.master).write_all(bytes).unwrap();
        }

        pub fn take(&self, len: usize) -> Vec<u8> {
            let mut out = vec![0; len];
            (&self.master).read_exact(&mut out).unwrap();
            out
        }
    }

    fn open(pty: &Pty) -> platform::NativeSerialPort {
        platform::NativeSerialPort::open(&config(&pty.name)).unwrap()
    }

    #[test]
    fn a_port_reads_and_writes_and_closes() {
        let pty = Pty::new();
        let (shared, rx) = run(open(&pty));
        pty.send(b"Switch>");
        assert_eq!(read_text(&rx, 7), "Switch>");
        // Bytes a terminal would change on the way are the device's to see as they are.
        shared.push(b"\r\n\x03\x11\x13\x00\xff");
        assert_eq!(pty.take(7), b"\r\n\x03\x11\x13\x00\xff");
        shared.close();
        assert_eq!(next(&rx), Said::Ended(Ok(())));
    }

    #[test]
    fn a_paste_arrives_whole_at_a_device_that_reads_slowly_and_the_port_lives_on() {
        let pty = Pty::new();
        let (shared, rx) = run(open(&pty));
        let paste: Vec<u8> = (0..20_000u32).map(|i| b'a' + (i % 26) as u8).collect();
        shared.push(&paste);
        let mut got = vec![];
        let start = Instant::now();
        // 5 seconds in all, with a pause longer than a stall is waited for.
        std::thread::sleep(STALLED_AFTER + Duration::from_millis(700));
        while got.len() < paste.len() {
            got.extend(pty.take(200));
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(start.elapsed() > Duration::from_secs(4));
        assert!(got == paste);
        assert_eq!(next(&rx), Said::Stalled(true));
        assert_eq!(next(&rx), Said::Stalled(false));
        pty.send(b"ok");
        assert_eq!(read_text(&rx, 2), "ok");
        shared.push(b"still here");
        assert_eq!(pty.take(10), b"still here");
        shared.close();
        assert_eq!(next(&rx), Said::Ended(Ok(())));
    }

    #[test]
    fn a_close_does_not_wait_for_a_device_that_takes_nothing() {
        let pty = Pty::new();
        let (shared, rx) = run(open(&pty));
        shared.push(&vec![b'x'; 100_000]);
        std::thread::sleep(Duration::from_millis(100));
        let start = Instant::now();
        shared.close();
        assert_eq!(next(&rx), Said::Ended(Ok(())));
        assert!(start.elapsed() < Duration::from_secs(1), "{:?}", start.elapsed());
        drop(pty);
    }

    #[test]
    fn a_device_that_goes_away_ends_the_port_with_what_it_sent_last() {
        let pty = Pty::new();
        let (_shared, rx) = run(open(&pty));
        pty.send(b"bye");
        assert_eq!(read_text(&rx, 3), "bye");
        drop(pty);
        unplugged(next(&rx));
    }

    #[test]
    fn a_port_in_use_is_busy_and_free_again_once_closed() {
        let pty = Pty::new();
        let first = open(&pty);
        let again = platform::NativeSerialPort::open(&config(&pty.name));
        assert_eq!(again.err().unwrap().kind, "busy");
        drop(first);
        drop(open(&pty));
    }

    #[test]
    fn a_port_this_user_may_not_open_says_so() {
        // SAFETY: no arguments.
        if unsafe { geteuid() } == 0 {
            eprintln!("skipped: root may open every port");
            return;
        }
        let pty = Pty::new();
        std::fs::set_permissions(&pty.name, std::fs::Permissions::from_mode(0o000)).unwrap();
        let denied = platform::NativeSerialPort::open(&config(&pty.name));
        assert_eq!(denied.err().unwrap().kind, "permission_denied");
    }

    #[test]
    fn another_programs_terminal_is_not_opened() {
        let pty = Pty::new();
        held(&STAND_INS).remove(&pty.name);
        assert_eq!(platform::NativeSerialPort::open(&config(&pty.name)).err().unwrap().kind, "not_found");
    }

    #[test]
    fn a_file_that_is_no_port_is_not_found() {
        assert_eq!(platform::NativeSerialPort::open(&config("/dev/null")).err().unwrap().kind, "not_found");
    }

    #[test]
    fn every_speed_offered_can_be_set_and_parity_that_cannot_is_refused() {
        let pty = Pty::new();
        for baud in [300, 1200, 9600, 14_400, 115_200, 250_000, 500_000, 921_600, 1_000_000, 1_500_000, 2_000_000, 3_000_000, 4_000_000] {
            let port = platform::NativeSerialPort::open(&SerialOpenConfig { baud_rate: baud, ..config(&pty.name) });
            assert!(port.is_ok(), "{baud}: {:?}", port.err());
        }
        let seven_even = SerialOpenConfig { data_bits: 7, parity: 2, stop_bits: 2, flow_control: 2, ..config(&pty.name) };
        assert!(platform::NativeSerialPort::open(&seven_even).is_ok());
    }

    #[test]
    fn a_program_started_meanwhile_does_not_keep_the_port() {
        let pty = Pty::new();
        let port = open(&pty);
        let mine = std::fs::read_dir("/proc/self/fd")
            .unwrap()
            .flatten()
            .find(|e| std::fs::read_link(e.path()).is_ok_and(|p| p.to_str() == Some(&pty.name)))
            .expect("the port's descriptor");
        let fd: c_int = mine.file_name().to_str().unwrap().parse().unwrap();
        // SAFETY: F_GETFD on an open descriptor.
        assert_eq!(unsafe { fcntl(fd, 1) } & 1, 1, "FD_CLOEXEC");
        assert_ne!(fd, pty.master.as_raw_fd());
        drop(port);
    }
}

#[cfg(windows)]
mod windows {
    use super::*;
    use std::ffi::c_void;
    use std::fs::File;
    use std::io::{Read, Write};
    use std::os::windows::fs::OpenOptionsExt;
    use std::os::windows::io::{FromRawHandle, IntoRawHandle};

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn CreateNamedPipeW(name: *const u16, mode: u32, pipe: u32, max: u32, out: u32, inn: u32, ms: u32, sec: *mut c_void) -> *mut c_void;
    }

    /// A pipe in the place of a port: the thread's loop, its overlapped reads and writes and how it
    /// ends are the port's; the settings are not (a pipe has none).
    fn port() -> (platform::NativeSerialPort, File) {
        static N: AtomicU64 = AtomicU64::new(0);
        let name = format!(r"\\.\pipe\zest-serial-test-{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed));
        let wide: Vec<u16> = name.encode_utf16().chain([0]).collect();
        // SAFETY: a valid name; duplex, bytes, one instance, small buffers.
        let device = unsafe { CreateNamedPipeW(wide.as_ptr(), 3, 0, 1, 512, 512, 0, std::ptr::null_mut()) };
        assert_ne!(device as isize, -1);
        let end = std::fs::OpenOptions::new().read(true).write(true).custom_flags(0x4000_0000).open(&name).unwrap();
        // SAFETY: the pipe's handle, owned from here on.
        let device = unsafe { File::from_raw_handle(device) };
        (platform::NativeSerialPort::over(end.into_raw_handle(), 1152), device)
    }

    fn take(device: &File, len: usize) -> Vec<u8> {
        let mut out = vec![0; len];
        let mut device = device;
        device.read_exact(&mut out).unwrap();
        out
    }

    #[test]
    fn a_port_reads_and_writes_and_closes() {
        let (port, device) = port();
        let (shared, rx) = run(port);
        (&device).write_all(b"Switch>").unwrap();
        assert_eq!(read_text(&rx, 7), "Switch>");
        shared.push(b"en\r");
        assert_eq!(take(&device, 3), b"en\r");
        shared.close();
        assert_eq!(next(&rx), Said::Ended(Ok(())));
    }

    #[test]
    fn a_paste_arrives_whole_at_a_device_that_reads_slowly_and_reading_goes_on_meanwhile() {
        let (port, device) = port();
        let (shared, rx) = run(port);
        let paste: Vec<u8> = (0..20_000u32).map(|i| b'a' + (i % 26) as u8).collect();
        shared.push(&paste);
        assert_eq!(next(&rx), Said::Stalled(true));
        (&device).write_all(b"busy").unwrap();
        assert_eq!(read_text(&rx, 4), "busy");
        assert!(take(&device, paste.len()) == paste);
        assert_eq!(next(&rx), Said::Stalled(false));
        shared.push(b"still here");
        assert_eq!(take(&device, 10), b"still here");
        shared.close();
        assert_eq!(next(&rx), Said::Ended(Ok(())));
    }

    #[test]
    fn a_close_does_not_wait_for_a_device_that_takes_nothing() {
        let (port, device) = port();
        let (shared, rx) = run(port);
        shared.push(&vec![b'x'; 100_000]);
        std::thread::sleep(Duration::from_millis(100));
        let start = Instant::now();
        shared.close();
        assert_eq!(next(&rx), Said::Ended(Ok(())));
        assert!(start.elapsed() < Duration::from_secs(1), "{:?}", start.elapsed());
        drop(device);
    }

    #[test]
    fn a_device_that_goes_away_ends_the_port() {
        let (port, device) = port();
        let (_shared, rx) = run(port);
        drop(device);
        unplugged(next(&rx));
    }

    #[test]
    fn the_lines_and_the_flow_control_are_what_was_asked_for() {
        let flags = platform::build_dcb_flags;
        // Binary, DTR on and RTS on, whatever else is asked for.
        assert_eq!(flags(0, 0), 1 | 1 << 4 | 1 << 12);
        assert_eq!(flags(2, 0), 1 | 1 << 1 | 1 << 4 | 1 << 12);
        // RTS/CTS: the driver drives RTS, and waits for CTS.
        assert_eq!(flags(0, 1), 1 | 1 << 2 | 1 << 4 | 2 << 12);
        // XON/XOFF, both ways.
        assert_eq!(flags(0, 2), 1 | 1 << 4 | 1 << 8 | 1 << 9 | 1 << 12);
    }

    #[test]
    fn why_a_port_did_not_open_is_told_apart() {
        let kind = |code| platform::map_win32_error("COM9", code).kind;
        assert_eq!(kind(2), "not_found");
        assert_eq!(kind(5), "busy");
        assert_eq!(kind(32), "busy");
        assert_eq!(kind(87), "bad_settings");
        assert_eq!(kind(121), "io_error");
    }
}
