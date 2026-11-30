// A windowed program on Windows, so no console window appears.
#![windows_subsystem = "windows"]

mod activity;
mod connection;
mod icon;
mod install;
mod instance;
mod services;
#[cfg(not(target_os = "linux"))]
mod tray;
mod updates;
mod window;

const USAGE: &str = "Usage: octomcp-app [--tray | --connection]

  (no option)    Open the OctoMCP window.
  --tray         Show the OctoMCP tray icon.
  --connection   Print how the agent's computer connects.
";

fn main() {
    let option = std::env::args().nth(1);
    match option.as_deref() {
        None => {
            if let Err(error) = window::run() {
                fail(&format!("OctoMCP couldn't open its window: {error}"));
            }
        }
        Some("--tray") => run_tray(),
        Some("--connection") => {
            use_parent_console();
            print!("{}", connection::instructions(&install::agent_user(), &install::launcher()));
        }
        Some(_) => {
            use_parent_console();
            eprint!("{USAGE}");
            std::process::exit(2);
        }
    }
}

#[cfg(not(target_os = "linux"))]
fn run_tray() {
    tray::run();
}

#[cfg(target_os = "linux")]
fn run_tray() {
    fail("The OctoMCP tray icon isn't available on Linux yet. Run octomcp-app to open the window.");
}

fn fail(message: &str) {
    use_parent_console();
    eprintln!("{message}");
    std::process::exit(1);
}

/// A windowed program has no console, so attach to the one it was started from, if any.
/// When the output is redirected, as when the installer reads it, it already goes there.
#[cfg(windows)]
fn use_parent_console() {
    use windows_sys::Win32::System::Console::{ATTACH_PARENT_PROCESS, AttachConsole};
    // SAFETY: AttachConsole only changes this process's console; failing just means there's none.
    unsafe {
        AttachConsole(ATTACH_PARENT_PROCESS);
    }
}

#[cfg(not(windows))]
fn use_parent_console() {}
