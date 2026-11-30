//! One window and one tray icon per user. The first copy listens on a local port; a later launch
//! connects to it, asks it to come to the front, and exits.

use std::io::{Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::time::Duration;

const SHOW: &[u8] = b"show";

fn port_file(name: &str) -> PathBuf {
    // The temp folder is per user, so each signed-in user gets their own copy.
    std::env::temp_dir().join(format!("octomcp-{name}.port"))
}

/// True if another copy is running; it has been asked to show itself.
pub fn ask_existing_to_show(name: &str) -> bool {
    let Ok(text) = std::fs::read_to_string(port_file(name)) else { return false };
    let Ok(port) = text.trim().parse::<u16>() else { return false };
    let address = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    match TcpStream::connect_timeout(&address, Duration::from_millis(500)) {
        Ok(mut stream) => stream.write_all(SHOW).is_ok(),
        Err(_) => false,
    }
}

/// Becomes the running copy: calls `on_show` whenever a later launch asks.
pub fn listen(name: &str, on_show: impl Fn() + Send + 'static) {
    let Ok(listener) = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)) else { return };
    let Ok(address) = listener.local_addr() else { return };
    if std::fs::write(port_file(name), address.port().to_string()).is_err() {
        return;
    }

    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let mut request = [0u8; 4];
            let mut stream = stream;
            let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
            if stream.read_exact(&mut request).is_ok() && request == SHOW {
                on_show();
            }
        }
    });
}
