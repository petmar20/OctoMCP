<#
.SYNOPSIS
    Updates OctoMCP to the latest GitHub release.

.DESCRIPTION
    Downloads the release, checks its SHA-256, and installs its files next to the current version.
    Sessions that are already running keep the old version until they reconnect.
    TightVNC, OpenSSH, settings and keys are left as they are.

.PARAMETER Check
    Only report whether a newer release is available.

.PARAMETER Version
    Install this release tag (for example v0.1.1) instead of the latest. Use it to roll back.

.PARAMETER Gui
    Ask and report in dialog boxes. The "Update OctoMCP" Start Menu shortcut uses this.

.PARAMETER Confirmed
    Skip the "Update now?" question. Used when the script restarts itself as administrator.
#>
[CmdletBinding()]
param(
    [switch] $Check,
    [string] $Version = 'latest',
    [switch] $Gui,
    [switch] $Confirmed
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo = 'petmar20/OctoMCP'
$LogPath = Join-Path $env:ProgramData 'OctoMCP\update.log'

function Show-Message([string] $Text, [string] $Buttons = 'OK', [string] $Icon = 'Information') {
    Write-Host $Text
    if (-not $Gui) { return 'OK' }
    Add-Type -AssemblyName System.Windows.Forms
    return [System.Windows.Forms.MessageBox]::Show($Text, 'OctoMCP', $Buttons, $Icon).ToString()
}

function Write-Log([string] $Message) {
    try {
        Add-Content -LiteralPath $LogPath -Value "$(Get-Date -Format s) $Message"
    }
    catch {
        # Only administrators can write the log; checking for updates still works without it.
    }
}

function Test-IsElevated {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal] $identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-Release([string] $Tag) {
    if ($Tag -eq 'latest') {
        $url = "https://api.github.com/repos/$Repo/releases/latest"
    }
    else {
        $url = "https://api.github.com/repos/$Repo/releases/tags/$Tag"
    }
    return Invoke-RestMethod -Uri $url -Headers @{ 'User-Agent' = 'OctoMCP-updater' }
}

function Get-VerifiedZip($Release, [string] $Destination) {
    $zip = $Release.assets | Where-Object { $_.name -like 'OctoMCP-*.zip' } | Select-Object -First 1
    $checksum = $Release.assets | Where-Object { $_.name -like 'OctoMCP-*.zip.sha256' } | Select-Object -First 1
    if (-not $zip -or -not $checksum) {
        throw "Release $($Release.tag_name) is missing its zip or checksum."
    }

    Invoke-WebRequest -Uri $zip.browser_download_url -OutFile $Destination -UseBasicParsing
    $expected = ((Invoke-RestMethod -Uri $checksum.browser_download_url) -split '\s+')[0]
    $actual = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash
    if ($actual -ne $expected) {
        Remove-Item -LiteralPath $Destination -Force
        throw "The download of $($Release.tag_name) is damaged. Try again."
    }
}

function Install-Release($Release) {
    $tag = $Release.tag_name
    $workDir = Join-Path $env:TEMP "OctoMCP-update-$tag"
    $zipPath = "$workDir.zip"
    Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host "Downloading OctoMCP $tag..."
    Get-VerifiedZip $Release $zipPath
    Expand-Archive -LiteralPath $zipPath -DestinationPath $workDir
    Get-ChildItem -LiteralPath $workDir -Recurse -File | Unblock-File

    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $workDir 'install.ps1') -FilesOnly -InstallDir $PSScriptRoot
    if ($LASTEXITCODE -ne 0) {
        throw "Installing $tag failed."
    }
    Remove-Item -LiteralPath $workDir, $zipPath -Recurse -Force -ErrorAction SilentlyContinue
}

try {
    $installed = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'current') -Raw).Trim()
    $release = Get-Release $Version
    $target = $release.tag_name

    if ($target -eq $installed) {
        Show-Message "OctoMCP $installed is up to date." | Out-Null
        return
    }
    if ($Check) {
        Show-Message "OctoMCP $target is available. You have $installed." | Out-Null
        return
    }
    if ($Gui -and -not $Confirmed) {
        $answer = Show-Message "OctoMCP $target is available. You have $installed.`n`nUpdate now?" 'YesNo' 'Question'
        if ($answer -ne 'Yes') { return }
    }

    if (-not (Test-IsElevated)) {
        if (-not $Gui) {
            throw 'Updating OctoMCP needs an administrator. Run update.ps1 from an administrator PowerShell.'
        }
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Gui', '-Confirmed', '-Version', $target)
        try {
            Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -Verb RunAs
        }
        catch {
            # The administrator prompt was cancelled.
        }
        return
    }

    Install-Release $release
    Write-Log "Updated OctoMCP from $installed to $target."
    Show-Message "OctoMCP is updated to $target. Reconnect the agent to use it." | Out-Null
}
catch {
    Write-Log "Update failed: $($_.Exception.Message)"
    Show-Message "OctoMCP couldn't update. $($_.Exception.Message)" 'OK' 'Error' | Out-Null
    exit 1
}
