<#
.SYNOPSIS
    Installs octomcp-connect on the agent's computer, for the current user.

.DESCRIPTION
    octomcp-connect is the MCP server the agent's client starts. It reaches OctoMCP on the test
    machine over SSH and keeps the session open when the test machine restarts.

.EXAMPLE
    irm https://github.com/petmar20/OctoMCP/releases/latest/download/install-connect.ps1 | iex
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$name = 'octomcp-connect-windows-x64.exe'
$base = 'https://github.com/petmar20/OctoMCP/releases/latest/download'
$folder = Join-Path $env:LOCALAPPDATA 'Programs\OctoMCP'
$target = Join-Path $folder 'octomcp-connect.exe'
$download = Join-Path $env:TEMP $name

Write-Host 'Downloading octomcp-connect...'
Invoke-WebRequest -Uri "$base/$name" -OutFile $download -UseBasicParsing
$expected = ((Invoke-RestMethod -Uri "$base/$name.sha256") -split '\s+')[0]
if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ne $expected) {
    throw 'The download is damaged. Run this again.'
}

New-Item -ItemType Directory -Force -Path $folder | Out-Null
Move-Item -LiteralPath $download -Destination $target -Force
Unblock-File -LiteralPath $target

$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$entries = @($userPath -split ';' | Where-Object { $_ })
if ($entries -notcontains $folder) {
    [Environment]::SetEnvironmentVariable('Path', (($entries + $folder) -join ';'), 'User')
    Write-Host "Added $folder to your PATH. Restart your MCP client (Claude Code, T3 Code) so it finds octomcp-connect."
}

Write-Host "Installed $target." -ForegroundColor Green
