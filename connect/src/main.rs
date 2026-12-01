//! octomcp-connect runs on the agent's computer, between the MCP client and OctoMCP on the test machine.
//!
//! The client starts this program once and talks MCP to it over stdin and stdout. It reaches OctoMCP
//! over SSH, and when that connection drops (the test machine restarts, the network blips) it
//! connects again on the next request, so the client's session survives.

use std::collections::{HashMap, VecDeque};
use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

const DEFAULT_LAUNCHER: &str = r"C:\OctoMCP\octomcp.cmd";
const REINITIALIZE_ID: &str = "octomcp-connect-reinitialize";
const REINITIALIZE_TIMEOUT: Duration = Duration::from_secs(40);
const UNREACHABLE: &str = "The test machine isn't reachable. It may be restarting. Try again in a minute.";

const USAGE: &str = "Usage: octomcp-connect [--launcher PATH] [ssh options] user@host

Starts OctoMCP on the test machine over SSH and keeps the MCP session open
across restarts of the test machine. Add it to your MCP client as a stdio server:

  claude mcp add octomcp -- octomcp-connect tester@testbox

ssh options, such as -i path\\to\\key or -p 2222, are passed on to ssh.
--launcher is OctoMCP's launcher on the test machine (default C:\\OctoMCP\\octomcp.cmd).
Set OCTOMCP_SSH to use an ssh program that isn't on the PATH.
";

enum Event {
    Client(String),
    ClientClosed,
    Remote(u64, String),
    RemoteClosed(u64),
}

struct Remote {
    generation: u64,
    child: Child,
    stdin: ChildStdin,
}

struct Pending {
    id: Value,
    method: String,
}

struct Relay {
    ssh: String,
    ssh_args: Vec<String>,
    launcher: String,
    events: Sender<Event>,
    inbox: Receiver<Event>,
    remote: Option<Remote>,
    generation: u64,
    /// The client's initialize request, replayed to each new connection.
    initialize: Option<Value>,
    pending: HashMap<String, Pending>,
    /// Events that arrived while reconnecting, handled afterwards in order.
    deferred: VecDeque<Event>,
}

fn main() {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() || args.iter().any(|arg| arg == "--help" || arg == "-h") {
        eprint!("{USAGE}");
        std::process::exit(2);
    }
    if args.iter().any(|arg| arg == "--version") {
        println!("octomcp-connect {}", env!("CARGO_PKG_VERSION"));
        return;
    }
    let mut launcher = DEFAULT_LAUNCHER.to_string();
    if let Some(index) = args.iter().position(|arg| arg == "--launcher") {
        if index + 1 >= args.len() {
            eprint!("{USAGE}");
            std::process::exit(2);
        }
        launcher = args.remove(index + 1);
        args.remove(index);
    }

    let (events, inbox) = mpsc::channel();
    read_client(events.clone());
    let mut relay = Relay {
        ssh: std::env::var("OCTOMCP_SSH").unwrap_or_else(|_| "ssh".into()),
        ssh_args: args,
        launcher,
        events,
        inbox,
        remote: None,
        generation: 0,
        initialize: None,
        pending: HashMap::new(),
        deferred: VecDeque::new(),
    };
    relay.run();
}

fn read_client(events: Sender<Event>) {
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            let Ok(line) = line else { break };
            if !line.trim().is_empty() && events.send(Event::Client(line)).is_err() {
                return;
            }
        }
        let _ = events.send(Event::ClientClosed);
    });
}

fn to_client(message: &str) {
    let mut stdout = std::io::stdout().lock();
    let _ = writeln!(stdout, "{message}");
    let _ = stdout.flush();
}

fn key(id: &Value) -> String {
    id.to_string()
}

impl Relay {
    fn run(&mut self) {
        loop {
            let event = match self.deferred.pop_front() {
                Some(event) => event,
                None => match self.inbox.recv() {
                    Ok(event) => event,
                    Err(_) => return,
                },
            };
            match event {
                Event::Client(line) => self.from_client(&line),
                Event::ClientClosed => {
                    self.disconnect();
                    return;
                }
                Event::Remote(generation, line) if self.is_current(generation) => self.from_remote(&line),
                Event::RemoteClosed(generation) if self.is_current(generation) => self.remote_lost(),
                Event::Remote(..) | Event::RemoteClosed(_) => {}
            }
        }
    }

    fn is_current(&self, generation: u64) -> bool {
        self.remote.as_ref().is_some_and(|remote| remote.generation == generation)
    }

    fn from_client(&mut self, line: &str) {
        let Ok(message) = serde_json::from_str::<Value>(line) else { return };
        let method = message.get("method").and_then(Value::as_str).map(str::to_owned);
        let id = message.get("id").cloned();

        let Some(method) = method else {
            // A response to a request from the server. It only makes sense on the connection that asked.
            if self.remote.is_some() {
                self.send(line);
            }
            return;
        };
        let Some(id) = id else {
            // A notification. One that can't be delivered now doesn't matter to a new connection.
            if self.remote.is_some() {
                self.send(line);
            }
            return;
        };

        let connected = if method == "initialize" {
            self.initialize = Some(message.clone());
            self.remote.is_some() || self.connect()
        } else {
            self.remote.is_some() || self.reconnect()
        };
        if connected && self.send(line) {
            self.pending.insert(key(&id), Pending { id, method });
        } else {
            reply_unreachable(&id, &method);
        }
    }

    fn from_remote(&mut self, line: &str) {
        if let Ok(message) = serde_json::from_str::<Value>(line)
            && message.get("method").is_none()
            && let Some(id) = message.get("id")
        {
            self.pending.remove(&key(id));
        }
        to_client(line);
    }

    /// Starts ssh. Whether it actually reaches the test machine shows up later as output or a close.
    fn connect(&mut self) -> bool {
        self.disconnect();
        let mut command = Command::new(&self.ssh);
        command
            .args(["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"])
            // Notices a test machine that went away without closing the connection, as in a restart.
            .args(["-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3"])
            .args(&self.ssh_args)
            .arg(&self.launcher)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            command.creation_flags(CREATE_NO_WINDOW);
        }

        let Ok(mut child) = command.spawn() else {
            eprintln!("octomcp-connect: couldn't start {}.", self.ssh);
            return false;
        };
        let (Some(stdin), Some(stdout)) = (child.stdin.take(), child.stdout.take()) else {
            let _ = child.kill();
            return false;
        };

        self.generation += 1;
        let generation = self.generation;
        let events = self.events.clone();
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if !line.trim().is_empty() && events.send(Event::Remote(generation, line)).is_err() {
                    return;
                }
            }
            let _ = events.send(Event::RemoteClosed(generation));
        });
        self.remote = Some(Remote { generation, child, stdin });
        true
    }

    /// Connects again and repeats the client's handshake, so the new server is ready for requests.
    fn reconnect(&mut self) -> bool {
        let Some(mut initialize) = self.initialize.clone() else { return false };
        if !self.connect() {
            return false;
        }
        let generation = self.generation;
        initialize["id"] = json!(REINITIALIZE_ID);
        if !self.send(&initialize.to_string()) {
            self.disconnect();
            return false;
        }

        let deadline = Instant::now() + REINITIALIZE_TIMEOUT;
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            match self.inbox.recv_timeout(remaining) {
                Ok(Event::Remote(event_generation, line)) if event_generation == generation => {
                    let Ok(message) = serde_json::from_str::<Value>(&line) else { continue };
                    if message.get("id") == Some(&json!(REINITIALIZE_ID)) {
                        if message.get("error").is_some() {
                            self.disconnect();
                            return false;
                        }
                        eprintln!("octomcp-connect: connected to the test machine again.");
                        return self.send(r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#);
                    }
                }
                Ok(Event::RemoteClosed(event_generation)) if event_generation == generation => {
                    self.remote = None;
                    return false;
                }
                Ok(Event::Remote(..) | Event::RemoteClosed(_)) => {}
                Ok(event) => self.deferred.push_back(event),
                Err(RecvTimeoutError::Timeout) => {
                    self.disconnect();
                    return false;
                }
                Err(RecvTimeoutError::Disconnected) => return false,
            }
        }
    }

    fn send(&mut self, line: &str) -> bool {
        let Some(remote) = self.remote.as_mut() else { return false };
        writeln!(remote.stdin, "{line}").and_then(|()| remote.stdin.flush()).is_ok()
    }

    /// The connection dropped: answer everything still waiting, and connect again on the next request.
    fn remote_lost(&mut self) {
        eprintln!("octomcp-connect: lost the connection to the test machine.");
        self.disconnect();
        for (_, pending) in self.pending.drain() {
            reply_unreachable(&pending.id, &pending.method);
        }
    }

    fn disconnect(&mut self) {
        if let Some(mut remote) = self.remote.take() {
            let _ = remote.child.kill();
            let _ = remote.child.wait();
        }
    }
}

/// A failed tool call is a tool result the agent can read and retry; anything else is a protocol error.
fn reply_unreachable(id: &Value, method: &str) {
    let reply = if method == "tools/call" {
        json!({ "jsonrpc": "2.0", "id": id, "result": { "content": [{ "type": "text", "text": UNREACHABLE }], "isError": true } })
    } else {
        json!({ "jsonrpc": "2.0", "id": id, "error": { "code": -32000, "message": UNREACHABLE } })
    };
    to_client(&reply.to_string());
}
