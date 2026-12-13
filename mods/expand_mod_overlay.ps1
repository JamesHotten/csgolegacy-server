function Protect-CSGOM4Purchase {
    param([Parameter(Mandatory)][string]$GameDir)
    $cfg = Join-Path $GameDir 'cfg/sourcemod/CT_Weapon_Replacement.cfg'
    $setting = 'sm_ct_weapon_replacement_m4a4 "0"'
    if (!(Test-Path -LiteralPath $cfg -PathType Leaf)) {
        if (!(Test-Path -LiteralPath (Join-Path $GameDir 'addons/sourcemod/plugins/CT_Weapon_Replacement.smx') -PathType Leaf)) { return }
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($cfg)) | Out-Null
        [IO.File]::WriteAllText($cfg, $setting + [Environment]::NewLine, [Text.Encoding]::ASCII)
        return
    }

    # Only edit the ASCII ConVar value. The single-byte mapping round-trips
    # the existing UTF-8 BOM and comments without changing their bytes.
    $encoding = [Text.Encoding]::GetEncoding(28591)
    $original = $encoding.GetString([IO.File]::ReadAllBytes($cfg))
    $pattern = '(?im)^(?<prefix>(?:\xEF\xBB\xBF)?[ \t]*sm_ct_weapon_replacement_m4a4[ \t]+"?)[01](?="?[ \t]*(?://[^\r\n]*)?\r?$)'
    if ($original -match $pattern) {
        $updated = [regex]::Replace($original, $pattern, '${prefix}0')
    } else {
        $newline = if ($original.Contains("`r`n")) { "`r`n" } else { "`n" }
        $updated = $original + $newline + $setting + $newline
    }
    if ($updated -cne $original) {
        [IO.File]::WriteAllBytes($cfg, $encoding.GetBytes($updated))
    }
}

function Install-CSGOServerConfigs {
    param(
        [Parameter(Mandatory)][string]$GameDir,
        [Parameter(Mandatory)][string]$ProjectDir
    )
    $cfgDir = Join-Path $GameDir 'cfg'
    [IO.Directory]::CreateDirectory($cfgDir) | Out-Null
    foreach ($source in @('config\server_local.cfg.example', 'config\mr12.cfg', 'config\mr15.cfg',
        'config\gamemode_competitive_server.cfg', 'config\server.cfg')) {
        $name = [IO.Path]::GetFileName($source) -replace '\.example$'
        $target = Join-Path $cfgDir $name
        if (!(Test-Path -LiteralPath $target -PathType Leaf)) {
            [IO.File]::Copy((Join-Path $ProjectDir $source), $target, $false)
        }
    }

    # On the first upgrade preserve the existing server.cfg, including any
    # site-specific settings, and only register the local override if missing.
    $serverCfg = Join-Path $cfgDir 'server.cfg'
    $reader = [IO.StreamReader]::new($serverCfg, $true)
    try {
        $config = $reader.ReadToEnd()
        $encoding = $reader.CurrentEncoding
    } finally { $reader.Dispose() }
    if ($config -notmatch '(?im)^\s*exec[ \t]+"?server_local(?:\.cfg)?"?[ \t]*(?://[^\r\n]*)?\r?$') {
        $newline = if ($config.Contains("`r`n")) { "`r`n" } elseif ($config.Contains("`n")) { "`n" } else { [Environment]::NewLine }
        $bytes = $encoding.GetBytes($newline + 'exec server_local' + $newline)
        $stream = [IO.File]::Open($serverCfg, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    }
    Protect-CSGOM4Purchase -GameDir $GameDir
}

function Assert-CSGOServerStopped {
    param([Parameter(Mandatory)][string]$ServerDir)
    $serverExe = Join-Path ([IO.Path]::GetFullPath($ServerDir)) 'srcds.exe'
    $running = Get-CimInstance Win32_Process -Filter "Name = 'srcds.exe'" -ErrorAction Stop |
        Where-Object { !$_.ExecutablePath -or [IO.Path]::GetFullPath($_.ExecutablePath) -eq $serverExe }
    if ($running) { throw 'Stop the target srcds.exe before updating game files or applying the MOD overlay.' }
}

function Expand-CSGOModOverlay {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][string]$GameDir,
        [switch]$SkipSqliteSnapshot
    )
    $ErrorActionPreference = 'Stop'
    $game = [IO.Path]::GetFullPath($GameDir)
    $prefix = $game.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    $sqliteRelative = 'addons/sourcemod/data/sqlite'
    $databaseConfigRelative = 'addons/sourcemod/configs/databases.cfg'
    $ctReplacementRelative = 'cfg/sourcemod/CT_Weapon_Replacement.cfg'
    # Owned by the configuration installer, never by the release snapshot.
    $projectConfigs = @('cfg/server.cfg', 'cfg/server_local.cfg', 'cfg/mr12.cfg', 'cfg/mr15.cfg', 'cfg/gamemode_competitive_server.cfg')
    $sqlite = Join-Path $game $sqliteRelative
    $exists = (Test-Path -LiteralPath $sqlite) -and ($null -ne (Get-ChildItem -LiteralPath $sqlite -Force | Select-Object -First 1))
    $preserveSqlite = $SkipSqliteSnapshot.IsPresent -or $exists
    if ($preserveSqlite) { Write-Host 'SQLite snapshot skipped; existing player databases were not selected for extraction.' }
    $keepDatabaseConfig = Test-Path -LiteralPath (Join-Path $game $databaseConfigRelative) -PathType Leaf
    $keepCtReplacement = Test-Path -LiteralPath (Join-Path $game $ctReplacementRelative) -PathType Leaf

    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        # Resolve every selected file first. Reject Windows path aliases and
        # links so an entry outside sqlite cannot write there indirectly.
        $plan = [Collections.Generic.List[object]]::new()
        $checkedDirs = @{}
        $invalidChars = [IO.Path]::GetInvalidFileNameChars()
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName.Replace('\', '/')
            if ($name.EndsWith('/')) { continue }
            foreach ($part in $name.Split('/')) {
                if (!$part -or $part -in '.', '..' -or $part -match '[ .]$' -or $part.IndexOfAny($invalidChars) -ge 0) {
                    throw "Invalid MOD archive path: $name"
                }
            }
            $dest = [IO.Path]::GetFullPath((Join-Path $game $name))
            if (!$dest.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw "MOD archive path escaped the game directory: $name" }
            if ($name -in $projectConfigs) { continue }
            $isSqlite = $name.StartsWith($sqliteRelative + '/', [StringComparison]::OrdinalIgnoreCase)
            if (($preserveSqlite -and ($isSqlite -or $name -eq $sqliteRelative)) -or ($keepDatabaseConfig -and $name -eq $databaseConfigRelative)) { continue }
            if ($keepCtReplacement -and $name -eq $ctReplacementRelative) { continue }
            $parent = [IO.Path]::GetDirectoryName($dest)
            for ($dir = $parent; $dir -and !$checkedDirs.ContainsKey($dir); $dir = [IO.Path]::GetDirectoryName($dir)) {
                $node = Get-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
                if ($node -and (!$node.PSIsContainer -or ($node.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
                    throw "Invalid MOD extraction directory: $dir"
                }
                $checkedDirs[$dir] = $true
            }
            $file = Get-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
            if ($file -and ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
                throw "Invalid MOD extraction destination: $dest"
            }
            $plan.Add(@{ Entry = $entry; Path = $dest; Parent = $parent; Overwrite = !$isSqlite -and $name -notin @($databaseConfigRelative, $ctReplacementRelative) })
        }
        foreach ($item in $plan) {
            [IO.Directory]::CreateDirectory($item.Parent) | Out-Null
            [IO.Compression.ZipFileExtensions]::ExtractToFile($item.Entry, $item.Path, $item.Overwrite)
        }
    } finally { $archive.Dispose() }
}
