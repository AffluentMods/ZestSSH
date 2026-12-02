//! The server itself: IronRDP's, on this computer's loopback only. ZestSSH reaches it through SSH (a
//! tunnel to 127.0.0.1), as it reaches version A's VNC server; nothing listens on the network.

use std::net::{Ipv4Addr, SocketAddr};
use std::time::Duration;

use ironrdp_server::{CredentialValidator, RdpServer, RdpServerDisplay, RdpServerInputHandler};

use crate::credential::Counted;
use crate::question::Asks;

/// Where it listens: 127.0.0.1 and [port], never another address (there is no way to ask for one).
pub fn loopback(port: u16) -> SocketAddr {
    SocketAddr::from((Ipv4Addr::LOCALHOST, port))
}

/// Takes [port] on [loopback] first, and only then calls [then] with the port taken (the service writes the
/// connect file there, which tells ZestSSH where to go). The other way round, a file would name a port the
/// server does not hold yet, or never will (another program holds it): ZestSSH would be sent to whatever
/// listens there.
pub fn listen_then<T>(port: u16, then: impl FnOnce(u16) -> anyhow::Result<T>) -> anyhow::Result<(std::net::TcpListener, T)> {
    use anyhow::Context as _;
    let listener = std::net::TcpListener::bind(loopback(port)).with_context(|| format!("taking 127.0.0.1:{port}"))?;
    let taken = listener.local_addr()?.port();
    let made = then(taken)?;
    Ok((listener, made))
}

/// A server with no security at all (no TLS, no secret), for the fuzz targets and the tests alone: it lets
/// them reach what the server parses without a TLS handshake. The program never makes one: it serves
/// [tls_server] only.
pub fn spike_server(
    port: u16,
    display: impl RdpServerDisplay + 'static,
    input: impl RdpServerInputHandler + 'static,
) -> RdpServer {
    RdpServer::builder()
        .with_addr(loopback(port))
        .with_no_security()
        .with_input_handler(input)
        .with_display_handler(display)
        .build()
}

/// The server as the program runs it: on [loopback], what is said on it under the server's own TLS
/// ([acceptor], tls.rs), and let in only the viewer [door] takes (credential.rs: the one-time secret,
/// checked before a picture is sent or an input taken). A viewer holds the certificate to its fingerprint
/// before it gives the secret. Every local account can reach the port; none gets further without both.
pub fn tls_server(
    port: u16,
    acceptor: tokio_rustls::TlsAcceptor,
    door: std::sync::Arc<dyn ironrdp_server::CredentialValidator>,
    display: impl RdpServerDisplay + 'static,
    input: impl RdpServerInputHandler + 'static,
) -> RdpServer {
    RdpServer::builder()
        .with_addr(loopback(port))
        .with_tls(acceptor)
        .with_input_handler(input)
        .with_display_handler(display)
        .with_credential_validator(Some(door))
        .build()
}

/// How long a connection has to sign in (TLS, then the secret) before it is closed. ZestSSH does it in a
/// moment, through SSH's tunnel; whatever else connects to the port gets this long and no longer.
pub const SIGN_IN_TIME: Duration = Duration::from_secs(15);

/// Serves [listener]'s connections with [server], one at a time, for as long as the program runs.
///
/// Every local account can connect to the port, and the server takes one connection at a time: one that
/// connected and said nothing (or stopped halfway through TLS or the steps before the sign-in) would keep
/// every viewer out for as long as it liked. So a connection that [door] has not let in within
/// [sign_in_time] is closed and the next one taken. One that signed in stays for as long as the viewer
/// does. (Connections that only wait their turn can still slow a viewer down, each by up to that time; see
/// the handoff for what a full answer takes.)
///
/// Before any of that, [admits] is asked about each connection (its peer's address and the server's): one
/// it refuses (saying why) is closed at once, before a byte of it is read, so that it holds nothing up. The service asks
/// peer.rs (SYSTEM's and administrators' programs only: an administrator's SSH session).
///
/// Attended ([asks], question.rs): the viewer the person said Stop to (a click on the helper's mark) has its
/// connection closed, and [asks] is told as each connection ends, so that the mark goes with its viewer.
pub async fn serve<D: CredentialValidator>(
    server: &mut RdpServer,
    listener: tokio::net::TcpListener,
    door: &Counted<D>,
    sign_in_time: Duration,
    asks: Option<std::sync::Arc<dyn Asks>>,
    admits: &dyn Fn(SocketAddr, SocketAddr) -> Result<(), String>,
) -> anyhow::Result<()> {
    let at = listener.local_addr()?;
    let mut refused = Refusals::default();
    loop {
        let stream = match listener.accept().await {
            Ok((stream, peer)) => {
                if let Err(why) = admits(peer, at) {
                    // (Dropped: closed at once.)
                    drop(stream);
                    refused.one(&why);
                    continue;
                }
                stream
            }
            // (A connection gone before it was taken, on Windows: not the listener's end.)
            Err(e) => {
                eprintln!("zestssh-host-rdp: a connection could not be taken: {e}");
                tokio::time::sleep(Duration::from_millis(100)).await;
                continue;
            }
        };
        let before = door.let_in();
        let not_signed_in = async {
            tokio::time::sleep(sign_in_time).await;
            if door.let_in() != before {
                // Signed in: no limit of this kind.
                std::future::pending::<()>().await;
            }
        };
        let stopped = async {
            match &asks {
                // (Looked at ten times a second: the person's Stop comes over the helper's link.)
                Some(asks) => {
                    while !asks.stop_asked() {
                        tokio::time::sleep(Duration::from_millis(100)).await;
                    }
                }
                None => std::future::pending::<()>().await,
            }
        };
        tokio::select! {
            ended = server.run_connection(stream) => {
                if let Err(e) = ended {
                    eprintln!("zestssh-host-rdp: a connection ended: {e:#}");
                }
            }
            // (Dropping the connection's future closes its socket.)
            () = not_signed_in => {
                eprintln!("zestssh-host-rdp: a connection that did not sign in within {sign_in_time:?} was closed");
            }
            () = stopped => {
                eprintln!("zestssh-host-rdp: the person at the screen stopped the viewer: its connection was closed");
            }
        }
        if let Some(asks) = &asks {
            asks.ended();
        }
    }
}

/// Refused connections, said in the log at most every [Refusals::EVERY] (a program that keeps connecting
/// must not fill the disk with the log).
#[derive(Default)]
struct Refusals {
    since_said: u64,
    said_at: Option<std::time::Instant>,
}

impl Refusals {
    const EVERY: Duration = Duration::from_secs(10);

    fn one(&mut self, why: &str) {
        self.since_said += 1;
        if self.said_at.is_none_or(|at| at.elapsed() >= Self::EVERY) {
            eprintln!("zestssh-host-rdp: {} connection(s) closed at once; the last: {why}", self.since_said);
            self.since_said = 0;
            self.said_at = Some(std::time::Instant::now());
        }
    }
}

/// Every connection: for tests and the one-process mode of a test VM.
pub fn anyone(_: SocketAddr, _: SocketAddr) -> Result<(), String> {
    Ok(())
}

/// The service's: SYSTEM's and administrators' programs only (peer.rs).
#[cfg(windows)]
pub fn administrators_only(peer: SocketAddr, server: SocketAddr) -> Result<(), String> {
    let verdict = crate::peer::check(peer, server);
    match (verdict.admitted, verdict.pid) {
        (true, _) => Ok(()),
        (false, Some(pid)) => Err(format!("process {pid}: {}", verdict.why)),
        (false, None) => Err(verdict.why),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn it_listens_on_the_loopback_alone() {
        let a = loopback(3390);
        assert!(a.ip().is_loopback());
        assert_eq!(a.to_string(), "127.0.0.1:3390");
    }

    // The connect file tells ZestSSH where the server is: it is written only once the port is the server's.
    #[test]
    fn nothing_is_told_before_the_port_is_taken_and_never_where_it_cannot_be() {
        // Another program holds the port: nothing is told.
        let other = std::net::TcpListener::bind(loopback(0)).unwrap();
        let held = other.local_addr().unwrap().port();
        let mut told = false;
        let taken = listen_then(held, |_| {
            told = true;
            Ok(())
        });
        assert!(taken.is_err(), "a port another program holds was taken");
        assert!(!told, "told before the port was taken");
        // A port that is free: told the port taken, while it is held.
        let (listener, port) = listen_then(0, |port| {
            assert!(std::net::TcpListener::bind(loopback(port)).is_err(), "told before the port was held");
            Ok(port)
        })
        .unwrap();
        assert_eq!(listener.local_addr().unwrap().port(), port);
    }
}
