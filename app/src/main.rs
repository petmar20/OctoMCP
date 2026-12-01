// A windowed program on Windows, so no console window appears.
#![windows_subsystem = "windows"]

mod activity;
mod applog;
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
            start_logging("window");
            if let Err(error) = window::run() {
                show_error(&format!("OctoMCP couldn't open its window: {error}"));
                std::process::exit(1);
            }
        }
        Some("--tray") => {
            start_logging("tray");
            run_tray();
        }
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

#[cfg(target_os = "linux")]
fn fail(message: &str) {
    use_parent_console();
    eprintln!("{message}");
    std::process::exit(1);
}

/// The window and tray have no console, so their errors and crashes go to the log and a message box.
fn start_logging(mode: &str) {
    applog::start(mode);
    std::panic::set_hook(Box::new(|info| {
        show_error(&format!("OctoMCP stopped because of an error: {info}"));
    }));
}

fn show_error(message: &str) {
    log::error!("{message}");
    let message = format!("{message}\n\nDetails are in {}.", applog::path().display());
    message_box(&message);
}

#[cfg(windows)]
fn message_box(message: &str) {
    use windows_sys::Win32::UI::WindowsAndMessaging::{MB_ICONERROR, MB_OK, MessageBoxW};
    let wide = |text: &str| text.encode_utf16().chain(std::iter::once(0)).collect::<Vec<u16>>();
    let (text, title) = (wide(message), wide("OctoMCP"));
    // SAFETY: both strings are null-terminated UTF-16 that outlive the call.
    unsafe {
        MessageBoxW(std::ptr::null_mut(), text.as_ptr(), title.as_ptr(), MB_OK | MB_ICONERROR);
    }
}

#[cfg(not(windows))]
fn message_box(message: &str) {
    eprintln!("{message}");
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
