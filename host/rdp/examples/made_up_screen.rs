//! The Host's server with a made-up screen, for ZestSSH's own RDP client to be tried against it on a
//! developer's computer (packages/zest_native/rust, the test `the_engine_against_a_zestssh_host`): the same
//! TLS, the same one-time secrets (a new one written as each is taken) and the same connect file as the
//! service, but no screen is captured and nothing is typed: the picture is drawn here (a gradient with a
//! square that moves), and a viewer's input is written on the output, a line each.
//!
//!   made_up_screen <port> <connect file> [seconds] [attended <ask seconds> yes|no <after seconds>]
//!
//! It listens on 127.0.0.1 alone and ends by itself after [seconds] (120 where not given). Attended, the
//! connect file says so and a viewer with the secret is answered Yes or No after <after seconds>, with
//! nobody asked (a person played, for the app's waiting and its words for a No). The connect
//! file is an ordinary file here (the service's is for administrators and SYSTEM alone:
//! src/windows_secret_file.rs); it holds nothing that outlives this program.

use std::io::Write as _;
use std::sync::Arc;
use std::time::{Duration, Instant};

use ironrdp_server::CredentialValidator;
use zestssh_host_rdp::credential::{connect_file, Attended, Counted, OneEach};
use zestssh_host_rdp::frames::{Frame, FrameDisplay, FrameSource, Rect};
use zestssh_host_rdp::input::{Button, InputBridge, Injector};
use zestssh_host_rdp::question::Asks;
use zestssh_host_rdp::server::{anyone, loopback, serve, tls_server, SIGN_IN_TIME};
use zestssh_host_rdp::tls::fresh_identity;

const WIDTH: u16 = 640;
const HEIGHT: u16 = 480;
const SQUARE: u16 = 40;

/// The whole picture first, then a square that moves a step ten times a second.
struct MadeUp {
    sent_whole: bool,
    step: u16,
}

impl MadeUp {
    fn pixel(x: u16, y: u16) -> [u8; 4] {
        [(x % 256) as u8, (y % 256) as u8, ((x / 4 + y / 4) % 256) as u8, 255]
    }

    fn picture(&self) -> Vec<u8> {
        let mut bgra = Vec::with_capacity(usize::from(WIDTH) * usize::from(HEIGHT) * 4);
        let left = (self.step * 8) % (WIDTH - SQUARE);
        for y in 0..HEIGHT {
            for x in 0..WIDTH {
                let in_square = y >= 100 && y < 100 + SQUARE && x >= left && x < left + SQUARE;
                bgra.extend_from_slice(&if in_square { [255, 255, 255, 255] } else { Self::pixel(x, y) });
            }
        }
        bgra
    }
}

impl FrameSource for MadeUp {
    fn size(&self) -> (u16, u16) {
        (WIDTH, HEIGHT)
    }

    fn next(&mut self, wait: Duration) -> anyhow::Result<Option<Frame>> {
        let changed = if self.sent_whole {
            std::thread::sleep(wait.min(Duration::from_millis(100)));
            self.step = self.step.wrapping_add(1);
            // The row the square moves along.
            vec![Rect { x: 0, y: 100, width: WIDTH, height: SQUARE }]
        } else {
            self.sent_whole = true;
            vec![Rect { x: 0, y: 0, width: WIDTH, height: HEIGHT }]
        };
        Ok(Some(Frame { width: WIDTH, height: HEIGHT, stride: usize::from(WIDTH) * 4, bgra: self.picture(), changed }))
    }
}

/// A viewer's input, said on the output and done nowhere.
struct Said;

fn say(line: String) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{line}");
    let _ = out.flush();
}

impl Injector for Said {
    fn key(&mut self, scan_code: u16, extended: bool, down: bool) {
        say(format!("input key {scan_code:#x} {extended} {down}"));
    }
    fn unicode(&mut self, unit: u16, down: bool) {
        say(format!("input char {unit:#x} {down}"));
    }
    fn move_to(&mut self, x: u16, y: u16) {
        say(format!("input move {x},{y}"));
    }
    fn button(&mut self, button: Button, down: bool) {
        say(format!("input button {button:?} {down}"));
    }
    fn wheel(&mut self, vertical: i32, horizontal: i32) {
        say(format!("input wheel {vertical},{horizontal}"));
    }
}

/// Attended, played: nobody is asked; after [after] the answer is [yes], as a person at the screen would
/// give it (the service's question and its pauses are question.rs's, tested there).
struct Played {
    after: Duration,
    yes: bool,
}

impl Asks for Played {
    fn ask(&self) -> bool {
        say(format!("made_up_screen: asked; answering {} in {:?}", if self.yes { "Yes" } else { "No" }, self.after));
        std::thread::sleep(self.after);
        self.yes
    }
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (Some(port), Some(file)) = (args.first(), args.get(1)) else {
        anyhow::bail!("made_up_screen <port> <connect file> [seconds] [attended <ask seconds> yes|no <after seconds>]");
    };
    let port: u16 = port.parse()?;
    let seconds: u64 = match args.get(2) {
        Some(s) => s.parse()?,
        None => 120,
    };
    // Attended, played: the file says so, and each viewer with the secret waits for the played answer.
    let played = match (args.get(3).map(String::as_str), args.get(4), args.get(5).map(String::as_str), args.get(6)) {
        (None, ..) => None,
        (Some("attended"), Some(ask), Some(answer @ ("yes" | "no")), Some(after)) => {
            Some((ask.parse::<u16>()?, Played { after: Duration::from_secs(after.parse()?), yes: answer == "yes" }))
        }
        _ => anyhow::bail!("made_up_screen <port> <connect file> [seconds] [attended <ask seconds> yes|no <after seconds>]"),
    };
    let ask_seconds = played.as_ref().map(|(s, _)| *s);
    let file = std::path::PathBuf::from(file);
    let identity = fresh_identity()?;
    let fingerprint = identity.fingerprint.clone();
    // A new secret as each is taken, written where the first was (the service's way: OneEach).
    let tell = {
        let file = file.clone();
        move |secret: &str| -> anyhow::Result<()> {
            // (Written beside it and moved into place, so that a reader never finds half a file.)
            let beside = file.with_extension("writing");
            std::fs::write(&beside, connect_file(port, &fingerprint, secret, ask_seconds))?;
            std::fs::rename(&beside, &file)?;
            Ok(())
        }
    };
    let door = Arc::new(Counted::new(OneEach::new(tell)?));
    let lets_in: Arc<dyn CredentialValidator> = match played {
        Some((_, person)) => Arc::new(Attended::new(door.clone(), Arc::new(person))),
        None => door.clone(),
    };
    let mut server = tls_server(
        port,
        identity.acceptor,
        lets_in,
        FrameDisplay::new(MadeUp { sent_whole: false, step: 0 }),
        InputBridge::new(Said, WIDTH, HEIGHT),
    );
    say(format!(
        "made_up_screen: {WIDTH}x{HEIGHT} on 127.0.0.1:{port} for {seconds} s{}",
        if ask_seconds.is_some() { ", attended (played)" } else { "" }
    ));
    let ends = Instant::now() + Duration::from_secs(seconds);
    tokio::runtime::Builder::new_multi_thread().enable_all().build()?.block_on(async {
        let listener = tokio::net::TcpListener::bind(loopback(port)).await?;
        tokio::select! {
            served = serve(&mut server, listener, &door, SIGN_IN_TIME, None, &anyone) => served,
            () = tokio::time::sleep_until(ends.into()) => Ok(()),
        }
    })?;
    let _ = std::fs::remove_file(&file);
    say("made_up_screen: ended".to_owned());
    Ok(())
}
