//! A viewer without a window, to try a running zestssh-host-rdp on a test VM (tool/host/test_rdp_split_vm.ps1):
//! it connects under TLS, holding the server's certificate to the fingerprint given, gives the one-time
//! secret (read from the file named, so that it is in no command line), says what pictures it was sent
//! (their places and sizes, never their pixels), and sends the pointer to x, y. With [stay] it then stays
//! that many seconds, reading, and says whether the server closed the connection before they were over,
//! and how many pictures came in that time and how many bytes they were (for a measurement).
//!
//!   probe_client <host:port> <certificate SHA-256, or any> <file holding the secret> [x y [stay]]

#[path = "../tests/support/client.rs"]
mod client;

use std::time::Duration;

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (Some(address), Some(fingerprint), Some(secret_file)) = (args.first(), args.get(1), args.get(2)) else {
        anyhow::bail!("probe_client <host:port> <certificate SHA-256, or any> <file holding the secret> [x y [stay]]");
    };
    let secret = std::fs::read_to_string(secret_file)?.trim().to_owned();
    let held_to = (fingerprint != "any").then_some(fingerprint.as_str());
    let at: Option<(u16, u16)> = match (args.get(3), args.get(4)) {
        (Some(x), Some(y)) => Some((x.parse()?, y.parse()?)),
        _ => None,
    };
    let stay: Option<u64> = args.get(5).map(|s| s.parse()).transpose()?;
    tokio::runtime::Builder::new_current_thread().enable_all().build()?.block_on(async {
        let stream = tokio::net::TcpStream::connect(address).await?;
        let mut viewer = client::connect(stream, (1024, 768), held_to, &secret).await?;
        println!("connected: the certificate's SHA-256 is {}", viewer.fingerprint);
        println!("the screen: {}x{}", viewer.result.desktop_size.width, viewer.result.desktop_size.height);
        let seen = client::read_pictures(&mut viewer.framed, 1, Duration::from_secs(15)).await?;
        for p in &seen.pictures {
            println!(
                "a picture at {},{}: {}x{}, {} bits, codec {:?}, {} bytes",
                p.left, p.top, p.width, p.height, p.bits_per_pixel, p.codec, p.data.len()
            );
        }
        println!("pictures: {}", seen.pictures.len());
        if let Some((x, y)) = at {
            client::move_pointer(&mut viewer.framed, x, y).await?;
            // (Time for it to cross the server and the helper before this end closes.)
            tokio::time::sleep(Duration::from_millis(800)).await;
            println!("the pointer sent to {x},{y}");
        }
        if let Some(stay) = stay {
            let started = std::time::Instant::now();
            // (More pictures than can come: this reads until its time is over or the connection ends. One
            // read for the whole stay, so that a picture sent in pieces is never cut by this end.)
            match client::read_pictures(&mut viewer.framed, usize::MAX, Duration::from_secs(stay)).await {
                Ok(seen) => {
                    let bytes: usize = seen.pictures.iter().map(|p| p.data.len()).sum();
                    println!("stayed {} s", started.elapsed().as_secs());
                    println!("during the stay: {} pictures, {bytes} bytes of them", seen.pictures.len());
                }
                Err(_) => println!("closed by the server after {} s", started.elapsed().as_secs()),
            }
        }
        Ok(())
    })
}
