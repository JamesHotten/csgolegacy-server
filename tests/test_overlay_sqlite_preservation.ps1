$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'mods/expand_mod_overlay.ps1')
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('csgo-overlay-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $scratch | Out-Null
$zip = Join-Path $scratch 'fixture.zip'
$archive = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($name in @('addons/sourcemod/data/sqlite/gloves.sq3', 'addons/sourcemod/data/sqlite/agents.sq3',
        'Addons/SourceMod/Data/SQLite/lan_identity.sq3', 'addons/sourcemod/data/sqlite/clientprefs-sqlite.sq3',
        'addons/sourcemod/data/sqlite/gloves.sq3-wal', 'addons/sourcemod/plugins/mod.smx',
        'addons/sourcemod/configs/databases.cfg', 'cfg/server.cfg', 'Cfg/Server_Local.cfg',
        'cfg/mr12.cfg', 'cfg/mr15.cfg', 'cfg/gamemode_competitive_server.cfg',
        'cfg/sourcemod/CT_Weapon_Replacement.cfg')) {
        $writer = [IO.StreamWriter]::new($archive.CreateEntry($name).Open())
        try {
            if ($name -like '*CT_Weapon_Replacement.cfg') { $writer.Write('sm_ct_weapon_replacement_m4a4 "1"') }
            else { $writer.Write('release') }
        } finally { $writer.Dispose() }
    }
} finally { $archive.Dispose() }

function Assert-Text($path, $expected) {
    if (!(Test-Path -LiteralPath $path) -or (Get-Content -LiteralPath $path -Raw) -ne $expected) {
        throw "Unexpected file contents: $path"
    }
}

$sqlite = 'addons/sourcemod/data/sqlite'
$fresh = Join-Path $scratch 'fresh'
Expand-CSGOModOverlay -ArchivePath $zip -GameDir $fresh
Assert-Text (Join-Path $fresh "$sqlite/gloves.sq3") 'release'
Assert-Text (Join-Path $fresh "$sqlite/lan_identity.sq3") 'release'
Install-CSGOServerConfigs -GameDir $fresh -ProjectDir $root
$replacementCfg = 'cfg/sourcemod/CT_Weapon_Replacement.cfg'
Assert-Text (Join-Path $fresh $replacementCfg) 'sm_ct_weapon_replacement_m4a4 "0"'
$freshConfig = Get-Content -LiteralPath (Join-Path $fresh 'cfg/server.cfg') -Raw
if ($freshConfig -notmatch '(?ms)^exec mr15\s.*\nexec server_local\s*\z') { throw 'The local hook must run after the default MR15 setup.' }
foreach ($name in 'server.cfg','mr12.cfg','mr15.cfg','gamemode_competitive_server.cfg','server_local.cfg') {
    $sourceName = if ($name -eq 'server_local.cfg') { "$name.example" } else { $name }
    $expected = (Get-FileHash -LiteralPath (Join-Path $root "config/$sourceName")).Hash
    if ((Get-FileHash -LiteralPath (Join-Path $fresh "cfg/$name")).Hash -ne $expected) { throw "Incorrect default: $name" }
}
if (Select-String -LiteralPath (Join-Path $fresh 'cfg/server_local.cfg') -Pattern '^\s*(?!\s|//)\S') {
    throw 'A fresh local config must not override any defaults.'
}

$existing = Join-Path $scratch 'existing'
$db = Join-Path $existing $sqlite
$cfg = Join-Path $existing 'addons/sourcemod/configs/databases.cfg'
New-Item -ItemType Directory -Path $db,(Split-Path -Parent $cfg) -Force | Out-Null
foreach ($name in @('gloves.sq3', 'gloves.sq3-wal', 'gloves.sq3-shm', 'agents.sq3', 'clientprefs-sqlite.sq3')) {
    [IO.File]::WriteAllText((Join-Path $db $name), "existing:$name")
}
[IO.File]::WriteAllText($cfg, 'keep current database connection')
$siteDir = Join-Path $existing 'cfg'
[IO.Directory]::CreateDirectory($siteDir) | Out-Null
$siteCfg = Join-Path $siteDir 'server.cfg'
$siteLocal = Join-Path $siteDir 'server_local.cfg'
$mr12 = Join-Path $siteDir 'mr12.cfg'
$oldCfg = "hostname `"site-custom`"`r`n// exec server_local"
[IO.File]::WriteAllText($siteCfg, $oldCfg, [Text.UTF8Encoding]::new($true))
[IO.File]::WriteAllText($siteLocal, "hostname `"local-custom`"`nexec mr12")
[IO.File]::WriteAllText($mr12, 'site-specific MR12 configuration')
$replacementPath = Join-Path $existing $replacementCfg
[IO.Directory]::CreateDirectory((Split-Path -Parent $replacementPath)) | Out-Null
$customReplacement = @(
    '// Existing site policy'
    'sm_ct_weapon_replacement_p2000 "0"'
    'sm_ct_weapon_replacement_notifications "1"'
    'sm_ct_weapon_replacement_m4a4 1 // Local comment'
) -join [Environment]::NewLine
[IO.File]::WriteAllText($replacementPath, $customReplacement)
$safeReplacement = $customReplacement.Replace('m4a4 1', 'm4a4 0')
$siteHashes = @(Get-FileHash -LiteralPath $siteLocal,$mr12 | Select-Object -ExpandProperty Hash)
Expand-CSGOModOverlay -ArchivePath $zip -GameDir $existing
Install-CSGOServerConfigs -GameDir $existing -ProjectDir $root
Assert-Text $siteCfg ($oldCfg + "`r`nexec server_local`r`n")
$updatedCfgHash = (Get-FileHash -LiteralPath $siteCfg).Hash
Assert-Text $replacementPath $safeReplacement
Expand-CSGOModOverlay -ArchivePath $zip -GameDir $existing
Install-CSGOServerConfigs -GameDir $existing -ProjectDir $root
Assert-Text $replacementPath $safeReplacement
if ((Get-FileHash -LiteralPath $siteCfg).Hash -ne $updatedCfgHash -or
    ($siteHashes -join ',') -ne ((Get-FileHash -LiteralPath $siteLocal,$mr12 | Select-Object -ExpandProperty Hash) -join ',')) {
    throw 'Reapplying the overlay changed site configuration.'
}
foreach ($name in @('gloves.sq3', 'gloves.sq3-wal', 'gloves.sq3-shm', 'agents.sq3', 'clientprefs-sqlite.sq3')) {
    Assert-Text (Join-Path $db $name) "existing:$name"
}
if (Test-Path (Join-Path $db 'lan_identity.sq3')) { throw 'Do not import missing rows or databases into a live profile directory.' }
Assert-Text $cfg 'keep current database connection'
Assert-Text (Join-Path $existing 'addons/sourcemod/plugins/mod.smx') 'release'

$blank = Join-Path $scratch 'blank'
Expand-CSGOModOverlay -ArchivePath $zip -GameDir $blank -SkipSqliteSnapshot
if (Test-Path (Join-Path $blank $sqlite)) { throw 'Skipped snapshot still created a database directory.' }
Assert-Text (Join-Path $blank 'addons/sourcemod/plugins/mod.smx') 'release'

$noAutoConfig = Join-Path $scratch 'no-auto-config'
$replacementPlugin = Join-Path $noAutoConfig 'addons/sourcemod/plugins/CT_Weapon_Replacement.smx'
[IO.Directory]::CreateDirectory((Split-Path -Parent $replacementPlugin)) | Out-Null
[IO.File]::WriteAllText($replacementPlugin, 'fake plugin')
Protect-CSGOM4Purchase -GameDir $noAutoConfig
$fallbackCfg = Join-Path $noAutoConfig $replacementCfg
Assert-Text $fallbackCfg ('sm_ct_weapon_replacement_m4a4 "0"' + [Environment]::NewLine)
$fallbackHash = (Get-FileHash -LiteralPath $fallbackCfg).Hash
Protect-CSGOM4Purchase -GameDir $noAutoConfig
if ((Get-FileHash -LiteralPath $fallbackCfg).Hash -ne $fallbackHash) { throw 'M4 protection is not idempotent.' }

Write-Host "Overlay SQLite and server config regression passed (scratch: $scratch)."
