//! The program's own imports are looked for in System32 alone (the linker's /DEPENDENTLOADFLAG, read by
//! Windows 10 1607 and later): never beside the program, in the current folder or along PATH. The helper
//! has UI access, so a library of someone else's choosing inside it would have it too. Every library the
//! program imports is Windows' own (tests/no_vc_runtime.rs holds the flag and that no runtime is needed).

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc") {
        // 0x800: LOAD_LIBRARY_SEARCH_SYSTEM32.
        println!("cargo:rustc-link-arg-bins=/DEPENDENTLOADFLAG:0x800");
    }
}
