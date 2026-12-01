<p align="center">
  <img src="assets/octomcp.svg" width="128" height="128" alt="OctoMCP octopus">
</p>

<h1 align="center">OctoMCP</h1>

<p align="center">Let an AI agent see and drive a Windows desktop, from another machine, over SSH.</p>

OctoMCP is an [MCP](https://modelcontextprotocol.io) server for testing software on a real Windows machine. The agent takes screenshots, clicks, types and presses key combinations, and can run commands. It was built for testing locked-down shells and kiosks, where the question is whether a user can get out.

One installer sets up the test machine. The agent's machine needs `ssh` and `octomcp-connect`, a small program that keeps the agent connected while the test machine restarts.

## How it works

```
Agent machine (Claude Code, T3 Code, any MCP client)
   MCP command:  octomcp-connect tester@testbox
        |
        |  SSH, key login, port 22 (reconnects after a restart)
        v
Test machine
   OctoMCP server (started by the SSH session)
        |
        |  VNC, localhost only
        v
   TightVNC service  -->  the real console desktop
```

- SSH handles sign-in and encryption. The VNC port is never open to the network.
- OctoMCP has its own small VNC client. Over localhost it asks for uncompressed pixels, which is faster than decompressing, and it keeps a live copy of the screen, so a 1080p screenshot takes about a tenth of a second.
- TightVNC runs as a service, so the agent sees the actual console, including the sign-in screen and anything your shell replacement draws.

### Restarting the test machine

Testing a shell means restarting the test machine often, and the agent stays connected through it:

- OpenSSH and TightVNC are Windows services that start automatically, so after a restart the machine takes SSH connections and shows its screen with no one signed in. Nothing has to start at sign-in, so it works with any shell.
- The MCP client starts `octomcp-connect` once, and it stays running for the whole session. Each SSH connection starts a fresh OctoMCP server on the test machine. When a connection drops, `octomcp-connect` opens a new one on the next request.
- While the machine is down, tool calls fail with "The test machine isn't reachable" instead of ending the session. The agent waits and tries again.

The app and its tray icon are only the local window for status, connection details and updates. The agent doesn't need them. The server explains all this to the agent when it connects.

## Set up the test machine

You need Windows 10 or 11 (or Server 2019+).

**1. On the computer the agent runs on, show your SSH public key:**

```powershell
type $env:USERPROFILE\.ssh\id_ed25519.pub
```

No key yet? Run `ssh-keygen -t ed25519` first. A key with a passphrase works too, as long as `ssh-agent` holds it.

**2. On the test machine, run `OctoMCP-Setup-<version>.exe`** from [Releases](https://github.com/petmar20/OctoMCP/releases). The setup isn't code-signed, so Windows may warn you first: choose **More info**, then **Run anyway**.

The wizard asks for:

- **The agent's public key.** Paste it, or open the `.pub` file.
- **The Windows account the agent signs in as.** It defaults to you.

It then installs:

- OpenSSH Server, started automatically, with port 22 open. Setup includes Microsoft's [Win32-OpenSSH](https://github.com/PowerShell/Win32-OpenSSH) installer, so it doesn't need Windows Update. If OpenSSH Server is already installed, setup uses that.
- TightVNC Server as a service, reachable from the test machine only, with a random password.
- OctoMCP in `C:\OctoMCP` (only administrators can change it), with its settings in `C:\ProgramData\OctoMCP`.
- The OctoMCP app, on the desktop, in the Start Menu and in the tray, for everyone who signs in.

When setup finishes, open OctoMCP to see how to connect.

To script the setup instead, run this in an administrator PowerShell:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/petmar20/OctoMCP/main/get.ps1))) -AuthorizedKey 'ssh-ed25519 AAAA...'
```

## Connect the agent

The OctoMCP app shows these with your details filled in, each with a Copy button.

**1. Install `octomcp-connect`.** On Windows:

```powershell
irm https://github.com/petmar20/OctoMCP/releases/latest/download/install-connect.ps1 | iex
```

It goes in `%LOCALAPPDATA%\Programs\OctoMCP` and on your PATH. Restart your MCP client afterwards so it finds the program. On a Mac or Linux, download `octomcp-connect-macos-arm64` or `octomcp-connect-linux-x64` from [Releases](https://github.com/petmar20/OctoMCP/releases), make it executable and put it on your PATH as `octomcp-connect`.

**2. Connect once by hand** to accept the test machine's host key:

```powershell
ssh tester@testbox exit
```

**3. Add the server.** For Claude Code:

```powershell
claude mcp add --scope user octomcp -- octomcp-connect tester@testbox
```

For any other MCP client, use this stdio server entry:

```json
{
  "mcpServers": {
    "octomcp": {
      "command": "octomcp-connect",
      "args": ["tester@testbox"]
    }
  }
}
```

ssh uses your default key. To use another, add `-i path\to\key` before `tester@testbox`; other ssh options pass through the same way. If the test machine isn't installed in `C:\OctoMCP`, add `--launcher D:\path\octomcp.cmd`.

## Tools

| Tool | What it does |
| --- | --- |
| `screenshot` | Captures the screen, scaled so the long edge is at most 1280 pixels. |
| `click` | Left, right or middle click, single or double. |
| `move_mouse` | Moves the pointer, for hover menus and tooltips. |
| `drag` | Drags with the left button held. |
| `scroll` | Scrolls the wheel over a point. |
| `type_text` | Types text. A newline presses Enter. |
| `press_keys` | Presses a key or combination: `win+r`, `alt+f4`, `ctrl+alt+delete`, `ctrl+shift+esc`. |
| `run_command` | Runs PowerShell or cmd as the SSH user and returns the output. |

Coordinates are in screenshot pixels. OctoMCP scales them to the real screen.

Every action tool takes `screenshot: true` to return a screenshot taken after the action, which saves the agent a separate call. Screenshots wait briefly for the screen to settle after input.

`run_command` runs in the SSH session, not on the desktop, so a window it opens won't appear on screen. To open something the agent can see, use the GUI (for example `win+r`).

## The OctoMCP app

**OctoMCP** on the desktop or in the Start Menu, or a double-click on its tray icon, opens a window with:

- **Status:** whether OpenSSH Server and TightVNC are running, and the installed version, with updates.
- **Connect the agent:** the commands for the agent's computer, each with a Copy button. Pick the computer name or an IP address to connect with.
- **Agent activity:** each action the agent takes, live: clicks, typing, key presses, screenshots and commands, with how long they took and whether they failed.

The activity comes from `C:\ProgramData\OctoMCP\activity\activity.jsonl`, which the MCP server writes. The app is written in Rust with [egui](https://github.com/emilk/egui) and builds on Windows, macOS and Linux. For now it only checks the services on Windows, and the tray icon isn't available on Linux.

## Settings

`C:\ProgramData\OctoMCP\config.json` on the test machine:

| Setting | Default | |
| --- | --- | --- |
| `vncHost` | `127.0.0.1` | |
| `vncPort` | `5900` | |
| `vncPassword` | random | Set by the installer. |
| `maxImageEdge` | `1280` | Longest screenshot edge, in pixels. |

Environment variables `VNC_HOST`, `VNC_PORT`, `VNC_PASSWORD` and `OCTOMCP_MAX_IMAGE_EDGE` override the file.

## Security

OctoMCP gives whoever holds the SSH key full control of the test machine's screen, keyboard and command line.

- Use it on test machines only, never on a machine with real data or credentials.
- Sign the agent in with a standard account when you can. An administrator account can also undo the lockdown you're testing.

## Update

Open OctoMCP on the test machine. When a new release is out, it shows **Update to** next to the version. Updating asks for administrator rights. The tray icon also checks twice a day, and offers the update in its menu.

From an administrator PowerShell instead:

```powershell
C:\OctoMCP\update.ps1          # update to the latest release
C:\OctoMCP\update.ps1 -Check   # only check
C:\OctoMCP\update.ps1 -Version v0.2.0   # install a specific release, for example to roll back
```

Each version is kept in its own folder under `C:\OctoMCP\versions`, so an agent that's connected during an update keeps working. It switches to the new version when it reconnects. Updates leave TightVNC, OpenSSH, settings and keys alone.

## Uninstall

On the test machine, uninstall **OctoMCP** in Settings > Apps, or run `C:\OctoMCP\uninstall.ps1` in an administrator PowerShell.

This removes TightVNC, OctoMCP, its settings, the app and the SSH keys it added. Add `-RemoveOpenSsh` to also remove OpenSSH Server.

## Develop

```powershell
cd server
npm install
npm test
```

Point the server at any VNC server with `VNC_HOST`, `VNC_PORT` and `VNC_PASSWORD`, then run `node src/index.js`.

The app:

```powershell
cd app
cargo test
cargo run                # the window
cargo run -- --tray      # the tray icon
cargo run -- --connection
```

Set `OCTOMCP_ACTIVITY_LOG` to read a different activity log.

`octomcp-connect`, for the agent's computer:

```powershell
cd connect
cargo build --release
```

Set `OCTOMCP_SSH` to use an ssh program that isn't on the PATH.

Pushing a `v*` tag builds the release: the setup wizard, a zip with the server and its dependencies, Node.js, the app, and the signed TightVNC and OpenSSH installers, and `octomcp-connect` for Windows, macOS and Linux.

## License

OctoMCP is MIT licensed. The release zip bundles TightVNC (GPL v2), Win32-OpenSSH and Node.js unchanged; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
