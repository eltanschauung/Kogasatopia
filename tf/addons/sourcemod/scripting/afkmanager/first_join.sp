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
static float s_LastIntent[MAXPLAYERS + 1];
static float s_NextTry[MAXPLAYERS + 1];
static float s_Deadline[MAXPLAYERS + 1];
static int s_Attempts[MAXPLAYERS + 1];
static bool s_MenuAllowed[MAXPLAYERS + 1];
static Handle s_Admission[MAXPLAYERS + 1];
static Handle s_ClassCheck[MAXPLAYERS + 1];
#define JOIN_BUTTONS ((AFK_ACTION_BUTTONS & ~IN_SCORE) | IN_ATTACK3 | IN_LEFT | IN_RIGHT | IN_SPEED | IN_WALK | IN_ZOOM)
static float s_WelcomeUntil[MAXPLAYERS + 1];

static Cookie s_ChooseTeam;

static bool FirstJoin_WantsPicker(int client)
{
    char value[4];
    s_ChooseTeam.Get(client, value, sizeof(value));
    return value[0] == '1';
}

public Action FirstJoin_TogglePicker(int client, int args)
{
    if (client <= 0 || !Client_IsHumanInGame(client)) return Plugin_Handled;
    if (!AreClientCookiesCached(client))
    {
        ReplyToCommand(client, "[Team] Preferences are loading. Please try again shortly.");
        return Plugin_Handled;
    }
    bool enabled = !FirstJoin_WantsPicker(client);
    s_ChooseTeam.Set(client, enabled ? "1" : "0");
    ReplyToCommand(client, "[Team] Team selection on join is now %s.", enabled ? "ON" : "OFF");
    if (GetClientTeam(client) == 0 && !s_Preserve[client] && !g_SpecQueue.InQueue(client)
        && !SpecQueue_HasPendingJoin(client))
    {
        s_Pending[client] = true;
        s_Deadline[client] = 0.0;
        s_Attempts[client] = 0;
        s_LastIntent[client] = GetEngineTime();
        FirstJoin_Watch(client);
    }
    return Plugin_Handled;
}

void FirstJoin_Init()
{
    s_ChooseTeam = new Cookie("kogasa_choose_team", "Show team selection on join", CookieAccess_Private);
    RegConsoleCmd("sm_chooseteam", FirstJoin_TogglePicker, "Toggle team selection on join.");
    RegConsoleCmd("sm_team", FirstJoin_TogglePicker, "Toggle team selection on join.");
    RegConsoleCmd("sm_teamchoice", FirstJoin_TogglePicker, "Toggle team selection on join.");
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
    if (s_LateStart)
    {
        for (int client = 1; client <= MaxClients; client++)
        {
            if (!Client_IsHumanInGame(client)) continue;
            int team = GetClientTeam(client);
            if (team == 0)
            {
                // Recover unassigned clients on reload only after fresh input.
                s_NeedsInput[client] = true;
                s_Pending[client] = true;
                s_WelcomeUntil[client] = GetEngineTime();
                FirstJoin_Watch(client);
            }
            else if (SpecQueue_IsPlayingTeam(team))
                FirstJoin_CheckClassLater(client, 0, team);
        }
    }
    s_LateStart = false;
}

void FirstJoin_MapEnd()
{
    for (int i = 1; i <= MaxClients; i++) FirstJoin_Reset(i);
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
        s_Pending[client] = false;
        s_Preserve[client] = false;
        s_Queued[client] = false;
        if (index != -1) s_Spectators.Erase(index);
    }
}

// Queue waiters are temporary spectators. Restore only actual spectators
// across changelevel, before disconnect cleanup drops the queue entry.
void FirstJoin_Disconnect(int client)
{
    if (g_SpecQueue.InQueue(client) || SpecQueue_HasPendingJoin(client)
        || (s_Pending[client] && !s_Preserve[client] && s_LastIntent[client] > 0.0))
    {
        int index = s_Spectators.FindValue(GetClientUserId(client));
        if (index != -1) s_Spectators.Erase(index);
    }
    FirstJoin_Reset(client);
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
    delete s_Admission[client];
    delete s_ClassCheck[client];
    s_LastIntent[client] = 0.0;
    s_NextTry[client] = 0.0;
    s_Deadline[client] = 0.0;
    s_Attempts[client] = 0;
    s_MenuAllowed[client] = false;
    s_WelcomeUntil[client] = 0.0;
}

void FirstJoin_Start(int client)
{
    if (!Client_IsHumanInGame(client)) return;
    int team = GetClientTeam(client);
    s_Preserve[client] = s_PreviousSpectators.FindValue(GetClientUserId(client)) != -1;
    FirstJoin_TrackTeam(client, team);
    if (team != 0)
    {
        if (SpecQueue_IsPlayingTeam(team)) FirstJoin_CheckClassLater(client, 0, team);
        return;
    }
    s_Pending[client] = true;
    // Latch at sign-on. The 30-second boundary never releases idle early loaders.
    s_NeedsInput[client] = GetEngineTime() - s_MapStart < 30.0;
    if (s_NeedsInput[client] && !s_Preserve[client])
        CreateTimer(1.0, FirstJoin_Hint, GetClientSerial(client), TIMER_FLAG_NO_MAPCHANGE);
    // Filters may re-send the welcome panel one second after sign-on.
    s_WelcomeUntil[client] = GetEngineTime() + 2.0;
    FirstJoin_Watch(client);
}

bool FirstJoin_KeepSpectating(int client)
{
    return s_Preserve[client];
}

public Action FirstJoin_Hint(Handle timer, any serial)
{
    int client = GetClientFromSerial(serial);
    if (Client_IsHumanInGame(client) && s_Pending[client] && GetClientTeam(client) == 0)
    {
        if (AreClientCookiesCached(client) && FirstJoin_WantsPicker(client)) return Plugin_Stop;
        PrintHintText(client, "Move, click or jump to join. Type !stuckspec if stuck.");
    }
    return Plugin_Stop;
}

// One serial-bound timer covers initial placement and manual join failures.
// Never delete the executing timer from a synchronous player_team callback.
static void FirstJoin_Watch(int client)
{
    if (s_Admission[client] == null)
        s_Admission[client] = CreateTimer(0.2, FirstJoin_Admit, GetClientSerial(client), TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

void FirstJoin_OptOut(int client)
{
    s_Pending[client] = false;
    s_Queued[client] = false;
    s_MenuAllowed[client] = true;
    s_LastIntent[client] = 0.0;
    delete s_ClassCheck[client];
}

void FirstJoin_Request(int client)
{
    if (s_Selecting[client] || SpecQueue_IsPlayingTeam(GetClientTeam(client))) return;
    if (SpecQueue_HasPendingJoin(client) && g_bSpecQueuePendingFromQueue[client]) return;
    s_Preserve[client] = false;
    s_LastIntent[client] = GetEngineTime();
    if (g_SpecQueue.InQueue(client)) return;
    // Repeated commands must not keep pushing the retry window forward.
    if (s_Pending[client] && s_Deadline[client] > 0.0) return;
    s_Pending[client] = true;
    s_MenuAllowed[client] = true;
    s_Attempts[client] = 0;
    s_NextTry[client] = s_LastIntent[client] + 0.8;
    s_Deadline[client] = s_LastIntent[client] + 12.0;
    FirstJoin_Watch(client);
}

void FirstJoin_Input(int client, int buttons, const int mouse[2])
{
    if ((!s_Pending[client] && !s_Queued[client]) || s_Preserve[client]) return;
    int previous = s_PreviousButtons[client];
    s_PreviousButtons[client] = buttons;
    float now = GetEngineTime();
    // Count a tap that began on the first usercmd, including its release.
    // A held key also keeps an active queue entry fresh.
    if ((buttons & JOIN_BUTTONS) != 0 || (previous != -1 && (previous & JOIN_BUTTONS) != 0))
        s_LastIntent[client] = now;
    if (previous == -1) return; // Ignore the initial cursor recenter only.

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
        s_LastIntent[client] = now;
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
    if (joining && StrEqual(key, "mapinfo")) return Plugin_Handled;
    if (joining && StrEqual(key, "team") && !s_MenuAllowed[client]
        && (!IsClientInGame(client) || GetEngineTime() < s_WelcomeUntil[client]))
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

void FirstJoin_ShowClass(int client)
{
    int team = GetClientTeam(client);
    if (!SpecQueue_IsPlayingTeam(team) || IsPlayerAlive(client)
        || GetEntProp(client, Prop_Send, "m_iDesiredPlayerClass") != 0) return;
    ShowVGUIPanel(client, "team", null, false);
    ShowVGUIPanel(client, team == 2 ? "class_red" : "class_blue");
}

void FirstJoin_CheckClassLater(int client, int oldTeam, int newTeam)
{
    delete s_ClassCheck[client];
    if (!SpecQueue_IsPlayingTeam(oldTeam) && SpecQueue_IsPlayingTeam(newTeam))
        s_ClassCheck[client] = CreateTimer(2.5, FirstJoin_ClassMenu, GetClientSerial(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action FirstJoin_ClassMenu(Handle timer, any serial)
{
    int client = GetClientFromSerial(serial);
    if (client && s_ClassCheck[client] == timer)
    {
        s_ClassCheck[client] = null;
        if (Client_IsHumanInGame(client)) FirstJoin_ShowClass(client);
    }
    return Plugin_Stop;
}

public Action FirstJoin_Admit(Handle timer, any serial)
{
    int client = GetClientFromSerial(serial);
    if (!client || s_Admission[client] != timer) return Plugin_Stop;
    if (Client_IsHumanInGame(client) && s_Pending[client] && FirstJoin_TryAdmit(client))
        return Plugin_Continue;
    if (GetClientFromSerial(serial) == client && s_Admission[client] == timer)
    {
        s_Admission[client] = null;
        s_Pending[client] = false;
    }
    return Plugin_Stop;
}

// Return true only while we still own a pending attempt. The queue owns its
// own promotions and the engine owns class selection and respawn timing.
static bool FirstJoin_TryAdmit(int client)
{
    int current = GetClientTeam(client);
    if (SpecQueue_IsPlayingTeam(current)) return false;
    if (s_Preserve[client])
    {
        TeamBalance_MoveToSpectator(client, "map_spectator");
        SpecQueue_SuppressActivityAutoQueue(client);
        return false;
    }
    if (g_SpecQueue.InQueue(client))
    {
        s_Queued[client] = true;
        return false;
    }
    float now = GetEngineTime();
    // Explicit join commands set a deadline and retain the normal retry path.
    if (current == 0 && s_Deadline[client] == 0.0)
    {
        bool ready = AreClientCookiesCached(client);
        if (!ready && now < s_WelcomeUntil[client] + 3.0) return true;
        if (ready && FirstJoin_WantsPicker(client))
        {
            if (now < s_WelcomeUntil[client]) return true;
            s_MenuAllowed[client] = true;
            ShowVGUIPanel(client, "team");
            return false;
        }
    }
    if (s_NeedsInput[client] && s_LastIntent[client] == 0.0)
    {
        // A client may receive no usable usercmds while a UI panel has focus.
        if (!s_MenuAllowed[client] && now >= s_WelcomeUntil[client] + 3.0)
        {
            s_MenuAllowed[client] = true;
            ShowVGUIPanel(client, "team");
        }
        // Keep listening for late input even after showing the fallback.
        return true;
    }
    if (s_Deadline[client] == 0.0) s_Deadline[client] = now + 12.0;
    if (now >= s_Deadline[client] || (s_Attempts[client] >= 3 && now >= s_NextTry[client]))
    {
        s_MenuAllowed[client] = true;
        SpecQueue_ClearPendingJoin(client);
        ShowVGUIPanel(client, "team");
        PrintHintText(client, "Choose a team or type !stuckspec to retry.");
        LogMessage("Join fallback userid=%d team=%d attempts=%d", GetClientUserId(client), current, s_Attempts[client]);
        return false;
    }
    if (now < s_NextTry[client] || !g_bSpecQueueConfigsExecuted || !TeamBalance_CanAdmitClients()) return true;

    SpecQueue_UpdateQueueSuspension();
    if (SpecQueue_HasPendingJoin(client))
    {
        if (g_bSpecQueuePendingFromQueue[client]) return false;
        // The previous command did not move this client. Release only their
        // reservation before choosing again so it cannot count against them.
        SpecQueue_ClearPendingJoin(client);
    }
    if (SpecQueue_IsPluginOperational() && g_cvSpecQueueAutoJoin.BoolValue && !g_SpecQueue.IsEmpty())
    {
        SpecQueue_PruneWaitQueue();
        if (!g_SpecQueue.IsEmpty() && TeamBalance_MoveToSpectator(client, "first_join_queue"))
        {
            SpecQueue_AddClientToWaitQueue(client, "first_join_queue");
            s_Queued[client] = g_SpecQueue.InQueue(client);
            SpecQueue_SchedulePlayerChangeChecks();
            if (s_Queued[client]) return false;
        }
    }
    int team = FirstJoin_Team();
    int serial = GetClientSerial(client);
    s_Attempts[client]++;
    s_NextTry[client] = now + 1.2;
    s_Selecting[client] = true;
    if (s_MenuAllowed[client]) ShowVGUIPanel(client, "team", null, false);
    if (s_Attempts[client] == 2)
        FakeClientCommand(client, "autoteam");
    else
        FakeClientCommand(client, "jointeam %s", team == 2 ? "red" : (team == 3 ? "blue" : "auto"));
    if (GetClientFromSerial(serial) != client || !Client_IsHumanInGame(client)) return false;
    s_Selecting[client] = false;
    if (SpecQueue_IsPlayingTeam(GetClientTeam(client))) return false;
    s_Queued[client] = g_SpecQueue.InQueue(client);
    if (s_Queued[client]) return false;
    if (SpecQueue_IsPluginOperational() && SpecQueue_IsServerFull() && !SpecQueue_HasPendingJoin(client)
        && !g_cvSpecQueueAutoJoin.BoolValue) return false;
    return s_Pending[client];
}

// If a population change switches the queue off, don't silently strand the
// humans whose entries/reservations are being discarded. Respect idle slots.
void FirstJoin_ReleaseQueue()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!SpecQueue_IsQueuedSpectator(client) || s_Preserve[client]) continue;
        if (!g_SpecQueue.InQueue(client) && !SpecQueue_HasPendingJoin(client)) continue;
        float activity = s_Queued[client] && s_NeedsInput[client] ? 0.0 : AFK_GetLastActivityTime(client);
        s_Queued[client] = false;
        if (s_LastIntent[client] > activity) activity = s_LastIntent[client];
        if (activity > 0.0 && GetEngineTime() - activity < 15.0)
        {
            s_Pending[client] = true;
            s_NeedsInput[client] = false;
            s_Deadline[client] = 0.0;
            s_Attempts[client] = 0;
            FirstJoin_Watch(client);
        }
        else ShowVGUIPanel(client, "team");
    }
}

void FirstJoin_CancelQueue(int client)
{
    s_Queued[client] = false;
}

bool FirstJoin_StaleQueueEntry(int client)
{
    // A long wait for capacity can outlive the original input.
    if (!s_Queued[client] || !s_NeedsInput[client] || GetEngineTime() < s_LastIntent[client] + 15.0)
        return false;
    s_Queued[client] = false;
    ShowVGUIPanel(client, "team");
    PrintHintText(client, "Your queue slot opened while idle. Choose a team to play.");
    return true;
}
