//! One run of a script: a QuickJS runtime of its own with the limits set, the bridge to the app,
//! the script evaluated with top-level await, and the loop that runs its promise jobs and hands
//! the app's answers back until the script ends, fails, is stopped or runs out of time.
//!
//! Single-threaded: everything here runs on the run's own thread (mod.rs starts it). What the
//! script asks of the app leaves through [Host]; the app's answers and Stop come back through the
//! [Command] channel.

use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use rquickjs::context::EvalOptions;
use rquickjs::function::{Func, This};
use rquickjs::promise::PromiseState;
use rquickjs::{Context, Ctx, Exception, Function, Persistent, Promise, Runtime, Value, qjs};

use super::{
    Command, Language, MAX_CALL_ARGUMENT, MAX_CALL_NAME, MAX_OUTPUT, MAX_PENDING_BYTES, MAX_PENDING_CALLS, MAX_SOURCE,
    MAX_VALUE, MEMORY_LIMIT, OpenRequest, STACK_LIMIT,
};

/// How long the value a run ended with may take to be read (its toJSON and getters are the
/// script's code, run after its end): past it the run ends without a value.
const VALUE_BUDGET: Duration = Duration::from_secs(1);

/// How many ready jobs (awaits resuming) run before the run looks at Stop, the clock and the app's
/// answers again (a security review).
const JOBS_PER_TURN: u32 = 1024;

unsafe extern "C" {
    /// vendor/rquickjs-sys/quickjs/quickjs.c (a ZestSSH addition, with no binding of its own): two
    /// bytes, either of which makes every poll of the interrupt handler ask the handler once it is
    /// not zero. Both must stay valid for as long as the runtime.
    fn JS_SetZestPollFlags(rt: *mut qjs::JSRuntime, stop: *const u8, time_up: *const u8);
}

/// What a run tells the app while it runs.
pub trait Host {
    /// The script called the app: [name] with [argument] (JSON). The answer comes back as a
    /// [Command::Answer] with the same [id], or never (the run's time limit ends it).
    fn call(&mut self, id: u64, name: &str, argument: &str);

    /// A line the script printed (console.log and its kin), already capped.
    fn output(&mut self, text: &str);
}

/// How a run ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Status {
    /// The script came to its end.
    Ok,
    /// It threw, or failed to parse, or ran out of memory or stack.
    Error,
    /// The app stopped it.
    Stopped,
    /// It ran past the time the app gave it.
    Timeout,
    /// It was not run (too large, not UTF-8, a request that is not one).
    Refused,
}

/// Where in the script an error came from, as the script's author counts (from 1).
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize)]
pub struct ScriptError {
    pub name: String,
    pub message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub line: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub column: Option<u32>,
    /// The script's own frames of the stack (none of the API layer's), at most 20.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stack: Option<String>,
}

/// The end of a run, as the app gets it in the DONE event (JSON).
#[derive(Debug, Clone, serde::Serialize)]
pub struct RunResult {
    pub status: Status,
    /// The value of the script's last expression, as JSON, where it has one that JSON can say.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub value: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<ScriptError>,
    /// Calls the app had not answered when the run ended (the app lets go of what they started).
    pub unanswered: Vec<u64>,
    /// The output went past [MAX_OUTPUT] and the rest was dropped.
    pub output_cut: bool,
    /// How long the run took (ms).
    pub elapsed_ms: u64,
}

impl RunResult {
    pub fn refused(message: &str) -> Self {
        RunResult {
            status: Status::Refused,
            value: None,
            error: Some(ScriptError {
                name: "Refused".into(),
                message: message.into(),
                line: None,
                column: None,
                stack: None,
            }),
            unanswered: vec![],
            output_cut: false,
            elapsed_ms: 0,
        }
    }
}

/// The script's file name in errors and stacks.
pub const SCRIPT_FILE: &str = "script.js";

/// A TypeScript script's file name in errors and stacks (its lines and columns are its own: the
/// JavaScript that runs is the script with its types blanked out).
pub const TYPESCRIPT_FILE: &str = "script.ts";

/// The API layer's file name (the app's JavaScript over the bridge).
const API_FILE: &str = "zest.js";

/// Run-time state the native functions share with the loop (one thread, so Rc and RefCell).
#[derive(Default)]
struct Shared {
    next_call: u64,
    /// The resolve and reject functions of each call the app has not answered, and the bytes its
    /// call took on its way to the app.
    pending: HashMap<u64, (Persistent<Function<'static>>, Persistent<Function<'static>>, usize)>,
    /// Sync calls interrupted by Stop, timeout, or disconnect before the app answered them.
    sync_unanswered: Vec<u64>,
    /// The bytes of the calls waiting for an answer, together (at most [MAX_PENDING_BYTES]).
    pending_bytes: usize,
    /// Calls made since the host was last told.
    calls: Vec<(u64, String, String)>,
    /// Lines printed since the host was last told.
    lines: Vec<String>,
    output_bytes: usize,
    output_cut: bool,
    /// The engine's own getter of an Error's stack (Error.prototype.stack's, taken before the
    /// script ran): native, so reading a stack with it runs none of the script's code.
    stack_getter: Option<Persistent<Function<'static>>>,
    /// The script's file name in stacks ([SCRIPT_FILE] or [TYPESCRIPT_FILE]).
    file: &'static str,
    /// Set when the script requested a clean exit (`crt.Quit()` / `sys.exit(0)`) via uncatchable sentinel.
    clean_quit: bool,
    /// Set when the host signaled a fatal uncatchable error (e.g. session dropped mid-script).
    fatal_error: Option<ScriptError>,
}

/// How much of a wait nobody times goes by before the thread that watches the time limit looks again.
const PAUSED_LOOK: Duration = Duration::from_millis(50);

/// The run's time limit, which stands still while a call only a person ends waits for its answer
/// ([OpenRequest::untimed_calls]).
struct RunClock {
    started: Instant,
    /// When the run is out of time, in ms from [started]; u64::MAX while the limit stands still.
    limit_ms: AtomicU64,
}

impl RunClock {
    fn elapsed_ms(&self) -> u64 {
        self.started.elapsed().as_millis().min(u128::from(u64::MAX - 1)) as u64
    }

    fn is_up(&self) -> bool {
        self.elapsed_ms() >= self.limit_ms.load(Ordering::Relaxed)
    }

    /// How long is left; a day where the limit stands still.
    fn left(&self) -> Duration {
        let limit = self.limit_ms.load(Ordering::Relaxed);
        if limit == u64::MAX {
            return Duration::from_secs(24 * 60 * 60);
        }
        (self.started + Duration::from_millis(limit)).saturating_duration_since(Instant::now())
    }

    /// The limit stands still from here until what this gives back is dropped.
    fn pause(clock: &Arc<RunClock>) -> PausedClock {
        let limit = clock.limit_ms.swap(u64::MAX, Ordering::Relaxed);
        PausedClock { clock: clock.clone(), limit, since: Instant::now() }
    }
}

struct PausedClock {
    clock: Arc<RunClock>,
    limit: u64,
    since: Instant,
}

impl Drop for PausedClock {
    fn drop(&mut self) {
        let waited = self.since.elapsed().as_millis().min(u128::from(u64::MAX)) as u64;
        // Never past u64::MAX - 1, which would read as standing still.
        self.clock.limit_ms.store(self.limit.saturating_add(waited).min(u64::MAX - 1), Ordering::Relaxed);
    }
}

/// Scoped pointers to the active run's host and control channel on this script thread so
/// `__zestCallSync` can block for an answer without changing [run]'s signature. Always cleared
/// by [SyncScopeGuard] before [run_inner] returns or unwinds.
struct SyncBridgeState {
    host: *mut dyn Host,
    commands: *const Receiver<Command>,
    stop: *const AtomicBool,
    time_up: *const AtomicBool,
    clock: Arc<RunClock>,
    halted: Arc<AtomicBool>,
}

thread_local! {
    static SYNC_BRIDGE: RefCell<Option<SyncBridgeState>> = const { RefCell::new(None) };
}

struct SyncScopeGuard;

impl SyncScopeGuard {
    fn enter(
        host: &mut dyn Host,
        commands: &Receiver<Command>,
        stop: &Arc<AtomicBool>,
        time_up: &Arc<AtomicBool>,
        clock: &Arc<RunClock>,
        halted: &Arc<AtomicBool>,
    ) -> Self {
        // SAFETY: The raw pointers are erased only for the lifetime of this guard, which is
        // dropped before `run_inner` returns (including on unwind) and never leaves this thread.
        let host_ptr: *mut dyn Host = unsafe { std::mem::transmute(host as *mut dyn Host) };
        SYNC_BRIDGE.with(|cell| {
            *cell.borrow_mut() = Some(SyncBridgeState {
                host: host_ptr,
                commands: commands as *const Receiver<Command>,
                stop: Arc::as_ptr(stop),
                time_up: Arc::as_ptr(time_up),
                clock: clock.clone(),
                halted: halted.clone(),
            });
        });
        SyncScopeGuard
    }
}

impl Drop for SyncScopeGuard {
    fn drop(&mut self) {
        SYNC_BRIDGE.with(|cell| {
            *cell.borrow_mut() = None;
        });
    }
}

/// Run first, before anything else: `Error.prepareStackTrace` can be set by nobody. QuickJS-ng
/// calls it with the frames of a stack, whose getFunction gave a script the API layer's own
/// functions (the bridge's helper among them) and let it call the bridge as it was being called.
/// Gives back the engine's own getter of an Error's stack.
const LOCK: &str = r#"(function () {
  'use strict';
  Object.defineProperty(Error, 'prepareStackTrace', { value: undefined, writable: false, configurable: false });
  return Object.getOwnPropertyDescriptor(Error.prototype, 'stack').get;
})"#;

/// The console the script gets, over the native output function; written here, in Rust's
/// sources, so the app's API layer cannot change it. What it uses is taken before the script
/// runs, so a script that changes the language's own functions changes nothing here, and a line
/// longer than [MAX_OUTPUT] is cut inside the engine before it is copied out (and then said cut).
const CONSOLE: &str = r#"(function (out, max) {
  'use strict';
  const stringify = JSON.stringify, toText = String, isArray = Array.isArray, ErrorType = Error;
  const call = Function.prototype.call;
  const slice = call.bind(String.prototype.slice);
  const text = (v) => {
    if (typeof v === 'string') return v;
    if (v instanceof ErrorType) return toText(v.name) + ': ' + toText(v.message);
    try { const j = stringify(v); return j === undefined ? toText(v) : j; } catch (e) { return toText(v); }
  };
  const print = (...args) => {
    let line = '';
    for (let i = 0; i < args.length; i++) {
      if (i > 0) line += ' ';
      line += text(args[i]);
      if (line.length > max) break;
    }
    // One more than fits: the engine sees it does not, and says the output was cut.
    out(line.length > max ? slice(line, 0, max + 1) : line);
  };
  globalThis.console = Object.freeze({ log: print, info: print, warn: print, error: print, debug: print });
})"#;

/// The bridge as the API layer gets it: a call's name and argument looked at before the engine
/// copies them (a script can make a string of tens of megabytes within its memory).
const GUARD: &str = r#"(function (native, maxName, maxArgument) {
  'use strict';
  const TypeErr = TypeError, RangeErr = RangeError;
  return function (name, argument) {
    if (typeof name !== 'string' || typeof argument !== 'string') throw new TypeErr("A call's name and argument are text.");
    if (name.length > maxName) throw new RangeErr("A call's name may be " + maxName + ' characters at most.');
    if (argument.length > maxArgument) throw new RangeErr("A call's argument may be " + maxArgument + ' bytes at most.');
    return native(name, argument);
  };
})"#;

/// Runs [request]'s script to its end. Never panics on anything the script does; never waits
/// past the request's time limit (a stopped or timed-out run returns within ~100 ms).
pub fn run(request: &OpenRequest, host: &mut dyn Host, commands: &Receiver<Command>, stop: &Arc<AtomicBool>) -> RunResult {
    let started = Instant::now();
    let mut result = run_inner(request, host, commands, stop, started);
    result.elapsed_ms = started.elapsed().as_millis().min(u128::from(u64::MAX)) as u64;
    result
}

fn run_inner(
    request: &OpenRequest,
    host: &mut dyn Host,
    commands: &Receiver<Command>,
    stop: &Arc<AtomicBool>,
    started: Instant,
) -> RunResult {
    if request.source.len() > MAX_SOURCE {
        return RunResult::refused(&format!(
            "The script is {} bytes; a script may be {} bytes at most.",
            request.source.len(),
            MAX_SOURCE
        ));
    }
    let timeout = Duration::from_millis(request.timeout_ms.clamp(1, super::MAX_TIMEOUT_MS));
    let clock = Arc::new(RunClock { started, limit_ms: AtomicU64::new(timeout.as_millis() as u64) });

    // TypeScript: its types blanked out, every other byte where it was (typescript.rs). One that
    // cannot be is a syntax error at its place, as a script that does not parse is.
    let stripped;
    let (source, file) = match request.language {
        Language::JavaScript => (request.source.as_str(), SCRIPT_FILE),
        Language::TypeScript => match super::typescript::strip_types(&request.source) {
            Ok(js) => {
                stripped = js;
                (stripped.as_str(), TYPESCRIPT_FILE)
            }
            Err(e) => {
                return RunResult {
                    status: Status::Error,
                    value: None,
                    error: Some(ScriptError {
                        name: "SyntaxError".into(),
                        message: e.message,
                        line: e.line,
                        column: e.column,
                        stack: None,
                    }),
                    unanswered: vec![],
                    output_cut: false,
                    elapsed_ms: 0,
                };
            }
        },
    };

    // The run's time is up: set by a thread that sleeps until then (or until the run is over, when
    // its sender goes), and read by the engine at every poll, as Stop's flag is (below). Without it
    // the time limit is seen only when the handler is next asked, once in a hundred jumps and calls
    // however long each takes. Declared before the runtime, which reads it until it is dropped.
    let time_up = Arc::new(AtomicBool::new(false));
    let (run_over, until_over) = std::sync::mpsc::channel::<()>();
    {
        let time_up = time_up.clone();
        let clock = clock.clone();
        // (Where no thread can be started, the handler's own look at the clock still ends the run.)
        let _ = std::thread::Builder::new().name("zest-script-limit".into()).stack_size(64 << 10).spawn(move || {
            loop {
                let paused = clock.limit_ms.load(Ordering::Relaxed) == u64::MAX;
                let wait = if paused { PAUSED_LOOK } else { clock.left() };
                if until_over.recv_timeout(wait) != Err(RecvTimeoutError::Timeout) {
                    return;
                }
                if clock.is_up() {
                    time_up.store(true, Ordering::Relaxed);
                    return;
                }
            }
        });
    }
    let _run_over = run_over;

    let runtime = match Runtime::new() {
        Ok(r) => r,
        Err(e) => return internal(&format!("runtime: {e}")),
    };
    runtime.set_memory_limit(MEMORY_LIMIT);
    runtime.set_max_stack_size(STACK_LIMIT);
    let interrupt_stop = stop.clone();
    // A shorter limit for what runs after the script's end (reading the value it ended with), in
    // ms from [started]; none (u64::MAX) the rest of the time.
    let budget = Arc::new(AtomicU64::new(u64::MAX));
    let interrupt_budget = budget.clone();
    let interrupt_clock = clock.clone();
    // The script ended itself (crt.Quit) or lost its session, in whatever part of it that came
    // (an async function's, a promise job's): nothing more of it runs.
    let halted = Arc::new(AtomicBool::new(false));
    let interrupt_halted = halted.clone();
    runtime.set_interrupt_handler(Some(Box::new(move || {
        interrupt_stop.load(Ordering::Relaxed)
            || interrupt_halted.load(Ordering::Relaxed)
            || interrupt_clock.is_up()
            || started.elapsed().as_millis() as u64 >= interrupt_budget.load(Ordering::Relaxed)
    })));
    // Whether the run is over by Stop or by its time: what the script asked for meanwhile is never
    // handed to the app.
    let over = || stop.load(Ordering::Relaxed) || halted.load(Ordering::Relaxed) || clock.is_up();
    let context = match Context::full(&runtime) {
        Ok(c) => c,
        Err(e) => return internal(&format!("context: {e}")),
    };
    // Stop and the time limit are seen at the engine's very next poll: it reads these two bytes at
    // each one, and asks the handler above at once where either is set.
    context.with(|ctx| {
        // SAFETY: the runtime is this context's; both bytes outlive it ([stop] is the caller's for
        // the whole run, [time_up] was declared before the runtime and is dropped after it); a bool
        // is one byte, 0 or 1, and the engine only reads it.
        unsafe {
            JS_SetZestPollFlags(
                qjs::JS_GetRuntime(ctx.as_raw().as_ptr()),
                stop.as_ptr().cast::<u8>(),
                time_up.as_ptr().cast::<u8>(),
            );
        }
    });

    let shared = Rc::new(RefCell::new(Shared { file, ..Shared::default() }));
    let ended = |status: Status, error: Option<ScriptError>, value: Option<String>, shared: &Rc<RefCell<Shared>>| {
        let s = shared.borrow();
        let mut unanswered: Vec<u64> = s.pending.keys().copied().chain(s.sync_unanswered.iter().copied()).collect();
        unanswered.sort_unstable();
        unanswered.dedup();
        RunResult { status, value, error, unanswered, output_cut: s.output_cut, elapsed_ms: 0 }
    };
    // Why a run that ended early ended: clean quit, fatal host abort, stopped, out of time, else what the script threw.
    let classify = |error: ScriptError| -> (Status, Option<ScriptError>) {
        if shared.borrow().clean_quit {
            (Status::Ok, None)
        } else if let Some(fatal) = shared.borrow().fatal_error.clone() {
            (Status::Error, Some(fatal))
        } else if stop.load(Ordering::Relaxed) {
            (Status::Stopped, Some(ScriptError { name: "Stopped".into(), message: "The script was stopped.".into(), ..error }))
        } else if clock.is_up() {
            (
                Status::Timeout,
                Some(ScriptError {
                    name: "Timeout".into(),
                    message: format!("The script ran past its time limit ({} ms).", timeout.as_millis()),
                    ..error
                }),
            )
        } else {
            (Status::Error, Some(error))
        }
    };

    // The lock, the bridge, the console and the API layer, then the script.
    let started_script: Result<Persistent<Promise<'static>>, ScriptError> = {
        let _sync_guard = SyncScopeGuard::enter(host, commands, stop, &time_up, &clock, &halted);
        context.with(|ctx| {
            install(&ctx, &shared, &request.prelude, &request.untimed_calls)?;
            let mut options = EvalOptions::default();
            options.global = true;
            options.strict = !source.starts_with("/* __zest_non_strict__ */");
            options.promise = true;
            options.backtrace_barrier = true;
            options.filename = Some(file.into());
            let promise: Promise =
                ctx.eval_with_options(source.as_bytes(), options).map_err(|e| caught(&ctx, e, &shared))?;
            Ok(Persistent::save(&ctx, promise))
        })
    };
    let promise = match started_script {
        Ok(p) => p,
        Err(error) => {
            flush(host, &shared, over());
            let (status, error) = classify(error);
            let r = ended(status, error, None, &shared);
            release(&context, &shared);
            return r;
        }
    };

    loop {
        // The jobs that are ready (the script's awaits resuming): none once Stop or the time limit
        // has come, and at most JOBS_PER_TURN before the run looks at the app's answers and the
        // clock again. Jobs that make jobs, for ever (a promise fan-out), held this loop for good,
        // past Stop and the time limit (a security review).
        let mut jobs = 0;
        {
            let _sync_guard = SyncScopeGuard::enter(host, commands, stop, &time_up, &clock, &halted);
            while jobs < JOBS_PER_TURN && !over() {
                match runtime.execute_pending_job() {
                    Ok(true) => jobs += 1,
                    Ok(false) => break,
                    // A job that threw: its promise is rejected and the loop below sees it.
                    Err(_) => jobs += 1,
                }
            }
        }
        // Calls made before Stop or the time limit, while the script was busy, are not handed over
        // once the run is over: they stay unanswered.
        flush(host, &shared, over());

        let state = context.with(|ctx| match promise.clone().restore(&ctx) {
            Ok(p) => match p.state() {
                PromiseState::Pending => None,
                PromiseState::Resolved => {
                    // (In whole ms, as the interrupt handler counts it.)
                    let until = (started.elapsed() + VALUE_BUDGET).as_millis() as u64;
                    budget.store(until, Ordering::Relaxed);
                    let value = completion(&ctx, &p);
                    budget.store(u64::MAX, Ordering::Relaxed);
                    if value.is_none() && started.elapsed().as_millis() as u64 >= until {
                        Some(Err(ScriptError {
                            name: "ValueUnread".into(),
                            message: format!(
                                "The value the script ended with took more than {} ms to read (its toJSON or a \
                                 getter ran on): the run ended without it.",
                                VALUE_BUDGET.as_millis()
                            ),
                            line: None,
                            column: None,
                            stack: None,
                        }))
                    } else {
                        Some(Ok(value))
                    }
                }
                PromiseState::Rejected => Some(Err(rejection(&ctx, &p, &shared))),
            },
            Err(e) => Some(Err(ScriptError {
                name: "InternalError".into(),
                message: format!("{e}"),
                line: None,
                column: None,
                stack: None,
            })),
        });
        match state {
            // A script that came to its end after Stop or past its time (in a native call that
            // took long, or in its value's toJSON) is said to have been stopped or out of time.
            Some(Ok(_)) if over() => {
                drop(promise);
                let (status, error) = classify(ScriptError {
                    name: String::new(),
                    message: String::new(),
                    line: None,
                    column: None,
                    stack: None,
                });
                let r = ended(status, error, None, &shared);
                release(&context, &shared);
                return r;
            }
            Some(Ok(value)) => {
                drop(promise);
                let r = ended(Status::Ok, None, value, &shared);
                release(&context, &shared);
                return r;
            }
            Some(Err(error)) => {
                drop(promise);
                let (status, error) = classify(error);
                let r = ended(status, error, None, &shared);
                release(&context, &shared);
                return r;
            }
            None => {}
        }

        if over() {
            drop(promise);
            let (status, error) = classify(ScriptError {
                name: String::new(),
                message: String::new(),
                line: None,
                column: None,
                stack: None,
            });
            let r = ended(status, error, None, &shared);
            release(&context, &shared);
            return r;
        }

        if shared.borrow().pending.is_empty() && !runtime.is_job_pending() {
            // Nothing can settle the script's promise any more: it waits on a promise nobody
            // settles. Said, never waited out.
            drop(promise);
            let r = ended(
                Status::Error,
                Some(ScriptError {
                    name: "Deadlock".into(),
                    message: "The script waits for a promise that nothing will settle.".into(),
                    line: None,
                    column: None,
                    stack: None,
                }),
                None,
                &shared,
            );
            release(&context, &shared);
            return r;
        }

        // Wait for the app's answer, Stop, or the time limit, looking again at least every 10 ms; not
        // at all where jobs are still ready (the turn's JOBS_PER_TURN were run).
        let wait = if runtime.is_job_pending() {
            Duration::ZERO
        } else {
            clock.left().min(Duration::from_millis(10))
        };
        match commands.recv_timeout(wait) {
            Ok(Command::Answer { id, ok, json }) => {
                context.with(|ctx| answer(&ctx, &shared, id, ok, &json));
                // Any others that came meanwhile, before the jobs run.
                while let Ok(c) = commands.try_recv() {
                    if let Command::Answer { id, ok, json } = c {
                        context.with(|ctx| answer(&ctx, &shared, id, ok, &json));
                    }
                }
            }
            Ok(Command::Stop) | Err(RecvTimeoutError::Timeout) => {}
            // The app let go of the run (its handle closed): as a stop.
            Err(RecvTimeoutError::Disconnected) => stop.store(true, Ordering::Relaxed),
        }
    }
}

/// An error of our own, before the script could start.
fn internal(message: &str) -> RunResult {
    RunResult {
        status: Status::Error,
        value: None,
        error: Some(ScriptError {
            name: "InternalError".into(),
            message: message.into(),
            line: None,
            column: None,
            stack: None,
        }),
        unanswered: vec![],
        output_cut: false,
        elapsed_ms: 0,
    }
}

/// The bytes [text] takes as a JSON string, its quotes and escapes counted (how a call's name and
/// argument reach the app: mod.rs CallbackHost).
pub(crate) fn json_string_len(text: &str) -> usize {
    2 + text
        .bytes()
        .map(|b| match b {
            b'"' | b'\\' | b'\n' | b'\r' | b'\t' | 0x08 | 0x0c => 2,
            0..=0x1f => 6,
            _ => 1,
        })
        .sum::<usize>()
}

/// The native functions (never on the global object), the console and the API layer.
fn install<'js>(
    ctx: &Ctx<'js>,
    shared: &Rc<RefCell<Shared>>,
    prelude: &str,
    untimed_calls: &[String],
) -> Result<(), ScriptError> {
    // Before anything else runs (the app's layer, then the script).
    let lock: Function = ctx.eval(LOCK).map_err(|e| caught(ctx, e, shared))?;
    let stack_getter: Function = lock.call(()).map_err(|e| caught(ctx, e, shared))?;
    shared.borrow_mut().stack_getter = Some(Persistent::save(ctx, stack_getter));

    let call_shared = shared.clone();
    let call = Func::from(move |ctx: Ctx<'js>, name: String, argument: String| -> rquickjs::Result<Promise<'js>> {
        let mut s = call_shared.borrow_mut();
        if s.pending.len() >= MAX_PENDING_CALLS {
            return Err(Exception::throw_range(
                &ctx,
                &format!("Too many calls waiting for an answer (at most {MAX_PENDING_CALLS}): await them."),
            ));
        }
        if name.len() > MAX_CALL_NAME {
            return Err(Exception::throw_range(&ctx, &format!("A call's name may be {MAX_CALL_NAME} bytes at most.")));
        }
        // As it reaches the app: the name and the argument each a JSON string, their escapes
        // counted (a control character is six bytes there).
        let bytes = json_string_len(&name) + json_string_len(&argument) + 24;
        if bytes > MAX_CALL_ARGUMENT {
            return Err(Exception::throw_range(
                &ctx,
                &format!("A call's argument may be {MAX_CALL_ARGUMENT} bytes at most, as the app gets it."),
            ));
        }
        if s.pending_bytes + bytes > MAX_PENDING_BYTES {
            return Err(Exception::throw_range(
                &ctx,
                &format!("The calls waiting for an answer may be {MAX_PENDING_BYTES} bytes together at most: await them."),
            ));
        }
        let (promise, resolve, reject) = ctx.promise()?;
        s.next_call += 1;
        let id = s.next_call;
        s.pending.insert(id, (Persistent::save(&ctx, resolve), Persistent::save(&ctx, reject), bytes));
        s.pending_bytes += bytes;
        s.calls.push((id, name, argument));
        Ok(promise)
    });
    let sync_shared = shared.clone();
    let untimed_calls = untimed_calls.to_vec();
    let call_sync = Func::from(move |ctx: Ctx<'js>, name: String, argument: String| -> rquickjs::Result<Value<'js>> {
        if name.len() > MAX_CALL_NAME {
            return Err(Exception::throw_range(&ctx, &format!("A call's name may be {MAX_CALL_NAME} bytes at most.")));
        }
        let bytes = json_string_len(&name) + json_string_len(&argument) + 24;
        if bytes > MAX_CALL_ARGUMENT {
            return Err(Exception::throw_range(
                &ctx,
                &format!("A call's argument may be {MAX_CALL_ARGUMENT} bytes at most, as the app gets it."),
            ));
        }
        let (host_ptr, commands_ptr, stop_ptr, time_up_ptr, clock, halted) = SYNC_BRIDGE.with(|cell| {
            let b = cell.borrow();
            b.as_ref().map(|s| (s.host, s.commands, s.stop, s.time_up, s.clock.clone(), s.halted.clone()))
        }).ok_or_else(|| Exception::throw_internal(&ctx, "Sync call is not available outside an active run."))?;

        // SAFETY: SyncScopeGuard guarantees all pointers remain valid for the entire duration of
        // this synchronous callback on this single script thread.
        let (host, commands, stop, time_up) = unsafe { (&mut *host_ptr, &*commands_ptr, &*stop_ptr, &*time_up_ptr) };

        if stop.load(Ordering::Relaxed) {
            return Err(throw_uncatchable(&ctx, "The script was stopped."));
        }
        if halted.load(Ordering::Relaxed) {
            return Err(throw_uncatchable(&ctx, "The script has ended."));
        }
        if clock.is_up() {
            time_up.store(true, Ordering::Relaxed);
            return Err(throw_uncatchable(&ctx, "The script ran past its time limit."));
        }

        let id = {
            let mut s = sync_shared.borrow_mut();
            if s.pending.len() >= MAX_PENDING_CALLS {
                return Err(Exception::throw_range(
                    &ctx,
                    &format!("Too many calls waiting for an answer (at most {MAX_PENDING_CALLS}): await them."),
                ));
            }
            if s.pending_bytes + bytes > MAX_PENDING_BYTES {
                return Err(Exception::throw_range(
                    &ctx,
                    &format!("The calls waiting for an answer may be {MAX_PENDING_BYTES} bytes together at most: await them."),
                ));
            }
            s.next_call += 1;
            s.next_call
        };

        // Flush any buffered output and earlier async calls before issuing the blocking call.
        flush(host, &sync_shared, false);
        // A dialog waits for a person: the run's time limit stands still meanwhile.
        let _paused = untimed_calls.contains(&name).then(|| RunClock::pause(&clock));
        host.call(id, &name, &argument);

        loop {
            if stop.load(Ordering::Relaxed) {
                sync_shared.borrow_mut().sync_unanswered.push(id);
                return Err(throw_uncatchable(&ctx, "The script was stopped."));
            }
            if clock.is_up() {
                time_up.store(true, Ordering::Relaxed);
                sync_shared.borrow_mut().sync_unanswered.push(id);
                return Err(throw_uncatchable(&ctx, "The script ran past its time limit."));
            }
            let wait = clock.left().min(Duration::from_millis(20));
            match commands.recv_timeout(wait) {
                Ok(Command::Answer { id: reply_id, ok, json }) => {
                    if reply_id == id {
                        if ok {
                            return parse_ok_value(&ctx, &json);
                        }
                        if let Ok(parsed) = serde_json::from_str::<serde_json::Value>(&json) {
                            let code = parsed.get("code").and_then(|v| v.as_str()).unwrap_or("");
                            let msg = parsed.get("message").and_then(|v| v.as_str()).unwrap_or("");
                            if code == "__zest_clean_quit" {
                                sync_shared.borrow_mut().clean_quit = true;
                                halted.store(true, Ordering::Relaxed);
                                time_up.store(true, Ordering::Relaxed);
                                return Err(throw_uncatchable(&ctx, if msg.is_empty() { "Script exited cleanly." } else { msg }));
                            }
                            if code == "__zest_session_lost" {
                                sync_shared.borrow_mut().fatal_error = Some(ScriptError {
                                    name: "SessionDisconnected".into(),
                                    message: if msg.is_empty() { "The session disconnected.".into() } else { msg.into() },
                                    line: None,
                                    column: None,
                                    stack: None,
                                });
                                halted.store(true, Ordering::Relaxed);
                                time_up.store(true, Ordering::Relaxed);
                                return Err(throw_uncatchable(&ctx, if msg.is_empty() { "The session disconnected." } else { msg }));
                            }
                        }
                        let err = build_zest_error(&ctx, &json)?;
                        return Err(ctx.throw(err.into_value()));
                    }
                    // Late or unrelated answer: route to any waiting async promise, else discard.
                    answer(&ctx, &sync_shared, reply_id, ok, &json);
                }
                Ok(Command::Stop) => {
                    stop.store(true, Ordering::Relaxed);
                    sync_shared.borrow_mut().sync_unanswered.push(id);
                    return Err(throw_uncatchable(&ctx, "The script was stopped."));
                }
                Err(RecvTimeoutError::Disconnected) => {
                    stop.store(true, Ordering::Relaxed);
                    sync_shared.borrow_mut().sync_unanswered.push(id);
                    return Err(throw_uncatchable(&ctx, "The script was stopped."));
                }
                Err(RecvTimeoutError::Timeout) => {}
            }
        }
    });

    let out_shared = shared.clone();
    let out = Func::from(move |text: String| {
        let mut s = out_shared.borrow_mut();
        if s.output_cut {
            return;
        }
        if s.output_bytes + text.len() > MAX_OUTPUT {
            s.output_cut = true;
            s.lines.push(format!("[the rest of the output was cut: a run prints {MAX_OUTPUT} bytes at most]"));
            return;
        }
        s.output_bytes += text.len() + 1;
        s.lines.push(text);
    });

    let console: Function = ctx.eval(CONSOLE).map_err(|e| caught(ctx, e, shared))?;
    console.call::<_, ()>((out, MAX_OUTPUT)).map_err(|e| caught(ctx, e, shared))?;

    // The bridge behind its guard, which looks at a call's size before the engine copies it.
    let guard: Function = ctx.eval(GUARD).map_err(|e| caught(ctx, e, shared))?;
    let bridge: Function = guard.call((call, MAX_CALL_NAME, MAX_CALL_ARGUMENT)).map_err(|e| caught(ctx, e, shared))?;
    let sync_bridge: Function = guard.call((call_sync, MAX_CALL_NAME, MAX_CALL_ARGUMENT)).map_err(|e| caught(ctx, e, shared))?;

    // The API layer: a function of the bridges, so neither bridge is ever a global.
    let mut options = EvalOptions::default();
    options.global = true;
    options.strict = true;
    options.filename = Some(API_FILE.into());
    let layer: Function = ctx
        .eval_with_options(format!("(function (__zestCall, __zestCallSync) {{\n{prelude}\n}})"), options)
        .map_err(|e| caught(ctx, e, shared))?;
    layer.call::<_, ()>((bridge, sync_bridge)).map_err(|e| caught(ctx, e, shared))?;
    Ok(())
}

/// Hands what the script asked and printed to the host; once the run is [over] (Stop, or past its
/// time), its calls are not handed over and stay unanswered.
fn flush(host: &mut dyn Host, shared: &Rc<RefCell<Shared>>, over: bool) {
    let (calls, lines) = {
        let mut s = shared.borrow_mut();
        (std::mem::take(&mut s.calls), std::mem::take(&mut s.lines))
    };
    for line in &lines {
        host.output(line);
    }
    if over {
        return;
    }
    for (id, name, argument) in &calls {
        host.call(*id, name, argument);
    }
}

/// Throws a QuickJS uncatchable error so neither JS `catch`/`finally`, JScript `catch`, nor
/// compiled Python `except:` can intercept Stop or the run's overall time limit.
fn throw_uncatchable<'js>(ctx: &Ctx<'js>, message: &str) -> rquickjs::Error {
    if let Ok(exc) = Exception::from_message(ctx.clone(), message) {
        let val = exc.into_value();
        // SAFETY: `ctx` is active on this thread and `val` is a valid JSValue owned here.
        unsafe { qjs::JS_SetUncatchableError(ctx.as_raw().as_ptr(), val.as_raw()) };
        return ctx.throw(val);
    }
    Exception::throw_message(ctx, message)
}
/// Parses a successful host answer JSON into a QuickJS [Value].
fn parse_ok_value<'js>(ctx: &Ctx<'js>, json: &str) -> rquickjs::Result<Value<'js>> {
    if json.trim().is_empty() {
        Ok(Value::new_undefined(ctx.clone()))
    } else if json.len() > MAX_VALUE {
        Err(Exception::throw_range(ctx, &format!("The app's answer was over {MAX_VALUE} bytes.")))
    } else {
        match ctx.json_parse(json) {
            Ok(v) => Ok(v),
            Err(rquickjs::Error::Exception) => Err(rquickjs::Error::Exception),
            Err(_) => Err(Exception::throw_message(ctx, "The app's answer is not JSON.")),
        }
    }
}

/// Builds a `ZestError` JS object from a host error JSON payload.
fn build_zest_error<'js>(ctx: &Ctx<'js>, json: &str) -> rquickjs::Result<rquickjs::Object<'js>> {
    let (message, code, zs_code) = match serde_json::from_str::<serde_json::Value>(json) {
        Ok(serde_json::Value::Object(o)) => (
            o.get("message").and_then(|m| m.as_str()).unwrap_or("The call failed.").to_string(),
            o.get("code").and_then(|c| c.as_str()).map(str::to_string),
            // The app's own ZS code for the situation, where it has one: "ZS-" and four digits.
            o.get("zsCode")
                .and_then(|c| c.as_str())
                .filter(|c| c.len() == 7 && c.starts_with("ZS-") && c[3..].bytes().all(|b| b.is_ascii_digit()))
                .map(str::to_string),
        ),
        _ => ("The call failed.".to_string(), None, None),
    };
    let e = Exception::from_message(ctx.clone(), &message)?;
    let o = e.into_object();
    let _ = o.set("name", "ZestError");
    if let Some(code) = code {
        let _ = o.set("code", code);
    }
    if let Some(zs_code) = zs_code {
        let _ = o.set("zsCode", zs_code);
    }
    Ok(o)
}

/// Settles the promise of call [id] with the app's answer: its value (JSON) where [ok], else an
/// Error (the JSON's message, its code). An answer for no call waiting (late, twice) is dropped.
fn answer<'js>(ctx: &Ctx<'js>, shared: &Rc<RefCell<Shared>>, id: u64, ok: bool, json: &str) {
    let Some((resolve, reject)) = ({
        let mut s = shared.borrow_mut();
        s.pending.remove(&id).map(|(resolve, reject, bytes)| {
            s.pending_bytes -= bytes;
            (resolve, reject)
        })
    }) else {
        return;
    };
    let (Ok(resolve), Ok(reject)) = (resolve.restore(ctx), reject.restore(ctx)) else { return };
    if ok {
        match parse_ok_value(ctx, json) {
            Ok(v) => {
                let _ = resolve.call::<_, ()>((v,));
            }
            Err(rquickjs::Error::Exception) => {
                let e = ctx.catch();
                let _ = reject.call::<_, ()>((e,));
            }
            Err(_) => {
                if let Ok(e) = Exception::from_message(ctx.clone(), "The app's answer is not JSON.") {
                    let _ = reject.call::<_, ()>((e,));
                }
            }
        }
    } else {
        match build_zest_error(ctx, json) {
            Ok(o) => {
                let _ = reject.call::<_, ()>((o,));
            }
            Err(_) => {
                let e = ctx.catch();
                let _ = reject.call::<_, ()>((e,));
            }
        }
    }
}

/// The value of the script's last expression (a top-level-await evaluation resolves to
/// `{ value }`), as JSON, where JSON can say it and it is not too long.
fn completion<'js>(ctx: &Ctx<'js>, promise: &Promise<'js>) -> Option<String> {
    let resolved: Value = promise.result::<Value>()?.ok()?;
    let value: Value = resolved.as_object()?.get("value").ok()?;
    if value.is_undefined() {
        return None;
    }
    let text = ctx.json_stringify(value).ok()??.to_string().ok()?;
    (text.len() <= MAX_VALUE).then_some(text)
}

/// What a rejected script promise was rejected with.
fn rejection<'js>(ctx: &Ctx<'js>, promise: &Promise<'js>, shared: &Rc<RefCell<Shared>>) -> ScriptError {
    match promise.result::<Value>() {
        Some(Err(rquickjs::Error::Exception)) => describe(ctx, ctx.catch(), shared),
        Some(Err(e)) => ScriptError { name: "InternalError".into(), message: format!("{e}"), line: None, column: None, stack: None },
        Some(Ok(v)) => describe(ctx, v, shared),
        None => ScriptError { name: "InternalError".into(), message: "pending".into(), line: None, column: None, stack: None },
    }
}

/// The error an rquickjs call returned, with the script's exception where it threw one.
fn caught<'js>(ctx: &Ctx<'js>, error: rquickjs::Error, shared: &Rc<RefCell<Shared>>) -> ScriptError {
    match error {
        rquickjs::Error::Exception => describe(ctx, ctx.catch(), shared),
        rquickjs::Error::Allocation => ScriptError {
            name: "InternalError".into(),
            message: "out of memory".into(),
            line: None,
            column: None,
            stack: None,
        },
        other => ScriptError { name: "InternalError".into(), message: format!("{other}"), line: None, column: None, stack: None },
    }
}

/// A thrown value as the app shows it: an Error's name, message and the script's place in it;
/// anything else as text. Read without running any of the script's code (it may be over: Stop,
/// its time): only data properties are read, never a getter, never through a Proxy, and an Error's
/// stack with the engine's own getter.
fn describe<'js>(ctx: &Ctx<'js>, thrown: Value<'js>, shared: &Rc<RefCell<Shared>>) -> ScriptError {
    // The run ends with this value. Once Stop or the time limit has set its flag, every poll asks
    // the handler, which says to stop: the engine's own stack getter, called through the engine's
    // call path (which polls), would be interrupted before it read anything. The flags are let go
    // of, so it is asked only once in JS_INTERRUPT_COUNTER_INIT polls again, which still ends a
    // read that runs on.
    // SAFETY: the runtime is this context's; null is "no flag" (JS_SetZestPollFlags).
    unsafe { JS_SetZestPollFlags(qjs::JS_GetRuntime(ctx.as_raw().as_ptr()), std::ptr::null(), std::ptr::null()) };
    if thrown.is_object() {
        let name = data_string_in_chain(ctx, &thrown, "name").unwrap_or_else(|| "Error".into());
        let message = own_data_string(ctx, &thrown, "message");
        let stack = own_data_string(ctx, &thrown, "stack").or_else(|| engine_stack(ctx, &thrown, shared)).unwrap_or_default();
        if message.is_none() && stack.is_empty() {
            return ScriptError {
                name: "Error".into(),
                message: "A value that is not an Error was thrown.".into(),
                line: None,
                column: None,
                stack: None,
            };
        }
        let file = shared.borrow().file;
        let (line, column) = position(&stack, file);
        let own: Vec<&str> = stack.lines().filter(|l| l.contains(file)).take(20).collect();
        return ScriptError {
            name: cap(&name, 200),
            message: cap(&message.unwrap_or_default(), 4000),
            line,
            column,
            stack: (!own.is_empty()).then(|| own.join("\n")),
        };
    }
    // A string, a number, true, null...: made text by the engine alone (no object, no code).
    let text = if thrown.is_string() {
        thrown.as_string().and_then(|s| s.to_string().ok()).unwrap_or_default()
    } else {
        thrown.get::<rquickjs::Coerced<String>>().map(|c| c.0).unwrap_or_else(|_| "a value".into())
    };
    ScriptError { name: "Error".into(), message: cap(&text, 4000), line: None, column: None, stack: None }
}

/// [object]'s own property [name] where it is a data property holding a string: never a getter's
/// value, never asked of a Proxy (whose traps are the script's code).
fn own_data_string<'js>(ctx: &Ctx<'js>, object: &Value<'js>, name: &str) -> Option<String> {
    if !object.is_object() {
        return None;
    }
    let raw = ctx.as_raw().as_ptr();
    // SAFETY: [raw] is this context's; the atom is freed once looked up; every value the
    // descriptor holds is owned by a Value made from it here, which frees it when dropped.
    unsafe {
        if qjs::JS_IsProxy(object.as_raw()) {
            return None;
        }
        let atom = qjs::JS_NewAtomLen(raw, name.as_ptr().cast(), name.len() as _);
        let mut desc = std::mem::MaybeUninit::<qjs::JSPropertyDescriptor>::uninit();
        let found = qjs::JS_GetOwnProperty(raw, desc.as_mut_ptr(), object.as_raw(), atom);
        qjs::JS_FreeAtom(raw, atom);
        if found < 0 {
            let _ = ctx.catch();
            return None;
        }
        if found == 0 {
            return None;
        }
        let desc = desc.assume_init();
        let value = Value::from_raw(ctx.clone(), desc.value);
        let _getter = Value::from_raw(ctx.clone(), desc.getter);
        let _setter = Value::from_raw(ctx.clone(), desc.setter);
        if desc.flags & qjs::JS_PROP_GETSET as i32 != 0 {
            return None;
        }
        value.as_string().and_then(|s| s.to_string().ok())
    }
}

/// [name] as a data property of [object] or of what it inherits from (an Error's name is its
/// prototype's), up to where a getter, a Proxy or the end of the chain is.
fn data_string_in_chain<'js>(ctx: &Ctx<'js>, object: &Value<'js>, name: &str) -> Option<String> {
    let mut current = object.clone();
    for _ in 0..32 {
        if let Some(found) = own_data_string(ctx, &current, name) {
            return Some(found);
        }
        // SAFETY: an object that is no Proxy (looked at first) gives its prototype without running
        // any code; the new reference is owned by the Value.
        let next = unsafe {
            if !current.is_object() || qjs::JS_IsProxy(current.as_raw()) {
                return None;
            }
            Value::from_raw(ctx.clone(), qjs::JS_GetPrototype(ctx.as_raw().as_ptr(), current.as_raw()))
        };
        if !next.is_object() {
            return None;
        }
        current = next;
    }
    None
}

/// An Error's stack as the engine keeps it, read with the engine's own getter (taken before the
/// script ran).
fn engine_stack<'js>(ctx: &Ctx<'js>, object: &Value<'js>, shared: &Rc<RefCell<Shared>>) -> Option<String> {
    let getter = shared.borrow().stack_getter.clone()?.restore(ctx).ok()?;
    let value: Value = getter.call((This(object.clone()),)).ok()?;
    value.as_string().and_then(|s| s.to_string().ok())
}

/// The first place in [stack] that is the script's own, in [file] ("script.js:3:5").
fn position(stack: &str, file: &str) -> (Option<u32>, Option<u32>) {
    for line in stack.lines() {
        if let Some(at) = line.find(file) {
            let rest = &line[at + file.len()..];
            let mut parts = rest.trim_start_matches(':').split(|c: char| !c.is_ascii_digit());
            let line_no = parts.next().and_then(|p| p.parse().ok());
            let column = parts.next().and_then(|p| p.parse().ok());
            if line_no.is_some() {
                return (line_no, column);
            }
        }
    }
    (None, None)
}

fn cap(text: &str, max: usize) -> String {
    if text.len() <= max {
        return text.to_string();
    }
    let mut end = max;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}...", &text[..end])
}

/// Lets go of every handle into the runtime before it is dropped (rquickjs wants them gone first).
fn release(context: &Context, shared: &Rc<RefCell<Shared>>) {
    context.with(|_ctx| {
        let mut s = shared.borrow_mut();
        s.pending.clear();
        s.pending_bytes = 0;
        s.calls.clear();
        s.stack_getter = None;
    });
}
