//! Scripting (5.0, feature "script"): JavaScript built in, the same on every platform, in a
//! sandbox. QuickJS-ng (through rquickjs, rquickjs-sys forked in vendor/ for its Android and iOS
//! bindings), chosen over Boa for its memory limit and its interrupt check (Boa 0.22 has neither).
//! A script may also be TypeScript: its types are taken out first (typescript.rs, with oxc's
//! parser), every other byte left where it was, and the rest runs as JavaScript.
//!
//! A script gets the language and nothing else: no file system, no network, no processes, no
//! timers, no modules to load, no native code (QuickJS's own library of those, quickjs-libc, is
//! not in the build, and no module loader is set). It reaches the app through ONE function, given
//! only to the API layer the app writes (its calls come from one table in Dart,
//! lib/features/scripting/script_api.dart): a call's name and a JSON argument in, a promise out,
//! settled when the app answers. Its console goes to the run's own output, capped.
//!
//! The limits, each enforced here: [MEMORY_LIMIT], [STACK_LIMIT], a time limit the app sets for
//! each run (at most [MAX_TIMEOUT_MS]), Stop from outside (QuickJS's interrupt check, which also
//! runs inside regular expressions), [MAX_SOURCE], [MAX_OUTPUT], [MAX_PENDING_CALLS],
//! [MAX_CALL_ARGUMENT]. A script that throws, runs out of memory or stack, is stopped or runs out
//! of time ends with a result that says so (and where in the script), never a crash and never a
//! hang. One runtime per run, on a thread of its own, dropped after it: two runs never see each
//! other.
//!
//! The files: engine.rs runs one script; this file holds the runs the C functions of lib.rs
//! (zest_script_*) start, answer and stop, and the events they hand Dart.

pub mod engine;
pub mod typescript;

#[cfg(test)]
mod tests;
#[cfg(test)]
mod typescript_tests;

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{Sender, channel};
use std::sync::{Arc, Mutex, OnceLock};

use crate::callback::Family;

/// The most memory one run's JavaScript may hold.
pub const MEMORY_LIMIT: usize = 64 << 20;

/// The most runs (each a thread of its own) going at once, across the app (a
/// security review): a run that never ends holds a core and its memory until it does, and nothing capped them.
/// Past it, a new run is refused, saying why.
pub const MAX_RUNS: usize = 8;

/// The most runs the app gave up on ([abandon]) whose threads may still be going at once. Stop and
/// the time limit are seen by the engine at its next poll, but a native loop that never polls (one
/// nobody has found yet) ends only when it ends: the app ends such a run without the engine, and its
/// place among [MAX_RUNS] is given back, so that stuck runs do not shut every later script out until
/// the app is restarted. Their threads still hold a core and their memory until they end, so they
/// are counted, and past this many a run that is given up on keeps its place. (A thread cannot be
/// ended from outside safely: it may hold the allocator's lock.)
pub const MAX_ABANDONED: usize = 4;

/// The most of the thread's stack the script's JavaScript may use (deep recursion stops there
/// with a RangeError); the thread has [THREAD_STACK].
pub const STACK_LIMIT: usize = 1 << 20;

/// The stack of a run's thread: room for [STACK_LIMIT] and the engine's own frames.
pub const THREAD_STACK: usize = 8 << 20;

/// The longest a script's source may be (bytes of UTF-8).
pub const MAX_SOURCE: usize = 1 << 20;

/// The most a run prints (console.log and its kin) before the rest is cut.
pub const MAX_OUTPUT: usize = 256 << 10;

/// The most calls to the app one run may have waiting for an answer at once.
pub const MAX_PENDING_CALLS: usize = 64;

/// The longest argument (JSON) of one call to the app, as the app gets it (its escapes counted).
pub const MAX_CALL_ARGUMENT: usize = 1 << 20;

/// The longest name of a call to the app.
pub const MAX_CALL_NAME: usize = 128;

/// The most bytes the calls waiting for the app's answer may take together, as the app gets them
/// (outside the run's [MEMORY_LIMIT], so bounded on their own).
pub const MAX_PENDING_BYTES: usize = 8 << 20;

/// The longest answer of the app to one call, and the longest value a run ends with (JSON).
pub const MAX_VALUE: usize = 4 << 20;

/// The longest time limit the app may give one run (24 hours).
pub const MAX_TIMEOUT_MS: u64 = 24 * 60 * 60 * 1000;

/// What Rust tells Dart, through the callback's `kind`.
pub mod event {
    /// The script called the app: `a` is the call's id, `data` JSON `{"name": "...", "argument":
    /// "<JSON>"}`. Answer it with `zest_script_answer(handle, id, ...)`, once.
    pub const CALL: u32 = 1;
    /// A line the script printed: `data` is its text (UTF-8).
    pub const OUTPUT: u32 = 2;
    /// The run ended: `data` is JSON, engine::RunResult. Nothing follows; the handle is gone.
    pub const DONE: u32 = 3;
}

/// The callback into Dart: (run, kind, a, data, len), the shape of Mosh's. `data` (when not null)
/// is the library's, freed by Dart with `zest_script_free_bytes(data, len)` once read. Guarded
/// (crate::callback): nothing calls it once it was released.
pub type Callback = crate::callback::Callback;

/// The language a script is written in (5.0).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Language {
    #[default]
    JavaScript,
    /// TypeScript, its types taken out before it runs (typescript.rs): nothing is compiled.
    TypeScript,
}

/// A run's settings (JSON from Dart).
#[derive(Debug, Clone, serde::Deserialize)]
pub struct OpenRequest {
    /// The script (top-level await allowed; strict mode), in [language].
    pub source: String,
    /// What [source] is written in: JavaScript where the request does not say.
    #[serde(default)]
    pub language: Language,
    /// The app's API layer: JavaScript run first as the body of a function whose one parameter,
    /// `__zestCall(name, argumentJson)`, is the bridge (it returns a promise). It defines the
    /// global `zest`; the bridge is never a global.
    #[serde(default)]
    pub prelude: String,
    /// The run's time limit (ms), at most [MAX_TIMEOUT_MS].
    pub timeout_ms: u64,
    /// The blocking calls whose wait is a person's to end (a dialog the script shows): while one
    /// waits for its answer the time limit does not count. Stop ends it as any other.
    #[serde(default)]
    pub untimed_calls: Vec<String>,
}

/// Input from Dart for a run, in the order it came.
#[derive(Debug)]
pub enum Command {
    /// The app's answer to call `id`: its value (JSON) where `ok`, else an error
    /// (`{"message": "...", "code": "..."}`).
    Answer { id: u64, ok: bool, json: String },
    /// Stop the run (also set in the run's stop flag, which the engine's interrupt check reads).
    Stop,
}

struct Handle {
    tx: Sender<Command>,
    stop: Arc<AtomicBool>,
    /// The app gave up on the run ([abandon]): its thread gives the count back when it ends.
    abandoned: Arc<AtomicBool>,
}

/// How many runs the app gave up on are still going (at most [MAX_ABANDONED]). Changed only with
/// [runs] locked.
static ABANDONED: AtomicUsize = AtomicUsize::new(0);

fn runs() -> &'static Mutex<HashMap<u64, Arc<Handle>>> {
    static RUNS: OnceLock<Mutex<HashMap<u64, Arc<Handle>>>> = OnceLock::new();
    RUNS.get_or_init(Default::default)
}

fn held<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// [engine::Host] over the run's guarded callback: each event's bytes handed to Dart.
struct CallbackHost {
    handle: u64,
}

impl CallbackHost {
    fn send(&self, kind: u32, a: i64, bytes: Vec<u8>) {
        let len = bytes.len();
        let ptr = Box::into_raw(bytes.into_boxed_slice()).cast::<u8>();
        if !crate::callback::call(Family::Script, self.handle, kind, a, ptr, len) {
            // SAFETY: made just above, and handed to no one.
            unsafe { free_bytes(ptr, len) };
        }
    }
}

impl engine::Host for CallbackHost {
    fn call(&mut self, id: u64, name: &str, argument: &str) {
        let data = serde_json::json!({ "name": name, "argument": argument }).to_string();
        self.send(event::CALL, id as i64, data.into_bytes());
    }

    fn output(&mut self, text: &str) {
        self.send(event::OUTPUT, 0, text.as_bytes().to_vec());
    }
}

/// Starts a run on a thread of its own. Returns its handle (never 0), or why the request cannot
/// start. Everything later comes through the callback, DONE last.
pub fn open(request_json: &str, callback: Callback) -> Result<u64, String> {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    // The parse error never repeats the text (it is the script).
    let request: OpenRequest =
        serde_json::from_str(request_json).map_err(|e| format!("request: line {} column {}", e.line(), e.column()))?;
    let handle = NEXT.fetch_add(1, Ordering::Relaxed);
    let (tx, rx) = channel();
    let stop = Arc::new(AtomicBool::new(false));
    let abandoned = Arc::new(AtomicBool::new(false));
    {
        // Counted and taken under one lock: two opens at once cannot both take the last place.
        let mut all = held(runs());
        if all.len() >= MAX_RUNS {
            return Err(format!(
                "busy: {MAX_RUNS} scripts are running at once already (one that does not end holds its place until it does)"
            ));
        }
        all.insert(handle, Arc::new(Handle { tx, stop: stop.clone(), abandoned: abandoned.clone() }));
    }
    crate::callback::set(Family::Script, handle, callback);
    let spawned = std::thread::Builder::new()
        .name(format!("zest-script-{handle}"))
        .stack_size(THREAD_STACK)
        .spawn(move || {
            let mut host = CallbackHost { handle };
            // Nothing the script does panics; should the engine, the app still gets its DONE.
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                engine::run(&request, &mut host, &rx, &stop)
            }))
            .unwrap_or_else(|_| engine::RunResult {
                status: engine::Status::Error,
                value: None,
                error: Some(engine::ScriptError {
                    name: "InternalError".into(),
                    message: "The script engine failed.".into(),
                    line: None,
                    column: None,
                    stack: None,
                }),
                unanswered: vec![],
                output_cut: false,
                elapsed_ms: 0,
            });
            {
                // Its place is given back, or (given up on, its place given back already) its count.
                let mut all = held(runs());
                all.remove(&handle);
                if abandoned.load(Ordering::Relaxed) {
                    ABANDONED.fetch_sub(1, Ordering::Relaxed);
                }
            }
            let done = serde_json::to_string(&result).unwrap_or_else(|_| r#"{"status":"error"}"#.into());
            host.send(event::DONE, 0, done.into_bytes());
            // DONE was the run's last callback: nothing of it calls Dart again.
            release(handle);
        });
    if let Err(e) = spawned {
        held(runs()).remove(&handle);
        release(handle);
        return Err(format!("thread: {e}"));
    }
    Ok(handle)
}

/// The app's answer to call [id] of run [handle]. A run that ended takes no answer.
pub fn answer(handle: u64, id: u64, ok: bool, json: String) {
    if let Some(run) = held(runs()).get(&handle).cloned() {
        let _ = run.tx.send(Command::Answer { id, ok, json });
    }
}

/// Dart is done with run [handle]'s callback: nothing calls it from now on. Returns once no call
/// to it is under way. Twice is once.
pub fn release(handle: u64) {
    crate::callback::clear(Family::Script, handle);
}

/// The isolate that made run [handle]'s callback is gone: nothing calls it again, and the run is
/// stopped.
pub fn forget(handle: u64) {
    release(handle);
    stop(handle);
}

/// Stops run [handle]: returns at once; the run ends within ~100 ms, DONE last.
pub fn stop(handle: u64) {
    if let Some(run) = held(runs()).get(&handle).cloned() {
        run.stop.store(true, Ordering::Relaxed);
        let _ = run.tx.send(Command::Stop);
    }
}

/// The app ends run [handle] without the engine (it did not end in time after Stop or its time
/// limit): the run is stopped if it was not, and its place among [MAX_RUNS] is given back while its
/// thread goes on to its end, DONE still last. Returns how many such threads are going now, or
/// None where the run keeps its place: [MAX_ABANDONED] of them are going already, or the run has
/// ended (or was given up on before).
pub fn abandon(handle: u64) -> Option<usize> {
    let mut all = held(runs());
    let run = all.get(&handle).cloned()?;
    run.stop.store(true, Ordering::Relaxed);
    let _ = run.tx.send(Command::Stop);
    if ABANDONED.load(Ordering::Relaxed) >= MAX_ABANDONED {
        return None;
    }
    all.remove(&handle);
    run.abandoned.store(true, Ordering::Relaxed);
    Some(ABANDONED.fetch_add(1, Ordering::Relaxed) + 1)
}

/// How many runs are going (those given up on, [abandoned], are not among them).
pub fn running() -> usize {
    held(runs()).len()
}

/// How many runs the app gave up on are still going.
pub fn abandoned() -> usize {
    ABANDONED.load(Ordering::Relaxed)
}

/// Frees bytes handed to Dart by an event.
///
/// # Safety
/// [ptr] and [len] must be one pair the callback gave, freed once.
pub unsafe fn free_bytes(ptr: *mut u8, len: usize) {
    if !ptr.is_null() {
        // SAFETY: made by Box::into_raw of a boxed slice of this length.
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) });
    }
}
