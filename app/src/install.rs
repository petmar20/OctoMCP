//! Facts about this OctoMCP install, read from the files the installer writes.

use std::path::PathBuf;

/// The folder this program runs from, which is where OctoMCP is installed.
pub fn install_dir() -> PathBuf {
    std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(PathBuf::from))
        .unwrap_or_else(|| PathBuf::from("."))
}

/// Shared data: settings, the agent's account and the activity log.
pub fn data_dir() -> PathBuf {
    if cfg!(windows) {
        let program_data = std::env::var("ProgramData").unwrap_or_else(|_| "C:\\ProgramData".into());
        PathBuf::from(program_data).join("OctoMCP")
    } else {
        PathBuf::from("/var/lib/octomcp")
    }
}

pub fn activity_log() -> PathBuf {
    match std::env::var("OCTOMCP_ACTIVITY_LOG") {
        Ok(path) if !path.is_empty() => PathBuf::from(path),
        _ => data_dir().join("activity").join("activity.jsonl"),
    }
}

/// The command the agent's computer runs over SSH to start the MCP server.
pub fn launcher() -> String {
    let name = if cfg!(windows) { "octomcp.cmd" } else { "octomcp" };
    install_dir().join(name).display().to_string()
}

pub fn installed_version() -> String {
    std::fs::read_to_string(install_dir().join("current"))
        .map(|text| text.trim().to_string())
        .unwrap_or_else(|_| "unknown version".into())
}

/// The account the agent signs in as. Installs from before v0.4.0 don't record it.
pub fn agent_user() -> String {
    #[derive(serde::Deserialize)]
    struct Agent {
        #[serde(rename = "agentUser")]
        agent_user: String,
    }

    std::fs::read_to_string(data_dir().join("agent.json"))
        .ok()
        .and_then(|text| serde_json::from_str::<Agent>(text.trim_start_matches('\u{feff}')).ok())
        .map(|agent| agent.agent_user)
        .or_else(|| std::env::var("USERNAME").ok())
        .or_else(|| std::env::var("USER").ok())
        .unwrap_or_default()
}
