#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Sets up this Windows machine so an AI agent can drive it through OctoMCP.

.DESCRIPTION
    Installs OpenSSH Server, TightVNC (listening on localhost only) and the OctoMCP server.
    The agent's machine connects over SSH with the key you pass in and starts OctoMCP there.

.PARAMETER AuthorizedKey
    The agent machine's SSH public key: the key text, or a path to a .pub file.

.PARAMETER User
    The Windows account the agent signs in as. Defaults to the current user.

.PARAMETER InstallDir
    Where OctoMCP is installed. No spaces allowed, since it goes on the SSH command line.
#>
[CmdletBinding()]
param(
    [string] $AuthorizedKey,
    [string] $User = $env:USERNAME,
    [string] $InstallDir = 'C:\OctoMCP'
)

$ErrorActionPreference = 'Stop'
$ConfigDir = Join-Path $env:ProgramData 'OctoMCP'
$ConfigPath = Join-Path $ConfigDir 'config.json'
$KeyComment = 'octomcp'

function Write-Step([string] $Message) {
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function New-RandomPassword([int] $Length) {
    $alphabet = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $chars = foreach ($b in $bytes) { $alphabet[$b % $alphabet.Length] }
    return -join $chars
}

function Get-AuthorizedKeyLine([string] $KeyOrPath) {
    if ([string]::IsNullOrWhiteSpace($KeyOrPath)) {
        $KeyOrPath = Read-Host "Paste the agent machine's SSH public key (the line starting with ssh-ed25519)"
    }
    if (Test-Path -LiteralPath $KeyOrPath) {
        $KeyOrPath = Get-Content -LiteralPath $KeyOrPath -Raw
    }

    $fields = $KeyOrPath.Trim() -split '\s+'
    if ($fields.Count -lt 2 -or $fields[0] -notmatch '^(ssh-|ecdsa-|sk-)') {
        throw "That doesn't look like an SSH public key. It should start with ssh-ed25519 or ssh-rsa."
    }
    # The fixed comment lets uninstall.ps1 find and remove the key.
    return "$($fields[0]) $($fields[1]) $KeyComment"
}

function Test-IsAdministrator([string] $UserName) {
    $members = & net.exe localgroup Administrators
    foreach ($member in $members) {
        $name = $member.Trim()
        if ($name -eq $UserName -or $name.EndsWith("\$UserName")) {
            return $true
        }
    }
    return $false
}

function Install-OpenSshServer {
    Write-Step 'OpenSSH Server'
    $capability = Get-WindowsCapability -Online | Where-Object { $_.Name -like 'OpenSSH.Server*' } | Select-Object -First 1
    if ($capability -and $capability.State -ne 'Installed') {
        Write-Host 'Installing (this can take a few minutes)...'
        Add-WindowsCapability -Online -Name $capability.Name | Out-Null
    }

    Set-Service -Name sshd -StartupType Automatic
    Start-Service -Name sshd

    if (-not (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' `
            -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow | Out-Null
    }
    Enable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP'
    Write-Host 'sshd is running on port 22.'
}

function Add-AuthorizedKey([string] $KeyLine, [string] $UserName) {
    Write-Step "SSH key for $UserName"

    if (Test-IsAdministrator $UserName) {
        # sshd on Windows reads keys for administrators from this one shared file.
        $keyFile = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    }
    else {
        $sid = (Get-LocalUser -Name $UserName).SID.Value
        $userProfile = Get-CimInstance Win32_UserProfile | Where-Object { $_.SID -eq $sid }
        if ($userProfile) {
            $profileDir = $userProfile.LocalPath
        }
        else {
            # The account hasn't signed in yet; Windows will create this folder on first sign-in.
            $profileDir = Join-Path (Split-Path $env:USERPROFILE -Parent) $UserName
        }
        $sshDir = Join-Path $profileDir '.ssh'
        New-Item -ItemType Directory -Force -Path $sshDir | Out-Null
        $keyFile = Join-Path $sshDir 'authorized_keys'
    }

    $existing = @()
    if (Test-Path -LiteralPath $keyFile) {
        $existing = @(Get-Content -LiteralPath $keyFile)
    }
    $keyBody = ($KeyLine -split ' ')[1]
    if ($existing | Where-Object { $_ -match [regex]::Escape($keyBody) }) {
        Write-Host "Key is already in $keyFile."
    }
    else {
        Add-Content -LiteralPath $keyFile -Value $KeyLine -Encoding ascii
        Write-Host "Added key to $keyFile."
    }

    if ($keyFile -like "$env:ProgramData*") {
        # sshd ignores this file unless only Administrators and SYSTEM can access it.
        & icacls.exe $keyFile /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
    }
}

function Get-TightVncInstall {
    $uninstallKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    return Get-ItemProperty $uninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'TightVNC*' } |
        Select-Object -First 1
}

function Install-TightVnc {
    Write-Step 'TightVNC Server'

    if (Get-TightVncInstall) {
        if (Test-Path -LiteralPath $ConfigPath) {
            Write-Host 'Already installed by OctoMCP. Keeping its settings.'
            return (Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json).vncPassword
        }
        throw 'TightVNC is already installed. Uninstall it in Settings > Apps, then run this installer again.'
    }

    $msi = Get-ChildItem -Path (Join-Path $PSScriptRoot 'tightvnc') -Filter '*.msi' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $msi) {
        throw "The TightVNC installer is missing. Download the OctoMCP release zip, which includes it."
    }

    $signature = Get-AuthenticodeSignature -FilePath $msi.FullName
    if ($signature.Status -ne 'Valid') {
        throw "The TightVNC installer's signature isn't valid ($($signature.Status)). Download the release again."
    }

    $vncPassword = New-RandomPassword 8
    $controlPassword = New-RandomPassword 8
    $arguments = @(
        '/i', "`"$($msi.FullName)`"", '/quiet', '/norestart',
        'ADDLOCAL=Server',
        'SERVER_REGISTER_AS_SERVICE=1',
        'SERVER_ADD_FIREWALL_EXCEPTION=0',
        'SERVER_ALLOW_SAS=1',
        'SET_USEVNCAUTHENTICATION=1', 'VALUE_OF_USEVNCAUTHENTICATION=1',
        'SET_PASSWORD=1', "VALUE_OF_PASSWORD=$vncPassword",
        'SET_USECONTROLAUTHENTICATION=1', 'VALUE_OF_USECONTROLAUTHENTICATION=1',
        'SET_CONTROLPASSWORD=1', "VALUE_OF_CONTROLPASSWORD=$controlPassword",
        'SET_LOOPBACKONLY=1', 'VALUE_OF_LOOPBACKONLY=1',
        'SET_ALLOWLOOPBACK=1', 'VALUE_OF_ALLOWLOOPBACK=1',
        'SET_ACCEPTHTTPCONNECTIONS=1', 'VALUE_OF_ACCEPTHTTPCONNECTIONS=0'
    )

    $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList $arguments -Wait -PassThru
    if ($process.ExitCode -ne 0 -and $process.ExitCode -ne 3010) {
        throw "TightVNC setup failed with exit code $($process.ExitCode)."
    }
    Write-Host 'TightVNC is running as a service, reachable from this machine only.'
    return $vncPassword
}

function Install-OctoMcpFiles {
    Write-Step "OctoMCP files in $InstallDir"

    $serverDir = Join-Path $InstallDir 'server'
    if (Test-Path -LiteralPath $serverDir) {
        Remove-Item -LiteralPath $serverDir -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

    foreach ($item in 'node', 'server', 'octomcp.cmd', 'uninstall.ps1') {
        $source = Join-Path $PSScriptRoot $item
        if (-not (Test-Path -LiteralPath $source)) {
            throw "$item is missing next to install.ps1. Use the OctoMCP release zip."
        }
        Copy-Item -LiteralPath $source -Destination $InstallDir -Recurse -Force
    }
    Get-ChildItem -LiteralPath $InstallDir -Recurse -File | Unblock-File
    Write-Host 'Copied.'
}

function Write-OctoMcpConfig([string] $VncPassword, [string] $UserName) {
    Write-Step 'OctoMCP settings'
    New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null

    $config = [ordered]@{
        vncHost     = '127.0.0.1'
        vncPort     = 5900
        vncPassword = $VncPassword
    }
    # Written without a byte order mark, which Node's JSON parser rejects.
    [System.IO.File]::WriteAllText($ConfigPath, ($config | ConvertTo-Json))

    & icacls.exe $ConfigDir /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' /grant '*S-1-5-32-544:(OI)(CI)F' `
        /grant "${UserName}:(OI)(CI)R" | Out-Null
    Write-Host "Saved to $ConfigPath (readable by $UserName and administrators)."
}

function Show-AgentSetup([string] $UserName) {
    $addresses = Get-NetIPAddress -AddressFamily IPv4 |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
        Select-Object -ExpandProperty IPAddress
    $hostName = $env:COMPUTERNAME
    $launcher = Join-Path $InstallDir 'octomcp.cmd'

    Write-Host ''
    Write-Host 'OctoMCP is ready.' -ForegroundColor Green
    Write-Host ''
    Write-Host "This machine: $hostName ($($addresses -join ', '))"
    Write-Host ''
    Write-Host 'On the agent machine, connect once by hand to accept the host key:'
    Write-Host "  ssh -i ~/.ssh/octomcp $UserName@$hostName exit"
    Write-Host ''
    Write-Host 'Then add the MCP server (Claude Code):'
    Write-Host "  claude mcp add octomcp -- ssh -T -i ~/.ssh/octomcp -o BatchMode=yes $UserName@$hostName $launcher"
    Write-Host ''
}

if ($InstallDir -match '\s') {
    throw 'InstallDir must not contain spaces.'
}
if (-not (Get-LocalUser -Name $User -ErrorAction SilentlyContinue)) {
    throw "There's no local account named $User. Pass -User with the account the agent should sign in as."
}

$keyLine = Get-AuthorizedKeyLine $AuthorizedKey
Install-OpenSshServer
Add-AuthorizedKey $keyLine $User
$vncPassword = Install-TightVnc
Install-OctoMcpFiles
Write-OctoMcpConfig $vncPassword $User
Show-AgentSetup $User
