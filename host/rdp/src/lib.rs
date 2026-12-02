//! The ZestSSH Host's own screen server (version B): an RDP server on the managed computer's loopback that
//! ZestSSH reaches through SSH alone (docs/host/zestssh-host-design.md, docs/host/zestssh-host-own-screen.md).
//! The Host's MSI installs it with the Host and runs it as a Windows service of its own where IT turns it on
//! (`OWNSCREEN=1`).
//!
//! IronRDP's server skeleton speaks the protocol; what it shows and what it puts in are ours:
//! - [frames]: the screen as bitmap updates, from a [frames::FrameSource] (DXGI Desktop Duplication on
//!   Windows, in the session of the person whose screen it is: a service in session 0 cannot capture);
//! - [input]: the viewer's keyboard and mouse, through an [input::Injector] (SendInput on Windows);
//! - [server]: on 127.0.0.1 only, reached through SSH;
//! - [peer]: who may connect to the port at all (SYSTEM's and administrators' programs: an
//!   administrator's SSH session), looked up before anything is read from a connection;
//! - [tls]: the server's own key and certificate, new at every start, held to by its fingerprint;
//! - [credential]: the one-time secret a viewer must give, read through SSH with the fingerprint;
//! - [link]: version B's split, between the service that takes the connection and the helper in the
//!   person's session that sees the screen and puts input in;
//! - [question]: the attended question, asked by the helper before a viewer is sent the screen.
//!
//! The service runs as SYSTEM and every local account can reach its port: what it reads from a connection
//! before the secret, and from the helper, is read as a stranger's (bounded, checked, fuzzed: fuzz/).

pub mod credential;
pub mod frames;
pub mod input;
pub mod link;
pub mod peer;
pub mod question;
pub mod server;
pub mod tls;

/// Windows: input through SendInput.
#[cfg(windows)]
pub mod windows_input;

/// Windows: the screen through DXGI Desktop Duplication.
#[cfg(windows)]
pub mod windows_capture;

/// Windows: the split's pipes, and the helper started in the person's session.
#[cfg(windows)]
pub mod windows_pipes;

/// Windows: the program as a Windows service of its own, which keeps `service` running.
#[cfg(windows)]
pub mod windows_service;

/// Windows: the attended question's box, drawn by the helper.
#[cfg(windows)]
pub mod windows_question;

/// Windows: what a viewer needs to connect, in a file only administrators and SYSTEM read.
#[cfg(windows)]
pub mod windows_secret_file;
