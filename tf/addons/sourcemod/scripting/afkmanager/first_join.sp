// Engine user IDs survive changelevel; slots and SourceMod client serials do not.
// SourceMod dispatches disconnects before OnMapEnd, so track teams while playing.
static ArrayList s_Spectators;
static ArrayList s_PreviousSpectators;
static bool s_Pending[MAXPLAYERS + 1];
static bool s_Selecting[MAXPLAYERS + 1];
static bool s_Queued[MAXPLAYERS + 1];
static float s_MapStart;
static bool s_LateStart;
static bool s_Preserve[MAXPLAYERS + 1];
static bool s_NeedsInput[MAXPLAYERS + 1];
static int s_PreviousButtons[MAXPLAYERS + 1];
static int s_MouseSamples[MAXPLAYERS + 1];
static int s_MouseDistance[MAXPLAYERS + 1];
static float s_MouseSince[MAXPLAYERS + 1];
static float s_ActiveUntil[MAXPLAYERS + 1];
static float s_WelcomeUntil[MAXPLAYERS + 1];

void FirstJoin_Init()
{
    s_LateStart = IsServerProcessing();
    s_Spectators = new ArrayList();
    s_PreviousSpectators = new ArrayList();
    HookUserMessage(GetUserMessageId("VGUIMenu"), FirstJoin_Panel, true);
    // A live reload must never move players already in game.
    for (int client = 1; client <= MaxClients; client++)
        if (Client_IsHumanInGame(client))
            FirstJoin_TrackTeam(client, GetClientTeam(client));
}

void FirstJoin_MapStart()
{
    // A plugin reload on a running map must not restart the input window.
    s_MapStart = GetEngineTime() - (s_LateStart ? GetGameTime() : 0.0);
    s_LateStart = false;
}

void FirstJoin_MapEnd()
{
    delete s_PreviousSpectators;
    s_PreviousSpectators = s_Spectators;
    s_Spectators = new ArrayList();
}

void FirstJoin_TrackTeam(int client, int team)
{
    if (team == 0) return;
    int id = GetClientUserId(client);
    int index = s_Spectators.FindValue(id);
    if (team == 1 && index == -1) s_Spectators.Push(id);
    if (team >= 2)
    {
        s_Preserve[client] = false;
        s_Queued[client] = false;
        if (index != -1) s_Spectators.Erase(index);
    }
}

void FirstJoin_Reset(int client)
{
    s_Pending[client] = false;
    s_Selecting[client] = false;
    s_Queued[client] = false;
    s_Preserve[client] = false;
    s_NeedsInput[client] = false;
    s_PreviousButtons[client] = -1;
    s_MouseSamples[client] = 0;
    s_MouseDistance[client] = 0;
    s_MouseSince[client] = 0.0;
    s_ActiveUntil[client] = 0.0;
    s_WelcomeUntil[client] = 0.0;
}

void FirstJoin_Start(int client)
{
    if (!Client_IsHumanInGame(client)) return;
    int team = GetClientTeam(client);
    s_Preserve[client] = s_PreviousSpectators.FindValue(GetClientUserId(client)) != -1;
    FirstJoin_TrackTeam(client, team);
    if (team != 0) return;
    s_Pending[client] = true;
    // Latch at sign-on. The 30-second boundary never releases idle early loaders.
    s_NeedsInput[client] = GetEngineTime() - s_MapStart < 30.0;
    if (s_NeedsInput[client] && !s_Preserve[client])
        CreateTimer(1.0, FirstJoin_Hint, GetClientSerial(client), TIMER_FLAG_NO_MAPCHANGE);
    // Filters may re-send the welcome panel one second after sign-on.
    s_WelcomeUntil[client] = GetEngineTime() + 2.0;
    CreateTimer(0.2, FirstJoin_Admit, GetClientSerial(client), TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

bool FirstJoin_KeepSpectating(int client)
{
    return s_Preserve[client];
}

public Action FirstJoin_Hint(Handle timer, any serial)
{
    int client = GetClientFromSerial(serial);
    if (Client_IsHumanInGame(client) && s_Pending[client] && GetClientTeam(client) == 0)
        PrintHintText(client, "Move your mouse or press jump to join a team.");
    return Plugin_Stop;
}

void FirstJoin_Input(int client, int buttons, const int mouse[2])
{
    if (!s_NeedsInput[client] || (!s_Pending[client] && !s_Queued[client]) || s_Preserve[client]) return;
    int previous = s_PreviousButtons[client];
    s_PreviousButtons[client] = buttons;
    if (previous == -1) return; // Baseline held keys and discard initial cursor recenter.
    float now = GetEngineTime();
    if ((buttons & ~previous & (AFK_ACTION_BUTTONS & ~IN_SCORE)) != 0)
        s_ActiveUntil[client] = now + 3.0;

    int distance = (mouse[0] < 0 ? -mouse[0] : mouse[0]) + (mouse[1] < 0 ? -mouse[1] : mouse[1]);
    if (!distance) return;
    if (now - s_MouseSince[client] > 0.35)
    {
        s_MouseSince[client] = now;
        s_MouseSamples[client] = 0;
        s_MouseDistance[client] = 0;
    }
    s_MouseDistance[client] += distance;
    if (++s_MouseSamples[client] >= 3 && s_MouseDistance[client] >= 18)
        s_ActiveUntil[client] = now + 3.0;
}

public Action FirstJoin_Panel(UserMsg id, BfRead msg, const int[] clients, int count, bool reliable, bool init)
{
    if (count != 1) return Plugin_Continue;
    int client = clients[0];
    if (client <= 0 || !IsClientConnected(client) || IsFakeClient(client)) return Plugin_Continue;
    bool joining = !IsClientInGame(client) || s_Pending[client] || s_Selecting[client];
    if (!joining && GetEngineTime() >= s_WelcomeUntil[client]) return Plugin_Continue;

    char key[64], value[128];
    msg.ReadString(key, sizeof(key));
    if (!msg.ReadByte()) return Plugin_Continue;
    if (joining && (StrEqual(key, "team") || StrEqual(key, "mapinfo"))) return Plugin_Handled;
    if (s_Selecting[client] && (StrEqual(key, "class_red") || StrEqual(key, "class_blue")))
        return Plugin_Handled;
    if (!StrEqual(key, "info")) return Plugin_Continue;
    int fields = msg.ReadByte();
    for (int i = 0; i < fields; i++)
    {
        msg.ReadString(key, sizeof(key));
        msg.ReadString(value, sizeof(value));
        if (StrEqual(key, "msg") && (StrEqual(value, "motd") || StrEqual(value, "motd_text")))
            return Plugin_Handled;
    }
    return Plugin_Continue;
}

int FirstJoin_Team()
{
    int red = GetTeamClientCount(2) + SpecQueue_GetPendingJoinCountForTeam(2);
    int blue = GetTeamClientCount(3) + SpecQueue_GetPendingJoinCountForTeam(3);
    int team = red == blue ? GetRandomInt(2, 3) : (red < blue ? 2 : 3);
    if (SpecQueue_IsPluginOperational() && !SpecQueue_SelectPendingJoinTeam(team))
        return SpecQueue_SelectPendingJoinTeam(0);
    return team;
}

void FirstJoin_Class(int client)
{
    int team = GetClientTeam(client);
    if (!SpecQueue_IsPlayingTeam(team)) return;
    static const TFClassType pool[] = {
        TFClass_Scout, TFClass_Soldier, TFClass_DemoMan, TFClass_Sniper, TFClass_Medic
    };
    TFClassType eligible[sizeof(pool)];
    int count, limit;
    for (int i = 0; i < sizeof(pool); i++)
        if (!IsClientClassRestricted(client, team, view_as<int>(pool[i]), limit))
            eligible[count++] = pool[i];

    if (count)
    {
        char key[16];
        TF2Classes_GetKey(eligible[GetRandomInt(0, count - 1)], key, sizeof(key));
        FakeClientCommand(client, "joinclass %s", key);
        if (GetEntProp(client, Prop_Send, "m_iDesiredPlayerClass") > 0) return;
    }
    // Never force a banned class or leave a player without controls.
    ShowVGUIPanel(client, team == 2 ? "class_red" : "class_blue");
}

public Action FirstJoin_Admit(Handle timer, any serial)
{
    int client = GetClientFromSerial(serial);
    if (!Client_IsHumanInGame(client) || !s_Pending[client]) return Plugin_Stop;
    if (GetClientTeam(client) != 0)
    {
        s_Pending[client] = false;
        return Plugin_Stop;
    }
    if (s_Preserve[client])
    {
        s_Pending[client] = false;
        TeamBalance_MoveToSpectator(client, "map_spectator");
        SpecQueue_SuppressActivityAutoQueue(client);
        return Plugin_Stop;
    }
    if (s_NeedsInput[client] && GetEngineTime() >= s_ActiveUntil[client]) return Plugin_Continue;
    if (!g_bSpecQueueConfigsExecuted || !TeamBalance_CanAdmitClients())
    {
        if (GetEngineTime() < s_WelcomeUntil[client] + 6.0) return Plugin_Continue;
        s_Pending[client] = false;
        ShowVGUIPanel(client, "team");
        return Plugin_Stop;
    }
    s_Pending[client] = false;
    SpecQueue_UpdateQueueSuspension();
    if (SpecQueue_IsPluginOperational() && g_cvSpecQueueAutoJoin.BoolValue && !g_SpecQueue.IsEmpty())
    {
        SpecQueue_PruneWaitQueue();
        if (!g_SpecQueue.IsEmpty())
        {
            TeamBalance_MoveToSpectator(client, "first_join_queue");
            s_Queued[client] = SpecQueue_AddClientToWaitQueue(client, "first_join_queue");
            SpecQueue_SchedulePlayerChangeChecks();
            return Plugin_Stop;
        }
    }
    int team = FirstJoin_Team();
    // Route through the same admission listener and reservations as a manual join.
    s_Selecting[client] = true;
    FakeClientCommand(client, "jointeam %s", team == 2 ? "red" : (team == 3 ? "blue" : "auto"));
    s_Selecting[client] = false;
    if (GetClientFromSerial(serial) != client || !IsClientInGame(client)) return Plugin_Stop;
    if (SpecQueue_IsPlayingTeam(GetClientTeam(client)))
        FirstJoin_Class(client);
    else if (GetClientTeam(client) == 0)
        ShowVGUIPanel(client, "team");
    else
        s_Queued[client] = g_SpecQueue.InQueue(client);
    return Plugin_Stop;
}

void FirstJoin_CancelQueue(int client)
{
    s_Queued[client] = false;
}

bool FirstJoin_StaleQueueEntry(int client)
{
    // A long wait for capacity can outlive the original input.
    if (!s_Queued[client] || !s_NeedsInput[client] || GetEngineTime() < s_ActiveUntil[client] + 12.0)
        return false;
    s_Queued[client] = false;
    PrintHintText(client, "Your queue slot opened while idle. Choose a team to play.");
    return true;
}

void FirstJoin_Promote(int client, const char[] team)
{
    bool selectClass = s_Queued[client];
    s_Selecting[client] = selectClass;
    FakeClientCommand(client, "jointeam %s", team);
    s_Selecting[client] = false;
    if (selectClass && Client_IsHumanInGame(client) && SpecQueue_IsPlayingTeam(GetClientTeam(client)))
    {
        s_Queued[client] = false;
        FirstJoin_Class(client);
    }
}
