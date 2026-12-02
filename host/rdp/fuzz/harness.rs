//! What the targets share, as the app's native fuzz harness does it: a panic anywhere is a crash
//! libFuzzer records (printed, then the C runtime's abort, SIGABRT, which libFuzzer catches; Rust's
//! own abort on Windows is __fastfail, which no handler sees), and one allocation over [ALLOC_CAP] is
//! a crash too.

use std::alloc::{GlobalAlloc, Layout, System};
use std::io::Write as _;
use std::sync::Once;

/// The largest single allocation a run may make: a client asks for no picture of its own, and the
/// server's own buffers are a screen's few MB.
pub const ALLOC_CAP: usize = 64 << 20;

unsafe extern "C" {
    #[link_name = "abort"]
    fn c_abort() -> !;
}

fn die(message: &[u8]) -> ! {
    let mut e = std::io::stderr();
    let _ = e.write_all(message);
    let _ = e.flush();
    // SAFETY: ends the process.
    unsafe { c_abort() }
}

pub struct CappedAlloc;

#[cold]
fn oversized(size: usize) -> ! {
    let trace = std::backtrace::Backtrace::force_capture();
    let _ = writeln!(std::io::stderr(), "\n==fuzz== oversized allocation: {size} bytes (cap {ALLOC_CAP})\n{trace}");
    die(b"==fuzz== aborting\n");
}

// SAFETY: forwards to the system allocator, refusing only sizes over the cap.
unsafe impl GlobalAlloc for CappedAlloc {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        if l.size() > ALLOC_CAP {
            oversized(l.size());
        }
        unsafe { System.alloc(l) }
    }
    unsafe fn alloc_zeroed(&self, l: Layout) -> *mut u8 {
        if l.size() > ALLOC_CAP {
            oversized(l.size());
        }
        unsafe { System.alloc_zeroed(l) }
    }
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        unsafe { System.dealloc(p, l) }
    }
    unsafe fn realloc(&self, p: *mut u8, l: Layout, new: usize) -> *mut u8 {
        if new > ALLOC_CAP {
            oversized(new);
        }
        unsafe { System.realloc(p, l, new) }
    }
}

#[global_allocator]
static ALLOC: CappedAlloc = CappedAlloc;

/// Call first in every target.
pub fn init() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        std::panic::set_hook(Box::new(|info| {
            let trace = std::backtrace::Backtrace::force_capture();
            let _ = writeln!(std::io::stderr(), "\n==fuzz== panic: {info}\n{trace}");
            die(b"==fuzz== aborting\n");
        }));
    });
}
