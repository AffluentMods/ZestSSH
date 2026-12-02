//! The whole server against a real client (IronRDP's own, tests/support/client.rs), in this process: under
//! the server's TLS, held to its certificate's fingerprint, the client is sent the screen and its pointer
//! move reaches what puts input in. No screen is captured and nothing is typed: the screen is a made-up
//! picture, the input is written down.

mod support;

use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use zestssh_host_rdp::credential::{fresh_secret, OneEach, OneTime};
use zestssh_host_rdp::frames::{Frame, FrameDisplay, FrameSource, Rect};
use zestssh_host_rdp::input::{Button, InputBridge, Injector};
use zestssh_host_rdp::server::tls_server;
use zestssh_host_rdp::tls::{fresh_identity, TlsIdentity};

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
        let mut bgra = vec![0u8; stride * usize::from(HEIGHT)];
        for (i, px) in bgra.chunks_exact_mut(4).enumerate() {
            px.copy_from_slice(&[(i % 251) as u8, (i % 241) as u8, (i % 239) as u8, 255]);
        }
        Ok(Some(Frame {
            width: WIDTH,
            height: HEIGHT,
            stride,
            bgra,
            changed: vec![Rect { x: 0, y: 0, width: WIDTH, height: HEIGHT }],
        }))
    }
}

/// What a viewer's input would put in, written down.
#[derive(Clone, Default)]
struct WrittenDown(Arc<Mutex<Vec<String>>>);

impl Injector for WrittenDown {
    fn key(&mut self, scan_code: u16, _: bool, down: bool) {
        self.0.lock().unwrap().push(format!("key {scan_code:#x} {down}"));
    }
    fn unicode(&mut self, unit: u16, down: bool) {
        self.0.lock().unwrap().push(format!("char {unit:#x} {down}"));
    }
    fn move_to(&mut self, x: u16, y: u16) {
        self.0.lock().unwrap().push(format!("move {x},{y}"));
    }
    fn button(&mut self, button: Button, down: bool) {
        self.0.lock().unwrap().push(format!("{button:?} {down}"));
    }
    fn wheel(&mut self, vertical: i32, horizontal: i32) {
        self.0.lock().unwrap().push(format!("wheel {vertical},{horizontal}"));
    }
}

/// The server as the program makes it: [identity]'s TLS, [secret] to be let in, the made-up screen, and
/// input written down.
fn server(identity: &TlsIdentity, secret: &str, input: WrittenDown) -> ironrdp_server::RdpServer {
    tls_server(
        0,
        identity.acceptor.clone(),
        Arc::new(OneTime::new(secret.to_owned())),
        FrameDisplay::new(OnePicture(false)),
        InputBridge::new(input, WIDTH, HEIGHT),
    )
}

/// The server's connection holds what is not Send: one thread, both ends on it.
fn on_one_thread<T>(run: impl std::future::Future<Output = T>) -> T {
    tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap().block_on(run)
}

#[test]
fn a_client_holding_the_certificate_to_its_fingerprint_and_giving_the_secret_sees_the_screen_and_moves_the_pointer() {
    let identity = fresh_identity().unwrap();
    let secret = fresh_secret().unwrap();
    let input = WrittenDown::default();
    let taken = input.0.clone();
    let (size, shown, seen) = on_one_thread(async {
        let (client_end, server_end) = tokio::io::duplex(1 << 20);
        let mut server = server(&identity, &secret, input);
        let viewer = async {
            let mut c = support::client::connect(client_end, (WIDTH, HEIGHT), Some(&identity.fingerprint), &secret).await?;
            let seen = support::client::read_pictures(&mut c.framed, 1, Duration::from_secs(20)).await?;
            support::client::move_pointer(&mut c.framed, 10, 20).await?;
            for _ in 0..500 {
                if !taken.lock().unwrap().is_empty() {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
            anyhow::Ok((c.result.desktop_size, c.fingerprint, seen))
        };
        tokio::select! {
            v = viewer => v.unwrap(),
            s = server.run_connection(server_end) => panic!("the server ended first: {s:?}"),
        }
    });
    assert_eq!((size.width, size.height), (WIDTH, HEIGHT));
    assert_eq!(shown, identity.fingerprint, "the certificate the server showed is the one it made");
    assert!(!seen.pictures.is_empty(), "no picture came: {:?}", seen.others);
    let said: Vec<_> = seen.pictures.iter().map(|p| (p.left, p.top, p.width, p.height, p.bits_per_pixel, p.codec, p.data.len())).collect();
    eprintln!("pictures (left, top, width, height, bits, codec, bytes): {said:?}");
    // Every picture lies on the screen, and the first is at its corner.
    for p in &seen.pictures {
        assert!(p.width > 0 && p.height > 0 && p.left + p.width <= WIDTH && p.top + p.height <= HEIGHT, "{said:?}");
        assert!(!p.data.is_empty());
    }
    assert_eq!((seen.pictures[0].left, seen.pictures[0].top), (0, 0), "{said:?}");
    assert_eq!(*taken.lock().unwrap(), ["move 10,20"]);
}

#[test]
fn a_client_holding_another_fingerprint_does_not_go_on_and_gives_no_secret() {
    let identity = fresh_identity().unwrap();
    let secret = fresh_secret().unwrap();
    let other = fresh_identity().unwrap().fingerprint;
    let input = WrittenDown::default();
    let taken = input.0.clone();
    let refused = on_one_thread(async {
        let (client_end, server_end) = tokio::io::duplex(1 << 20);
        let mut server = server(&identity, &secret, input);
        let viewer = async { support::client::connect(client_end, (WIDTH, HEIGHT), Some(&other), &secret).await.err() };
        tokio::select! {
            v = viewer => v,
            _ = server.run_connection(server_end) => None,
        }
    });
    let why = format!("{:#}", refused.expect("the viewer went on with a certificate that is not the server's"));
    assert!(why.contains("TLS"), "{why}");
    assert!(taken.lock().unwrap().is_empty());
}

// Every local account reaches the port, and the fingerprint is no secret: without the one-time secret a
// viewer is sent no picture and its input goes nowhere.
#[test]
fn a_client_without_the_secret_is_sent_nothing_and_its_input_goes_nowhere() {
    for wrong in [String::new(), fresh_secret().unwrap()] {
        let identity = fresh_identity().unwrap();
        let secret = fresh_secret().unwrap();
        let input = WrittenDown::default();
        let taken = input.0.clone();
        let pictures = on_one_thread(async {
            let (client_end, server_end) = tokio::io::duplex(1 << 20);
            let mut server = server(&identity, &secret, input);
            let viewer = async {
                // Refused as it connects, or let through the last steps and then sent nothing.
                let Ok(mut c) = support::client::connect(client_end, (WIDTH, HEIGHT), Some(&identity.fingerprint), &wrong).await
                else {
                    return 0;
                };
                let seen = support::client::read_pictures(&mut c.framed, 1, Duration::from_secs(2)).await;
                let _ = support::client::move_pointer(&mut c.framed, 10, 20).await;
                tokio::time::sleep(Duration::from_millis(200)).await;
                seen.map(|s| s.pictures.len()).unwrap_or(0)
            };
            tokio::join!(viewer, async {
                let _ = tokio::time::timeout(Duration::from_secs(5), server.run_connection(server_end)).await;
            })
            .0
        });
        assert_eq!(pictures, 0, "a picture sent to a viewer that gave {:?}", if wrong.is_empty() { "nothing" } else { "another secret" });
        assert!(taken.lock().unwrap().is_empty(), "input taken: {:?}", taken.lock().unwrap());
    }
}

// The service's door (OneEach): one viewer after another on one server, a secret each. The made-up screen
// sends its one picture to the first viewer and nothing after, so what the second sees is the screen the
// server kept.
#[test]
fn a_second_viewer_gets_in_with_the_next_secret_alone_and_is_sent_the_whole_screen() {
    let identity = fresh_identity().unwrap();
    let told = Arc::new(Mutex::new(Vec::<String>::new()));
    let to = told.clone();
    let door = Arc::new(
        OneEach::new(move |secret| {
            to.lock().unwrap().push(secret.to_owned());
            Ok(())
        })
        .unwrap(),
    );
    let input = WrittenDown::default();
    let (first, again, second) = on_one_thread(async {
        let mut server = tls_server(
            0,
            identity.acceptor.clone(),
            door,
            FrameDisplay::new(OnePicture(false)),
            InputBridge::new(input, WIDTH, HEIGHT),
        );
        // What a viewer giving [secret] is sent in the time it is given: its pictures' places.
        async fn view(
            server: &mut ironrdp_server::RdpServer,
            identity: &TlsIdentity,
            secret: &str,
            wait: Duration,
        ) -> Vec<(u16, u16, u16, u16)> {
            let (client_end, server_end) = tokio::io::duplex(1 << 20);
            let viewer = async {
                let Ok(mut c) = support::client::connect(client_end, (WIDTH, HEIGHT), Some(&identity.fingerprint), secret).await
                else {
                    return Vec::new();
                };
                let seen = support::client::read_pictures(&mut c.framed, 1, wait).await;
                seen.map(|s| s.pictures.iter().map(|p| (p.left, p.top, p.width, p.height)).collect()).unwrap_or_default()
            };
            tokio::select! {
                v = viewer => v,
                _ = tokio::time::sleep(wait + Duration::from_secs(5)) => Vec::new(),
                _ = server.run_connection(server_end) => Vec::new(),
            }
        }
        let secret = told.lock().unwrap()[0].clone();
        let first = view(&mut server, &identity, &secret, Duration::from_secs(20)).await;
        // The secret the first viewer used, given again.
        let again = view(&mut server, &identity, &secret, Duration::from_secs(2)).await;
        let next = told.lock().unwrap().last().unwrap().clone();
        assert_ne!(next, secret);
        let second = view(&mut server, &identity, &next, Duration::from_secs(20)).await;
        (first, again, second)
    });
    assert!(!first.is_empty(), "the first viewer was sent no picture");
    assert!(again.is_empty(), "a picture sent for a secret that was used: {again:?}");
    assert_eq!(told.lock().unwrap().len(), 3, "a secret is told as each is taken, and for nothing else");
    // The second viewer's pictures cover the whole screen (the server cuts a picture into tiles).
    assert!(!second.is_empty(), "the second viewer was sent no picture");
    let (right, bottom) = second.iter().fold((0, 0), |(r, b), p| (r.max(p.0 + p.2), b.max(p.1 + p.3)));
    assert!(second.iter().any(|p| (p.0, p.1) == (0, 0)) && (right, bottom) == (WIDTH, HEIGHT), "{second:?}");
}

#[test]
fn a_client_that_asks_for_no_tls_is_refused() {
    // A client's opening X.224 Connection Request asking for RDP's own old security (no TLS).
    const NO_TLS: [u8; 19] =
        [0x03, 0x00, 0x00, 0x13, 0x0e, 0xe0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00];
    let identity = fresh_identity().unwrap();
    let secret = fresh_secret().unwrap();
    let input = WrittenDown::default();
    let answer = on_one_thread(async {
        let (mut client_end, server_end) = tokio::io::duplex(1 << 20);
        let mut server = server(&identity, &secret, input);
        let viewer = async {
            client_end.write_all(&NO_TLS).await.unwrap();
            let mut answer = Vec::new();
            let mut buf = [0u8; 256];
            // What the server says, then its end of the connection.
            while let Ok(Ok(n)) = tokio::time::timeout(Duration::from_secs(5), client_end.read(&mut buf)).await {
                if n == 0 {
                    break;
                }
                answer.extend_from_slice(&buf[..n]);
                if answer.len() >= 19 {
                    break;
                }
            }
            answer
        };
        tokio::select! {
            v = viewer => v,
            _ = server.run_connection(server_end) => Vec::new(),
        }
    });
    // Either nothing at all, or a Connection Confirm that carries a negotiation failure (type 3), never a
    // negotiation response (type 2) that goes on without TLS.
    if answer.len() >= 12 {
        assert_eq!(answer[11], 0x03, "the server went on without TLS: {answer:02x?}");
    }
}

/// What the server answers to a client's opening X.224 Connection Request that asks for the security
/// protocols [requested] (RDP_NEG_REQ: 1 TLS, 2 CredSSP, 8 CredSSP EX): at most its first 19 bytes.
fn answer_to_a_request_for(requested: u8) -> Vec<u8> {
    let request: [u8; 19] =
        [0x03, 0x00, 0x00, 0x13, 0x0e, 0xe0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x08, 0x00, requested, 0x00, 0x00, 0x00];
    let identity = fresh_identity().unwrap();
    let secret = fresh_secret().unwrap();
    on_one_thread(async {
        let (mut client_end, server_end) = tokio::io::duplex(1 << 20);
        let mut server = server(&identity, &secret, WrittenDown::default());
        let viewer = async {
            client_end.write_all(&request).await.unwrap();
            let mut answer = Vec::new();
            let mut buf = [0u8; 256];
            while let Ok(Ok(n)) = tokio::time::timeout(Duration::from_secs(5), client_end.read(&mut buf)).await {
                if n == 0 {
                    break;
                }
                answer.extend_from_slice(&buf[..n]);
                if answer.len() >= 19 {
                    break;
                }
            }
            answer
        };
        tokio::select! {
            v = viewer => v,
            _ = server.run_connection(server_end) => Vec::new(),
        }
    })
}

// The sign-in is TLS and the one-time secret, never CredSSP (NLA). The code that speaks CredSSP (sspi, picky
// and the pre-release crypto crates under them) is in the build through IronRDP, and is reached only where
// a server offers CredSSP: this one must never pick it, whatever a client asks for.
#[test]
fn a_client_that_asks_for_credssp_is_given_tls_alone_or_refused() {
    for (requested, what) in [(0x03, "TLS or CredSSP"), (0x02, "CredSSP alone"), (0x0b, "TLS, CredSSP or CredSSP EX"), (0x0a, "CredSSP or CredSSP EX")] {
        let answer = answer_to_a_request_for(requested);
        eprintln!("asked for {what} ({requested:#04x}): {answer:02x?}");
        // Nothing at all, a negotiation failure (type 3), or a response (type 2) that selects TLS (1) and
        // nothing else.
        if answer.len() >= 19 && answer[11] == 0x02 {
            let selected = u32::from_le_bytes([answer[15], answer[16], answer[17], answer[18]]);
            assert_eq!(selected, 1, "asked for {what}, the server selected {selected:#x}: {answer:02x?}");
        } else if answer.len() >= 12 {
            assert_eq!(answer[11], 0x03, "asked for {what}: {answer:02x?}");
        }
    }
    // (And the request the test's own client makes, TLS alone, is answered with TLS: the check above reads
    // the answer where it is.)
    let answer = answer_to_a_request_for(0x01);
    assert!(answer.len() >= 19 && answer[11] == 0x02 && answer[15..19] == [1, 0, 0, 0], "{answer:02x?}");
}
