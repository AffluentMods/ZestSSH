//! Windows: version B's split over named pipes, link.rs's two streams (docs/host/zestssh-host-design.md,
//! least privilege). The service runs as SYSTEM in session 0, where no desktop can be seen; it starts one
//! helper in the session of the person at the console, as that person, and makes a pipe each way for it:
//! - only SYSTEM and the person's account may open them (a protected DACL, nothing inherited);
//! - the service makes the first and only instance of each name: a name another process made first is
//!   refused, never shared (FILE_FLAG_FIRST_PIPE_INSTANCE), and a client on another computer is refused;
//! - a connection is taken only from the process the service started, in the session it started it in.
//!
//! The helper opens them by name and lets the service identify it, not act as it (SECURITY_IDENTIFICATION).
//!
//! The pipes are tested on any Windows (tests below: nothing is captured or typed). Starting the helper in
//! the console session needs SYSTEM's right to take a user's token: it is first run on a test VM.

use std::fs::{File, OpenOptions};
use std::io;
use std::os::windows::fs::OpenOptionsExt;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::path::Path;

use anyhow::{bail, Context, Result};
use windows::core::{HSTRING, PWSTR};
use windows::Win32::Foundation::{CloseHandle, LocalFree, ERROR_PIPE_CONNECTED, HANDLE, HLOCAL};
use windows::Win32::Security::Authorization::{
    ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW, ConvertStringSidToSidW,
    SDDL_REVISION_1,
};
use windows::Win32::Security::{
    DuplicateTokenEx, GetTokenInformation, SecurityImpersonation, SetTokenInformation, TokenIntegrityLevel,
    TokenPrimary, TokenUIAccess, TokenUser, PSECURITY_DESCRIPTOR, PSID, SECURITY_ATTRIBUTES, SID_AND_ATTRIBUTES,
    TOKEN_ACCESS_MASK, TOKEN_ADJUST_DEFAULT, TOKEN_ADJUST_SESSIONID, TOKEN_ASSIGN_PRIMARY, TOKEN_DUPLICATE,
    TOKEN_MANDATORY_LABEL, TOKEN_QUERY, TOKEN_USER,
};
use windows::Win32::Storage::FileSystem::{FILE_FLAG_FIRST_PIPE_INSTANCE, PIPE_ACCESS_INBOUND, PIPE_ACCESS_OUTBOUND};
use windows::Win32::System::Environment::{CreateEnvironmentBlock, DestroyEnvironmentBlock};
use windows::Win32::System::Pipes::{
    ConnectNamedPipe, CreateNamedPipeW, DisconnectNamedPipe, GetNamedPipeClientProcessId,
    GetNamedPipeClientSessionId, PIPE_READMODE_BYTE, PIPE_REJECT_REMOTE_CLIENTS, PIPE_TYPE_BYTE, PIPE_WAIT,
};
use windows::Win32::System::RemoteDesktop::{WTSGetActiveConsoleSessionId, WTSQueryUserToken};
use windows::Win32::System::Threading::{
    CreateProcessAsUserW, GetCurrentProcess, GetExitCodeProcess, OpenProcessToken, WaitForSingleObject,
    CREATE_NO_WINDOW, CREATE_UNICODE_ENVIRONMENT, INFINITE, PROCESS_INFORMATION, STARTUPINFOW,
};

/// Libraries loaded while the program runs (by Windows' own libraries, asked for by name) are looked for
/// beside the program and in System32, never in the current folder or along PATH. The program's own
/// imports are held to System32 alone by the linker (build.rs). Called first thing, in every mode.
pub fn safe_library_folders() -> Result<()> {
    use windows::Win32::System::LibraryLoader::{SetDefaultDllDirectories, LOAD_LIBRARY_SEARCH_DEFAULT_DIRS};
    // SAFETY: a flag for this process, no pointers.
    unsafe { SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_DEFAULT_DIRS).context("SetDefaultDllDirectories") }
}

/// What of the service's own environment the helper is given: where Windows is.
const FROM_THE_SERVICE: [&str; 5] = ["SystemRoot", "windir", "SystemDrive", "ProgramData", "COMPUTERNAME"];

/// What of the person's: who they are and where their folders are (the helper's log is in their TEMP).
const FROM_THE_PERSON: [&str; 9] =
    ["USERPROFILE", "LOCALAPPDATA", "APPDATA", "TEMP", "TMP", "USERNAME", "USERDOMAIN", "HOMEDRIVE", "HOMEPATH"];

/// The environment the helper is started with, of the service's making. The helper has UI access, so
/// nothing the person can set may steer it: it gets where Windows is from the service's own environment
/// ([FROM_THE_SERVICE]), who the person is and where their folders are from theirs ([FROM_THE_PERSON]),
/// PATH as System32 alone, and nothing else. A variable of the person's by any other name (their PATH, a
/// SystemRoot of their own, a compatibility layer, a profiler) is not passed on. Sorted by name, as
/// Windows wants a block.
pub fn helper_environment(service: &[(String, String)], person: &[(String, String)]) -> Vec<(String, String)> {
    fn find(vars: &[(String, String)], name: &str) -> Option<String> {
        vars.iter().find(|(k, v)| k.eq_ignore_ascii_case(name) && !v.contains(NUL)).map(|(_, v)| v.clone())
    }
    const NUL: char = 0 as char;
    let mut out = Vec::new();
    for name in FROM_THE_SERVICE {
        out.extend(find(service, name).map(|v| (name.to_owned(), v)));
    }
    for name in FROM_THE_PERSON {
        out.extend(find(person, name).map(|v| (name.to_owned(), v)));
    }
    out.extend(find(service, "SystemRoot").map(|root| ("PATH".to_owned(), format!("{root}\\System32"))));
    out.sort_by_key(|(name, _)| name.to_ascii_uppercase());
    out
}

/// [vars] as Windows takes an environment: each `name=value` ended by a zero, and one more zero at the end.
pub fn environment_block(vars: &[(String, String)]) -> Vec<u16> {
    let mut block: Vec<u16> = Vec::new();
    for (name, value) in vars {
        block.extend(format!("{name}={value}").encode_utf16());
        block.push(0);
    }
    if vars.is_empty() {
        block.push(0);
    }
    block.push(0);
    block
}

/// The variables of an environment block Windows made ([block]: each ended by a zero, the last by two).
///
/// # Safety
/// [block] is a block as CreateEnvironmentBlock returns it, not yet destroyed.
unsafe fn read_environment_block(block: *const u16) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let mut at = block;
    // SAFETY: the block ends with two zeros; reading stops at the first empty entry.
    unsafe {
        loop {
            let mut len = 0;
            while *at.add(len) != 0 {
                len += 1;
            }
            if len == 0 {
                break;
            }
            let entry = String::from_utf16_lossy(std::slice::from_raw_parts(at, len));
            at = at.add(len + 1);
            // (A name may begin with an equals sign, as the per-drive folders' do: split at the next.)
            if let Some((eq, _)) = entry.char_indices().skip(1).find(|(_, c)| *c == '=') {
                out.push((entry[..eq].to_owned(), entry[eq + 1..].to_owned()));
            }
        }
    }
    out
}

/// Whether [clsid] is a class id as a registry key names it without its braces (hex digits and four
/// dashes): the only form passed on a command line.
pub fn is_clsid(clsid: &str) -> bool {
    clsid.len() == 36
        && clsid.char_indices().all(|(i, c)| if [8, 13, 18, 23].contains(&i) { c == '-' } else { c.is_ascii_hexdigit() })
}

/// For a test VM: what COM answers this process when it asks for an in-process object of the class
/// [clsid], as an HRESULT in hex. A class registered for the person alone (under HKEY_CURRENT_USER) and
/// given to the helper would let a program of theirs put a library into the helper, which has UI access:
/// 0x80040154 (class not registered) says such classes are not given to it; anything else says the
/// registration was read (0x80040111, class not available, where the library named was loaded and knows no
/// such class).
pub fn com_probe(clsid: &str) -> Result<String> {
    use windows::core::{IUnknown, GUID};
    use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED};
    if !is_clsid(clsid) {
        bail!("not a class id: {clsid}");
    }
    let guid = GUID::from_u128(u128::from_str_radix(&clsid.replace('-', ""), 16)?);
    // SAFETY: COM is started and ended on this thread around the one call; the object, if one came, is
    // released at once.
    let answer = unsafe {
        let started = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        let made: windows::core::Result<IUnknown> = CoCreateInstance(&guid, None, CLSCTX_INPROC_SERVER);
        let code = match made {
            Ok(object) => {
                drop(object);
                0
            }
            Err(e) => e.code().0,
        };
        if started.is_ok() {
            CoUninitialize();
        }
        code
    };
    Ok(format!("{:#010x}", answer as u32))
}

/// A pipe's buffer each way: a screen's changed parts go through in pieces of this.
const BUFFER: u32 = 1 << 20;

/// A name no other pipe has: the Host's, with [what] it carries and a part nobody can guess ahead.
pub fn pipe_name(what: &str) -> String {
    use std::collections::hash_map::RandomState;
    use std::hash::{BuildHasher, Hasher};
    let mut h = RandomState::new().build_hasher();
    h.write_u32(std::process::id());
    h.write_u128(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0));
    let a = h.finish();
    let b = RandomState::new().build_hasher().finish();
    format!(r"\\.\pipe\zestssh-host-rdp-{what}-{a:016x}{b:016x}")
}

fn os_error(what: &str) -> anyhow::Error {
    anyhow::Error::new(io::Error::last_os_error()).context(what.to_string())
}

/// The account of [token], as a SID string (S-1-5-21-...).
fn token_user_sid(token: HANDLE) -> Result<String> {
    // SAFETY: GetTokenInformation fills a buffer it sized itself (aligned for TOKEN_USER's pointer); the
    // SID string is LocalFree'd once copied.
    unsafe {
        let mut len = 0u32;
        let _ = GetTokenInformation(token, TokenUser, None, 0, &mut len);
        if len == 0 {
            return Err(os_error("GetTokenInformation (its size)"));
        }
        let mut buf = vec![0u64; (len as usize).div_ceil(8)];
        GetTokenInformation(token, TokenUser, Some(buf.as_mut_ptr().cast()), len, &mut len)
            .context("GetTokenInformation (TokenUser)")?;
        let user = &*(buf.as_ptr() as *const TOKEN_USER);
        let mut text = PWSTR::null();
        ConvertSidToStringSidW(user.User.Sid, &mut text).context("ConvertSidToStringSidW")?;
        let sid = text.to_string();
        let _ = LocalFree(Some(HLOCAL(text.0.cast())));
        Ok(sid?)
    }
}

/// This process's account, as a SID string.
pub fn current_user_sid() -> Result<String> {
    // SAFETY: the token handle is closed after use.
    unsafe {
        let mut token = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token).context("OpenProcessToken")?;
        let sid = token_user_sid(token);
        let _ = CloseHandle(token);
        sid
    }
}

/// Whether this process's token has UI access (the helper says so in its log).
pub fn current_ui_access() -> Result<bool> {
    // SAFETY: the token handle is closed after use; the value read is one u32.
    unsafe {
        let mut token = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token).context("OpenProcessToken")?;
        let mut value = 0u32;
        let mut len = 0u32;
        let read = GetTokenInformation(token, TokenUIAccess, Some((&mut value as *mut u32).cast()), 4, &mut len);
        let _ = CloseHandle(token);
        read.context("GetTokenInformation (TokenUIAccess)")?;
        Ok(value != 0)
    }
}

/// Windows' integrity level for a process with UI access started from a medium one: medium plus 16
/// (0x2010). Processes of the same account at medium cannot open it to change it.
const UI_ACCESS_INTEGRITY: &str = "S-1-16-8208";

/// Gives [token] UI access, with Windows' own integrity level for it. A process started with it is still
/// the person's own, not elevated, but Windows takes its input for every window on their desktop, elevated
/// ones too: without it Windows reports each input as taken and drops it while an elevated window is in
/// front (on Windows Server, Server Manager, from the moment an administrator signs in; found on the test
/// VM, 24 November 2026). Only a process that may act as part of the operating system can set it (the
/// service, as SYSTEM): anyone else is refused, which is what keeps UI access from being taken.
pub fn give_ui_access(token: HANDLE) -> Result<()> {
    // SAFETY: the values given are a u32 and a TOKEN_MANDATORY_LABEL whose SID is LocalFree'd after use.
    unsafe {
        let mut level = PSID::default();
        ConvertStringSidToSidW(&HSTRING::from(UI_ACCESS_INTEGRITY), &mut level).context("the integrity level's SID")?;
        let label = TOKEN_MANDATORY_LABEL { Label: SID_AND_ATTRIBUTES { Sid: level, Attributes: 0x20 /* SE_GROUP_INTEGRITY */ } };
        let raised = SetTokenInformation(
            token,
            TokenIntegrityLevel,
            (&label as *const TOKEN_MANDATORY_LABEL).cast(),
            std::mem::size_of::<TOKEN_MANDATORY_LABEL>() as u32,
        );
        let _ = LocalFree(Some(HLOCAL(level.0)));
        raised.context("SetTokenInformation (TokenIntegrityLevel)")?;
        let on = 1u32;
        SetTokenInformation(token, TokenUIAccess, (&on as *const u32).cast(), 4)
            .context("SetTokenInformation (TokenUIAccess; only SYSTEM may)")?;
    }
    Ok(())
}

/// The service's end of one pipe, made and not yet connected.
pub struct ServerPipe {
    handle: OwnedHandle,
}

impl ServerPipe {
    /// Makes the pipe [name], the first and only instance of it, that only SYSTEM and the account
    /// [account_sid] may open; [inbound]: the helper writes and the service reads (else the other way).
    pub fn create(name: &str, inbound: bool, account_sid: &str) -> Result<Self> {
        if !account_sid.starts_with("S-1-") || !account_sid.chars().all(|c| c.is_ascii_digit() || c == '-' || c == 'S') {
            bail!("not an account's SID: {account_sid}");
        }
        // Protected (P): nothing inherited. SYSTEM all; the account read and write, nothing else.
        let sddl = HSTRING::from(format!("D:P(A;;GA;;;SY)(A;;GRGW;;;{account_sid})"));
        // SAFETY: the security descriptor ConvertStringSecurityDescriptorToSecurityDescriptorW allocates is
        // used for the one call, then LocalFree'd; the handle returned is owned at once.
        unsafe {
            let mut sd = PSECURITY_DESCRIPTOR::default();
            ConvertStringSecurityDescriptorToSecurityDescriptorW(&sddl, SDDL_REVISION_1, &mut sd, None)
                .context("the pipe's security descriptor")?;
            let sa = SECURITY_ATTRIBUTES {
                nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
                lpSecurityDescriptor: sd.0,
                bInheritHandle: false.into(),
            };
            let access = if inbound { PIPE_ACCESS_INBOUND } else { PIPE_ACCESS_OUTBOUND };
            let handle = CreateNamedPipeW(
                &HSTRING::from(name),
                access | FILE_FLAG_FIRST_PIPE_INSTANCE,
                PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                1,
                BUFFER,
                BUFFER,
                0,
                Some(&sa),
            );
            let made = io::Error::last_os_error();
            let _ = LocalFree(Some(HLOCAL(sd.0)));
            if handle.is_invalid() {
                return Err(anyhow::Error::new(made).context(format!("the pipe {name} (made by another process first?)")));
            }
            Ok(Self { handle: OwnedHandle::from_raw_handle(handle.0) })
        }
    }

    /// Waits for the helper to open the pipe, and takes it only from the process [process_id] (in the
    /// session [session_id], where given): anything else is disconnected and refused.
    pub fn accept(self, process_id: u32, session_id: Option<u32>) -> Result<File> {
        let h = HANDLE(self.handle.as_raw_handle());
        // SAFETY: the handle is this pipe's, open while self lives.
        unsafe {
            if let Err(e) = ConnectNamedPipe(h, None) {
                // (A client that opened it before the wait is connected already.)
                if e.code() != ERROR_PIPE_CONNECTED.to_hresult() {
                    return Err(anyhow::Error::new(e).context("ConnectNamedPipe"));
                }
            }
            let mut pid = 0u32;
            GetNamedPipeClientProcessId(h, &mut pid).context("GetNamedPipeClientProcessId")?;
            if pid != process_id {
                let _ = DisconnectNamedPipe(h);
                bail!("the pipe was opened by process {pid}, not the helper ({process_id}): refused");
            }
            if let Some(want) = session_id {
                let mut session = 0u32;
                GetNamedPipeClientSessionId(h, &mut session).context("GetNamedPipeClientSessionId")?;
                if session != want {
                    let _ = DisconnectNamedPipe(h);
                    bail!("the pipe was opened from session {session}, not the helper's ({want}): refused");
                }
            }
        }
        Ok(File::from(self.handle))
    }
}

/// Waits until the process [process] has ended: its exit code. The service waits for its helper with
/// this beside the pipes, so that a helper that ends before it opens them (no screen to capture, say)
/// never leaves the service waiting for a connection that cannot come.
pub fn wait_for_exit(process: &OwnedHandle) -> u32 {
    let h = HANDLE(process.as_raw_handle());
    let mut code = u32::MAX;
    // SAFETY: the handle is a process's, open while [process] lives.
    unsafe {
        let _ = WaitForSingleObject(h, INFINITE);
        let _ = GetExitCodeProcess(h, &mut code);
    }
    code
}

/// The helper's end of the pipe [name]: [write] for the screen it sends, else the input it reads. The
/// service may identify the helper's account, never act as it.
pub fn open_client(name: &str, write: bool) -> io::Result<File> {
    /// SECURITY_IDENTIFICATION (std sets SECURITY_SQOS_PRESENT with it).
    const SECURITY_IDENTIFICATION: u32 = 1 << 16;
    OpenOptions::new().read(!write).write(write).security_qos_flags(SECURITY_IDENTIFICATION).open(name)
}

/// The session at the computer's own screen and keyboard now (it changes when someone else takes them,
/// and when the person's session is disconnected from them).
pub fn console_session() -> u32 {
    // SAFETY: no arguments.
    unsafe { WTSGetActiveConsoleSessionId() }
}

/// Whether someone is signed in at the console, as only SYSTEM can tell (Windows gives their token to it
/// alone: run as anyone else this says no). What keeps the service running asks this before it starts
/// the service, which would only start, find nobody and end: on a server nobody is at the console most
/// of the time, and that would be a process every few seconds for nothing.
pub fn someone_is_at_the_console() -> bool {
    // SAFETY: plain WTS calls; the token, where one comes, is closed at once.
    unsafe {
        let session = WTSGetActiveConsoleSessionId();
        if session == u32::MAX {
            return false;
        }
        let mut user = HANDLE::default();
        if WTSQueryUserToken(session, &mut user).is_err() {
            return false;
        }
        let _ = CloseHandle(user);
        true
    }
}

/// What is said, once, as the waiting for someone begins and ends: [was] waiting before, [someone] at
/// the console now. None where nothing changed.
pub fn waiting_words(was: bool, someone: bool) -> Option<&'static str> {
    match (was, someone) {
        (false, false) => Some("nobody is at the console (or this does not run as SYSTEM): waiting for someone"),
        (true, true) => Some("someone is at the console: starting the service"),
        _ => None,
    }
}

/// Whether a helper started in [helpers] still has the console, [now] being the console's session. A
/// pure question, so that the service's watch over it is tested without a console.
pub fn still_at_the_console(helpers: u32, now: u32) -> bool {
    helpers == now
}

/// The person at the console: their session, a primary token of theirs (with UI access, [give_ui_access]),
/// and their account's SID. Only a process with SYSTEM's right to act as part of the operating system (the
/// service) may have it.
pub struct ConsoleUser {
    pub session: u32,
    pub sid: String,
    token: OwnedHandle,
}

impl ConsoleUser {
    pub fn get() -> Result<Self> {
        // SAFETY: plain WTS and token calls; every handle is owned or closed.
        unsafe {
            let session = WTSGetActiveConsoleSessionId();
            if session == u32::MAX {
                bail!("nobody's session is at the console");
            }
            let mut user = HANDLE::default();
            WTSQueryUserToken(session, &mut user).context("WTSQueryUserToken (nobody signed in, or not SYSTEM)")?;
            let user = OwnedHandle::from_raw_handle(user.0);
            let mut primary = HANDLE::default();
            let access: TOKEN_ACCESS_MASK =
                TOKEN_ASSIGN_PRIMARY | TOKEN_DUPLICATE | TOKEN_QUERY | TOKEN_ADJUST_DEFAULT | TOKEN_ADJUST_SESSIONID;
            DuplicateTokenEx(HANDLE(user.as_raw_handle()), access, None, SecurityImpersonation, TokenPrimary, &mut primary)
                .context("DuplicateTokenEx")?;
            let token = OwnedHandle::from_raw_handle(primary.0);
            give_ui_access(HANDLE(token.as_raw_handle()))?;
            let sid = token_user_sid(HANDLE(token.as_raw_handle()))?;
            Ok(Self { session, sid, token })
        }
    }

    /// Starts [exe] with [args] in the person's session and desktop, as them, with their own environment:
    /// its process id, and a handle to it.
    pub fn start(&self, exe: &Path, args: &str) -> Result<(u32, OwnedHandle)> {
        let mut command: Vec<u16> = format!("\"{}\" {args}", exe.display()).encode_utf16().chain([0]).collect();
        let mut desktop: Vec<u16> = "winsta0\\default".encode_utf16().chain([0]).collect();
        let token = HANDLE(self.token.as_raw_handle());
        // SAFETY: the command line and the desktop name are writable, NUL-ended and outlive the call; the
        // environment block is destroyed after it; the handles returned are owned or closed.
        unsafe {
            // The person's environment is read for who they are and where their folders are, and
            // nothing else of it is passed on ([helper_environment]).
            let mut env = std::ptr::null_mut();
            CreateEnvironmentBlock(&mut env, Some(token), false).context("CreateEnvironmentBlock")?;
            let person = read_environment_block(env as *const u16);
            let _ = DestroyEnvironmentBlock(env);
            let service: Vec<(String, String)> = std::env::vars_os()
                .map(|(k, v)| (k.to_string_lossy().into_owned(), v.to_string_lossy().into_owned()))
                .collect();
            let block = environment_block(&helper_environment(&service, &person));
            let startup = STARTUPINFOW {
                cb: std::mem::size_of::<STARTUPINFOW>() as u32,
                lpDesktop: PWSTR(desktop.as_mut_ptr()),
                ..Default::default()
            };
            let mut info = PROCESS_INFORMATION::default();
            let started = CreateProcessAsUserW(
                Some(token),
                None,
                Some(PWSTR(command.as_mut_ptr())),
                None,
                None,
                false,
                CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT,
                Some(block.as_ptr().cast()),
                None,
                &startup,
                &mut info,
            );
            started.context("CreateProcessAsUserW")?;
            let _ = CloseHandle(info.hThread);
            Ok((info.dwProcessId, OwnedHandle::from_raw_handle(info.hProcess.0)))
        }
    }
}

#[cfg(test)]
mod tests {
    use std::io::{Read, Write};

    use super::*;

    fn me() -> String {
        current_user_sid().expect("this process's account")
    }

    fn vars(pairs: &[(&str, &str)]) -> Vec<(String, String)> {
        pairs.iter().map(|(k, v)| ((*k).to_owned(), (*v).to_owned())).collect()
    }

    #[test]
    fn the_helpers_environment_is_the_services_making_and_takes_nothing_else_of_the_persons() {
        let service = vars(&[
            ("SystemRoot", "C:\\Windows"),
            ("windir", "C:\\Windows"),
            ("SystemDrive", "C:"),
            ("ProgramData", "C:\\ProgramData"),
            ("COMPUTERNAME", "HOST-1"),
            ("PATH", "C:\\Windows\\system32;C:\\something"),
            ("ZESTSSH_SERVICE_ONLY", "1"),
        ]);
        let person = vars(&[
            // What a person can set for themselves, to steer a program started with their environment.
            ("SystemRoot", "C:\\Users\\mallory\\fake"),
            ("windir", "C:\\Users\\mallory\\fake"),
            ("Path", "C:\\Users\\mallory\\bin;C:\\Windows\\system32"),
            ("__COMPAT_LAYER", "RunAsInvoker"),
            ("COR_PROFILER", "{0f3a9c51-7b2e-4d6a-9e10-5c8b7a6d4e21}"),
            ("ZS_PLANTED", "1"),
            // And what the helper needs of them, whatever the case of the name.
            ("UserProfile", "C:\\Users\\mallory"),
            ("temp", "C:\\Users\\mallory\\AppData\\Local\\Temp"),
            ("USERNAME", "mallory"),
        ]);
        let made = helper_environment(&service, &person);
        let get = |name: &str| made.iter().find(|(k, _)| k == name).map(|(_, v)| v.as_str());
        assert_eq!(get("SystemRoot"), Some("C:\\Windows"), "where Windows is comes from the service");
        assert_eq!(get("windir"), Some("C:\\Windows"));
        assert_eq!(get("PATH"), Some("C:\\Windows\\System32"), "PATH is System32 alone");
        assert_eq!(get("USERPROFILE"), Some("C:\\Users\\mallory"));
        assert_eq!(get("TEMP"), Some("C:\\Users\\mallory\\AppData\\Local\\Temp"));
        assert_eq!(get("USERNAME"), Some("mallory"));
        // Nothing by any other name, from either side; no name twice; sorted.
        let names: Vec<&str> = made.iter().map(|(k, _)| k.as_str()).collect();
        assert_eq!(names, ["COMPUTERNAME", "PATH", "ProgramData", "SystemDrive", "SystemRoot", "TEMP", "USERNAME", "USERPROFILE", "windir"]);
        // A value with a zero in it would end the block early: left out.
        let odd = vars(&[("TEMP", "C:\\a\0b")]);
        assert!(helper_environment(&service, &odd).iter().all(|(k, _)| k != "TEMP"));
    }

    #[test]
    fn an_environment_block_is_each_variable_ended_by_a_zero_and_one_zero_more() {
        let block = environment_block(&vars(&[("A", "1"), ("BC", "x=y")]));
        let text: Vec<u16> = "A=1\0BC=x=y\0\0".encode_utf16().collect();
        assert_eq!(block, text);
        assert_eq!(environment_block(&[]), [0, 0]);
        // And read back as Windows' own blocks are (a name that begins with an equals sign too).
        let windows: Vec<u16> = "=C:=C:\\Users\0A=1\0BC=x=y\0\0".encode_utf16().collect();
        // SAFETY: a block ended by two zeros.
        let read = unsafe { read_environment_block(windows.as_ptr()) };
        assert_eq!(read, vars(&[("=C:", "C:\\Users"), ("A", "1"), ("BC", "x=y")]));
    }

    #[test]
    fn the_safe_library_folders_can_be_set() {
        safe_library_folders().unwrap();
    }

    #[test]
    fn the_waiting_for_someone_is_said_once_as_it_begins_and_once_as_it_ends() {
        // Nobody, then still nobody (three looks), then someone, then still someone.
        let mut waiting = false;
        let mut said = Vec::new();
        for someone in [false, false, false, true, true] {
            said.extend(waiting_words(waiting, someone));
            waiting = !someone;
        }
        assert_eq!(said.len(), 2, "{said:?}");
        assert!(said[0].contains("nobody is at the console") && said[1].contains("someone is at the console"));
        // (A test does not run as SYSTEM: Windows gives it nobody's token.)
        assert!(!someone_is_at_the_console());
    }

    #[test]
    fn the_helper_has_the_console_only_while_its_session_is_the_consoles() {
        assert!(still_at_the_console(5, 5));
        assert!(!still_at_the_console(5, 6));
        // (Nobody at the console: Windows says session 0xFFFFFFFF, or a new empty one.)
        assert!(!still_at_the_console(5, u32::MAX));
        // And this test's own answer is a session number (or nobody), not an error.
        let _ = console_session();
    }

    #[test]
    fn a_class_id_is_hex_digits_and_four_dashes_and_nothing_else() {
        assert!(is_clsid("0f3a9c51-7b2e-4d6a-9e10-5c8b7a6d4e21"));
        assert!(is_clsid("0F3A9C51-7B2E-4D6A-9E10-5C8B7A6D4E21"));
        for not in [
            "",
            "{0f3a9c51-7b2e-4d6a-9e10-5c8b7a6d4e21}",
            "0f3a9c517b2e4d6a9e105c8b7a6d4e21",
            "0f3a9c51-7b2e-4d6a-9e10-5c8b7a6d4e2",
            "0f3a9c51-7b2e-4d6a-9e10-5c8b7a6d4e211",
            "0f3a9c51-7b2e-4d6a-9e10-5c8b7a6d4e2g",
            "0f3a9c51 7b2e-4d6a-9e10-5c8b7a6d4e21",
            "0f3a9c51-7b2e-4d6a-9e10-5c8b7a6d4\" &",
            "0f3a9c5-17b2e-4d6a-9e10-5c8b7a6d4e21",
        ] {
            assert!(!is_clsid(not), "{not}");
            assert!(com_probe(not).is_err(), "{not}");
        }
    }

    #[test]
    fn com_answers_class_not_registered_for_a_class_nobody_registered() {
        // (A made-up class id: nothing is loaded, nothing of this PC's is touched.)
        assert_eq!(com_probe("5d0c2f1e-93a7-4b68-8f24-1e6a9c3b7d05").unwrap(), "0x80040154");
    }

    #[test]
    fn the_helper_s_process_is_taken_and_what_it_writes_comes_through() {
        let name = pipe_name("test");
        let pipe = ServerPipe::create(&name, true, &me()).unwrap();
        let writer = {
            let name = name.clone();
            std::thread::spawn(move || {
                let mut f = open_client(&name, true).unwrap();
                f.write_all(b"a picture").unwrap();
            })
        };
        let mut from_helper = pipe.accept(std::process::id(), None).unwrap();
        writer.join().unwrap();
        let mut got = String::new();
        from_helper.read_to_string(&mut got).unwrap();
        assert_eq!(got, "a picture");
    }

    #[test]
    fn ui_access_is_not_for_a_process_that_is_not_the_system_to_give() {
        // This process's own token, copied as the service copies the person's: an account, an administrator
        // too, may not mark it for UI access.
        assert!(!current_ui_access().unwrap(), "the tests themselves run without it");
        unsafe {
            let mut mine = HANDLE::default();
            OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY, &mut mine).unwrap();
            let mut copy = HANDLE::default();
            let access = TOKEN_ASSIGN_PRIMARY | TOKEN_DUPLICATE | TOKEN_QUERY | TOKEN_ADJUST_DEFAULT | TOKEN_ADJUST_SESSIONID;
            DuplicateTokenEx(mine, access, None, SecurityImpersonation, TokenPrimary, &mut copy).unwrap();
            let refused = give_ui_access(copy);
            let _ = CloseHandle(copy);
            let _ = CloseHandle(mine);
            assert!(refused.is_err(), "UI access given by a process that is not SYSTEM");
        }
    }

    #[test]
    fn a_process_that_ends_is_waited_for_and_its_exit_code_given() {
        let child = std::process::Command::new("cmd").args(["/c", "exit 7"]).spawn().unwrap();
        assert_eq!(wait_for_exit(&OwnedHandle::from(child)), 7);
    }

    #[test]
    fn a_connection_from_another_process_or_session_is_refused() {
        for (pid, session) in [(std::process::id().wrapping_add(1), None), (std::process::id(), Some(u32::MAX - 1))] {
            let name = pipe_name("test");
            let pipe = ServerPipe::create(&name, false, &me()).unwrap();
            let opener = {
                let name = name.clone();
                std::thread::spawn(move || open_client(&name, false).map(|_| ()))
            };
            let err = pipe.accept(pid, session).unwrap_err().to_string();
            assert!(err.contains("refused"), "{err}");
            let _ = opener.join();
        }
    }

    #[test]
    fn a_name_another_process_made_first_is_refused_not_shared() {
        let name = pipe_name("test");
        // Made first, as anyone could, with room for more instances and the default rights.
        let squatter = unsafe {
            CreateNamedPipeW(
                &HSTRING::from(name.as_str()),
                PIPE_ACCESS_INBOUND,
                PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
                255,
                4096,
                4096,
                0,
                None,
            )
        };
        assert!(!squatter.is_invalid());
        let err = ServerPipe::create(&name, true, &me()).err().expect("refused");
        assert!(err.to_string().contains("made by another process first"), "{err}");
        unsafe {
            let _ = CloseHandle(squatter);
        }
        // Its own name once more: there is one instance, and no second.
        let name = pipe_name("test");
        let _first = ServerPipe::create(&name, true, &me()).unwrap();
        assert!(ServerPipe::create(&name, true, &me()).is_err());
    }

    #[test]
    fn only_system_and_the_account_named_may_open_it() {
        // A pipe for SYSTEM alone: this account (an administrator or not) is not let in.
        let name = pipe_name("test");
        let _pipe = ServerPipe::create(&name, true, "S-1-5-18").unwrap();
        let err = open_client(&name, true).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::PermissionDenied, "{err}");
        // What is not a SID never reaches the descriptor.
        assert!(ServerPipe::create(&pipe_name("test"), true, "S-1-5-18)(A;;GA;;;WD").is_err());
        assert!(ServerPipe::create(&pipe_name("test"), true, "WD").is_err());
    }
}
