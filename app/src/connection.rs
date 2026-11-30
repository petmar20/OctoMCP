//! How the agent's computer connects to OctoMCP. The window, and the installer through
//! `octomcp-app --connection`, both use this, so they always show the same commands.

pub struct Commands {
    pub first_connect: String,
    pub claude_code: String,
    pub json: String,
}

pub fn commands(user: &str, host: &str, launcher: &str) -> Commands {
    let target = format!("{user}@{host}");
    let ssh_args = ["-T", "-o", "BatchMode=yes", target.as_str(), launcher];
    Commands {
        first_connect: format!("ssh {target} exit"),
        claude_code: format!("claude mcp add octomcp -- ssh {}", ssh_args.join(" ")),
        json: serde_json::json!({ "command": "ssh", "args": ssh_args }).to_string(),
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
         1. On the agent's computer, connect once to accept this computer's key:\n\
         \n   {first}\n\
         \n\
         2. Add OctoMCP to Claude Code:\n\
         \n   {claude}\n\
         \n\
         For other MCP clients, add this stdio server:\n\
         \n   {json}\n\
         \n\
         If the agent's computer can't find {computer}, use one of the addresses instead.\n\
         The OctoMCP app in the Start Menu shows this too, with Copy buttons.\n",
        computer = hosts[0],
        first = commands.first_connect,
        claude = commands.claude_code,
        json = commands.json,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_the_three_commands() {
        let commands = commands("tester", "testbox", r"C:\OctoMCP\octomcp.cmd");
        assert_eq!(commands.first_connect, "ssh tester@testbox exit");
        assert_eq!(
            commands.claude_code,
            r"claude mcp add octomcp -- ssh -T -o BatchMode=yes tester@testbox C:\OctoMCP\octomcp.cmd"
        );
        assert_eq!(
            commands.json,
            r#"{"args":["-T","-o","BatchMode=yes","tester@testbox","C:\\OctoMCP\\octomcp.cmd"],"command":"ssh"}"#
        );
    }
}
