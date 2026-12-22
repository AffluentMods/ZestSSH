//! Callbacks into Dart, guarded.
//!
//! A remote screen session, a Mosh session, a script run and a serial port each tell Dart what happens through
//! one C function pointer, a `NativeCallable.listener` that Dart closes once the last event came.
//! The pointer is only valid while Dart keeps it open: called after Dart closed it, or after the
//! isolate that made it ended, it jumps into freed memory. A session's thread can outlive what it
//! was given (a close waits for it only a few milliseconds, then lets it end by itself), so the
//! pointer is not held by the thread at all. It is kept here, by the session's kind and handle,
//! and every call looks it up under a read lock and calls it while the lock is held. [clear]
//! takes the write lock: once it returns, no call is under way and none will be made, so Dart may
//! close its callable. A call that finds nothing makes none, and gives back what it would have
//! handed over.

use std::collections::HashMap;
use std::sync::{OnceLock, RwLock};

/// A callback into Dart: (handle, kind, a, data, len). `data` (when not null) is the library's,
/// freed by Dart once read.
pub type Callback = extern "C" fn(u64, u32, i64, *mut u8, usize);

/// Whose handle: each kind numbers its own from 1.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Family {
    Screen,
    Mosh,
    Script,
    Serial,
}

type Slots = HashMap<(Family, u64), Callback>;

fn slots() -> &'static RwLock<Slots> {
    static SLOTS: OnceLock<RwLock<Slots>> = OnceLock::new();
    SLOTS.get_or_init(Default::default)
}

/// [callback] is what [handle] of [family] calls from now on.
pub fn set(family: Family, handle: u64, callback: Callback) {
    slots().write().unwrap_or_else(std::sync::PoisonError::into_inner).insert((family, handle), callback);
}

/// [handle] of [family] calls nothing from now on. Returns once no call to its callback is under
/// way: Dart may then close it. Twice is once.
pub fn clear(family: Family, handle: u64) {
    slots().write().unwrap_or_else(std::sync::PoisonError::into_inner).remove(&(family, handle));
}

/// Whether [handle] of [family] has a callback.
pub fn is_set(family: Family, handle: u64) -> bool {
    slots().read().unwrap_or_else(std::sync::PoisonError::into_inner).contains_key(&(family, handle))
}

/// Calls [handle]'s callback with (kind, a, data, len), the slot held while it runs. False where
/// it has none (cleared): nothing was called, and [data] is still the caller's.
pub fn call(family: Family, handle: u64, kind: u32, a: i64, data: *mut u8, len: usize) -> bool {
    let slots = slots().read().unwrap_or_else(std::sync::PoisonError::into_inner);
    let Some(callback) = slots.get(&(family, handle)).copied() else { return false };
    callback(handle, kind, a, data, len);
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::{Duration, Instant};

    static CALLS: AtomicUsize = AtomicUsize::new(0);
    static SLOW_CALLS: AtomicUsize = AtomicUsize::new(0);

    extern "C" fn counting(_: u64, _: u32, _: i64, _: *mut u8, _: usize) {
        CALLS.fetch_add(1, Ordering::SeqCst);
    }

    static SLOW_STARTED: AtomicUsize = AtomicUsize::new(0);

    extern "C" fn slow(_: u64, _: u32, _: i64, _: *mut u8, _: usize) {
        SLOW_STARTED.fetch_add(1, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(150));
        SLOW_CALLS.fetch_add(1, Ordering::SeqCst);
    }

    #[test]
    fn nothing_is_called_once_cleared_and_families_are_apart() {
        set(Family::Mosh, 71, counting);
        assert!(call(Family::Mosh, 71, 1, 0, std::ptr::null_mut(), 0));
        assert!(!call(Family::Script, 71, 1, 0, std::ptr::null_mut(), 0), "another kind's handle 71");
        clear(Family::Mosh, 71);
        assert!(!call(Family::Mosh, 71, 1, 0, std::ptr::null_mut(), 0));
        assert!(!is_set(Family::Mosh, 71));
        clear(Family::Mosh, 71);
        assert_eq!(CALLS.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn clear_returns_only_once_a_call_under_way_has_ended() {
        set(Family::Script, 72, slow);
        let caller = std::thread::spawn(|| call(Family::Script, 72, 1, 0, std::ptr::null_mut(), 0));
        // The call is under way (it takes 150 ms).
        let start = Instant::now();
        while SLOW_STARTED.load(Ordering::SeqCst) == 0 {
            assert!(start.elapsed() < Duration::from_secs(5), "the call never started");
            std::thread::sleep(Duration::from_millis(1));
        }
        clear(Family::Script, 72);
        assert_eq!(SLOW_CALLS.load(Ordering::SeqCst), 1, "clear returned while the callback still ran");
        assert!(caller.join().unwrap());
        assert!(!call(Family::Script, 72, 1, 0, std::ptr::null_mut(), 0));
    }
}
