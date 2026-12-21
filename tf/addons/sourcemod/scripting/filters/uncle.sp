// sm_uncle_active is owned by Uncle Hostname Cycler, including automatic toggles.
#define UNCLE_MIN_GAMES 15
// Mirror ApplyNextHostname in uncle.smx (includes connecting clients).
#define UNCLE_REVERT_COUNT 24
static bool g_UncleJoinExempt[MAXPLAYERS + 1];

void Uncle_RecordAdmission(int client)
{
    // Keep the exemption through sign-on, population drops and DB callbacks.
    if (GetClientCount(false) >= UNCLE_REVERT_COUNT)
        g_UncleJoinExempt[client] = true;
}
enum UncleHistory
{
    HistoryUnknown,
    HistoryLoading,
    HistoryNew,
    HistoryEstablished
}
static ConVar g_UncleActive;
static UncleHistory g_UncleHistory[MAXPLAYERS + 1];
static float g_UncleRetryAt[MAXPLAYERS + 1];
static bool g_UnclePendingMotd[MAXPLAYERS + 1];
static int g_UncleGeneration;

void Uncle_Reset(int client)
{
    g_UncleJoinExempt[client] = false;
    g_UncleHistory[client] = HistoryUnknown;
    g_UncleRetryAt[client] = 0.0;
    g_UnclePendingMotd[client] = false;
}

bool Uncle_IsActive()
{
    return g_UncleActive != null && g_UncleActive.BoolValue;
}

bool Uncle_Restricted(int client)
{
    return Uncle_IsActive()
        && Filters_IsClientIndex(client) && !g_UncleJoinExempt[client]
        && g_UncleHistory[client] != HistoryEstablished
        && IsClientConnected(client) && !IsFakeClient(client);
}

public any Native_UncleRestricted(Handle plugin, int params)
{
    return Uncle_Restricted(GetNativeCell(1));
}

public void OnAllPluginsLoaded()
{
    Uncle_Bind();
}

void Uncle_Bind()
{
    if (g_UncleActive != null) return;
    g_UncleActive = FindConVar("sm_uncle_active");
    if (g_UncleActive == null) return;
    g_UncleActive.AddChangeHook(Uncle_Changed);
    Uncle_Refresh();
    Filters_UpdateVoiceOverrides();
}

public void Uncle_Changed(ConVar cvar, const char[] before, const char[] after)
{
    Uncle_Refresh();
    Filters_UpdateVoiceOverrides();
}

void Uncle_MapStart()
{
    g_UncleGeneration++;
    for (int i = 1; i <= MaxClients; i++)
    {
        Uncle_Reset(i);
        if (IsClientConnected(i)) Uncle_RecordAdmission(i);
    }
    Uncle_Bind();
    Uncle_Refresh();
    Filters_UpdateVoiceOverrides();
}

public void OnClientAuthorized(int client, const char[] auth)
{
    Uncle_Check(client);
}

void Uncle_Refresh()
{
    if (g_UncleActive == null) return;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_UncleActive.BoolValue) Uncle_Check(i);
    }
}

void Uncle_Check(int client)
{
    if (!Uncle_Restricted(client) || g_UncleHistory[client] != HistoryUnknown
        || !Filters_DbAvailable() || GetEngineTime() < g_UncleRetryAt[client]) return;

    char id[32], legacy[32];
    if (!Kogasa_GetClientSteamId64(client, id, sizeof(id), true)
        || !Kogasa_ConvertSteamId64ToSteam2(id, legacy, sizeof(legacy))) return;

    // Both identifiers exist in older logs. Never count the same map twice.
    char query[448];
    FormatEx(query, sizeof(query),
        "SELECT DISTINCT lp.log_id FROM whaletracker_log_players lp "
        ... "JOIN whaletracker_logs l ON l.log_id=lp.log_id "
        ... "WHERE lp.steamid IN ('%s','%s') AND lp.playtime>0 AND l.finalized=1 LIMIT %d",
        id, legacy, UNCLE_MIN_GAMES);
    DataPack context = new DataPack();
    context.WriteCell(GetClientSerial(client));
    context.WriteCell(g_UncleGeneration);
    g_UncleHistory[client] = HistoryLoading;
    g_hFiltersDb.Query(Uncle_HistoryLoaded, query, context);
}

public void Uncle_HistoryLoaded(Database db, DBResultSet rows, const char[] error, any data)
{
    DataPack context = view_as<DataPack>(data);
    context.Reset();
    int serial = context.ReadCell();
    int generation = context.ReadCell();
    delete context;
    int client = GetClientFromSerial(serial);
    if (!client || generation != g_UncleGeneration || g_UncleHistory[client] != HistoryLoading) return;
    if (rows == null || error[0])
    {
        LogError("[Filters] Uncle match history unavailable: %s", error);
        g_UncleHistory[client] = HistoryUnknown;
        g_UncleRetryAt[client] = GetEngineTime() + 30.0;
        return;
    }
    g_UncleHistory[client] = rows.RowCount < UNCLE_MIN_GAMES ? HistoryNew : HistoryEstablished;
    if (IsClientInGame(client) && g_UncleActive.BoolValue && g_UncleHistory[client] == HistoryEstablished)
        Filters_UpdateVoiceOverrides();
}

// Only intercept the MOTD string-table panel. Other "info" panels include
// weapon menus and match logs. Never send another message inside a message hook.
public Action Uncle_Panel(UserMsg id, BfRead msg, const int[] recipients, int count, bool reliable, bool init)
{
    if (count != 1 || !Uncle_Restricted(recipients[0])) return Plugin_Continue;
    char key[64], value[256];
    msg.ReadString(key, sizeof(key));
    if (!StrEqual(key, "info") || !msg.ReadByte()) return Plugin_Continue;
    int fields = msg.ReadByte();
    for (int i = 0; i < fields; i++)
    {
        msg.ReadString(key, sizeof(key));
        msg.ReadString(value, sizeof(value));
        if (!StrEqual(key, "msg") || (!StrEqual(value, "motd") && !StrEqual(value, "motd_text"))) continue;
        int client = recipients[0];
        if (!g_UnclePendingMotd[client])
        {
            g_UnclePendingMotd[client] = true;
            // Wait for sign-on before sending UI. The history query can finish
            // before the client has a viewport, or never return on DB failure.
            CreateTimer(1.0, Uncle_MotdDeadline, GetClientSerial(client), TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
        }
        return Plugin_Handled;
    }
    return Plugin_Continue;
}

public Action Uncle_MotdDeadline(Handle timer, any serial)
{
    int client = GetClientFromSerial(serial);
    if (!client || !g_UnclePendingMotd[client]) return Plugin_Stop;
    if (!IsClientInGame(client)) return Plugin_Continue;
    g_UnclePendingMotd[client] = false;
    if (!Uncle_Restricted(client))
    {
        FakeClientCommand(client, "show_motd");
    }
    else if (GetClientTeam(client) == 0)
    {
        // TF2 PC uses team_ui_setup after map info. Keep jointeam admission intact.
        FakeClientCommand(client, "team_ui_setup");
        CreateTimer(5.0, Uncle_RetryTeamMenu, serial, TIMER_FLAG_NO_MAPCHANGE);
    }
    return Plugin_Stop;
}

public Action Uncle_RetryTeamMenu(Handle timer, any serial)
{
    int client = GetClientFromSerial(serial);
    if (client && IsClientInGame(client) && GetClientTeam(client) == 0 && Uncle_Restricted(client))
        ShowVGUIPanel(client, "team");
    return Plugin_Stop;
}
