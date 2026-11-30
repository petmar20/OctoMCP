//! Whether the services the agent needs are running. Only Windows is checked for now.

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum State {
    Running,
    Stopped,
    NotInstalled,
    Unknown,
}

impl State {
    pub fn label(self) -> &'static str {
        match self {
            State::Running => "Running",
            State::Stopped => "Stopped",
            State::NotInstalled => "Not installed",
            State::Unknown => "Not checked on this system",
        }
    }
}

#[derive(Clone, Copy)]
pub struct Services {
    pub ssh: State,
    pub vnc: State,
}

pub fn check() -> Services {
    Services { ssh: state("sshd"), vnc: state("tvnserver") }
}

#[cfg(windows)]
fn state(name: &str) -> State {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    const SERVICE_DOES_NOT_EXIST: i32 = 1060;

    let Ok(output) = std::process::Command::new("sc.exe")
        .args(["query", name])
        .creation_flags(CREATE_NO_WINDOW)
        .output()
    else {
        return State::Unknown;
    };
    if output.status.code() == Some(SERVICE_DOES_NOT_EXIST) {
        return State::NotInstalled;
    }
    // sc.exe prints the state as an untranslated word, such as "STATE : 4  RUNNING".
    parse_sc_output(&String::from_utf8_lossy(&output.stdout))
}

#[cfg(not(windows))]
fn state(_name: &str) -> State {
    State::Unknown
}

#[cfg_attr(not(windows), allow(dead_code))]
fn parse_sc_output(text: &str) -> State {
    match text.lines().find(|line| line.contains("STATE")) {
        Some(line) if line.contains("RUNNING") => State::Running,
        Some(_) => State::Stopped,
        None => State::Unknown,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_state_line() {
        let running = "SERVICE_NAME: sshd\n        TYPE               : 10  WIN32_OWN_PROCESS\n        STATE              : 4  RUNNING\n";
        assert_eq!(parse_sc_output(running), State::Running);
        let stopped = "SERVICE_NAME: sshd\n        STATE              : 1  STOPPED\n";
        assert_eq!(parse_sc_output(stopped), State::Stopped);
        assert_eq!(parse_sc_output("garbage"), State::Unknown);
    }
}
