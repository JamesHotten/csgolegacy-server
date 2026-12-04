[CmdletBinding()]
param(
    [string]$InstallRoot = $PSScriptRoot,
    [string]$ReleaseTag = "v1.0.0",
    [string]$OverlayPath
)

$ErrorActionPreference = "Stop"
$steamCmd = Join-Path $InstallRoot "steamcmd\steamcmd.exe"
$serverDir = Join-Path $InstallRoot "server"

. (Join-Path $PSScriptRoot "mods\expand_mod_overlay.ps1")
Assert-CSGOServerStopped -ServerDir $serverDir

if (-not (Test-Path -LiteralPath $steamCmd)) {
    throw "SteamCMD is missing. Run install_server.ps1 first."
}

& $steamCmd `
    "+force_install_dir" $serverDir `
    "+login" "anonymous" `
    "+app_update" "740" "validate" `
    "+quit"
if ($LASTEXITCODE -ne 0) {
    throw "SteamCMD failed with exit code $LASTEXITCODE"
}

& (Join-Path $PSScriptRoot "apply_mods.ps1") -ServerDir $serverDir -ReleaseTag $ReleaseTag -OverlayPath $OverlayPath -SkipSqliteSnapshot
Write-Host "Server and MOD overlay updated."
