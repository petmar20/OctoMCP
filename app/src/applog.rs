//! The app's own log, for problems a windowed program can't print: warnings from the graphics
//! and window libraries, errors and crashes.

use std::fs::{File, OpenOptions};
use std::io::Write;
use std::path::PathBuf;
use std::sync::Mutex;

const MAX_SIZE: u64 = 1024 * 1024;

/// %LOCALAPPDATA%\OctoMCP\app.log, so each user has their own.
pub fn path() -> PathBuf {
    let base = std::env::var_os("LOCALAPPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    base.join("OctoMCP").join("app.log")
}

struct Logger {
    file: Mutex<File>,
}

impl log::Log for Logger {
    fn enabled(&self, metadata: &log::Metadata) -> bool {
        // Libraries only log warnings and errors, apart from which graphics adapter egui picked.
        let target = metadata.target();
        metadata.level() <= log::Level::Warn
            || (metadata.level() <= log::Level::Info && (target.starts_with("octomcp_app") || target.starts_with("egui_wgpu")))
    }

    fn log(&self, record: &log::Record) {
        if self.enabled(record.metadata()) {
            write_line(&self.file, &format!("{} {}: {}", record.level(), record.target(), record.args()));
        }
    }

    fn flush(&self) {}
}

static LOGGER: std::sync::OnceLock<Logger> = std::sync::OnceLock::new();

/// Starts logging. Does nothing if the log file can't be opened.
pub fn start(mode: &str) {
    let path = path();
    let Some(folder) = path.parent() else { return };
    let _ = std::fs::create_dir_all(folder);
    if std::fs::metadata(&path).is_ok_and(|metadata| metadata.len() > MAX_SIZE) {
        let _ = std::fs::remove_file(&path);
    }
    let Ok(file) = OpenOptions::new().create(true).append(true).open(&path) else { return };

    let logger = LOGGER.get_or_init(|| Logger { file: Mutex::new(file) });
    if log::set_logger(logger).is_ok() {
        log::set_max_level(log::LevelFilter::Info);
    }
    log::info!("OctoMCP {} started ({mode})", crate::install::installed_version());
}

fn write_line(file: &Mutex<File>, text: &str) {
    let time = chrono::Local::now().format("%Y-%m-%d %H:%M:%S");
    if let Ok(mut file) = file.lock() {
        let _ = writeln!(file, "{time} {text}");
    }
}
