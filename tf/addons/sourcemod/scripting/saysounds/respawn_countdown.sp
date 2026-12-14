static GlobalForward s_RespawnCue;
static int s_NextCue[MAXPLAYERS + 1];
static int s_DeadListeners;
static float s_NextCheck;

void RespawnCountdown_Init()
{
    s_RespawnCue = new GlobalForward("SaySounds_OnRespawnCue", ET_Ignore, Param_Cell, Param_Cell);
    HookEvent("player_spawn", RespawnCountdown_Spawn, EventHookMode_Post);
    HookEvent("player_team", RespawnCountdown_Team, EventHookMode_Post);
    HookEvent("teamplay_round_start", RespawnCountdown_Round, EventHookMode_PostNoCopy);
}

void RespawnCountdown_Reset()
{
    s_DeadListeners = 0;
    s_NextCheck = 0.0;
    for (int i = 1; i <= MaxClients; i++)
        s_NextCue[i] = 0;
}

public void RespawnCountdown_Round(Event event, const char[] name, bool dontBroadcast)
{
    RespawnCountdown_Reset();
}

void RespawnCountdown_Arm(int client)
{
    if (!IsClientInGame(client) || IsFakeClient(client) || GetClientTeam(client) < 2 || s_NextCue[client])
        return;

    s_NextCue[client] = 3;
    s_DeadListeners++;
}

void RespawnCountdown_Clear(int client)
{
    if (s_NextCue[client])
    {
        s_NextCue[client] = 0;
        s_DeadListeners--;
    }
}

public void RespawnCountdown_Team(Event event, const char[] name, bool dontBroadcast)
{
    RespawnCountdown_Clear(GetClientOfUserId(event.GetInt("userid")));
}

static void EmitRespawnCue(int client, int seconds)
{
    if (!SaySounds_ShouldPlay(client)) return;
    Call_StartForward(s_RespawnCue);
    Call_PushCell(client);
    Call_PushCell(seconds);
    Call_Finish();
}

public void RespawnCountdown_Spawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!s_NextCue[client]) return;
    RespawnCountdown_Clear(client);
    if (IsClientInGame(client) && GetClientTeam(client) >= 2 && IsPlayerAlive(client))
        EmitRespawnCue(client, 0);
}

void MonitorRespawnCountdowns()
{
    if (!s_DeadListeners) return;
    float now = GetGameTime();
    if (now < s_NextCheck) return;
    s_NextCheck = now + 0.1;

    int resource = GetPlayerResourceEntity();
    if (resource <= MaxClients || !HasEntProp(resource, Prop_Send, "m_flNextRespawnTime")) return;

    for (int client = 1; client <= MaxClients; client++)
    {
        // -1 waits only for player_spawn. Never predict the spawn from a deadline.
        if (s_NextCue[client] <= 0 || !IsClientInGame(client) || IsPlayerAlive(client)) continue;
        float deadline = GetEntPropFloat(resource, Prop_Send, "m_flNextRespawnTime", client);
        float remaining = deadline - now;
        if (remaining <= 0.0 || remaining > float(s_NextCue[client])) continue;

        // Follow revised waves without replaying a second or bursting skipped cues.
        int seconds = RoundToCeil(remaining);
        s_NextCue[client] = seconds == 1 ? -1 : seconds - 1;
        EmitRespawnCue(client, seconds);
    }
}
