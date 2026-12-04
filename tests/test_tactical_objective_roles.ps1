param([string]$CoreSource)
$ErrorActionPreference = 'Stop'
$mods = Join-Path (Split-Path -Parent $PSScriptRoot) 'mods'
$ct = Get-Content -LiteralPath (Join-Path $mods 'bot_ct_tactics.sp') -Raw
$t = Get-Content -LiteralPath (Join-Path $mods 'bot_t_tactics.sp') -Raw
$util = Get-Content -LiteralPath (Join-Path $mods 'include/bot_mirage_utility.inc') -Raw
foreach ($needle in 'RetakeHasHumanDefuser(bomb)', 'm_hBombDefuser', 'm_bIsDefusing', 'g_defuserRetiredUserId', 'm_bHasDefuser', 'm_flC4Blow') {
    if (!$ct.Contains($needle)) { throw "Missing defuser handoff safeguard: $needle" }
}
$humanDefuser = [regex]::Match($ct, '(?s)bool RetakeHasHumanDefuser\(int bomb\).*?(?=\r?\nvoid ReviewDefuser)').Value
if (!$humanDefuser.Contains('GetEntPropEnt(bomb, Prop_Send, "m_hBombDefuser")') -or
    !$humanDefuser.Contains('!IsFakeClient') -or !$humanDefuser.Contains('"m_bIsDefusing"') -or
    [regex]::Matches($ct,'RetakeHasHumanDefuser\(bomb\)').Count -ne 2 -or $ct.Contains('RetakeHasHumanCT()')) {
    throw 'Human presence alone must not suppress CT BOT defuse assignment or review.'
}
foreach ($needle in 'ResumeQuietPostPlantGuards();', 'g_hasLook[client] = g_resumePostPlantLook[client];',
    'BotStuff_HasVisibleEnemy(client)', 'now - g_lastCombatAt[client] < 2.5', 'g_resumePostPlant[client] = false;') {
    if (!$t.Contains($needle)) { throw "Missing post-plant guard return safeguard: $needle" }
}
foreach ($needle in 'AddDust2PostPlantEntrance', 'HasStalledPlantApproach', 'SeparatePostPlantCover',
    'ObjectiveWatch_Available', 'remaining[client] == room', 'GetPlayerWeaponSlot(client, CS_SLOT_C4) > MaxClients') {
    if (!$t.Contains($needle)) { throw "Missing post-plant/route safeguard: $needle" }
}
if (!$util.Contains('g_utilityAssignedLane[client] == lane') -or !$util.Contains('g_utilityDeadline[client] = now + 4.0;') -or
    !$util.Contains('BotMimic_StopPlayerMimic(client)')) { throw 'Mirage lineup must be bound to its lane and release on timeout.' }
if (!$util.Contains('MirageUtility_UnusedWindowLineup') -or !$util.Contains('MirageUtility_Lane(client) == 3')) {
    throw 'A never-used Mirage window smoke must not be delayed by the reuse timer.'
}
if (!$util.Contains('MirageUtility_GrantWindowPlaybackBudget(client, nade.szReplay, now);') -or
    !$util.Contains('BotMimic_GetFileHeaders') -or !$util.Contains('seconds > 7.0') -or
    !$util.Contains('StrEqual(activeReplay, replay, false)')) {
    throw 'Only a matching, started Mirage window replay may get one bounded playback budget.'
}
if ($CoreSource -and !(Select-String -LiteralPath $CoreSource -SimpleMatch 'GetTask(iClient) != PLANT_BOMB || bManagedPlantApproach' -Quiet)) {
    throw 'The compiled-source migration must monitor a carrier traveling outside of the plant zone.'
}
if ($CoreSource -and !(Select-String -LiteralPath $CoreSource -SimpleMatch 'MirageUtility_UnusedWindowLineup(iClient, sNade.szReplay, sNade.fTimestamp)' -Quiet)) {
    throw 'The installed utility selector must call the unused-window cooldown exception.'
}
'Objective handoff, approach stalls, named coverage and Mirage utility wiring passed.'
