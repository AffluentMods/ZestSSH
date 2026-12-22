//! Scripting (5.0): what the app's answers reach in the engine's bridge (src/script). A script
//! makes four calls in turn and catches what each throws; the input is cut into four answers
//! (each a mode byte, a 16-bit length and that many bytes: an even mode answers with a value, an
//! odd one with an error), so JSON.parse of the app's values, the error answers' own parse
//! (serde_json) and the Error made from them all see what the fuzzer makes. What a run may end
//! with is one of its results; a panic, a hang (-timeout) or memory past -rss_limit_mb is a find.
#![no_main]
#[path = "../harness/mod.rs"]
mod harness;
extern crate sancov_bounds;

use std::sync::atomic::AtomicBool;
use std::sync::mpsc::{Sender, channel};
use std::sync::Arc;

use libfuzzer_sys::fuzz_target;
use zest_native::script::engine::{self, Host};
use zest_native::script::{Command, Language, OpenRequest};

const PRELUDE: &str = "const call = __zestCall;\nglobalThis.zest = Object.freeze({ echo: (v) => call('echo', JSON.stringify(v)) });";

const SOURCE: &str = "const seen = [];\nfor (let i = 0; i < 4; i++) {\n  try { seen.push(JSON.stringify(await zest.echo(i))); } catch (e) { seen.push(String(e && e.name) + String(e && e.code)); }\n}\nseen.length";

struct Answers {
    tx: Sender<Command>,
    answers: Vec<(bool, String)>,
}

impl Host for Answers {
    fn call(&mut self, id: u64, _name: &str, _argument: &str) {
        let (ok, json) = self.answers.get((id - 1) as usize).cloned().unwrap_or((true, "null".into()));
        let _ = self.tx.send(Command::Answer { id, ok, json });
    }

    fn output(&mut self, _text: &str) {}
}

fuzz_target!(|data: &[u8]| {
    harness::init();
    let mut answers = Vec::new();
    let mut rest = data;
    while rest.len() >= 3 && answers.len() < 4 {
        let mode = rest[0];
        let len = usize::from(u16::from_be_bytes([rest[1], rest[2]]));
        rest = &rest[3..];
        let (piece, tail) = rest.split_at(len.min(rest.len()));
        rest = tail;
        answers.push((mode % 2 == 0, String::from_utf8_lossy(piece).into_owned()));
    }
    let request = OpenRequest { source: SOURCE.into(), language: Language::JavaScript, prelude: PRELUDE.into(), timeout_ms: 5_000, untimed_calls: vec![] };
    let (tx, rx) = channel();
    let stop = Arc::new(AtomicBool::new(false));
    let mut host = Answers { tx, answers };
    let result = engine::run(&request, &mut host, &rx, &stop);
    assert!(matches!(result.status, engine::Status::Ok | engine::Status::Error), "{:?}", result.status);
});
