#include <sourcemod>
#include <sdktools>
#include <cstrike>
#include <bot_equipment_policy>

#pragma semicolon 1
#pragma newdecls required

#define PLUGIN_VERSION "0.1.9"
#define MAX_CANDIDATES 256
#define TEAM_ANY -2

native bool NavMesh_Exists();
native int NavMesh_GetNearestArea(const float pos[3], bool anyZ=false, float maxDist=10000.0, bool checkLOS=false, bool checkGround=true, int team=TEAM_ANY);
native void NavMesh_CollectSurroundingAreas(ArrayStack stack, int startArea, float travelDistLimit=1500.0, float maxStepUpLimit=18.0, float maxDropDownLimit=100.0);
native bool NavMeshArea_GetCenter(int areaIndex, float buffer[3]);
native void NavMeshArea_GetClosestPointOnArea(int areaIndex, const float pos[3], float buffer[3]);
native void NavMeshArea_GetHidingSpots(ArrayStack stack, int areaIndex);
native void NavHidingSpot_GetPosition(int hidingSpotIndex, float buffer[3]);
native void NavMeshArea_GetPlaceCanonical(int areaIndex, char[] buffer, int maxlen);
native int NavMeshArea_GetCostSoFar(int areaIndex);
native int NavMesh_WorldToGridX(float x);
native int NavMesh_WorldToGridY(float y);
native void NavMesh_GetAreasOnGrid(ArrayStack areas, int x, int y);
typedef TMapPathCost = function int(int area, int from, int ladder, any data);
native bool NavMesh_BuildPath(int startArea, int goalArea, const float goalPos[3], TMapPathCost cost,
    any data, int &closest, float maxLength, float maxStep);
native void BotExperience_RecordOpeningPlan(int team, int buy, int plan, int site, int botCount);
native void BotExperience_RecordSignal(int team, const char[] kind, const char[] detail, int site, int actor);
native bool BotStuff_HasVisibleEnemy(int client);

#include <bot_tactical_angles>
#include "include/bot_tactical_map_profiles.inc"

enum TPhase
{
    TPhase_Idle = 0,
    TPhase_AttackStage,
    TPhase_AttackCommit,
    TPhase_UrgentPlant,
    TPhase_PlantCover,
    TPhase_RecoverBomb,
    TPhase_PostPlant
};

enum TBuyState
{
    TBuy_Eco = 0,
    TBuy_Force,
    TBuy_Full
};

enum TAttackPlan
{
    TPlan_Default = 0,
    TPlan_Rush,
    TPlan_Split
};

enum RouteType
{
    Route_Default = 0,
    Route_Fastest,
    Route_Safest,
    Route_Retreat
};

public Plugin myinfo =
{
    name = "BetterBots T Tactical Director",
    author = "JamesHotten server project",
    description = "Reversible T attack, bomb escort/recovery and post-plant coordination",
    version = PLUGIN_VERSION,
    url = "https://github.com/JamesHotten/csgolegacy-server"
};

ConVar g_cvEnabled;
ConVar g_cvDebug;
ConVar g_cvInitialHold;
ConVar g_cvSyncEnabled;
ConVar g_cvSyncStageMin;
ConVar g_cvSyncStageTimeout;
ConVar g_cvSyncMinReady;
ConVar g_cvPostPlantHold;
ConVar g_cvEscortCount;
ConVar g_cvFullRushChance;
ConVar g_cvFullSplitChance;
ConVar g_cvForceRushChance;
ConVar g_cvForceSplitChance;
ConVar g_cvEcoRushChance;
ConVar g_cvEcoSplitChance;
ConVar g_cvPlantUrgency;
ConVar g_cvMidRotate;
ConVar g_cvRoundTimeDefuse;
ConVar g_cvMapRoutes, g_cvCarrierSync;
ConVar g_cvSafePlant;
ConVar g_cvRouteTiming;
ConVar g_cvRouteRetry;
ConVar g_cvPostPlantSectors;
ConVar g_cvClearWatch;
ConVar g_cvObjectiveWatch;
ConVar g_cvSingleExposure;
ConVar g_cvRouteRecovery;
ConVar g_cvFakeChance;
bool g_fakeOpening;
bool g_fakeBot[MAXPLAYERS + 1];
bool g_routeRetryMap;
bool g_routeRetryStageSpent;
bool g_routeRetryUsed[MAXPLAYERS + 1];
float g_routeDriveAt[MAXPLAYERS + 1];
float g_routePausedAt[MAXPLAYERS + 1];
int g_utilityOrderLane[MAXPLAYERS + 1];
int g_plantOrderClient;
bool g_measuredStageMap;
int g_mapProfile = -1;
bool g_profileStage;

TPhase g_phase = TPhase_Idle;
TBuyState g_buyState = TBuy_Full;
TAttackPlan g_plan = TPlan_Default;
float g_phaseStarted;
float g_siteA[3];
float g_siteB[3];
float g_tSpawn[3];
float g_ctSpawn[3];
float g_bombPosition[3];
bool g_geometryReady;
bool g_attackA;
bool g_attackContact;
bool g_bombPlanted;
float g_roundLiveStart;
float g_lastCombatAt[MAXPLAYERS + 1];
float g_nextAttackReviewAt;
bool g_midRotationActive;
bool g_midRotationUsed;
int g_siteEnemyUserId[2];
float g_siteEnemySeenAt[2];

bool g_hasOrder[MAXPLAYERS + 1];
bool g_hasLook[MAXPLAYERS + 1];
bool g_combatReleased[MAXPLAYERS + 1];
bool g_resumePostPlant[MAXPLAYERS + 1];
bool g_resumePostPlantLook[MAXPLAYERS + 1];
float g_orderGoal[MAXPLAYERS + 1][3];
float g_orderLook[MAXPLAYERS + 1][3];
int g_orderRoute[MAXPLAYERS + 1];

#include <bot_tactical_recovery>
#include <bot_objective_watch>
float g_orderLastDistance[MAXPLAYERS + 1];
float g_orderLastPosition[MAXPLAYERS + 1][3];
float g_orderLastProgressAt[MAXPLAYERS + 1];
bool g_orderArrived[MAXPLAYERS + 1];
bool g_orderStallReported[MAXPLAYERS + 1];
float g_plantBestDistance, g_plantBestAt;
int g_plantProgressUserId;

float g_candidates[MAX_CANDIDATES][3];
int g_candidateCount;
float g_targets[MAXPLAYERS + 1][3];
int g_targetCount;

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errorMax)
{
    RegPluginLibrary("bot_t_tactics");
    CreateNative("BotTTactics_GetOrder", Native_GetOrder);
    CreateNative("BotTTactics_IsPlantApproach", Native_IsPlantApproach);
    CreateNative("BotTTactics_GetAttackSite", Native_GetAttackSite);
    CreateNative("BotTTactics_GetUtilityLane", Native_GetUtilityLane);
    CreateNative("BotTTactics_ReportRouteDrive", Native_ReportRouteDrive);
    CreateNative("BotTTactics_GetAim", Native_GetAim);
    CreateNative("BotTTactics_ShouldHoldStage", Native_ShouldHoldStage);
    CreateNative("BotTTactics_IsUrgentPlant", Native_IsUrgentPlant);
    CreateNative("BotTTactics_ReportContact", Native_ReportContact);
    MarkNativeAsOptional("NavMesh_Exists");
    MarkNativeAsOptional("NavMesh_GetNearestArea");
    MarkNativeAsOptional("NavMesh_CollectSurroundingAreas");
    MarkNativeAsOptional("NavMeshArea_GetCenter");
    MarkNativeAsOptional("NavMeshArea_GetHidingSpots");
    MarkNativeAsOptional("NavHidingSpot_GetPosition");
    MarkNativeAsOptional("NavMeshArea_GetPlaceCanonical");
    MarkNativeAsOptional("NavMeshArea_GetClosestPointOnArea");
    MarkNativeAsOptional("NavMeshArea_GetCostSoFar");
    MarkNativeAsOptional("NavMesh_WorldToGridX");
    MarkNativeAsOptional("NavMesh_WorldToGridY");
    MarkNativeAsOptional("NavMesh_GetAreasOnGrid");
    MarkNativeAsOptional("NavMesh_BuildPath");
    MarkNativeAsOptional("BotExperience_RecordOpeningPlan");
    MarkNativeAsOptional("BotExperience_RecordSignal");
    MarkNativeAsOptional("BotStuff_HasVisibleEnemy");
    return APLRes_Success;
}

public void OnPluginStart()
{
    g_cvEnabled = CreateConVar("sm_bot_t_tactics_enable", "1", "Enable the reversible T tactical director.", _, true, 0.0, true, 1.0);
    g_cvDebug = CreateConVar("sm_bot_t_tactics_debug", "0", "Log T tactical plans and assignments.", _, true, 0.0, true, 1.0);
    g_cvInitialHold = CreateConVar("sm_bot_t_tactics_initial_hold", "28.0", "Seconds before reviewing the committed T attack without dropping its orders.", _, true, 8.0, true, 60.0);
    g_cvSyncEnabled = CreateConVar("sm_bot_t_tactics_sync_enable", "1", "Stage before committing the T attack.", _, true, 0.0, true, 1.0);
    g_cvSyncStageMin = CreateConVar("sm_bot_t_tactics_sync_stage_min", "3.0", "Minimum staging time before a synchronized attack.", _, true, 0.0, true, 10.0);
    g_cvSyncStageTimeout = CreateConVar("sm_bot_t_tactics_sync_stage_timeout", "10.0", "Hard timeout before committing even when teammates are delayed.", _, true, 2.0, true, 20.0);
    g_cvSyncMinReady = CreateConVar("sm_bot_t_tactics_sync_min_ready", "60", "Percent of active ordered T bots required at staging goals.", _, true, 20.0, true, 100.0);
    g_cvPostPlantHold = CreateConVar("sm_bot_t_tactics_postplant_hold", "35.0", "Maximum seconds to maintain post-plant positions.", _, true, 5.0, true, 45.0);
    g_cvEscortCount = CreateConVar("sm_bot_t_tactics_bomb_escort_count", "2", "Maximum number of T escorts used during dropped-bomb recovery.", _, true, 0.0, true, 4.0);
    g_cvFullRushChance = CreateConVar("sm_bot_t_full_rush_chance", "10", "Full-buy chance for a site rush.", _, true, 0.0, true, 100.0);
    g_cvFullSplitChance = CreateConVar("sm_bot_t_full_split_chance", "45", "Full-buy chance for a split attack.", _, true, 0.0, true, 100.0);
    g_cvForceRushChance = CreateConVar("sm_bot_t_force_rush_chance", "40", "Force-buy chance for a site rush.", _, true, 0.0, true, 100.0);
    g_cvForceSplitChance = CreateConVar("sm_bot_t_force_split_chance", "30", "Force-buy chance for a split attack.", _, true, 0.0, true, 100.0);
    g_cvEcoRushChance = CreateConVar("sm_bot_t_eco_rush_chance", "65", "Eco chance for a site rush.", _, true, 0.0, true, 100.0);
    g_cvEcoSplitChance = CreateConVar("sm_bot_t_eco_split_chance", "10", "Eco chance for a split attack.", _, true, 0.0, true, 100.0);
    g_cvPlantUrgency = CreateConVar("sm_bot_t_plant_urgency_seconds", "40.0", "Remaining seconds at which the bomb carrier and escort take the direct plant route.", _, true, 15.0, true, 80.0);
    g_cvMidRotate = CreateConVar("sm_bot_t_mid_rotate_enable", "1", "Allow one evidence-based mid-round T site rotation per round.", _, true, 0.0, true, 1.0);
    g_cvMapRoutes = CreateConVar("sm_bot_t_map_routes", "1", "Use named map entrances for opening attack staging.", _, true, 0.0, true, 1.0);
    g_cvCarrierSync = CreateConVar("sm_bot_t_sync_carrier_ready", "1", "Require the bot carrying C4 to be ready before an early attack commit.", _, true, 0.0, true, 1.0);
    g_cvSafePlant = CreateConVar("sm_bot_t_safe_plant", "1", "Use walkable goals inside actual bomb triggers, and yield to native planting inside the zone.", _, true, 0.0, true, 1.0);
    g_cvRouteTiming = CreateConVar("sm_bot_t_route_timing", "1", "Use bounded route-aware staging on Mirage and Nuke.", _, true, 0.0, true, 1.0);
    g_cvRouteRetry = CreateConVar("sm_bot_t_route_retry", "1", "Retry a confirmed stalled opening route once on Mirage, Inferno and Nuke.", _, true, 0.0, true, 1.0);
    g_cvPostPlantSectors = CreateConVar("sm_bot_t_postplant_sectors", "1", "Keep a close bomb watcher and distribute the other post-plant angles.", _, true, 0.0, true, 1.0);
    g_cvClearWatch = CreateConVar("sm_bot_t_clear_watch", "1", "Reject nearby obstructions from the T BOT's actual eye before applying a tactical look.", _, true, 0.0, true, 1.0);
    g_cvObjectiveWatch = CreateConVar("sm_bot_t_objective_watch", "1", "Use visible retake entrances for plant cover and post-plant holds.", _, true, 0.0, true, 1.0);
    g_cvSingleExposure = CreateConVar("sm_bot_t_single_exposure", "1", "Prefer sheltered plant-cover and post-plant holds without losing their entrance.", _, true, 0.0, true, 1.0);
    g_cvRouteRecovery = CreateConVar("sm_bot_t_route_recovery", "1", "Try one local same-lane recovery when an actively driven T order stalls.", _, true, 0.0, true, 1.0);
    g_cvFakeChance = CreateConVar("sm_bot_t_fake_opening_chance", "0", "Mirage: chance to add one decoy runner to a default attack; 0 disables.", _, true, 0.0, true, 100.0);
    g_cvRoundTimeDefuse = FindConVar("mp_roundtime_defuse");

    g_cvEnabled.AddChangeHook(OnEnabledChanged);
    AutoExecConfig(true, "bot_t_tactics");
    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("round_freeze_end", Event_FreezeEnd, EventHookMode_PostNoCopy);
    HookEvent("round_end", Event_Reset, EventHookMode_PostNoCopy);
    HookEvent("bomb_dropped", Event_BombDropped, EventHookMode_PostNoCopy);
    HookEvent("bomb_pickup", Event_BombPickup, EventHookMode_PostNoCopy);
    HookEvent("bomb_beginplant", Event_BombBeginPlant, EventHookMode_Post);
    HookEvent("bomb_abortplant", Event_BombAbortPlant, EventHookMode_Post);
    HookEvent("bomb_planted", Event_BombPlanted, EventHookMode_PostNoCopy);
    HookEvent("bomb_defused", Event_Reset, EventHookMode_PostNoCopy);
    HookEvent("bomb_exploded", Event_Reset, EventHookMode_PostNoCopy);
    HookEvent("weapon_fire", Event_Contact, EventHookMode_Post);
    HookEvent("player_hurt", Event_PlayerHurt, EventHookMode_Post);
    HookEvent("player_death", Event_PlayerDeath, EventHookMode_Post);
    RegAdminCmd("sm_t_tactics_status", Command_Status, ADMFLAG_GENERIC, "Show the current T tactical plan and active orders.");
    RegAdminCmd("sm_t_tactics_replan", Command_Replan, ADMFLAG_GENERIC, "Build a new T attack for the current round.");
    CreateTimer(0.5, Timer_Update, _, TIMER_REPEAT);
}

public void OnMapStart()
{
    char map[64];
    GetCurrentMap(map, sizeof(map));
    g_mapProfile = TacticalMap_Find(map);
    g_measuredStageMap = StrEqual(map, "de_mirage") || StrEqual(map, "de_nuke");
    g_routeRetryMap = g_measuredStageMap || StrEqual(map, "de_inferno");
    ResetDirector();
    ClearCombatReleases();
    g_geometryReady = false;
    g_roundLiveStart = 0.0;
    g_bombPlanted = false;
}

public void OnClientPutInServer(int client)
{
    g_combatReleased[client] = false;
    g_resumePostPlant[client] = g_resumePostPlantLook[client] = false;
    g_orderArrived[client] = false;
    g_orderStallReported[client] = false;
    g_routeRetryUsed[client] = false;
    g_routeDriveAt[client] = g_routePausedAt[client] = 0.0;
    g_recoveryDriveAt[client] = 0.0;
    g_recoveryTried[client] = false;
    g_objectiveNamed[client] = false;
}

public any Native_ReportRouteDrive(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (!IsTBot(client) || !g_hasOrder[client]) return 0;
    if (numParams >= 3 && GetNativeCell(3) != 0)
    {
        if (g_cvRouteRecovery.BoolValue) TacticalRecovery_Report(client, GetNativeCell(2) != 0);
        return 0;
    }
    if (!g_cvRouteRetry.BoolValue || !g_routeRetryMap
        || (g_phase != TPhase_AttackStage && !IsManagedPlantApproach(client))) return 0;
    if (GetNativeCell(2)) g_routeDriveAt[client] = GetGameTime();
    else g_routePausedAt[client] = GetGameTime();
    return 0;
}

public void OnEnabledChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (!convar.BoolValue)
        ResetDirector();
}

public any Native_GetOrder(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (!g_cvEnabled.BoolValue || client < 1 || client > MaxClients || !g_hasOrder[client]
        || g_combatReleased[client] || !IsTBot(client))
        return false;
    if (g_cvSafePlant.BoolValue && (g_phase == TPhase_AttackCommit || g_phase == TPhase_UrgentPlant)
        && GetPlayerWeaponSlot(client, CS_SLOT_C4) > MaxClients)
    {
        if (client == -g_plantOrderClient
            || (client == g_plantOrderClient && GetEntProp(client, Prop_Send, "m_bInBombZone")))
            return false; // Let CCSBot plant; never write the zone flag.
    }
    SetNativeArray(2, g_orderGoal[client], 3);
    SetNativeCellRef(3, g_orderRoute[client]);
    return true;
}

public any Native_ShouldHoldStage(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    return g_cvEnabled.BoolValue && g_phase == TPhase_AttackStage
        && client >= 1 && client <= MaxClients && g_hasOrder[client]
        && !g_combatReleased[client] && IsTBot(client);
}

public any Native_IsPlantApproach(Handle plugin, int numParams)
{
    return IsManagedPlantApproach(GetNativeCell(1));
}

bool IsManagedPlantApproach(int client)
{
    return g_cvEnabled.BoolValue && g_cvSafePlant.BoolValue && client == g_plantOrderClient
        && (g_phase == TPhase_AttackCommit || g_phase == TPhase_UrgentPlant) && IsTBot(client)
        && GetPlayerWeaponSlot(client, CS_SLOT_C4) > MaxClients
        && !GetEntProp(client, Prop_Send, "m_bInBombZone");
}

public any Native_IsUrgentPlant(Handle plugin, int numParams)
{
    // The bridge uses this objective-priority flag to cancel stale opening
    // lineups. A mid-round rotation must not be pulled back to the old site.
    return g_cvEnabled.BoolValue && (g_phase == TPhase_UrgentPlant || g_midRotationActive);
}

public any Native_ReportContact(Handle plugin, int numParams)
{
    int spotter = GetNativeCell(1);
    int enemy = GetNativeCell(2);
    if (IsTBot(spotter) && enemy >= 1 && enemy <= MaxClients && IsClientInGame(enemy)
        && GetClientTeam(enemy) == CS_TEAM_CT)
        ExperienceSignal("first_sight", "visible_enemy", g_geometryReady ? NearestSiteForExperience(enemy) : -1, spotter);
    if (!g_cvEnabled.BoolValue || !g_cvMidRotate.BoolValue || g_phase != TPhase_AttackCommit
        || g_midRotationUsed || g_bombPlanted || !IsTBot(spotter)
        || enemy < 1 || enemy > MaxClients || !IsClientInGame(enemy)
        || !IsPlayerAlive(enemy) || GetClientTeam(enemy) != CS_TEAM_CT)
        return false;

    float position[3];
    GetClientAbsOrigin(enemy, position);
    float targetDistance = Distance2D(position, g_attackA ? g_siteA : g_siteB);
    float otherDistance = Distance2D(position, g_attackA ? g_siteB : g_siteA);
    if (targetDistance > 900.0 || otherDistance < targetDistance + 300.0)
        return false; // Mid-map sightings do not prove a site is defended.

    int userId = GetClientUserId(enemy);
    float now = GetGameTime();
    if (g_siteEnemyUserId[0] != userId)
    {
        g_siteEnemyUserId[1] = g_siteEnemyUserId[0];
        g_siteEnemySeenAt[1] = g_siteEnemySeenAt[0];
        g_siteEnemyUserId[0] = userId;
    }
    g_siteEnemySeenAt[0] = now;
    return true;
}

public any Native_GetAim(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (!g_cvEnabled.BoolValue || client < 1 || client > MaxClients || !g_hasOrder[client]
        || !g_hasLook[client] || g_combatReleased[client] || !IsTBot(client))
        return false;
    bool live = numParams >= 3 && GetNativeCell(3) != 0;
    if (live && g_cvObjectiveWatch.BoolValue && g_objectiveNamed[client]
        && (g_phase == TPhase_PlantCover || g_phase == TPhase_PostPlant))
    {
        float eye[3];
        GetClientEyePosition(client, eye);
        if (!TacticalAngles_ClearExactRay(eye, g_orderLook[client])) return false;
        SetNativeArray(2, g_orderLook[client], 3);
        return true;
    }
    if (live && g_cvClearWatch.BoolValue)
    {
        float look[3];
        if (!TacticalAngles_SelectLiveWatch(client, g_orderGoal[client], g_orderLook[client], view_as<int>(g_phase), look))
            return false;
        SetNativeArray(2, look, 3);
        return true;
    }
    SetNativeArray(2, g_orderLook[client], 3);
    return true;
}

public Action Command_Status(int client, int args)
{
    int active;
    int tBots;
    int armored;
    int primaryWithoutArmor;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_hasOrder[i])
            active++;
        if (!IsTBot(i))
            continue;
        tBots++;
        int armor = GetEntProp(i, Prop_Data, "m_ArmorValue");
        if (armor > 0)
            armored++;
        if (armor == 0 && GetPlayerWeaponSlot(i, CS_SLOT_PRIMARY) != -1)
            primaryWithoutArmor++;
    }
    char phase[20], buy[12], plan[16];
    GetPhaseName(g_phase, phase, sizeof(phase));
    GetBuyName(g_buyState, buy, sizeof(buy));
    GetPlanName(g_plan, plan, sizeof(plan));
    int syncReady, syncOrdered;
    GetOrderProgress(180.0, syncReady, syncOrdered);
    ReplyToCommand(client, "[T Tactics] enabled=%d geometry=%d phase=%s buy=%s plan=%s site=%s active_orders=%d",
        g_cvEnabled.BoolValue, g_geometryReady, phase, buy, plan, g_attackA ? "A" : "B", active);
    ReplyToCommand(client, "[T Tactics] sync=%d ready=%d/%d contact=%d",
        g_cvSyncEnabled.BoolValue, syncReady, syncOrdered, g_attackContact);
    ReplyToCommand(client, "[T Tactics] mid_rotate_enabled=%d used=%d active=%d sightings=%d/%d",
        g_cvMidRotate.BoolValue, g_midRotationUsed, g_midRotationActive,
        g_siteEnemyUserId[0] != 0, g_siteEnemyUserId[1] != 0);
    ReplyToCommand(client, "[T Tactics] t_bots=%d armored=%d primary_without_armor=%d",
        tBots, armored, primaryWithoutArmor);
    return Plugin_Handled;
}

// Diagnostic selector for other plugins/tests; route goals alone cannot
// identify the chosen site on maps with stacked or adjacent bombsites.
public any Native_GetAttackSite(Handle plugin, int numParams)
{
    return g_phase == TPhase_AttackStage || g_phase == TPhase_AttackCommit || g_phase == TPhase_UrgentPlant
        ? (g_attackA ? 0 : 1) : -1;
}

public any Native_GetUtilityLane(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (!g_cvEnabled.BoolValue || !g_measuredStageMap || !IsTBot(client) || !g_hasOrder[client]
        || g_combatReleased[client]) return -1;
    if (g_phase == TPhase_AttackCommit) return 0;
    if (g_phase != TPhase_AttackStage) return -1;
    if (GetPlayerWeaponSlot(client, CS_SLOT_C4) > MaxClients) return 0; // Keep C4 on the staging route.
    if (g_fakeBot[client]) return g_attackA ? 2 : 1;
    if (g_utilityOrderLane[client] > 0) return g_utilityOrderLane[client];
    g_utilityOrderLane[client] = g_attackA ? 1 : 2;
    if (NativeAvailable("NavMeshArea_GetPlaceCanonical") && NativeAvailable("NavMesh_GetNearestArea"))
    {
        int area = NavMesh_GetNearestArea(g_orderGoal[client], false, 160.0, false, true, TEAM_ANY);
        char place[32];
        if (area >= 0) NavMeshArea_GetPlaceCanonical(area, place, sizeof(place));
        if (StrEqual(place, "Catwalk", false) || StrEqual(place, "TopofMid", false)
            || StrEqual(place, "Middle", false) || StrEqual(place, "Connector", false))
            g_utilityOrderLane[client] = 3;
    }
    return g_utilityOrderLane[client];
}

public Action Command_Replan(int client, int args)
{
    if (!g_cvEnabled.BoolValue || !RefreshGeometry() || !NavMeshReady())
    {
        ReplyToCommand(client, "[T Tactics] Enable the plugin and use a bomb map with valid NAV data.");
        return Plugin_Handled;
    }
    PlanInitialAttack();
    ReplyToCommand(client, "[T Tactics] Attack replanned.");
    return Plugin_Handled;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    ResetDirector();
    ClearCombatReleases();
    g_attackContact = false;
    g_bombPlanted = false;
    g_roundLiveStart = 0.0;
    g_midRotationActive = false;
    g_midRotationUsed = false;
    g_siteEnemyUserId[0] = 0;
    g_siteEnemyUserId[1] = 0;
    for (int client = 1; client <= MaxClients; client++)
        g_lastCombatAt[client] = 0.0;
}

public void Event_FreezeEnd(Event event, const char[] name, bool dontBroadcast)
{
    g_roundLiveStart = GetGameTime();
    if (g_cvEnabled.BoolValue && RefreshGeometry() && NavMeshReady())
    {
        // Publish orders before the first live movement command. A delayed
        // plan lets native BetterBots start toward a different site and then
        // visibly reverse when the chosen attack is assigned.
        PlanInitialAttack();
    }
    else
        DebugLog("Initial attack skipped: geometry or navmesh unavailable.");
}

public void Event_Reset(Event event, const char[] name, bool dontBroadcast)
{
    ResetDirector();
    g_roundLiveStart = 0.0;
}

public void Event_BombDropped(Event event, const char[] name, bool dontBroadcast)
{
    g_midRotationActive = false;
    if (g_cvEnabled.BoolValue)
        CreateTimer(0.2, Timer_PlanRecovery, _, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_PlanRecovery(Handle timer)
{
    int c4 = FindLooseC4();
    if (c4 != -1)
    {
        GetEntPropVector(c4, Prop_Send, "m_vecOrigin", g_bombPosition);
        PlanBombRecovery();
    }
    return Plugin_Stop;
}

public void Event_BombPickup(Event event, const char[] name, bool dontBroadcast)
{
    if (g_phase == TPhase_RecoverBomb)
        ResetDirector();
}

public void Event_BombBeginPlant(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_cvEnabled.BoolValue || g_bombPlanted || !NavMeshReady())
        return;
    int planter = GetClientOfUserId(event.GetInt("userid"));
    if (planter < 1 || !IsClientInGame(planter) || GetClientTeam(planter) != CS_TEAM_T)
        return;
    g_midRotationActive = false;
    float position[3];
    GetClientAbsOrigin(planter, position);
    PlanPlantCover(planter, position);
}

public void Event_BombAbortPlant(Event event, const char[] name, bool dontBroadcast)
{
    if (g_phase == TPhase_PlantCover && !g_bombPlanted)
    {
        if (FindBombCarrier() != 0)
            PlanUrgentPlant();
        else
            ResetDirector();
    }
}

public void Event_BombPlanted(Event event, const char[] name, bool dontBroadcast)
{
    g_bombPlanted = true;
    if (g_cvEnabled.BoolValue)
    {
        // Site-entry combat releases apply only to the attack. Reclaim every
        // surviving T for the new post-plant plan and discard stale entry
        // destinations while the planted-C4 entity becomes available.
        ClearCombatReleases();
        ClearOrders();
        CreateTimer(0.15, Timer_PlanPostPlant, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

public Action Timer_PlanPostPlant(Handle timer)
{
    int bomb = FindEntityByClassname(-1, "planted_c4");
    if (bomb != -1)
    {
        GetEntPropVector(bomb, Prop_Send, "m_vecOrigin", g_bombPosition);
        PlanPostPlant();
    }
    return Plugin_Stop;
}

public void Event_Contact(Event event, const char[] name, bool dontBroadcast)
{
    if (IsUtilityWeaponFire(event))
        return; // An opening smoke/flash is not enemy contact.
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client >= 1 && client <= MaxClients)
        g_lastCombatAt[client] = GetGameTime();
    if (g_phase == TPhase_AttackStage && IsTBot(client) && !g_fakeBot[client])
        g_attackContact = true;
    ReleaseOrder(client, "weapon contact");
}

bool IsUtilityWeaponFire(Event event)
{
    char weapon[32];
    event.GetString("weapon", weapon, sizeof(weapon));
    ReplaceString(weapon, sizeof(weapon), "weapon_", "", false);
    return StrEqual(weapon, "smokegrenade", false)
        || StrEqual(weapon, "flashbang", false)
        || StrEqual(weapon, "hegrenade", false)
        || StrEqual(weapon, "molotov", false)
        || StrEqual(weapon, "incgrenade", false)
        || StrEqual(weapon, "decoy", false)
        || StrEqual(weapon, "tagrenade", false);
}

public void Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast)
{
    int victim = GetClientOfUserId(event.GetInt("userid"));
    int attacker = GetClientOfUserId(event.GetInt("attacker"));
    if (victim >= 1 && victim <= MaxClients) g_lastCombatAt[victim] = GetGameTime();
    if (attacker >= 1 && attacker <= MaxClients) g_lastCombatAt[attacker] = GetGameTime();
    if (g_phase == TPhase_AttackStage && ((IsTBot(victim) && !g_fakeBot[victim]) || (IsTBot(attacker) && !g_fakeBot[attacker])))
        g_attackContact = true;
    ReleaseOrder(victim, "hurt");
    ReleaseOrder(attacker, "combat");
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client >= 1 && client <= MaxClients)
    {
        if (g_phase == TPhase_AttackStage && IsClientInGame(client) && GetClientTeam(client) == CS_TEAM_T && !g_fakeBot[client])
            g_attackContact = true;
        g_hasOrder[client] = false;
    }
}

public Action Timer_Update(Handle timer)
{
    if (!g_cvEnabled.BoolValue)
        return Plugin_Continue;
    ObserveOrderProgress();
    if (g_fakeOpening && g_phase == TPhase_AttackStage && g_cvFakeChance.IntValue == 0)
    {
        g_fakeOpening = false;
        PlanAttackStage();
    }
    if (g_roundLiveStart > 0.0 && !g_bombPlanted && g_phase != TPhase_PlantCover
        && g_phase != TPhase_RecoverBomb && g_phase != TPhase_UrgentPlant && ShouldUrgentlyPlant())
        PlanUrgentPlant();
    if (g_phase == TPhase_UrgentPlant)
        RefreshUrgentOrders();
    if (g_phase == TPhase_AttackCommit)
        TryMidRoundRotation();
    if (g_phase == TPhase_Idle)
        return Plugin_Continue;
    float elapsed = GetGameTime() - g_phaseStarted;
    float stageTimeout = AttackStageTimeout();
    if (g_phase == TPhase_AttackStage
        && (g_attackContact
            || (elapsed >= g_cvSyncStageMin.FloatValue && (!g_fakeOpening || elapsed >= 7.0)
                && OrdersMeetReadyPercent(180.0, g_cvSyncMinReady.IntValue)
                && CarrierReadyForCommit())
            || elapsed >= stageTimeout))
    {
        char reason[12];
        strcopy(reason, sizeof(reason), g_attackContact ? "contact" : (elapsed >= stageTimeout ? "timeout" : "ready"));
        ExperienceSignal("stage_exit", reason, g_attackA ? 0 : 1, 0);
        DebugLog("T stage exit: %s after %.2f s (limit %.2f)", reason, elapsed, stageTimeout);
        PlanAttackCommit();
    }
    else if (g_phase == TPhase_AttackCommit && GetGameTime() >= g_nextAttackReviewAt)
        ReviewAttackCommit();
    else if (g_phase == TPhase_RecoverBomb && FindLooseC4() == -1)
        ResetDirector();
    else if (g_phase == TPhase_PostPlant && elapsed >= g_cvPostPlantHold.FloatValue)
        ResetDirector();
    else if (g_phase == TPhase_PostPlant)
        ResumeQuietPostPlantGuards();
    return Plugin_Continue;
}

float AttackStageTimeout()
{
    float base = g_cvSyncStageTimeout.FloatValue;
    if (!g_measuredStageMap || !g_cvRouteTiming.BoolValue || !g_profileStage || g_plan == TPlan_Rush
        || GetGameTime() - g_phaseStarted < base) return base;
    int carrier = FindBombCarrier();
    if (!IsTBot(carrier) || !g_hasOrder[carrier] || g_combatReleased[carrier]) return base;
    float now = GetGameTime();
    bool carrierReady = IsNearStageGoal(carrier, 180.0);
    if (!carrierReady && now - g_orderLastProgressAt[carrier] > 2.5) return base;
    // A carrier already waiting at the rendezvous must not trigger a timeout
    // while its wing is still approaching. Do not extend for a stationary wing.
    for (int client = 1; client <= MaxClients; client++)
        if (IsTBot(client) && g_hasOrder[client] && !g_combatReleased[client]
            && !IsNearStageGoal(client, 180.0) && now - g_orderLastProgressAt[client] <= 2.5)
            return base + 10.0;
    return base;
}

bool IsNearStageGoal(int client, float distance)
{
    float position[3];
    GetClientAbsOrigin(client, position);
    return GetVectorDistance(position, g_orderGoal[client]) <= distance;
}

void ReviewAttackCommit()
{
    int looseC4 = FindLooseC4();
    if (looseC4 != -1)
    {
        GetEntPropVector(looseC4, Prop_Send, "m_vecOrigin", g_bombPosition);
        PlanBombRecovery();
        return;
    }

    // Combat temporarily releases a BOT from its route. Reissue only the
    // carrier's site objective after a quiet interval; the other fighters
    // keep native BetterBots control until their next tactical phase.
    int carrier = FindBombCarrier();
    if (IsTBot(carrier) && !g_hasOrder[carrier] && g_targetCount > 0
        && GetGameTime() - g_lastCombatAt[carrier] >= 2.0)
    {
        g_combatReleased[carrier] = false;
        g_hasOrder[carrier] = true;
        CopyVector(g_targets[0], g_orderGoal[carrier]);
        g_orderRoute[carrier] = view_as<int>(Route_Fastest);
        StartOrderProgress(carrier);
    }

    int ready, ordered;
    GetOrderProgress(180.0, ready, ordered);
    g_nextAttackReviewAt = GetGameTime() + 5.0;
    DebugLog("T attack reviewed: site=%s ordered=%d ready=%d carrier=%d.",
        g_attackA ? "A" : "B", ordered, ready, carrier);
}

void TryMidRoundRotation()
{
    if (!g_cvMidRotate.BoolValue || g_midRotationUsed || g_midRotationActive
        || g_bombPlanted || GetGameTime() - g_phaseStarted < 12.0
        || FindLooseC4() != -1 || g_cvRoundTimeDefuse == null)
        return;
    float now = GetGameTime();
    if (g_siteEnemyUserId[0] == 0 || g_siteEnemyUserId[1] == 0
        || now - g_siteEnemySeenAt[0] > 10.0 || now - g_siteEnemySeenAt[1] > 10.0)
        return;
    float remaining = g_cvRoundTimeDefuse.FloatValue * 60.0 - (now - g_roundLiveStart);
    if (remaining < 55.0)
        return; // A late detour risks running out of plant time.

    int carrier = FindBombCarrier();
    if (!IsTBot(carrier) || now - g_lastCombatAt[carrier] < 2.5)
        return;
    float carrierPosition[3];
    GetClientAbsOrigin(carrier, carrierPosition);
    if (Distance2D(carrierPosition, g_attackA ? g_siteA : g_siteB) < 800.0)
        return; // Already executing at the site: fight and plant instead.
    int aliveT;
    for (int client = 1; client <= MaxClients; client++)
        if (client > 0 && IsClientInGame(client) && IsPlayerAlive(client) && GetClientTeam(client) == CS_TEAM_T)
            aliveT++;
    if (aliveT < 3)
        return;

    g_midRotationUsed = true;
    g_midRotationActive = true;
    g_attackA = !g_attackA;
    ExperienceSignal("mid_rotate", "two_defenders_spotted", g_attackA ? 0 : 1, carrier);
    // Only quiet teammates rejoin; bots actively fighting keep native combat.
    for (int client = 1; client <= MaxClients; client++)
        if (IsTBot(client) && now - g_lastCombatAt[client] >= 2.5)
            g_combatReleased[client] = false;
    PlanAttackCommit();
    DebugLog("Mid-round T rotation committed to %s with %.0f seconds left.", g_attackA ? "A" : "B", remaining);
}

bool ShouldUrgentlyPlant()
{
    if (FindBombCarrier() == 0)
        return false;
    int aliveT, aliveCT;
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || !IsPlayerAlive(client))
            continue;
        if (GetClientTeam(client) == CS_TEAM_T) aliveT++;
        else if (GetClientTeam(client) == CS_TEAM_CT) aliveCT++;
    }
    if (aliveT <= 2 && aliveCT <= 2)
        return true;
    if (g_cvRoundTimeDefuse == null)
        return false;
    return g_cvRoundTimeDefuse.FloatValue * 60.0 - (GetGameTime() - g_roundLiveStart)
        <= g_cvPlantUrgency.FloatValue;
}

void PlanUrgentPlant()
{
    int carrier = FindBombCarrier();
    if (carrier == 0 || !RefreshGeometry() || !NavMeshReady())
        return;
    int bots[MAXPLAYERS + 1];
    int count = CollectTBots(bots);
    if (count == 0)
        return;
    float carrierPos[3];
    GetClientAbsOrigin(carrier, carrierPos);
    float chosenDistance = Distance2D(carrierPos, g_attackA ? g_siteA : g_siteB);
    float otherDistance = Distance2D(carrierPos, g_attackA ? g_siteB : g_siteA);
    if (otherDistance + 500.0 < chosenDistance)
        g_attackA = !g_attackA;
    float site[3];
    CopyVector(g_attackA ? g_siteA : g_siteB, site);
    float dirX = g_tSpawn[0] - site[0];
    float dirY = g_tSpawn[1] - site[1];
    Normalize2D(dirX, dirY);
    g_targetCount = 0;
    AppendPlantTarget(site, carrier);
    BuildAround(site, count - 1, 180.0, 420.0, true, dirX, dirY);
    FillMissingTargetsAt(count, site);
    ClearCombatReleases();
    AssignTargets(bots, count, Route_Fastest, carrier, count);
    g_phase = TPhase_UrgentPlant;
    g_phaseStarted = GetGameTime();
    ExperienceSignal("urgent_plant", "time_or_low_players", g_attackA ? 0 : 1, carrier);
    DebugLog("Urgent plant assigned: carrier=%N site=%s T bots=%d.", carrier, g_attackA ? "A" : "B", count);
}

void RefreshUrgentOrders()
{
    int carrier = FindBombCarrier();
    if (!IsTBot(carrier) || g_targetCount == 0)
        return;
    if (!g_hasOrder[carrier] && GetGameTime() - g_lastCombatAt[carrier] >= 2.0)
    {
        g_combatReleased[carrier] = false;
        g_hasOrder[carrier] = true;
        CopyVector(g_targets[0], g_orderGoal[carrier]);
        g_orderRoute[carrier] = view_as<int>(Route_Fastest);
        StartOrderProgress(carrier);
    }
}

void PlanPlantCover(int planter, const float position[3])
{
    int bots[MAXPLAYERS + 1], count;
    for (int client = 1; client <= MaxClients; client++)
        if (IsTBot(client) && client != planter)
            bots[count++] = client;
    g_targetCount = 0;
    BuildAround(position, count, 180.0, 560.0, false, 0.0, 0.0);
    FillMissingTargetsAt(count, position);
    EnsureObjectiveEntrance(position, false);
    ClearCombatReleases();
    AssignTargets(bots, count, Route_Safest, 0, count, true);
    g_phase = TPhase_PlantCover;
    AssignObjectiveWatch(position, false);
    g_phaseStarted = GetGameTime();
    ExperienceSignal("plant_cover", "plant_started", g_attackA ? 0 : 1, planter);
    DebugLog("Plant cover assigned for %d T bots.", count);
}

void PlanInitialAttack()
{
    int bots[MAXPLAYERS + 1];
    int count = CollectTBots(bots);
    if (count == 0) return;
    g_buyState = ClassifyTBuy();
    g_plan = ChooseAttackPlan(g_buyState);
    g_fakeOpening = g_mapProfile == 2 && g_cvSyncEnabled.BoolValue && count == 5 && FindBombCarrier() > 0
        && g_plan == TPlan_Default && g_cvFakeChance.IntValue > 0 && GetRandomInt(1, 100) <= g_cvFakeChance.IntValue;
    g_attackA = GetRandomInt(0, 1) == 0;
    g_attackContact = false;
    g_midRotationActive = false;
    g_midRotationUsed = false;
    g_siteEnemyUserId[0] = 0;
    g_siteEnemyUserId[1] = 0;

    if (g_cvSyncEnabled.BoolValue)
        PlanAttackStage();
    else
        PlanAttackCommit();

    char buy[12], plan[16];
    GetBuyName(g_buyState, buy, sizeof(buy));
    GetPlanName(g_plan, plan, sizeof(plan));
    DebugLog("Initial T attack: buy=%s plan=%s site=%s bots=%d sync=%d", buy, plan,
        g_attackA ? "A" : "B", count, g_cvSyncEnabled.BoolValue);
    if (GetFeatureStatus(FeatureType_Native, "BotExperience_RecordOpeningPlan") == FeatureStatus_Available)
        BotExperience_RecordOpeningPlan(CS_TEAM_T, view_as<int>(g_buyState), view_as<int>(g_plan), g_attackA ? 0 : 1, count);
}

void PlanAttackStage()
{
    int bots[MAXPLAYERS + 1];
    int count = CollectTBots(bots);
    if (count == 0)
        return;

    float site[3];
    CopyVector(g_attackA ? g_siteA : g_siteB, site);
    float dirX = g_tSpawn[0] - site[0];
    float dirY = g_tSpawn[1] - site[1];
    Normalize2D(dirX, dirY);

    g_targetCount = 0;
    g_plantOrderClient = 0;
    g_profileStage = TryBuildNamedAttackStage(site, count);
    // AssignTargets reserves target 0 for the C4 carrier. Give that player
    // the central approach, not the leftmost flank of a five-player fan.
    if (!g_profileStage)
    {
        BuildAround(site, 1, 520.0, 900.0, true, dirX, dirY);
        if (g_plan == TPlan_Rush)
            BuildAround(site, count - 1, 520.0, 900.0, true, dirX, dirY);
        else if (g_plan == TPlan_Split)
            BuildAround(site, count - 1, 500.0, 1050.0, true, dirX, dirY);
        else
            BuildAround(site, count - 1, 520.0, 950.0, true, dirX, dirY);
        FillMissingTargetsAt(count, g_tSpawn);
    }
    int bombCarrier = FindBombCarrier();
    AssignTargets(bots, count, Route_Fastest, bombCarrier, count);
    if (g_fakeOpening && g_profileStage) TryAssignFakeRunner(bots, count, bombCarrier);
    else g_fakeOpening = false;
    g_phase = TPhase_AttackStage;
    g_phaseStarted = GetGameTime();
    ExperienceSignal("opening_orders", "attack_stage", g_attackA ? 0 : 1, bombCarrier);
    DebugLog("T attack staging started for %d bots.", count);
}

void TryAssignFakeRunner(const int bots[MAXPLAYERS + 1], int count, int carrier)
{
    int siteId = g_attackA ? 1 : 0;
    char lane[32];
    float site[3], goal[3];
    CopyVector(g_attackA ? g_siteB : g_siteA, site);
    int spawn = NavMesh_GetNearestArea(g_tSpawn, false, 600.0, false, true, TEAM_ANY);
    int bombsite = NavMesh_GetNearestArea(site, false, 500.0, false, true, TEAM_ANY);
    if (spawn < 0 || bombsite < 0 || !TacticalMap_GetPlace(g_mapProfile, siteId, 3, lane, sizeof(lane)))
    { g_fakeOpening = false; return; }
    ArrayStack areas = new ArrayStack();
    for (int x = NavMesh_WorldToGridX(site[0] - 1600.0); x <= NavMesh_WorldToGridX(site[0] + 1600.0); x++)
        for (int y = NavMesh_WorldToGridY(site[1] - 1600.0); y <= NavMesh_WorldToGridY(site[1] + 1600.0); y++)
            NavMesh_GetAreasOnGrid(areas, x, y);
    int oldCount = g_targetCount;
    bool found = AppendNamedStages(areas, spawn, bombsite, site, site, lane, 1) == 1;
    if (found) CopyVector(g_targets[oldCount], goal);
    g_targetCount = oldCount;
    delete areas;
    if (!found) { g_fakeOpening = false; return; }
    int runner;
    float best = 999999.0;
    for (int i = 0; i < count; i++)
    {
        int client = bots[i];
        if (client == carrier || !g_hasOrder[client]) continue;
        float position[3];
        GetClientAbsOrigin(client, position);
        float score = GetVectorDistance(position, goal);
        if (score < best) { best = score; runner = client; }
    }
    if (!runner) { g_fakeOpening = false; return; }
    g_fakeBot[runner] = true;
    CopyVector(goal, g_orderGoal[runner]);
    StartOrderProgress(runner);
    ExperienceSignal("opening_fake", g_attackA ? "show_b" : "show_a", siteId, runner);
    DebugLog("T fake runner %N show=%s main=%s", runner, g_attackA ? "B" : "A", g_attackA ? "A" : "B");
}

bool TryBuildNamedAttackStage(const float site[3], int count)
{
    if (!g_cvMapRoutes.BoolValue || g_mapProfile < 0 || count < 1 || count > 5
        || !NativeAvailable("NavMeshArea_GetPlaceCanonical") || !NativeAvailable("NavMesh_BuildPath")
        || !NativeAvailable("NavMeshArea_GetCostSoFar") || !NativeAvailable("NavMesh_WorldToGridX")
        || !NativeAvailable("NavMesh_WorldToGridY") || !NativeAvailable("NavMesh_GetAreasOnGrid")) return false;
    int spawnArea = NavMesh_GetNearestArea(g_tSpawn, false, 600.0, false, true, TEAM_ANY);
    if (spawnArea < 0) return false;
    char main[32], split[32];
    int siteId = g_attackA ? 0 : 1;
    if (!TacticalMap_GetPlace(g_mapProfile, siteId, 3, main, sizeof(main))) return false;
    int wing = g_plan == TPlan_Split && count >= 4
        && TacticalMap_GetPlace(g_mapProfile, siteId, 4, split, sizeof(split)) ? 2 : 0;
    ArrayStack areas = new ArrayStack();
    int minX = NavMesh_WorldToGridX(site[0] - 2400.0), maxX = NavMesh_WorldToGridX(site[0] + 2400.0);
    int minY = NavMesh_WorldToGridY(site[1] - 2400.0), maxY = NavMesh_WorldToGridY(site[1] + 2400.0);
    for (int x = minX; x <= maxX; x++)
        for (int y = minY; y <= maxY; y++)
            NavMesh_GetAreasOnGrid(areas, x, y);
    float siteGoal[3];
    int siteArea = FindNamedPlantArea(areas, site, siteId, siteGoal);
    if (siteArea < 0) { delete areas; return false; }
    // A site's nearest NAV cell may be a blocked or one-way pocket. Pick
    // the local cell from the spawn-reachable graph, not just by proximity.
    int closest = -1;
    if (!NavMesh_BuildPath(spawnArea, siteArea, siteGoal, TMap_TravelCost, 8200, closest, 0.0, 0.0))
    {
        if (closest < 0 || !NavMeshArea_GetCenter(closest, siteGoal)
            || GetVectorDistance(site, siteGoal) > 280.0 || FloatAbs(site[2] - siteGoal[2]) > 96.0)
        { delete areas; return false; }
        siteArea = closest;
    }
    int mainCount = AppendNamedStages(areas, spawnArea, siteArea, site, siteGoal, main, count - wing);
    if (mainCount == 0 && TacticalMap_GetPlace(g_mapProfile, siteId, 4, split, sizeof(split)))
    {
        strcopy(main, sizeof(main), split);
        wing = 0;
        mainCount = AppendNamedStages(areas, spawnArea, siteArea, site, siteGoal, main, count);
    }
    if (mainCount > 0 && wing > 0)
    {
        int splitCount = AppendNamedStages(areas, spawnArea, siteArea, site, siteGoal, split, wing);
        mainCount += AppendNamedStages(areas, spawnArea, siteArea, site, siteGoal, main, count - mainCount - splitCount);
    }
    delete areas;
    if (mainCount == 0)
    {
        DebugLog("T named staging unavailable: site=%s main=%s assigned=%d/%d", g_attackA ? "A" : "B", main, g_targetCount, count);
        g_targetCount = 0;
        return false;
    }
    // Narrow entrances may expose only one or two distinct safe NAV centers.
    // Keep the carrier there and use nearby original approach positions for
    // the remaining escorts rather than abandoning the whole named route.
    float approachX = g_targets[0][0] - site[0], approachY = g_targets[0][1] - site[1];
    Normalize2D(approachX, approachY);
    if (g_targetCount < count)
        BuildAround(site, count - g_targetCount, 380.0, 1050.0, true, approachX, approachY);
    FillMissingTargetsAt(count, g_tSpawn);
    DebugLog("T named staging: site=%s main=%s split=%s main_count=%d", g_attackA ? "A" : "B",
        main, wing > 0 && mainCount < count ? split : "-", mainCount);
    return true;
}

int FindNamedPlantArea(ArrayStack areas, const float site[3], int siteId, float goal[3])
{
    int best = -1;
    float closest = 450.0;
    ArrayStack scan = areas.Clone();
    while (!scan.Empty)
    {
        int area = scan.Pop();
        float center[3];
        if (!NavMeshArea_GetCenter(area, center)) continue;
        float distance = GetVectorDistance(site, center);
        if (distance >= closest) continue;
        char place[32];
        NavMeshArea_GetPlaceCanonical(area, place, sizeof(place));
        if (!StrEqual(place, siteId == 0 ? "BombsiteA" : "BombsiteB", false)) continue;
        best = area;
        closest = distance;
        CopyVector(center, goal);
    }
    delete scan;
    if (best >= 0) return best;
    best = NavMesh_GetNearestArea(site, false, 600.0, false, true, TEAM_ANY);
    if (best >= 0 && NavMeshArea_GetCenter(best, goal)) return best;
    return -1;
}

int AppendNamedStages(ArrayStack areas, int spawnArea, int siteArea, const float site[3],
    const float siteGoal[3], const char[] place, int wanted)
{
    if (wanted <= 0) return 0;
    ArrayStack scan = areas.Clone();
    StringMap seen = new StringMap();
    float centers[MAX_CANDIDATES][3], scores[MAX_CANDIDATES];
    int indices[MAX_CANDIDATES], found;
    bool measured = g_measuredStageMap && g_cvRouteTiming.BoolValue && g_plan != TPlan_Rush;
    bool rampLanding = measured && g_attackA && StrEqual(place, "TRamp", false);
    while (!scan.Empty && found < MAX_CANDIDATES)
    {
        int area = scan.Pop();
        char key[16];
        IntToString(area, key, sizeof(key));
        if (!seen.SetValue(key, 1, false)) continue;
        char name[32];
        NavMeshArea_GetPlaceCanonical(area, name, sizeof(name));
        if (!StrEqual(name, place, false) || !NavMeshArea_GetCenter(area, centers[found])) continue;
        float distance = GetVectorDistance(site, centers[found]);
        if (distance < 140.0 || distance > 2400.0 || FloatAbs(site[2] - centers[found][2]) > 640.0) continue;
        // Mirage A: don't put the main group's hold on the low, narrow stairs.
        if (rampLanding && centers[found][2] < site[2] - 64.0) continue;
        indices[found] = area;
        // The 720-unit ring picks the far end of Palace and upper Ramp.
        // Stage on the spawn-facing side of these validated named lanes;
        // still require a real path both into this area and onward to site.
        scores[found] = measured
            ? GetVectorDistance(g_tSpawn, centers[found]) : FloatAbs(distance - 720.0);
        found++;
    }
    delete scan;
    delete seen;
    int added, attempts, hullRejected, spawnRejected, siteRejected;
    float entranceCosts[MAX_CANDIDATES];
    if (measured)
    {
        // Shortlist by straight-line lower bound; rank that shortlist by the
        // actual NAV cost so opposite sides of a wall are not interchangeable.
        int checked;
        while (checked < 18)
        {
            int pick = -1;
            float estimate = 999999.0;
            for (int i = 0; i < found; i++)
                if (scores[i] < estimate) { pick = i; estimate = scores[i]; }
            if (pick < 0) break;
            scores[pick] = 999999.0;
            if (!StageHullFits(centers[pick]))
            {
                entranceCosts[pick] = -1.0;
                continue;
            }
            checked++;
            int nearby = -1;
            if (NavMesh_BuildPath(spawnArea, indices[pick], centers[pick], TMap_TravelCost, 6800, nearby, 0.0, 0.0))
                entranceCosts[pick] = spawnArea == indices[pick] ? 1.0 : float(NavMeshArea_GetCostSoFar(indices[pick]));
        }
        for (int i = 0; i < found; i++)
            scores[i] = entranceCosts[i] < 0.0 ? 999999.0
                : (entranceCosts[i] > 0.0 ? entranceCosts[i] : 10000.0 + GetVectorDistance(g_tSpawn, centers[i]));
    }
    while (added < wanted && attempts++ < wanted + 8)
    {
        int best = -1;
        float bestScore = 999999.0;
        for (int i = 0; i < found; i++)
        {
            if (scores[i] >= bestScore) continue;
            bool distinct = true;
            for (int j = 0; j < g_targetCount; j++)
                if (GetVectorDistance(centers[i], g_targets[j]) < 88.0) { distinct = false; break; }
            if (!distinct) continue;
            best = i;
            bestScore = scores[i];
        }
        if (best < 0) break;
        scores[best] = 999999.0;
        float foot[3];
        CopyVector(centers[best], foot);
        foot[2] += 3.0;
        int closest = -1;
        if (entranceCosts[best] <= 0.0 && !StageHullFits(centers[best])) { hullRejected++; continue; }
        if (entranceCosts[best] <= 0.0 && !NavMesh_BuildPath(spawnArea, indices[best], foot, TMap_TravelCost, 6800, closest, 0.0, 0.0))
        { spawnRejected++; continue; }
        if (!NavMesh_BuildPath(indices[best], siteArea, siteGoal, TMap_TravelCost, 5200, closest, 0.0, 0.0))
        { siteRejected++; continue; }
        AppendTarget(centers[best]);
        added++;
    }
    if (added < wanted) DebugLog("T stage %s candidates=%d hull_rejected=%d spawn_rejected=%d site_rejected=%d added=%d/%d",
        place, found, hullRejected, spawnRejected, siteRejected, added, wanted);
    return added;
}

bool StageHullFits(const float center[3])
{
    float foot[3], mins[3] = {-16.0, -16.0, 0.0}, maxs[3] = {16.0, 16.0, 72.0};
    CopyVector(center, foot);
    foot[2] += 3.0;
    Handle hull = TR_TraceHullFilterEx(foot, foot, mins, maxs, MASK_PLAYERSOLID, TacticalAngles_TraceFilter, 0);
    bool fits = !TR_DidHit(hull) && !TR_StartSolid(hull);
    delete hull;
    return fits;
}

public int TMap_TravelCost(int area, int from, int ladder, any data)
{
    if (from < 0) return 0;
    float previous[3], next[3];
    if (!NavMeshArea_GetCenter(from, previous) || !NavMeshArea_GetCenter(area, next)) return -1;
    int total = NavMeshArea_GetCostSoFar(from) + RoundToCeil(GetVectorDistance(previous, next));
    return total <= data ? total : -1;
}

void PlanAttackCommit()
{
    g_fakeOpening = false; // The single decoy rejoins; no automatic site reroll.
    int bots[MAXPLAYERS + 1];
    int count = CollectTBots(bots);
    if (count == 0)
        return;

    float site[3], otherSite[3];
    CopyVector(g_attackA ? g_siteA : g_siteB, site);
    CopyVector(g_attackA ? g_siteB : g_siteA, otherSite);
    g_targetCount = 0;
    int bombCarrier = FindBombCarrier();
    AppendPlantTarget(site, bombCarrier); // Reserved for the bomb carrier when present.

    float dirX = g_tSpawn[0] - site[0];
    float dirY = g_tSpawn[1] - site[1];
    Normalize2D(dirX, dirY);
    if (g_midRotationActive || (g_phase == TPhase_AttackStage && g_profileStage && g_cvMapRoutes.BoolValue))
    {
        // After a rotation, or once split groups have staged on their named
        // approaches, converge on this site instead of redistributing to
        // another distant flank or sending an escort to the opposite site.
        BuildAround(site, count - 1, 180.0, 520.0, true, dirX, dirY);
    }
    else if (g_plan == TPlan_Rush)
    {
        BuildAround(site, count - 1, 120.0, 520.0, true, dirX, dirY);
    }
    else if (g_plan == TPlan_Split)
    {
        // A circular random spread can pick positions behind the site on the
        // CT side, causing attackers to path through the wrong entry.
        BuildAround(site, count - 1, 320.0, 850.0, true, dirX, dirY);
    }
    else
    {
        int mainCount = count >= 4 ? count - 2 : count - 1;
        BuildAround(site, mainCount, 220.0, 650.0, true, dirX, dirY);
        if (g_targetCount < count)
        {
            float middle[3];
            for (int axis = 0; axis < 3; axis++) middle[axis] = (g_siteA[axis] + g_siteB[axis]) * 0.5;
            AppendProjectedTarget(middle);
        }
        if (g_targetCount < count) AppendProjectedTarget(otherSite);
    }
    FillMissingTargetsAt(count, site);
    AssignTargets(bots, count, Route_Fastest, bombCarrier, count);
    g_phase = TPhase_AttackCommit;
    g_phaseStarted = GetGameTime();
    ExperienceSignal("attack_commit", g_attackContact ? "contact" : "stage_ready_or_timeout", g_attackA ? 0 : 1, bombCarrier);
    g_nextAttackReviewAt = g_phaseStarted + g_cvInitialHold.FloatValue;
    DebugLog("Synchronized T attack committed with %d bots still available for orders.", count);
}

void AppendPlantTarget(const float site[3], int carrier)
{
    g_plantOrderClient = 0;
    g_plantProgressUserId = 0;
    if (!g_cvSafePlant.BoolValue || !IsTBot(carrier))
    { AppendProjectedTarget(site); return; }

    float goal[3];
    // Keep the original destination when it is already a verified plant
    // position; searching for an alternative is only a corrective step.
    int projected = NavMesh_GetNearestArea(site, true, 1200.0, false, true, TEAM_ANY);
    if (projected >= 0 && NavMeshArea_GetCenter(projected, goal) && PointWithinPlantTrigger(goal, site))
    {
        g_plantOrderClient = carrier;
        AppendTarget(goal);
        return;
    }
    if (FindTriggerPlantGoal(site, carrier, goal))
    {
        g_plantOrderClient = carrier;
        AppendTarget(goal);
        DebugLog("Verified plant goal %.0f %.0f %.0f", goal[0], goal[1], goal[2]);
        return;
    }
    // No validated trigger point: assign escorts, but let the native carrier
    // choose its own site goal instead of repeatedly directing it into a wall.
    g_plantOrderClient = -carrier;
    AppendProjectedTarget(site);
    DebugLog("No safe plant target; native carrier fallback");
}

bool PointWithinPlantTrigger(const float point[3], const float site[3])
{
    ArrayList zones = CollectPlantTriggers(site);
    bool safe = PlantPointIsClear(point, zones);
    delete zones;
    return safe;
}

ArrayList CollectPlantTriggers(const float site[3])
{
    ArrayList zones = new ArrayList();
    int zone = -1;
    while ((zone = FindEntityByClassname(zone, "func_bomb_target")) != -1)
    {
        float mins[3], maxs[3], origin[3], center[3];
        GetEntPropVector(zone, Prop_Send, "m_vecMins", mins);
        GetEntPropVector(zone, Prop_Send, "m_vecMaxs", maxs);
        GetEntPropVector(zone, Prop_Data, "m_vecAbsOrigin", origin);
        for (int axis = 0; axis < 3; axis++) center[axis] = origin[axis] + (mins[axis] + maxs[axis]) * 0.5;
        if (GetVectorDistance(center, site) <= GetVectorDistance(center, g_attackA ? g_siteB : g_siteA))
            zones.Push(zone);
    }
    return zones;
}

bool FindTriggerPlantGoal(const float site[3], int carrier, float goal[3])
{
    if (!NativeAvailable("NavMesh_WorldToGridX") || !NativeAvailable("NavMesh_WorldToGridY")
        || !NativeAvailable("NavMesh_GetAreasOnGrid")) return false;
    ArrayList zones = CollectPlantTriggers(site);
    ArrayStack areas = new ArrayStack();
    for (int x = NavMesh_WorldToGridX(site[0]-650.0); x <= NavMesh_WorldToGridX(site[0]+650.0); x++)
        for (int y = NavMesh_WorldToGridY(site[1]-650.0); y <= NavMesh_WorldToGridY(site[1]+650.0); y++)
            NavMesh_GetAreasOnGrid(areas, x, y);
    float carrierOrigin[3];
    GetClientAbsOrigin(carrier, carrierOrigin);
    int start = NavMesh_GetNearestArea(carrierOrigin, true, 180.0, false, false, TEAM_ANY);
    int spawn = NavMesh_GetNearestArea(g_tSpawn, false, 600.0, false, true, TEAM_ANY);
    bool pathAvailable = start >= 0 && NativeAvailable("NavMesh_BuildPath") && NativeAvailable("NavMeshArea_GetCostSoFar");
    float best = 999999.0;
    StringMap seen = new StringMap();
    while (!areas.Empty && zones.Length > 0)
    {
        int area = areas.Pop();
        char key[16];
        IntToString(area, key, sizeof(key));
        if (!seen.SetValue(key, 1, false)) continue;
        float point[3];
        if (!NavMeshArea_GetCenter(area, point) || GetVectorDistance(point, site) > 650.0) continue;
        float score = GetVectorDistance(point, site) + GetVectorDistance(point, carrierOrigin) * 0.12;
        if (score >= best) continue;
        // Prefer an interior stand to a fringe overlap. The latter is useful
        // for low triggers but can steer the carrier onto awkward props even
        // when an interior spot (with easier access to the planted C4) exists.
        if (!PlantPointIsClear(point, zones, false))
        {
            score += 2000.0;
            if (score >= best || !PlantPointIsClear(point, zones)) continue;
        }
        int closest = -1;
        if (pathAvailable && !NavMesh_BuildPath(start, area, point, TMap_TravelCost, 12000, closest, 0.0, 0.0)
            && (spawn < 0 || spawn == start || !NavMesh_BuildPath(spawn, area, point, TMap_TravelCost, 12000, closest, 0.0, 0.0))) continue;
        best = score;
        CopyVector(point, goal);
    }
    delete seen;
    delete areas;
    delete zones;
    return best < 999999.0;
}

bool HasStalledPlantApproach(int client, float distance, float now)
{
    int userId = GetClientUserId(client);
    if (g_plantProgressUserId != userId || distance < g_plantBestDistance - 85.0)
    {
        g_plantProgressUserId = userId;
        g_plantBestDistance = distance;
        g_plantBestAt = now;
    }
    // Count a genuinely stalled approach, not navigation detours far away
    // from the site. This catches tight circles where displacement alone
    // can otherwise reset the ordinary anti-stall timer indefinitely.
    return distance < 1050.0 && now - g_plantBestAt >= 11.0;
}

bool PlantPointIsClear(const float point[3], ArrayList zones, bool allowFringe = true)
{
    float foot[3], head[3], mins[3] = {-16.0,-16.0,0.0}, maxs[3] = {16.0,16.0,72.0};
    CopyVector(point, foot);
    foot[2] += 3.0;
    Handle hull = TR_TraceHullFilterEx(foot, foot, mins, maxs, MASK_PLAYERSOLID, TacticalAngles_TraceFilter, 0);
    bool fits = !TR_StartSolid(hull) && !TR_DidHit(hull);
    delete hull;
    if (!fits) return false;
    // Clip to the actual brush shape, not its bounding box; Inferno's
    // fountain is inside the broad bounds but outside the plant trigger.
    for (int i = 0; i < zones.Length; i++)
    {
        // Short, low trigger brushes can overlap the feet without reaching
        // the torso (and raised brush bottoms can do the reverse).
        for (int height = 8; height <= 48; height += 8)
        {
            foot[2] = point[2] + float(height);
            CopyVector(foot, head);
            head[2] += 1.0;
            Handle clip = TR_ClipRayToEntityEx(foot, head, MASK_ALL, RayType_EndPoint, zones.Get(i));
            bool inside = TR_StartSolid(clip);
            delete clip;
            if (inside) return true;
        }
        if (!allowFringe) continue;
        // Engine touch uses the player's hull. Thin or irregular triggers
        // can touch its lower edge without containing the sampled centerline.
        CopyVector(point, foot);
        foot[2] += 2.0;
        float touchMins[3] = {-12.0, -12.0, 0.0}, touchMaxs[3] = {12.0, 12.0, 56.0};
        Handle touch = TR_ClipRayHullToEntityEx(foot, foot, touchMins, touchMaxs, MASK_ALL, zones.Get(i));
        bool overlaps = TR_StartSolid(touch);
        delete touch;
        if (overlaps) return true;
    }
    return false;
}

void PlanBombRecovery()
{
    int bots[MAXPLAYERS + 1];
    int count = CollectTBots(bots);
    if (count == 0 || !NavMeshReady()) return;
    int ordered = g_cvEscortCount.IntValue + 1;
    if (ordered > count) ordered = count;
    g_targetCount = 0;
    AppendProjectedTarget(g_bombPosition);
    BuildAround(g_bombPosition, ordered - 1, 100.0, 420.0, false, 0.0, 0.0);
    FillMissingTargetsAt(ordered, g_bombPosition);
    AssignTargets(bots, count, Route_Fastest, 0, ordered);
    g_phase = TPhase_RecoverBomb;
    g_phaseStarted = GetGameTime();
    ExperienceSignal("recover_bomb", "bomb_dropped", g_attackA ? 0 : 1, 0);
    DebugLog("Assigned %d T bots to recover the dropped C4.", ordered);
}

void PlanPostPlant()
{
    int bots[MAXPLAYERS + 1];
    int count = CollectTBots(bots);
    if (count == 0 || !NavMeshReady()) return;
    g_targetCount = 0;
    if (g_cvPostPlantSectors.BoolValue && (g_routeRetryMap || (g_cvObjectiveWatch.BoolValue && g_mapProfile >= 0)))
        BuildAround(g_bombPosition, 1, 145.0, 235.0, false, 0.0, 0.0);
    if (g_targetCount < count) AddDust2PostPlantEntrance(g_bombPosition);
    BuildAround(g_bombPosition, count - g_targetCount, 220.0, 720.0, false, 0.0, 0.0);
    FillMissingTargetsAt(count, g_bombPosition);
    EnsureObjectiveEntrance(g_bombPosition, true);
    SeparatePostPlantCover();
    AssignTargets(bots, count, Route_Safest, 0, count, true);
    g_phase = TPhase_PostPlant;
    AssignObjectiveWatch(g_bombPosition, true);
    g_phaseStarted = GetGameTime();
    ExperienceSignal("postplant", "bomb_planted", g_attackA ? 0 : 1, 0);
    DebugLog("Assigned %d T bots to post-plant positions.", count);
}

void AssignTargets(const int bots[MAXPLAYERS + 1], int botCount, RouteType route, int preferredClient, int targetLimit, bool postPlantAim = false)
{
    ClearOrders();
    bool used[MAXPLAYERS + 1];
    int firstTarget;
    if (preferredClient > 0 && IsTBot(preferredClient) && targetLimit > 0)
    {
        // Contact during staging may release a BOT to native combat. The C4
        // owner must nevertheless rejoin the committed main route; visible
        // enemies still prevent movement in the BetterBots bridge and a new
        // combat event can release this order again immediately.
        g_combatReleased[preferredClient] = false;
        g_hasOrder[preferredClient] = true;
        CopyVector(g_targets[0], g_orderGoal[preferredClient]);
        if (postPlantAim) SetPostPlantLook(preferredClient, 0);
        g_orderRoute[preferredClient] = view_as<int>(route);
        StartOrderProgress(preferredClient);
        for (int index = 0; index < botCount; index++)
            if (bots[index] == preferredClient) used[index] = true;
        firstTarget = 1;
    }

    for (int target = firstTarget; target < targetLimit && target < g_targetCount; target++)
    {
        int bestIndex = -1;
        float bestDistance = 99999999.0;
        for (int index = 0; index < botCount; index++)
        {
            int client = bots[index];
            if (used[index] || g_combatReleased[client] || !IsTBot(client)) continue;
            float position[3];
            GetClientAbsOrigin(client, position);
            float distance = GetVectorDistance(position, g_targets[target]);
            if (distance < bestDistance) { bestDistance = distance; bestIndex = index; }
        }
        if (bestIndex != -1)
        {
            int client = bots[bestIndex];
            used[bestIndex] = true;
            g_hasOrder[client] = true;
            CopyVector(g_targets[target], g_orderGoal[client]);
            if (postPlantAim) SetPostPlantLook(client, target);
            g_orderRoute[client] = view_as<int>(route);
            StartOrderProgress(client);
        }
    }
}

void SetPostPlantLook(int client, int slot)
{
    // Plant-cover orders still use the previous angles; after the plant one
    // close player can watch the device itself if the actual ray is clear.
    if (g_bombPlanted && g_cvPostPlantSectors.BoolValue
        && (g_routeRetryMap || (g_cvObjectiveWatch.BoolValue && g_mapProfile >= 0)) && slot == 0)
    {
        float eye[3], bomb[3], fraction;
        CopyVector(g_orderGoal[client], eye);
        CopyVector(g_bombPosition, bomb);
        eye[2] += 64.0;
        bomb[2] += 10.0;
        if (GetVectorDistance(eye, bomb) <= 310.0 && TacticalAngles_IsVisible(eye, bomb, client, fraction))
        {
            CopyVector(bomb, g_orderLook[client]);
            g_hasLook[client] = true;
            g_objectiveNamed[client] = true; // Keep the designated bomb watcher.
            return;
        }
    }
    TacticalAngles_SelectLook(client, g_orderGoal[client], g_ctSpawn, slot, g_orderLook[client]);
    g_hasLook[client] = true;
}

void AssignObjectiveWatch(const float objective[3], bool planted)
{
    if (!g_cvObjectiveWatch.BoolValue || g_mapProfile < 0) return;
    int site = GetVectorDistance(objective, g_siteA) <= GetVectorDistance(objective, g_siteB) ? 0 : 1;
    ArrayList lanes = ObjectiveWatch_Collect(g_mapProfile, site, true, objective);
    int used, remaining[MAXPLAYERS + 1];
    bool watchesBomb[MAXPLAYERS + 1];
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!g_hasOrder[client] || !g_hasLook[client]) continue;
        watchesBomb[client] = planted && g_objectiveNamed[client];
        if (watchesBomb[client]) continue;
        remaining[client] = ObjectiveWatch_Available(lanes, g_orderGoal[client]);
    }
    // Give the BOT with only one viable entrance first choice; a flexible
    // teammate can then cover a second entrance instead of duplicating it.
    for (int room = 1; room <= 3; room++)
        for (int client = 1; client <= MaxClients; client++)
            if (remaining[client] == room)
                g_objectiveNamed[client] = ObjectiveWatch_Select(lanes, g_orderGoal[client], used, g_orderLook[client]);
    bool audit = g_cvDebug.BoolValue && planted && g_cvSingleExposure.BoolValue;
    int oldPairs, oldOverlap, oldSupport;
    if (audit) ObjectiveCover_AuditLinks(oldPairs, oldOverlap, oldSupport);
    if (g_cvSingleExposure.BoolValue)
        for (int client = 1; client <= MaxClients; client++)
            if (g_hasOrder[client] && g_hasLook[client] && !watchesBomb[client]
                && ObjectiveCover_Refine(client, lanes, g_mapProfile, site, true, objective, true))
                StartOrderProgress(client);
    if (audit)
    {
        int pairs, overlap, support;
        char map[32];
        ObjectiveCover_AuditLinks(pairs, overlap, support);
        TacticalMap_GetName(g_mapProfile, map, sizeof(map));
        PrintToServer("CROSSFIRE_MATCHED map=%s site=%d pairs=%d,%d overlap=%d,%d support=%d,%d",
            map, site, oldPairs, pairs, oldOverlap, overlap, oldSupport, support);
    }
    delete lanes;
}

bool AddDust2PostPlantEntrance(const float bomb[3])
{
    if (!g_cvObjectiveWatch.BoolValue || g_mapProfile != 4
        || GetVectorDistance(bomb, g_siteA) > GetVectorDistance(bomb, g_siteB)) return false;
    int start = NavMesh_GetNearestArea(bomb, false, 140.0, false, true, TEAM_ANY);
    if (start < 0) return false;
    ArrayList lanes = ObjectiveWatch_Collect(g_mapProfile, 0, true, bomb);
    ArrayStack holds = new ArrayStack();
    NavMesh_CollectSurroundingAreas(holds, start, 500.0, 24.0, 65.0);
    float best = 99999.0, result[3];
    int budget = 35;
    while (!holds.Empty && budget > 0)
    {
        float point[3], look[3];
        if (!NavMeshArea_GetCenter(holds.Pop(), point)) continue;
        float range = GetVectorDistance(point, bomb);
        if (range < 210.0 || range > 480.0 || FloatAbs(point[2] - bomb[2]) > 75.0
            || range >= best || !StageHullFits(point)) continue;
        if (g_targetCount > 0 && GetVectorDistance(g_targets[0], point) < 155.0) continue;
        budget--;
        int used;
        if (!ObjectiveWatch_Select(lanes, point, used, look)) continue;
        best = range;
        CopyVector(point, result);
    }
    delete lanes;
    delete holds;
    if (best == 99999.0) return false;
    AppendTarget(result);
    return true;
}

void EnsureObjectiveEntrance(const float objective[3], bool planted)
{
    if (!g_cvObjectiveWatch.BoolValue || g_mapProfile < 0 || g_targetCount <= (planted ? 1 : 0)) return;
    int site = GetVectorDistance(objective, g_siteA) <= GetVectorDistance(objective, g_siteB) ? 0 : 1;
    ArrayList lanes = ObjectiveWatch_Collect(g_mapProfile, site, true, objective);
    int first = planted ? 1 : 0;
    for (int slot = first; slot < g_targetCount; slot++)
    {
        if (ObjectiveWatch_Available(lanes, g_targets[slot]) == 0) continue;
        delete lanes;
        return;
    }
    int budget = 36, replace = -1;
    float nearest = 99999.0, selected[3];
    // Existing orders may all contain safe but irrelevant angles. Relocate
    // at most one non-bomb slot, within its original lane and floor.
    for (int slot = first; slot < g_targetCount && budget > 0; slot++)
    {
        int area = NavMesh_GetNearestArea(g_targets[slot], false, 100.0, false, true, TEAM_ANY);
        if (area < 0) continue;
        ArrayStack offsets = new ArrayStack();
        NavMesh_CollectSurroundingAreas(offsets, area, 280.0, 22.0, 38.0);
        while (!offsets.Empty && budget > 0)
        {
            float point[3];
            if (!NavMeshArea_GetCenter(offsets.Pop(), point)) continue;
            float step = GetVectorDistance(point, g_targets[slot]);
            float range = GetVectorDistance(point, objective);
            if (step < 45.0 || step > 240.0 || step >= nearest || FloatAbs(point[2] - g_targets[slot][2]) > 42.0
                || range < 150.0 || range > 790.0 || !StageHullFits(point)) continue;
            bool spaced = true;
            for (int peer = 0; peer < g_targetCount; peer++)
                if (peer != slot && GetVectorDistance(point, g_targets[peer]) < 125.0) { spaced = false; break; }
            if (!spaced) continue;
            budget--;
            if (ObjectiveWatch_Available(lanes, point) == 0) continue;
            nearest = step;
            replace = slot;
            CopyVector(point, selected);
        }
        delete offsets;
    }
    if (replace < 0)
    {
        // If the existing slots are in separate occluded pockets, consider
        // one position connected to the objective itself. Verify the route
        // back to the bomb so a one-way ledge is not chosen for cover.
        int origin = NavMesh_GetNearestArea(objective, false, 150.0, false, true, TEAM_ANY);
        if (origin >= 0 && NativeAvailable("NavMesh_BuildPath") && NativeAvailable("NavMeshArea_GetCostSoFar"))
        {
            ArrayStack positions = new ArrayStack();
            NavMesh_CollectSurroundingAreas(positions, origin, 780.0, 24.0, 55.0);
            int checks = 36;
            while (!positions.Empty && checks > 0)
            {
                int area = positions.Pop();
                float point[3];
                if (!NavMeshArea_GetCenter(area, point)) continue;
                float distance = GetVectorDistance(point, objective);
                if (distance < 180.0 || distance > 650.0 || FloatAbs(point[2] - objective[2]) > 88.0 || !StageHullFits(point)) continue;
                int slot = -1;
                float step = nearest;
                bool spaced = true;
                for (int peer = 0; peer < g_targetCount; peer++)
                {
                    float offset = GetVectorDistance(point, g_targets[peer]);
                    if (offset < 125.0) { spaced = false; break; }
                    if (peer >= first && offset < step) { step = offset; slot = peer; }
                }
                if (!spaced || slot < 0 || step > 540.0) continue;
                checks--;
                if (ObjectiveWatch_Available(lanes, point) == 0) continue;
                int closest;
                if (!NavMesh_BuildPath(area, origin, objective, TMap_TravelCost, 1100, closest, 0.0, 0.0)) continue;
                nearest = step;
                replace = slot;
                CopyVector(point, selected);
            }
            delete positions;
        }
    }
    delete lanes;
    if (replace >= 0) CopyVector(selected, g_targets[replace]);
}

void BuildAround(const float origin[3], int wanted, float minRadius, float maxRadius, bool directional, float dirX, float dirY)
{
    if (wanted <= 0) return;
    CollectCandidates(origin, minRadius, maxRadius);
    float baseAngle = GetRandomFloat(0.0, 360.0);
    float targetRadius = (minRadius + maxRadius) * 0.5;
    for (int slot = 0; slot < wanted && g_targetCount < MAXPLAYERS + 1; slot++)
    {
        float wantedX, wantedY;
        if (directional)
            Rotate2D(dirX, dirY, (float(slot) - float(wanted - 1) * 0.5) * 34.0, wantedX, wantedY);
        else
        {
            float angle = baseAngle + 360.0 * float(slot) / float(wanted);
            wantedX = Cosine(DegToRad(angle));
            wantedY = Sine(DegToRad(angle));
        }
        int best = FindBestCandidate(origin, wantedX, wantedY, targetRadius);
        if (best != -1) AppendTarget(g_candidates[best]);
        else
        {
            float fallback[3];
            fallback[0] = origin[0] + wantedX * targetRadius;
            fallback[1] = origin[1] + wantedY * targetRadius;
            fallback[2] = origin[2];
            AppendProjectedTarget(fallback);
        }
    }
}

// Favor a second angle over a second player on the same firing line when
// constructing post-plant cover. Never move the carrier or the bomb watch.
void SeparatePostPlantCover()
{
    if (!g_cvObjectiveWatch.BoolValue || g_mapProfile < 0) return;
    int site = GetVectorDistance(g_bombPosition, g_siteA) <= GetVectorDistance(g_bombPosition, g_siteB) ? 0 : 1;
    ArrayList lanes = ObjectiveWatch_Collect(g_mapProfile, site, true, g_bombPosition);
    int budget = 96;
    for (int slot = 1; slot < g_targetCount; slot++)
    {
        bool overlaps;
        for (int peer = 0; peer < g_targetCount; peer++)
            if (slot != peer)
            if (GetVectorDistance(g_targets[peer], g_targets[slot]) < 115.0) overlaps = true;
        int currentLinks = CoverLinks(slot, g_targets[slot]);
        if (!overlaps && currentLinks >= 3) continue;
        int currentEntrances = ObjectiveWatch_Available(lanes, g_targets[slot]);
        int area = NavMesh_GetNearestArea(g_targets[slot], false, 110.0, false, true, TEAM_ANY);
        if (area < 0) continue;
        ArrayStack nearby = new ArrayStack();
        NavMesh_CollectSurroundingAreas(nearby, area, 360.0, 24.0, 42.0);
        float best = 99999.0, chosen[3];
        int bestLinks = currentLinks;
        while (!nearby.Empty && budget > 0)
        {
            float point[3];
            if (!NavMeshArea_GetCenter(nearby.Pop(), point) || !StageHullFits(point)) continue;
            float offset = GetVectorDistance(point, g_targets[slot]);
            float bombRange = GetVectorDistance(point, g_bombPosition);
            if (offset < 48.0 || offset > 275.0 || bombRange < 155.0 || bombRange > 790.0
                || FloatAbs(point[2] - g_targets[slot][2]) > 48.0) continue;
            bool clear = true;
            for (int peer = 0; peer < g_targetCount; peer++)
            {
                if (peer == slot) continue;
                float distance = GetVectorDistance(point, g_targets[peer]);
                if (distance < 115.0) { clear = false; break; }
            }
            if (!clear) continue;
            budget--;
            int links = CoverLinks(slot, point);
            if (links < 1 || links < bestLinks || (!overlaps && links == currentLinks)
                || (links == bestLinks && offset >= best)) continue;
            if (currentEntrances > 0 && ObjectiveWatch_Available(lanes, point) < currentEntrances) continue;
            bestLinks = links;
            best = offset;
            CopyVector(point, chosen);
        }
        delete nearby;
        if (best < 99999.0) CopyVector(chosen, g_targets[slot]);
    }
    delete lanes;
}

int CoverLinks(int slot, const float point[3])
{
    int count;
    float eye[3], other[3];
    CopyVector(point, eye);
    eye[2] += 64.0;
    for (int peer = 0; peer < g_targetCount; peer++)
    {
        if (peer == slot) continue;
        float distance = GetVectorDistance(point, g_targets[peer]);
        if (distance < 115.0 || distance > 500.0 || FloatAbs(point[2] - g_targets[peer][2]) > 70.0) continue;
        CopyVector(g_targets[peer], other);
        other[2] += 64.0;
        if (TacticalAngles_ClearExactRay(eye, other)) count++;
    }
    return count;
}

void CollectCandidates(const float origin[3], float minRadius, float maxRadius)
{
    g_candidateCount = 0;
    int startArea = NavMesh_GetNearestArea(origin, false, 1500.0, false, true, TEAM_ANY);
    if (startArea < 0) return;
    ArrayStack areas = new ArrayStack();
    areas.Push(startArea);
    NavMesh_CollectSurroundingAreas(areas, startArea, maxRadius + 400.0, 18.0, 100.0);
    while (!areas.Empty && g_candidateCount < MAX_CANDIDATES)
    {
        int area = areas.Pop();
        ArrayStack spots = new ArrayStack();
        NavMeshArea_GetHidingSpots(spots, area);
        int added;
        while (!spots.Empty && added < 3 && g_candidateCount < MAX_CANDIDATES)
        {
            float position[3];
            NavHidingSpot_GetPosition(spots.Pop(), position);
            if (FloatAbs(position[2] - origin[2]) <= 450.0)
            {
                float distance = Distance2D(origin, position);
                if (distance >= minRadius && distance <= maxRadius) { AddCandidate(position); added++; }
            }
        }
        delete spots;
        if (added == 0)
        {
            float center[3];
            if (NavMeshArea_GetCenter(area, center))
            {
                float distance = Distance2D(origin, center);
                if (distance >= minRadius && distance <= maxRadius) AddCandidate(center);
            }
        }
    }
    delete areas;
}

void AddCandidate(const float position[3])
{
    for (int i = 0; i < g_candidateCount; i++)
        if (Distance2D(g_candidates[i], position) < 72.0) return;
    CopyVector(position, g_candidates[g_candidateCount++]);
}

int FindBestCandidate(const float origin[3], float wantedX, float wantedY, float targetRadius)
{
    int best = -1;
    float bestScore = -999999.0;
    for (int i = 0; i < g_candidateCount; i++)
    {
        float dx = g_candidates[i][0] - origin[0], dy = g_candidates[i][1] - origin[1];
        float distance = SquareRoot(dx * dx + dy * dy);
        if (distance < 1.0) continue;
        float score = ((dx / distance) * wantedX + (dy / distance) * wantedY) * 900.0 - FloatAbs(distance - targetRadius) * 0.35;
        for (int target = 0; target < g_targetCount; target++)
        {
            float separation = Distance2D(g_candidates[i], g_targets[target]);
            if (separation < 140.0) score -= (140.0 - separation) * 12.0;
        }
        if (score > bestScore) { bestScore = score; best = i; }
    }
    return best;
}

void AppendProjectedTarget(const float position[3])
{
    int area = NavMesh_GetNearestArea(position, true, 1200.0, false, true, TEAM_ANY);
    float projected[3];
    if (area >= 0 && NavMeshArea_GetCenter(area, projected)) AppendTarget(projected);
    else AppendTarget(position);
}

void AppendTarget(const float position[3])
{
    if (g_targetCount < MAXPLAYERS + 1) CopyVector(position, g_targets[g_targetCount++]);
}

void FillMissingTargetsAt(int wanted, const float fallback[3])
{
    while (g_targetCount < wanted) AppendProjectedTarget(fallback);
}

TBuyState ClassifyTBuy()
{
    BotEquipmentTier tier = BotEquipment_ClassifyTeam(CS_TEAM_T);
    if (tier == BotEquip_Full) return TBuy_Full;
    if (tier == BotEquip_Force) return TBuy_Force;
    return TBuy_Eco;
}

TAttackPlan ChooseAttackPlan(TBuyState buy)
{
    int rush, split;
    if (buy == TBuy_Full) { rush = g_cvFullRushChance.IntValue; split = g_cvFullSplitChance.IntValue; }
    else if (buy == TBuy_Force) { rush = g_cvForceRushChance.IntValue; split = g_cvForceSplitChance.IntValue; }
    else { rush = g_cvEcoRushChance.IntValue; split = g_cvEcoSplitChance.IntValue; }
    if (rush + split > 100) split = 100 - rush;
    int roll = GetRandomInt(1, 100);
    if (roll <= rush) return TPlan_Rush;
    if (roll <= rush + split) return TPlan_Split;
    return TPlan_Default;
}

bool RefreshGeometry()
{
    if (CountBombTargets() < 2)
    {
        g_geometryReady = false;
        return false;
    }

    int manager = FindEntityByClassname(-1, "cs_player_manager");
    if (manager == -1 || !HasEntProp(manager, Prop_Send, "m_bombsiteCenterA") || !HasEntProp(manager, Prop_Send, "m_bombsiteCenterB")) return false;
    GetEntPropVector(manager, Prop_Send, "m_bombsiteCenterA", g_siteA);
    GetEntPropVector(manager, Prop_Send, "m_bombsiteCenterB", g_siteB);
    g_geometryReady = GetVectorDistance(g_siteA, g_siteB) >= 100.0
        && GetSpawnCenter("info_player_terrorist", g_tSpawn)
        && GetSpawnCenter("info_player_counterterrorist", g_ctSpawn);
    return g_geometryReady;
}

int CountBombTargets()
{
    int count;
    int entity = -1;
    while ((entity = FindEntityByClassname(entity, "func_bomb_target")) != -1)
        count++;
    entity = -1;
    while ((entity = FindEntityByClassname(entity, "info_bomb_target")) != -1)
        count++;
    return count;
}

bool GetSpawnCenter(const char[] classname, float result[3])
{
    result[0] = result[1] = result[2] = 0.0;
    int entity = -1, count;
    while ((entity = FindEntityByClassname(entity, classname)) != -1)
    {
        float origin[3];
        GetEntPropVector(entity, Prop_Send, "m_vecOrigin", origin);
        AddVectors(result, origin, result);
        count++;
    }
    if (count == 0) return false;
    ScaleVector(result, 1.0 / float(count));
    return true;
}

bool NavMeshReady()
{
    return NativeAvailable("NavMesh_Exists") && NativeAvailable("NavMesh_GetNearestArea")
        && NativeAvailable("NavMesh_CollectSurroundingAreas") && NativeAvailable("NavMeshArea_GetCenter")
        && NativeAvailable("NavMeshArea_GetHidingSpots") && NativeAvailable("NavHidingSpot_GetPosition") && NavMesh_Exists();
}

bool NativeAvailable(const char[] name) { return GetFeatureStatus(FeatureType_Native, name) == FeatureStatus_Available; }

int CollectTBots(int clients[MAXPLAYERS + 1])
{
    int count;
    for (int client = 1; client <= MaxClients; client++) if (IsTBot(client)) clients[count++] = client;
    return count;
}

bool IsTBot(int client)
{
    return client >= 1 && client <= MaxClients && IsClientInGame(client) && IsFakeClient(client)
        && IsPlayerAlive(client) && GetClientTeam(client) == CS_TEAM_T;
}

int FindBombCarrier()
{
    // Prefer the player's inventory, which is authoritative even when the
    // weapon entity owner field is in a short hand-off transition.
    for (int client = 1; client <= MaxClients; client++)
        if (IsTBot(client) && GetPlayerWeaponSlot(client, CS_SLOT_C4) != -1)
            return client;

    int entity = -1;
    while ((entity = FindEntityByClassname(entity, "weapon_c4")) != -1)
    {
        int owner = GetEntPropEnt(entity, Prop_Send, "m_hOwnerEntity");
        if (IsTBot(owner)) return owner;
    }
    return 0;
}

int FindLooseC4()
{
    int entity = -1;
    while ((entity = FindEntityByClassname(entity, "weapon_c4")) != -1)
        if (GetEntPropEnt(entity, Prop_Send, "m_hOwnerEntity") <= 0) return entity;
    return -1;
}

void ReleaseOrder(int client, const char[] reason)
{
    if (client < 1 || client > MaxClients || !g_hasOrder[client] || !IsClientInGame(client) || !IsFakeClient(client)) return;
    if (g_phase == TPhase_PostPlant && (StrEqual(reason, "weapon contact") || StrEqual(reason, "hurt") || StrEqual(reason, "combat")))
    {
        g_resumePostPlant[client] = true;
        g_resumePostPlantLook[client] = g_hasLook[client];
    }
    ExperienceSignal("order_release", reason, g_attackA ? 0 : 1, client);
    g_hasOrder[client] = false;
    g_hasLook[client] = false;
    g_combatReleased[client] = true;
    DebugLog("Released %N to native combat AI: %s", client, reason);
}

void ResumeQuietPostPlantGuards()
{
    if (!g_bombPlanted || !NativeAvailable("BotStuff_HasVisibleEnemy")) return;
    float now = GetGameTime();
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!g_resumePostPlant[client] || !IsTBot(client) || g_hasOrder[client]) continue;
        if (BotStuff_HasVisibleEnemy(client))
        {
            g_lastCombatAt[client] = now;
            continue;
        }
        if (now - g_lastCombatAt[client] < 2.5) continue;
        g_resumePostPlant[client] = false;
        g_combatReleased[client] = false;
        g_hasOrder[client] = true;
        g_hasLook[client] = g_resumePostPlantLook[client];
        StartOrderProgress(client);
        ExperienceSignal("postplant_resume", "quiet_after_contact", g_attackA ? 0 : 1, client);
    }
}

int NearestSiteForExperience(int client)
{
    float position[3];
    GetClientAbsOrigin(client, position);
    return Distance2D(position, g_siteA) <= Distance2D(position, g_siteB) ? 0 : 1;
}

void ExperienceSignal(const char[] kind, const char[] detail, int site, int actor)
{
    if (GetFeatureStatus(FeatureType_Native, "BotExperience_RecordSignal") == FeatureStatus_Available)
        BotExperience_RecordSignal(CS_TEAM_T, kind, detail, site, actor);
}

void ClearOrders()
{
    g_routeRetryStageSpent = false;
    for (int client = 1; client <= MaxClients; client++)
    {
        g_hasOrder[client] = false;
        g_hasLook[client] = false;
        g_resumePostPlant[client] = g_resumePostPlantLook[client] = false;
        g_orderArrived[client] = false;
        g_orderStallReported[client] = false;
        g_routeRetryUsed[client] = false;
        g_utilityOrderLane[client] = 0;
        g_fakeBot[client] = false;
        g_routeDriveAt[client] = g_routePausedAt[client] = 0.0;
        g_recoveryDriveAt[client] = 0.0;
        g_recoveryTried[client] = false;
        g_objectiveNamed[client] = false;
    }
    g_recoverySearchAt = 0.0;
}

void StartOrderProgress(int client)
{
    float position[3];
    GetClientAbsOrigin(client, position);
    g_orderLastDistance[client] = GetVectorDistance(position, g_orderGoal[client]);
    g_orderLastProgressAt[client] = GetGameTime();
    g_orderArrived[client] = false;
    g_orderStallReported[client] = false;
    CopyVector(position, g_orderLastPosition[client]);
}

void ObserveOrderProgress()
{
    float now = GetGameTime();
    char phase[20];
    GetPhaseName(g_phase, phase, sizeof(phase));
    int carrier = g_phase == TPhase_AttackStage && g_cvRouteRetry.BoolValue && g_routeRetryMap ? FindBombCarrier() : 0;
    for (int entry = 0; entry <= MaxClients; entry++)
    {
        if (entry > 0 && entry == carrier) continue;
        int client = entry == 0 ? carrier : entry;
        if (!IsTBot(client) || !g_hasOrder[client] || g_combatReleased[client])
            continue;
        float position[3];
        GetClientAbsOrigin(client, position);
        float distance = GetVectorDistance(position, g_orderGoal[client]);
        bool managedPlant = IsManagedPlantApproach(client);
        bool plantApproach = g_cvRouteRetry.BoolValue && g_routeRetryMap && managedPlant;
        // The distance-only test is useful on Overpass's local approaches.
        // Dust II Long A must first run past the upper site to reach its ramp;
        // giving up the ordered goal there can strand the native carrier.
        if (managedPlant && g_mapProfile == 5 && g_cvRouteRecovery.BoolValue && TacticalRecovery_Driving(client, now))
        {
            if (HasStalledPlantApproach(client, distance, now))
            {
                g_plantOrderClient = -client;
                ExperienceSignal("plant_route_handoff", "circling_near_site", g_attackA ? 0 : 1, client);
                DebugLog("T plant route handed to native BOT: %N circling near site", client);
                continue;
            }
        }
        if (g_cvRouteRetry.BoolValue && g_routeRetryMap && (g_phase == TPhase_AttackStage || plantApproach)
            && g_routePausedAt[client] > 0.0 && now - g_routePausedAt[client] <= 0.6)
        {
            g_orderLastProgressAt[client] = now;
            CopyVector(position, g_orderLastPosition[client]);
            g_orderLastDistance[client] = distance;
            continue;
        }
        if (!managedPlant && distance <= 128.0)
        {
            if (!g_orderArrived[client])
                ExperienceSignal("order_arrived", phase, g_attackA ? 0 : 1, client);
            g_orderArrived[client] = true;
            g_orderLastDistance[client] = distance;
            g_orderLastProgressAt[client] = now;
            CopyVector(position, g_orderLastPosition[client]);
            continue;
        }
        if (!managedPlant && g_orderArrived[client] && distance <= 256.0)
            continue; // A settled stage/post-plant position is not a stalled route.
        g_orderArrived[client] = false;
        float displacement = GetVectorDistance(position, g_orderLastPosition[client]);
        if (distance <= g_orderLastDistance[client] - 48.0 || displacement >= 64.0)
        {
            g_orderLastDistance[client] = distance;
            g_orderLastProgressAt[client] = now;
            CopyVector(position, g_orderLastPosition[client]);
            continue;
        }
        if (!g_orderStallReported[client] && now - g_orderLastProgressAt[client] >= 4.0)
        {
            g_orderStallReported[client] = true;
            ExperienceSignal("route_stall", phase, g_attackA ? 0 : 1, client);
        }
        if (plantApproach && g_routeDriveAt[client] > 0.0 && now - g_routeDriveAt[client] <= 0.6
            && now - g_orderLastProgressAt[client] >= 5.0)
        {
            // Negative already means native plant navigation, not missing order.
            // Keep the team commit intact and do not re-issue this target.
            g_plantOrderClient = -client;
            ExperienceSignal("plant_route_handoff", "stalled_approach", g_attackA ? 0 : 1, client);
            DebugLog("T plant route handed to native BOT: %N", client);
            continue;
        }
        if (g_cvRouteRetry.BoolValue && g_routeRetryMap && g_profileStage && g_phase == TPhase_AttackStage
            && !g_attackContact && !g_fakeBot[client] && !g_routeRetryStageSpent && !g_routeRetryUsed[client] && distance > 256.0
            && g_routeDriveAt[client] > 0.0 && now - g_routeDriveAt[client] <= 0.6
            && now - g_orderLastProgressAt[client] >= 5.0)
        {
            g_routeRetryUsed[client] = true;
            if (RetryNamedStage(client, position))
            {
                g_routeRetryStageSpent = true;
                // An order retry isn't movement; don't artificially extend the stage clock.
                g_orderLastDistance[client] = GetVectorDistance(position, g_orderGoal[client]);
                ExperienceSignal("route_retry", "same_lane", g_attackA ? 0 : 1, client);
                DebugLog("T route retry: bot=%N same lane", client);
            }
            else DebugLog("T route retry: bot=%N no safe alternative", client);
        }
        bool oldStageRetry = g_phase == TPhase_AttackStage && g_cvRouteRetry.BoolValue && g_routeRetryMap && g_profileStage;
        if (!g_cvRouteRecovery.BoolValue || !TacticalRecovery_Driving(client, now))
        {
            // Intentional waits do not spend a recovery budget.
            if (g_cvRouteRecovery.BoolValue && !oldStageRetry && !plantApproach)
            {
                g_orderLastProgressAt[client] = now;
                g_orderLastDistance[client] = distance;
                CopyVector(position, g_orderLastPosition[client]);
            }
            continue;
        }
        if (now - g_orderLastProgressAt[client] < 5.0 || (!managedPlant && distance <= 160.0) || g_fakeBot[client]) continue;
        if (managedPlant)
        {
            g_plantOrderClient = -client; // Never move the validated plant point.
            ExperienceSignal("plant_route_handoff", "stalled_approach", g_attackA ? 0 : 1, client);
            continue;
        }
        // The existing three-map opening retry owns this lane if enabled.
        // Do not grant another alternate; a stalled retry now has a handoff.
        if (oldStageRetry && !g_routeRetryUsed[client] && !g_routeRetryStageSpent) continue;
        if (oldStageRetry && g_routeRetryUsed[client] && now - g_orderLastProgressAt[client] < 8.0) continue;
        if (!oldStageRetry && !g_recoveryTried[client] && g_phase != TPhase_RecoverBomb)
        {
            if (now < g_recoverySearchAt) continue;
            g_recoverySearchAt = now + 0.30;
            g_recoveryTried[client] = true;
            float alternate[3];
            if (TacticalRecovery_Find(client, position, alternate))
            {
                CopyVector(alternate, g_orderGoal[client]);
                g_orderLastDistance[client] = GetVectorDistance(position, alternate);
                g_orderLastProgressAt[client] = now;
                CopyVector(position, g_orderLastPosition[client]);
                ExperienceSignal("route_retry", "same_lane", g_attackA ? 0 : 1, client);
                DebugLog("T route retry: bot=%N local same lane", client);
                continue;
            }
        }
        ReleaseOrder(client, "navigation stalled");
    }
}

bool RetryNamedStage(int client, const float position[3])
{
    if (!NativeAvailable("NavMeshArea_GetPlaceCanonical") || !NativeAvailable("NavMesh_BuildPath")
        || !NativeAvailable("NavMeshArea_GetCostSoFar") || !NativeAvailable("NavMesh_WorldToGridX")
        || !NativeAvailable("NavMesh_WorldToGridY") || !NativeAvailable("NavMesh_GetAreasOnGrid")) return false;
    float old[3];
    CopyVector(g_orderGoal[client], old);
    int previous = NavMesh_GetNearestArea(old, false, 100.0, false, true, TEAM_ANY);
    int start = NavMesh_GetNearestArea(position, false, 180.0, false, true, TEAM_ANY);
    if (previous < 0 || start < 0) return false;
    char lane[32], candidateLane[32];
    NavMeshArea_GetPlaceCanonical(previous, lane, sizeof(lane));
    if (!lane[0]) return false;

    ArrayStack areas = new ArrayStack();
    for (int x = NavMesh_WorldToGridX(old[0] - 340.0); x <= NavMesh_WorldToGridX(old[0] + 340.0); x++)
        for (int y = NavMesh_WorldToGridY(old[1] - 340.0); y <= NavMesh_WorldToGridY(old[1] + 340.0); y++)
            NavMesh_GetAreasOnGrid(areas, x, y);
    StringMap seen = new StringMap();
    float best = 999999.0;
    float chosen[3];
    int budget = 6;
    while (!areas.Empty && budget > 0)
    {
        int area = areas.Pop();
        char key[16];
        IntToString(area, key, sizeof(key));
        if (!seen.SetValue(key, 1, false)) continue;
        float point[3];
        if (area == previous || !NavMeshArea_GetCenter(area, point)) continue;
        float step = GetVectorDistance(point, old);
        if (step < 60.0 || step > 340.0 || FloatAbs(point[2] - old[2]) > 55.0
            || GetVectorDistance(position, point) > GetVectorDistance(position, old) + 96.0) continue;
        NavMeshArea_GetPlaceCanonical(area, candidateLane, sizeof(candidateLane));
        if (!StrEqual(lane, candidateLane) || !StageHullFits(point)) continue;
        bool occupied;
        for (int peer = 1; peer <= MaxClients; peer++)
            if (peer != client && g_hasOrder[peer] && GetVectorDistance(point, g_orderGoal[peer]) < 72.0)
            { occupied = true; break; }
        if (occupied || step >= best) continue;
        budget--;
        int closest;
        if (!NavMesh_BuildPath(start, area, point, TMap_TravelCost, 6800, closest, 0.0, 0.0)
            || !NavMesh_BuildPath(area, previous, old, TMap_TravelCost, 1000, closest, 0.0, 0.0)) continue;
        best = step;
        CopyVector(point, chosen);
    }
    delete areas;
    delete seen;
    if (best >= 999999.0) return false;
    CopyVector(chosen, g_orderGoal[client]);
    return true;
}
void ClearCombatReleases() { for (int client = 1; client <= MaxClients; client++) g_combatReleased[client] = false; }
void ResetDirector() { ClearOrders(); g_phase = TPhase_Idle; g_phaseStarted = 0.0; g_nextAttackReviewAt = 0.0; g_targetCount = 0; g_attackContact = false; g_midRotationActive = false; g_profileStage = false; g_plantOrderClient = 0; g_fakeOpening = false; }

void GetOrderProgress(float distanceLimit, int &ready, int &ordered)
{
    ready = 0;
    ordered = 0;
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsTBot(client) || !g_hasOrder[client] || g_combatReleased[client] || (g_fakeOpening && g_phase == TPhase_AttackStage && g_fakeBot[client]))
            continue;
        ordered++;
        float position[3];
        GetClientAbsOrigin(client, position);
        float distance = g_cvCarrierSync.BoolValue ? GetVectorDistance(position, g_orderGoal[client])
            : Distance2D(position, g_orderGoal[client]);
        if (distance <= distanceLimit)
            ready++;
    }
}

bool CarrierReadyForCommit()
{
    if (!g_cvCarrierSync.BoolValue) return true;
    int carrier = FindBombCarrier();
    if (!IsTBot(carrier)) return true; // Never wait for a human to follow a BOT order.
    if (!g_hasOrder[carrier] || g_combatReleased[carrier]) return false;
    float position[3];
    GetClientAbsOrigin(carrier, position);
    return GetVectorDistance(position, g_orderGoal[carrier]) <= 180.0;
}

bool OrdersMeetReadyPercent(float distanceLimit, int requiredPercent)
{
    int ready, ordered;
    GetOrderProgress(distanceLimit, ready, ordered);
    return ordered == 0 || ready * 100 >= ordered * requiredPercent;
}

float Distance2D(const float first[3], const float second[3])
{
    float dx = first[0] - second[0], dy = first[1] - second[1];
    return SquareRoot(dx * dx + dy * dy);
}

void Normalize2D(float &x, float &y)
{
    float length = SquareRoot(x * x + y * y);
    if (length < 1.0) { x = 1.0; y = 0.0; }
    else { x /= length; y /= length; }
}

void Rotate2D(float x, float y, float degrees, float &outX, float &outY)
{
    float radians = DegToRad(degrees);
    outX = x * Cosine(radians) - y * Sine(radians);
    outY = x * Sine(radians) + y * Cosine(radians);
}

void CopyVector(const float source[3], float destination[3])
{
    destination[0] = source[0]; destination[1] = source[1]; destination[2] = source[2];
}

void GetPhaseName(TPhase phase, char[] buffer, int length)
{
    switch (phase) { case TPhase_AttackStage: strcopy(buffer, length, "attack-stage"); case TPhase_AttackCommit: strcopy(buffer, length, "attack-commit"); case TPhase_UrgentPlant: strcopy(buffer, length, "urgent-plant"); case TPhase_PlantCover: strcopy(buffer, length, "plant-cover"); case TPhase_RecoverBomb: strcopy(buffer, length, "recover-c4"); case TPhase_PostPlant: strcopy(buffer, length, "post-plant"); default: strcopy(buffer, length, "idle"); }
}

void GetBuyName(TBuyState buy, char[] buffer, int length)
{
    switch (buy) { case TBuy_Eco: strcopy(buffer, length, "eco"); case TBuy_Force: strcopy(buffer, length, "force"); default: strcopy(buffer, length, "full"); }
}

void GetPlanName(TAttackPlan plan, char[] buffer, int length)
{
    switch (plan) { case TPlan_Rush: strcopy(buffer, length, "rush"); case TPlan_Split: strcopy(buffer, length, "split"); default: strcopy(buffer, length, "default"); }
}

void DebugLog(const char[] format, any ...)
{
    if (!g_cvDebug.BoolValue) return;
    char message[256];
    VFormat(message, sizeof(message), format, 2);
    LogMessage("[T Tactics] %s", message);
}
