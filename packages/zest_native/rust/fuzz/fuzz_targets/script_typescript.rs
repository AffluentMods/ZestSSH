//! Scripting (5.0): TypeScript's types taken out (src/script/typescript.rs), as a TypeScript script's
//! run does before QuickJS sees it. The input is the script (UTF-8, lossy). Whatever comes back must
//! be the script with blanks in place of its types: as many bytes, every line end where it was, every
//! other byte its own or a space (or a `;` or `)` written over one); or a refusal saying why. A
//! panic, an abort, a stack overflow (the parser and the walk are held to their stack budget), a hang
//! past -timeout or memory past -rss_limit_mb is a find. Then the JavaScript left runs (300 ms), as
//! script_source runs its input.
#![no_main]
#[path = "../harness/mod.rs"]
mod harness;
extern crate sancov_bounds;

use std::sync::atomic::AtomicBool;
use std::sync::mpsc::{Sender, channel};
use std::sync::Arc;

use libfuzzer_sys::fuzz_target;
use zest_native::script::engine::{self, Host};
use zest_native::script::typescript::strip_types;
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
    let source = String::from_utf8_lossy(data).into_owned();
    let Ok(js) = strip_types(&source) else { return };
    assert_eq!(js.len(), source.len(), "the length changed");
    for (i, (a, b)) in source.bytes().zip(js.bytes()).enumerate() {
        if a == b'\n' || a == b'\r' {
            assert_eq!(a, b, "a line end moved at byte {i}");
        } else {
            assert!(a == b || matches!(b, b' ' | b';' | b')'), "byte {i}: {a:#x} became {b:#x}");
        }
    }
    // The whole run, as the app's: on a thread of a run's stack (mod.rs open).
    let request = OpenRequest { source, language: Language::TypeScript, prelude: PRELUDE.into(), timeout_ms: 300, untimed_calls: vec![] };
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
