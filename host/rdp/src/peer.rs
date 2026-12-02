//! Who may connect to the port at all. Every local account can reach 127.0.0.1, and the server serves one
//! connection at a time, giving each a while to sign in (server.rs): a program of any account that kept
//! opening connections that say nothing would keep every viewer waiting. So, before anything is read from
//! a connection, the program at its other end is looked up (the system's TCP table names the process that
//! owns each end), and the connection is closed at once unless that process runs as SYSTEM or with the
//! Administrators group enabled in its token.
//!
//! ZestSSH arrives through an administrator's SSH session: Windows' sshd opens the tunnel's connection from
//! the process that serves that session, which runs as the administrator who signed in, with their full
//! token (an SSH sign-in is a network sign-in: no UAC split). A standard account's programs, and a
//! standard account's own SSH session, are refused before they can hold the server. An administrator's
//! programs can still (as they can do anything on the computer). Checked on the test VM
//! (tool/host/test_rdp_split_vm.ps1).

use std::net::{SocketAddr, SocketAddrV4};

/// SYSTEM's SID.
pub const SYSTEM: &str = "S-1-5-18";
/// The Administrators group's SID.
pub const ADMINISTRATORS: &str = "S-1-5-32-544";

/// A group in a token is used: enabled, and not there for denying only (what an administrator's programs
/// have without elevation).
const SE_GROUP_ENABLED: u32 = 0x4;
const SE_GROUP_USE_FOR_DENY_ONLY: u32 = 0x10;

/// What decides it, read from a process's token: its account and its groups with their attributes, as SID
/// strings.
#[derive(Debug, Clone)]
pub struct Token {
    pub user: String,
    pub groups: Vec<(String, u32)>,
}

/// Whether a process with [token] may connect: SYSTEM, or the Administrators group enabled.
pub fn may_connect(token: &Token) -> bool {
    token.user == SYSTEM
        || token.groups.iter().any(|(sid, attributes)| {
            sid == ADMINISTRATORS && attributes & SE_GROUP_ENABLED != 0 && attributes & SE_GROUP_USE_FOR_DENY_ONLY == 0
        })
}

/// One row of the system's table of TCP connections: the two ends as the owning process sees them, and
/// that process.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Row {
    pub local: SocketAddrV4,
    pub remote: SocketAddrV4,
    pub pid: u32,
}

impl Row {
    /// A row as Windows gives it (MIB_TCPROW_OWNER_PID): addresses as four bytes in network order read
    /// into a u32, ports in network order in a u32's low two bytes.
    pub fn from_raw(local_addr: u32, local_port: u32, remote_addr: u32, remote_port: u32, pid: u32) -> Self {
        fn end(addr: u32, port: u32) -> SocketAddrV4 {
            let port = u16::from_be_bytes([port.to_ne_bytes()[0], port.to_ne_bytes()[1]]);
            SocketAddrV4::new(addr.to_ne_bytes().into(), port)
        }
        Self { local: end(local_addr, local_port), remote: end(remote_addr, remote_port), pid }
    }
}

/// The process at the other end of the connection the server took from [peer] on [server]: the one whose
/// own end is [peer] and whose other end is [server]. None where there is none, or where rows disagree.
pub fn owner_of(rows: &[Row], peer: SocketAddr, server: SocketAddr) -> Option<u32> {
    let (SocketAddr::V4(peer), SocketAddr::V4(server)) = (peer, server) else {
        return None;
    };
    let mut owners = rows.iter().filter(|r| r.local == peer && r.remote == server).map(|r| r.pid);
    let first = owners.next()?;
    // (Process 0 is nobody's: a connection that ended.)
    if first == 0 || owners.any(|pid| pid != first) {
        return None;
    }
    Some(first)
}

/// What was found about a connection: its process (where it was found) and whether it may stay.
#[derive(Debug, Clone)]
pub struct Verdict {
    pub pid: Option<u32>,
    pub admitted: bool,
    /// Why not, where it may not (for the log: no secret, nothing of the connection's own).
    pub why: String,
}

/// Looks up the process at the other end of the connection from [peer] to [server], and whether it may
/// connect. Anything that cannot be found or read is a refusal.
#[cfg(windows)]
pub fn check(peer: SocketAddr, server: SocketAddr) -> Verdict {
    let rows = match windows::tcp_rows() {
        Ok(rows) => rows,
        Err(e) => return Verdict { pid: None, admitted: false, why: format!("the TCP table could not be read: {e:#}") },
    };
    let Some(pid) = owner_of(&rows, peer, server) else {
        return Verdict { pid: None, admitted: false, why: "no process owns its end (it closed already)".into() };
    };
    match windows::token_of(pid) {
        Ok(token) if may_connect(&token) => Verdict { pid: Some(pid), admitted: true, why: String::new() },
        Ok(token) => Verdict {
            pid: Some(pid),
            admitted: false,
            why: format!("its program runs as {} without Administrators", token.user),
        },
        Err(e) => Verdict { pid: Some(pid), admitted: false, why: format!("its program's token could not be read: {e:#}") },
    }
}

#[cfg(windows)]
mod windows {
    use super::{Row, Token};
    use anyhow::{bail, Context, Result};
    use windows::core::PWSTR;
    use windows::Win32::Foundation::{CloseHandle, LocalFree, ERROR_INSUFFICIENT_BUFFER, HANDLE, HLOCAL, NO_ERROR};
    use windows::Win32::NetworkManagement::IpHelper::{
        GetExtendedTcpTable, MIB_TCPROW_OWNER_PID, MIB_TCPTABLE_OWNER_PID, TCP_TABLE_OWNER_PID_CONNECTIONS,
    };
    use windows::Win32::Security::Authorization::ConvertSidToStringSidW;
    use windows::Win32::Security::{
        GetTokenInformation, TokenGroups, TokenUser, PSID, TOKEN_GROUPS, TOKEN_INFORMATION_CLASS, TOKEN_QUERY, TOKEN_USER,
    };
    use windows::Win32::System::Threading::{OpenProcess, OpenProcessToken, PROCESS_QUERY_LIMITED_INFORMATION};

    /// AF_INET: the server listens on 127.0.0.1 alone.
    const AF_INET: u32 = 2;
    /// MIB_TCP_STATE_ESTAB.
    const ESTABLISHED: u32 = 5;

    /// The system's IPv4 TCP connections with the process that owns each.
    pub fn tcp_rows() -> Result<Vec<Row>> {
        let mut size = 0u32;
        // (The table can grow between asking its size and reading it: asked again a few times.)
        for _ in 0..8 {
            let mut buf = vec![0u64; (size as usize).div_ceil(8).max(1)];
            // SAFETY: the buffer is size bytes long (or more), aligned for the table's u32s; Windows writes
            // no more than size into it and says the size it needs where that is not enough.
            let result = unsafe {
                GetExtendedTcpTable(Some(buf.as_mut_ptr().cast()), &mut size, false, AF_INET, TCP_TABLE_OWNER_PID_CONNECTIONS, 0)
            };
            if result == ERROR_INSUFFICIENT_BUFFER.0 {
                continue;
            }
            if result != NO_ERROR.0 {
                bail!("GetExtendedTcpTable: error {result}");
            }
            // SAFETY: Windows filled the buffer with a table of dwNumEntries rows, which it holds whole.
            let rows = unsafe {
                let table = &*(buf.as_ptr() as *const MIB_TCPTABLE_OWNER_PID);
                std::slice::from_raw_parts(table.table.as_ptr(), table.dwNumEntries as usize)
                    .iter()
                    // (Connections that are open: one that ended waits a while with no process, 0.)
                    .filter(|r| r.dwState == ESTABLISHED)
                    .map(|r: &MIB_TCPROW_OWNER_PID| Row::from_raw(r.dwLocalAddr, r.dwLocalPort, r.dwRemoteAddr, r.dwRemotePort, r.dwOwningPid))
                    .collect()
            };
            return Ok(rows);
        }
        bail!("GetExtendedTcpTable: the table kept growing")
    }

    /// [class] of [token], in a buffer of its own size (aligned for the pointers in it).
    fn information(token: HANDLE, class: TOKEN_INFORMATION_CLASS) -> Result<Vec<u64>> {
        // SAFETY: asked for its size first, then read into a buffer of that size.
        unsafe {
            let mut len = 0u32;
            let _ = GetTokenInformation(token, class, None, 0, &mut len);
            if len == 0 {
                bail!("GetTokenInformation: no size");
            }
            let mut buf = vec![0u64; (len as usize).div_ceil(8)];
            GetTokenInformation(token, class, Some(buf.as_mut_ptr().cast()), len, &mut len).context("GetTokenInformation")?;
            Ok(buf)
        }
    }

    fn sid_string(sid: PSID) -> Result<String> {
        // SAFETY: the SID is one a token's information holds; the string Windows allocates is LocalFree'd
        // once copied.
        unsafe {
            let mut text = PWSTR::null();
            ConvertSidToStringSidW(sid, &mut text).context("ConvertSidToStringSidW")?;
            let sid = text.to_string();
            let _ = LocalFree(Some(HLOCAL(text.0.cast())));
            Ok(sid?)
        }
    }

    /// The account and groups of process [pid]'s token.
    pub fn token_of(pid: u32) -> Result<Token> {
        // SAFETY: both handles are closed before returning; what is read is read from buffers sized by
        // Windows (information).
        unsafe {
            let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).with_context(|| format!("OpenProcess {pid}"))?;
            let mut token = HANDLE::default();
            let opened = OpenProcessToken(process, TOKEN_QUERY, &mut token);
            let _ = CloseHandle(process);
            opened.context("OpenProcessToken")?;
            let read = (|| -> Result<Token> {
                let user = information(token, TokenUser)?;
                let user = sid_string((*(user.as_ptr() as *const TOKEN_USER)).User.Sid)?;
                let groups = information(token, TokenGroups)?;
                let table = &*(groups.as_ptr() as *const TOKEN_GROUPS);
                let groups = std::slice::from_raw_parts(table.Groups.as_ptr(), table.GroupCount as usize)
                    .iter()
                    .map(|g| Ok((sid_string(g.Sid)?, g.Attributes)))
                    .collect::<Result<Vec<_>>>()?;
                Ok(Token { user, groups })
            })();
            let _ = CloseHandle(token);
            read
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn token(user: &str, groups: &[(&str, u32)]) -> Token {
        Token { user: user.into(), groups: groups.iter().map(|(s, a)| (s.to_string(), *a)).collect() }
    }

    const ENABLED: u32 = SE_GROUP_ENABLED | 0x1 | 0x2; // (enabled, mandatory, enabled by default)
    const DENY_ONLY: u32 = SE_GROUP_USE_FOR_DENY_ONLY;
    const USERS: &str = "S-1-5-32-545";
    const PERSON: &str = "S-1-5-21-1-2-3-1001";

    #[test]
    fn system_and_an_administrator_s_full_token_may_connect_and_nobody_else() {
        // SYSTEM.
        assert!(may_connect(&token(SYSTEM, &[(ADMINISTRATORS, ENABLED)])));
        assert!(may_connect(&token(SYSTEM, &[])));
        // An administrator signed in through SSH, or an elevated program: Administrators enabled.
        assert!(may_connect(&token(PERSON, &[(USERS, ENABLED), (ADMINISTRATORS, ENABLED)])));
        // An administrator's program without elevation: Administrators for denying only.
        assert!(!may_connect(&token(PERSON, &[(USERS, ENABLED), (ADMINISTRATORS, DENY_ONLY)])));
        // Present but not enabled, or enabled and for denying only: no.
        assert!(!may_connect(&token(PERSON, &[(ADMINISTRATORS, 0)])));
        assert!(!may_connect(&token(PERSON, &[(ADMINISTRATORS, ENABLED | DENY_ONLY)])));
        // A standard account; LOCAL SERVICE and NETWORK SERVICE; an account named like a group.
        assert!(!may_connect(&token(PERSON, &[(USERS, ENABLED)])));
        assert!(!may_connect(&token("S-1-5-19", &[(USERS, ENABLED)])));
        assert!(!may_connect(&token("S-1-5-20", &[(USERS, ENABLED)])));
        assert!(!may_connect(&token(ADMINISTRATORS, &[])));
        // A group whose SID begins like Administrators' is not it.
        assert!(!may_connect(&token(PERSON, &[("S-1-5-32-5440", ENABLED)])));
    }

    fn at(s: &str) -> SocketAddrV4 {
        s.parse().unwrap()
    }

    #[test]
    fn the_owner_is_the_process_whose_own_end_is_the_peer() {
        let server: SocketAddr = "127.0.0.1:3390".parse().unwrap();
        let peer: SocketAddr = "127.0.0.1:50123".parse().unwrap();
        let rows = [
            // The server's own end of it: not the peer's process.
            Row { local: at("127.0.0.1:3390"), remote: at("127.0.0.1:50123"), pid: 4000 },
            // Another connection to the server.
            Row { local: at("127.0.0.1:50124"), remote: at("127.0.0.1:3390"), pid: 666 },
            // The same local port to another place.
            Row { local: at("127.0.0.1:50123"), remote: at("127.0.0.1:22"), pid: 777 },
            // The peer's end.
            Row { local: at("127.0.0.1:50123"), remote: at("127.0.0.1:3390"), pid: 1234 },
        ];
        assert_eq!(owner_of(&rows, peer, server), Some(1234));
        // Gone: none.
        assert_eq!(owner_of(&rows[..3], peer, server), None);
        // Two processes said to own it: none (nothing is guessed).
        let mut two = rows.to_vec();
        two.push(Row { local: at("127.0.0.1:50123"), remote: at("127.0.0.1:3390"), pid: 5678 });
        assert_eq!(owner_of(&two, peer, server), None);
        // Process 0 (a connection that ended): none.
        let ended = [Row { local: at("127.0.0.1:50123"), remote: at("127.0.0.1:3390"), pid: 0 }];
        assert_eq!(owner_of(&ended, peer, server), None);
        // Not IPv4: none.
        assert_eq!(owner_of(&rows, "[::1]:50123".parse().unwrap(), server), None);
    }

    #[test]
    fn a_row_is_read_as_windows_writes_it() {
        // 127.0.0.1 is the bytes 127 0 0 1 in memory; port 3390 (0x0D3E) is 0x0D 0x3E, then two zeros.
        let addr = u32::from_ne_bytes([127, 0, 0, 1]);
        let port = u32::from_ne_bytes([0x0D, 0x3E, 0, 0]);
        let other = u32::from_ne_bytes([0xC3, 0x4B, 0, 0]);
        let row = Row::from_raw(addr, other, addr, port, 42);
        assert_eq!(row.local, at("127.0.0.1:49995"));
        assert_eq!(row.remote, at("127.0.0.1:3390"));
        assert_eq!(row.pid, 42);
    }

    // The real table, on any Windows: a connection this test makes is found as this process's, and the
    // verdict on it is the one this process's own token gives.
    #[cfg(windows)]
    #[test]
    fn a_connection_of_this_process_is_found_as_its_own() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let server = listener.local_addr().unwrap();
        let client = std::net::TcpStream::connect(server).unwrap();
        let (_taken, peer) = listener.accept().unwrap();
        assert_eq!(peer, client.local_addr().unwrap());
        let rows = windows::tcp_rows().unwrap();
        assert_eq!(owner_of(&rows, peer, server), Some(std::process::id()));
        let verdict = check(peer, server);
        assert_eq!(verdict.pid, Some(std::process::id()));
        let mine = windows::token_of(std::process::id()).unwrap();
        assert_eq!(verdict.admitted, may_connect(&mine), "{verdict:?}");
        // A connection that has gone has no process: refused.
        drop(client);
        drop(_taken);
        std::thread::sleep(std::time::Duration::from_millis(100));
        let gone = check(peer, server);
        assert!(!gone.admitted && gone.pid.is_none(), "{gone:?}");
    }
}
