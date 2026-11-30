//! Reads the activity log the MCP server writes: a "start" line when a tool call begins and an
//! "end" line, with the same id, when it finishes.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::PathBuf;

use chrono::{DateTime, Local};
use serde::Deserialize;

const MAX_ROWS: usize = 200;
/// On first read, skip all but the most recent part of a long log.
const FIRST_READ_BYTES: u64 = 64 * 1024;

#[derive(Deserialize)]
struct Line {
    id: String,
    event: String,
    time: DateTime<Local>,
    #[serde(default)]
    tool: String,
    #[serde(default)]
    detail: String,
    #[serde(default)]
    ok: bool,
    #[serde(default)]
    message: String,
}

#[derive(Clone, PartialEq, Debug)]
pub enum Outcome {
    Running,
    Done(chrono::Duration),
    Failed(String),
}

pub struct Row {
    id: String,
    pub started: DateTime<Local>,
    pub action: &'static str,
    pub detail: String,
    pub outcome: Outcome,
}

pub struct ActivityLog {
    path: PathBuf,
    offset: u64,
    /// Oldest first.
    rows: Vec<Row>,
}

impl ActivityLog {
    pub fn new(path: PathBuf) -> Self {
        Self { path, offset: 0, rows: Vec::new() }
    }

    /// Newest first.
    pub fn rows(&self) -> impl Iterator<Item = &Row> {
        self.rows.iter().rev()
    }

    pub fn is_empty(&self) -> bool {
        self.rows.is_empty()
    }

    /// Reads whatever the server has added since the last call.
    pub fn poll(&mut self) {
        let Ok(mut file) = File::open(&self.path) else { return };
        let Ok(length) = file.metadata().map(|meta| meta.len()) else { return };

        if length < self.offset {
            self.offset = 0; // The server started a new log.
        }
        if self.offset == 0 && length > FIRST_READ_BYTES {
            self.offset = length - FIRST_READ_BYTES; // A cut first line fails to parse and is skipped.
        }
        if length == self.offset || file.seek(SeekFrom::Start(self.offset)).is_err() {
            return;
        }

        let mut bytes = Vec::new();
        if file.read_to_end(&mut bytes).is_err() {
            return;
        }
        // Leave a line that's still being written for the next read.
        let Some(end) = bytes.iter().rposition(|&byte| byte == b'\n') else { return };
        self.offset += end as u64 + 1;

        for line in String::from_utf8_lossy(&bytes[..=end]).lines() {
            if let Ok(line) = serde_json::from_str::<Line>(line) {
                self.apply(line);
            }
        }
    }

    fn apply(&mut self, line: Line) {
        match line.event.as_str() {
            "start" => {
                self.rows.push(Row {
                    id: line.id,
                    started: line.time,
                    action: action_name(&line.tool),
                    detail: line.detail,
                    outcome: Outcome::Running,
                });
                if self.rows.len() > MAX_ROWS {
                    self.rows.remove(0);
                }
            }
            "end" => {
                if let Some(row) = self.rows.iter_mut().rev().find(|row| row.id == line.id) {
                    row.outcome = if line.ok {
                        Outcome::Done(line.time - row.started)
                    } else {
                        Outcome::Failed(line.message)
                    };
                }
            }
            _ => {}
        }
    }
}

fn action_name(tool: &str) -> &'static str {
    match tool {
        "screenshot" => "Screenshot",
        "click" => "Click",
        "move_mouse" => "Move mouse",
        "drag" => "Drag",
        "scroll" => "Scroll",
        "type_text" => "Type",
        "press_keys" => "Keys",
        "run_command" => "Command",
        _ => "Other",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn temp_log(name: &str) -> PathBuf {
        let path = std::env::temp_dir().join(format!("octomcp-activity-{name}-{}.jsonl", std::process::id()));
        let _ = std::fs::remove_file(&path);
        path
    }

    fn append(path: &PathBuf, text: &str) {
        let mut file = std::fs::OpenOptions::new().create(true).append(true).open(path).unwrap();
        file.write_all(text.as_bytes()).unwrap();
    }

    #[test]
    fn pairs_start_and_end_lines() {
        let path = temp_log("pairs");
        append(&path, "{\"id\":\"1-1\",\"event\":\"start\",\"time\":\"2026-11-30T21:31:16.643Z\",\"tool\":\"click\",\"detail\":\"left click at 1,2\"}\n");
        append(&path, "{\"id\":\"1-2\",\"event\":\"start\",\"time\":\"2026-11-30T21:31:17.000Z\",\"tool\":\"run_command\",\"detail\":\"dir\"}\n");
        append(&path, "{\"id\":\"1-1\",\"event\":\"end\",\"time\":\"2026-11-30T21:31:16.763Z\",\"ok\":true,\"message\":\"\"}\n");

        let mut log = ActivityLog::new(path.clone());
        log.poll();
        let rows: Vec<&Row> = log.rows().collect();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].action, "Command");
        assert_eq!(rows[0].outcome, Outcome::Running);
        assert_eq!(rows[1].action, "Click");
        assert_eq!(rows[1].outcome, Outcome::Done(chrono::Duration::milliseconds(120)));

        append(&path, "{\"id\":\"1-2\",\"event\":\"end\",\"time\":\"2026-11-30T21:31:18.000Z\",\"ok\":false,\"message\":\"Exit code: 1\"}\n");
        log.poll();
        assert_eq!(log.rows().next().unwrap().outcome, Outcome::Failed("Exit code: 1".into()));
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn waits_for_a_line_to_be_finished() {
        let path = temp_log("partial");
        append(&path, "{\"id\":\"1-1\",\"event\":\"start\",\"time\":\"2026-11-30T21:31:16Z\",\"tool\":\"screenshot\"");
        let mut log = ActivityLog::new(path.clone());
        log.poll();
        assert!(log.is_empty());

        append(&path, ",\"detail\":\"\"}\n");
        log.poll();
        assert_eq!(log.rows().count(), 1);
        let _ = std::fs::remove_file(path);
    }
}
