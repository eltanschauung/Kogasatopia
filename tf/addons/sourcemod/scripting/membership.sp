#pragma semicolon 1
#pragma newdecls required
#include <sourcemod>
#include <server_mail>

public Plugin myinfo = { name = "Kogasatopia memberships", author = "Kogasatopia", description = "Steam membership and donation mail", version = "1.1" };

Database store;
bool connecting;
bool polling;
StringMap pending;

// Keys are verified SteamID64s, never reusable client slots.
// Each value holds the vote-only level and its absolute expiration time.
StringMap voteLevels;
bool loadingLevels;

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    RegPluginLibrary("membership");
    CreateNative("Membership_GetVoteLevel", Native_GetVoteLevel);
    return APLRes_Success;
}

public any Native_GetVoteLevel(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    char steam[32];
    int grant[2];
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client)
        || voteLevels == null || !GetClientAuthId(client, AuthId_SteamID64, steam, sizeof(steam))
        || !voteLevels.GetArray(steam, grant, sizeof(grant)) || grant[1] <= GetTime())
        return 0;
    return grant[0];
}

void RefreshVoteLevels()
{
    if (loadingLevels) return;
    loadingLevels = true;
    store.Query(LoadedVoteLevels,
        "SELECT steam, CASE tier WHEN 'loodie' THEN 1 WHEN 'daniel' THEN 1 WHEN 'nigel' THEN 2 ELSE 0 END, "
        ... "LEAST(until_ts, refreshed + 3600, UNIX_TIMESTAMP() + 60) FROM kg_members "
        ... "WHERE status='active' AND suspended=0 AND until_ts>UNIX_TIMESTAMP() "
        ... "AND refreshed>UNIX_TIMESTAMP()-3600 "
        ... "AND EXISTS (SELECT 1 FROM kg_environment WHERE singleton=1 AND mode_name='live')");
}

public void LoadedVoteLevels(Database db, DBResultSet rows, const char[] error, any data)
{
    loadingLevels = false;
    if (rows == null || error[0])
    {
        voteLevels.Clear();
        LogError("Membership vote level refresh failed");
        return;
    }
    voteLevels.Clear();
    char steam[32];
    int grant[2];
    while (rows.FetchRow())
    {
        rows.FetchString(0, steam, sizeof(steam));
        grant[0] = rows.FetchInt(1);
        grant[1] = rows.FetchInt(2);
        if (grant[0] > 0) voteLevels.SetArray(steam, grant, sizeof(grant));
    }
}

public void OnPluginStart()
{
    pending = new StringMap();
    voteLevels = new StringMap();
    RegConsoleCmd("sm_membership", Membership);
    CreateTimer(20.0, Poll, _, TIMER_REPEAT);
    Poll(null);
}

public Action Poll(Handle timer)
{
    if (store == null)
    {
        if (!connecting)
        {
            connecting = true;
            Database.Connect(Connected, "server_mail");
        }
    }
    else if (!polling)
    {
        RefreshVoteLevels();
        polling = true;
        store.Query(Rewards, "SELECT id,steam,gems FROM kg_rewards WHERE mail_id IS NULL AND EXISTS (SELECT 1 FROM kg_environment WHERE singleton=1 AND mode_name='live') ORDER BY id LIMIT 30");
    }
    return Plugin_Continue;
}

public void Connected(Database db, const char[] error, any data)
{
    connecting = false;
    if (db == null)
    {
        LogError("Membership database unavailable");
        return;
    }
    store = db;
    Poll(null);
}

public void Rewards(Database db, DBResultSet rows, const char[] error, any data)
{
    polling = false;
    if (rows == null)
    {
        LogError("Membership queue read failed");
        voteLevels.Clear();
        delete store;
        return;
    }
    while (rows.FetchRow())
    {
        int id = rows.FetchInt(0);
        int amount = rows.FetchInt(2);
        char steam[32], key[64], body[192];
        rows.FetchString(1, steam, sizeof(steam));
        if (id <= 0 || (amount != 2500 && amount != 10000 && amount != 1000 && amount != 2000 && amount != 4000))
            continue;
        FormatEx(key, sizeof(key), "kg:donation:%d", id);
        int sent;
        if (pending.GetValue(key, sent) && GetTime() - sent < 120)
            continue;
        FormatEx(body, sizeof(body), "Thank you for supporting Kogasatopia! Redeem the attachment to collect %d Gems.", amount);
        if (ServerMail_SendCurrencySteamId("", "kogasa.tf", steam, "Kogasatopia supporter reward", body, amount, key))
            pending.SetValue(key, GetTime());
    }
}

public void ServerMail_OnMailSendResult(const char[] key, bool success, int mailId, bool newlyCreated)
{
    if (StrContains(key, "kg:donation:") != 0 || !pending.Remove(key) || !success || mailId <= 0 || store == null)
        return;
    int id = StringToInt(key[12]);
    char sql[192];
    FormatEx(sql, sizeof(sql), "UPDATE kg_rewards SET mail_id=%d WHERE id=%d AND mail_id IS NULL", mailId, id);
    store.Query(Acknowledged, sql);
}

public void Acknowledged(Database db, DBResultSet rows, const char[] error, any data)
{
    if (error[0]) LogError("Supporter mail acknowledgment failed");
}

public Action Membership(int client, int args)
{
    char steam[32], sql[384];
    if (client <= 0 || !GetClientAuthId(client, AuthId_SteamID64, steam, sizeof(steam)))
        return Plugin_Handled;
    if (store == null)
    {
        ReplyToCommand(client, "Memberships unavailable. Try again later.");
        return Plugin_Handled;
    }
    FormatEx(sql, sizeof(sql), "SELECT tier FROM kg_members WHERE steam='%s' AND status='active' AND suspended=0 AND until_ts>UNIX_TIMESTAMP() AND refreshed>UNIX_TIMESTAMP()-3600", steam);
    store.Query(ShowMembership, sql, GetClientSerial(client));
    return Plugin_Handled;
}

public void ShowMembership(Database db, DBResultSet rows, const char[] error, any serial)
{
    int client = GetClientFromSerial(serial);
    if (!client || !IsClientInGame(client)) return;
    if (rows == null || !rows.FetchRow())
    {
        PrintToChat(client, "No verified active membership. Visit kogasa.tf/donate");
        return;
    }
    char tier[32];
    rows.FetchString(0, tier, sizeof(tier));
    if (StrEqual(tier, "loodie")) PrintToChat(client, "Your membership • The Loodie Plan (subscriber1, 2x vote weight)");
    else if (StrEqual(tier, "daniel")) PrintToChat(client, "Your membership • The Daniel Plan (subscriber1, 2x vote weight)");
    else if (StrEqual(tier, "nigel")) PrintToChat(client, "Your membership • The Nigel & Onyx Plan (subscriber2, 3x vote weight)");
}
