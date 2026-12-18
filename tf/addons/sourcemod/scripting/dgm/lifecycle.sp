void DGM_OnPluginStart()
{

    // The respawn time
    g_cvRespawnTime = CreateConVar("respawn_time", "3.0", "Respawn time length", _, true, 0.0, true, 30.0);
    g_cvInstantRespawn = CreateConVar("instant_respawn", "0",
        "Respawn override: 0 = configured policies, 1 = four seconds with HUD, 2 = instant.",
        _, true, 0.0, true, 2.0);
    // SourceMod can reuse the previous version's bounded ConVar on reload.
    g_cvInstantRespawn.SetBounds(ConVarBound_Upper, true, 2.0);
    g_cvInstantRespawn.AddChangeHook(DGM_ConVarChangeInstantRespawn);
    g_flDgmConfiguredRespawnTime = g_cvRespawnTime.FloatValue;
    g_cvPopulationRespawns = CreateConVar("dgm_population_respawns", "1", "Allow playercount changes to adjust respawn times.", _, true, 0.0, true, 1.0);
    g_cvHalveRespawnWaves = CreateConVar("dgm_halve_respawn_waves", "1",
        "Halve TF2's calculated respawn waves when reduced respawns are requested; preserve death/freezecam.",
        _, true, 0.0, true, 1.0);
    g_cvHalveRespawnWaves.AddChangeHook(DGM_ConVarChangeNativeWaves);
    g_cvLowPopThreshold = CreateConVar("dgm_lowpop_threshhold", "10", "Connected human count below which respawn times are disabled.", _, true, 0.0, true, 100.0);
    g_cvHeavyInstantRespawnImmunity = CreateConVar(
        "dgm_heavy_instant_respawn_immunity",
        "0",
        "If enabled, Heavies use TF2's normal respawn waves instead of DGM instant respawns.",
        _,
        true,
        0.0,
        true,
        1.0
    );
    // See description
    g_cvThreshold = CreateConVar("sm_highpop_threshhold", "18.0", "Threshhold for executing the highpop config", _, true, 0.0, true, 100.0);
    g_cvPopulationConfigs = CreateConVar("sm_dgm_population_configs", "0", "Enable DGM lowpop/highpop config execution.", _, true, 0.0, true, 1.0);
    // For micromanagement, if this convar isn't 0, it'll use the given time
    g_cvTimeOverride = CreateConVar("respawn_otime", "0", "Override respawn time with this", _, true, 0.0, true, 30.0);
    // Respawn times for individual teams (beta)
    g_cvRedTime = CreateConVar("respawn_redtime", "3.0", "Red respawn time length", _, true, 0.0, true, 16.0);
    g_cvBluTime = CreateConVar("respawn_blutime", "3.0", "Blu respawn time length", _, true, 0.0, true, 16.0);
    // Auto add time to king of the hill timers?
    g_cvAutoAddTime = CreateConVar("sm_autoaddtime", "300", "Automatically extend koth times? > 0 for the time in seconds");
    g_cvSetupUberMultiplier = CreateConVar("sm_tf2_setup_uber_multiplier", "12.0", "Setup-time Medigun UberCharge multiplier. Stock TF2 is 3.0.", _, true, 0.0, true, 64.0);
    g_cvSetupConstructionMultiplier = CreateConVar(
        "dgm_setup_construction_multiplier",
        "5.0",
        "Construction multiplier during setup. 0.0 or 1.0 disables the override.",
        _,
        true,
        0.0,
        true,
        64.0
    );
    g_cvUpgradeMetalPerHit = CreateConVar(
        "dgm_upgrade_metal_per_hit",
        "200",
        "Desired metal applied per wrench upgrade hit during setup; odd values round down.",
        _,
        true,
        0.0,
        true,
        1000.0
    );
    g_cvTfObjUpgradePerHit = FindConVar("tf_obj_upgrade_per_hit");
    if (g_cvTfObjUpgradePerHit == null)
    {
        SetFailState("Failed to find tf_obj_upgrade_per_hit.");
    }
    HookConVarChange(g_cvUpgradeMetalPerHit, ConVarChange_UpgradeMetalPerHit);
    // Always respawn red team on control point capture in asymmetrical gamemodes?
    g_cvAsymCapRespawn = CreateConVar("respawn_red_on_cap", "0", "Override respawn times", _, true, 0.0, true, 1.0);
    // Change the setup time to this in asymmetrical gamemodes
    g_cvSetSetupTime = CreateConVar("sm_setuptime", "40", "Set setup time to X - 0 to disable management - only enable this per-map or in gamemode configs", _, true, 0.0, true,60.0);
    g_cvNoEngineerSetupReduction = CreateConVar("sm_noengi_setup_reduction", "30.0", "Setup time to apply when no RED Engineers are detected. 0 disables this reduction.", _, true, 0.0, true, 60.0);
    // Stores the executed gamemode
    g_cvGameMode = CreateConVar("sm_gamemode", "unknown", "Stores the executed gamemode", FCVAR_NONE);
    // Hook the value of mp_disable_respawn_times
    g_cvMpDisableRespawnTimes = FindConVar("mp_disable_respawn_times");
    HookConVarChange(g_cvRespawnTime, ConVarChange_RespawnSetting);
    HookConVarChange(g_cvTimeOverride, ConVarChange_RespawnSetting);
    HookConVarChange(g_cvRedTime, ConVarChange_RespawnSetting);
    HookConVarChange(g_cvBluTime, ConVarChange_RespawnSetting);
    HookConVarChange(g_cvSetupUberMultiplier, ConVarChange_SetupUberMultiplier);

    HookEvent("player_death", DGM_Event_PlayerDeath, EventHookMode_Pre);
    HookEvent("player_spawn", DGM_Event_PlayerSpawn, EventHookMode_Post);
    HookEvent("teamplay_setup_finished", DGM_Event_SetupFinished);
    HookEvent("teamplay_round_win", DGM_Event_RoundWin, EventHookMode_Pre);
    HookEvent("teamplay_point_captured", DGM_Event_PointCaptured, EventHookMode_Post);
    HookEvent("player_team", DGM_Event_PlayerTeam, EventHookMode_Post);
    HookEvent("player_changeclass", DGM_Event_PlayerChangeClass, EventHookMode_Post);

	RegAdminCmd("sm_respawn", Command_RespawnToggle, ADMFLAG_KICK, "Toggles respawn times");
	RegAdminCmd("sm_instant_respawn", Command_InstantRespawnToggle, ADMFLAG_KICK, "Toggle four-second respawns.");
	RegAdminCmd("sm_instant_respawns", Command_InstantRespawnToggle, ADMFLAG_KICK, "Toggle four-second respawns.");
	RegAdminCmd("sm_instant", Command_InstantRespawnToggle, ADMFLAG_KICK, "Toggle four-second respawns.");
	RegAdminCmd("sm_noset", Command_ResetSetup, ADMFLAG_KICK, "Set round setup time to 10 seconds");
	RegAdminCmd("sm_extend", Command_ExtendTimer, ADMFLAG_KICK, "sm_extend <seconds> - Set round timer time");
	RegAdminCmd("sm_settime", Command_ExtendTimer, ADMFLAG_KICK, "sm_settime [seconds] - Show or set round timer time");
	RegAdminCmd("sm_addtime", Command_AddTimer, ADMFLAG_KICK, "sm_addtime <seconds> - Add to the round timer");

    g_cHostname = FindConVar("hostname");
    RegConsoleCmd("sm_st", Command_Stats, "Show player count, map and hostname");
    RegConsoleCmd("sm_objectiveleader", Command_ObjectiveLeader, "Show which team leads by objective ownership");
    RegConsoleCmd("sm_cpleader", Command_ObjectiveLeader, "Show which team leads by control-point ownership");
    RegConsoleCmd("sm_manual", Command_CvarHelp, "Displays information about plugin ConVars.");

    DGM_InitializeConstructionMultiplierDetour();
    DGM_NativeWavesInitialize();
    DGM_RefreshRespawnVisualState();
}

void DGM_OnPluginEnd()
{
    DGM_NativeWavesShutdown();
    DGM_RestoreSetupUpgradeMetal();
    g_bSetupConstructionMultiplierActive = false;

    if (g_hConstructionMultiplierDetour != null)
    {
        g_hConstructionMultiplierDetour.Disable(
            Hook_Pre,
            DGM_GetConstructionMultiplierPre
        );
        delete g_hConstructionMultiplierDetour;
    }
    DGM_ClearAllRespawnTimers(true);
    DGM_ClearAllRespawnReminderTimers();

    if (g_cvMpDisableRespawnTimes != null)
    {
        SetConVarBool(g_cvMpDisableRespawnTimes, !g_cvHalveRespawnWaves.BoolValue);
    }

    delete g_hSetupTeamRatioReadyForward;
}

void DGM_OnMapStart()
{
    // Admin/previous-mode settings must not leak into the next map before configs execute.
    if (!g_bDgmPreserveInitialMapSettings)
    {
        g_flDgmConfiguredRespawnTime = DGM_RESPAWN_DISABLED_TIME;
        g_cvRespawnTime.SetFloat(DGM_RESPAWN_DISABLED_TIME);
        g_cvTimeOverride.RestoreDefault();
    }
    g_bDgmPreserveInitialMapSettings = false;
    g_InternalOverride = DGM_AreRespawnTimesForcedOn();
    DGM_NativeWavesOnMapStart();
    DGM_RestoreSetupUpgradeMetal();
    g_bGameRulesReady = false;
    // NO_MAPCHANGE timers are closed by SourceMod during transitions; clear local handles.
    g_hNoEngineerSetupReductionTimer = INVALID_HANDLE;
    DGM_ClearSetupStartTimer();
    g_hSetupStateTimer = INVALID_HANDLE;
    DGM_ResetRespawnTimerHandles();
    DGM_ResetRespawnReminderTimerHandles();
    DGM_ResetCaptureIntervalStats(0);

    g_bSetupActive = false;
    g_bSetupConstructionMultiplierActive = false;
    g_bNoEngineerSetupReduced = false;
    g_bRespawnAdminTouchedThisMap = false;
    g_bSetupTeamRatioForwardFired = false;
    g_iSetupFalseChecks = 0;
    DGM_RefreshRespawnVisualState();
    DGM_UpdateSetupState();
}

void DGM_OnMapEnd()
{
    DGM_NativeWavesRestore();
    DGM_NativeWavesInvalidateMap();
    DGM_RestoreSetupUpgradeMetal();
    g_bGameRulesReady = false;
    g_bSetupConstructionMultiplierActive = false;
    // NO_MAPCHANGE timers are closed by SourceMod during transitions; clear local handles.
    g_hNoEngineerSetupReductionTimer = INVALID_HANDLE;
    DGM_ClearSetupStartTimer();
    g_hSetupStateTimer = INVALID_HANDLE;
    DGM_ClearAllRespawnTimers(true);
    DGM_ResetRespawnReminderTimerHandles();
}

public void ConVarChange_RespawnSetting(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (convar == g_cvRespawnTime && !StrEqual(oldValue, newValue))
    {
        if (!g_bDgmSettingRespawnState && !g_bRespawnAdminTouchedThisMap)
            g_flDgmConfiguredRespawnTime = convar.FloatValue;
        g_InternalOverride = DGM_AreRespawnTimesForcedOn();
        DGM_ClearAllRespawnTimers();
        DGM_NativeWavesSync();
        if (!g_cvHalveRespawnWaves.BoolValue)
            DGM_RespawnDeadClients();
    }
}

public void ConVarChange_UpgradeMetalPerHit(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (g_bSetupConstructionMultiplierActive)
    {
        DGM_SetSetupUpgradeMetalActive(true);
    }
}

public void ConVarChange_SetupUberMultiplier(ConVar convar, const char[] oldValue, const char[] newValue)
{
    DGM_ApplySetupUberMultiplier();
}

public Action Timer_SetupStateMonitor(Handle timer)
{
    DGM_CheckSetupTeamRatioForward();

    if (DGM_IsSetupBhopActive())
    {
        g_iSetupFalseChecks = 0;
        return Plugin_Continue;
    }

    g_iSetupFalseChecks++;

    if (g_iSetupFalseChecks >= DGM_SETUP_FALSE_CONFIRM_MAX)
    {
        g_hSetupStateTimer = INVALID_HANDLE;
        DGM_SetSetupActive(false);
        return Plugin_Stop;
    }

    return Plugin_Continue;
}

// We can be sure entities are loaded by this point
void DGM_OnConfigsExecuted()
{
    g_bGameRulesReady = true;
    DetectGameMode();
    if (g_cvInstantRespawn.BoolValue)
        DGM_ReconcileDeadClients();
    g_InternalOverride = DGM_AreRespawnTimesForcedOn();
    g_bRoundStartedOnce = false;
    g_iDgmRoundStartTimestamp = 0;
    g_iLastRoundDuration = 0;
    DGM_ResetCaptureIntervalStats(0);
    DGM_ApplySetupUberMultiplier();
    RequestFrame(DGM_FrameUpdateSetupState);
    DGM_QueueSetupStartCheck();
    DGM_NativeWavesQueueApply();
}

public void DGM_FrameUpdateSetupState(any data)
{
    DGM_UpdateSetupState();
}

// Fires when a control point is captured
public void DGM_Event_PointCaptured(Event event, const char[] name, bool dontBroadcast)
{
    DGM_RecordCaptureInterval(event);

    if (DGM_ShouldDisableInstantRespawn())
    {
        return;
    }

    //This stuff is mostly WIP for dynamic changes on maps in the future
	// For now, all of these  features are from asymmetrical gamemode types
	if (!g_bSymmetrical)
	{
		g_PointCaptures++;
		if (g_PointCaptures >= 3)
		{
            DGM_SetRespawnTimesEnabled(true);
		}
		// Asymmetrical: respawn all dead RED players
		if (GetConVarBool(g_cvAsymCapRespawn) && !g_cvInstantRespawn.BoolValue)
		{
			for (int i = 1; i <= MaxClients; i++)
				if (IsClientInGame(i) && GetClientTeam(i) == 2 && !IsPlayerAlive(i))
                {
                    if (DGM_HasInstantRespawnImmunity(i))
                    {
                        continue;
                    }

                    DGM_ClearRespawnTimer(i);
					TF2_RespawnPlayer(i);
                }
		}
		return;
	}
}

void DGM_OnClientPutInServer(int client)
{
    if (!IsFakeClient(client))
    {
        RequestFrame(DGM_AdjustRespawnByPlayerCount);
        RequestFrame(DGM_FrameCheckSetupTeamRatio);
    }

    if (g_bRoundStartedOnce)
    {
        RequestFrame(AdjustByPlayerCount);
    }
}

public void DGM_Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    DGM_ClearRespawnTimer(GetClientOfUserId(event.GetInt("userid")));
    DGM_QueueNoEngineerSetupReductionCheck();
    RequestFrame(DGM_FrameCheckSetupTeamRatio);
}

public void DGM_Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    DGM_ClearRespawnTimer(GetClientOfUserId(event.GetInt("userid")));
}

public void DGM_Event_PlayerChangeClass(Event event, const char[] name, bool dontBroadcast)
{
    DGM_QueueNoEngineerSetupReductionCheck();
}

void DGM_OnClientDisconnect(int client)
{
    DGM_ClearRespawnTimer(client);
    DGM_ClearRespawnReminderTimer(client);

    if (!IsFakeClient(client))
    {
        RequestFrame(DGM_AdjustRespawnByPlayerCount);
        RequestFrame(DGM_FrameCheckSetupTeamRatio);
    }

    if (g_bRoundStartedOnce)
    {
        RequestFrame(AdjustByPlayerCount);
    }
}

// This command lets me see everything this plugin is doing at a given moment among other things
