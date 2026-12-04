#if defined _bot_mirage_utility_included
    #endinput
#endif
#define _bot_mirage_utility_included

ConVar g_cvMirageRouteUtility;
bool g_mirageUtilityMap;
int g_utilitySlot[MAXPLAYERS + 1]; // Selected lineup index plus one.
float g_utilityDeadline[MAXPLAYERS + 1];
bool g_utilityWindowBudgetGranted[MAXPLAYERS + 1];
int g_utilityAssignedLane[MAXPLAYERS + 1];
int g_ctSmokeUserId;

void MirageUtility_OnMapStart()
{
    if (g_cvMirageRouteUtility == null)
        g_cvMirageRouteUtility = CreateConVar("sm_bot_mirage_route_utility", "1", "Coordinate existing Mirage smoke and flash recordings with opening routes.");
    char map[32];
    GetCurrentMap(map, sizeof(map));
    g_mirageUtilityMap = StrEqual(map, "de_mirage", false);
}

void MirageUtility_Reset()
{
    g_ctSmokeUserId = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        g_utilitySlot[i] = 0;
        g_utilityDeadline[i] = 0.0;
        g_utilityWindowBudgetGranted[i] = false;
        g_utilityAssignedLane[i] = -1;
    }
}

bool MirageUtility_Enabled()
{
    return g_mirageUtilityMap && g_cvMirageRouteUtility != null && g_cvMirageRouteUtility.BoolValue;
}

int MirageUtility_Lane(int client)
{
    if (!MirageUtility_Enabled()) return -1;
    if (GetClientTeam(client) != CS_TEAM_T || GetFeatureStatus(FeatureType_Native, "BotTTactics_GetUtilityLane") != FeatureStatus_Available) return -1;
    return BotTTactics_GetUtilityLane(client);
}

bool MirageUtility_Name(const char[] path, const char[] name)
{
    char suffix[80];
    Format(suffix, sizeof(suffix), "/%s.rec", name);
    int extra = strlen(path) - strlen(suffix);
    return extra >= 0 && StrEqual(path[extra], suffix, false);
}

bool MirageUtility_UnusedWindowLineup(int client, const char[] replay, float lastUsed)
{
    return lastUsed == 0.0 && MirageUtility_Lane(client) == 3
        && (MirageUtility_Name(replay, "Window Smoke") || MirageUtility_Name(replay, "Window Smoke Mid"));
}

void MirageUtility_GrantWindowPlaybackBudget(int client, const char[] replay, float now)
{
    if (g_utilityWindowBudgetGranted[client] || now >= g_utilityDeadline[client]
        || (!MirageUtility_Name(replay, "Window Smoke") && !MirageUtility_Name(replay, "Window Smoke Mid"))
        || !BotMimic_IsPlayerMimicing(client)
        || GetFeatureStatus(FeatureType_Native, "BotMimic_GetFileHeaders") != FeatureStatus_Available
        || GetFeatureStatus(FeatureType_Native, "BotMimic_GetRecordPlayerMimics") != FeatureStatus_Available) return;
    char activeReplay[PLATFORM_MAX_PATH];
    BotMimic_GetRecordPlayerMimics(client, activeReplay, sizeof(activeReplay));
    if (!StrEqual(activeReplay, replay, false)) return;
    g_utilityWindowBudgetGranted[client] = true;
    BMFileHeader header;
    if (BotMimic_GetFileHeaders(replay, header, sizeof(BMFileHeader)) != BM_NoError || header.BMFH_tickCount <= 0) return;
    float seconds = float(header.BMFH_tickCount) * GetTickInterval() + 0.25;
    if (seconds > 7.0) seconds = 7.0;
    if (now + seconds > g_utilityDeadline[client]) g_utilityDeadline[client] = now + seconds;
}

bool MirageUtility_Eligible(int client, const char[] replay)
{
    if (MirageUtility_Enabled() && GetClientTeam(client) == CS_TEAM_T && g_utilitySlot[client] < 0 && MirageUtility_Lane(client) >= 0) return false;
    switch (MirageUtility_Lane(client))
    {
        case 0: return false;
        case 1: return MirageUtility_Name(replay, "Stairs Smoke") || MirageUtility_Name(replay, "Jungle Smoke")
            || MirageUtility_Name(replay, "CT Smoke") || MirageUtility_Name(replay, "Lamp Flash") || MirageUtility_Name(replay, "Palace Flash");
        case 2: return MirageUtility_Name(replay, "B Entry Flash") || MirageUtility_Name(replay, "1st Arch Smoke") || MirageUtility_Name(replay, "2nd Arch Smoke");
        case 3: return MirageUtility_Name(replay, "Window Smoke") || MirageUtility_Name(replay, "Window Smoke Mid")
            || MirageUtility_Name(replay, "Con Flash") || MirageUtility_Name(replay, "Short Smoke Mid");
    }
    return true;
}

bool MirageUtility_Tick(int client, bool enemy, float now, bool hadOrder)
{
    if (!MirageUtility_Enabled()) return false;
    int lane = MirageUtility_Lane(client);
    bool ct = GetClientTeam(client) == CS_TEAM_CT;
    bool roundTask = ct ? !g_bBombPlanted && !g_bTPlanting && hadOrder : lane >= 0;
    int selected = g_iDoingSmokeNum[client];
    if (roundTask && !enemy && lane != 0 && selected < 0 && ct && g_ctSmokeUserId == 0
        && now >= g_fNadeLineupCooldown[client])
    {
        g_fNadeLineupCooldown[client] = now + 1.0;
        float origin[3];
        GetClientAbsOrigin(client, origin);
        for (int i = 0; i < g_aNades.Length; i++)
        {
            NadeLineup candidate;
            g_aNades.GetArray(i, candidate);
            if (candidate.iTeam != CS_TEAM_CT || candidate.iDefIndex != 45
                || (!MirageUtility_Name(candidate.szReplay, "B Apps Smoke") && !MirageUtility_Name(candidate.szReplay, "Ramp Smoke"))
                || GetVectorDistance(origin, candidate.fPos) > 150.0 || !FileExists(candidate.szReplay)
                || !IsValidEntity(eItems_FindWeaponByDefIndex(client, 45))) continue;
            g_ctSmokeUserId = GetClientUserId(client);
            selected = g_iDoingSmokeNum[client] = i;
            break;
        }
    }
    if (selected >= 0 && selected < g_aNades.Length && roundTask && !enemy && lane != 0)
    {
        NadeLineup nade;
        g_aNades.GetArray(selected, nade);
        if (lane == 3 && g_utilitySlot[client] == selected + 1 && g_utilityAssignedLane[client] == lane)
            MirageUtility_GrantWindowPlaybackBudget(client, nade.szReplay, now);
        if (g_utilitySlot[client] == selected + 1 && g_utilityAssignedLane[client] == lane
            && now < g_utilityDeadline[client]
            && IsValidEntity(eItems_FindWeaponByDefIndex(client, nade.iDefIndex))) return true;
        if (g_utilitySlot[client] == 0 && (ct || MirageUtility_Eligible(client, nade.szReplay)) && FileExists(nade.szReplay))
        {
            g_utilitySlot[client] = selected + 1;
            g_utilityAssignedLane[client] = lane;
            g_utilityDeadline[client] = now + 4.0;
            if (FindConVar("sm_bot_t_tactics_debug") != null && FindConVar("sm_bot_t_tactics_debug").BoolValue)
                PrintToServer("MIRAGE_UTILITY assigned bot=%d lane=%d replay=%s", client, lane, nade.szReplay);
            return true;
        }
    }
    if (g_utilitySlot[client] > 0 || (roundTask && selected >= 0))
    {
        if (g_utilitySlot[client] > 0 && now >= g_utilityDeadline[client]
            && FindConVar("sm_bot_t_tactics_debug") != null && FindConVar("sm_bot_t_tactics_debug").BoolValue)
        {
            PrintToServer("MIRAGE_UTILITY timeout bot=%d lane=%d", client, g_utilityAssignedLane[client]);
            int lineup = g_utilitySlot[client] - 1;
            if (lineup < g_aNades.Length)
            {
                NadeLineup nade;
                float origin[3];
                g_aNades.GetArray(lineup, nade);
                GetClientAbsOrigin(client, origin);
                PrintToServer("MIRAGE_UTILITY timeout_state bot=%d distance=%.0f replay_active=%d has_nade=%d",
                    client, GetVectorDistance(origin, nade.fPos), BotMimic_IsPlayerMimicing(client),
                    IsValidEntity(eItems_FindWeaponByDefIndex(client, nade.iDefIndex)));
            }
        }
        if (BotMimic_IsPlayerMimicing(client)) BotMimic_StopPlayerMimic(client);
        g_iDoingSmokeNum[client] = -1;
        g_utilitySlot[client] = -1; // At most one assignment per opening/player.
    }
    return false;
}
