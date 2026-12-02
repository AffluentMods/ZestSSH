//! Every local account can connect to the server's port, and the server takes one connection at a time. A
//! connection that says nothing must not keep the next viewer out: it is closed when it has not signed in in
//! time (server.rs, serve). The server here listens on 127.0.0.1 and a port the system picks, for the test's
//! own client (IronRDP's, tests/support/client.rs); the screen is a made-up picture and input is counted.

mod support;

use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::io::AsyncReadExt;
use tokio::net::{TcpListener, TcpStream};
use zestssh_host_rdp::credential::{fresh_secret, Counted, OneTime};
use zestssh_host_rdp::frames::{Frame, FrameDisplay, FrameSource, Rect};
use zestssh_host_rdp::input::{Button, InputBridge, Injector};
use zestssh_host_rdp::server::{anyone, loopback, serve, tls_server};
use zestssh_host_rdp::tls::fresh_identity;

const WIDTH: u16 = 64;
const HEIGHT: u16 = 48;

/// One picture of the whole screen, then nothing changing.
struct OnePicture(bool);

impl FrameSource for OnePicture {
    fn size(&self) -> (u16, u16) {
        (WIDTH, HEIGHT)
    }
    fn next(&mut self, wait: Duration) -> anyhow::Result<Option<Frame>> {
        if self.0 {
            std::thread::sleep(wait.min(Duration::from_millis(20)));
            return Ok(None);
        }
        self.0 = true;
        let stride = usize::from(WIDTH) * 4;
        Ok(Some(Frame {
            width: WIDTH,
            height: HEIGHT,
            stride,
            bgra: vec![200u8; stride * usize::from(HEIGHT)],
            changed: vec![Rect { x: 0, y: 0, width: WIDTH, height: HEIGHT }],
        }))
    }
}

/// How many pointer moves came.
#[derive(Clone, Default)]
struct Moves(Arc<AtomicU32>);

impl Injector for Moves {
    fn key(&mut self, _: u16, _: bool, _: bool) {}
    fn unicode(&mut self, _: u16, _: bool) {}
    fn move_to(&mut self, _: u16, _: u16) {
        self.0.fetch_add(1, Ordering::SeqCst);
    }
    fn button(&mut self, _: Button, _: bool) {}
    fn wheel(&mut self, _: i32, _: i32) {}
}

/// The server's connection holds what is not Send: one thread, both ends on it.
fn on_one_thread<T>(run: impl std::future::Future<Output = T>) -> T {
    tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap().block_on(run)
}

/// Whether the server closed [stream]: its end, or an error, within 2 seconds.
async fn closed(stream: &mut TcpStream) -> bool {
    let mut buf = [0u8; 1];
    matches!(tokio::time::timeout(Duration::from_secs(2), stream.read(&mut buf)).await, Ok(Ok(0)) | Ok(Err(_)))
}

#[test]
fn a_connection_that_says_nothing_is_closed_and_the_viewer_behind_it_is_served() {
    let identity = fresh_identity().unwrap();
    let secret = fresh_secret().unwrap();
    let door = Arc::new(Counted::new(OneTime::new(secret.clone())));
    let (pictures, silent_closed, waited) = on_one_thread(async {
        let listener = TcpListener::bind(loopback(0)).await.unwrap();
        let at = listener.local_addr().unwrap();
        assert!(at.ip().is_loopback());
        let mut server = tls_server(
            0,
            identity.acceptor.clone(),
            door.clone(),
            FrameDisplay::new(OnePicture(false)),
            InputBridge::new(Moves::default(), WIDTH, HEIGHT),
        );
        let viewer = async {
            // First, one that connects and says nothing: it is the one being served.
            let mut silent = TcpStream::connect(at).await?;
            tokio::time::sleep(Duration::from_millis(200)).await;
            let started = Instant::now();
            // Behind it, a viewer with the certificate's fingerprint and the secret.
            let stream = TcpStream::connect(at).await?;
            let mut c = support::client::connect(stream, (WIDTH, HEIGHT), Some(&identity.fingerprint), &secret).await?;
            let seen = support::client::read_pictures(&mut c.framed, 1, Duration::from_secs(20)).await?;
            anyhow::Ok((seen.pictures.len(), closed(&mut silent).await, started.elapsed()))
        };
        tokio::select! {
            v = tokio::time::timeout(Duration::from_secs(20), viewer) => {
                v.expect("the viewer was kept waiting by a connection that said nothing").unwrap()
            }
            s = serve(&mut server, listener, &door, Duration::from_secs(2), None, &anyone) => panic!("the server ended: {s:?}"),
        }
    });
    assert!(pictures > 0, "the viewer was sent no picture");
    assert!(silent_closed, "the connection that said nothing was left open");
    // It waited for the silent one's time (2 s from when that one was taken), not less and not much more.
    assert!(waited > Duration::from_millis(1500) && waited < Duration::from_secs(10), "{waited:?}");
    assert_eq!(door.let_in(), 1);
}

// The service lets only programs of SYSTEM or of an administrator hold a connection (peer.rs). One it
// refuses is closed at once, before anything of it is read, and holds nobody up: the viewer behind a crowd of
// refused connections that say nothing is served at once, not after their sign-in time.
#[test]
fn a_connection_the_server_does_not_admit_is_closed_at_once_and_holds_nobody_up() {
    let identity = fresh_identity().unwrap();
    let secret = fresh_secret().unwrap();
    let door = Arc::new(Counted::new(OneTime::new(secret.clone())));
    // The test's stand-in for "a standard account's program": every connection but the viewer's.
    let viewer_port = Arc::new(std::sync::atomic::AtomicU16::new(0));
    let admits = {
        let viewer_port = viewer_port.clone();
        move |peer: std::net::SocketAddr, _: std::net::SocketAddr| {
            if peer.port() == viewer_port.load(Ordering::SeqCst) { Ok(()) } else { Err("not the viewer".to_owned()) }
        }
    };
    let (closed_at_once, pictures, waited) = on_one_thread(async {
        let listener = TcpListener::bind(loopback(0)).await.unwrap();
        let at = listener.local_addr().unwrap();
        let mut server = tls_server(
            0,
            identity.acceptor.clone(),
            door.clone(),
            FrameDisplay::new(OnePicture(false)),
            InputBridge::new(Moves::default(), WIDTH, HEIGHT),
        );
        let viewer = async {
            // Five that connect and say nothing, each closed at once.
            let mut silent = Vec::new();
            for _ in 0..5 {
                silent.push(TcpStream::connect(at).await?);
            }
            let mut closed_at_once = 0;
            for s in &mut silent {
                if closed(s).await {
                    closed_at_once += 1;
                }
            }
            // Then the viewer: served at once, though the sign-in time is 10 s.
            let started = Instant::now();
            let socket = tokio::net::TcpSocket::new_v4()?;
            socket.bind("127.0.0.1:0".parse().unwrap())?;
            viewer_port.store(socket.local_addr()?.port(), Ordering::SeqCst);
            let stream = socket.connect(at).await?;
            let mut c = support::client::connect(stream, (WIDTH, HEIGHT), Some(&identity.fingerprint), &secret).await?;
            let seen = support::client::read_pictures(&mut c.framed, 1, Duration::from_secs(20)).await?;
            anyhow::Ok((closed_at_once, seen.pictures.len(), started.elapsed()))
        };
        tokio::select! {
            v = tokio::time::timeout(Duration::from_secs(30), viewer) => v.expect("the viewer did not finish").unwrap(),
            s = serve(&mut server, listener, &door, Duration::from_secs(10), None, &admits) => panic!("the server ended: {s:?}"),
        }
    });
    assert_eq!(closed_at_once, 5, "a connection that was not admitted was left open");
    assert!(pictures > 0, "the viewer was sent no picture");
    assert!(waited < Duration::from_secs(5), "the viewer waited behind connections that were not admitted: {waited:?}");
    assert_eq!(door.let_in(), 1);
}

#[test]
fn a_viewer_that_signed_in_is_not_closed_when_the_sign_in_time_is_over() {
    let identity = fresh_identity().unwrap();
    let secret = fresh_secret().unwrap();
    let door = Arc::new(Counted::new(OneTime::new(secret.clone())));
    let moves = Moves::default();
    let came = moves.0.clone();
    on_one_thread(async {
        let listener = TcpListener::bind(loopback(0)).await.unwrap();
        let at = listener.local_addr().unwrap();
        let mut server = tls_server(
            0,
            identity.acceptor.clone(),
            door.clone(),
            FrameDisplay::new(OnePicture(false)),
            InputBridge::new(moves, WIDTH, HEIGHT),
        );
        let viewer = async {
            let stream = TcpStream::connect(at).await?;
            let mut c = support::client::connect(stream, (WIDTH, HEIGHT), Some(&identity.fingerprint), &secret).await?;
            support::client::read_pictures(&mut c.framed, 1, Duration::from_secs(20)).await?;
            // Well past the sign-in time (1 s), the viewer's input still arrives.
            tokio::time::sleep(Duration::from_secs(3)).await;
            support::client::move_pointer(&mut c.framed, 10, 20).await?;
            for _ in 0..300 {
                if came.load(Ordering::SeqCst) > 0 {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
            anyhow::Ok(())
        };
        tokio::select! {
            v = tokio::time::timeout(Duration::from_secs(40), viewer) => v.expect("the viewer did not finish").unwrap(),
            s = serve(&mut server, listener, &door, Duration::from_secs(1), None, &anyone) => panic!("the server ended: {s:?}"),
        }
    });
    assert_eq!(came.load(Ordering::SeqCst), 1, "the pointer move of a viewer that signed in did not arrive");
}

/// A person who says Yes to every viewer, and Stop when the test says so; how often it was told that a
/// connection ended.
#[derive(Default)]
struct Person {
    stop: std::sync::atomic::AtomicBool,
    ended: AtomicU32,
}

impl zestssh_host_rdp::question::Asks for Person {
    fn ask(&self) -> bool {
        true
    }
    fn stop_asked(&self) -> bool {
        self.stop.load(Ordering::SeqCst)
    }
    fn ended(&self) {
        self.stop.store(false, Ordering::SeqCst);
        self.ended.fetch_add(1, Ordering::SeqCst);
    }
}

// Attended: the person's Stop (a click on the helper's mark) closes the viewer's connection, and the
// server says so when it has gone; the next viewer is served.
#[test]
fn the_viewer_the_person_said_stop_to_has_its_connection_closed() {
    use zestssh_host_rdp::credential::{Attended, OneEach};
    let identity = fresh_identity().unwrap();
    let told = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let to = told.clone();
    let door = Arc::new(Counted::new(
        OneEach::new(move |secret| {
            to.lock().unwrap().push(secret.to_owned());
            Ok(())
        })
        .unwrap(),
    ));
    let person = Arc::new(Person::default());
    let (stayed, gone_after, ended, second) = on_one_thread(async {
        let listener = TcpListener::bind(loopback(0)).await.unwrap();
        let at = listener.local_addr().unwrap();
        let mut server = tls_server(
            0,
            identity.acceptor.clone(),
            Arc::new(Attended::new(door.clone(), person.clone())),
            FrameDisplay::new(OnePicture(false)),
            InputBridge::new(Moves::default(), WIDTH, HEIGHT),
        );
        let viewer = async {
            let secret = told.lock().unwrap()[0].clone();
            let stream = TcpStream::connect(at).await?;
            let mut c = support::client::connect(stream, (WIDTH, HEIGHT), Some(&identity.fingerprint), &secret).await?;
            support::client::read_pictures(&mut c.framed, 1, Duration::from_secs(20)).await?;
            // Nobody said Stop: after a second it is still there (nothing more comes; the read times out).
            let stayed = support::client::read_pictures(&mut c.framed, 1, Duration::from_secs(1)).await.is_ok();
            // The person says Stop: the connection ends (the read fails), soon.
            let said = Instant::now();
            person.stop.store(true, Ordering::SeqCst);
            let mut gone_after = None;
            for _ in 0..50 {
                if support::client::read_pictures(&mut c.framed, 1, Duration::from_millis(100)).await.is_err() {
                    gone_after = Some(said.elapsed());
                    break;
                }
            }
            let ended = person.ended.load(Ordering::SeqCst);
            // And the next viewer, with the next secret, is served.
            let next = told.lock().unwrap().last().unwrap().clone();
            let stream = TcpStream::connect(at).await?;
            let mut c = support::client::connect(stream, (WIDTH, HEIGHT), Some(&identity.fingerprint), &next).await?;
            let second = support::client::read_pictures(&mut c.framed, 1, Duration::from_secs(20)).await?.pictures.len();
            anyhow::Ok((stayed, gone_after, ended, second))
        };
        tokio::select! {
            v = tokio::time::timeout(Duration::from_secs(60), viewer) => v.expect("the viewer did not finish").unwrap(),
            s = serve(&mut server, listener, &door, Duration::from_secs(5), Some(person.clone()), &anyone) => panic!("the server ended: {s:?}"),
        }
    });
    assert!(stayed, "the viewer was closed though nobody said Stop");
    assert!(gone_after.is_some_and(|after| after < Duration::from_secs(3)), "after Stop the viewer stayed: {gone_after:?}");
    assert_eq!(ended, 1, "the server did not say the viewer had gone");
    assert!(second > 0, "the next viewer was sent no picture");
}

#[test]
fn a_connection_that_gives_a_wrong_secret_does_not_count_as_signed_in() {
    let door = Counted::new(OneTime::new(fresh_secret().unwrap()));
    use ironrdp_server::{CredentialDecision, CredentialValidator, Credentials};
    let wrong = Credentials { username: "zestssh".into(), password: fresh_secret().unwrap(), domain: None };
    let decision = on_one_thread(door.validate(&wrong)).unwrap();
    assert_eq!(decision, CredentialDecision::Reject);
    assert_eq!(door.let_in(), 0);
}
