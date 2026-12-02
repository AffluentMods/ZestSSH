//! Windows: what a viewer needs to connect (the port, the certificate's fingerprint, the one-time secret),
//! kept where only administrators and SYSTEM read it, as version A keeps its VNC password. ZestSSH reads
//! it through SSH, signed in as an admin; nobody types it and nothing prints it.
//!
//! The file is made new, with its rights from the moment it is made: never written into a file that was
//! there (which another account could hold open, as the Host's security pass found of version A), and
//! never readable by anyone else even for a moment. It is written in full under a name of its own beside
//! the file and then takes the file's name in one step, so that ZestSSH, reading it at any moment, finds
//! a whole file. The folder it is in should be administrators' own (the Host's is); a file of that name
//! held open by a reader that does not let it be replaced stops the write after a moment.

use std::fs::File;
use std::io::Write;
use std::os::windows::io::FromRawHandle;
use std::path::Path;

use anyhow::{Context, Result};
use windows::core::{HSTRING, PWSTR};
use windows::Win32::Foundation::{LocalFree, HLOCAL};
use windows::Win32::Security::Authorization::{
    ConvertSecurityDescriptorToStringSecurityDescriptorW, ConvertStringSecurityDescriptorToSecurityDescriptorW,
    GetNamedSecurityInfoW, SDDL_REVISION_1, SE_FILE_OBJECT,
};
use windows::Win32::Security::{DACL_SECURITY_INFORMATION, PSECURITY_DESCRIPTOR, SECURITY_ATTRIBUTES};
use windows::Win32::Storage::FileSystem::{
    CreateFileW, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, FILE_GENERIC_WRITE, FILE_SHARE_NONE,
};

/// Protected (nothing inherited); SYSTEM and Administrators everything; nobody else anything.
pub const ADMIN_ONLY: &str = "D:P(A;;FA;;;SY)(A;;FA;;;BA)";

/// How long a file that is being read may keep the next one from taking its name: ZestSSH reads it through
/// SSH in a moment.
const READ_FOR_AT_MOST: std::time::Duration = std::time::Duration::from_secs(2);

/// Writes [contents] as the file [path], which only SYSTEM and Administrators may open. The contents are
/// written in full as a new file beside it ([writing_name], made with those rights), which then takes the
/// name in one step, replacing what was there: a reader finds the old file or the new one, whole, and never
/// a missing or half-written one; and a handle another account held to the old one never sees the new.
pub fn write_admin_only(path: &Path, contents: &[u8]) -> Result<()> {
    write_with_rights(path, contents, ADMIN_ONLY)
}

/// [write_admin_only] with the rights [sddl] (a protected DACL) in place of [ADMIN_ONLY] (the tests write
/// with rights their own account can rename by).
fn write_with_rights(path: &Path, contents: &[u8], sddl: &str) -> Result<()> {
    let writing = writing_name(path);
    let made = write_new(&writing, contents, sddl).and_then(|()| take_the_name(&writing, path));
    if made.is_err() {
        let _ = std::fs::remove_file(&writing);
    }
    made
}

/// Where the next file is written before it takes [path]'s name: beside it, so that taking the name is a
/// rename on one volume.
pub fn writing_name(path: &Path) -> std::path::PathBuf {
    path.with_extension("writing")
}

/// [from] takes [to]'s name, replacing [to]. A reader that holds [to] open without letting it be deleted
/// keeps it from being replaced: tried again for [READ_FOR_AT_MOST].
fn take_the_name(from: &Path, to: &Path) -> Result<()> {
    use windows::Win32::Foundation::{ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION};
    use windows::Win32::Storage::FileSystem::{MoveFileExW, MOVEFILE_REPLACE_EXISTING};
    let until = std::time::Instant::now() + READ_FOR_AT_MOST;
    loop {
        // SAFETY: two paths that live through the call.
        let moved = unsafe {
            MoveFileExW(&HSTRING::from(from.as_os_str()), &HSTRING::from(to.as_os_str()), MOVEFILE_REPLACE_EXISTING)
        };
        match moved {
            Ok(()) => return Ok(()),
            Err(e)
                if (e.code() == ERROR_SHARING_VIOLATION.to_hresult() || e.code() == ERROR_ACCESS_DENIED.to_hresult())
                    && std::time::Instant::now() < until =>
            {
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => return Err(anyhow::Error::new(e).context(format!("{} taking the name {}", from.display(), to.display()))),
        }
    }
}

/// Writes [contents] as the new file [path], which only SYSTEM and Administrators may open from the moment
/// it is made.
fn write_new(path: &Path, contents: &[u8], sddl: &str) -> Result<()> {
    // One left by a write that did not finish goes first (where it cannot, CREATE_NEW below refuses: nothing
    // is written into it).
    let _ = std::fs::remove_file(path);
    // SAFETY: the security descriptor is used for the one call, then LocalFree'd; the handle is owned at
    // once by a File.
    let mut file = unsafe {
        let mut sd = PSECURITY_DESCRIPTOR::default();
        ConvertStringSecurityDescriptorToSecurityDescriptorW(&HSTRING::from(sddl), SDDL_REVISION_1, &mut sd, None)
            .context("the file's security descriptor")?;
        let sa = SECURITY_ATTRIBUTES {
            nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: sd.0,
            bInheritHandle: false.into(),
        };
        let made = CreateFileW(
            &HSTRING::from(path.as_os_str()),
            FILE_GENERIC_WRITE.0,
            FILE_SHARE_NONE,
            Some(&sa),
            CREATE_NEW,
            FILE_ATTRIBUTE_NORMAL,
            None,
        );
        let _ = LocalFree(Some(HLOCAL(sd.0)));
        File::from_raw_handle(made.with_context(|| format!("making {} anew", path.display()))?.0)
    };
    file.write_all(contents)?;
    file.flush()?;
    file.sync_all()?;
    Ok(())
}

/// The rights on [path], as SDDL (its DACL alone).
pub fn rights_of(path: &Path) -> Result<String> {
    // SAFETY: the descriptor and the string Windows allocates are LocalFree'd after the string is copied.
    unsafe {
        let mut sd = PSECURITY_DESCRIPTOR::default();
        GetNamedSecurityInfoW(&HSTRING::from(path.as_os_str()), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, None, None, None, None, &mut sd)
            .ok()
            .context("GetNamedSecurityInfoW")?;
        let mut text = PWSTR::null();
        let converted =
            ConvertSecurityDescriptorToStringSecurityDescriptorW(sd, SDDL_REVISION_1, DACL_SECURITY_INFORMATION, &mut text, None);
        let _ = LocalFree(Some(HLOCAL(sd.0)));
        converted.context("the rights as text")?;
        let sddl = text.to_string();
        let _ = LocalFree(Some(HLOCAL(text.0.cast())));
        Ok(sddl?)
    }
}

// The helper's log, in its account's temporary folder, is opened here too: only where what has its name
// is the helper's own plain file. (Its imports here, below what the rest of the file is cited by.)
use anyhow::bail;
use std::os::windows::fs::OpenOptionsExt;
use std::os::windows::io::AsRawHandle;
use windows::Win32::Foundation::{CloseHandle, HANDLE};
use windows::Win32::Security::Authorization::{ConvertSidToStringSidW, GetSecurityInfo};
use windows::Win32::Security::{GetTokenInformation, TokenOwner, TokenUser, OWNER_SECURITY_INFORMATION, PSID, TOKEN_INFORMATION_CLASS, TOKEN_QUERY};
use windows::Win32::Storage::FileSystem::{
    GetFileInformationByHandle, BY_HANDLE_FILE_INFORMATION, FILE_ATTRIBUTE_DEVICE, FILE_ATTRIBUTE_DIRECTORY,
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT,
};
use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};

/// Opens [path] to add lines to its end, as a log this process alone keeps (the helper's, in its account's
/// temporary folder, where any program of that account can make files too), made where it is not there.
/// Refused, with nothing written, where what has that name is a link of any kind (a symbolic link or a
/// junction is opened as itself, never followed), a file with a second name (a hard link to another file),
/// not a plain file, or not owned by this process's account or by the owner it gives what it makes.
pub fn open_own_log(path: &Path) -> Result<File> {
    open_log_owned_by(path, &own_owner_sids()?)
}

/// [open_own_log], with the owners taken as this process's own: [owners], as SID strings.
fn open_log_owned_by(path: &Path, owners: &[String]) -> Result<File> {
    let file = std::fs::OpenOptions::new()
        .read(true)
        .append(true)
        .create(true)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT.0)
        .open(path)
        .with_context(|| format!("opening {}", path.display()))?;
    let handle = HANDLE(file.as_raw_handle());
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    // SAFETY: the handle is the open file's, for this call; the structure is filled by it.
    unsafe { GetFileInformationByHandle(handle, &mut info) }.context("GetFileInformationByHandle")?;
    let not_plain = FILE_ATTRIBUTE_REPARSE_POINT.0 | FILE_ATTRIBUTE_DIRECTORY.0 | FILE_ATTRIBUTE_DEVICE.0;
    if info.dwFileAttributes & not_plain != 0 {
        bail!("{} is a link or not a plain file", path.display());
    }
    if info.nNumberOfLinks != 1 {
        bail!("{} has another name too ({} names)", path.display(), info.nNumberOfLinks);
    }
    let owner = owner_of(handle)?;
    if !owners.contains(&owner) {
        bail!("{} is owned by {owner}, not by this account", path.display());
    }
    Ok(file)
}

/// The owner of the open file [handle], as a SID string.
fn owner_of(handle: HANDLE) -> Result<String> {
    // SAFETY: the owner SID points into the descriptor Windows allocates, which is LocalFree'd once the SID
    // is copied as text; that text is LocalFree'd once copied.
    unsafe {
        let mut owner = PSID::default();
        let mut sd = PSECURITY_DESCRIPTOR::default();
        GetSecurityInfo(handle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION, Some(&mut owner), None, None, None, Some(&mut sd))
            .ok()
            .context("GetSecurityInfo (the owner)")?;
        let mut text = PWSTR::null();
        let converted = ConvertSidToStringSidW(owner, &mut text);
        let _ = LocalFree(Some(HLOCAL(sd.0)));
        converted.context("the owner as text")?;
        let sid = text.to_string();
        let _ = LocalFree(Some(HLOCAL(text.0.cast())));
        Ok(sid?)
    }
}

/// This process's account and the owner its token gives what it makes (the same, but for an elevated
/// administrator's token, which may give the Administrators group), as SID strings.
fn own_owner_sids() -> Result<Vec<String>> {
    // SAFETY: the token handle is closed after use.
    unsafe {
        let mut token = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token).context("OpenProcessToken")?;
        let sids = token_sid(token, TokenUser).and_then(|user| Ok(vec![user, token_sid(token, TokenOwner)?]));
        let _ = CloseHandle(token);
        sids
    }
}

/// The SID [class] of [token] names (TokenUser or TokenOwner: both begin with it), as a SID string.
fn token_sid(token: HANDLE, class: TOKEN_INFORMATION_CLASS) -> Result<String> {
    // SAFETY: GetTokenInformation fills a buffer it sized itself (aligned for the pointer the structure begins
    // with); the SID string is LocalFree'd once copied.
    unsafe {
        let mut len = 0u32;
        let _ = GetTokenInformation(token, class, None, 0, &mut len);
        if len == 0 {
            bail!("GetTokenInformation gave no size");
        }
        let mut buf = vec![0u64; (len as usize).div_ceil(8)];
        GetTokenInformation(token, class, Some(buf.as_mut_ptr().cast()), len, &mut len).context("GetTokenInformation")?;
        let sid = *(buf.as_ptr() as *const PSID);
        let mut text = PWSTR::null();
        ConvertSidToStringSidW(sid, &mut text).context("ConvertSidToStringSidW")?;
        let s = text.to_string();
        let _ = LocalFree(Some(HLOCAL(text.0.cast())));
        Ok(s?)
    }
}

/// What ZestSSH is to read (credential.rs, where a server with a made-up screen writes the same).
pub use crate::credential::connect_file;

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!("zestssh-host-rdp-test-{}-{name}", std::process::id()))
    }

    /// The rights the tests write with: the Host's, and for the file's owner (the test's own account: not
    /// SYSTEM, and without elevation its Administrators group counts for denying only) what Windows needs to
    /// read the rights (READ_CONTROL) and to rename or delete the file through its folder's rights
    /// (SYNCHRONIZE). Nothing that reads or writes what is in it.
    const TEST_RIGHTS: &str = "D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;0x120000;;;OW)";

    fn write(path: &Path, contents: &[u8]) -> Result<()> {
        write_with_rights(path, contents, TEST_RIGHTS)
    }

    #[test]
    fn the_file_is_administrators_and_systems_alone_from_its_making() {
        // The Host's rights, on the file as it is made. (An account running the test without elevation may be
        // unable to remove a file with them: one is left in its temporary folder.)
        let path = temp("made.writing");
        write_new(&path, b"made up", ADMIN_ONLY).unwrap();
        let rights = rights_of(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(rights, ADMIN_ONLY);
        // And the file that takes the name keeps the rights it was made with.
        let path = temp("connect.json");
        write(&path, b"made up").unwrap();
        let rights = rights_of(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(rights, TEST_RIGHTS);
    }

    #[test]
    fn it_is_made_anew_never_written_into_what_was_there() {
        let path = temp("held.json");
        use std::io::{Read, Seek, SeekFrom};
        use std::os::windows::fs::OpenOptionsExt;
        // Held open by a program of another account, in each way one can be: letting others read it only
        // (1), or read, write and delete it (7).
        for share in [1u32, 7] {
            std::fs::write(&path, b"what another account planted").unwrap();
            let mut held = std::fs::OpenOptions::new().read(true).share_mode(share).open(&path).unwrap();
            let written = write(&path, b"the secret");
            // What the holder reads through its handle afterwards: never what was written.
            let mut through = Vec::new();
            held.seek(SeekFrom::Start(0)).unwrap();
            held.read_to_end(&mut through).unwrap();
            let rights = rights_of(&path);
            drop(held);
            let _ = std::fs::remove_file(&path);
            assert_eq!(through, b"what another account planted", "the holder read what was written (sharing {share})");
            match written {
                // Refused: the held file could not be replaced, and nothing of the writing is left.
                Err(_) => assert!(!writing_name(&path).exists(), "the new file was left beside the held one"),
                // Or the held file let itself be replaced: the holder is left with the old one, and the new
                // one has its own rights.
                Ok(()) => {
                    assert_eq!(share, 7, "written though the held file could not be replaced");
                    assert_eq!(rights.unwrap(), TEST_RIGHTS);
                }
            }
        }
        // Not held: the old one goes, the new one has the rights (not the old one's).
        std::fs::write(&path, b"old").unwrap();
        write(&path, b"new").unwrap();
        let rights = rights_of(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(rights, TEST_RIGHTS);
    }

    #[test]
    fn the_helpers_log_is_its_own_file_and_never_another_reached_through_its_name() {
        use std::io::Write as _;
        let path = temp("own.log");
        let _ = std::fs::remove_file(&path);
        // Made, then added to.
        for line in ["one", "two"] {
            writeln!(open_own_log(&path).unwrap(), "{line}").unwrap();
        }
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "one\ntwo\n");
        // A file another account owns (here: one SYSTEM is taken to own) is not written.
        let owned_by_another = open_log_owned_by(&path, &["S-1-5-18".to_string()]).is_err();
        // A second name for another file, which any program of the account can make in its temporary folder:
        // refused, and the file it names is left as it was.
        let other = temp("not-the-log.txt");
        std::fs::write(&other, b"another file").unwrap();
        let linked = temp("linked.log");
        let _ = std::fs::remove_file(&linked);
        std::fs::hard_link(&other, &linked).unwrap();
        let through_hard_link = open_own_log(&linked).map(|mut f| writeln!(f, "written"));
        // A symbolic link, where this account may make one (developer mode or the right to): not followed.
        let symbolic = temp("symbolic.log");
        let _ = std::fs::remove_file(&symbolic);
        let through_symbolic_link = std::os::windows::fs::symlink_file(&other, &symbolic)
            .ok()
            .map(|()| open_own_log(&symbolic).map(|mut f| writeln!(f, "written")));
        let after = std::fs::read(&other).unwrap();
        for made in [&path, &linked, &symbolic, &other] {
            let _ = std::fs::remove_file(made);
        }
        assert!(through_hard_link.is_err(), "a hard link to another file was opened");
        assert!(through_symbolic_link.is_none_or(|r| r.is_err()), "a symbolic link was followed");
        assert_eq!(after, b"another file");
        assert!(owned_by_another, "a file another account owns was opened");
    }

    // ZestSSH reads the file through SSH whenever it opens the screen, and the service writes it anew each
    // time a secret is taken. A reader must never find it missing, or there but not yet written: the next
    // file is written in full under another name and then takes the file's name in one step. (The test's
    // own account may not read what is in it, as the file is administrators' alone: it looks at whether the
    // file is there and how long it is, which is what tells a whole file from a missing or half-made one.)
    #[test]
    fn a_reader_never_finds_it_missing_or_half_written() {
        let path = temp("replaced.json");
        let whole = b"the whole of a connect file, made up".len() as u64;
        write(&path, b"the whole of a connect file, made up").unwrap();
        let done = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let reader = {
            let (path, done) = (path.clone(), done.clone());
            std::thread::spawn(move || {
                let (mut looks, mut missing, mut short) = (0u32, 0u32, 0u32);
                while !done.load(std::sync::atomic::Ordering::SeqCst) {
                    looks += 1;
                    match std::fs::metadata(&path) {
                        Ok(m) if m.len() == whole => {}
                        Ok(_) => short += 1,
                        Err(e) if e.kind() == std::io::ErrorKind::NotFound => missing += 1,
                        // (Held for a moment by the writer: not what this looks for.)
                        Err(_) => {}
                    }
                }
                (looks, missing, short)
            })
        };
        for _ in 0..300 {
            write(&path, b"the whole of a connect file, made up").unwrap();
        }
        done.store(true, std::sync::atomic::Ordering::SeqCst);
        let (looks, missing, short) = reader.join().unwrap();
        let rights = rights_of(&path).unwrap();
        let left_behind = std::fs::read_dir(std::env::temp_dir())
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().starts_with(&*path.file_stem().unwrap().to_string_lossy()))
            .count();
        let _ = std::fs::remove_file(&path);
        assert!(looks > 0);
        assert_eq!((missing, short), (0, 0), "in {looks} looks the file was missing {missing} times and short {short} times");
        // Its rights are its own from its making, and nothing of the writing is left beside it.
        assert_eq!(rights, TEST_RIGHTS);
        assert_eq!(left_behind, 1, "something of the writing was left beside the file");
    }
}
