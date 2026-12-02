//! The whole server against what a client sends: the fuzz input is a client's bytes, fed to the
//! spike's server (IronRDP's acceptor, its MCS, capabilities and fast-path input, and our display and
//! input bridges) over an in-memory stream, then the end of the stream. What the server writes back is
//! read and dropped. A paused clock: a timeout of the server's jumps ahead. A panic, an oversized
//! allocation or a hang is a find.
#![no_main]
#[path = "../harness.rs"]
mod harness;
extern crate sancov_bounds;

use std::time::Duration;

use libfuzzer_sys::fuzz_target;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use zestssh_host_rdp::frames::{Frame, FrameDisplay, FrameSource};
use zestssh_host_rdp::input::{Button, InputBridge, Injector};
use zestssh_host_rdp::server::spike_server;

/// A still screen.
struct Still;

impl FrameSource for Still {
    fn size(&self) -> (u16, u16) {
        (64, 48)
    }
    fn next(&mut self, _wait: Duration) -> anyhow::Result<Option<Frame>> {
        Ok(None)
    }
}

/// Input that goes nowhere.
struct Nowhere;

impl Injector for Nowhere {
    fn key(&mut self, _: u16, _: bool, _: bool) {}
    fn unicode(&mut self, _: u16, _: bool) {}
    fn move_to(&mut self, _: u16, _: u16) {}
    fn button(&mut self, _: Button, _: bool) {}
    fn wheel(&mut self, _: i32, _: i32) {}
}

fuzz_target!(|data: &[u8]| {
    harness::init();
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().start_paused(true).build().unwrap();
    runtime.block_on(async {
        let (mut client, server_end) = tokio::io::duplex(1 << 16);
        let mut server = spike_server(0, FrameDisplay::new(Still), InputBridge::new(Nowhere, 64, 48));
        let input = data.to_vec();
        let feed = async move {
            let _ = client.write_all(&input).await;
            let _ = client.shutdown().await;
            let mut sink = [0u8; 4096];
            while let Ok(n) = client.read(&mut sink).await {
                if n == 0 {
                    break;
                }
            }
        };
        let _ = tokio::time::timeout(Duration::from_secs(30), async {
            let (_, _) = tokio::join!(feed, server.run_connection(server_end));
        })
        .await;
    });
});
