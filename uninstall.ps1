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

Write-Step 'TightVNC Server'
$tightVnc = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like 'TightVNC*' } |
    Select-Object -First 1
if ($tightVnc) {
    $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList '/x', $tightVnc.PSChildName, '/quiet', '/norestart' -Wait -PassThru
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

Write-Step 'Update button'
foreach ($profileDir in Get-ChildItem -Directory (Split-Path $env:USERPROFILE -Parent)) {
    $shortcut = Join-Path $profileDir.FullName 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Update OctoMCP.lnk'
    if (Test-Path -LiteralPath $shortcut) {
        Remove-Item -LiteralPath $shortcut -Force
        Write-Host "Removed $shortcut."
    }
}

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
    $capability = Get-WindowsCapability -Online | Where-Object { $_.Name -like 'OpenSSH.Server*' } | Select-Object -First 1
    if ($capability -and $capability.State -eq 'Installed') {
        Remove-WindowsCapability -Online -Name $capability.Name | Out-Null
        Write-Host 'Uninstalled.'
    }
}

Write-Host ''
Write-Host 'OctoMCP is removed.' -ForegroundColor Green
