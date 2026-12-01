//! How the agent's computer connects to OctoMCP. The window, and the installer through
//! `octomcp-app --connection`, both use this, so they always show the same commands.

const DEFAULT_LAUNCHER: &str = r"C:\OctoMCP\octomcp.cmd";
const INSTALL_CONNECT: &str =
    "irm https://github.com/petmar20/OctoMCP/releases/latest/download/install-connect.ps1 | iex";

pub struct Commands {
    pub install: &'static str,
    pub first_connect: String,
    pub claude_code: String,
    pub json: String,
}

/// The agent's computer runs octomcp-connect, which keeps the session open when this computer restarts.
pub fn commands(user: &str, host: &str, launcher: &str) -> Commands {
    let target = format!("{user}@{host}");
    let mut args = Vec::new();
    if launcher != DEFAULT_LAUNCHER {
        args.extend(["--launcher", launcher]);
    }
    args.push(target.as_str());
    Commands {
        install: INSTALL_CONNECT,
        first_connect: format!("ssh {target} exit"),
        claude_code: format!("claude mcp add --scope user octomcp -- octomcp-connect {}", args.join(" ")),
        json: serde_json::json!({ "command": "octomcp-connect", "args": args }).to_string(),
    }
}

/// Names the agent's computer can use for this one: the computer name first, then the addresses of
/// connected adapters that have a gateway, which leaves out virtual ones like WSL and VirtualBox.
pub fn hosts() -> Vec<String> {
    let mut hosts = vec![gethostname::gethostname().to_string_lossy().into_owned()];
    for interface in netdev::get_interfaces() {
        if interface.is_up() && !interface.is_loopback() && interface.gateway.is_some() {
            hosts.extend(interface.ipv4.iter().map(|net| net.addr().to_string()));
        }
    }
    hosts
}

/// The full instructions, for the installer to print.
pub fn instructions(user: &str, launcher: &str) -> String {
    let hosts = hosts();
    let commands = commands(user, &hosts[0], launcher);
    let addresses = if hosts.len() > 1 { format!(" ({})", hosts[1..].join(", ")) } else { String::new() };
    format!(
        "Computer: {computer}{addresses}\n\
         Account: {user}\n\
         \n\
         On the agent's computer:\n\
         \n\
         1. Install octomcp-connect, which keeps the agent connected when this computer restarts:\n\
         \n   {install}\n\
         \n\
         2. Connect once to accept this computer's key:\n\
         \n   {first}\n\
         \n\
         3. Add OctoMCP to Claude Code:\n\
         \n   {claude}\n\
         \n\
         For other MCP clients, add this stdio server:\n\
         \n   {json}\n\
         \n\
         If the agent's computer can't find {computer}, use one of the addresses instead.\n\
         The OctoMCP app in the Start Menu shows this too, with Copy buttons.\n",
        computer = hosts[0],
        install = commands.install,
        first = commands.first_connect,
        claude = commands.claude_code,
        json = commands.json,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_the_commands() {
        let commands = commands("tester", "testbox", DEFAULT_LAUNCHER);
        assert_eq!(commands.first_connect, "ssh tester@testbox exit");
        assert_eq!(commands.claude_code, "claude mcp add --scope user octomcp -- octomcp-connect tester@testbox");
        assert_eq!(commands.json, r#"{"args":["tester@testbox"],"command":"octomcp-connect"}"#);
    }

    #[test]
    fn passes_a_different_launcher() {
        let commands = commands("tester", "testbox", r"D:\OctoMCP\octomcp.cmd");
        assert_eq!(
            commands.claude_code,
            r"claude mcp add --scope user octomcp -- octomcp-connect --launcher D:\OctoMCP\octomcp.cmd tester@testbox"
        );
    }
}
