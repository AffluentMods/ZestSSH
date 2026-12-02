//! The Host's screen server program, Windows only for now (lib.rs). The Host installs it and registers
//! `winservice` as its service; the other modes are for test VMs. Never run it on a computer whose screen
//! is not a test's: it shows and drives that screen.
//!
//!   zestssh-host-rdp [port]                     one process: this session's screen over RDP on
//!                                               127.0.0.1 (3390 by default), for a test VM's session
//!   zestssh-host-rdp service [port] [file]      version B's split: run as SYSTEM, it starts the helper in
//!                                               the session at the console, as that person, and serves
//!                                               the helper's screen over RDP on 127.0.0.1, to one viewer
//!                                               after another; what a viewer needs to connect is written
//!                                               to [file], which only administrators and SYSTEM may open,
//!                                               with a new secret each time one is taken (without a file
//!                                               the secrets are said on the error stream: for a test
//!                                               alone)
//!   zestssh-host-rdp service <port> <file> attended [seconds]
//!                                               the same, attended: a viewer that gave the secret is
//!                                               sent the screen only once the person at it said Yes to
//!                                               the helper's question (question.rs; 60 seconds to answer
//!                                               where not given, No where they do not), and while it is
//!                                               there the helper shows a mark that stops it when clicked
//!   zestssh-host-rdp supervise <what `service` takes>
//!                                               `service`, started again whenever it ends: the service
//!                                               ends with its helper (the person signed out, the helper
//!                                               was ended, its screen changed size) and where nobody is
//!                                               at the console, and this starts it anew, with a new
//!                                               certificate and a new secret in the file each time
//!   zestssh-host-rdp winservice <what `service` takes>
//!                                               the same as a Windows service of its own (what the
//!                                               service control manager runs; windows_service.rs): Stop
//!                                               ends the service and its helper; the log is beside the
//!                                               connect file
//!
//! Both serve under TLS with a key and certificate made as they start (tls.rs), and say the certificate's
//! SHA-256, which a viewer holds it to, and the one-time secret a viewer must give (credential.rs; the
//! service makes a new one for each viewer).
//!   zestssh-host-rdp probe [x y [clsid]]        the split without RDP, for a test VM: run as SYSTEM, it
//!                                               starts the helper as `service` does, says what the helper
//!                                               sends for 3 seconds (the screen's size, the first picture,
//!                                               how many more), puts the pointer at x, y (123, 234 where
//!                                               not given), and ends; with a class id, the helper first
//!                                               writes into its log what COM answers it for that class
//!                                               (windows_pipes.rs, com_probe)
//!   zestssh-host-rdp helper <frames> <input> [<ask> <answer>]
//!                                               the helper, as the service starts it: the screen to the
//!                                               pipe <frames>, the viewer's input from the pipe <input>,
//!                                               and (attended) the service's questions from <ask>, the
//!                                               person's answers to <answer>; why it ended, and what was
//!                                               answered, is added to zestssh-host-rdp-helper.log in its
//!                                               account's temporary folder

#[cfg(windows)]
fn main() -> anyhow::Result<()> {
    // Before anything else: no library is looked for in the current folder or along PATH.
    zestssh_host_rdp::windows_pipes::safe_library_folders()?;
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("supervise") => run_supervisor(&args[1..]),
        Some("winservice") => zestssh_host_rdp::windows_service::run(args[1..].to_vec()),
        Some("service") => {
            // Attended: the word, then how long the person is given (the helper keeps it within its bounds).
            let attended = match (args.get(3).map(String::as_str), args.get(4)) {
                (Some("attended"), Some(seconds)) => Some(seconds.parse()?),
                (Some("attended"), None) => Some(zestssh_host_rdp::question::ASK_SECONDS),
                (Some(other), _) => anyhow::bail!("zestssh-host-rdp service [port] [file] [attended [seconds]]: not {other}"),
                (None, _) => None,
            };
            run_service(port(args.get(1))?, args.get(2).map(std::path::PathBuf::from), attended)
        }
        Some("probe") => {
            let at = match (args.get(1), args.get(2)) {
                (Some(x), Some(y)) => (x.parse()?, y.parse()?),
                _ => (123, 234),
            };
            run_probe(at, args.get(3).map(String::as_str))
        }
        Some("helper") => match (args.get(1), args.get(2)) {
            (Some(frames), Some(input)) => {
                // (The test VM's probe: what COM answers this process for a class, into the log.)
                let rest: Vec<&str> = args[3..].iter().map(String::as_str).collect();
                let (probes, rest): (Vec<&str>, Vec<&str>) = rest.into_iter().partition(|a| a.starts_with("com:"));
                for clsid in probes.iter().filter_map(|a| a.strip_prefix("com:")) {
                    let answer = zestssh_host_rdp::windows_pipes::com_probe(clsid).unwrap_or_else(|e| format!("{e:#}"));
                    helper_log(&format!("COM, asked for the class {clsid}: {answer}"));
                }
                let question = match rest.as_slice() {
                    [ask, answer] => Some((*ask, *answer)),
                    [] => None,
                    _ => anyhow::bail!("zestssh-host-rdp helper <frames pipe> <input pipe> [<ask pipe> <answer pipe>]"),
                };
                let ended = run_helper(frames, input, question);
                let (taken, refused, error) = zestssh_host_rdp::windows_input::sent_so_far();
                helper_log(&format!("input: {taken} taken by Windows, {refused} refused (last error {error})"));
                helper_log(&match &ended {
                    Ok(()) => "ended".to_string(),
                    Err(e) => format!("ended: {e:#}"),
                });
                ended
            }
            _ => anyhow::bail!("zestssh-host-rdp helper <frames pipe> <input pipe>"),
        },
        other => run_one(port(other.map(|_| &args[0]))?),
    }
}

#[cfg(windows)]
fn port(arg: Option<&String>) -> anyhow::Result<u16> {
    Ok(match arg {
        Some(p) => p.parse::<u16>()?,
        None => 3390,
    })
}

/// Serves [listener]'s connections (on 127.0.0.1, taken before anything was told: server.rs, listen_then),
/// one at a time; one that does not sign in in time is closed (server.rs).
#[cfg(windows)]
fn serve<D: ironrdp_server::CredentialValidator>(
    server: &mut ironrdp_server::RdpServer,
    listener: std::net::TcpListener,
    door: &zestssh_host_rdp::credential::Counted<D>,
    asks: Option<std::sync::Arc<dyn zestssh_host_rdp::question::Asks>>,
    admits: &dyn Fn(std::net::SocketAddr, std::net::SocketAddr) -> Result<(), String>,
) -> anyhow::Result<()> {
    use zestssh_host_rdp::server::{serve, SIGN_IN_TIME};
    listener.set_nonblocking(true)?;
    tokio::runtime::Builder::new_multi_thread().enable_all().build()?.block_on(async {
        let listener = tokio::net::TcpListener::from_std(listener)?;
        serve(server, listener, door, SIGN_IN_TIME, asks, admits).await
    })
}

/// The one-time secret said on the error stream: only where no file was named for it (the one-process mode,
/// a test's). The service writes it, with the port and the fingerprint, into a file only administrators and
/// SYSTEM read (windows_secret_file.rs), and says it nowhere.
#[cfg(windows)]
fn say_secret(secret: &str) {
    eprintln!("zestssh-host-rdp: one-time secret {secret}");
}

/// One process: capture and input here, in this session.
#[cfg(windows)]
fn run_one(port: u16) -> anyhow::Result<()> {
    use zestssh_host_rdp::frames::{FrameDisplay, FrameSource};
    use zestssh_host_rdp::input::InputBridge;
    use zestssh_host_rdp::credential::{fresh_secret, Counted, OneTime};
    use zestssh_host_rdp::server::tls_server;
    use zestssh_host_rdp::tls::fresh_identity;
    use zestssh_host_rdp::windows_capture::DxgiSource;
    use zestssh_host_rdp::windows_input::SendInputInjector;

    let source = DxgiSource::primary()?;
    let (width, height) = source.size();
    let input = InputBridge::new(SendInputInjector { width, height }, width, height);
    let identity = fresh_identity()?;
    let secret = fresh_secret()?;
    let door = std::sync::Arc::new(Counted::new(OneTime::new(secret.clone())));
    let (listener, ()) = zestssh_host_rdp::server::listen_then(port, |_| Ok(()))?;
    let mut server = tls_server(port, identity.acceptor, door.clone(), FrameDisplay::new(source), input);
    eprintln!("zestssh-host-rdp: serving {width}x{height} on 127.0.0.1:{port}, certificate SHA-256 {}", identity.fingerprint);
    say_secret(&secret);
    // (A test VM's mode, run as the person in their session: every connection is let try.)
    serve(&mut server, listener, &door, None, &zestssh_host_rdp::server::anyone)
}

#[cfg(windows)]
type FromHelper = zestssh_host_rdp::link::LinkSource<std::fs::File>;
#[cfg(windows)]
type ToHelper = zestssh_host_rdp::link::LinkInjector<std::fs::File>;

/// The helper started in the console's session, over a pipe each way: its screen, and where its input
/// goes. Where the helper ends, at any time, this process ends with it (and says so): the service never
/// waits on a helper that is gone.
#[cfg(windows)]
fn start_split(attended: bool, com: Option<&str>) -> anyhow::Result<(FromHelper, ToHelper, Option<(std::fs::File, std::fs::File)>)> {
    use zestssh_host_rdp::link::{LinkInjector, LinkSource};
    use zestssh_host_rdp::windows_pipes::{pipe_name, wait_for_exit, ConsoleUser, ServerPipe};

    let user = ConsoleUser::get()?;
    let frames_name = pipe_name("frames");
    let input_name = pipe_name("input");
    // Made before the helper starts, for its account alone (and SYSTEM): no name is left free to take.
    let frames = ServerPipe::create(&frames_name, true, &user.sid)?;
    let input = ServerPipe::create(&input_name, false, &user.sid)?;
    // Attended: two more, for the service's questions and the person's answers (question.rs).
    let (ask_name, answer_name) = (pipe_name("ask"), pipe_name("answer"));
    let question = if attended {
        Some((ServerPipe::create(&ask_name, false, &user.sid)?, ServerPipe::create(&answer_name, true, &user.sid)?))
    } else {
        None
    };
    let exe = std::env::current_exe()?;
    let mut arguments = format!("helper {frames_name} {input_name}");
    if attended {
        arguments.push_str(&format!(" {ask_name} {answer_name}"));
    }
    if let Some(clsid) = com {
        // (On a command line: hex digits and dashes, or nothing.)
        anyhow::ensure!(zestssh_host_rdp::windows_pipes::is_clsid(clsid), "not a class id: {clsid}");
        arguments.push_str(&format!(" com:{clsid}"));
    }
    let (pid, helper) = user.start(&exe, &arguments)?;
    eprintln!("zestssh-host-rdp: the helper is process {pid} in session {}", user.session);
    std::thread::spawn(move || {
        let code = wait_for_exit(&helper);
        eprintln!("zestssh-host-rdp: the helper ended (exit code {code}): ending with it");
        std::process::exit(3);
    });
    // The helper's session may lose the console while it lives (someone else takes the screen and the
    // keyboard, or the person's session is disconnected from them): the helper stays in a session nobody
    // is at. The service ends then, to be started again for whoever is at the console (supervise).
    let helpers = user.session;
    std::thread::spawn(move || loop {
        std::thread::sleep(std::time::Duration::from_secs(2));
        let now = zestssh_host_rdp::windows_pipes::console_session();
        if !zestssh_host_rdp::windows_pipes::still_at_the_console(helpers, now) {
            eprintln!("zestssh-host-rdp: the console is session {now}'s now, not the helper's ({helpers}): ending");
            std::process::exit(4);
        }
    });
    let from_helper = frames.accept(pid, Some(user.session))?;
    let to_helper = input.accept(pid, Some(user.session))?;
    eprintln!("zestssh-host-rdp: both pipes taken from the helper");
    let question = match question {
        Some((ask, answer)) => {
            let pipes = (ask.accept(pid, Some(user.session))?, answer.accept(pid, Some(user.session))?);
            eprintln!("zestssh-host-rdp: attended: the question's pipes taken from the helper");
            Some(pipes)
        }
        None => None,
    };
    Ok((LinkSource::open(from_helper)?, LinkInjector::new(to_helper), question))
}

/// The service: the helper's screen served over RDP, the viewer's input sent to it.
#[cfg(windows)]
fn run_service(port: u16, connect_file: Option<std::path::PathBuf>, attended: Option<u16>) -> anyhow::Result<()> {
    use zestssh_host_rdp::frames::{FrameDisplay, PartSource};
    use zestssh_host_rdp::credential::{Attended, Counted, OneEach};
    use zestssh_host_rdp::input::InputBridge;
    use zestssh_host_rdp::question::LinkAsks;
    use zestssh_host_rdp::server::tls_server;
    use zestssh_host_rdp::tls::fresh_identity;

    let (source, to_helper, question) = start_split(attended.is_some(), None)?;
    let (width, height) = source.screen_size();
    let input = InputBridge::new(to_helper, width, height);
    // A key and certificate for this run alone, in this process's memory (the service's, SYSTEM's).
    let identity = fresh_identity()?;
    // Attended: a viewer the door takes is let in only once the person said Yes to the helper's question,
    // and goes when they click the helper's mark. Attended with no way to ask: no service at all.
    let asks = zestssh_host_rdp::question::attended_asks(attended, question, |(to_helper, from_helper), seconds| {
        std::sync::Arc::new(LinkAsks::new(to_helper, from_helper, seconds))
    })?;
    // The port is taken first, and then a secret for each viewer, one after another: the first now, the next
    // as one is taken, each told where ZestSSH reads it through SSH (a file of administrators' and SYSTEM's
    // alone, written whole and put in place in one step) with the port and the fingerprint. A port that
    // cannot be taken: no file and no service. A file that cannot be written: no service (the first), or
    // nobody more let in (a later one).
    let fingerprint = identity.fingerprint.clone();
    let (listener, door) = zestssh_host_rdp::server::listen_then(port, move |port| {
        Ok(std::sync::Arc::new(Counted::new(OneEach::new(move |secret| match &connect_file {
            Some(path) => {
                use zestssh_host_rdp::windows_secret_file::{connect_file as contents, write_admin_only};
                // (What was written holds the secret: wiped from memory once it is in the file.)
                let mut text = contents(port, &fingerprint, secret, attended);
                let written = write_admin_only(path, text.as_bytes());
                zeroize::Zeroize::zeroize(&mut text);
                written
            }
            None => {
                say_secret(secret);
                Ok(())
            }
        })?)))
    })?;
    let lets_in: std::sync::Arc<dyn ironrdp_server::CredentialValidator> = match &asks {
        Some(asks) => std::sync::Arc::new(Attended::new(door.clone(), asks.clone())),
        None => door.clone(),
    };
    let mut server = tls_server(port, identity.acceptor, lets_in, FrameDisplay::new(source), input);
    eprintln!(
        "zestssh-host-rdp: serving the helper's {width}x{height} on 127.0.0.1:{port}{}, certificate SHA-256 {}",
        if attended.is_some() { ", attended" } else { "" },
        identity.fingerprint
    );
    // Only a program of SYSTEM or of an administrator (ZestSSH comes through an administrator's SSH session)
    // may hold a connection; any other is closed at once (peer.rs).
    serve(&mut server, listener, &door, asks, &zestssh_host_rdp::server::administrators_only)
}

/// How long after the service ended it is started again: at once would spin where it cannot start at
/// all (nobody at the console, the port taken).
#[cfg(windows)]
const START_AGAIN_AFTER: std::time::Duration = std::time::Duration::from_secs(3);

/// `service` with [arguments], started again whenever it ends, for as long as this runs. Each start is a
/// process of its own, so nothing of a service that ended is carried on: its key, its certificate, its
/// secret and its helper are all new. What a viewer needs is in the file again as soon as it is up.
#[cfg(windows)]
fn run_supervisor(arguments: &[String]) -> anyhow::Result<()> {
    use zestssh_host_rdp::windows_pipes::{someone_is_at_the_console, waiting_words};
    let exe = std::env::current_exe()?;
    let mut waiting = false;
    loop {
        // Not started for nobody: the service would only start, find nobody at the console and end.
        let someone = someone_is_at_the_console();
        if let Some(words) = waiting_words(waiting, someone) {
            eprintln!("zestssh-host-rdp: {words}");
        }
        waiting = !someone;
        if !someone {
            std::thread::sleep(START_AGAIN_AFTER);
            continue;
        }
        let ended = std::process::Command::new(&exe).arg("service").args(arguments).status();
        match ended {
            Ok(status) => eprintln!("zestssh-host-rdp: the service ended ({status}); starting it again"),
            Err(e) => eprintln!("zestssh-host-rdp: the service could not be started ({e}); trying again"),
        }
        std::thread::sleep(START_AGAIN_AFTER);
    }
}

/// The split without RDP: what the helper sends for 3 seconds, then the pointer put at [at].
#[cfg(windows)]
fn run_probe(at: (u16, u16), com: Option<&str>) -> anyhow::Result<()> {
    use std::time::{Duration, Instant};
    use zestssh_host_rdp::frames::{PartSource, WAIT};
    use zestssh_host_rdp::input::Injector;

    let (mut source, mut to_helper, _) = start_split(false, com)?;
    let (width, height) = source.screen_size();
    eprintln!("probe: the helper's screen is {width}x{height}");
    let until = Instant::now() + Duration::from_secs(3);
    let (mut pictures, mut parts, mut bytes, mut idle) = (0u32, 0usize, 0usize, 0u32);
    while Instant::now() < until {
        match source.next_parts(WAIT)? {
            Some(sent) => {
                pictures += 1;
                parts += sent.len();
                let size: usize = sent.iter().map(|p| p.bgra.len()).sum();
                bytes += size;
                if pictures == 1 {
                    // Pixels that are not black: a captured desktop has many, a failed capture none.
                    let lit: usize =
                        sent.iter().map(|p| p.bgra.chunks_exact(4).filter(|px| px[..3] != [0, 0, 0]).count()).sum();
                    let first = sent.first().map(|p| p.rect);
                    eprintln!(
                        "probe: the first picture: {} part(s), {size} bytes, first part {first:?}, {lit} pixels not black",
                        sent.len()
                    );
                }
            }
            None => idle += 1,
        }
    }
    eprintln!("probe: in 3 s: {pictures} picture(s), {parts} part(s), {bytes} bytes; {idle} time(s) nothing changed");
    to_helper.move_to(at.0, at.1);
    eprintln!("probe: the pointer sent to {},{}", at.0, at.1);
    // (Time for the helper to put it there before the pipes close.)
    std::thread::sleep(Duration::from_millis(500));
    eprintln!("probe: done");
    Ok(())
}

/// The helper: this session's screen to the service, the viewer's input from it, until the service goes.
#[cfg(windows)]
fn run_helper(frames: &str, input: &str, question: Option<(&str, &str)>) -> anyhow::Result<()> {
    use zestssh_host_rdp::frames::FrameSource;
    use zestssh_host_rdp::link::{serve_input, serve_screen};
    use zestssh_host_rdp::windows_capture::DxgiSource;
    use zestssh_host_rdp::windows_input::SendInputInjector;
    use zestssh_host_rdp::windows_pipes::open_client;

    let mut to_service = open_client(frames, true)?;
    let mut from_service = open_client(input, false)?;
    // Attended: the service's questions are shown to the person and answered, on a thread of their own,
    // until the service goes.
    if let Some((ask, answer)) = question {
        let (mut asks, answers) = (open_client(ask, false)?, open_client(answer, true)?);
        std::thread::spawn(move || {
            use zestssh_host_rdp::question::serve_questions;
            use zestssh_host_rdp::windows_question::{ask_person, ScreenMark};
            let answers = std::sync::Arc::new(std::sync::Mutex::new(answers));
            let mut mark = ScreenMark::new(helper_log);
            let ended = serve_questions(&mut asks, answers, ask_person, &mut mark, std::time::Instant::now, helper_log);
            if let Err(e) = ended {
                helper_log(&format!("the question's link ended: {e:#}"));
            }
        });
    }
    let mut source = DxgiSource::primary()?;
    source.said = helper_log;
    let (width, height) = source.size();
    let ui_access = zestssh_host_rdp::windows_pipes::current_ui_access().map(|on| on.to_string()).unwrap_or_else(|e| format!("{e:#}"));
    let (left, top) = source.origin();
    helper_log(&format!("started: the screen is {width}x{height} at {left},{top}; UI access: {ui_access}"));
    if (left, top) != (0, 0) {
        helper_log("the screen captured is not the primary one (which is at 0,0): the pointer is put on the primary one");
    }
    // What the helper was started with, for the test VM: the names of its variables (never their values,
    // but PATH's, which is no secret and is what a library would be looked for along).
    let mut names: Vec<String> = std::env::vars_os().map(|(name, _)| name.to_string_lossy().into_owned()).collect();
    names.sort_by_key(|name| name.to_ascii_uppercase());
    helper_log(&format!("environment: {}", names.join(" ")));
    helper_log(&format!("PATH is {}", std::env::var("PATH").unwrap_or_default()));
    let typing = std::thread::spawn(move || {
        let mut injector = SendInputInjector { width, height };
        serve_input(&mut from_service, &mut injector, width, height)
    });
    // Ends when the service stops reading (an error, as the pipe is gone), the capture fails or the screen
    // changes size. The screen's end is the helper's end: the thread that puts input in may still be
    // waiting for the service and is not waited for (it ends with the process), or a helper with no screen
    // would stay, the service with it, as if all were well.
    let screen = serve_screen(&mut source, &mut to_service);
    drop(to_service);
    drop(typing);
    screen
}

/// A line in the helper's own log (it has no window and no console): when, and [what]. Nothing of the
/// screen or of what is typed is ever in it. Its account's temporary folder is one other programs of that
/// account write in too: what is there under the log's name is written only where it is the helper's own
/// plain file, never a link to another (windows_secret_file::open_own_log); else the line is not kept.
#[cfg(windows)]
fn helper_log(what: &str) {
    use std::io::Write as _;
    let path = std::env::temp_dir().join("zestssh-host-rdp-helper.log");
    if let Ok(mut f) = zestssh_host_rdp::windows_secret_file::open_own_log(&path) {
        let at = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
        let _ = writeln!(f, "{at} {} {what}", std::process::id());
    }
}

#[cfg(not(windows))]
fn main() {
    eprintln!("zestssh-host-rdp: Windows first; Linux (the PipeWire portal) comes later.");
    std::process::exit(2);
}
