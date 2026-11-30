<p align="center">
  <img src="assets/octomcp.svg" width="128" height="128" alt="OctoMCP octopus">
</p>

<h1 align="center">OctoMCP</h1>

<p align="center">Let an AI agent see and drive a Windows desktop, from another machine, over SSH.</p>

OctoMCP is an [MCP](https://modelcontextprotocol.io) server for testing software on a real Windows machine. The agent takes screenshots, clicks, types and presses key combinations, and can run commands. It was built for testing locked-down shells and kiosks, where the question is whether a user can get out.

One installer sets up the test machine. The agent's machine needs nothing but `ssh`.

## How it works

```
Agent machine (Claude Code, T3 Code, any MCP client)
   MCP command:  ssh tester@testbox C:\OctoMCP\octomcp.cmd
        |
        |  SSH, key login, port 22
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

## Set up the test machine

You need Windows 10 or 11 (or Server 2019+), an administrator PowerShell, and internet access for the OpenSSH install.

**1. On the agent machine, make a key** (skip if you already have one for OctoMCP):

```powershell
ssh-keygen -t ed25519 -f ~/.ssh/octomcp -C octomcp
Get-Content ~/.ssh/octomcp.pub
```

**2. On the test machine, in an administrator PowerShell**, paste the public key into this:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/petmar20/OctoMCP/main/get.ps1))) -AuthorizedKey 'ssh-ed25519 AAAA... octomcp'
```

This downloads the latest release and installs:

- OpenSSH Server, started automatically, with port 22 open.
- TightVNC Server as a service, reachable from the test machine only, with a random password.
- OctoMCP in `C:\OctoMCP` (only administrators can change it), with its settings in `C:\ProgramData\OctoMCP\config.json`.
- An **Update OctoMCP** shortcut in your Start Menu.

The agent signs in as the account that ran the installer. To use another local account, add `-User tester`.

Prefer not to pipe a script? Download `OctoMCP-<version>.zip` from [Releases](https://github.com/petmar20/OctoMCP/releases), unzip it, and run `.\install.ps1 -AuthorizedKey 'ssh-ed25519 AAAA...'` from that folder.

## Connect the agent

**1. Sign in once by hand** to accept the test machine's host key:

```powershell
ssh -i ~/.ssh/octomcp tester@testbox exit
```

**2. Add the server.** For Claude Code:

```powershell
claude mcp add octomcp -- ssh -T -i ~/.ssh/octomcp -o BatchMode=yes tester@testbox C:\OctoMCP\octomcp.cmd
```

For any other MCP client, use this stdio server entry:

```json
{
  "mcpServers": {
    "octomcp": {
      "command": "ssh",
      "args": ["-T", "-i", "~/.ssh/octomcp", "-o", "BatchMode=yes", "tester@testbox", "C:\\OctoMCP\\octomcp.cmd"]
    }
  }
}
```

The installer prints both lines with your machine's name filled in.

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
- Use a key made just for OctoMCP.
- Sign the agent in with a standard account when you can. An administrator account can also undo the lockdown you're testing.

## Update

On the test machine, open **Update OctoMCP** from the Start Menu. It checks GitHub, asks before updating, and asks for administrator rights only to install.

The shortcut is only in the Start Menu of the administrator who ran the installer, so a locked-down test account doesn't get a PowerShell launcher.

From an administrator PowerShell instead:

```powershell
C:\OctoMCP\update.ps1          # update to the latest release
C:\OctoMCP\update.ps1 -Check   # only check
C:\OctoMCP\update.ps1 -Version v0.2.0   # install a specific release, for example to roll back
```

Each version is kept in its own folder under `C:\OctoMCP\versions`, so an agent that's connected during an update keeps working. It switches to the new version when it reconnects. Updates leave TightVNC, OpenSSH, settings and keys alone.

## Uninstall

On the test machine, in an administrator PowerShell:

```powershell
C:\OctoMCP\uninstall.ps1
```

This removes TightVNC, OctoMCP, its settings, the update shortcut and the SSH keys it added. Add `-RemoveOpenSsh` to also remove OpenSSH Server.

## Develop

```powershell
cd server
npm install
npm test
```

Point the server at any VNC server with `VNC_HOST`, `VNC_PORT` and `VNC_PASSWORD`, then run `node src/index.js`.

Pushing a `v*` tag builds the release zip: the server with its dependencies, Node.js, and the signed TightVNC installer.

## License

OctoMCP is MIT licensed. The release zip bundles TightVNC (GPL v2) and Node.js unchanged; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
