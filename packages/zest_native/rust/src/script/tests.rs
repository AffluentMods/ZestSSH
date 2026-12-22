//! The engine's limits, its bridge with a fake host, errors with their place, Unicode, sizes and
//! two runs at once (cargo test --features script).

use super::engine::{self, Host, RunResult, Status};
use super::*;
use std::sync::mpsc::Sender;
use std::time::{Duration, Instant};

/// The API layer the tests give: two calls over the bridge, as the app's generated one does.
pub(super) const PRELUDE: &str = r#"const call = __zestCall;
globalThis.zest = Object.freeze({
  echo: (value) => call('echo', JSON.stringify(value === undefined ? null : value)),
  wait: () => call('wait', '{}'),
});"#;

/// A fake app: answers each call with [answer] (None: never answers), keeps what it was told.
struct FakeHost {
    tx: Sender<Command>,
    answer: Box<dyn FnMut(&str, &str) -> Option<(bool, String)> + Send>,
    calls: Vec<(u64, String, String)>,
    output: Vec<String>,
}

impl Host for FakeHost {
    fn call(&mut self, id: u64, name: &str, argument: &str) {
        self.calls.push((id, name.to_string(), argument.to_string()));
        if let Some((ok, json)) = (self.answer)(name, argument) {
            let _ = self.tx.send(Command::Answer { id, ok, json });
        }
    }

    fn output(&mut self, text: &str) {
        self.output.push(text.to_string());
    }
}

pub(super) struct Ran {
    pub(super) result: RunResult,
    pub(super) calls: Vec<(u64, String, String)>,
    pub(super) output: Vec<String>,
}

/// Runs [source] on a thread of its own (as the app's runs are), the fake answering with [answer];
/// [stop_after] sets the run's stop flag from outside after that long.
fn run_with(
    source: &str,
    timeout_ms: u64,
    answer: impl FnMut(&str, &str) -> Option<(bool, String)> + Send + 'static,
    stop_after: Option<Duration>,
) -> Ran {
    run_layer(source, PRELUDE, timeout_ms, answer, stop_after)
}

/// As [run_with], with [prelude] as the API layer.
fn run_layer(
    source: &str,
    prelude: &str,
    timeout_ms: u64,
    answer: impl FnMut(&str, &str) -> Option<(bool, String)> + Send + 'static,
    stop_after: Option<Duration>,
) -> Ran {
    run_in(Language::JavaScript, source, prelude, timeout_ms, answer, stop_after)
}

/// As [run_layer], the script in [language].
pub(super) fn run_in(
    language: Language,
    source: &str,
    prelude: &str,
    timeout_ms: u64,
    answer: impl FnMut(&str, &str) -> Option<(bool, String)> + Send + 'static,
    stop_after: Option<Duration>,
) -> Ran {
    let request = OpenRequest { source: source.to_string(), language, prelude: prelude.to_string(), timeout_ms, untimed_calls: vec!["ask".into()] };
    let (tx, rx) = channel();
    let stop = Arc::new(AtomicBool::new(false));
    if let Some(after) = stop_after {
        let (stop, tx) = (stop.clone(), tx.clone());
        std::thread::spawn(move || {
            std::thread::sleep(after);
            stop.store(true, Ordering::Relaxed);
            let _ = tx.send(Command::Stop);
        });
    }
    let handle = std::thread::Builder::new()
        .stack_size(THREAD_STACK)
        .spawn(move || {
            let mut host = FakeHost { tx, answer: Box::new(answer), calls: vec![], output: vec![] };
            let result = engine::run(&request, &mut host, &rx, &stop);
            Ran { result, calls: host.calls, output: host.output }
        })
        .unwrap();
    handle.join().unwrap()
}

fn run(source: &str) -> Ran {
    run_with(source, 10_000, |_, argument| Some((true, argument.to_string())), None)
}

#[test]
fn a_script_ends_with_its_last_value() {
    let r = run("const a = [1, 2, 3];\na.map((n) => n * 2).reduce((x, y) => x + y)");
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("12"));
    assert!(r.result.unanswered.is_empty());
}

#[test]
fn the_bridge_hands_a_call_to_the_app_and_its_answer_back() {
    let r = run("const back = await zest.echo({ host: 'web-01', n: 2 });\nback.host + ':' + back.n");
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("\"web-01:2\""));
    assert_eq!(r.calls.len(), 1);
    assert_eq!(r.calls[0].1, "echo");
    assert_eq!(serde_json::from_str::<serde_json::Value>(&r.calls[0].2).unwrap(), serde_json::json!({"host": "web-01", "n": 2}));
}

#[test]
fn calls_in_parallel_each_get_their_own_answer() {
    let r = run("const all = await Promise.all([1, 2, 3, 4].map((n) => zest.echo(n)));\nall.join(',')");
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("\"1,2,3,4\""));
    assert_eq!(r.calls.iter().map(|c| c.0).collect::<Vec<_>>(), vec![1, 2, 3, 4]);
}

#[test]
fn an_error_answer_rejects_with_its_message_and_code() {
    let r = run_with(
        "try {\n  await zest.echo('x');\n} catch (e) {\n  [e.name, e.message, e.code].join('|')\n}",
        10_000,
        |_, _| Some((false, r#"{"message":"no such host","code":"not_found"}"#.into())),
        None,
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("\"ZestError|no such host|not_found\""));
}

#[test]
fn an_error_answer_carries_the_apps_zs_code_and_nothing_else_in_its_place() {
    // The app's code for the situation (5.0, step 3): "ZS-" and four digits, as the app writes
    // them; anything else in the field is left out, never set on the error.
    for (zs, seen) in [
        (r#""ZS-1602""#, "ZS-1602"),
        (r#""ZS-16021""#, "none"),
        (r#""zs-1602""#, "none"),
        (r#""ZS-16a2""#, "none"),
        (r#"1602"#, "none"),
        (r#"{"toString":1}"#, "none"),
    ] {
        let answer = format!(r#"{{"message":"could not connect","code":"connect_failed","zsCode":{zs}}}"#);
        let r = run_with(
            "try {\n  await zest.echo('x');\n} catch (e) {\n  [e.code, 'zsCode' in e ? e.zsCode : 'none'].join('|')\n}",
            10_000,
            move |_, _| Some((false, answer.clone())),
            None,
        );
        assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
        assert_eq!(r.result.value.as_deref(), Some(format!("\"connect_failed|{seen}\"").as_str()), "{zs}");
    }
}

#[test]
fn an_answer_that_is_not_json_rejects_the_call_and_nothing_breaks() {
    for bad in ["{", "\u{0}", "[1,", "nul", "\"\\uD800\"", "1e999999", &"[".repeat(100_000)] {
        let text = bad.to_string();
        let r = run_with(
            "try { await zest.echo(1); 'resolved' } catch (e) { e.name }",
            10_000,
            move |_, _| Some((true, text.clone())),
            None,
        );
        assert_eq!(r.result.status, Status::Ok, "{bad:?}: {:?}", r.result.error);
        assert!(r.result.value.is_some(), "{bad:?}");
    }
}

#[test]
fn a_throw_says_its_name_message_line_and_column() {
    let r = run("const a = 1;\n\nfunction go() {\n  throw new TypeError('boom ✓');\n}\ngo();");
    assert_eq!(r.result.status, Status::Error);
    let e = r.result.error.unwrap();
    assert_eq!(e.name, "TypeError");
    assert_eq!(e.message, "boom ✓");
    assert_eq!(e.line, Some(4));
    assert!(e.column.is_some_and(|c| c > 0), "{e:?}");
    assert!(e.stack.unwrap().contains("script.js:4"));
}

#[test]
fn a_syntax_error_says_where() {
    let r = run("const ok = 1;\nlet broken = ;\n");
    assert_eq!(r.result.status, Status::Error);
    let e = r.result.error.unwrap();
    assert_eq!(e.name, "SyntaxError");
    assert_eq!(e.line, Some(2), "{e:?}");
}

#[test]
fn a_thrown_value_that_is_no_error_is_said_as_text() {
    let r = run("throw 'plain words'");
    assert_eq!(r.result.status, Status::Error);
    assert_eq!(r.result.error.unwrap().message, "plain words");
}

#[test]
fn stop_ends_an_endless_loop_within_100_ms() {
    for source in ["while (true) {}", "for (;;) { try { while (true) {} } catch (e) {} }", "let i = 0;\nwhile (true) { i++; }"] {
        let t = Instant::now();
        let r = run_with(source, 60_000, |_, _| None, Some(Duration::from_millis(50)));
        let took = t.elapsed();
        assert_eq!(r.result.status, Status::Stopped, "{source}");
        assert!(took < Duration::from_millis(150), "{source}: stopped after {took:?}");
    }
}

#[test]
fn a_stopped_run_says_where_it_was() {
    // QuickJS places an interrupted frame at the start of its function: the top level's is 1:1, a
    // function's is the function's own line, and the stack names each function the script was in.
    let r = run_with("let n = 0;\nwhile (true) {\n  n++;\n}", 60_000, |_, _| None, Some(Duration::from_millis(30)));
    assert_eq!(r.result.status, Status::Stopped);
    let e = r.result.error.unwrap();
    assert_eq!((e.line, e.column), (Some(1), Some(1)), "{e:?}");
    let r = run_with(
        "const a = 1;\n\nfunction spin() {\n  let n = 0;\n  while (true) { n++; }\n}\nspin();",
        60_000,
        |_, _| None,
        Some(Duration::from_millis(30)),
    );
    assert_eq!(r.result.status, Status::Stopped);
    let e = r.result.error.unwrap();
    assert!(e.line.is_some_and(|l| (3..=5).contains(&l)), "{e:?}");
    assert!(e.stack.as_deref().unwrap_or("").contains("spin"), "{e:?}");
}

#[test]
fn stop_ends_a_run_that_waits_for_the_app() {
    let t = Instant::now();
    let r = run_with("await zest.wait();", 60_000, |_, _| None, Some(Duration::from_millis(50)));
    assert_eq!(r.result.status, Status::Stopped);
    assert!(t.elapsed() < Duration::from_millis(150));
    assert_eq!(r.result.unanswered, vec![1], "the app is told which calls to let go of");
}

#[test]
fn the_time_limit_ends_a_busy_script_and_a_waiting_one() {
    let t = Instant::now();
    let r = run_with("while (true) {}", 200, |_, _| None, None);
    assert_eq!(r.result.status, Status::Timeout);
    assert!(t.elapsed() < Duration::from_millis(400));
    assert!(r.result.error.unwrap().message.contains("200 ms"));

    let t = Instant::now();
    let r = run_with("await zest.wait();", 200, |_, _| None, None);
    assert_eq!(r.result.status, Status::Timeout);
    assert!(t.elapsed() < Duration::from_millis(400));
    assert_eq!(r.result.unanswered, vec![1]);
}

#[test]
fn a_regular_expression_that_backtracks_for_ever_is_stopped_too() {
    let t = Instant::now();
    let r = run_with("/^(a+)+$/.test('a'.repeat(40) + 'b')", 300, |_, _| None, None);
    assert_eq!(r.result.status, Status::Timeout);
    assert!(t.elapsed() < Duration::from_millis(600), "{:?}", t.elapsed());
}

#[test]
fn memory_runs_out_at_the_limit_and_the_next_run_is_fine() {
    let r = run("const kept = [];\nfor (;;) kept.push('x'.repeat(1 << 20) + kept.length);");
    assert_eq!(r.result.status, Status::Error);
    let e = r.result.error.unwrap();
    assert!(e.message.contains("out of memory") || e.name == "InternalError", "{e:?}");
    let r = run("const big = new Array(200_000_000).fill(0); big.length");
    assert_eq!(r.result.status, Status::Error, "{:?}", r.result.value);
    assert_eq!(run("1 + 1").result.value.as_deref(), Some("2"));
}

#[test]
fn deep_recursion_stops_at_the_stack_limit() {
    let r = run("function down(n) { return down(n + 1) + 1; }\ndown(0);");
    assert_eq!(r.result.status, Status::Error);
    let e = r.result.error.unwrap();
    assert!(e.message.to_lowercase().contains("stack"), "{e:?}");
    let r = run("JSON.parse('['.repeat(1_000_000))");
    assert_eq!(r.result.status, Status::Error);
    // What the script fuzz target found on a thread of 1 MB (a security review): on the
    // app's thread (THREAD_STACK) it ends as any recursion does.
    let r = run("function f() { Promise.resolve().then;f() } f\n(); await new Promise(() => {});");
    assert_eq!(r.result.status, Status::Error);
}

#[test]
fn a_promise_nothing_settles_ends_the_run_at_once() {
    let t = Instant::now();
    let r = run_with("await new Promise(() => {});", 60_000, |_, _| None, None);
    assert_eq!(r.result.status, Status::Error);
    assert_eq!(r.result.error.unwrap().name, "Deadlock");
    assert!(t.elapsed() < Duration::from_secs(1));
}

#[test]
fn the_script_has_the_language_and_nothing_else() {
    let probe = "[typeof require, typeof process, typeof setTimeout, typeof setInterval, typeof std, typeof os, \
                 typeof fetch, typeof XMLHttpRequest, typeof WebAssembly, typeof __zestCall, typeof print, \
                 typeof Deno, typeof Bun, typeof scriptArgs].join(',')";
    let r = run(probe);
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    let all: Vec<String> = serde_json::from_str::<String>(r.result.value.as_deref().unwrap())
        .unwrap()
        .split(',')
        .map(str::to_string)
        .collect();
    assert!(all.iter().all(|t| t == "undefined"), "{all:?}");
    // No module can be loaded, statically or dynamically.
    let r = run("try { await import('fs'); 'loaded' } catch (e) { 'refused' }");
    assert_eq!(r.result.value.as_deref(), Some("\"refused\""));
    let r = run("import fs from 'fs';");
    assert_eq!(r.result.status, Status::Error);
    // The API layer is frozen: a script cannot swap the app's calls.
    let r = run("try { zest.echo = 1; } catch (e) {}\ntypeof zest.echo");
    assert_eq!(r.result.value.as_deref(), Some("\"function\""));
}

#[test]
fn console_output_goes_to_the_run_capped_and_unicode_comes_through() {
    let r = run("console.log('日本語', 'Ünïcode ✓', 42, { a: [1] });\nconsole.error(new Error('bad'));\n'😀'");
    assert_eq!(r.result.status, Status::Ok);
    assert_eq!(r.output, vec!["日本語 Ünïcode ✓ 42 {\"a\":[1]}".to_string(), "Error: bad".to_string()]);
    assert_eq!(r.result.value.as_deref(), Some("\"😀\""));
    assert!(!r.result.output_cut);

    let r = run("for (let i = 0; i < 10000; i++) console.log('x'.repeat(100));");
    assert_eq!(r.result.status, Status::Ok);
    assert!(r.result.output_cut);
    let total: usize = r.output.iter().map(|l| l.len()).sum();
    assert!(total <= MAX_OUTPUT + 200, "{total}");
    assert!(r.output.last().unwrap().contains("cut"));
}

#[test]
fn unicode_goes_through_the_bridge_both_ways() {
    let r = run("const back = await zest.echo({ s: 'Grüße 世界 \\u{1F600} \\u0000 end' });\nback.s");
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    let value: String = serde_json::from_str(r.result.value.as_deref().unwrap()).unwrap();
    assert_eq!(value, "Grüße 世界 😀 \u{0} end");
    let sent: serde_json::Value = serde_json::from_str(&r.calls[0].2).unwrap();
    assert_eq!(sent["s"], "Grüße 世界 😀 \u{0} end");
}

#[test]
fn a_script_of_1_mb_runs_and_a_larger_one_is_refused() {
    let tail = "\n40 + 2";
    let exact = format!("//{}{}", "a".repeat(MAX_SOURCE - 2 - tail.len()), tail);
    assert_eq!(exact.len(), MAX_SOURCE);
    let r = run(&exact);
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("42"));

    let over = format!("{exact} ");
    let r = run(&over);
    assert_eq!(r.result.status, Status::Refused);
    assert!(r.calls.is_empty());
}

#[test]
fn too_many_calls_waiting_at_once_throw() {
    let r = run_with(
        "try { for (let i = 0; i < 1000; i++) zest.wait(); 'all' } catch (e) { e.name }",
        2_000,
        |_, _| None,
        None,
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("\"RangeError\""));
    assert_eq!(r.calls.len(), MAX_PENDING_CALLS);
}

#[test]
fn a_call_with_an_argument_over_the_limit_throws() {
    let r = run("try { await zest.echo('x'.repeat((1 << 20) + 10)); 'sent' } catch (e) { e.name }");
    assert_eq!(r.result.value.as_deref(), Some("\"RangeError\""));
    assert!(r.calls.is_empty());
}

#[test]
fn two_runs_at_once_do_not_see_each_other() {
    let a = std::thread::spawn(|| {
        run_with(
            "globalThis.secret = 'mine';\nawait zest.wait();\nsecret",
            5_000,
            |_, _| {
                std::thread::sleep(Duration::from_millis(200));
                Some((true, "null".into()))
            },
            None,
        )
    });
    std::thread::sleep(Duration::from_millis(50));
    let b = run("typeof globalThis.secret + ',' + typeof secret");
    assert_eq!(b.result.value.as_deref(), Some("\"undefined,undefined\""));
    let a = a.join().unwrap();
    assert_eq!(a.result.value.as_deref(), Some("\"mine\""));
}

#[test]
fn a_broken_api_layer_is_an_error_not_a_crash() {
    let request = OpenRequest {
        source: "1".into(),
        language: Language::JavaScript,
        prelude: "this is not javascript".into(),
        timeout_ms: 1000,
        untimed_calls: vec![],
    };
    let (tx, rx) = channel();
    let stop = Arc::new(AtomicBool::new(false));
    let mut host = FakeHost { tx, answer: Box::new(|_, _| None), calls: vec![], output: vec![] };
    let r = engine::run(&request, &mut host, &rx, &stop);
    assert_eq!(r.status, Status::Error);
    assert_eq!(r.error.unwrap().name, "SyntaxError");
}

// ── Through the C functions, as Dart uses them ──────────────────────────────────────────────

type Seen = Vec<(u32, i64, Vec<u8>)>;

fn seen() -> &'static Mutex<HashMap<u64, Seen>> {
    static SEEN: OnceLock<Mutex<HashMap<u64, Seen>>> = OnceLock::new();
    SEEN.get_or_init(Default::default)
}

extern "C" fn record(handle: u64, kind: u32, a: i64, data: *mut u8, len: usize) {
    let bytes = if data.is_null() { vec![] } else { unsafe { std::slice::from_raw_parts(data, len) }.to_vec() };
    // SAFETY: the pair the library just handed over.
    unsafe { free_bytes(data, len) };
    held(seen()).entry(handle).or_default().push((kind, a, bytes));
}

/// The runs through the C functions, one test at a time: they share the app's runs (and their cap).
fn c_path() -> &'static Mutex<()> {
    static ONE: OnceLock<Mutex<()>> = OnceLock::new();
    ONE.get_or_init(Default::default)
}

fn wait_done(handle: u64) -> Seen {
    let t = Instant::now();
    loop {
        if let Some(events) = held(seen()).get(&handle) {
            if events.iter().any(|e| e.0 == event::DONE) {
                return events.clone();
            }
        }
        assert!(t.elapsed() < Duration::from_secs(10), "no DONE");
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn through_the_c_functions_a_call_is_answered_and_done_comes_last() {
    let _one = held(c_path());
    let request = serde_json::json!({
        "source": "console.log('hi');\nconst v = await zest.echo('ünï');\nv + '!'",
        "prelude": PRELUDE,
        "timeout_ms": 5000,
    })
    .to_string();
    let handle = open(&request, record).unwrap();
    // The CALL comes; answered as Dart answers.
    let t = Instant::now();
    let id = loop {
        if let Some(e) = held(seen()).get(&handle).and_then(|e| e.iter().find(|e| e.0 == event::CALL).cloned()) {
            let call: serde_json::Value = serde_json::from_slice(&e.2).unwrap();
            assert_eq!(call["name"], "echo");
            assert_eq!(call["argument"], "\"ünï\"");
            break e.1 as u64;
        }
        assert!(t.elapsed() < Duration::from_secs(5));
        std::thread::sleep(Duration::from_millis(5));
    };
    answer(handle, id, true, "\"back\"".into());
    let events = wait_done(handle);
    assert_eq!(events.last().unwrap().0, event::DONE);
    assert!(events.iter().any(|e| e.0 == event::OUTPUT && e.2 == b"hi"));
    let done: serde_json::Value = serde_json::from_slice(&events.last().unwrap().2).unwrap();
    assert_eq!(done["status"], "ok");
    assert_eq!(done["value"], "\"back!\"");
    // The run is gone: an answer or a stop now does nothing.
    answer(handle, id, true, "1".into());
    stop(handle);
}

#[test]
fn through_the_c_functions_stop_ends_a_run() {
    let _one = held(c_path());
    let request = serde_json::json!({ "source": "while (true) {}", "prelude": "", "timeout_ms": 60000 }).to_string();
    let handle = open(&request, record).unwrap();
    std::thread::sleep(Duration::from_millis(30));
    let t = Instant::now();
    stop(handle);
    let events = wait_done(handle);
    assert!(t.elapsed() < Duration::from_millis(150), "{:?}", t.elapsed());
    let done: serde_json::Value = serde_json::from_slice(&events.last().unwrap().2).unwrap();
    assert_eq!(done["status"], "stopped");
}

#[test]
fn a_released_callback_is_never_called_though_the_run_goes_on_and_forget_stops_it() {
    let _one = held(c_path());
    let request = serde_json::json!({ "source": "while (true) {}", "prelude": "", "timeout_ms": 60000 }).to_string();
    // Dart let go of the callback (its isolate ended) while the run still went: its end, DONE,
    // reaches nothing.
    let handle = open(&request, record).unwrap();
    assert!(crate::callback::is_set(crate::callback::Family::Script, handle));
    release(handle);
    stop(handle);
    let t = Instant::now();
    while running() > 0 {
        assert!(t.elapsed() < Duration::from_secs(5), "the run did not end");
        std::thread::sleep(Duration::from_millis(5));
    }
    std::thread::sleep(Duration::from_millis(50));
    assert!(held(seen()).get(&handle).is_none_or(Vec::is_empty), "called after release");

    // A finalizer's forget: the run is stopped as well, and says nothing.
    let handle = open(&request, record).unwrap();
    forget(handle);
    let t = Instant::now();
    while running() > 0 {
        assert!(t.elapsed() < Duration::from_secs(5), "forget did not stop the run");
        std::thread::sleep(Duration::from_millis(5));
    }
    std::thread::sleep(Duration::from_millis(50));
    assert!(held(seen()).get(&handle).is_none_or(Vec::is_empty));

    // A run that ended lets go of its callback after DONE.
    let handle = open(&serde_json::json!({ "source": "1", "prelude": "", "timeout_ms": 5000 }).to_string(), record).unwrap();
    wait_done(handle);
    let t = Instant::now();
    while crate::callback::is_set(crate::callback::Family::Script, handle) {
        assert!(t.elapsed() < Duration::from_secs(5), "the callback was kept after DONE");
        std::thread::sleep(Duration::from_millis(1));
    }
}

#[test]
fn a_request_that_is_not_one_is_refused_without_repeating_it() {
    let e = open("{\"source\": \"secret text", record).unwrap_err();
    assert!(!e.contains("secret"));
    assert!(open("{}", record).is_err());
}

// ---- After the security review of step 1 (23 Nov 2026) ----

/// A layer that hands the script the bridge as it is, for tests of what the bridge itself does
/// with a call (the app's layer only ever sends its own names, as JSON).
const RAW_PRELUDE: &str = r#"const call = __zestCall;
globalThis.zest = Object.freeze({
  raw: (name, argument) => call(name, argument),
  echo: (value) => call('echo', JSON.stringify(value === undefined ? null : value)),
});"#;

/// H1: a string search with a long needle (naive, O(n*m) in quickjs.c) ended at neither Stop nor
/// the time limit: 19 s and Ok where Stop came at 300 ms. Each search the patch covers ends at both.
#[test]
fn h1_native_string_searches_end_at_stop_and_at_the_time_limit() {
    let setup = "const h = 'a'.repeat(120000); const n = 'a'.repeat(60000) + 'b';\n";
    for search in ["h.indexOf(n)", "h.lastIndexOf(n)", "h.includes(n)", "h.split(n).length", "h.replace(n, '')", "h.replaceAll(n, '')"]
    {
        let source = format!("{setup}{search}");
        let t = Instant::now();
        let r = run_with(&source, 200, |_, _| None, None);
        assert_eq!(r.result.status, Status::Timeout, "{search}: {:?}", r.result);
        assert!(t.elapsed() < Duration::from_secs(2), "{search}: the time limit came after {:?}", t.elapsed());
        let t = Instant::now();
        let r = run_with(&source, 60_000, |_, _| None, Some(Duration::from_millis(150)));
        assert_eq!(r.result.status, Status::Stopped, "{search}: {:?}", r.result);
        assert!(t.elapsed() < Duration::from_secs(1), "{search}: stopped after {:?}", t.elapsed());
    }
}

#[test]
fn h1_the_patched_searches_still_find_what_they_did() {
    let r = run(
        "[ 'xxabcxx'.indexOf('abc'), 'abcabc'.lastIndexOf('bc'), 'hello'.includes('ll'), 'hello'.includes('lo!'), \
         'a,b,,c'.split(','), 'aXbXc'.replace('X', '-'), 'aXbXc'.replaceAll('X', '-'), 'abc'.indexOf(''), \
         'ab'.split(''), 'abc'.startsWith('ab'), 'abc'.endsWith('bc') ]",
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(
        r.result.value.as_deref(),
        Some(r#"[2,4,true,false,["a","b","","c"],"a-bXc","a-b-c",0,["a","b"],true,true]"#)
    );
}

/// H1: a script that came to its end only after its time (in native calls that never asked the
/// time) ended Ok.
#[test]
fn h1_a_script_that_ends_past_its_time_is_said_to_be_out_of_time() {
    let r = run_with(
        "const a = []; for (let i = 0; i < 300000; i++) a.push(Math.random()); \
         globalThis.t = Date.now(); while (Date.now() - globalThis.t < 30) {} \
         for (let i = 0; i < 8; i++) a.slice().sort(); 'sorted'",
        250,
        |_, _| None,
        None,
    );
    assert_eq!(r.result.status, Status::Timeout, "{:?}", r.result);
}

/// H3: a call made just before a busy stretch was handed to the app after Stop (in the app:
/// `s.run("reboot"); while (true) {}` and Stop typed `reboot`). It stays unanswered now.
#[test]
fn h3_calls_made_before_a_busy_stretch_are_not_handed_over_after_stop_or_the_time_limit() {
    for (source, why) in [
        ("zest.echo('rm -rf /tmp/x'); while (true) {}", "at the top"),
        ("await zest.echo(1); zest.echo('rm -rf /tmp/x'); while (true) {}", "after an answer"),
    ] {
        let r = run_with(source, 60_000, |_, a| Some((true, a.to_string())), Some(Duration::from_millis(150)));
        assert_eq!(r.result.status, Status::Stopped, "{why}");
        assert!(r.calls.iter().all(|c| !c.2.contains("rm -rf")), "{why}: {:?}", r.calls);
        assert!(!r.result.unanswered.is_empty(), "{why}: listed as unanswered");
        let r = run_with(source, 150, |_, a| Some((true, a.to_string())), None);
        assert_eq!(r.result.status, Status::Timeout, "{why}");
        assert!(r.calls.iter().all(|c| !c.2.contains("rm -rf")), "{why}: {:?}", r.calls);
    }
}

/// L5: the value a run ended with is read with the script's own toJSON: an endless one ran to the
/// run's limit (here 10 s) and the run said Ok.
#[test]
fn l5_a_value_that_takes_for_ever_to_read_ends_the_run_at_once_and_says_so() {
    let t = Instant::now();
    let r = run_with("({ toJSON() { while (true) {} } })", 10_000, |_, _| None, None);
    assert!(t.elapsed() < Duration::from_secs(3), "{:?}", t.elapsed());
    assert_eq!(r.result.status, Status::Error);
    assert_eq!(r.result.error.unwrap().name, "ValueUnread");
    // And past the run's own time, it is out of time.
    let r = run_with("({ toJSON() { while (true) {} } })", 200, |_, _| None, None);
    assert_eq!(r.result.status, Status::Timeout);
}

/// L5: what was thrown is described without running the script's code: a getter of its name, or a
/// Proxy, ran on after the script's end until the run's limit.
#[test]
fn l5_what_was_thrown_is_described_without_running_the_scripts_code() {
    let t = Instant::now();
    let r = run_with("class E extends Error { get name() { while (true) {} } }\nthrow new E('boom');", 10_000, |_, _| None, None);
    assert!(t.elapsed() < Duration::from_secs(2), "{:?}", t.elapsed());
    let e = r.result.error.unwrap();
    // (Made in E's own constructor, which is on line 1.)
    assert_eq!((e.name.as_str(), e.message.as_str(), e.line), ("Error", "boom", Some(1)));

    let t = Instant::now();
    let r = run_with(
        "throw new Proxy(new Error('x'), { get() { while (true) {} }, getOwnPropertyDescriptor() { while (true) {} }, \
         getPrototypeOf() { while (true) {} } });",
        10_000,
        |_, _| None,
        None,
    );
    assert!(t.elapsed() < Duration::from_secs(2), "{:?}", t.elapsed());
    assert_eq!(r.result.error.unwrap().message, "A value that is not an Error was thrown.");

    // A TypeError keeps its name (its prototype's) and its place.
    let r = run("let x = null;\nx.y = 1;");
    let e = r.result.error.unwrap();
    assert_eq!((e.name.as_str(), e.line), ("TypeError", Some(2)), "{e:?}");
}

const APP_LIKE_PRELUDE: &str = r#"'use strict';
const __call = __zestCall;
const __send = (name, args) => __call(name, JSON.stringify(args));
globalThis.zest = Object.freeze({ log: (text) => __send("log", { text: text }) });"#;

/// M4: QuickJS-ng hands Error.prepareStackTrace the frames of a stack, whose getFunction gave a
/// script the layer's own helper, and with it the bridge.
#[test]
fn m4_error_prepare_stack_trace_cannot_be_set_and_the_layer_stays_out_of_reach() {
    let r = run(
        "let set = 'no';\ntry { Error.prepareStackTrace = () => 'x'; set = 'yes'; } catch (e) { set = e.name; }\n\
         [set, Error.prepareStackTrace === undefined, new Error('a').stack.includes('script.js')]",
    );
    assert_eq!(r.result.value.as_deref(), Some(r#"["TypeError",true,true]"#), "{:?}", r.result.error);
    // The review's proof: it got the helper and sent a call of its own naming.
    let r = run_layer(
        r#"let leaked;
try {
  Error.prepareStackTrace = (e, cs) => {
    for (const c of cs) { const f = c.getFunction(); if (typeof f === 'function' && String(f).includes('__call(') && !leaked) leaked = f; }
    return '';
  };
} catch (e) {}
const bait = { toJSON() { new Error('x'); return 'x'; } };
await zest.log(bait);
if (leaked) await leaked('not.in.the.layer', { any: 'thing' });
typeof leaked"#,
        APP_LIKE_PRELUDE,
        5000,
        |_, a| Some((true, a.to_string())),
        None,
    );
    assert_eq!(r.result.value.as_deref(), Some(r#""undefined""#), "{:?}", r.result);
    assert!(r.calls.iter().all(|c| c.1 == "log"), "{:?}", r.calls);
}

/// M4: the console read the language's functions when it was called: a script that changed them
/// changed what the console printed (and what left the engine).
#[test]
fn m4_the_console_uses_the_languages_functions_as_they_were_before_the_script() {
    let r = run(
        "Array.prototype.map = function () { return ['hijacked']; };\nArray.prototype.join = function () { return 'hijacked'; };\n\
         JSON.stringify = () => 'hijacked';\nconsole.log('plain', { a: 1 });",
    );
    assert_eq!(r.output, vec![r#"plain {"a":1}"#.to_string()]);
}

/// M5: a call's size was looked at before its JSON was wrapped for the app (2 times larger with
/// quotes, 6 with control characters), and the calls waiting were not counted together.
#[test]
fn m5_a_call_is_measured_as_the_app_gets_it_and_calls_waiting_are_capped_together() {
    // 300,000 quotes: 600 KB of JSON from the layer, 1.2 MB as the app gets it.
    let r = run("let r;\ntry { await zest.echo('\"'.repeat(300000)); r = 'sent'; } catch (e) { r = e.name; }\nr");
    assert_eq!(r.result.value.as_deref(), Some(r#""RangeError""#));
    assert!(r.calls.is_empty());
    // Control characters a script's own JSON.stringify hands the layer: 6 bytes each for the app.
    let r = run("JSON.stringify = () => '\\u0001'.repeat(400000);\nlet r;\ntry { await zest.echo(1); r = 'sent'; } catch (e) { r = e.name; }\nr");
    assert_eq!(r.result.value.as_deref(), Some(r#""RangeError""#));
    assert!(r.calls.is_empty());
    // A large one that fits goes.
    let r = run("const back = await zest.echo('a'.repeat(900000));\nback.length");
    assert_eq!(r.result.value.as_deref(), Some("900000"));
    // Calls that are never answered: 9 of about 900 KB fit in 8 MB, the 10th does not.
    let r = run_with(
        "let at = -1, why = '';\nfor (let i = 0; i < 10; i++) { try { zest.echo('a'.repeat(900000)); } catch (e) { at = i; why = e.message; break; } }\n[at, why.includes('together')]",
        10_000,
        |_, _| None,
        None,
    );
    assert_eq!(r.result.value.as_deref(), Some("[9,true]"), "{:?}", r.result);
}

/// L9: a name too long was said to be an argument too long.
#[test]
fn l9_a_name_too_long_is_said_so() {
    let r = run_layer(
        "try { await zest.raw('x'.repeat(200), '{}'); 'sent' } catch (e) { e.message }",
        RAW_PRELUDE,
        5000,
        |_, a| Some((true, a.to_string())),
        None,
    );
    assert!(r.result.value.as_deref().unwrap_or("").contains("name"), "{:?}", r.result);
    assert!(r.calls.is_empty());
}

/// The review's other proof: a stack trace callback that called the bridge again while the bridge
/// was being called (it cannot be set now).
#[test]
fn a_stack_trace_callback_cannot_call_the_bridge_from_inside_it() {
    let r = run(
        "let inside = false;\ntry { Error.prepareStackTrace = (e, cs) => { if (!inside) { inside = true; zest.echo('again'); } return ''; }; } catch (e) {}\n\
         let caught = '';\ntry { zest.echo('x'.repeat((1 << 20) + 10)); } catch (e) { caught = e.name; }\n[inside, caught]",
    );
    assert_eq!(r.result.value.as_deref(), Some(r#"[false,"RangeError"]"#), "{:?}", r.result);
}

/// M5: a line longer than the output's cap is cut inside the engine (not copied out whole), and the
/// output says it was cut, whatever the script made of String's own functions.
#[test]
fn m5_a_line_over_the_cap_is_cut_in_the_engine_and_said_cut() {
    let r = run("String.prototype.slice = function () { return this; };\nconsole.log('y'.repeat(5000000));\n'done'");
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert!(r.result.output_cut);
    assert_eq!(r.output.len(), 1, "{:?}", r.output.iter().map(|l| l.len()).collect::<Vec<_>>());
    assert!(r.output[0].contains("cut"));
}

// ---- After the second review (23 Nov 2026) ----

/// Runs [source] with Stop at 300 ms (and a time limit of [limit] ms), and says how long it took to
/// end and how: within [within], or it is said still running.
fn ends_after_stop(source: &str, limit: u64, within: Duration) -> Result<Status, String> {
    let (tx, rx) = channel();
    let src = source.to_string();
    let t = Instant::now();
    std::thread::spawn(move || {
        let r = run_with(&src, limit, |_, _| None, Some(Duration::from_millis(300)));
        let _ = tx.send(r.result.status);
    });
    match rx.recv_timeout(within) {
        Ok(status) if t.elapsed() <= within => Ok(status),
        Ok(status) => Err(format!("{source}: {status:?} after {:?}", t.elapsed())),
        Err(_) => Err(format!("{source}: still running after {within:?} (Stop at 300 ms)")),
    }
}

/// Second review, 3: native loops over an array-like's length (which the script sets, with no
/// memory behind it) ended at neither Stop nor the time limit; nor did sorting strings, nor big
/// integers' arithmetic. Each ends within 2 s of Stop now.
#[test]
fn review2_native_loops_end_at_stop() {
    let mut slow = vec![];
    for source in [
        "Array.prototype.join.call({ length: 2 ** 40 }, '')",
        "Array.prototype.join.call(new Array(2 ** 32 - 1), '')",
        "Array.prototype.toString.call({ length: 2 ** 40, join: Array.prototype.join })",
        "Array.prototype.reverse.call({ length: 2 ** 40 })",
        "Array.prototype.sort.call({ length: 2 ** 40 })",
        "Array.prototype.copyWithin.call({ length: 2 ** 40 }, 1, 0)",
        "Array.prototype.unshift.call({ length: 2 ** 40 }, 1)",
        "Array.prototype.shift.call({ length: 2 ** 40 })",
        "Array.prototype.splice.call({ length: 2 ** 40 }, 0, 1)",
        "Array.prototype.flat.call({ length: 2 ** 40 })",
        "Array.prototype.includes.call({ length: 2 ** 40 }, 1)",
        "Array.prototype.indexOf.call({ length: 2 ** 40 }, 1)",
        "Array.prototype.lastIndexOf.call({ length: 2 ** 40 }, 1)",
        "Array.prototype.forEach.call({ length: 2 ** 40 }, () => {})",
        "Array.prototype.reduce.call({ length: 2 ** 40, 0: 1 }, (a) => a)",
        "[].concat({ length: 2 ** 40, [Symbol.isConcatSpreadable]: true })",
        "JSON.stringify(new Array(2 ** 32 - 1)).length",
        "Array.from({ length: 3000000 }, (_, i) => String(i)).sort()",
        "new Float64Array(6e6).map(Math.random).sort()",
        "'a'.repeat(1 << 24).localeCompare('a'.repeat(1 << 24) + 'b')",
        "let x = 3n ** 2000000n; String(x * x).length",
        "(7n ** 3000000n).toString().length",
        "typeof Atomics === 'object' ? String(Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0)) : 'none'",
    ] {
        if let Err(e) = ends_after_stop(source, 60_000, Duration::from_secs(2) + Duration::from_millis(300)) {
            slow.push(e);
        }
    }
    assert!(slow.is_empty(), "{slow:#?}");
}

/// And the same loops at the time limit (200 ms), with no Stop.
#[test]
fn review2_native_loops_end_at_the_time_limit() {
    for source in [
        "Array.prototype.join.call({ length: 2 ** 40 }, '')",
        "Array.prototype.reverse.call({ length: 2 ** 40 })",
        "Array.prototype.includes.call({ length: 2 ** 40 }, 1)",
    ] {
        let t = Instant::now();
        let r = run_with(source, 200, |_, _| None, None);
        assert_eq!(r.result.status, Status::Timeout, "{source}");
        assert!(t.elapsed() < Duration::from_secs(2), "{source}: {:?}", t.elapsed());
    }
}

/// The polls change nothing an array-like gives back.
#[test]
fn review2_array_likes_still_give_what_they_did() {
    let r = run(
        "const a = { length: 3, 0: 'x', 2: 'z' };\n\
         [Array.prototype.join.call(a, '-'), Array.prototype.includes.call(a, 'z'), Array.prototype.indexOf.call(a, 'z'), \
          Array.prototype.lastIndexOf.call(a, 'x'), Array.prototype.reverse.call({ length: 2, 0: 1, 1: 2 })[0], \
          Array.prototype.flat.call({ length: 2, 0: [1, 2], 1: 3 }), ['b', 'a', 'c'].sort(), String(3n ** 5n)]",
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some(r#"["x--z",true,2,0,2,[1,2,3],["a","b","c"],"243"]"#));
}

// ---- After a security review ----

/// D1: a WeakMap that holds a symbol as a key and as a value made QuickJS-ng 0.16 call abort() as
/// the run's runtime was freed, ending the whole app (quickjs-ng #1844; fixed in 0.18.0). A dry run
/// runs a script before anyone approves it.
#[test]
fn d1_a_weakmap_keyed_by_a_symbol_it_also_holds_ends_the_run_and_nothing_else() {
    let r = run(
        "const m = new WeakMap(); const k = {}; let s = Symbol('a'); m.set(k, s); m.set(s, 1); s = null;\n\
         globalThis.keep = [m, k]; 1",
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("1"));
    // And the next run is fine.
    assert_eq!(run("2").result.value.as_deref(), Some("2"));
}

/// D2: jobs that make jobs for ever (a promise fan-out) held the engine's job loop past Stop and
/// the time limit, a core at 100% until the app ended.
#[test]
fn d2_a_promise_fan_out_ends_at_the_time_limit_and_at_stop() {
    const FAN: &str = "function f() { Promise.resolve().then(f); Promise.resolve().then(f); }\nf();";
    // As the review ran it: the script's own end comes first now.
    let t = Instant::now();
    let r = run_with(FAN, 300, |_, _| None, None);
    assert!(t.elapsed() < Duration::from_millis(1500), "{:?} {:?}", t.elapsed(), r.result.status);
    // One that waits as its jobs run: the time limit.
    let waits = format!("{FAN}\nawait new Promise(() => {{}});");
    let t = Instant::now();
    let r = run_with(&waits, 300, |_, _| None, None);
    assert_eq!(r.result.status, Status::Timeout, "{:?}", r.result.error);
    assert!(t.elapsed() < Duration::from_millis(1500), "{:?}", t.elapsed());
    // And Stop.
    assert_eq!(ends_after_stop(&waits, 60_000, Duration::from_secs(2) + Duration::from_millis(300)), Ok(Status::Stopped));
}

/// D2: the cap on jobs a turn changes nothing a script's awaits give.
#[test]
fn d2_many_awaits_in_a_row_still_end_with_their_value() {
    let r = run("let n = 0;\nfor (let i = 0; i < 20000; i++) { await null; n++; }\nconst all = await Promise.all(Array.from({ length: 5000 }, (_, i) => Promise.resolve(i)));\n[n, all.length, all[4999]]");
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("[20000,5000,4999]"));
}

/// D3: Array.prototype.fill over an object whose prototype is a typed array (a write there stores
/// nothing, so it costs no memory) never asked the interrupt handler: the writes and deletes of an
/// array-like's elements ask it now, as the reads did after the second review.
#[test]
fn d3_writes_over_an_array_likes_length_end_at_stop_and_at_the_time_limit() {
    const ON_A_TYPED_ARRAY: &str =
        "const o = Object.create(new Uint8Array(0));\nObject.defineProperty(o, 'length', { value: 2 ** 53 - 1 });\n";
    let sources = [
        format!("{ON_A_TYPED_ARRAY}Array.prototype.fill.call(o, 0)"),
        format!("{ON_A_TYPED_ARRAY}Array.prototype.fill.call(o, 0, 2 ** 40)"),
    ];
    let mut slow = vec![];
    for source in &sources {
        if let Err(e) = ends_after_stop(source, 60_000, Duration::from_secs(2) + Duration::from_millis(300)) {
            slow.push(e);
        }
        let t = Instant::now();
        let r = run_with(source, 200, |_, _| None, None);
        if r.result.status != Status::Timeout || t.elapsed() > Duration::from_secs(2) {
            slow.push(format!("{source}: {:?} after {:?}", r.result.status, t.elapsed()));
        }
    }
    assert!(slow.is_empty(), "{slow:#?}");
}

/// D3: the polls change nothing an array-like's writes and deletes give.
#[test]
fn d3_array_likes_written_and_deleted_still_give_what_they_did() {
    let r = run(
        "const a = { length: 3 }; Array.prototype.fill.call(a, 7);\n\
         const b = { length: 3, 0: 'a', 1: 'b', 2: 'c' }; const first = Array.prototype.shift.call(b);\n\
         const c = Array.from({ length: 3 }, (_, i) => i * 2);\n\
         [a[0], a[2], first, b.length, 2 in b, b[1], c, Array.prototype.splice.call({ length: 2, 0: 1, 1: 2 }, 0, 1)]",
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some(r#"[7,7,"a",2,false,"c",[0,2,4],[1]]"#));
}

/// D4: nothing capped the engine's threads; a run that does not end holds a core and its memory.
#[test]
fn d4_runs_past_the_cap_are_refused_saying_why_and_a_place_comes_back_when_one_ends() {
    let _one = held(c_path());
    let waiting = serde_json::json!({ "source": "await zest.wait();", "prelude": PRELUDE, "timeout_ms": 60000 }).to_string();
    let handles: Vec<u64> = (0..MAX_RUNS).map(|_| open(&waiting, record).expect("a place")).collect();
    let refused = open(&waiting, record).expect_err("past the cap");
    assert!(refused.contains("busy") && refused.contains(&MAX_RUNS.to_string()), "{refused}");
    stop(handles[0]);
    wait_done(handles[0]);
    let again = open(&waiting, record).expect("its place came back");
    for h in handles.into_iter().skip(1).chain([again]) {
        stop(h);
        wait_done(h);
    }
    assert_eq!(running(), 0);
}

// ---- After the 5.0 review ----

/// A loop of native calls that each take milliseconds, and native loops that never asked the
/// interrupt handler: the handler was asked once in 10,000 jumps and calls however long each took,
/// a run of combining marks was sorted in time squared with no poll (normalize, localeCompare), and
/// a Proxy's keys were checked for duplicates each against all before it. Each ran for minutes past
/// Stop and the time limit; each ends within 2 s of Stop now, and at the time limit.
#[test]
fn review5_long_native_calls_end_at_stop_and_at_the_time_limit() {
    let sources = [
        "const s = 'x'.repeat(6000000);\nfor (;;) s.toUpperCase();",
        r"'\u0301\u0316'.repeat(2000000).normalize().length",
        r"for (;;) '\u0301\u0316'.repeat(500000).normalize();",
        r"for (;;) ('a' + '\u0301\u0316'.repeat(500000)).localeCompare('a\u0316');",
        "const keys = Array.from({ length: 150000 }, (_, i) => 'k' + i);\nfor (;;) Reflect.ownKeys(new Proxy({}, { ownKeys: () => keys }));",
        "const a = 3n ** 315000n;\nfor (;;) a * a;",
    ];
    let mut slow = vec![];
    for source in sources {
        if let Err(e) = ends_after_stop(source, 60_000, Duration::from_secs(2) + Duration::from_millis(300)) {
            slow.push(e);
        }
        // And at the time limit (300 ms), with no Stop: waited for on another thread, as a run that
        // does not end would hold this one.
        let (tx, rx) = channel();
        let src = source.to_string();
        std::thread::spawn(move || {
            let _ = tx.send(run_with(&src, 300, |_, _| None, None).result.status);
        });
        match rx.recv_timeout(Duration::from_secs(2)) {
            Ok(_) => {}
            Err(_) => slow.push(format!("{source}: still running 2 s after the start (time limit 300 ms)")),
        }
    }
    assert!(slow.is_empty(), "{slow:#?}");
}

/// The linear sort of a long run of combining marks puts them in the order the insertion sort did
/// (by class, marks of one class kept in their order), and a short run is as before.
#[test]
fn review5_normalize_gives_what_it_did() {
    let r = run(
        r"const long = 'a' + '\u0301\u0316\u0300\u0317'.repeat(20);
const want = 'a' + '\u0316\u0317'.repeat(20) + '\u0301\u0300'.repeat(20);
[long.normalize('NFD') === want, 'e\u0301\u0316'.normalize('NFD') === 'e\u0316\u0301',
 'e\u0301'.normalize('NFC') === '\u00e9', ('\u0301'.repeat(40) + 'x').normalize().length]",
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("[true,true,true,41]"));
}

/// A run the app gave up on (abandon: its engine did not end in time after Stop) gives its place
/// back at once and is counted until its thread ends; past MAX_ABANDONED such threads, a run given
/// up on keeps its place, so that the count of stuck threads has an end.
#[test]
fn review5_a_run_given_up_on_gives_its_place_back_and_is_counted_until_it_ends() {
    let _one = held(c_path());
    let waiting = serde_json::json!({ "source": "await zest.wait();", "prelude": PRELUDE, "timeout_ms": 60000 }).to_string();
    let h = open(&waiting, record).expect("a place");
    assert_eq!(running(), 1);
    assert_eq!(abandon(h), Some(1));
    assert_eq!(running(), 0, "its place came back at once");
    let events = wait_done(h);
    assert_eq!(events.last().map(|e| e.0), Some(event::DONE), "DONE still comes, last");
    // Given back by its thread as it ended.
    let t = Instant::now();
    while abandoned() != 0 {
        assert!(t.elapsed() < Duration::from_secs(5), "the count was not given back");
        std::thread::sleep(Duration::from_millis(5));
    }
    assert_eq!(abandon(h), None, "a run that has ended keeps nothing to give back");

    // Past the bound, a run given up on keeps its place (and is stopped all the same).
    let h = open(&waiting, record).expect("a place");
    ABANDONED.store(MAX_ABANDONED, Ordering::Relaxed);
    assert_eq!(abandon(h), None);
    assert_eq!(running(), 1, "it keeps its place");
    wait_done(h);
    ABANDONED.store(0, Ordering::Relaxed);
    assert_eq!(running(), 0);
}

// =========================================================================
// A2: Blocking synchronous bridge calls (__zestCallSync) for crt & Python
// =========================================================================

const SYNC_PRELUDE: &str = r#"const callAsync = __zestCall;
const callSync = __zestCallSync;
globalThis.zest = Object.freeze({
  echo: (v) => callAsync('echo', JSON.stringify(v === undefined ? null : v)),
  echoSync: (v) => callSync('echo', JSON.stringify(v === undefined ? null : v)),
  waitSync: (arg) => callSync('wait', JSON.stringify(arg === undefined ? {} : arg)),
});"#;

#[test]
fn a2_sync_call_returns_value_and_flushes_preceding_output() {
    let r = run_layer(
        "console.log('before');\nconst v = zest.echoSync({ host: 'router-1', ok: true });\nconsole.log('after');\nv.host + ':' + v.ok",
        SYNC_PRELUDE,
        10_000,
        |name, arg| {
            assert_eq!(name, "echo");
            Some((true, arg.to_string()))
        },
        None,
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("\"router-1:true\""));
    assert_eq!(r.output, vec!["before", "after"]);
    assert!(r.result.unanswered.is_empty());
}

#[test]
fn a2_sync_call_error_throws_zest_error_with_code_and_zs_code() {
    let r = run_layer(
        "try {\n  zest.echoSync(1);\n  'no'\n} catch (e) {\n  [e.name, e.code, e.zsCode, e.message].join('|')\n}",
        SYNC_PRELUDE,
        10_000,
        |_, _| Some((false, r#"{"message":"host refused","code":"denied","zsCode":"ZS-1602"}"#.into())),
        None,
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("\"ZestError|denied|ZS-1602|host refused\""));
}

#[test]
fn a2_stop_during_silent_sync_wait_meets_250ms_gate_and_is_truly_uncatchable() {
    let t0 = Instant::now();
    let r = run_layer(
        "try { zest.waitSync('prompt>'); } catch (e) { console.log('CAUGHT'); } finally { console.log('FINALLY'); }\nconsole.log('AFTER');",
        SYNC_PRELUDE,
        60_000,
        |_, _| None, // silent session: never answers
        Some(Duration::from_millis(60)),
    );
    let elapsed = t0.elapsed();
    assert_eq!(r.result.status, Status::Stopped, "{:?}", r.result.error);
    assert_eq!(r.result.unanswered, vec![1], "in-flight sync call id must be reported unanswered");
    assert!(r.output.is_empty(), "neither catch nor finally may run on Stop: {:?}", r.output);
    assert!(
        elapsed < Duration::from_millis(310),
        "Stop latency past 60ms delay exceeded 250ms target: {elapsed:?}"
    );
}

#[test]
fn a2_timeout_during_silent_sync_wait_ends_promptly_and_is_truly_uncatchable() {
    let t0 = Instant::now();
    let r = run_layer(
        "try { zest.waitSync('prompt>'); } catch (e) { console.log('CAUGHT'); } finally { console.log('FINALLY'); }",
        SYNC_PRELUDE,
        120,
        |_, _| None,
        None,
    );
    let elapsed = t0.elapsed();
    assert_eq!(r.result.status, Status::Timeout, "{:?}", r.result.error);
    assert_eq!(r.result.unanswered, vec![1]);
    assert!(r.output.is_empty(), "neither catch nor finally may run on run Timeout: {:?}", r.output);
    assert!(
        elapsed < Duration::from_millis(500),
        "Timeout exceeded 500ms gate: {elapsed:?}"
    );
}

#[test]
fn a2_late_answer_for_wrong_call_id_never_satisfies_active_sync_call() {
    let request = OpenRequest {
        source: "zest.waitSync('real')".into(),
        language: Language::JavaScript,
        prelude: SYNC_PRELUDE.into(),
        timeout_ms: 5_000,
        untimed_calls: vec![],
    };
    let (tx, rx) = channel();
    let stop = Arc::new(AtomicBool::new(false));
    let tx_clone = tx.clone();
    let handle = std::thread::Builder::new()
        .stack_size(THREAD_STACK)
        .spawn(move || {
            let mut host = FakeHost {
                tx: tx_clone,
                answer: Box::new(move |_, _| {
                    // Send a stale answer for call 999 first, then the real answer for call 1.
                    let _ = tx.send(Command::Answer { id: 999, ok: true, json: r#""stale""#.into() });
                    Some((true, r#""fresh""#.into()))
                }),
                calls: vec![],
                output: vec![],
            };
            engine::run(&request, &mut host, &rx, &stop)
        })
        .unwrap();
    let result = handle.join().unwrap();
    assert_eq!(result.status, Status::Ok, "{:?}", result.error);
    assert_eq!(result.value.as_deref(), Some("\"fresh\""));
}

#[test]
fn a2_sync_and_async_calls_coexist_without_crosstalk() {
    let r = run_layer(
        "const p = zest.echo('async-1');\nconst s = zest.echoSync('sync-2');\nconst a = await p;\na + '|' + s",
        SYNC_PRELUDE,
        10_000,
        |_, arg| Some((true, arg.to_string())),
        None,
    );
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("\"async-1|sync-2\""));
    assert!(r.result.unanswered.is_empty());
}

/// [SYNC_PRELUDE] with a call that waits for a person (untimed) and one that ends the run.
fn ask_prelude() -> String {
    SYNC_PRELUDE.replace(
        "globalThis.zest = Object.freeze({",
        "globalThis.ask = () => callSync('ask', '{}');\nglobalThis.quit = () => callSync('quit', '{}');\nglobalThis.zest = Object.freeze({",
    )
}

#[test]
fn the_time_limit_stands_still_while_a_person_is_asked() {
    let answer = |name: &str, _: &str| {
        if name == "ask" {
            std::thread::sleep(Duration::from_millis(500));
        }
        Some((true, "7".to_string()))
    };
    // Past the limit while it asks, and the script goes on after it.
    let r = run_layer("const a = ask(); zest.echoSync(1); a", &ask_prelude(), 300, answer, None);
    assert_eq!(r.result.status, Status::Ok, "{:?}", r.result.error);
    assert_eq!(r.result.value.as_deref(), Some("7"));
    // What is left of the limit counts again afterwards.
    let t0 = Instant::now();
    let r = run_layer("ask(); for (;;) {}", &ask_prelude(), 300, answer, None);
    assert_eq!(r.result.status, Status::Timeout, "{:?}", r.result.error);
    assert!(t0.elapsed() < Duration::from_millis(1500), "{:?}", t0.elapsed());
    // Stop ends the wait all the same.
    let r = run_layer("ask()", &ask_prelude(), 300, |_, _| None, Some(Duration::from_millis(600)));
    assert_eq!(r.result.status, Status::Stopped, "{:?}", r.result.error);
}

#[test]
fn a_quit_ends_the_script_wherever_it_comes() {
    let answer = |name: &str, arg: &str| {
        if name == "quit" {
            Some((false, r#"{"message":"","code":"__zest_clean_quit"}"#.to_string()))
        } else {
            Some((true, arg.to_string()))
        }
    };
    for source in [
        "quit(); console.log('after')",
        "await zest.echo(1); quit(); console.log('after')",
        "(async () => { await zest.echo(1); quit(); console.log('after'); })(); await zest.echo(2); for (let i = 0; i < 5; i++) await zest.echo(i); console.log('after')",
        "async function main() { try { quit(); } catch (e) { console.log('after'); } finally { console.log('after'); } }\nawait main(); console.log('after')",
    ] {
        let r = run_layer(source, &ask_prelude(), 5_000, answer, None);
        assert_eq!(r.result.status, Status::Ok, "{source}: {:?}", r.result.error);
        assert!(r.output.is_empty(), "{source}: {:?}", r.output);
    }
}

#[test]
fn a_lost_session_after_an_await_says_so() {
    let r = run_layer(
        "await zest.echo(1); zest.waitSync('x'); console.log('after')",
        SYNC_PRELUDE,
        5_000,
        |name, arg| {
            if name == "wait" {
                Some((false, r#"{"message":"gone","code":"__zest_session_lost"}"#.to_string()))
            } else {
                Some((true, arg.to_string()))
            }
        },
        None,
    );
    assert_eq!(r.result.status, Status::Error);
    assert_eq!(r.result.error.unwrap().name, "SessionDisconnected");
    assert!(r.output.is_empty());
}
