#pragma semicolon 1
#include <sourcemod>
#include <clientprefs>
#include <sdktools>
#include <filters_api>
#include <database>
#include <whaletracker_api>
#include <morecolors>
#pragma newdecls required
int announcements;

// One row per received playback, independent of chat delivery and listener count.
enum struct SongPlay
{
    int timestamp;
    char token[36];
    char title[128];
    char artist[96];
}
ArrayList historyQueue;
Database historyDb;
bool historyReady;
bool historyWriting;
int historySaved;

void HistoryStart()
{
    historyQueue = new ArrayList(sizeof(SongPlay));
    Database.Connect(HistoryConnected, DB_DEFAULT_CONFIG);
}

void HistoryRetry(const char[] stage)
{
    LogError("[Source Micspam] History %s failed. Retrying with %d pending.", stage, historyQueue.Length);
    historyWriting = false;
    Db_Close(historyDb, historyReady);
    CreateTimer(DB_RECONNECT_DELAY, HistoryReconnect);
}

public Action HistoryReconnect(Handle timer)
{
    Database.Connect(HistoryConnected, DB_DEFAULT_CONFIG);
    return Plugin_Stop;
}

public void HistoryConnected(Database db, const char[] error, any data)
{
    historyDb = db;
    if (db == null || !db.SetCharset("utf8mb4"))
    {
        HistoryRetry("connection");
        return;
    }
    db.Query(HistorySchema, "CREATE TABLE IF NOT EXISTS source_micspam_history ("
        ... "id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,"
        ... "played_at INT UNSIGNED NOT NULL,"
        ... "title VARCHAR(128) NOT NULL,"
        ... "artist VARCHAR(96) NULL,"
        ... "play_token CHAR(32) CHARACTER SET ascii NOT NULL UNIQUE,"
        ... "INDEX (played_at)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4");
}

public void HistorySchema(Database db, DBResultSet results, const char[] error, any data)
{
    if (error[0])
    {
        LogError("[Source Micspam] History schema: %s", error);
        HistoryRetry("schema");
        return;
    }
    historyReady = true;
    HistoryFlush();
}

void RecordPlay(int timestamp, const char[] title, const char[] artist)
{
    SongPlay play;
    play.timestamp = timestamp;
    // Keep this ID across retries if the DB committed before a disconnect.
    FormatEx(play.token, sizeof(play.token), "%08x%08x%08x%08x", timestamp, GetURandomInt(), GetURandomInt(), GetURandomInt());
    strcopy(play.title, sizeof(play.title), title);
    strcopy(play.artist, sizeof(play.artist), artist);
    historyQueue.PushArray(play, sizeof(play));
    HistoryFlush();
}

void HistoryFlush()
{
    if (!historyReady || historyWriting || !historyQueue.Length) return;
    SongPlay play;
    historyQueue.GetArray(0, play, sizeof(play));
    char query[768];
    historyDb.Format(query, sizeof(query),
        "INSERT INTO source_micspam_history (play_token,played_at,title,artist) "
        ... "VALUES ('%s',%d,'%s',NULLIF('%s','')) ON DUPLICATE KEY UPDATE id=id",
        play.token, play.timestamp, play.title, play.artist);
    historyWriting = true;
    historyDb.Query(HistoryWritten, query);
}

public void HistoryWritten(Database db, DBResultSet results, const char[] error, any data)
{
    if (error[0])
    {
        HistoryRetry("insert");
        return;
    }
    historyWriting = false;
    historyQueue.Erase(0);
    historySaved++;
    HistoryFlush();
}


public Plugin myinfo = {
    name = "Source Micspam", author = "Kogasatopia",
    description = "Whale Concert music over the actual SourceTV slot",
    version = "1.10.0", url = ""
};

public Extension __ext_source_micspam = {
    name = "Source Micspam", file = "source_micspam.ext", autoload = 1, required = 1
};
native bool Mic_Open(int port);
native bool Mic_Frame(int account, bool compensate);
native bool Mic_Send(int source, int receiver);
native int Mic_Stats(int field, int slot=0, int userid=0);
native void Mic_Close();

#define DURATION 43200
Cookie muted;
int until[MAXPLAYERS+1];
bool ready[MAXPLAYERS+1];
bool running;
ConVar publisher;
ConVar compensate;
ConVar codec;
ConVar enabled;
ConVar voiceEnabled;
int lastTV;
int lastAudience;
float lastDelivered[MAXPLAYERS+1];
float resumeMusic[MAXPLAYERS+1];
float nextFix[MAXPLAYERS+1];
int fixCount[MAXPLAYERS+1];

public APLRes AskPluginLoad2(Handle self, bool late, char[] error, int maxlen)
{
    MarkNativeAsOptional("WhaleTracker_GetCachedRank");
    return APLRes_Success;
}

bool RankCacheAvailable()
{
    return GetFeatureStatus(FeatureType_Native, "WhaleTracker_GetCachedRank") == FeatureStatus_Available;
}

bool CanReceiveChat(int client)
{
    return IsClientInGame(client) && !IsFakeClient(client) && RankCacheAvailable()
        && WhaleTracker_GetCachedRank(client) > 0 && !Filters_UncleRestricted(client);
}

bool ReminderDue(int delivered)
{
    return delivered % 4 == 3;
}


// The authenticated desktop watches only this two-field control file.
// The publisher account stays private, and the nonce pairs a join with one RTV.
char controlFile[PLATFORM_MAX_PATH];
int waitingAccount;
int waitUntil;
int voteToken;
bool pendingTeam[MAXPLAYERS+1];

bool WriteControl(const char[] action)
{
    char tmp[PLATFORM_MAX_PATH];
    FormatEx(tmp, sizeof(tmp), "%s.tmp", controlFile);
    File f = OpenFile(tmp, "w");
    if (f == null) return false;
    bool ok = f.WriteLine("%s %d", action, voteToken);
    delete f;
    return ok && RenameFile(controlFile, tmp);
}

public void OnNativeVotesRTVPassed()
{
    if (!running || !controlFile[0] || !Mic_Stats(0) || !enabled.BoolValue || publisher.IntValue <= 0) return;
    voteToken = GetURandomInt();
    if (!WriteControl("pause"))
    {
        LogError("Could not signal RTV pause");
        return;
    }
    waitingAccount = publisher.IntValue;
    waitUntil = GetTime() + 120;
    for (int i=1; i<=MaxClients; i++) pendingTeam[i] = false;
}

bool IsPublisherJoin(int account, int team, int now)
{
    return waitingAccount > 0 && account == waitingAccount && now <= waitUntil
        && (team == 2 || team == 3);
}

void CheckPublisher(int client)
{
    if (!pendingTeam[client] || !IsClientInGame(client) || IsFakeClient(client) || !IsClientAuthorized(client)) return;
    pendingTeam[client] = false;
    if (!IsPublisherJoin(GetSteamAccountID(client), GetClientTeam(client), GetTime())
        || publisher.IntValue != waitingAccount || !enabled.BoolValue) return;
    if (!WriteControl("join")) LogError("Could not signal RTV team join");
    waitingAccount = 0;
}

public void OnClientPostAdminCheck(int client)
{
    if (running) CheckPublisher(client);
}

public void PublisherTeam(Event event, const char[] name, bool dontBroadcast)
{
    if (!waitingAccount || GetTime() > waitUntil) return;
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client) return;
    int team = event.GetInt("team");
    pendingTeam[client] = !event.GetBool("disconnect") && (team == 2 || team == 3)
        && event.GetInt("oldteam") != team;
    if (pendingTeam[client]) RequestFrame(VerifyTeam, GetClientSerial(client));
}

public void VerifyTeam(int serial)
{
    int client = GetClientFromSerial(serial);
    if (client) CheckPublisher(client);
}

public void OnPluginStart()
{
    // The MGE process shares the plugin directory but must never receive this stream.
    int port = GetCommandLineParamInt("-port", FindConVar("hostport").IntValue);
    if (port != 27015 && !FindConVar("sv_lan").BoolValue) return;
    publisher = CreateConVar("sm_source_micspam_account", "155268469", "Publisher Steam account number for permissions, track attribution and mute handling");
    enabled = CreateConVar("sm_source_micspam", "1", "Allow music from the private Whale Concert socket");
    compensate = CreateConVar("sm_source_micspam_compensate", "1", "Compensate for one sample lost per TF2 voice message", 0, true, 0.0, true, 1.0);
    voiceEnabled = FindConVar("sv_voiceenable");
    codec = FindConVar("sv_voicecodec");
    muted = new Cookie("sourcemic_until", "SourceTV music mute expiry (Unix)", CookieAccess_Private);
    AddCommandListener(OnSay, "say");
    // SourceMod also dispatches !mute as its existing admin command in the
    // post hook. Never consume targeted admin actions or console invocations.
    AddCommandListener(OnMutePost, "sm_mute");
    AddCommandListener(OnSay, "say_team");
    RegConsoleCmd("sm_musicfix", FixMusic, "Drain and resume your SourceTV music stream");
    RegConsoleCmd("sm_sourcemic", Status, "Show SourceTV music status");
    if (!Mic_Open(port)) SetFailState("Cannot open private Whale Concert input or SDKTools server");
    RegPluginLibrary("source_micspam");
    running = true;
    CreateTimer(10.0, AudioHealth, _, TIMER_REPEAT);
    if (port == 27015)
    {
        BuildPath(Path_SM, controlFile, sizeof(controlFile), "data/source_micspam.rtv");
        HookEvent("player_team", PublisherTeam, EventHookMode_Post);
    }
    StartTracks(port);
    for (int i=1; i<=MaxClients; i++)
        if (IsClientConnected(i) && AreClientCookiesCached(i)) OnClientCookiesCached(i);
}
public void OnPluginEnd()
{
    if (running) Mic_Close();
}
public void OnClientCookiesCached(int client)
{
    if (!running || IsFakeClient(client)) return;
    char value[16];
    muted.Get(client, value, sizeof(value));
    until[client] = StringToInt(value);
    ready[client] = true;
}
public void OnClientDisconnect(int client)
{
    pendingTeam[client] = false;
    lastDelivered[client] = 0.0;
    resumeMusic[client] = nextFix[client] = 0.0;
    fixCount[client] = 0;
    until[client] = 0;
    ready[client] = false;
}
bool IsMuteText(char[] text)
{
    TrimString(text);
    StripQuotes(text);
    TrimString(text);
    return StrEqual(text, "mute", false) || StrEqual(text, "!mute", false)
        || StrEqual(text, "!musicbot", false) || StrEqual(text, "!music", false);
}
// Positive cookie values remain the original ranked mute expiration.
// Negative values opt an unranked listener in until the absolute timestamp.
bool MusicAllowed(bool ranked, int expiry, int now)
{
    return ranked ? expiry <= now : expiry < -now;
}
int ToggleExpiry(bool ranked, int expiry, int now)
{
    if (ranked) return expiry > now ? 0 : now + DURATION;
    return expiry < -now ? 0 : -(now + DURATION);
}
public Action OnMutePost(int client, const char[] cmd, int argc)
{
    return (client > 0 && argc == 0 && IsChatTrigger()) ? Plugin_Stop : Plugin_Continue;
}
public Action OnSay(int client, const char[] command, int argc)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client)) return Plugin_Continue;
    char text[256];
    GetCmdArgString(text, sizeof(text));
    if (!IsMuteText(text)) return Plugin_Continue;
    if (!RankCacheAvailable()) return Plugin_Stop;
    bool ranked = WhaleTracker_GetCachedRank(client) > 0;
    if (ranked && Filters_UncleRestricted(client)) return Plugin_Stop;
    if (!ready[client])
    {
        if (ranked) CPrintToChat(client, "{axis}[Source Micspam]{default} Preferences are loading. Try again in a moment.");
        return Plugin_Stop;
    }
    until[client] = ToggleExpiry(ranked, until[client], GetTime());
    char value[16];
    IntToString(until[client], value, sizeof(value));
    muted.Set(client, value);
    if (!ranked) return Plugin_Stop;
    if (until[client])
        CPrintToChat(client, "{axis}[Source Micspam]{default} Muted SourceTV micspam for 12 hours. Use {gold}!mute{default} again to toggle.");
    else
        CPrintToChat(client, "{axis}[Source Micspam]{default} Unmuted SourceTV micspam. Use {gold}!mute{default} again to toggle.");
    return Plugin_Stop;
}
public Action FixMusic(int client, int argc)
{
    if (!running || !client || !IsClientInGame(client) || IsFakeClient(client)) return Plugin_Handled;
    float now = GetEngineTime();
    if (now < nextFix[client]) return Plugin_Handled;
    nextFix[client] = now + 10.0;
    // Only suppress delivery. Normal rank, mute and voice checks still gate resumption.
    if (Mic_Stats(0) && lastDelivered[client] > 0.0 && now - lastDelivered[client] < 3.0)
    {
        resumeMusic[client] = now + 1.0;
        fixCount[client]++;
        LogMessage("Music refresh uid=%d queue_ms=%d failed=%d loss=%.2f%% choke=%.2f%%",
            GetClientUserId(client), Mic_Stats(10), Mic_Stats(12,client,GetClientUserId(client)),
            GetClientAvgLoss(client,NetFlow_Outgoing)*100.0, GetClientAvgChoke(client,NetFlow_Outgoing)*100.0);
        if (CanReceiveChat(client))
            CPrintToChat(client, "{axis}[Source Micspam]{default} Refreshing your audio in one second.");
    }
    else if (CanReceiveChat(client))
        CPrintToChat(client, "{axis}[Source Micspam]{default} No recent music to refresh.");
    return Plugin_Handled;
}

// Once per window, never in the encoder or per-recipient send path.
public Action AudioHealth(Handle timer)
{
    static int previous[10];
    static bool connected;
    bool active = Mic_Stats(0) != 0;
    if (!active && !connected && Mic_Stats(1) == previous[1]) return Plugin_Continue;
    connected = active;
    int delta[10];
    for (int field=1; field<=9; field++)
    {
        if (field==6) continue;
        int value = Mic_Stats(field);
        delta[field] = value - previous[field];
        previous[field] = value;
    }
    float now = GetEngineTime(), loss, choke;
    int autoDrains;
    for (int i=1; i<=MaxClients; i++)
    {
        if (!lastDelivered[i] || now-lastDelivered[i]>10.0 || !IsClientInGame(i) || IsFakeClient(i)) continue;
        float l = GetClientAvgLoss(i,NetFlow_Outgoing);
        float c = GetClientAvgChoke(i,NetFlow_Outgoing);
        if (l>loss) loss=l;
        if (c>choke) choke=c;
        autoDrains += Mic_Stats(14,i,GetClientUserId(i));
    }
    LogMessage("Music health active=%d frames=%d sends=%d drops=%d rejects=%d noid=%d underflows=%d rebuffers=%d late=%d queue_ms=%d peak=%d input_gap_ms=%d pump_gap_ms=%d max_loss=%.2f%% max_choke=%.2f%% listener_drain_total=%d",
        active,delta[1],delta[2],delta[3],delta[4],delta[5],delta[7],delta[8],delta[9],
        Mic_Stats(10),Mic_Stats(15),Mic_Stats(16),Mic_Stats(17),loss*100.0,choke*100.0,autoDrains);
    return Plugin_Continue;
}

public Action Status(int client, int argc)
{
    if (client && !CanReceiveChat(client)) return Plugin_Handled;
    ReplyToCommand(client, "[Source Micspam] Stream %s | last SourceTV #%d | last listeners %d | encoded %d | sent %d | dropped %d | mute remaining %d s",
        Mic_Stats(0) ? "connected" : "idle", lastTV, lastAudience, Mic_Stats(1), Mic_Stats(2), Mic_Stats(3),
        until[client] > GetTime() ? until[client]-GetTime() : 0);
    if (!client) PrintToServer("Voice ID %s | frames without ID %d | send failures %d",
        Mic_Stats(6) ? "game server" : "unavailable", Mic_Stats(5), Mic_Stats(4));
    if (!client) PrintToServer("Music queue %d ms | underflows %d | rebuffers %d | late ticks %d | drift corrections %d",
        Mic_Stats(10), Mic_Stats(7), Mic_Stats(8), Mic_Stats(9), Mic_Stats(11));
    if (!client)
    {
        for (int i=1; i<=MaxClients; i++)
        {
            if (!IsClientInGame(i) || IsFakeClient(i) || !lastDelivered[i]) continue;
            int uid = GetClientUserId(i);
            PrintToServer("Music #%d | failed %d | gap frames signalled %d | auto drains %d | manual %d | net loss %.2f%% choke %.2f%%",
                uid, Mic_Stats(12,i,uid), Mic_Stats(13,i,uid), Mic_Stats(14,i,uid), fixCount[i],
                GetClientAvgLoss(i,NetFlow_Outgoing)*100.0, GetClientAvgChoke(i,NetFlow_Outgoing)*100.0);
        }
    }
    if (!client && historyQueue != null) PrintToServer("Song history %s | saved %d | pending %d", historyReady ? "ready" : "waiting", historySaved, historyQueue.Length);
    if (!client) PrintToServer("Music sample compensation %d | track drains %d", compensate.BoolValue, Mic_Stats(18));
    if (!client) PrintToServer("Track announcements %d | rank cache %s",announcements, RankCacheAvailable() ? "ready" : "unavailable");
    return Plugin_Handled;
}
public void OnMapEnd()
{
    lastTV = 0;
    lastAudience = 0;
}
public void OnGameFrame()
{
    if (!running) return;
    int account = publisher.IntValue;
    if (account <= 0 || !Mic_Frame(account, compensate.BoolValue)) return;
    lastAudience = 0;
    lastTV = 0;
    char name[32];
    codec.GetString(name, sizeof(name));
    if (!enabled.BoolValue || !StrEqual(name, "steam", false) || !voiceEnabled.BoolValue) return;
    int owner;
    for (int i=1; i<=MaxClients; i++)
    {
        if (!IsClientInGame(i)) continue;
        if (IsClientSourceTV(i)) lastTV = i;
        else if (!IsFakeClient(i) && IsClientAuthorized(i) && GetSteamAccountID(i) == account) owner = i;
    }
    if (!lastTV || !RankCacheAvailable() || (owner && (GetClientListeningFlags(owner) & VOICE_MUTED))) return;
    int now = GetTime();
    float clock = GetEngineTime();
    for (int i=1; i<=MaxClients; i++)
    {
        if (clock < resumeMusic[i]) continue;
        if (!ready[i] || !IsClientInGame(i) || IsFakeClient(i)) continue;
        if (IsClientMuted(i,lastTV) || GetListenOverride(i,lastTV) == Listen_No) continue;
        if (owner && i != owner && (IsClientMuted(i,owner) || GetListenOverride(i,owner) == Listen_No)) continue;
        if (!MusicAllowed(WhaleTracker_GetCachedRank(i) > 0, until[i], now)) continue;
        if (Mic_Send(lastTV,i))
        {
            lastDelivered[i] = GetEngineTime();
            lastAudience++;
        }
    }
}

bool TrackListener(int i,int tv,int owner)
{
    if (!ready[i] || until[i]>GetTime() || !lastDelivered[i] || GetEngineTime()-lastDelivered[i]>1.0) return false;
    if (IsClientMuted(i,tv) || GetListenOverride(i,tv)==Listen_No) return false;
    return !owner || i==owner || (!IsClientMuted(i,owner) && GetListenOverride(i,owner)!=Listen_No);
}

char trackFile[PLATFORM_MAX_PATH];

void StartTracks(int port)
{
    if (port != 27015) return;
    HistoryStart();
    BuildPath(Path_SM, trackFile, sizeof(trackFile), "data/source_micspam.track");
    CreateTimer(0.25, ReadTrack, _, TIMER_REPEAT);
}

// Fit the final SayText2 byte limit without splitting a UTF-8 character.
void LimitText(char[] text, int bytes)
{
    if (strlen(text) <= bytes) return;
    while (bytes > 0 && (text[bytes] & 0xC0) == 0x80) bytes--;
    text[bytes] = 0;
}

void FormatTrack(char[] text, const char[] rendered, char[] title, char[] artist, const char[] color)
{
    if (artist[0])
        FormatEx(text, MAX_BUFFER_LENGTH, "{axis}[Source Micspam] %s{default} is now playing {%s}%s{default} by {lightgreen}%s{default}", rendered, color, title, artist);
    else
        FormatEx(text, MAX_BUFFER_LENGTH, "{axis}[Source Micspam] %s{default} is now playing {%s}%s{default}", rendered, color, title);
    CReplaceColorCodes(text);
}

public Action ReadTrack(Handle timer)
{
    if (!Mic_Stats(0) || !FileExists(trackFile)) return Plugin_Continue;
    File file = OpenFile(trackFile, "r");
    if (file == null) return Plugin_Continue;
    char stamp[32], title[128], artist[96];
    bool valid = file.ReadLine(stamp,sizeof(stamp)) && file.ReadLine(title,sizeof(title)) && file.ReadLine(artist,sizeof(artist));
    // The original sender supplies just title and artist.
    char color[32];
    if (valid && file.ReadLine(color,sizeof(color))) TrimString(color);
    if (!color[0] || !CColorExists(color)) strcopy(color,sizeof(color),"gold");
    delete file;
    if (!DeleteFile(trackFile) || !valid) return Plugin_Continue;
    TrimString(title);
    TrimString(artist);
    int age = GetTime() - StringToInt(stamp);
    if (age < 0 || age > 3 || !title[0] || !enabled.BoolValue || !voiceEnabled.BoolValue) return Plugin_Continue;
    RecordPlay(StringToInt(stamp), title, artist);
    int owner, tv;
    for (int i=1; i<=MaxClients; i++)
    {
        if (!IsClientInGame(i)) continue;
        if (IsClientSourceTV(i)) tv = i;
        else if (!IsFakeClient(i) && IsClientAuthorized(i) && GetSteamAccountID(i)==publisher.IntValue) owner = i;
    }
    if (!tv || !RankCacheAvailable() || (owner && (GetClientListeningFlags(owner) & VOICE_MUTED))) return Plugin_Continue;
    char rendered[256], text[MAX_BUFFER_LENGTH];
    if (owner) Filters_GetChatName(owner, rendered, sizeof(rendered));
    else if (publisher.IntValue == 155268469)
        Filters_GetSteamIdChatName("76561198115534197", "SourceTV", rendered, sizeof(rendered));
    if (!rendered[0]) strcopy(rendered,sizeof(rendered),"SourceTV");
    FormatTrack(text,rendered,title,artist,color);
    if (strlen(text) > 250)
    {
        // Per-letter gradients can exhaust the entire chat line.
        if (owner)
        {
            char token[40], plain[MAX_NAME_LENGTH], steam[32];
            GetClientName(owner,plain,sizeof(plain));
            GetClientAuthId(owner,AuthId_SteamID64,steam,sizeof(steam));
            Filters_GetSteamIdColorTag(steam,token,sizeof(token));
            FormatEx(rendered,sizeof(rendered),"%s%s",token,plain);
        }
        else if (strlen(rendered)>75) strcopy(rendered,sizeof(rendered),"SourceTV");
        LimitText(title,70);
        LimitText(artist,38);
        FormatTrack(text,rendered,title,artist,color);
    }
    LimitText(text,250);
    int count;
    for (int i=1; i<=MaxClients; i++)
    {
        if (!CanReceiveChat(i)) continue;
        if (!TrackListener(i,tv,owner)) continue;
        CSendMessage(i,text);
        if (ReminderDue(announcements)) CPrintToChat(i,"Use !mute to mute SourceTV");
        count++;
    }
    if (count) announcements++;
    return Plugin_Continue;
}
