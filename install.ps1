#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Sets up this Windows machine so an AI agent can drive it through OctoMCP.

.DESCRIPTION
    Installs OpenSSH Server, TightVNC (listening on localhost only) and the OctoMCP server.
    The agent's machine connects over SSH with the key you pass in and starts OctoMCP there.

.PARAMETER AuthorizedKey
    The agent machine's SSH public key: the key text, or a path to a .pub file. Asked for if left out.

.PARAMETER User
    The Windows account the agent signs in as. Defaults to the current user.

.PARAMETER InstallDir
    Where OctoMCP is installed. No spaces allowed, since it goes on the SSH command line.

.PARAMETER FilesOnly
    Only install this release's OctoMCP files. update.ps1 uses this.
#>
[CmdletBinding()]
param(
    [string] $AuthorizedKey,
    [string] $User = $env:USERNAME,
    [string] $InstallDir = 'C:\OctoMCP',
    [switch] $FilesOnly
)

$ErrorActionPreference = 'Stop'
$ConfigDir = Join-Path $env:ProgramData 'OctoMCP'
$ConfigPath = Join-Path $ConfigDir 'config.json'
$KeyComment = 'octomcp'
$Version = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'VERSION') -Raw).Trim()
$AppName = 'octomcp-app.exe'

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

function Get-BundledMsi([string] $Folder, [string] $Name, [string] $Signer) {
    $msi = Get-ChildItem -Path (Join-Path $PSScriptRoot $Folder) -Filter '*.msi' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $msi) {
        throw "The $Name installer is missing. Download the OctoMCP release zip, which includes it."
    }
    $signature = Get-AuthenticodeSignature -FilePath $msi.FullName
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch $Signer) {
        throw "The $Name installer's signature isn't valid ($($signature.Status)). Download the release again."
    }
    return $msi
}

# Waits for msiexec only. Start-Process -Wait would also wait for anything it leaves running.
function Invoke-Msiexec([string[]] $Arguments, [string] $Name) {
    $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList $Arguments -PassThru
    $null = $process.Handle
    $process.WaitForExit()
    if ($process.ExitCode -ne 0 -and $process.ExitCode -ne 3010) {
        throw "$Name setup failed with exit code $($process.ExitCode)."
    }
}

function Install-OpenSshServer {
    Write-Step 'OpenSSH Server'
    if (Get-Service -Name sshd -ErrorAction SilentlyContinue) {
        Write-Host 'Already installed.'
    }
    else {
        $msi = Get-BundledMsi 'openssh' 'OpenSSH' 'Microsoft Corporation'
        Write-Host "Installing $($msi.Name)..."
        Invoke-Msiexec @('/i', "`"$($msi.FullName)`"", 'ADDLOCAL=Server', '/quiet', '/norestart') 'OpenSSH'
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

    $msi = Get-BundledMsi 'tightvnc' 'TightVNC' 'GlavSoft'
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

    Invoke-Msiexec $arguments 'TightVNC'
    Write-Host 'TightVNC is running as a service, reachable from this machine only.'
    return $vncPassword
}

function Copy-ReleaseItem([string] $Name, [string] $Destination) {
    $source = Join-Path $PSScriptRoot $Name
    if (-not (Test-Path -LiteralPath $source)) {
        throw "$Name is missing next to install.ps1. Use the OctoMCP release zip."
    }
    Copy-Item -LiteralPath $source -Destination $Destination -Recurse -Force
}

function Protect-InstallDir {
    # Only administrators may change OctoMCP's files, since they run as the agent's account.
    & icacls.exe $InstallDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' /grant:r '*S-1-5-32-544:(OI)(CI)F' `
        /grant:r '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
}

# The app is usually running (its tray icon), which locks its file. Windows still allows renaming
# a running program, so the old one is moved aside and removed on the next update.
function Install-AppProgram {
    $target = Join-Path $InstallDir $AppName
    $old = Join-Path $InstallDir 'octomcp-app.old.exe'
    Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $target) {
        Move-Item -LiteralPath $target -Destination $old -Force
    }
    Copy-ReleaseItem $AppName $InstallDir
}

# Each version gets its own folder, and the "current" file picks one. Sessions that are already
# running keep their files, and new sessions start the new version.
function Install-OctoMcpFiles {
    Write-Step "OctoMCP $Version in $InstallDir"
    New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir 'versions') | Out-Null
    Protect-InstallDir

    $versionDir = Join-Path $InstallDir "versions\$Version"
    if (Test-Path -LiteralPath $versionDir) {
        Write-Host "$Version is already there."
    }
    else {
        $partialDir = "$versionDir.partial"
        if (Test-Path -LiteralPath $partialDir) {
            Remove-Item -LiteralPath $partialDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $partialDir | Out-Null
        foreach ($item in 'node', 'server', 'VERSION') {
            Copy-ReleaseItem $item $partialDir
        }
        Get-ChildItem -LiteralPath $partialDir -Recurse -File | Unblock-File
        Rename-Item -LiteralPath $partialDir -NewName $Version
    }

    foreach ($item in 'octomcp.cmd', 'update.ps1', 'uninstall.ps1', 'octomcp.ico') {
        Copy-ReleaseItem $item $InstallDir
    }
    Install-AppProgram
    Get-ChildItem -LiteralPath $InstallDir -File | Unblock-File

    $currentPath = Join-Path $InstallDir 'current'
    $previous = $null
    if (Test-Path -LiteralPath $currentPath) {
        $previous = (Get-Content -LiteralPath $currentPath -Raw).Trim()
    }
    [System.IO.File]::WriteAllText($currentPath, $Version)
    Write-Host "New sessions use $Version."

    # Layout from 0.1.x, which kept one copy at the top level.
    foreach ($legacy in 'node', 'server') {
        Remove-Item -LiteralPath (Join-Path $InstallDir $legacy) -Recurse -Force -ErrorAction SilentlyContinue
    }

    # Keep the current and previous versions. A version still in use can't be deleted yet; the next update retries.
    foreach ($dir in Get-ChildItem -LiteralPath (Join-Path $InstallDir 'versions') -Directory) {
        if ($dir.Name -ne $Version -and $dir.Name -ne $previous) {
            Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# The app's tray icon starts for everyone who signs in, and its window is in everyone's Start Menu and desktop.
function Register-App {
    Write-Step 'OctoMCP app'
    $app = Join-Path $InstallDir $AppName
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'OctoMCP' -Value "`"$app`" --tray"

    $shell = New-Object -ComObject WScript.Shell
    foreach ($folder in 'CommonPrograms', 'CommonDesktopDirectory') {
        $shortcut = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath($folder)) 'OctoMCP.lnk'))
        $shortcut.TargetPath = $app
        $shortcut.Description = 'OctoMCP status, connection details and agent activity'
        $shortcut.Save()
    }

    # Earlier versions: v0.2.0's update shortcut, and v0.3.0's tray script, which started for one user.
    Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath('Programs')) 'Update OctoMCP.lnk') -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'OctoMCP' -ErrorAction SilentlyContinue
    $oldTray = Join-Path $InstallDir 'tray.ps1'
    Get-CimInstance Win32_Process |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($oldTray) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $oldTray -ErrorAction SilentlyContinue

    Write-Host 'Added OctoMCP to the Start Menu and desktop. Its tray icon starts when anyone signs in.'
}

function Write-OctoMcpConfig([string] $VncPassword, [string] $UserName) {
    Write-Step 'OctoMCP settings'
    New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null

    # Everyone can read this folder: the OctoMCP app shows the agent's account and activity to whoever is signed in.
    & icacls.exe $ConfigDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' /grant:r '*S-1-5-32-544:(OI)(CI)F' `
        /grant:r '*S-1-5-32-545:(OI)(CI)RX' | Out-Null

    $config = [ordered]@{
        vncHost     = '127.0.0.1'
        vncPort     = 5900
        vncPassword = $VncPassword
    }
    # Written without a byte order mark, which Node's JSON parser rejects.
    [System.IO.File]::WriteAllText($ConfigPath, ($config | ConvertTo-Json))
    # The VNC password is for the agent's account and administrators only.
    & icacls.exe $ConfigPath /inheritance:r /grant:r '*S-1-5-18:F' /grant:r '*S-1-5-32-544:F' /grant:r "${UserName}:R" | Out-Null

    $agent = [ordered]@{ agentUser = $UserName }
    [System.IO.File]::WriteAllText((Join-Path $ConfigDir 'agent.json'), ($agent | ConvertTo-Json))

    # The MCP server, running as the agent's account, logs what the agent does here.
    $activityDir = Join-Path $ConfigDir 'activity'
    New-Item -ItemType Directory -Force -Path $activityDir | Out-Null
    & icacls.exe $activityDir /grant "${UserName}:(OI)(CI)M" | Out-Null
    Write-Host "Saved to $ConfigDir."
}

function Show-ConnectionDetails {
    Write-Host ''
    Write-Host 'OctoMCP is ready.' -ForegroundColor Green
    Write-Host ''
    & (Join-Path $InstallDir $AppName) --connection | Out-String | Write-Host
}

# The setup wizard registers OctoMCP in Settings > Apps; keep its version current after updates.
function Update-AppsEntry {
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OctoMCP_is1'
    if (Test-Path $key) {
        Set-ItemProperty -Path $key -Name DisplayVersion -Value $Version
    }
}

if ($InstallDir -match '\s') {
    throw 'InstallDir must not contain spaces.'
}

if ($FilesOnly) {
    Install-OctoMcpFiles
    Update-AppsEntry
    Register-App
    return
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
Register-App
Show-ConnectionDetails
