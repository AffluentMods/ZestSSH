//! The server's own TLS. Windows' own SSH server hands a connection to nothing but a TCP port (no named
//! pipe, no Unix socket: tried on the test VM, 24 November 2026), so version B listens on the loopback, and
//! every local account can reach that port: what is said on it is then the server's to protect. And
//! IronRDP's own client, as every current RDP client, refuses a server with no security at all.
//!
//! The identity is made as the server starts and lives in its memory alone: a key and a self-signed
//! certificate, new at every start, never written anywhere. Its fingerprint (the SHA-256 of the
//! certificate) is what a viewer holds it to: ZestSSH is to read it through SSH, as it reads version A's
//! VNC password, and take that certificate and no other.
//!
//! Who may connect is credential.rs's: a one-time secret read the same way, given inside this TLS.

use std::sync::Arc;

use anyhow::{Context, Result};
use rustls::pki_types::{PrivateKeyDer, PrivatePkcs8KeyDer};
use sha2::{Digest, Sha256};
use tokio_rustls::TlsAcceptor;

/// The server's key and certificate for this run, as what takes connections, and the certificate's
/// fingerprint.
pub struct TlsIdentity {
    pub acceptor: TlsAcceptor,
    /// The SHA-256 of the certificate (its DER), 64 lowercase hex digits.
    pub fingerprint: String,
}

/// The SHA-256 of [certificate_der], 64 lowercase hex digits.
pub fn fingerprint(certificate_der: &[u8]) -> String {
    Sha256::digest(certificate_der).iter().map(|b| format!("{b:02x}")).collect()
}

/// A new key and a self-signed certificate for it, in memory alone.
pub fn fresh_identity() -> Result<TlsIdentity> {
    let made = rcgen::generate_simple_self_signed(vec!["zestssh-host".to_string()]).context("the certificate")?;
    let certificate = made.cert.der().clone();
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(made.key_pair.serialize_der()));
    let fingerprint = fingerprint(&certificate);
    let config = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(vec![certificate], key)
        .context("the TLS configuration")?;
    Ok(TlsIdentity { acceptor: TlsAcceptor::from(Arc::new(config)), fingerprint })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_start_has_a_key_and_certificate_of_its_own() {
        let (a, b) = (fresh_identity().unwrap(), fresh_identity().unwrap());
        assert_eq!(a.fingerprint.len(), 64);
        assert!(a.fingerprint.chars().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase()));
        assert_ne!(a.fingerprint, b.fingerprint);
    }

    #[test]
    fn a_fingerprint_is_the_sha256_of_the_certificate() {
        // SHA-256 of "abc" (FIPS 180-2's example).
        assert_eq!(fingerprint(b"abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    }
}
