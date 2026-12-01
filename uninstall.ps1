#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Removes OctoMCP, its TightVNC server and the agent's SSH keys from this machine.

.PARAMETER RemoveOpenSsh
    Also uninstall OpenSSH Server.

.PARAMETER InstallDir
    Where OctoMCP was installed.
#>
[CmdletBinding()]
param(
    [switch] $RemoveOpenSsh,
    [string] $InstallDir = 'C:\OctoMCP'
)

$ErrorActionPreference = 'Stop'
$KeyComment = 'octomcp'

function Write-Step([string] $Message) {
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Remove-OctoMcpKeys([string] $KeyFile) {
    if (-not (Test-Path -LiteralPath $KeyFile)) { return }
    $lines = @(Get-Content -LiteralPath $KeyFile)
    $kept = @($lines | Where-Object { -not $_.TrimEnd().EndsWith(" $KeyComment") })
    if ($kept.Count -ne $lines.Count) {
        Set-Content -LiteralPath $KeyFile -Value $kept -Encoding ascii
        Write-Host "Removed $($lines.Count - $kept.Count) key(s) from $KeyFile."
    }
}

Set-Location $env:TEMP

Write-Step 'Running OctoMCP processes'
# Agent sessions run node.exe and the app runs octomcp-app.exe from the install folder.
# v0.3.0's tray ran PowerShell with tray.ps1.
$trayScript = Join-Path $InstallDir 'tray.ps1'
$running = Get-CimInstance Win32_Process | Where-Object {
    ($_.ExecutablePath -and $_.ExecutablePath.StartsWith("$InstallDir\", [StringComparison]::OrdinalIgnoreCase)) -or
    ($_.CommandLine -and $_.CommandLine.Contains($trayScript))
}
foreach ($process in $running) {
    Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
}
Write-Host "Stopped $(@($running).Count)."

Write-Step 'TightVNC Server'
$tightVnc = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like 'TightVNC*' } |
    Select-Object -First 1
if ($tightVnc) {
    $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList '/x', $tightVnc.PSChildName, '/quiet', '/norestart' -PassThru
    $null = $process.Handle
    $process.WaitForExit()
    Write-Host "Uninstalled (exit code $($process.ExitCode))."
}
else {
    Write-Host 'Not installed.'
}

Write-Step 'SSH keys added by OctoMCP'
Remove-OctoMcpKeys (Join-Path $env:ProgramData 'ssh\administrators_authorized_keys')
foreach ($profileDir in Get-ChildItem -Directory (Split-Path $env:USERPROFILE -Parent)) {
    Remove-OctoMcpKeys (Join-Path $profileDir.FullName '.ssh\authorized_keys')
}

Write-Step 'OctoMCP app'
Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'OctoMCP' -ErrorAction SilentlyContinue
foreach ($folder in 'CommonPrograms', 'CommonDesktopDirectory') {
    Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath($folder)) 'OctoMCP.lnk') -ErrorAction SilentlyContinue
}
Write-Host 'Removed the shortcuts and tray startup entry.'
# v0.3.0 registered its tray for one user; their registry is loaded while they're signed in.
foreach ($userHive in Get-ChildItem 'Registry::HKEY_USERS') {
    $runKey = "Registry::$($userHive.Name)\Software\Microsoft\Windows\CurrentVersion\Run"
    if (Get-ItemProperty -Path $runKey -Name 'OctoMCP' -ErrorAction SilentlyContinue) {
        Remove-ItemProperty -Path $runKey -Name 'OctoMCP'
        Write-Host "Removed the tray startup entry from $($userHive.PSChildName)."
    }
}
# v0.2.0 used a Start Menu shortcut instead.
foreach ($profileDir in Get-ChildItem -Directory (Split-Path $env:USERPROFILE -Parent)) {
    $shortcut = Join-Path $profileDir.FullName 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Update OctoMCP.lnk'
    Remove-Item -LiteralPath $shortcut -Force -ErrorAction SilentlyContinue
}

# The setup wizard's entry in Settings > Apps, when this script is run directly.
Remove-Item -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OctoMCP_is1' -Recurse -ErrorAction SilentlyContinue

Write-Step 'OctoMCP files and settings'
foreach ($path in $InstallDir, (Join-Path $env:ProgramData 'OctoMCP')) {
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Recurse -Force
        Write-Host "Removed $path."
    }
}

if ($RemoveOpenSsh) {
    Write-Step 'OpenSSH Server'
    Stop-Service -Name sshd -ErrorAction SilentlyContinue
    # Setup installs Microsoft's OpenSSH MSI. Older versions used the Windows optional feature.
    $openSsh = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'OpenSSH*' } |
        Select-Object -First 1
    if ($openSsh) {
        $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList '/x', $openSsh.PSChildName, '/quiet', '/norestart' -PassThru
        $null = $process.Handle
        $process.WaitForExit()
        Write-Host "Uninstalled (exit code $($process.ExitCode))."
    }
    else {
        $capability = Get-WindowsCapability -Online | Where-Object { $_.Name -like 'OpenSSH.Server*' } | Select-Object -First 1
        if ($capability -and $capability.State -eq 'Installed') {
            Remove-WindowsCapability -Online -Name $capability.Name | Out-Null
            Write-Host 'Uninstalled.'
        }
    }
}

Write-Host ''
Write-Host 'OctoMCP is removed.' -ForegroundColor Green
