//! Who may connect: a one-time secret. Every local account can reach the server's loopback port (tls.rs
//! says why it is a port), so the server lets in only a viewer that gives the secret it made, and only
//! once: 32 bytes from the operating system, never written by the server anywhere but where an
//! administrator reads it. ZestSSH is to read it through SSH, signed in as an admin, with the certificate's
//! fingerprint, as it reads version A's VNC password; nobody types it.
//!
//! The viewer sends it as RDP's password, inside TLS, after it has held the server's certificate to its
//! fingerprint: so it goes to the server and nobody else. A wrong secret is refused before a picture is
//! sent or an input taken, and does not use the right one up; the right one is taken once, so a secret
//! seen later opens nothing.
//!
//! The service ([OneEach]) makes the next secret as one is taken and puts it where the first was, so it
//! serves one viewer after another without starting again, each with a secret of its own. The one-process
//! mode ([OneTime], a test's) has one secret and one viewer.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

use anyhow::{anyhow, Result};
use ironrdp_server::{CredentialDecision, CredentialValidationError, CredentialValidator, Credentials};

/// The name a viewer signs in with (RDP asks for one; the secret is what is checked).
pub const VIEWER: &str = "zestssh";

/// A new secret: 32 bytes from the operating system, as 64 lowercase hex digits.
pub fn fresh_secret() -> Result<String> {
    let mut bytes = zeroize::Zeroizing::new([0u8; 32]);
    rustls::crypto::aws_lc_rs::default_provider()
        .secure_random
        .fill(&mut bytes[..])
        .map_err(|_| anyhow!("the operating system gave no random bytes"))?;
    // Written straight into one string of its final size, so that no copy of the secret is left in memory
    // that was let go (the bytes are wiped as they go out of use; the string where it is used up).
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(64);
    for b in bytes.iter() {
        out.push(char::from(HEX[usize::from(b >> 4)]));
        out.push(char::from(HEX[usize::from(b & 15)]));
    }
    Ok(out)
}

/// What ZestSSH is to read before every connection (the service writes it where only administrators and
/// SYSTEM read: windows_secret_file.rs): the port, the certificate's SHA-256 and the one-time secret, as
/// JSON (each is digits or hex digits: nothing to escape); and whether the person at the screen is asked
/// first, with the seconds they have as the helper holds them ([ask_seconds], attended mode:
/// question.rs), so that ZestSSH says it waits for them, waits as long, and says a refusal as theirs.
pub fn connect_file(port: u16, certificate_sha256: &str, secret: &str, ask_seconds: Option<u16>) -> String {
    let asked = match ask_seconds {
        Some(s) => format!(
            ", \"attended\": true, \"askSeconds\": {}",
            s.clamp(crate::question::LEAST_SECONDS, crate::question::MOST_SECONDS)
        ),
        None => ", \"attended\": false".to_owned(),
    };
    format!(
        "{{\"zestsshHostRdp\": 1, \"port\": {port}, \"certificateSha256\": \"{certificate_sha256}\", \"secret\": \"{secret}\"{asked}}}\n"
    )
}

/// Whether [a] is [b], in a time that does not say where they differ (subtle's comparison, which the
/// optimiser is kept from turning into one that stops at the first difference). A length that differs is
/// said at once: every secret is 64 hex digits, so the length tells nothing.
fn same(a: &[u8], b: &[u8]) -> bool {
    use subtle::ConstantTimeEq;
    a.len() == b.len() && bool::from(a.ct_eq(b))
}

/// Lets in the viewer that gives [secret], once.
pub struct OneTime {
    // (Wiped from memory when the door goes.)
    secret: zeroize::Zeroizing<String>,
    used: AtomicBool,
}

impl OneTime {
    pub fn new(secret: String) -> Self {
        Self { secret: zeroize::Zeroizing::new(secret), used: AtomicBool::new(false) }
    }

    /// Whether this sign-in is let in: the viewer's name, the secret, and the secret not used before.
    pub fn takes(&self, username: &str, password: &str) -> bool {
        // (No secret at all never matches, whatever is given.)
        if self.secret.is_empty() || username != VIEWER || !same(password.as_bytes(), self.secret.as_bytes()) {
            return false;
        }
        !self.used.swap(true, Ordering::SeqCst)
    }
}

/// Lets in one viewer for each secret, one after another: the secret of the moment is taken once, and as
/// it is taken the next one is made and given to [tell], which puts it where an administrator reads it
/// (the service's file, windows_secret_file.rs). So ZestSSH reads a secret for each connection it makes,
/// and one that was used, or seen later, opens nothing.
pub struct OneEach {
    // (Wiped from memory as it is used up, and when the door goes.)
    now: std::sync::Mutex<zeroize::Zeroizing<String>>,
    tell: Box<dyn Fn(&str) -> Result<()> + Send + Sync>,
}

impl OneEach {
    /// Makes the first secret and tells it.
    pub fn new(tell: impl Fn(&str) -> Result<()> + Send + Sync + 'static) -> Result<Self> {
        let first = fresh_secret()?;
        tell(&first)?;
        Ok(Self { now: std::sync::Mutex::new(zeroize::Zeroizing::new(first)), tell: Box::new(tell) })
    }

    /// Whether this sign-in is let in: the viewer's name and the secret of the moment, which it uses up.
    pub fn takes(&self, username: &str, password: &str) -> bool {
        let mut now = self.now.lock().unwrap_or_else(|gone| gone.into_inner());
        // (No secret at all never matches, whatever is given.)
        if now.is_empty() || username != VIEWER || !same(password.as_bytes(), now.as_bytes()) {
            return false;
        }
        // Used up before anything else: whatever comes of the next one, this one opens nothing more, and its
        // bytes are wiped from memory.
        zeroize::Zeroize::zeroize(&mut **now);
        // The next one counts only once it is told; where it cannot be made or told there is none, and
        // nobody more is let in until the service starts again.
        match fresh_secret().and_then(|next| (self.tell)(&next).map(|()| next)) {
            Ok(next) => *now = zeroize::Zeroizing::new(next),
            Err(e) => eprintln!("zestssh-host-rdp: no secret for the next viewer: {e:#}"),
        }
        true
    }
}

#[async_trait::async_trait]
impl CredentialValidator for OneEach {
    async fn validate(&self, creds: &Credentials) -> Result<CredentialDecision, CredentialValidationError> {
        Ok(if self.takes(&creds.username, &creds.password) { CredentialDecision::Accept } else { CredentialDecision::Reject })
    }
}

/// A door that also says how many viewers it let in so far. The server takes one connection at a time and
/// closes one that has not signed in in time (server.rs): this is how it knows.
pub struct Counted<D> {
    door: D,
    let_in: AtomicU64,
}

impl<D> Counted<D> {
    pub fn new(door: D) -> Self {
        Self { door, let_in: AtomicU64::new(0) }
    }

    /// How many sign-ins the door took so far.
    pub fn let_in(&self) -> u64 {
        self.let_in.load(Ordering::SeqCst)
    }
}

#[async_trait::async_trait]
impl<D: CredentialValidator> CredentialValidator for Counted<D> {
    async fn validate(&self, creds: &Credentials) -> Result<CredentialDecision, CredentialValidationError> {
        let decision = self.door.validate(creds).await?;
        if decision == CredentialDecision::Accept {
            self.let_in.fetch_add(1, Ordering::SeqCst);
        }
        Ok(decision)
    }
}

/// Attended: a viewer that [door] takes is let in only once the person at the screen said Yes
/// (question.rs). The door is asked first, so only a viewer that gave the right secret makes a question
/// appear; its secret is used up whatever the person says. No, no answer, or a question that could not be
/// asked: refused, before a picture is sent or an input taken.
pub struct Attended {
    door: std::sync::Arc<dyn CredentialValidator>,
    asks: std::sync::Arc<dyn crate::question::Asks>,
}

impl Attended {
    pub fn new(door: std::sync::Arc<dyn CredentialValidator>, asks: std::sync::Arc<dyn crate::question::Asks>) -> Self {
        Self { door, asks }
    }
}

#[async_trait::async_trait]
impl CredentialValidator for Attended {
    async fn validate(&self, creds: &Credentials) -> Result<CredentialDecision, CredentialValidationError> {
        let decision = self.door.validate(creds).await?;
        if decision != CredentialDecision::Accept {
            return Ok(decision);
        }
        // The viewer may leave while the person is still being asked (its connection, and this sign-in
        // with it, is dropped). A Yes that comes after that lets nobody in, and is taken back at once:
        // the helper is told the viewer has gone, so its mark does not stay with nobody viewing.
        struct Waiting(std::sync::Arc<AtomicBool>);
        impl Drop for Waiting {
            fn drop(&mut self) {
                self.0.store(false, Ordering::SeqCst);
            }
        }
        let waiting = Waiting(std::sync::Arc::new(AtomicBool::new(true)));
        let still_waiting = std::sync::Arc::clone(&waiting.0);
        // (Asking waits for the person: not on a thread the connections run on.)
        let asks = std::sync::Arc::clone(&self.asks);
        let allowed = tokio::task::spawn_blocking(move || {
            let yes = asks.ask();
            if yes && !still_waiting.load(Ordering::SeqCst) {
                asks.ended();
                return false;
            }
            yes
        })
        .await
        .unwrap_or(false);
        Ok(if allowed { CredentialDecision::Accept } else { CredentialDecision::Reject })
    }
}

#[async_trait::async_trait]
impl CredentialValidator for OneTime {
    async fn validate(&self, creds: &Credentials) -> Result<CredentialDecision, CredentialValidationError> {
        Ok(if self.takes(&creds.username, &creds.password) { CredentialDecision::Accept } else { CredentialDecision::Reject })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_zestssh_reads_is_the_port_the_fingerprint_and_the_secret() {
        assert_eq!(
            connect_file(3391, "ab12", "cd34", None),
            "{\"zestsshHostRdp\": 1, \"port\": 3391, \"certificateSha256\": \"ab12\", \"secret\": \"cd34\", \"attended\": false}\n"
        );
    }

    // Attended: the file says so, with the seconds the person has as the helper holds them (it keeps a
    // question within 5 and 120 seconds whatever it is told), so that the app waits as long and no longer.
    #[test]
    fn attended_the_file_says_the_person_is_asked_and_for_how_long() {
        assert_eq!(
            connect_file(3390, "ab12", "cd34", Some(45)),
            "{\"zestsshHostRdp\": 1, \"port\": 3390, \"certificateSha256\": \"ab12\", \"secret\": \"cd34\", \"attended\": true, \"askSeconds\": 45}\n"
        );
        assert!(connect_file(3390, "ab12", "cd34", Some(600)).ends_with("\"askSeconds\": 120}\n"));
        assert!(connect_file(3390, "ab12", "cd34", Some(1)).ends_with("\"askSeconds\": 5}\n"));
    }

    #[test]
    fn a_secret_is_64_hex_digits_and_each_is_another() {
        let (a, b) = (fresh_secret().unwrap(), fresh_secret().unwrap());
        assert_eq!(a.len(), 64);
        assert!(a.chars().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase()));
        assert_ne!(a, b);
    }

    #[test]
    fn the_right_secret_is_taken_once_and_a_wrong_one_never_and_does_not_use_it_up() {
        let secret = fresh_secret().unwrap();
        let door = OneTime::new(secret.clone());
        // Wrong ones first: another secret, a part of it, it with more, nothing, another name.
        assert!(!door.takes(VIEWER, &fresh_secret().unwrap()));
        assert!(!door.takes(VIEWER, &secret[..63]));
        assert!(!door.takes(VIEWER, &format!("{secret}0")));
        assert!(!door.takes(VIEWER, ""));
        assert!(!door.takes("administrator", &secret));
        // The right one, after them, once.
        assert!(door.takes(VIEWER, &secret));
        assert!(!door.takes(VIEWER, &secret), "taken a second time");
        // No secret lets nobody in.
        assert!(!OneTime::new(String::new()).takes(VIEWER, ""));
    }

    /// A door and the secrets it told, in the order it told them.
    fn door_and_told() -> (OneEach, std::sync::Arc<std::sync::Mutex<Vec<String>>>) {
        let told = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let to = told.clone();
        let door = OneEach::new(move |s| {
            to.lock().unwrap().push(s.to_owned());
            Ok(())
        })
        .unwrap();
        (door, told)
    }

    #[test]
    fn each_secret_lets_one_viewer_in_and_the_next_is_told_as_it_is_taken() {
        let (door, told) = door_and_told();
        let first = told.lock().unwrap()[0].clone();
        assert_eq!(first.len(), 64);
        // Wrong ones use nothing up and make no new secret.
        assert!(!door.takes(VIEWER, &fresh_secret().unwrap()));
        assert!(!door.takes(VIEWER, ""));
        assert!(!door.takes("administrator", &first));
        assert_eq!(told.lock().unwrap().len(), 1);
        // The first, once; the second is told by then, is another, and is taken once too.
        assert!(door.takes(VIEWER, &first));
        let second = {
            let told = told.lock().unwrap();
            assert_eq!(told.len(), 2);
            told[1].clone()
        };
        assert_ne!(second, first);
        assert!(!door.takes(VIEWER, &first), "a used secret taken again");
        assert_eq!(told.lock().unwrap().len(), 2, "a refused sign-in made a new secret");
        assert!(door.takes(VIEWER, &second));
        assert!(!door.takes(VIEWER, &second));
        assert_eq!(told.lock().unwrap().len(), 3);
    }

    #[test]
    fn where_the_next_secret_cannot_be_told_nobody_more_is_let_in() {
        let told = std::sync::Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
        let to = told.clone();
        let door = OneEach::new(move |s| {
            let mut told = to.lock().unwrap();
            told.push(s.to_owned());
            // The first is told; the second is made but cannot be written.
            if told.len() > 1 { Err(anyhow!("the file cannot be written")) } else { Ok(()) }
        })
        .unwrap();
        // (The door tells into what is locked here: nothing is held while it is asked.)
        let first = told.lock().unwrap()[0].clone();
        assert!(door.takes(VIEWER, &first), "the viewer that gave the right one is let in");
        let second = told.lock().unwrap()[1].clone();
        // Neither the used one, nor the one that could not be told, nor nothing.
        assert!(!door.takes(VIEWER, &first));
        assert!(!door.takes(VIEWER, &second));
        assert!(!door.takes(VIEWER, ""));
        // And a door whose first secret cannot be told is not made at all.
        assert!(OneEach::new(|_| Err(anyhow!("no"))).is_err());
    }

    /// Answers every question with [0] and counts them.
    struct Says(bool, AtomicU64);

    impl crate::question::Asks for Says {
        fn ask(&self) -> bool {
            self.1.fetch_add(1, Ordering::SeqCst);
            self.0
        }
    }

    fn sign_in(door: &Attended, username: &str, password: &str) -> CredentialDecision {
        let creds = Credentials { username: username.to_owned(), password: password.to_owned(), domain: None };
        tokio::runtime::Builder::new_current_thread().build().unwrap().block_on(door.validate(&creds)).unwrap()
    }

    #[test]
    fn attended_a_viewer_with_the_secret_is_let_in_only_when_the_person_says_yes() {
        for says in [true, false] {
            let secret = fresh_secret().unwrap();
            let asks = std::sync::Arc::new(Says(says, AtomicU64::new(0)));
            let counted = std::sync::Arc::new(Counted::new(OneTime::new(secret.clone())));
            let door = Attended::new(counted.clone(), asks.clone());
            let decision = sign_in(&door, VIEWER, &secret);
            assert_eq!(decision == CredentialDecision::Accept, says);
            assert_eq!(asks.1.load(Ordering::SeqCst), 1);
            // It gave the secret, so it counts as signed in while the person decides, and the secret is
            // used up whatever they said: the same one again asks nobody and opens nothing.
            assert_eq!(counted.let_in(), 1);
            assert_eq!(sign_in(&door, VIEWER, &secret), CredentialDecision::Reject);
            assert_eq!(asks.1.load(Ordering::SeqCst), 1, "asked for a used secret");
        }
    }

    /// A person who says Yes when the test lets them; how often they were asked, and how often the
    /// service said a viewer had gone.
    struct Slow {
        yes: std::sync::Mutex<std::sync::mpsc::Receiver<()>>,
        asked: AtomicU64,
        ended: AtomicU64,
    }

    impl crate::question::Asks for Slow {
        fn ask(&self) -> bool {
            self.asked.fetch_add(1, Ordering::SeqCst);
            self.yes.lock().unwrap().recv().is_ok()
        }
        fn ended(&self) {
            self.ended.fetch_add(1, Ordering::SeqCst);
        }
    }

    // The viewer gives up (or its connection drops) while the question is still on the person's screen, and
    // then the person says Yes. Nobody is there to let in: the Yes must be taken back (the helper is told
    // the viewer has gone, so its mark goes), or the mark would stay with nobody viewing and a Stop on it
    // would close the next viewer's connection instead.
    #[test]
    fn attended_a_yes_given_after_the_viewer_left_is_taken_back() {
        let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_time().build().unwrap();
        let slow = |secret: &str| {
            let (yes, wait) = std::sync::mpsc::channel();
            let asks = std::sync::Arc::new(Slow { yes: std::sync::Mutex::new(wait), asked: AtomicU64::new(0), ended: AtomicU64::new(0) });
            let door = std::sync::Arc::new(Attended::new(std::sync::Arc::new(OneTime::new(secret.to_owned())), asks.clone()));
            (yes, asks, door)
        };
        let secret = fresh_secret().unwrap();
        let creds = Credentials { username: VIEWER.to_owned(), password: secret.clone(), domain: None };
        runtime.block_on(async {
            // The viewer that waits for the answer is let in, and nothing is taken back.
            let (yes, asks, door) = slow(&secret);
            let signing_in = tokio::spawn({
                let creds = creds.clone();
                async move { door.validate(&creds).await.unwrap() }
            });
            while asks.asked.load(Ordering::SeqCst) == 0 {
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
            yes.send(()).unwrap();
            assert_eq!(signing_in.await.unwrap(), CredentialDecision::Accept);
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            assert_eq!(asks.ended.load(Ordering::SeqCst), 0, "a viewer that was let in was said to have gone");

            // The viewer that left while the person was being asked.
            let (yes, asks, door) = slow(&secret);
            let signing_in = tokio::spawn({
                let creds = creds.clone();
                async move { door.validate(&creds).await.unwrap() }
            });
            while asks.asked.load(Ordering::SeqCst) == 0 {
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
            signing_in.abort();
            let _ = signing_in.await;
            yes.send(()).unwrap();
            for _ in 0..200 {
                if asks.ended.load(Ordering::SeqCst) > 0 {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
            assert_eq!(asks.ended.load(Ordering::SeqCst), 1, "the Yes for a viewer that had left was not taken back");
        });
    }

    #[test]
    fn attended_a_viewer_without_the_secret_makes_no_question_appear() {
        let secret = fresh_secret().unwrap();
        // (A person who would say Yes to anything.)
        let asks = std::sync::Arc::new(Says(true, AtomicU64::new(0)));
        let door = Attended::new(std::sync::Arc::new(OneTime::new(secret.clone())), asks.clone());
        assert_eq!(sign_in(&door, VIEWER, &fresh_secret().unwrap()), CredentialDecision::Reject);
        assert_eq!(sign_in(&door, VIEWER, ""), CredentialDecision::Reject);
        assert_eq!(sign_in(&door, "administrator", &secret), CredentialDecision::Reject);
        assert_eq!(asks.1.load(Ordering::SeqCst), 0, "a question for a viewer that did not give the secret");
        assert_eq!(sign_in(&door, VIEWER, &secret), CredentialDecision::Accept);
    }

    #[test]
    fn the_same_is_the_same_bytes() {
        assert!(same(b"abc", b"abc"));
        assert!(!same(b"abc", b"abd"));
        assert!(!same(b"abc", b"ab"));
        assert!(same(b"", b""));
    }
}
