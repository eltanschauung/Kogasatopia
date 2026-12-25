#pragma semicolon 1
#pragma newdecls required
#include <sourcemod>
#include <server_mail>
#include <clientprefs>
#include <multicolors>
#include <public_messages>
#include "include/steam_identity.inc"
#undef REQUIRE_PLUGIN
#include <filters_api>
#include <saysounds>
#define REQUIRE_PLUGIN

public Plugin myinfo = { name = "Kogasatopia memberships", author = "Kogasatopia", description = "Steam membership and supporter mail", version = "1.3" };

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
    MarkNativeAsOptional("Filters_GetChatName");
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
        "SELECT steam, CASE tier WHEN 'loodie20' THEN 1 WHEN 'daniel10' THEN 1 WHEN 'loodie' THEN 1 WHEN 'daniel' THEN 1 WHEN 'nigel' THEN 2 ELSE 0 END, "
        ... "LEAST(until_ts, UNIX_TIMESTAMP() + 60) FROM kg_members "
        ... "WHERE status='active' AND suspended=0 AND until_ts>UNIX_TIMESTAMP() "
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

// Per-player deadlines avoid waiting for an unrelated global polling phase.
#define DONATION_JOIN_DELAY 2.0
#define DONATION_RETRY 3.0
float readyAt[MAXPLAYERS + 1];
float nextCheck[MAXPLAYERS + 1];

void ScheduleDonation(int client, bool playing)
{
    readyAt[client] = playing ? GetGameTime() + DONATION_JOIN_DELAY : 0.0;
    nextCheck[client] = readyAt[client];
}
bool queryingDonations;

public void OnMapStart()
{
    for (int client = 1; client <= MaxClients; client++)
        ScheduleDonation(client, IsClientInGame(client) && GetClientTeam(client) >= 2);
}

public void OnClientDisconnect(int client)
{
    ScheduleDonation(client, false);
}

public void DonationTeam(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client) return;
    int team = event.GetInt("team");
    if (team != 2 && team != 3) ScheduleDonation(client, false);
    else if (!readyAt[client]) ScheduleDonation(client, true);
}

bool DonationReady(int client)
{
    if (client <= 0 || !readyAt[client] || GetGameTime() < readyAt[client]
        || !IsClientInGame(client) || IsFakeClient(client) || !AreClientCookiesCached(client))
        return false;
    int team = GetClientTeam(client);
    return team == 2 || team == 3;
}

public Action PollDonations(Handle timer)
{
    if (store == null || queryingDonations) return Plugin_Continue;
    // Filter before LIMIT so offline donors cannot block another server.
    char ids[(MAXPLAYERS+1)*24], steam[32], entry[32];
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!nextCheck[client] || GetGameTime() < nextCheck[client]) continue;
        nextCheck[client] = GetGameTime() + DONATION_RETRY;
        if (!DonationReady(client) || !Kogasa_GetClientSteamId64(client, steam, sizeof(steam))
            || !Kogasa_IsSteamId64(steam)) continue;
        FormatEx(entry, sizeof(entry), "%s'%s'", ids[0] ? "," : "", steam);
        StrCat(ids, sizeof(ids), entry);
    }
    if (!ids[0]) return Plugin_Continue;

    char sql[4096];
    FormatEx(sql, sizeof(sql),
        "SELECT id,steam,gems FROM kg_rewards WHERE mail_id IS NULL AND ((LEFT(source_id,3)='pi_' AND gems IN (500,2500,5000,10000)) "
        ... "OR (LEFT(source_id,3)='sp_' AND gems=0) "
        ... "OR (LEFT(source_id,3)='in_' AND first_invoice=1 AND gems IN (1000,2000,4000))) AND steam IN (%s) "
        ... "AND NOT EXISTS (SELECT 1 FROM mail_bans WHERE steamid64=BINARY kg_rewards.steam) "
        ... "AND EXISTS (SELECT 1 FROM kg_environment WHERE singleton=1 AND mode_name='live') ORDER BY id LIMIT 30", ids);
    queryingDonations = true;
    store.Query(Rewards, sql, 1);
    return Plugin_Continue;
}

void AnnounceDonation(int client, int dollars)
{
    char tag[40] = "{cyan}", raw[32], name[256];
    ConVar color = FindConVar("sm_points_store_currency_color");
    if (color != null)
    {
        color.GetString(raw, sizeof(raw));
        TrimString(raw);
        if (raw[0]) FormatEx(tag, sizeof(tag), "{%s}", raw);
    }
    if (GetFeatureStatus(FeatureType_Native, "Filters_GetChatName") != FeatureStatus_Available
        || !Filters_GetChatName(client, name, sizeof(name)) || !name[0])
        FormatEx(name, sizeof(name), "{teamcolor}%N", client);

    bool subscription = dollars == 10 || dollars == 20 || dollars == 40;
    bool large = dollars >= 50 || dollars == 40;
    if (subscription)
    {
        // BuildAmericaName's 12 segments for this fixed title, combining adjacent identical colors.
        char plan[128];
        switch (dollars)
        {
            case 20: strcopy(plan, sizeof(plan), "\x07FFFFFFTh\x071E90FFe \x07FFFFFFLo\x071E90FFod\x07FFFFFFie\x071E90FF P\x07FF4040atri\x07FFFFFFot P\x07FF4040lan");
            case 10: strcopy(plan, sizeof(plan), "{orange}The Daniel Plan");
            case 40: strcopy(plan, sizeof(plan), "{axis}The Nigel and Onyx Plan");
        }
        PublicChat_AllEx(client, "%s[Shop] %s{default} just subscribed to %s!{default} %s",
            tag, name, plan, large ? "{axis}Holy Shit!!!" : "Thank you so much!");
    }
    else
        PublicChat_AllEx(client, "%s[Shop] %s{default} just purchased a {gold}$%d{default} Gem pack! %s",
            tag, name, dollars, large ? "{axis}Holy shit!!!" : "Thank you so much!");
    if (!SaySounds_TryPlayCommand(0, large ? "holyshit" : "xp_levelup", true, true))
        LogError("Donation sound unavailable");
}

public void OnPluginStart()
{
    pending = new StringMap();
    voteLevels = new StringMap();
    RegConsoleCmd("sm_membership", Membership);
    HookEvent("player_team", DonationTeam);
    CreateTimer(0.1, PollDonations, _, TIMER_REPEAT);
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
        store.Query(Rewards, "SELECT id,steam,gems FROM kg_rewards WHERE mail_id IS NULL AND LEFT(source_id,3)='in_' AND first_invoice=0 AND gems IN (1000,2000,4000) AND EXISTS (SELECT 1 FROM kg_environment WHERE singleton=1 AND mode_name='live') ORDER BY id LIMIT 30");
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
    if (data) queryingDonations = false;
    else polling = false;
    if (store == null || db == null || !store.IsSameConnection(db)) return;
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
        bool silent = data && amount == 0;
        if (id <= 0 || (!silent && amount != 500 && amount != 2500 && amount != 5000 && amount != 10000 && amount != 1000 && amount != 2000 && amount != 4000))
            continue;
        FormatEx(key, sizeof(key), "kg:donation:%d", id);
        int client = data ? Kogasa_FindClientBySteamId64(steam) : 0;
        if (data && !DonationReady(client)) continue;

        // Zero announcement value for renewals and private receipts.
        int info[3];
        if (pending.GetArray(key, info, sizeof(info)) && GetTime() - info[0] < 120)
            continue;
        bool queued;
        if (silent)
        {
            queued = ServerMail_SendCustomSteamId("", "kogasa.tf", steam, "Thank you for your support!",
                "Your silent donation was received. Thank you for supporting Kogasatopia!", key);
        }
        else
        {
            FormatEx(body, sizeof(body), "Thank you for supporting Kogasatopia! Redeem the attachment to collect %d Gems.", amount);
            queued = ServerMail_SendCurrencySteamId("", "kogasa.tf", steam, "Kogasatopia supporter reward", body, amount, key);
        }
        if (queued)
        {
            info[0] = GetTime();
            info[1] = data ? GetClientSerial(client) : 0;
            info[2] = data && !silent ? amount / 100 : 0;
            pending.SetArray(key, info, sizeof(info));
        }
    }
}

public void ServerMail_OnMailSendResult(const char[] key, bool success, int mailId, bool newlyCreated)
{
    int info[3];
    if (!pending.GetArray(key, info, sizeof(info))) return;
    pending.Remove(key);
    if (!success || mailId <= 0 || store == null) return;

    // If the donor left during the insert, retry the same idempotent mail
    // when they return. Only the server winning the NULL -> mail_id update
    // may broadcast, even after a retry of a previously committed insert.
    if (info[2] && !DonationReady(GetClientFromSerial(info[1]))) return;
    int id = StringToInt(key[12]);
    char sql[256];
    FormatEx(sql, sizeof(sql), "UPDATE kg_rewards SET mail_id=%d WHERE id=%d AND mail_id IS NULL "
        ... "AND EXISTS (SELECT 1 FROM kg_environment WHERE singleton=1 AND mode_name='live')", mailId, id);
    DataPack context = new DataPack();
    context.WriteCell(info[1]);
    context.WriteCell(info[2]);
    store.Query(Acknowledged, sql, context);
}

public void Acknowledged(Database db, DBResultSet rows, const char[] error, DataPack context)
{
    context.Reset();
    int serial = context.ReadCell();
    int dollars = context.ReadCell();
    delete context;
    if (error[0] || rows == null)
    {
        LogError("Supporter mail acknowledgment failed");
        return;
    }
    if (!dollars || rows.AffectedRows != 1) return;
    int client = GetClientFromSerial(serial);
    if (client > 0 && IsClientInGame(client)) AnnounceDonation(client, dollars);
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
    FormatEx(sql, sizeof(sql), "SELECT tier FROM kg_members WHERE steam='%s' AND status='active' AND suspended=0 AND until_ts>UNIX_TIMESTAMP()", steam);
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
    if (StrEqual(tier, "loodie") || StrEqual(tier, "loodie20")) PrintToChat(client, "Your membership • The Loodie Patriot Plan (subscriber1, 2x vote weight)");
    else if (StrEqual(tier, "daniel") || StrEqual(tier, "daniel10")) PrintToChat(client, "Your membership • The Daniel Plan (subscriber1, 2x vote weight)");
    else if (StrEqual(tier, "nigel")) PrintToChat(client, "Your membership • The Nigel & Onyx Plan (subscriber2, 3x vote weight)");
}
