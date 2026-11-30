#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Downloads the latest OctoMCP release and runs its installer.

.EXAMPLE
    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/petmar20/OctoMCP/main/get.ps1))) -AuthorizedKey 'ssh-ed25519 AAAA...'
#>
[CmdletBinding()]
param(
    [string] $AuthorizedKey,
    [string] $User = $env:USERNAME,
    [string] $InstallDir = 'C:\OctoMCP',
    [string] $Version = 'latest'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$repo = 'petmar20/OctoMCP'
if ($Version -eq 'latest') {
    $releaseUrl = "https://api.github.com/repos/$repo/releases/latest"
}
else {
    $releaseUrl = "https://api.github.com/repos/$repo/releases/tags/$Version"
}

$release = Invoke-RestMethod -Uri $releaseUrl -Headers @{ 'User-Agent' = 'OctoMCP-installer' }
$asset = $release.assets | Where-Object { $_.name -like 'OctoMCP-*.zip' } | Select-Object -First 1
$checksum = $release.assets | Where-Object { $_.name -like 'OctoMCP-*.zip.sha256' } | Select-Object -First 1
if (-not $asset -or -not $checksum) {
    throw "Release $($release.tag_name) is missing its zip or checksum."
}

$workDir = Join-Path $env:TEMP "OctoMCP-$($release.tag_name)"
$zipPath = "$workDir.zip"
Write-Host "Downloading OctoMCP $($release.tag_name)..."
Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath -UseBasicParsing

$expected = ((Invoke-RestMethod -Uri $checksum.browser_download_url) -split '\s+')[0]
if ((Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash -ne $expected) {
    throw 'The download is damaged. Run this again.'
}

if (Test-Path -LiteralPath $workDir) {
    Remove-Item -LiteralPath $workDir -Recurse -Force
}
Expand-Archive -LiteralPath $zipPath -DestinationPath $workDir
Get-ChildItem -LiteralPath $workDir -Recurse -File | Unblock-File

& (Join-Path $workDir 'install.ps1') -AuthorizedKey $AuthorizedKey -User $User -InstallDir $InstallDir
