[CmdletBinding()]
param(
    [string]$InstallRoot = $PSScriptRoot,
    [string]$ReleaseTag = "v1.0.0",
    [string]$OverlayPath,
    [switch]$SkipSqliteSnapshot
)

$ErrorActionPreference = "Stop"
$steamCmdUrl = "https://steamcdn-a.akamaihd.net/client/installer/steamcmd.zip"
$steamCmdDir = Join-Path $InstallRoot "steamcmd"
$serverDir = Join-Path $InstallRoot "server"
$cacheDir = Join-Path $InstallRoot ".cache"
$steamCmdZip = Join-Path $cacheDir "steamcmd.zip"

. (Join-Path $PSScriptRoot "mods\expand_mod_overlay.ps1")
Assert-CSGOServerStopped -ServerDir $serverDir

New-Item -ItemType Directory -Path $steamCmdDir, $serverDir, $cacheDir -Force | Out-Null

if (-not (Test-Path -LiteralPath (Join-Path $steamCmdDir "steamcmd.exe"))) {
    Write-Host "Downloading SteamCMD..."
    Invoke-WebRequest -Uri $steamCmdUrl -OutFile $steamCmdZip
    Expand-Archive -LiteralPath $steamCmdZip -DestinationPath $steamCmdDir -Force
}

Write-Host "Installing/verifying CS:GO Legacy Dedicated Server App 740..."
& (Join-Path $steamCmdDir "steamcmd.exe") `
    "+force_install_dir" $serverDir `
    "+login" "anonymous" `
    "+app_update" "740" "validate" `
    "+quit"
if ($LASTEXITCODE -ne 0) {
    throw "SteamCMD failed with exit code $LASTEXITCODE"
}

& (Join-Path $PSScriptRoot "apply_mods.ps1") -ServerDir $serverDir -ReleaseTag $ReleaseTag -OverlayPath $OverlayPath -SkipSqliteSnapshot:$SkipSqliteSnapshot
Write-Host "Installation complete."
