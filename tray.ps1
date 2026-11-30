<#
.SYNOPSIS
    OctoMCP's system tray icon: shows the installed version, checks for updates and shows how to connect.

.DESCRIPTION
    Starts when the administrator who installed OctoMCP signs in. It never starts for other accounts,
    since its menu opens PowerShell and Notepad, which a locked-down test account must not get.
#>
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$Repo = 'petmar20/OctoMCP'
$InstallDir = $PSScriptRoot
$ConnectionDetails = Join-Path $env:ProgramData 'OctoMCP\connect.txt'
$CheckEveryMs = 12 * 60 * 60 * 1000

# One icon per signed-in session.
$mutex = New-Object System.Threading.Mutex($false, 'Local\OctoMCPTray')
if (-not $mutex.WaitOne(0)) {
    return
}

function Get-InstalledVersion {
    return (Get-Content -LiteralPath (Join-Path $InstallDir 'current') -Raw).Trim()
}

function Get-LatestVersion {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" `
        -Headers @{ 'User-Agent' = 'OctoMCP-tray' } -TimeoutSec 15
    return $release.tag_name
}

function Start-Update {
    $script = Join-Path $InstallDir 'update.ps1'
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$script`"", '-Gui')
}

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = New-Object System.Drawing.Icon (Join-Path $InstallDir 'octomcp.ico')

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$versionItem = $menu.Items.Add('OctoMCP')
$versionItem.Enabled = $false
$menu.Items.Add('-') | Out-Null
$menu.Items.Add('Check for updates').add_Click({ Start-Update })
$menu.Items.Add('How to connect').add_Click({ Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$ConnectionDetails`"" })
$menu.Items.Add('-') | Out-Null
$menu.Items.Add('Quit').add_Click({
        $tray.Visible = $false
        [System.Windows.Forms.Application]::Exit()
    })

function Update-VersionLabel {
    $label = "OctoMCP $(Get-InstalledVersion)"
    $versionItem.Text = $label
    $tray.Text = $label
}

function Test-ForUpdate {
    Update-VersionLabel
    try {
        $latest = Get-LatestVersion
    }
    catch {
        return # Offline or GitHub unavailable; the next check tries again.
    }
    if ($latest -and $latest -ne (Get-InstalledVersion)) {
        $tray.BalloonTipTitle = 'OctoMCP'
        $tray.BalloonTipText = "OctoMCP $latest is available. Click to update."
        $tray.ShowBalloonTip(10000)
    }
}

$menu.add_Opening({ Update-VersionLabel })
$tray.add_BalloonTipClicked({ Start-Update })
$tray.ContextMenuStrip = $menu
# Set the label before the icon appears: Windows records it as the icon's name in taskbar settings.
Update-VersionLabel
$tray.Visible = $true

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $CheckEveryMs
$timer.add_Tick({ Test-ForUpdate })
$timer.Start()
Test-ForUpdate

[System.Windows.Forms.Application]::Run()

$timer.Dispose()
$tray.Dispose()
$mutex.ReleaseMutex()
