#pragma semicolon 1
#include <sourcemod>
#include <clientprefs>
#include <sdktools>
#include <morecolors>
#pragma newdecls required

public Plugin myinfo = {
    name = "Source Micspam", author = "Kogasatopia",
    description = "Whale Concert music over the actual SourceTV slot",
    version = "1.0.0", url = ""
};

public Extension __ext_source_micspam = {
    name = "Source Micspam", file = "source_micspam.ext", autoload = 1, required = 1
};
native bool Mic_Open(int port);
native bool Mic_Frame(int account);
native bool Mic_Send(int source, int receiver);
native int Mic_Stats(int field);
native void Mic_Close();

#define DURATION 43200
Cookie muted;
int until[MAXPLAYERS+1];
bool ready[MAXPLAYERS+1];
bool running;
ConVar publisher;
ConVar codec;
ConVar enabled;
ConVar voiceEnabled;
int lastTV;
int lastAudience;

public void OnPluginStart()
{
    // The MGE process shares the plugin directory but must never receive this stream.
    int port = GetCommandLineParamInt("-port", FindConVar("hostport").IntValue);
    if (port != 27015 && !FindConVar("sv_lan").BoolValue) return;
    publisher = CreateConVar("sm_source_micspam_account", "155268469", "Publisher Steam account number for voice identity and mute handling");
    enabled = CreateConVar("sm_source_micspam", "1", "Allow music from the private Whale Concert socket");
    voiceEnabled = FindConVar("sv_voiceenable");
    codec = FindConVar("sv_voicecodec");
    muted = new Cookie("sourcemic_until", "SourceTV music mute expiry (Unix)", CookieAccess_Private);
    AddCommandListener(OnSay, "say");
    // SourceMod also dispatches !mute as its existing admin command in the
    // post hook. Never consume targeted admin actions or console invocations.
    AddCommandListener(OnMutePost, "sm_mute");
    AddCommandListener(OnSay, "say_team");
    RegConsoleCmd("sm_sourcemic", Status, "Show SourceTV music status");
    if (!Mic_Open(port)) SetFailState("Cannot open private Whale Concert input or SDKTools server");
    RegPluginLibrary("source_micspam");
    running = true;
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
    until[client] = 0;
    ready[client] = false;
}
bool IsMuteText(char[] text)
{
    TrimString(text);
    StripQuotes(text);
    TrimString(text);
    return StrEqual(text, "mute", false) || StrEqual(text, "!mute", false);
}
int ToggleExpiry(int expiry, int now)
{
    return expiry > now ? 0 : now + DURATION;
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
    if (!ready[client])
    {
        CPrintToChat(client, "{axis}[Source Micspam]{default} Preferences are loading. Try again in a moment.");
        return Plugin_Stop;
    }
    until[client] = ToggleExpiry(until[client], GetTime());
    char value[16];
    IntToString(until[client], value, sizeof(value));
    muted.Set(client, value);
    if (until[client])
        CPrintToChat(client, "{axis}[Source Micspam]{default} Muted SourceTV micspam for 12 hours. Use {gold}!mute{default} again to toggle.");
    else
        CPrintToChat(client, "{axis}[Source Micspam]{default} Unmuted SourceTV micspam. Use {gold}!mute{default} again to toggle.");
    return Plugin_Stop;
}
public Action Status(int client, int argc)
{
    ReplyToCommand(client, "[Source Micspam] Stream %s | last SourceTV #%d | last listeners %d | encoded %d | sent %d | dropped %d | mute remaining %d s",
        Mic_Stats(0) ? "connected" : "idle", lastTV, lastAudience, Mic_Stats(1), Mic_Stats(2), Mic_Stats(3),
        until[client] > GetTime() ? until[client]-GetTime() : 0);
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
    if (account <= 0 || !Mic_Frame(account)) return;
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
    if (!lastTV || (owner && (GetClientListeningFlags(owner) & VOICE_MUTED))) return;
    int now = GetTime();
    for (int i=1; i<=MaxClients; i++)
    {
        if (!ready[i] || until[i] > now || !IsClientInGame(i) || IsFakeClient(i)) continue;
        if (IsClientMuted(i,lastTV) || GetListenOverride(i,lastTV) == Listen_No) continue;
        if (owner && i != owner && (IsClientMuted(i,owner) || GetListenOverride(i,owner) == Listen_No)) continue;
        if (Mic_Send(lastTV,i)) lastAudience++;
    }
}
