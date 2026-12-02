//! A fuzz find of the spike's server (fuzz/, server_connection): 19 bytes on which it spun one core,
//! until the client's end of the stream closed and long after. Where it spins: in IronRDP's server, or in
//! the spike's display (a source that returns at once).

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use zestssh_host_rdp::frames::{Frame, FrameDisplay, FrameSource};
use zestssh_host_rdp::input::{Button, InputBridge, Injector};
use zestssh_host_rdp::server::spike_server;

struct Still(Arc<AtomicBool>);

impl FrameSource for Still {
    fn size(&self) -> (u16, u16) {
        (64, 48)
    }
    fn next(&mut self, wait: Duration) -> anyhow::Result<Option<Frame>> {
        self.0.store(true, Ordering::SeqCst);
        std::thread::sleep(wait);
        Ok(None)
    }
}

struct Nowhere;

impl Injector for Nowhere {
    fn key(&mut self, _: u16, _: bool, _: bool) {}
    fn unicode(&mut self, _: u16, _: bool) {}
    fn move_to(&mut self, _: u16, _: u16) {}
    fn button(&mut self, _: Button, _: bool) {}
    fn wheel(&mut self, _: i32, _: i32) {}
}

const FOUND: [u8; 19] = [0x00, 0x03, 0x03, 0x00, 0x00, 0x9a, 0x0e, 0xe0, 0x00, 0x00, 0x00, 0x01, 0x07, 0xff, 0x00, 0xff, 0xf6, 0x7f, 0x75];

/// The server never asked for the screen (so not the spike's display) and was still on the connection,
/// spinning one core, 10 s after its client closed: IronRDP's ironrdp-async 0.10 (framed.rs,
/// read_by_hint) "read" a PDU its hint sized at 0 bytes and did not match (0 bytes), dropped it, and asked
/// again over the same bytes, with no await that waits, for ever. ironrdp-async 0.12.0 has a guard for it;
/// ironrdp-server 0.13.0 depends on 0.10.0, so the guard is backported (vendor/ironrdp-async). This test
/// keeps it: the connection ends at once.
#[test]
fn the_found_bytes_end_the_connection() {
    let asked = Arc::new(AtomicBool::new(false));
    let seen = asked.clone();
    let (done_tx, done_rx) = std::sync::mpsc::channel();
    // The server's connection is not Send (it holds Rcs): its own thread and runtime, and a deadline
    // here that a spin there cannot starve.
    std::thread::spawn(move || {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let result = rt.block_on(async {
            let (mut client, server_end) = tokio::io::duplex(1 << 16);
            let mut server = spike_server(0, FrameDisplay::new(Still(seen)), InputBridge::new(Nowhere, 64, 48));
            let feed = async move {
                client.write_all(&FOUND).await.unwrap();
                client.shutdown().await.unwrap();
                let mut sink = [0u8; 4096];
                while let Ok(n) = client.read(&mut sink).await {
                    if n == 0 {
                        break;
                    }
                }
            };
            let (_, served) = tokio::join!(feed, server.run_connection(server_end));
            format!("{served:?}")
        });
        let _ = done_tx.send(result);
    });
    let ended = done_rx.recv_timeout(Duration::from_secs(10));
    eprintln!("screen asked for: {}", asked.load(Ordering::SeqCst));
    eprintln!("server ended: {ended:?}");
    assert!(ended.is_ok(), "the server is still on the connection 10 s after its client closed");
}
