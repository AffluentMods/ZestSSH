//! A system whose serial ports ZestSSH does not open (Android, iOS).

use super::{SerialError, SerialOpenConfig, Shared, Sink};

pub struct Waker;

impl Waker {
    pub fn new() -> std::io::Result<Self> {
        Ok(Self)
    }

    pub fn wake(&self) {}
}

pub fn list_ports() -> Vec<String> {
    vec![]
}

pub struct NativeSerialPort;

impl NativeSerialPort {
    pub fn open(_: &SerialOpenConfig) -> Result<Self, SerialError> {
        Err(SerialError::new("unsupported", "Local serial ports are not supported on this platform."))
    }

    pub fn run(self, _: &Shared, _: &impl Sink) -> Result<(), SerialError> {
        Ok(())
    }
}
