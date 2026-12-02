//! The program runs where no Visual C++ runtime is installed: Windows Server 2025 as installed has no
//! vcruntime140.dll, and a Rust program that links it does not start there (found on the test VM, 24 Nov
//! 2026). The C runtime is linked in (.cargo/config.toml): the program imports no VCRUNTIME or the CRT's
//! api-ms-win-crt DLLs.

/// A little-endian number of [size] bytes at [at].
#[cfg(windows)]
fn number(bytes: &[u8], at: usize, size: usize) -> usize {
    bytes[at..at + size].iter().rev().fold(0usize, |n, b| (n << 8) | usize::from(*b))
}

// The helper has UI access: a library of someone else's choosing inside it would have it too. The
// program's own imports are looked for in System32 alone (build.rs): the flag is in the program's load
// configuration, where Windows reads it before anything of the program runs.
#[cfg(windows)]
#[test]
fn the_programs_imports_are_looked_for_in_system32_alone() {
    let exe = std::fs::read(env!("CARGO_BIN_EXE_zestssh-host-rdp")).expect("the built program");
    // The PE header, its optional header (64 bit), the load configuration's place among the directories.
    let pe = number(&exe, 0x3c, 4);
    assert_eq!(&exe[pe..pe + 4], b"PE\0\0");
    let sections = number(&exe, pe + 6, 2);
    let optional = pe + 24;
    assert_eq!(number(&exe, optional, 2), 0x20b, "a 64-bit program");
    let load_config_rva = number(&exe, optional + 112 + 10 * 8, 4);
    assert!(load_config_rva != 0, "the program has no load configuration");
    // Where that is in the file: the section it lies in.
    let table = optional + number(&exe, pe + 20, 2);
    let at = (0..sections)
        .map(|i| table + i * 40)
        .find_map(|s| {
            let (start, size, raw) = (number(&exe, s + 12, 4), number(&exe, s + 8, 4), number(&exe, s + 20, 4));
            (load_config_rva >= start && load_config_rva < start + size).then(|| raw + load_config_rva - start)
        })
        .expect("the load configuration lies in no section");
    assert!(number(&exe, at, 4) >= 80, "a load configuration too old to hold the flag");
    // DependentLoadFlags, 78 bytes in: LOAD_LIBRARY_SEARCH_SYSTEM32.
    assert_eq!(number(&exe, at + 78, 2), 0x800);
}

#[cfg(windows)]
#[test]
fn the_program_needs_no_visual_cpp_runtime() {
    let exe = std::fs::read(env!("CARGO_BIN_EXE_zestssh-host-rdp")).expect("the built program");
    let text = String::from_utf8_lossy(&exe).to_ascii_lowercase();
    for dll in ["vcruntime140.dll", "msvcp140.dll", "api-ms-win-crt-runtime-l1-1-0.dll"] {
        assert!(!text.contains(dll), "the program imports {dll}");
    }
}
