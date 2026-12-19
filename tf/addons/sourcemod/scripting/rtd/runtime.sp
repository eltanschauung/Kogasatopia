// Full RTD owns these hooks only while selected for the current map. The
// optional bridge owns automatic forwards, which SourceMod cannot unregister
// individually. Keeping it under plugins/disabled prevents automatic loading.
#define RTD_FULL_EVENTS_PLUGIN "disabled/rtd_full_events.smx"
Handle g_hFullBridgeLoadTimer;

// Keep shared hooks active until the last interested player leaves. A
// resupply may emit its sound after the Frozen perk has already ended.
ClientFlags g_RtdDamageUsers;
ClientFlags g_RtdSoundUsers;
bool g_RtdDamageHooked;
bool g_RtdSoundHooked;
bool g_RtdReleasePending;

public int Native_GetRuntimeOwner(Handle plugin, int params)
{
	return view_as<int>(GetMyHandle());
}

void InitFireworkRuntime()
{
	Perk firework = g_hPerkContainer.Get("firework");
	if (firework == null)
		return;
	Firework_Init(firework);
	char sample[PLATFORM_MAX_PATH];
	firework.GetSound(sample, sizeof(sample));
	if (sample[0])
		PrecacheSound(sample);
}

bool ReplyIfFullRtdDisabled(int client)
{
	if (!g_bFireworkOnly)
		return false;
	ReplyToCommand(client, "[RTD] RTD is disabled; !firework is still available.");
	return true;
}

void WatchRtdCooldown(int client)
{
	if (!g_bFullRuntimeActive && !g_bFireworkOnly)
		return;
	g_bRtdCooldownPending[client] = true;
	if (g_hRtdCooldownHudTimer == null)
		g_hRtdCooldownHudTimer = CreateTimer(1.0, Timer_RtdCooldownHud, _, TIMER_REPEAT);
}

void HookFullRtdClient(int client)
{
	if (!g_bFullClientHooked[client])
	{
		SDKHook(client, SDKHook_GetMaxHealth, OnGetMaxHealth);
		g_bFullClientHooked[client] = true;
	}
}

void UnhookFullRtdClient(int client)
{
	if (g_bFullClientHooked[client])
	{
		SDKUnhook(client, SDKHook_GetMaxHealth, OnGetMaxHealth);
		g_bFullClientHooked[client] = false;
	}
}

void StartFullRtdRuntime()
{
	if (g_bFullRuntimeActive || g_bFireworkOnly)
		return;
	g_bFullRuntimeActive = true;
	HookEvent("player_death", Event_PlayerDeath);
	HookEvent("player_changeclass", Event_ClassChange);
	HookEvent("teamplay_round_active", Event_RoundActive);
	HookEvent("post_inventory_application", Event_Resupply);
	HookEvent("player_chargedeployed", Event_UberchargeDeployed);
	HookEvent("player_team", Event_PlayerTeam);
	HookEvent("teamplay_round_start", Event_RoundStart);
	HookEvent("arena_round_start", Event_RoundStart);
	HookEvent("mvm_begin_wave", Event_RoundStart);
	AddCommandListener(Listener_Say, "say");
	AddCommandListener(Listener_Say, "say_team");
	AddCommandListener(Listener_Voice, "voicemenu");
	Storage_Precache();
	Stocks_OnMapStart();
	PrecachePerkSounds();
	Events.Init();
	InitPerks();
	for (int client = 1; client <= MaxClients; client++)
		if (IsClientInGame(client))
			HookFullRtdClient(client);
	ServerCommand("sm plugins load " ... RTD_FULL_EVENTS_PLUGIN);
	// Console-buffer execution is deferred/reentrant in some map transitions.
	g_hFullBridgeLoadTimer = CreateTimer(0.1, Timer_VerifyFullRtdBridge, _, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_VerifyFullRtdBridge(Handle timer)
{
	if (timer != g_hFullBridgeLoadTimer)
		return Plugin_Stop;
	g_hFullBridgeLoadTimer = null;
	if (g_bFullRuntimeActive)
	{
		Handle bridge = FindPluginByFile(RTD_FULL_EVENTS_PLUGIN);
		if (bridge == null || GetPluginStatus(bridge) != Plugin_Running)
			SetFailState("Full RTD requires plugins/" ... RTD_FULL_EVENTS_PLUGIN);
	}
	return Plugin_Stop;
}

void StopFullRtdRuntime(RTDRemoveReason reason)
{
	if (!g_bFullRuntimeActive)
		return;
	// A queued unload may run after this function returns; block its forwards
	// before releasing any event/homing state. No ServerExecute in OnPluginEnd.
	g_bFullRuntimeActive = false;
	delete g_hFullBridgeLoadTimer;
	ResetAllClients(reason, .bForce=false);
	ServerCommand("sm plugins unload " ... RTD_FULL_EVENTS_PLUGIN);
	RemoveCommandListener(Listener_Say, "say");
	RemoveCommandListener(Listener_Say, "say_team");
	RemoveCommandListener(Listener_Voice, "voicemenu");
	g_RtdDamageUsers.Reset();
	g_RtdSoundUsers.Reset();
	g_eMuteNextResupply.Reset();
	g_bLuckySandvichCrit.Reset();
	ReleaseIdleRtdHooks(0);
	UnhookEvent("player_death", Event_PlayerDeath);
	UnhookEvent("player_changeclass", Event_ClassChange);
	UnhookEvent("teamplay_round_active", Event_RoundActive);
	UnhookEvent("post_inventory_application", Event_Resupply);
	UnhookEvent("player_chargedeployed", Event_UberchargeDeployed);
	UnhookEvent("player_team", Event_PlayerTeam);
	UnhookEvent("teamplay_round_start", Event_RoundStart);
	UnhookEvent("arena_round_start", Event_RoundStart);
	UnhookEvent("mvm_begin_wave", Event_RoundStart);
	UnhookEvent("teamplay_round_start", Event_Homing_RoundStart);
	for (int client = 1; client <= MaxClients; client++)
		UnhookFullRtdClient(client);
	Events.Cleanup();
	delete g_hHoming;
	g_iActiveEntitySpawnedSubscribers = 0;
	g_bIsRegisteringOpen = false;
}

public bool RTD_Full_IsEnabled()
{
	return g_bFullRuntimeActive && !g_bFireworkOnly;
}

// The bridge requests an initial snapshot on load. Push updates only when the
// first/last projectile, spawn subscriber or input listener changes.
public int RTD_Full_Interest(int client)
{
	if (!g_bFullRuntimeActive)
		return 0;
	if (client > 0)
		return Events.BridgeFlags(client);

	return (g_iActiveEntitySpawnedSubscribers > 0 ? 1 : 0)
		| (g_hHoming != null && g_hHoming.Length > 0 ? 2 : 0);
}

void UpdateRtdBridge(int client = 0)
{
	if (!g_bFullRuntimeActive)
		return;
	Handle bridge = FindPluginByFile(RTD_FULL_EVENTS_PLUGIN);
	if (bridge == null || GetPluginStatus(bridge) != Plugin_Running)
		return;
	Function update = GetFunctionByName(bridge, "RTD_SetInterest");
	if (update == INVALID_FUNCTION)
		return;
	int interest = RTD_Full_Interest(client);
	Call_StartFunction(bridge, update);
	Call_PushCell(client);
	Call_PushCell(interest);
	Call_Finish();
}

void RefreshRtdHooks(int client)
{
	if (!g_bFullRuntimeActive)
		return;
	bool damage = Events.WantsDamage(client);
	bool sound = Events.WantsSound(client) || g_eMuteNextResupply.Test(client);
	g_RtdDamageUsers.Bool(client, damage);
	g_RtdSoundUsers.Bool(client, sound);
	if (damage && !g_RtdDamageHooked)
	{
		HookEvent("player_hurt", Event_PlayerHurt);
		g_RtdDamageHooked = true;
	}
	if (sound && !g_RtdSoundHooked)
	{
		AddNormalSoundHook(Listener_Sound);
		g_RtdSoundHooked = true;
	}

	// Never remove the callback while the engine is dispatching it.
	if (!g_RtdReleasePending && ((g_RtdDamageHooked && !g_RtdDamageUsers.Any())
		|| (g_RtdSoundHooked && !g_RtdSoundUsers.Any())))
	{
		g_RtdReleasePending = true;
		RequestFrame(ReleaseIdleRtdHooks);
	}
}

public void ReleaseIdleRtdHooks(any unused)
{
	g_RtdReleasePending = false;
	if (g_RtdDamageHooked && !g_RtdDamageUsers.Any())
	{
		UnhookEvent("player_hurt", Event_PlayerHurt);
		g_RtdDamageHooked = false;
	}
	if (g_RtdSoundHooked && !g_RtdSoundUsers.Any())
	{
		RemoveNormalSoundHook(Listener_Sound);
		g_RtdSoundHooked = false;
	}
}
