//! Scripting (5.0): scripts themselves (a security review: the engine was fuzzed through
//! its bridge's answers only). The input is a script's JavaScript (UTF-8, lossy), run with the bridge
//! target's API layer (zest.echo, answered at once with what it was given) and a time limit of
//! 300 ms. Whatever it ends with is one of a run's results; a panic, an abort (an assert of the
//! engine's, as D1's WeakMap was), a hang past -timeout (D2's fan-out, D3's fill) or memory past
//! -rss_limit_mb is a find.
#![no_main]
#[path = "../harness/mod.rs"]
mod harness;
extern crate sancov_bounds;

use std::sync::atomic::AtomicBool;
use std::sync::mpsc::{Sender, channel};
use std::sync::Arc;

use libfuzzer_sys::fuzz_target;
use zest_native::script::engine::{self, Host};
use zest_native::script::{Command, Language, OpenRequest, THREAD_STACK};

const PRELUDE: &str = "const call = __zestCall;\nglobalThis.zest = Object.freeze({ echo: (v) => call('echo', JSON.stringify(v)) });";

struct Echo {
    tx: Sender<Command>,
}

impl Host for Echo {
    fn call(&mut self, id: u64, _name: &str, argument: &str) {
        let _ = self.tx.send(Command::Answer { id, ok: true, json: argument.to_string() });
    }

    fn output(&mut self, _text: &str) {}
}

fuzz_target!(|data: &[u8]| {
    harness::init();
    let request = OpenRequest {
        source: String::from_utf8_lossy(data).into_owned(),
        language: Language::JavaScript,
        prelude: PRELUDE.into(),
        timeout_ms: 300,
        untimed_calls: vec![],
    };
    // On a thread of the app's (THREAD_STACK), as every run is (mod.rs open): the fuzzer's own is 1 MB on
    // Windows, less than a run's JavaScript stack and the frames under it, so a deep recursion overflowed
    // it where a run ends with a stack error.
    std::thread::Builder::new()
        .stack_size(THREAD_STACK)
        .spawn(move || {
            let (tx, rx) = channel();
            let stop = Arc::new(AtomicBool::new(false));
            let mut host = Echo { tx };
            let _ = engine::run(&request, &mut host, &rx, &stop);
        })
        .expect("a thread")
        .join()
        .expect("a run never panics");
});
