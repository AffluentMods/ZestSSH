//! The Host's RDP server as a Windows service of its own (`zestssh-host-rdp winservice <what service
//! takes>`, registered with the service control manager by whoever installs the Host; it runs as
//! LocalSystem, which is what may start the helper in the person's session).
//!
//! The service itself does one thing: it keeps `zestssh-host-rdp service ...` running, as a process of its
//! own, starting it again a few seconds after it ends (it ends with its helper: the person signed out,
//! the helper was ended, the screen changed size; and where nobody is at the console). On Stop, or when
//! Windows shuts down, it ends that process (whose helper ends with it) and says it has stopped. Nothing of
//! a process that ended is carried on: its key, certificate, secret and helper are new each time.
//!
//! What the process says on its error stream goes into a log beside the connect file (the file's name and
//! `.log`), made anew at each start of the service with the connect file's own rights (administrators and
//! SYSTEM alone): a service has no error stream anyone sees. The log is started anew when it has grown
//! past a megabyte ([LOG_MOST]): every connection that ends is a line in it, and every local account can
//! connect.

use std::fs::{File, OpenOptions};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};
use std::sync::OnceLock;
use std::time::Duration;

use anyhow::{Context, Result};
use windows::core::{w, PWSTR};
use windows::Win32::System::Services::{
    RegisterServiceCtrlHandlerExW, SetServiceStatus, StartServiceCtrlDispatcherW, SERVICE_ACCEPT_SHUTDOWN,
    SERVICE_ACCEPT_STOP, SERVICE_CONTROL_INTERROGATE, SERVICE_CONTROL_SHUTDOWN, SERVICE_CONTROL_STOP, SERVICE_RUNNING,
    SERVICE_START_PENDING, SERVICE_STATUS, SERVICE_STATUS_CURRENT_STATE, SERVICE_STATUS_HANDLE, SERVICE_STOPPED,
    SERVICE_STOP_PENDING, SERVICE_TABLE_ENTRYW, SERVICE_WIN32_OWN_PROCESS,
};

/// How long after the process ended it is started again (as the supervise mode).
const START_AGAIN_AFTER: Duration = Duration::from_secs(3);

/// How often the service looks whether it was told to stop, or its process has ended.
const LOOK: Duration = Duration::from_millis(200);

/// What `service` is started with (the arguments after `winservice`).
static ARGUMENTS: OnceLock<Vec<String>> = OnceLock::new();

/// Stop, or a shutdown, was asked for.
static STOP: AtomicBool = AtomicBool::new(false);

/// The handle the service's state is said through (0 before it is registered).
static STATUS: AtomicIsize = AtomicIsize::new(0);

/// Where the log of a service whose connect file is [connect_file] goes.
pub fn log_path(connect_file: &str) -> PathBuf {
    PathBuf::from(format!("{connect_file}.log"))
}

/// The arguments' connect file: the second of them (`<port> <file> ...`), where there is one.
pub fn connect_file_of(arguments: &[String]) -> Option<&str> {
    arguments.get(1).map(String::as_str)
}

fn say(state: SERVICE_STATUS_CURRENT_STATE) {
    let handle = SERVICE_STATUS_HANDLE(STATUS.load(Ordering::SeqCst) as *mut core::ffi::c_void);
    if handle.is_invalid() {
        return;
    }
    let status = SERVICE_STATUS {
        dwServiceType: SERVICE_WIN32_OWN_PROCESS,
        dwCurrentState: state,
        // Stop and shutdown are taken once it runs, and nothing else ever.
        dwControlsAccepted: if state == SERVICE_RUNNING { SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN } else { 0 },
        dwWin32ExitCode: 0,
        dwServiceSpecificExitCode: 0,
        dwCheckPoint: 0,
        dwWaitHint: if state == SERVICE_RUNNING || state == SERVICE_STOPPED { 0 } else { 10_000 },
    };
    // SAFETY: the handle is the one the control manager gave; the status lives through the call.
    unsafe {
        let _ = SetServiceStatus(handle, &status);
    }
}

/// What the control manager asks of the service.
unsafe extern "system" fn control(what: u32, _: u32, _: *mut core::ffi::c_void, _: *mut core::ffi::c_void) -> u32 {
    /// ERROR_CALL_NOT_IMPLEMENTED.
    const NOT_IMPLEMENTED: u32 = 120;
    match what {
        SERVICE_CONTROL_STOP | SERVICE_CONTROL_SHUTDOWN => {
            STOP.store(true, Ordering::SeqCst);
            say(SERVICE_STOP_PENDING);
            0
        }
        SERVICE_CONTROL_INTERROGATE => 0,
        _ => NOT_IMPLEMENTED,
    }
}

/// Waits [time], looking for Stop meanwhile; true where it was asked for.
fn stop_within(time: Duration) -> bool {
    let until = std::time::Instant::now() + time;
    while std::time::Instant::now() < until {
        if STOP.load(Ordering::SeqCst) {
            return true;
        }
        std::thread::sleep(LOOK);
    }
    STOP.load(Ordering::SeqCst)
}

/// The most the log may hold (bytes). Every connection that ends is a line in it, and every local account
/// can connect to the service's port: without a bound, a program that connects again and again would
/// fill the disk the log is on.
pub const LOG_MOST: u64 = 1 << 20;

/// Starts the log at [path] anew where it has grown past [most], and says so in it; what the process
/// writes next (its end of the log is opened to add to) follows that line. Whether it was started anew.
/// The file keeps its rights: it is emptied, not made again.
pub fn keep_small(path: &std::path::Path, most: u64) -> std::io::Result<bool> {
    use std::io::Write as _;
    if std::fs::metadata(path)?.len() <= most {
        return Ok(false);
    }
    let mut log = OpenOptions::new().write(true).open(path)?;
    log.set_len(0)?;
    writeln!(log, "zestssh-host-rdp: the log was started anew (it had grown past {most} bytes)")?;
    Ok(true)
}

/// The log, made anew with the connect file's rights, then opened to add to.
fn open_log(arguments: &[String]) -> Option<File> {
    let path = log_path(connect_file_of(arguments)?);
    crate::windows_secret_file::write_admin_only(&path, b"").ok()?;
    OpenOptions::new().append(true).open(&path).ok()
}

/// `service` with the arguments, with its error stream in the log.
fn start(arguments: &[String], log: Option<&File>) -> std::io::Result<Child> {
    let mut command = Command::new(std::env::current_exe()?);
    command.arg("service").args(arguments).stdin(Stdio::null()).stdout(Stdio::null());
    match log.and_then(|file| file.try_clone().ok()) {
        Some(file) => command.stderr(Stdio::from(file)),
        None => command.stderr(Stdio::null()),
    };
    command.spawn()
}

/// The service's own thread, called by the control manager.
unsafe extern "system" fn service_main(_: u32, _: *mut PWSTR) {
    // SAFETY: the name is a constant; the handler lives as long as the program.
    let handle = match unsafe { RegisterServiceCtrlHandlerExW(w!("ZestSSHHostRdp"), Some(control), None) } {
        Ok(handle) => handle,
        Err(_) => return,
    };
    STATUS.store(handle.0 as isize, Ordering::SeqCst);
    say(SERVICE_START_PENDING);
    let arguments = ARGUMENTS.get().cloned().unwrap_or_default();
    let log = open_log(&arguments);
    say(SERVICE_RUNNING);
    let mut waiting = false;
    while !STOP.load(Ordering::SeqCst) {
        // Not started for nobody: the process would only start, find nobody at the console and end.
        let someone = crate::windows_pipes::someone_is_at_the_console();
        if let (Some(words), Some(mut file)) =
            (crate::windows_pipes::waiting_words(waiting, someone), log.as_ref().and_then(|file| file.try_clone().ok()))
        {
            use std::io::Write as _;
            let _ = writeln!(file, "zestssh-host-rdp: {words}");
        }
        waiting = !someone;
        if !someone {
            if stop_within(START_AGAIN_AFTER) {
                break;
            }
            continue;
        }
        match start(&arguments, log.as_ref()) {
            Ok(mut child) => loop {
                if STOP.load(Ordering::SeqCst) {
                    // (Its helper ends with it: the pipes between them close.)
                    let _ = child.kill();
                    let _ = child.wait();
                    break;
                }
                match child.try_wait() {
                    Ok(None) => {
                        if let Some(file) = connect_file_of(&arguments) {
                            let _ = keep_small(&log_path(file), LOG_MOST);
                        }
                        std::thread::sleep(LOOK);
                    }
                    _ => break,
                }
            },
            // (It could not be started at all: tried again as after an end.)
            Err(_) => {}
        }
        if stop_within(START_AGAIN_AFTER) {
            break;
        }
    }
    say(SERVICE_STOPPED);
}

/// Runs as the service: gives the control manager this program's service thread and returns when the
/// service has stopped. An error where the program was not started by the control manager.
pub fn run(arguments: Vec<String>) -> Result<()> {
    let _ = ARGUMENTS.set(arguments);
    let mut name: Vec<u16> = "ZestSSHHostRdp".encode_utf16().chain([0]).collect();
    let table = [
        SERVICE_TABLE_ENTRYW { lpServiceName: PWSTR(name.as_mut_ptr()), lpServiceProc: Some(service_main) },
        SERVICE_TABLE_ENTRYW { lpServiceName: PWSTR::null(), lpServiceProc: None },
    ];
    // SAFETY: the table ends with an empty entry and lives through the call, which returns when the
    // service has stopped.
    unsafe { StartServiceCtrlDispatcherW(table.as_ptr()) }
        .context("not started by the service control manager (winservice is what a Windows service runs; use supervise by hand)")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_log_is_beside_the_connect_file_which_is_the_second_argument() {
        let arguments: Vec<String> = ["3391", "C:\\ProgramData\\ZestSSH Host\\rdp-connect.json", "attended"].map(String::from).to_vec();
        assert_eq!(connect_file_of(&arguments), Some("C:\\ProgramData\\ZestSSH Host\\rdp-connect.json"));
        assert_eq!(log_path(connect_file_of(&arguments).unwrap()), PathBuf::from("C:\\ProgramData\\ZestSSH Host\\rdp-connect.json.log"));
        assert_eq!(connect_file_of(&["3391".to_owned()]), None);
        assert_eq!(connect_file_of(&[]), None);
    }

    // Every connection that ends is a line in the log, and every local account can connect to the port: a
    // program that connects again and again would fill the disk through a log nobody bounds.
    #[test]
    fn a_log_that_has_grown_past_its_most_is_started_anew_and_still_written_to() {
        use std::io::Write as _;
        let path = std::env::temp_dir().join(format!("zestssh-host-rdp-test-{}-service.log", std::process::id()));
        let _ = std::fs::remove_file(&path);
        std::fs::write(&path, b"").unwrap();
        // The process's own end of the log: opened to add to, as the service gives it.
        let mut process = OpenOptions::new().append(true).open(&path).unwrap();
        process.write_all(&[b'a'; 900]).unwrap();
        assert!(!keep_small(&path, 1000).unwrap(), "started anew before its most");
        assert_eq!(std::fs::metadata(&path).unwrap().len(), 900);
        process.write_all(&[b'b'; 200]).unwrap();
        assert!(keep_small(&path, 1000).unwrap(), "left to grow past its most");
        let after = std::fs::read_to_string(&path).unwrap();
        assert!(after.len() < 200 && after.contains("started anew"), "{after}");
        assert!(!after.contains("aaaa") && !after.contains("bbbb"), "the old lines were kept: {} bytes", after.len());
        // What the process says next is added after that line, not far out where the old end was.
        process.write_all(b"the next line\n").unwrap();
        let after = std::fs::read(&path).unwrap();
        assert!(after.ends_with(b"the next line\n") && after.len() < 300 && !after.contains(&0), "{} bytes", after.len());
        assert!(!keep_small(&path, 1000).unwrap());
        let _ = std::fs::remove_file(&path);
        // No log at all: nothing to do, and no error that would stop the service.
        assert!(!keep_small(&path, 1000).unwrap_or(false));
    }

    #[test]
    fn run_by_hand_it_says_it_is_not_a_service_and_does_nothing() {
        // (Not started by the control manager: the dispatcher refuses at once.)
        let err = run(vec!["3391".to_owned()]).unwrap_err();
        assert!(format!("{err:#}").contains("not started by the service control manager"), "{err:#}");
    }
}
