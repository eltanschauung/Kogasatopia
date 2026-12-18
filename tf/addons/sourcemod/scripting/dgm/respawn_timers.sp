// Timer ownership belongs to a client session, not a reusable player slot.
// Clear ownership before calling engine natives: respawning fires hooks synchronously.
int g_iRespawnScheduledTeam[MAXPLAYERS + 1];

#define DGM_FIXED_RESPAWN_SECONDS 4.0
#define DGM_OBS_DEATHCAM 1
float g_flFixedRespawnAt[MAXPLAYERS + 1];
int g_iFixedPanelMode[MAXPLAYERS + 1];
int g_iFixedTargetRef[MAXPLAYERS + 1];
int g_iFixedResourceRef = INVALID_ENT_REFERENCE;

void DGM_HookRespawnResource()
{
    int resource = GetPlayerResourceEntity();
    if (resource <= 0 || EntRefToEntIndex(g_iFixedResourceRef) == resource)
        return;
    if (SDKHookEx(resource, SDKHook_ThinkPost, DGM_UpdateFixedRespawnHud))
        g_iFixedResourceRef = EntIndexToEntRef(resource);
}

// CTFPlayerResource replaces the entire array every 0.1 s. Publish the same
// absolute deadline used by the timer after each update, only for our deaths.
public void DGM_UpdateFixedRespawnHud(int resource)
{
    if (g_cvInstantRespawn.IntValue != 1) return;
    for (int client = 1; client <= MaxClients; client++)
    {
        if (g_flFixedRespawnAt[client] <= 0.0 || !IsClientInGame(client)
            || IsPlayerAlive(client) || GetClientTeam(client) != g_iRespawnScheduledTeam[client])
            continue;

        SetEntPropFloat(resource, Prop_Send, "m_flNextRespawnTime", g_flFixedRespawnAt[client], client);
        int mode = GetEntProp(client, Prop_Send, "m_iObserverMode");
        if (mode > DGM_OBS_DEATHCAM || g_iFixedPanelMode[client] == mode)
            continue;

        // TF2 hides specgui on entering deathcam. A killer target would also
        // start freezecam at 2 s, suppressing the reinforcements label.
        int target = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
        if (target > 0 && target != client)
        {
            g_iFixedTargetRef[client] = EntIndexToEntRef(target);
            SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", -1);
        }
        ShowVGUIPanel(client, "specgui");
        g_iFixedPanelMode[client] = mode;
    }
}

void DGM_ClearFixedRespawn(int client, bool restoreTarget = true)
{
    if (g_flFixedRespawnAt[client] <= 0.0) return;
    g_flFixedRespawnAt[client] = 0.0;
    if (g_iFixedPanelMode[client] < 0) return;
    g_iFixedPanelMode[client] = -1;
    int target = EntRefToEntIndex(g_iFixedTargetRef[client]);
    g_iFixedTargetRef[client] = INVALID_ENT_REFERENCE;
    if (!IsClientInGame(client) || IsClientInKickQueue(client)
        || GetEntProp(client, Prop_Send, "m_iObserverMode") > DGM_OBS_DEATHCAM)
        return;

    ShowVGUIPanel(client, "specgui", null, false);
    if (restoreTarget && target > 0 && !IsPlayerAlive(client) && GetClientTeam(client) == g_iRespawnScheduledTeam[client]
        && GetEntPropEnt(client, Prop_Send, "m_hObserverTarget") == -1)
        SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", target);
}

bool DGM_HasInstantRespawnImmunity(int client)
{
    return !g_cvInstantRespawn.BoolValue && g_cvHeavyInstantRespawnImmunity.BoolValue
        && Client_IsInGame(client)
        && TF2Classes_GetCurrentOrDesired(client) == TFClass_Heavy;
}

void DGM_StartRespawnReminderTimer(int client)
{
    DGM_ClearRespawnReminderTimer(client);
    if (!Client_IsInGame(client)
        || (!g_cvPopulationRespawns.BoolValue && !g_cvHalveRespawnWaves.BoolValue))
    {
        return;
    }

    g_hRespawnReminderTimers[client] = CreateTimer(
        DGM_RESPAWN_REMINDER_INTERVAL,
        Timer_RespawnReminder,
        GetClientSerial(client),
        TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_RespawnReminder(Handle timer, int serial)
{
    int client = GetClientFromSerial(serial);
    if (client == 0 || g_hRespawnReminderTimers[client] != timer)
    {
        return Plugin_Stop;
    }

    if ((!g_cvPopulationRespawns.BoolValue && !g_cvHalveRespawnWaves.BoolValue)
        || !IsClientInGame(client)
        || g_InternalOverride || DGM_AreRespawnTimesForcedOn())
    {
        g_hRespawnReminderTimers[client] = null;
        return Plugin_Stop;
    }

    // Keep the reminder timer alive for mode-off, but do not claim waves are
    // halved while the explicit instant-respawn override owns spawning.
    if (g_cvInstantRespawn.BoolValue) return Plugin_Continue;

    if (g_cvHalveRespawnWaves.BoolValue)
        CPrintToChat(client, "Respawn times are halved; use {gold}sm_respawn{default} to toggle.");
    else
        CPrintToChat(client,
            "You currently have respawn times disabled. Use {gold}sm_respawn{default} to toggle back.");
    return Plugin_Continue;
}

void DGM_ClearRespawnReminderTimer(int client)
{
    if (client <= 0 || client > MaxClients)
    {
        return;
    }

    Handle timer = g_hRespawnReminderTimers[client];
    g_hRespawnReminderTimers[client] = null;
    delete timer;
}

void DGM_ClearAllRespawnReminderTimers()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        DGM_ClearRespawnReminderTimer(client);
    }
}

void DGM_ResetRespawnReminderTimerHandles()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        g_hRespawnReminderTimers[client] = null;
    }
}

int DGM_RespawnDeadClients()
{
    if (g_cvInstantRespawn.BoolValue) return 0;
    int respawned = 0;
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!Client_IsInGame(client) || IsPlayerAlive(client)
            || GetClientTeam(client) <= view_as<int>(TFTeam_Spectator)
            || DGM_HasInstantRespawnImmunity(client))
        {
            continue;
        }

        DGM_ClearRespawnTimer(client);
        TF2_RespawnPlayer(client);
        respawned++;
    }
    return respawned;
}

void DGM_ClearRespawnTimer(int client)
{
    if (client <= 0 || client > MaxClients)
    {
        return;
    }

    DGM_ClearFixedRespawn(client);
    Handle timer = g_hRespawnTimers[client];
    g_hRespawnTimers[client] = null;
    g_iRespawnScheduledTeam[client] = 0;
    delete timer;
}

// Policy changes below the fixed override must not cancel its countdowns.
void DGM_ClearAllRespawnTimers(bool includeFixed = false)
{
    for (int client = 1; client <= MaxClients; client++)
    {
        if (includeFixed || g_flFixedRespawnAt[client] <= 0.0)
            DGM_ClearRespawnTimer(client);
    }
}

void DGM_ResetRespawnTimerHandles()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        g_flFixedRespawnAt[client] = 0.0;
        g_iFixedPanelMode[client] = -1;
        g_iFixedTargetRef[client] = INVALID_ENT_REFERENCE;
        g_hRespawnTimers[client] = null;
        g_iRespawnScheduledTeam[client] = 0;
    }
}

void DGM_ScheduleRespawnTimer(int client, float delay)
{
    DGM_ClearRespawnTimer(client);
    if (!Client_IsInGame(client) || GetClientTeam(client) <= view_as<int>(TFTeam_Spectator))
    {
        return;
    }

    // Also rejects NaN. ConVars are bounded, but this helper has other callers.
    if (!(delay >= 0.0))
    {
        delay = 0.0;
    }

    g_iRespawnScheduledTeam[client] = GetClientTeam(client);
    g_hRespawnTimers[client] = CreateTimer(
        delay, Timer_RespawnClient, GetClientSerial(client), TIMER_FLAG_NO_MAPCHANGE);
}

public void DGM_Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    if (g_cvInstantRespawn.BoolValue && (event.GetInt("death_flags") & TF_DEATHFLAG_DEADRINGER)) return;
    int client = GetClientOfUserId(event.GetInt("userid"));
    // The engine has not yet updated m_flDeathTime in this pre-hook.
    DGM_ScheduleDeathRespawn(client, GetGameTime());
}

void DGM_ScheduleDeathRespawn(int client, float diedAt)
{
    if (!Client_IsInGame(client))
    {
        return;
    }
    DGM_ClearRespawnTimer(client);

    if (g_cvInstantRespawn.BoolValue)
    {
        RoundState state = GameRules_GetRoundState();
        if (GetClientTeam(client) <= view_as<int>(TFTeam_Spectator)
            || state == RoundState_TeamWin || state == RoundState_GameOver)
            return;
        if (g_cvInstantRespawn.IntValue == 2)
        {
            // Leave the death callback before forcing a spawn, without taking over the HUD.
            DGM_ScheduleRespawnTimer(client, 0.0);
            return;
        }
        float deadline = diedAt + DGM_FIXED_RESPAWN_SECONDS;
        DGM_HookRespawnResource();
        DGM_ScheduleRespawnTimer(client, deadline - GetGameTime());
        g_flFixedRespawnAt[client] = deadline;
        return;
    }

    if (DGM_ShouldDisableInstantRespawn() || g_InternalOverride || DGM_NativeWavesActive())
    {
        return;
    }

    if (DGM_HasInstantRespawnImmunity(client))
    {
        return;
    }

    float baseRespawn = g_cvRespawnTime.FloatValue;
    if (FloatCompare(baseRespawn, DGM_RESPAWN_DISABLED_TIME) == 0)
    {
        return;
    }

    float overrideTime = g_cvTimeOverride.FloatValue;
    if (overrideTime > 0.0)
    {
        DGM_ScheduleRespawnTimer(client, overrideTime);
        return;
    }

    float delay = baseRespawn;
    int team = GetClientTeam(client);
    float redTime = g_cvRedTime.FloatValue;
    float bluTime = g_cvBluTime.FloatValue;
    if (redTime != bluTime)
    {
        if (team == 2)
        {
            delay = redTime;
        }
        else if (team == 3)
        {
            delay = bluTime;
        }
    }
    DGM_ScheduleRespawnTimer(client, delay);
}

public Action Timer_RespawnClient(Handle timer, int serial)
{
    int client = GetClientFromSerial(serial);
    if (client == 0 || g_hRespawnTimers[client] != timer)
    {
        return Plugin_Stop;
    }

    int expectedTeam = g_iRespawnScheduledTeam[client];
    DGM_ClearFixedRespawn(client, false);
    g_hRespawnTimers[client] = null;
    g_iRespawnScheduledTeam[client] = 0;

    // Settings and team membership can change while the timer is queued.
    if (!Client_IsInGame(client)) return Plugin_Stop;
    if (!g_cvInstantRespawn.BoolValue && (g_InternalOverride
        || DGM_AreRespawnTimesForcedOn() || DGM_ShouldDisableInstantRespawn()
        || DGM_NativeWavesActive()
        || DGM_HasInstantRespawnImmunity(client)))
    {
        return Plugin_Stop;
    }

    if (!IsPlayerAlive(client) && expectedTeam > 1 && GetClientTeam(client) == expectedTeam)
    {
        TF2_RespawnPlayer(client);
    }
    return Plugin_Stop;
}

public void DGM_ConVarChangeInstantRespawn(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (StrEqual(oldValue, newValue)) return;
    DGM_ClearAllRespawnTimers(true);
    DGM_NativeWavesSync();
    DGM_RefreshRespawnVisualState();
    DGM_ReconcileDeadClients();
}

void DGM_ReconcileDeadClients()
{
    for (int client = 1; client <= MaxClients; client++)
        if (Client_IsInGame(client) && !IsPlayerAlive(client)
            && GetClientTeam(client) > view_as<int>(TFTeam_Spectator))
        {
            float death = GetEntPropFloat(client, Prop_Send, "m_flDeathTime");
            if (g_cvInstantRespawn.IntValue == 1 && (death <= 0.0 || death > GetGameTime()))
                continue;
            DGM_ScheduleDeathRespawn(client, death);
        }
}
