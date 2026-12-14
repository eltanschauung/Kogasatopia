#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <clientprefs>
#include <textparse>

#include <tf2_stocks>

#include <morecolors>

#undef REQUIRE_PLUGIN
#include <dgm_api>
#include <filters_api>
#include <saysounds>
#include <whaletracker_api>
#include <weapons>
#define REQUIRE_PLUGIN
#include <plugin_statistics>

#include "include/chat_colors.inc"
#include "include/steam_identity.inc"
#include "include/strings.inc"
#include "include/tf2_classes.inc"

#define WHALE_KILLSTREAK_BONUS_INTERVAL 5
#define WHALE_MULTIKILL_MIN_LEVEL 2
#define WHALE_MULTIKILL_MAX_LEVEL 5
#define ANNOUNCER_CONFIG_FILE "configs/announcers.cfg"
#define ANNOUNCER_MAX_COMMAND_NAME 64
#define ANNOUNCER_MAX_GROUP_NAME 32
#define ANNOUNCER_GROUP_PREF_VALUE 512
#define ANNOUNCER_GROUP_COOKIE "announcers_disabled_groups"
#define MULTIKILL_LOG_FILE "logs/announcers_multikill.log"
#define ANNOUNCER_SOUND_LIBRARY "saysounds"
#define ANNOUNCER_SOUND_NATIVE "SaySounds_PlayCommand"
#define ANNOUNCER_SOUND_PLAY_AS_NATIVE "SaySounds_PlayCommandAs"
#define ANNOUNCER_SOUND_CAN_USE_NATIVE "SaySounds_CanClientUseCommand"
#define ANNOUNCER_SOUND_IS_PAID_NATIVE "SaySounds_IsCommandPaid"
#define ANNOUNCER_SOUND_GET_GROUP_NATIVE "SaySounds_GetCommandGroup"
#define DGM_CAPACITY_NATIVE "DGM_ServerCapacitycheck"

static const char g_KillstreakLabels[][] =
{
    "on a killing spree", "on a rampage", "dominating",
    "unstoppable", "godlike", "GODLIKE"
};

static const char g_KillstreakCommands[][] =
{
    "killingspree", "rampage", "dominating",
    "unstoppable", "godlike", "holyshit"
};

static const char g_MultikillLabels[][] =
{
    "double-kill", "triple-kill", "megakill", "MONSTER KILL"
};

enum AnnouncerConfigMode
{
    AnnouncerConfig_None = 0,
    AnnouncerConfig_Killstreaks,
    AnnouncerConfig_Multikills,
    AnnouncerConfig_ShutdownYours,
    AnnouncerConfig_ShutdownTheirs,
    AnnouncerConfig_MedicDrops,
    AnnouncerConfig_Airshots,
    AnnouncerConfig_MeleeKills,
    AnnouncerConfig_RespawnCountdown,
    AnnouncerConfig_RespawnSound,
    AnnouncerConfig_UberTeam,
    AnnouncerConfig_UberEnemy,
    AnnouncerConfig_UberYou
}

ConVar g_cvMultikillsChat = null;
ConVar g_cvStreaksChat = null;
ConVar g_cvStreakEndsChat = null;
ConVar g_cvStreakEndMin = null;
ConVar g_cvShutdownMin = null;
ConVar g_cvKillstreakBroadcastMin = null;
ConVar g_cvPlayercountThreshold = null;
ConVar g_cvKillstreaksEnabled = null;
ConVar g_cvMultikillsEnabled = null;
ConVar g_cvKillstreaksSound = null;
ConVar g_cvMultikillsSound = null;
ConVar g_cvMultikillBroadcastMin = null;
ConVar g_cvMultikillRollupWindow = null;
ConVar g_cvStatisticsLogging = null;
ConVar g_cvMultikillFileLogging = null;
StringMap g_KillstreakSoundMap = null;
StringMap g_MultikillSoundMap = null;
StringMap g_ShutdownSoundMap = null;
StringMap g_ShutdownTheirsSoundMap = null;
StringMap g_MedicDropSoundMap = null;
StringMap g_AirshotSoundMap = null;
StringMap g_MeleeKillSoundMap = null;
char g_RespawnCountdown[ANNOUNCER_MAX_COMMAND_NAME];
char g_RespawnSound[ANNOUNCER_MAX_COMMAND_NAME];
StringMap g_UberSoundMaps[3]; // teammate, enemy, self/patient
AnnouncerConfigMode g_ConfigMode = AnnouncerConfig_None;
int g_ConfigDepth = 0;
int g_ConfigLevel = 0;
Handle g_hMultikillRollupTimer[MAXPLAYERS + 1];
int g_iPendingMultikillKills[MAXPLAYERS + 1];
int g_iPendingMultikillUserId[MAXPLAYERS + 1];
int g_iPendingMultikillSerial[MAXPLAYERS + 1];
Handle g_hAnnouncerGroupsCookie = INVALID_HANDLE;
StringMap g_DisabledAnnouncerGroups[MAXPLAYERS + 1];

public Plugin myinfo =
{
    name = "Announcers",
    author = "Kogasatopia",
    description = "Announcement handlers for shared gameplay events.",
    version = "1.1.1",
    url = ""
};

public void OnPluginStart()
{
    g_KillstreakSoundMap = new StringMap();
    g_MultikillSoundMap = new StringMap();
    g_ShutdownSoundMap = new StringMap();
    g_ShutdownTheirsSoundMap = new StringMap();
    g_MedicDropSoundMap = new StringMap();
    g_AirshotSoundMap = new StringMap();
    g_MeleeKillSoundMap = new StringMap();
    for(int i=0;i<sizeof(g_UberSoundMaps);i++)g_UberSoundMaps[i]=new StringMap();
    HookEvent("player_chargedeployed",Announcer_UberDeployed,EventHookMode_Post);
    g_hAnnouncerGroupsCookie = RegClientCookie(
        ANNOUNCER_GROUP_COOKIE,
        "Disabled paid announcer sound groups.",
        CookieAccess_Private
    );

    for (int i = 1; i <= MaxClients; i++)
    {
        g_DisabledAnnouncerGroups[i] = new StringMap();
    }

    RegConsoleCmd("sm_announcers", Command_Announcers, "Configure paid announcer sound packs.");
    RegConsoleCmd("sm_announcer", Command_Announcers, "Configure paid announcer sound packs.");

    g_cvStatisticsLogging = CreateConVar(
        "announcers_statistics_logging",
        "1",
        "Write structured announcer events through plugin statistics.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );
    g_cvMultikillFileLogging = CreateConVar(
        "announcers_multikill_file_logging",
        "0",
        "Also write multikill announcements to logs/announcers_multikill.log.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvKillstreaksEnabled = CreateConVar(
        "announcers_killstreaks_enabled",
        "1",
        "Enable killstreak announcements.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );
    g_cvMultikillsEnabled = CreateConVar(
        "announcers_multikills_enabled",
        "1",
        "Enable multikill announcements.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );
    g_cvKillstreaksSound = CreateConVar(
        "announcers_killstreaks_sound",
        "1",
        "Play SaySounds for killstreak announcements.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );
    g_cvMultikillsSound = CreateConVar(
        "announcers_multikills_sound",
        "1",
        "Play SaySounds for multikill announcements.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );
    g_cvMultikillBroadcastMin = CreateConVar(
        "announcers_multikill_broadcast_min",
        "3",
        "Minimum multikill value required to broadcast the announcement.",
        FCVAR_NONE,
        true,
        1.0
    );
    g_cvMultikillRollupWindow = CreateConVar(
        "announcers_multikill_rollup_window",
        "4.0",
        "Seconds to wait for higher multikill levels before announcing the latest one.",
        FCVAR_NONE,
        true,
        0.1
    );
    g_cvMultikillsChat = CreateConVar(
        "announcers_multikills_chat",
        "1",
        "Show multikill announcements in chat. 0 = center text, 1 = chat.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );
    g_cvStreaksChat = CreateConVar(
        "announcers_streaks_chat",
        "0",
        "Show killstreak announcements in chat. 0 = center text, 1 = chat.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );
    g_cvStreakEndsChat = CreateConVar(
        "announcers_streak_ends_chat",
        "1",
        "Show killstreak-end announcements in chat. 0 = center text, 1 = chat.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );
    g_cvStreakEndMin = CreateConVar(
        "announcers_streak_end_min",
        "7",
        "Minimum ended killstreak value required to broadcast a shutdown announcement.",
        FCVAR_NONE,
        true,
        1.0
    );
    g_cvShutdownMin = CreateConVar(
        "announcers_shutdown_min",
        "10",
        "Minimum ended killstreak value required to play the shutdown sound to everyone.",
        FCVAR_NONE,
        true,
        1.0
    );
    g_cvKillstreakBroadcastMin = CreateConVar(
        "announcers_killstreak_broadcast_min",
        "10",
        "Minimum killstreak value required to broadcast the milestone to everyone.",
        FCVAR_NONE,
        true,
        1.0
    );
    g_cvPlayercountThreshold = CreateConVar(
        "announcers_playercount_threshold",
        "0.50",
        "Capacity ratio threshold used for low/high population announcement routing.",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    LoadAnnouncerConfig();

    for (int client = 1; client <= MaxClients; client++)
    {
        if (IsClientInGame(client) && AreClientCookiesCached(client))
        {
            LoadAnnouncerGroupPreferences(client);
        }
    }
}

public void OnConfigsExecuted()
{
    LoadAnnouncerConfig();
}

public void OnPluginEnd()
{
    for(int i=0;i<sizeof(g_UberSoundMaps);i++)
    {
        ClearSoundMap(g_UberSoundMaps[i]);delete g_UberSoundMaps[i];g_UberSoundMaps[i]=null;
    }
    ClearAllMultikillRollups();
    ClearSoundMap(g_KillstreakSoundMap);
    ClearSoundMap(g_MultikillSoundMap);
    ClearSoundMap(g_ShutdownSoundMap);
    ClearSoundMap(g_ShutdownTheirsSoundMap);
    ClearSoundMap(g_MedicDropSoundMap);
    ClearSoundMap(g_AirshotSoundMap);
    ClearSoundMap(g_MeleeKillSoundMap);

    if (g_KillstreakSoundMap != null)
    {
        delete g_KillstreakSoundMap;
        g_KillstreakSoundMap = null;
    }

    if (g_MultikillSoundMap != null)
    {
        delete g_MultikillSoundMap;
        g_MultikillSoundMap = null;
    }

    if (g_ShutdownSoundMap != null)
    {
        delete g_ShutdownSoundMap;
        g_ShutdownSoundMap = null;
    }

    if (g_ShutdownTheirsSoundMap != null)
    {
        delete g_ShutdownTheirsSoundMap;
        g_ShutdownTheirsSoundMap = null;
    }

    if (g_MedicDropSoundMap != null)
    {
        delete g_MedicDropSoundMap;
        g_MedicDropSoundMap = null;
    }

    if (g_AirshotSoundMap != null)
    {
        delete g_AirshotSoundMap;
        g_AirshotSoundMap = null;
    }

    delete g_MeleeKillSoundMap;
    g_MeleeKillSoundMap = null;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_DisabledAnnouncerGroups[i] != null)
        {
            delete g_DisabledAnnouncerGroups[i];
            g_DisabledAnnouncerGroups[i] = null;
        }
    }

}

public void OnMapEnd()
{
    ClearAllMultikillRollups();
}

public void OnClientDisconnect(int client)
{
    ClearMultikillRollup(client);
    ClearAnnouncerGroupPreferences(client);
}

public void OnClientPutInServer(int client)
{
    EnsureAnnouncerGroupPreferenceMap(client);
    ClearAnnouncerGroupPreferences(client);

    if (AreClientCookiesCached(client))
    {
        LoadAnnouncerGroupPreferences(client);
    }
}

public void OnClientCookiesCached(int client)
{
    LoadAnnouncerGroupPreferences(client);
}

public APLRes AskPluginLoad2(Handle self, bool late, char[] error, int err_max)
{
    RegPluginLibrary("announcers");
    CreateNative("Announcers_IsGroupEnabled", Native_IsAnnouncerGroupEnabled);
    CreateNative("Announcers_PlayAirshot", Native_PlayAirshot);
    MarkNativeAsOptional(ANNOUNCER_SOUND_NATIVE);
    MarkNativeAsOptional(ANNOUNCER_SOUND_PLAY_AS_NATIVE);
    MarkNativeAsOptional(ANNOUNCER_SOUND_CAN_USE_NATIVE);
    MarkNativeAsOptional(ANNOUNCER_SOUND_IS_PAID_NATIVE);
    MarkNativeAsOptional(ANNOUNCER_SOUND_GET_GROUP_NATIVE);
    MarkNativeAsOptional(DGM_CAPACITY_NATIVE);
    MarkNativeAsOptional("DGM_CurrentNormalizedMap");
    MarkNativeAsOptional("DGM_NormalizeMapName");
    MarkNativeAsOptional("DGM_GetGameModeKey");
    MarkNativeAsOptional("Filters_GetChatName");
    return APLRes_Success;
}

public void SaySounds_OnRespawnCue(int client, int seconds)
{
    if (!IsHumanAnnouncerClient(client) || !AreClientCookiesCached(client)
        || !CanInspectSaySoundGroups()
        || GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_NATIVE) != FeatureStatus_Available)
        return;

    char command[ANNOUNCER_MAX_COMMAND_NAME];
    strcopy(command, sizeof(command), seconds == 0 ? g_RespawnSound : g_RespawnCountdown);
    char group[ANNOUNCER_MAX_GROUP_NAME];
    // API playback bypasses payment, so enforce ownership before requesting it.
    if (GetOwnedRespawnGroup(client, command, group, sizeof(group)) && !IsAnnouncerGroupDisabled(client, group))
        SaySounds_PlayCommand(client, command, false);
}

static bool GetOwnedRespawnGroup(int client, const char[] command, char[] group, int size)
{
    return command[0] && SaySounds_IsCommandPaid(command)
        && SaySounds_GetCommandGroup(command, group, size)
        && SaySounds_CanClientUseCommand(client, command);
}

static void AddRespawnAnnouncerGroups(int client, ArrayList groups)
{
    char group[ANNOUNCER_MAX_GROUP_NAME];
    if (GetOwnedRespawnGroup(client, g_RespawnCountdown, group, sizeof(group)))
        AddUniqueAnnouncerGroup(groups, group);
    if (GetOwnedRespawnGroup(client, g_RespawnSound, group, sizeof(group)))
        AddUniqueAnnouncerGroup(groups, group);
}

public int Native_PlayAirshot(Handle plugin, int numParams)
{
    int attacker = GetNativeCell(1);
    int victim = GetNativeCell(2);
    return PlayAnnouncerKillSound(g_AirshotSoundMap, attacker, victim);
}

public void Weapons_OnMeleeKill(int attacker, int victim, int weapon)
{
    #pragma unused weapon
    PlayAnnouncerKillSound(g_MeleeKillSoundMap, attacker, victim);
}

bool PlayAnnouncerKillSound(StringMap soundMap, int attacker, int victim)
{
    if (!IsValidAnnouncerClient(attacker)
        || !IsValidAnnouncerClient(victim)
        || !Announcer_ShouldPlaySound(true))
    {
        return false;
    }

    char commandName[ANNOUNCER_MAX_COMMAND_NAME];
    if (!GetAnnouncerSoundCommand(soundMap, 0, "", attacker,
        commandName, sizeof(commandName)))
    {
        return false;
    }

    StringMap choices = new StringMap();
    bool played;
    for (int viewer = 1; viewer <= MaxClients; viewer++)
        if (IsHumanAnnouncerClient(viewer)) played = Announcer_PlaySound(viewer, attacker, commandName, choices) || played;
    delete choices;
    return played;
}

public void Announcer_UberDeployed(Event event,const char[] name,bool dontBroadcast)
{
    int medic=GetClientOfUserId(event.GetInt("userid")),patient=GetClientOfUserId(event.GetInt("targetid"));
    if(!IsHumanAnnouncerClient(medic) || !Announcer_ShouldPlaySound(true))return;
    char commands[3][ANNOUNCER_MAX_COMMAND_NAME];
    for(int i=0;i<sizeof(g_UberSoundMaps);i++)
        GetAnnouncerSoundCommand(g_UberSoundMaps[i],0,"",medic,commands[i],sizeof(commands[]));
    int team=GetClientTeam(medic);
    StringMap choices = new StringMap();
    for(int listener=1;listener<=MaxClients;listener++)
    {
        if(!IsHumanAnnouncerClient(listener) || GetClientTeam(listener)<2)continue;
        int category=listener==medic || listener==patient ? 2 : (GetClientTeam(listener)==team ? 0 : 1);
        if(commands[category][0])Announcer_PlaySound(listener,medic,commands[category],choices);
    }
    delete choices;
}

public int Native_IsAnnouncerGroupEnabled(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (!IsHumanAnnouncerClient(client)
        || !IsClientInGame(client)
        || !AreClientCookiesCached(client)
        || !CanInspectSaySoundGroups())
    {
        return false;
    }

    char requestedGroup[ANNOUNCER_MAX_GROUP_NAME];
    GetNativeString(2, requestedGroup, sizeof(requestedGroup));
    TrimString(requestedGroup);
    Strings_ToLower(requestedGroup, sizeof(requestedGroup));
    if (!requestedGroup[0] || IsAnnouncerGroupDisabled(client, requestedGroup))
    {
        return false;
    }

    ArrayList groups = new ArrayList(ByteCountToCells(ANNOUNCER_MAX_GROUP_NAME));
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_KillstreakSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_MultikillSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_ShutdownSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_ShutdownTheirsSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_MedicDropSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_AirshotSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_MeleeKillSoundMap);
    AddRespawnAnnouncerGroups(client, groups);
    for(int i=0;i<sizeof(g_UberSoundMaps);i++)AddPurchasedAnnouncerGroupsFromMap(client,groups,g_UberSoundMaps[i]);

    bool enabled = false;
    char groupName[ANNOUNCER_MAX_GROUP_NAME];
    for (int i = 0; i < groups.Length; i++)
    {
        groups.GetString(i, groupName, sizeof(groupName));
        if (StrEqual(groupName, requestedGroup, false))
        {
            enabled = true;
            break;
        }
    }

    delete groups;
    return enabled;
}

public Action Command_Announcers(int client, int args)
{
    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    if (!AreClientCookiesCached(client))
    {
        PrintToChat(client, "[Announcers] Preferences are loading. Try again in a moment.");
        return Plugin_Handled;
    }

    ShowAnnouncerGroupsMenu(client);
    return Plugin_Handled;
}

void ShowAnnouncerGroupsMenu(int client)
{
    if (!CanInspectSaySoundGroups())
    {
        PrintToChat(client, "[Announcers] Saysound ownership info is not available right now.");
        return;
    }

    ArrayList groups = new ArrayList(ByteCountToCells(ANNOUNCER_MAX_GROUP_NAME));
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_KillstreakSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_MultikillSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_ShutdownSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_ShutdownTheirsSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_MedicDropSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_AirshotSoundMap);
    AddPurchasedAnnouncerGroupsFromMap(client, groups, g_MeleeKillSoundMap);
    AddRespawnAnnouncerGroups(client, groups);
    for(int i=0;i<sizeof(g_UberSoundMaps);i++)AddPurchasedAnnouncerGroupsFromMap(client,groups,g_UberSoundMaps[i]);

    if (groups.Length == 0)
    {
        delete groups;
        PrintToChat(client, "[Announcers] No purchased announcer sound packs are available.");
        return;
    }

    Menu menu = new Menu(MenuHandler_AnnouncerGroups);
    menu.SetTitle("Announcers");

    char groupName[ANNOUNCER_MAX_GROUP_NAME];
    char display[96];
    for (int i = 0; i < groups.Length; i++)
    {
        groups.GetString(i, groupName, sizeof(groupName));
        Format(display, sizeof(display), "%s (%s)", groupName, IsAnnouncerGroupDisabled(client, groupName) ? "Disabled" : "Enabled");
        menu.AddItem(groupName, display);
    }

    delete groups;
    menu.ExitButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

public int MenuHandler_AnnouncerGroups(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_Select)
    {
        if (client <= 0 || !IsClientInGame(client))
        {
            return 0;
        }

        char groupName[ANNOUNCER_MAX_GROUP_NAME];
        menu.GetItem(item, groupName, sizeof(groupName));

        bool disabled = !IsAnnouncerGroupDisabled(client, groupName);
        SetAnnouncerGroupDisabled(client, groupName, disabled);
        SaveAnnouncerGroupPreferences(client);
        PrintToChat(client, "[Announcers] %s %s.", groupName, disabled ? "disabled" : "enabled");
        ShowAnnouncerGroupsMenu(client);
    }
    else if (action == MenuAction_End)
    {
        delete menu;
    }

    return 0;
}

public void OnKillstreak(int client, int killstreak)
{
    if (!IsValidAnnouncerClient(client))
    {
        return;
    }

    LogAnnouncerEvent(client, 0, "killstreak", killstreak);

    if (!g_cvKillstreaksEnabled.BoolValue)
    {
        return;
    }

    char clientName[MAX_NAME_LENGTH];
    GetClientName(client, clientName, sizeof(clientName));
    AnnounceKillstreakMilestone(client, clientName, killstreak);
}

public void OnKillstreakEnd(int attacker, int victim, int killstreak)
{
    if (!IsValidAnnouncerClient(victim))
    {
        return;
    }

    LogAnnouncerEvent(victim, attacker, "killstreak_end", killstreak);

    if (!g_cvKillstreaksEnabled.BoolValue)
    {
        return;
    }

    // The five-kill audio tier must not be gated by the chat announcement minimum.
    PlayShutdownSounds(attacker, victim, killstreak);
    AnnounceKillstreakEnd(victim, killstreak);
}

public void OnMultikill(int client, int kills)
{
    QueueMultikillRollup(client, kills);
}

public void OnMedicDrop(int attacker, int medic)
{
    if (IsValidAnnouncerClient(medic))
    {
        LogAnnouncerEvent(medic, attacker, "medic_drop", 1);
    }

    PlayMedicDropSound(attacker, medic);
}

void AnnounceKillstreakMilestone(int client, const char[] clientName, int killstreak, bool playSound = true)
{
    char label[32], commandName[32];
    if (!GetKillstreakAnnouncement(client, killstreak, label, sizeof(label), commandName, sizeof(commandName)))
    {
        return;
    }

    char message[128];
    Format(message, sizeof(message), "%s is %s! (%d)", clientName, label, killstreak);

    int target = 0;
    int broadcastMinimum = 10;
    if (g_cvKillstreakBroadcastMin != null)
    {
        broadcastMinimum = g_cvKillstreakBroadcastMin.IntValue;
    }

    if (killstreak < broadcastMinimum)
    {
        target = client;
    }

    bool useSound = playSound && g_cvKillstreaksSound.BoolValue && commandName[0] != '\0';
    Announcer_Announce(target, client, commandName, Announcer_ShouldPlaySound(useSound), g_cvStreaksChat.BoolValue, message);
}

void AnnounceKillstreakEnd(int client, int killstreak)
{
    int minimumKillstreak = 7;
    if (g_cvStreakEndMin != null)
    {
        minimumKillstreak = g_cvStreakEndMin.IntValue;
    }

    if (killstreak < minimumKillstreak)
    {
        return;
    }

    if (g_cvStreakEndsChat.BoolValue)
    {
        char displayName[256];
        GetClientChatDisplayName(client, displayName, sizeof(displayName));
        for (int viewer = 1; viewer <= MaxClients; viewer++)
            if (IsHumanAnnouncerClient(viewer))
                CPrintToChatEx(viewer, client, "%s{default}'s killstreak was shut down! (%d)", displayName, killstreak);
        return;
    }

    char clientName[MAX_NAME_LENGTH];
    GetClientName(client, clientName, sizeof(clientName));
    for (int viewer = 1; viewer <= MaxClients; viewer++)
        if (IsHumanAnnouncerClient(viewer))
            PrintCenterText(viewer, "%s's killstreak was shut down! (%d)", clientName, killstreak);
}

void PlayShutdownSounds(int attacker, int victim, int killstreak)
{
    if (!Announcer_ShouldPlaySound(true))
    {
        return;
    }

    int shutdownMinimum = 10;
    if (g_cvShutdownMin != null)
    {
        shutdownMinimum = g_cvShutdownMin.IntValue;
    }

    bool attackerIsEnemy = attacker != victim
        && IsHumanAnnouncerClient(attacker)
        && GetClientTeam(attacker) != GetClientTeam(victim);

    StringMap choices = new StringMap();
    char yoursCommand[ANNOUNCER_MAX_COMMAND_NAME];
    bool haveYours = GetShutdownSoundCommand(
        g_ShutdownSoundMap, victim, killstreak, yoursCommand, sizeof(yoursCommand), choices);
    char theirsCommand[ANNOUNCER_MAX_COMMAND_NAME];
    bool haveTheirs = attackerIsEnemy && GetShutdownSoundCommand(
        g_ShutdownTheirsSoundMap, attacker, killstreak, theirsCommand, sizeof(theirsCommand), choices);

    // Keep the existing high-streak broadcast, but give the killer their own
    // perspective and let both participants hear their sound below that limit.
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsHumanAnnouncerClient(client))
        {
            continue;
        }

        if (attackerIsEnemy && client == attacker)
        {
            if (haveTheirs)
            {
                Announcer_PlaySound(client, attacker, theirsCommand, choices);
            }
            continue;
        }

        if (client == victim || killstreak >= shutdownMinimum)
        {
            Announcer_PlayShutdownYoursForClient(client, victim, killstreak,
                yoursCommand, haveYours, choices);
        }
    }
    delete choices;
}

static bool Announcer_PlayShutdownYoursForClient(
    int listener,
    int victim,
    int killstreak,
    const char[] sourceCommand,
    bool haveSourceCommand,
    StringMap choices)
{
    if (haveSourceCommand)
    {
        return Announcer_PlaySound(listener, victim, sourceCommand, choices);
    }

    char commandName[ANNOUNCER_MAX_COMMAND_NAME];
    if (!GetShutdownSoundCommand(g_ShutdownSoundMap, listener, killstreak,
        commandName, sizeof(commandName), choices))
    {
        return false;
    }

    return Announcer_PlaySound(listener, listener, commandName, choices);
}

void PlayMedicDropSound(int attacker, int medic)
{
    if (!IsValidAnnouncerClient(medic) || !Announcer_ShouldPlaySound(true))
    {
        return;
    }

    char commandName[ANNOUNCER_MAX_COMMAND_NAME];
    int sourceClient = medic;
    if (!GetMedicDropSoundCommand(attacker, medic, commandName, sizeof(commandName), sourceClient))
    {
        return;
    }

    Announcer_PlaySound(0, sourceClient, commandName);
}

void QueueMultikillRollup(int client, int kills)
{
    if (!IsValidAnnouncerClient(client))
    {
        return;
    }

    char label[32];
    if (!GetMultikillLabel(kills, label, sizeof(label)))
    {
        return;
    }

    if (g_hMultikillRollupTimer[client] != null)
    {
        delete g_hMultikillRollupTimer[client];
        g_hMultikillRollupTimer[client] = null;
    }

    g_iPendingMultikillKills[client] = kills;
    g_iPendingMultikillUserId[client] = GetClientUserId(client);
    g_iPendingMultikillSerial[client]++;

    DataPack pack = new DataPack();
    pack.WriteCell(client);
    pack.WriteCell(g_iPendingMultikillUserId[client]);
    pack.WriteCell(g_iPendingMultikillSerial[client]);

    g_hMultikillRollupTimer[client] = CreateTimer(
        GetMultikillRollupWindow(),
        Timer_FlushMultikillRollup,
        pack,
        TIMER_FLAG_NO_MAPCHANGE | TIMER_DATA_HNDL_CLOSE
    );
}

public Action Timer_FlushMultikillRollup(Handle timer, DataPack pack)
{
    pack.Reset();
    int originalClient = pack.ReadCell();
    int userId = pack.ReadCell();
    int serial = pack.ReadCell();
    int client = GetClientOfUserId(userId);

    if (client != originalClient || !IsValidAnnouncerClient(client) || g_iPendingMultikillSerial[client] != serial)
    {
        if (originalClient >= 1 && originalClient <= MaxClients && g_iPendingMultikillSerial[originalClient] == serial)
        {
            ClearMultikillRollup(originalClient, false);
        }
        return Plugin_Stop;
    }

    int kills = g_iPendingMultikillKills[client];
    ClearMultikillRollup(client, false);
    AnnounceMultikillNow(client, kills);
    return Plugin_Stop;
}

void AnnounceMultikillNow(int client, int kills)
{
    if (!IsValidAnnouncerClient(client))
    {
        return;
    }

    char label[32];
    if (!GetMultikillLabel(kills, label, sizeof(label)))
    {
        return;
    }

    LogAnnouncerEvent(client, 0, "multikill", kills);
    LogMultikillEvent(client, kills, label);
    if (!g_cvMultikillsEnabled.BoolValue)
    {
        return;
    }

    int broadcastMinimum = 10;
    if (g_cvMultikillBroadcastMin != null)
    {
        broadcastMinimum = g_cvMultikillBroadcastMin.IntValue;
    }

    bool broadcastToAll = kills >= broadcastMinimum;

    if (broadcastToAll && kills == WHALE_MULTIKILL_MIN_LEVEL && !Announcer_ServerCapacityCheck())
    {
        broadcastToAll = false;
    }

    char clientName[256];
    if (g_cvMultikillsChat.BoolValue)
    {
        BuildDisplayName(client, clientName, sizeof(clientName));
    }
    else
    {
        GetClientName(client, clientName, sizeof(clientName));
    }

    char message[128];
    FormatMultikillMessage(clientName, label, kills, message, sizeof(message), kills >= 4);

    char commandName[ANNOUNCER_MAX_COMMAND_NAME];
    GetAnnouncerSoundCommand(g_MultikillSoundMap, kills, "", client, commandName, sizeof(commandName));

    bool useSound = g_cvMultikillsSound.BoolValue && commandName[0] != '\0';
    Announcer_Announce(broadcastToAll ? 0 : client, client, commandName, Announcer_ShouldPlaySound(useSound), g_cvMultikillsChat.BoolValue, message);
}

float GetMultikillRollupWindow()
{
    if (g_cvMultikillRollupWindow == null)
    {
        return 1.0;
    }

    return g_cvMultikillRollupWindow.FloatValue;
}

void ClearAllMultikillRollups()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        ClearMultikillRollup(client);
    }
}

void ClearMultikillRollup(int client, bool closeTimer = true)
{
    if (client < 1 || client > MaxClients)
    {
        return;
    }

    if (closeTimer && g_hMultikillRollupTimer[client] != null)
    {
        delete g_hMultikillRollupTimer[client];
    }

    g_hMultikillRollupTimer[client] = null;
    g_iPendingMultikillKills[client] = 0;
    g_iPendingMultikillUserId[client] = 0;
    g_iPendingMultikillSerial[client]++;
}

bool GetKillstreakAnnouncement(int client, int killstreak, char[] label, int labelLen, char[] commandName, int commandLen)
{
    if (killstreak < WHALE_KILLSTREAK_BONUS_INTERVAL || killstreak % WHALE_KILLSTREAK_BONUS_INTERVAL != 0)
    {
        return false;
    }

    int index = (killstreak / WHALE_KILLSTREAK_BONUS_INTERVAL) - 1;
    if (index >= sizeof(g_KillstreakLabels))
    {
        index = sizeof(g_KillstreakLabels) - 1;
    }

    char defaultCommand[ANNOUNCER_MAX_COMMAND_NAME];
    strcopy(label, labelLen, g_KillstreakLabels[index]);
    strcopy(defaultCommand, sizeof(defaultCommand), g_KillstreakCommands[index]);
    GetAnnouncerSoundCommand(g_KillstreakSoundMap, killstreak, defaultCommand, client, commandName, commandLen);
    return true;
}

bool GetMultikillLabel(int kills, char[] label, int labelLen)
{
    int index = kills - WHALE_MULTIKILL_MIN_LEVEL;
    if (kills > WHALE_MULTIKILL_MAX_LEVEL || index < 0 || index >= sizeof(g_MultikillLabels))
    {
        return false;
    }

    strcopy(label, labelLen, g_MultikillLabels[index]);
    return true;
}

void FormatMultikillMessage(const char[] clientName, const char[] label, int kills, char[] message, int messageLen, bool includeKills = true)
{
    if (includeKills)
    {
        Format(message, messageLen, "%s got a %s! (%d)", clientName, label, kills);
        return;
    }

    Format(message, messageLen, "%s got a %s!", clientName, label);
}

void Announcer_CenterText(int target, int sourceClient, const char[] commandName, bool useSound, const char[] message, StringMap choices = null)
{

    if (target > 0)
    {
        if (IsHumanAnnouncerClient(target) && (!useSound || Announcer_PlaySound(target, sourceClient, commandName, choices)))
        {
            PrintCenterText(target, "%s", message);
        }
        return;
    }

    if (!useSound)
    {
        for (int viewer = 1; viewer <= MaxClients; viewer++)
            Announcer_CenterText(viewer, sourceClient, commandName, false, message);
        return;
    }

    bool ownsChoices = choices == null;
    if (ownsChoices) choices = new StringMap();
    for (int i = 1; i <= MaxClients; i++)
    {
        Announcer_CenterText(i, sourceClient, commandName, true, message, choices);
    }
    if (ownsChoices) delete choices;
}

void Announcer_Announce(int target, int author, const char[] commandName, bool useSound, bool useChat, const char[] message)
{
    if (!useChat)
    {
        Announcer_CenterText(target, author, commandName, useSound, message);
        return;
    }

    if (target > 0)
    {
        if (IsHumanAnnouncerClient(target) && (!useSound || Announcer_PlaySound(target, author, commandName)))
        {
            Announcer_MessageClient(target, author, message);
        }
        return;
    }

    if (useSound)
    {
        Announcer_PlaySound(0, author, commandName);
    }

    Announcer_MessageAll(author, true, message);
}

bool Announcer_PlaySound(int target, int sourceClient, const char[] commandName, StringMap choices = null)
{
    bool ownsChoices = choices == null;
    if (ownsChoices)
    {
        choices = new StringMap();
    }

    bool played = Announcer_PlaySoundInContext(target, sourceClient, commandName, choices);
    if (ownsChoices)
    {
        delete choices;
    }
    return played;
}

static bool Announcer_PlaySoundInContext(int target, int sourceClient, const char[] commandName, StringMap choices)
{
    if (!commandName[0])
    {
        return false;
    }

    if (target == 0 && ShouldResolveAnnouncerSoundPerListener(commandName))
    {
        bool played = false;
        char listenerCommand[ANNOUNCER_MAX_COMMAND_NAME];

        for (int client = 1; client <= MaxClients; client++)
        {
            if (!IsHumanAnnouncerClient(client))
            {
                continue;
            }

            ResolveAnnouncerSoundForListener(
                commandName,
                client,
                listenerCommand,
                sizeof(listenerCommand),
                choices
            );

            if (Announcer_PlaySoundCommand(client, sourceClient, listenerCommand, choices))
            {
                played = true;
            }
        }

        return played;
    }

    char listenerCommand[ANNOUNCER_MAX_COMMAND_NAME];
    ResolveAnnouncerSoundForListener(
        commandName,
        target,
        listenerCommand,
        sizeof(listenerCommand),
        choices
    );

    return Announcer_PlaySoundCommand(target, sourceClient, listenerCommand, choices);
}

static bool Announcer_PlaySoundCommand(int target, int sourceClient, const char[] commandName, StringMap choices)
{

    if (!commandName[0])
    {
        return false;
    }

    char key[ANNOUNCER_MAX_COMMAND_NAME + 16];
    FormatEx(key, sizeof(key), "sample:%s", commandName);
    int selectionSeed;
    if (!choices.GetValue(key, selectionSeed))
    {
        selectionSeed = GetRandomInt(0, 2147483646);
        choices.SetValue(key, selectionSeed);
    }

    if (IsValidAnnouncerClient(sourceClient)
        && GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_PLAY_AS_NATIVE) == FeatureStatus_Available)
    {
        return SaySounds_PlayCommandAs(sourceClient, target, commandName, false, true, selectionSeed);
    }

    if (GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_NATIVE) == FeatureStatus_Available)
    {
        return SaySounds_PlayCommand(target, commandName, false, true, selectionSeed);
    }

    return false;
}

void Announcer_MessageClient(int target, int author, const char[] message)
{
    if (!IsHumanAnnouncerClient(target)) return;

    if (IsValidAnnouncerClient(author) && IsClientInGame(author))
    {
        CPrintToChatEx(target, author, "%s", message);
        return;
    }

    CPrintToChat(target, "%s", message);
}

void Announcer_MessageAll(int author, bool useChat, const char[] message)
{
    for (int viewer = 1; viewer <= MaxClients; viewer++)
    {
        if (!IsHumanAnnouncerClient(viewer)) continue;
        if (useChat) Announcer_MessageClient(viewer, author, message);
        else PrintCenterText(viewer, "%s", message);
    }
}

void GetClientChatDisplayName(int client, char[] buffer, int maxlen)
{
    buffer[0] = '\0';

    if (GetFeatureStatus(FeatureType_Native, "Filters_GetChatName") == FeatureStatus_Available
        && Filters_GetChatName(client, buffer, maxlen)
        && buffer[0] != '\0')
    {
        TrimString(buffer);
        return;
    }

    GetClientName(client, buffer, maxlen);
    TrimString(buffer);
}

void BuildDisplayName(int client, char[] buffer, int maxlen)
{
    buffer[0] = '\0';

    if (GetFeatureStatus(FeatureType_Native, "Filters_GetChatName") == FeatureStatus_Available
        && Filters_GetChatName(client, buffer, maxlen)
        && buffer[0] != '\0')
    {
        ChatColors_ResolveTeamTag(client, buffer, maxlen);
        return;
    }

    char colorTag[16];
    ChatColors_GetTeamTag(client, colorTag, sizeof(colorTag));
    Format(buffer, maxlen, "%s%N{default}", colorTag, client);
}

bool Announcer_ShouldPlaySound(bool playSound)
{
    return playSound
        && LibraryExists(ANNOUNCER_SOUND_LIBRARY)
        && (GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_PLAY_AS_NATIVE) == FeatureStatus_Available
            || GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_NATIVE) == FeatureStatus_Available);
}

void LoadAnnouncerConfig()
{
    g_RespawnCountdown[0] = '\0';
    g_RespawnSound[0] = '\0';
    if (g_KillstreakSoundMap == null)
    {
        g_KillstreakSoundMap = new StringMap();
    }
    if (g_MultikillSoundMap == null)
    {
        g_MultikillSoundMap = new StringMap();
    }
    if (g_ShutdownSoundMap == null)
    {
        g_ShutdownSoundMap = new StringMap();
    }
    if (g_ShutdownTheirsSoundMap == null)
    {
        g_ShutdownTheirsSoundMap = new StringMap();
    }
    if (g_MedicDropSoundMap == null)
    {
        g_MedicDropSoundMap = new StringMap();
    }
    if (g_AirshotSoundMap == null)
    {
        g_AirshotSoundMap = new StringMap();
    }
    if (g_MeleeKillSoundMap == null)
    {
        g_MeleeKillSoundMap = new StringMap();
    }

    ClearSoundMap(g_KillstreakSoundMap);
    ClearSoundMap(g_MultikillSoundMap);
    ClearSoundMap(g_ShutdownSoundMap);
    ClearSoundMap(g_ShutdownTheirsSoundMap);
    ClearSoundMap(g_MedicDropSoundMap);
    ClearSoundMap(g_AirshotSoundMap);
    ClearSoundMap(g_MeleeKillSoundMap);

    for(int i=0;i<sizeof(g_UberSoundMaps);i++)
    {
        if(g_UberSoundMaps[i]==null)g_UberSoundMaps[i]=new StringMap();
        ClearSoundMap(g_UberSoundMaps[i]);
    }

    g_ConfigDepth = 0;
    g_ConfigLevel = 0;
    g_ConfigMode = AnnouncerConfig_None;

    char filePath[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, filePath, sizeof(filePath), ANNOUNCER_CONFIG_FILE);

    if (!FileExists(filePath))
    {
        LogError("[Announcers] Config file not found: %s", filePath);
        return;
    }

    SMCParser parser = new SMCParser();
    parser.OnEnterSection = AnnouncerConfig_EnterSection;
    parser.OnLeaveSection = AnnouncerConfig_LeaveSection;
    parser.OnKeyValue = AnnouncerConfig_KeyValue;

    int errorLine, errorColumn;
    SMCError result = parser.ParseFile(filePath, errorLine, errorColumn);
    if (result != SMCError_Okay)
    {
        char error[256];
        parser.GetErrorString(result, error, sizeof(error));
        LogError("[Announcers] Failed to parse config: %s (line %d, column %d)", error, errorLine, errorColumn);
    }

    delete parser;
}

public SMCResult AnnouncerConfig_EnterSection(SMCParser parser, const char[] name, bool optQuotes)
{
    g_ConfigDepth++;

    char sectionName[ANNOUNCER_MAX_COMMAND_NAME];
    strcopy(sectionName, sizeof(sectionName), name);
    TrimString(sectionName);
    Strings_ToLower(sectionName, sizeof(sectionName));

    if (g_ConfigDepth == 2)
    {
        if (StrEqual(sectionName, "killstreaks"))
        {
            g_ConfigMode = AnnouncerConfig_Killstreaks;
        }
        else if (StrEqual(sectionName, "multikills"))
        {
            g_ConfigMode = AnnouncerConfig_Multikills;
        }
        else if (StrEqual(sectionName, "shutdown_yours") || StrEqual(sectionName, "shutdown"))
        {
            g_ConfigMode = AnnouncerConfig_ShutdownYours;
        }
        else if (StrEqual(sectionName, "shutdown_theirs"))
        {
            g_ConfigMode = AnnouncerConfig_ShutdownTheirs;
        }
        else if (StrEqual(sectionName, "medicdrops") || StrEqual(sectionName, "medicdrop") || StrEqual(sectionName, "medic_drops") || StrEqual(sectionName, "medic_drop"))
        {
            g_ConfigMode = AnnouncerConfig_MedicDrops;
        }
        else if (StrEqual(sectionName, "airshot_kill"))
        {
            g_ConfigMode = AnnouncerConfig_Airshots;
        }
        else if (StrEqual(sectionName, "melee_kill"))
        {
            g_ConfigMode = AnnouncerConfig_MeleeKills;
        }
        else if (StrEqual(sectionName, "respawn_countdown"))
            g_ConfigMode = AnnouncerConfig_RespawnCountdown;
        else if (StrEqual(sectionName, "respawn_sound"))
            g_ConfigMode = AnnouncerConfig_RespawnSound;
        else if(StrEqual(sectionName,"uber_team"))g_ConfigMode=AnnouncerConfig_UberTeam;
        else if(StrEqual(sectionName,"uber_enemy"))g_ConfigMode=AnnouncerConfig_UberEnemy;
        else if(StrEqual(sectionName,"uber_you"))g_ConfigMode=AnnouncerConfig_UberYou;
        else
        {
            g_ConfigMode = AnnouncerConfig_None;
        }
    }
    else if (g_ConfigDepth == 3)
    {
        g_ConfigLevel = StringToInt(sectionName);
    }

    return SMCParse_Continue;
}

public SMCResult AnnouncerConfig_LeaveSection(SMCParser parser)
{
    if (g_ConfigDepth == 3)
    {
        g_ConfigLevel = 0;
    }
    else if (g_ConfigDepth == 2)
    {
        g_ConfigMode = AnnouncerConfig_None;
    }

    if (g_ConfigDepth > 0)
    {
        g_ConfigDepth--;
    }

    return SMCParse_Continue;
}

public SMCResult AnnouncerConfig_KeyValue(SMCParser parser, const char[] key, const char[] value, bool keyQuoted, bool valueQuoted)
{
    if (g_ConfigMode == AnnouncerConfig_ShutdownYours
        || g_ConfigMode == AnnouncerConfig_ShutdownTheirs)
    {
        if (g_ConfigDepth != 2 && (g_ConfigDepth != 3 || g_ConfigLevel <= 0))
        {
            return SMCParse_Continue;
        }

        char commandName[ANNOUNCER_MAX_COMMAND_NAME];
        GetConfigCommandName(key, value, commandName, sizeof(commandName));
        if (commandName[0])
        {
            StringMap map = g_ConfigMode == AnnouncerConfig_ShutdownYours
                ? g_ShutdownSoundMap : g_ShutdownTheirsSoundMap;
            AddAnnouncerSoundCommand(map, g_ConfigDepth == 3 ? g_ConfigLevel : 0, commandName);
        }
        return SMCParse_Continue;
    }

    if (g_ConfigMode == AnnouncerConfig_RespawnCountdown || g_ConfigMode == AnnouncerConfig_RespawnSound)
    {
        if (g_ConfigDepth == 2)
        {
            if (g_ConfigMode == AnnouncerConfig_RespawnCountdown)
                GetConfigCommandName(key, value, g_RespawnCountdown, sizeof(g_RespawnCountdown));
            else
                GetConfigCommandName(key, value, g_RespawnSound, sizeof(g_RespawnSound));
        }
        return SMCParse_Continue;
    }

    if (g_ConfigMode == AnnouncerConfig_MedicDrops
        || g_ConfigMode == AnnouncerConfig_Airshots
        || g_ConfigMode == AnnouncerConfig_MeleeKills
        || (g_ConfigMode >= AnnouncerConfig_UberTeam && g_ConfigMode <= AnnouncerConfig_UberYou))
    {
        if (g_ConfigDepth != 2)
        {
            return SMCParse_Continue;
        }

        char commandName[ANNOUNCER_MAX_COMMAND_NAME];
        GetConfigCommandName(key, value, commandName, sizeof(commandName));
        if (commandName[0])
        {
            StringMap map = g_ConfigMode == AnnouncerConfig_MedicDrops
                ? g_MedicDropSoundMap : g_AirshotSoundMap;
            if (g_ConfigMode == AnnouncerConfig_MeleeKills)
                map = g_MeleeKillSoundMap;
            if(g_ConfigMode>=AnnouncerConfig_UberTeam)
                map=g_UberSoundMaps[view_as<int>(g_ConfigMode)-view_as<int>(AnnouncerConfig_UberTeam)];
            AddAnnouncerSoundCommand(map, 0, commandName);
        }
        return SMCParse_Continue;
    }

    if (g_ConfigDepth != 3 || g_ConfigLevel <= 0 || g_ConfigMode == AnnouncerConfig_None)
    {
        return SMCParse_Continue;
    }

    char commandName[ANNOUNCER_MAX_COMMAND_NAME];
    GetConfigCommandName(key, value, commandName, sizeof(commandName));
    if (!commandName[0])
    {
        return SMCParse_Continue;
    }

    if (g_ConfigMode == AnnouncerConfig_Killstreaks)
    {
        AddAnnouncerSoundCommand(g_KillstreakSoundMap, g_ConfigLevel, commandName);
    }
    else if (g_ConfigMode == AnnouncerConfig_Multikills)
    {
        AddAnnouncerSoundCommand(g_MultikillSoundMap, g_ConfigLevel, commandName);
    }

    return SMCParse_Continue;
}

void GetConfigCommandName(const char[] key, const char[] value, char[] commandName, int commandLen)
{
    strcopy(commandName, commandLen, key);
    TrimString(commandName);

    char valueText[ANNOUNCER_MAX_COMMAND_NAME];
    strcopy(valueText, sizeof(valueText), value);
    TrimString(valueText);

    if (valueText[0] && Strings_StartsWith(commandName, "sound"))
    {
        strcopy(commandName, commandLen, valueText);
        TrimString(commandName);
    }

    if (commandName[0] == '!' || commandName[0] == '/')
    {
        Strings_ShiftLeft(commandName, commandLen, 1);
    }

    Strings_ToLower(commandName, commandLen);
}

void AddAnnouncerSoundCommand(StringMap map, int level, const char[] commandName)
{
    if (map == null || !commandName[0])
    {
        return;
    }

    char levelKey[16];
    IntToString(level, levelKey, sizeof(levelKey));

    any listValue;
    ArrayList commands = null;
    if (map.GetValue(levelKey, listValue))
    {
        commands = view_as<ArrayList>(listValue);
    }
    else
    {
        commands = new ArrayList(ByteCountToCells(ANNOUNCER_MAX_COMMAND_NAME));
        map.SetValue(levelKey, commands);
    }

    commands.PushString(commandName);
}

void AddPurchasedAnnouncerGroupsFromMap(int client, ArrayList groups, StringMap map)
{
    if (map == null || groups == null)
    {
        return;
    }

    StringMapSnapshot snapshot = map.Snapshot();
    if (snapshot == null)
    {
        return;
    }

    for (int i = 0; i < snapshot.Length; i++)
    {
        char key[16];
        snapshot.GetKey(i, key, sizeof(key));

        any listValue;
        if (!map.GetValue(key, listValue))
        {
            continue;
        }

        AddPurchasedAnnouncerGroupsFromCommands(client, groups, view_as<ArrayList>(listValue));
    }

    delete snapshot;
}

void AddPurchasedAnnouncerGroupsFromCommands(int client, ArrayList groups, ArrayList commands)
{
    if (commands == null)
    {
        return;
    }

    char commandName[ANNOUNCER_MAX_COMMAND_NAME];
    char groupName[ANNOUNCER_MAX_GROUP_NAME];
    for (int i = 0; i < commands.Length; i++)
    {
        commands.GetString(i, commandName, sizeof(commandName));
        if (!SaySounds_IsCommandPaid(commandName)
            || !SaySounds_GetCommandGroup(commandName, groupName, sizeof(groupName))
            || !SaySounds_CanClientUseCommand(client, groupName))
        {
            continue;
        }

        AddUniqueAnnouncerGroup(groups, groupName);
    }
}

void AddUniqueAnnouncerGroup(ArrayList groups, const char[] groupName)
{
    if (groups == null || !groupName[0])
    {
        return;
    }

    char current[ANNOUNCER_MAX_GROUP_NAME];
    for (int i = 0; i < groups.Length; i++)
    {
        groups.GetString(i, current, sizeof(current));
        if (StrEqual(current, groupName, false))
        {
            return;
        }
    }

    groups.PushString(groupName);
}

bool GetAnnouncerSoundCommand(StringMap map, int level, const char[] fallbackCommand, int sourceClient, char[] commandName, int commandLen, StringMap choices = null)
{
    commandName[0] = '\0';

    ArrayList commands = GetAnnouncerSoundCommandList(map, level);
    if (commands != null && commands.Length > 0)
    {
        return SelectAnnouncerSoundCommand(commands, sourceClient, commandName, commandLen, choices);
    }

    if (!fallbackCommand[0])
    {
        return false;
    }

    if (CanUsePurchaseAwareSoundSelection(sourceClient)
        && (!SaySounds_CanClientUseCommand(sourceClient, fallbackCommand) || IsAnnouncerSoundCommandDisabled(sourceClient, fallbackCommand)))
    {
        return false;
    }

    strcopy(commandName, commandLen, fallbackCommand);
    return commandName[0] != '\0';
}

ArrayList GetAnnouncerSoundCommandList(StringMap map, int level)
{
    if (map == null)
    {
        return null;
    }

    char levelKey[16];
    IntToString(level, levelKey, sizeof(levelKey));

    any listValue;
    if (!map.GetValue(levelKey, listValue))
    {
        return null;
    }

    return view_as<ArrayList>(listValue);
}

static bool SelectSynchronizedAnnouncerCommand(ArrayList commands, ArrayList eligible, StringMap choices,
    char[] commandName, int commandLen)
{
    if (eligible.Length == 0)
    {
        commandName[0] = '\0';
        return false;
    }
    if (choices == null)
    {
        eligible.GetString(GetRandomInt(0, eligible.Length - 1), commandName, commandLen);
        return true;
    }

    // Exact eligibility signature, scoped to this announcement and config list.
    int keyLen = 32 + commands.Length;
    char[] key = new char[keyLen];
    FormatEx(key, keyLen, "pool:%x:", view_as<int>(commands));
    int offset = strlen(key);
    char candidate[ANNOUNCER_MAX_COMMAND_NAME];
    for (int i = 0; i < commands.Length; i++)
    {
        commands.GetString(i, candidate, sizeof(candidate));
        key[offset++] = eligible.FindString(candidate) != -1 ? '1' : '0';
    }
    key[offset] = '\0';

    if (!choices.GetString(key, commandName, commandLen))
    {
        eligible.GetString(GetRandomInt(0, eligible.Length - 1), commandName, commandLen);
        choices.SetString(key, commandName);
    }
    return true;
}

bool SelectAnnouncerSoundCommand(ArrayList commands, int sourceClient, char[] commandName, int commandLen, StringMap choices = null)
{
    commandName[0] = '\0';
    if (commands == null || commands.Length <= 0)
    {
        return false;
    }

    if (!CanUsePurchaseAwareSoundSelection(sourceClient))
    {
        return SelectSynchronizedAnnouncerCommand(commands, commands, choices, commandName, commandLen);
    }

    ArrayList paidCommands = new ArrayList(ByteCountToCells(ANNOUNCER_MAX_COMMAND_NAME));
    ArrayList freeCommands = new ArrayList(ByteCountToCells(ANNOUNCER_MAX_COMMAND_NAME));

    char candidate[ANNOUNCER_MAX_COMMAND_NAME];
    for (int i = 0; i < commands.Length; i++)
    {
        commands.GetString(i, candidate, sizeof(candidate));
        if (!SaySounds_CanClientUseCommand(sourceClient, candidate))
        {
            continue;
        }

        if (SaySounds_IsCommandPaid(candidate))
        {
            if (IsAnnouncerSoundCommandDisabled(sourceClient, candidate))
            {
                continue;
            }

            paidCommands.PushString(candidate);
        }
        else
        {
            freeCommands.PushString(candidate);
        }
    }

    bool found = false;
    if (paidCommands.Length > 0)
    {
        found = SelectSynchronizedAnnouncerCommand(commands, paidCommands, choices, commandName, commandLen);
    }
    else if (freeCommands.Length > 0)
    {
        found = SelectSynchronizedAnnouncerCommand(commands, freeCommands, choices, commandName, commandLen);
    }

    delete paidCommands;
    delete freeCommands;
    return found && commandName[0] != '\0';
}

static bool ShouldResolveAnnouncerSoundPerListener(const char[] commandName)
{
    return CanInspectSaySoundGroups()
        && !SaySounds_IsCommandPaid(commandName);
}

static void ResolveAnnouncerSoundForListener(
    const char[] sourceCommand,
    int listener,
    char[] resolvedCommand,
    int resolvedLen,
    StringMap choices)
{
    strcopy(resolvedCommand, resolvedLen, sourceCommand);

    if (!IsHumanAnnouncerClient(listener)
        || !ShouldResolveAnnouncerSoundPerListener(sourceCommand))
    {
        return;
    }

    ArrayList commands = FindAnnouncerSoundCommandList(sourceCommand);
    if (commands == null)
    {
        return;
    }

    char replacement[ANNOUNCER_MAX_COMMAND_NAME];
    if (SelectPaidAnnouncerSoundForListener(commands, listener, replacement, sizeof(replacement), choices))
    {
        strcopy(resolvedCommand, resolvedLen, replacement);
    }
}

static ArrayList FindAnnouncerSoundCommandList(const char[] commandName)
{
    ArrayList commands = FindAnnouncerSoundCommandListInMap(g_KillstreakSoundMap, commandName);
    if (commands != null)
    {
        return commands;
    }

    commands = FindAnnouncerSoundCommandListInMap(g_MultikillSoundMap, commandName);
    if (commands != null)
    {
        return commands;
    }

    commands = FindAnnouncerSoundCommandListInMap(g_ShutdownSoundMap, commandName);
    if (commands != null)
    {
        return commands;
    }

    commands = FindAnnouncerSoundCommandListInMap(g_ShutdownTheirsSoundMap, commandName);
    if (commands != null)
    {
        return commands;
    }

    commands = FindAnnouncerSoundCommandListInMap(g_MedicDropSoundMap, commandName);
    if (commands != null)
    {
        return commands;
    }

    commands=FindAnnouncerSoundCommandListInMap(g_AirshotSoundMap,commandName);
    if(commands!=null)return commands;
    commands = FindAnnouncerSoundCommandListInMap(g_MeleeKillSoundMap, commandName);
    if (commands != null) return commands;
    for(int i=0;i<sizeof(g_UberSoundMaps);i++)
    {
        commands=FindAnnouncerSoundCommandListInMap(g_UberSoundMaps[i],commandName);
        if(commands!=null)return commands;
    }
    return null;
}

static ArrayList FindAnnouncerSoundCommandListInMap(StringMap map, const char[] commandName)
{
    if (map == null)
    {
        return null;
    }

    StringMapSnapshot snapshot = map.Snapshot();
    char key[16];
    char candidate[ANNOUNCER_MAX_COMMAND_NAME];
    any listValue;

    for (int i = 0; i < snapshot.Length; i++)
    {
        snapshot.GetKey(i, key, sizeof(key));
        if (!map.GetValue(key, listValue))
        {
            continue;
        }

        ArrayList commands = view_as<ArrayList>(listValue);
        for (int j = 0; j < commands.Length; j++)
        {
            commands.GetString(j, candidate, sizeof(candidate));
            if (StrEqual(candidate, commandName, false))
            {
                delete snapshot;
                return commands;
            }
        }
    }

    delete snapshot;
    return null;
}

static bool SelectPaidAnnouncerSoundForListener(
    ArrayList commands,
    int listener,
    char[] commandName,
    int commandLen,
    StringMap choices)
{
    commandName[0] = '\0';
    if (!CanUsePurchaseAwareSoundSelection(listener))
    {
        return false;
    }

    ArrayList paidCommands = new ArrayList(ByteCountToCells(ANNOUNCER_MAX_COMMAND_NAME));
    char candidate[ANNOUNCER_MAX_COMMAND_NAME];

    for (int i = 0; i < commands.Length; i++)
    {
        commands.GetString(i, candidate, sizeof(candidate));
        if (!SaySounds_IsCommandPaid(candidate)
            || !SaySounds_CanClientUseCommand(listener, candidate)
            || IsAnnouncerSoundCommandDisabled(listener, candidate))
        {
            continue;
        }

        paidCommands.PushString(candidate);
    }

    bool found = SelectSynchronizedAnnouncerCommand(commands, paidCommands, choices, commandName, commandLen);

    delete paidCommands;
    return found;
}

bool CanUsePurchaseAwareSoundSelection(int sourceClient)
{
    return IsValidAnnouncerClient(sourceClient)
        && GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_CAN_USE_NATIVE) == FeatureStatus_Available
        && GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_IS_PAID_NATIVE) == FeatureStatus_Available;
}

bool CanInspectSaySoundGroups()
{
    return GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_CAN_USE_NATIVE) == FeatureStatus_Available
        && GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_IS_PAID_NATIVE) == FeatureStatus_Available
        && GetFeatureStatus(FeatureType_Native, ANNOUNCER_SOUND_GET_GROUP_NATIVE) == FeatureStatus_Available;
}

bool IsAnnouncerSoundCommandDisabled(int client, const char[] commandName)
{
    if (!CanInspectSaySoundGroups() || !SaySounds_IsCommandPaid(commandName))
    {
        return false;
    }

    char groupName[ANNOUNCER_MAX_GROUP_NAME];
    if (!SaySounds_GetCommandGroup(commandName, groupName, sizeof(groupName)))
    {
        return false;
    }

    return IsAnnouncerGroupDisabled(client, groupName);
}

bool GetMedicDropSoundCommand(int attacker, int medic, char[] commandName, int commandLen, int &sourceClient)
{
    commandName[0] = '\0';
    sourceClient = medic;

    ArrayList commands = GetAnnouncerSoundCommandList(g_MedicDropSoundMap, 0);
    if (commands == null || commands.Length <= 0)
    {
        return false;
    }

    ArrayList paidCommands = new ArrayList(ByteCountToCells(ANNOUNCER_MAX_COMMAND_NAME));
    ArrayList paidSources = new ArrayList();

    AddEligiblePaidSoundCommands(commands, medic, paidCommands, paidSources);
    if (attacker != medic)
    {
        AddEligiblePaidSoundCommands(commands, attacker, paidCommands, paidSources);
    }

    if (paidCommands.Length > 0)
    {
        int pick = GetRandomInt(0, paidCommands.Length - 1);
        paidCommands.GetString(pick, commandName, commandLen);
        sourceClient = paidSources.Get(pick);
    }

    delete paidCommands;
    delete paidSources;

    if (commandName[0] != '\0')
    {
        return true;
    }

    return GetAnnouncerSoundCommand(g_MedicDropSoundMap, 0, "", medic, commandName, commandLen);
}

void AddEligiblePaidSoundCommands(ArrayList commands, int sourceClient, ArrayList paidCommands, ArrayList paidSources)
{
    if (!CanUsePurchaseAwareSoundSelection(sourceClient))
    {
        return;
    }

    char candidate[ANNOUNCER_MAX_COMMAND_NAME];
    for (int i = 0; i < commands.Length; i++)
    {
        commands.GetString(i, candidate, sizeof(candidate));
        if (SaySounds_CanClientUseCommand(sourceClient, candidate)
            && SaySounds_IsCommandPaid(candidate)
            && !IsAnnouncerSoundCommandDisabled(sourceClient, candidate))
        {
            paidCommands.PushString(candidate);
            paidSources.Push(sourceClient);
        }
    }
}

bool GetShutdownSoundCommand(StringMap map, int sourceClient, int killstreak, char[] commandName, int commandLen, StringMap choices = null)
{
    commandName[0] = '\0';

    if (map == null)
    {
        return false;
    }

    int roundedKillstreak = killstreak - (killstreak % WHALE_KILLSTREAK_BONUS_INTERVAL);
    for (int level = roundedKillstreak; level >= WHALE_KILLSTREAK_BONUS_INTERVAL; level -= WHALE_KILLSTREAK_BONUS_INTERVAL)
    {
        if (GetAnnouncerSoundCommand(map, level, "", sourceClient, commandName, commandLen, choices))
        {
            return true;
        }
    }

    return GetAnnouncerSoundCommand(map, 0, "", sourceClient, commandName, commandLen, choices);
}

void ClearSoundMap(StringMap map)
{
    if (map == null)
    {
        return;
    }

    StringMapSnapshot snapshot = map.Snapshot();
    if (snapshot != null)
    {
        for (int i = 0; i < snapshot.Length; i++)
        {
            char key[16];
            snapshot.GetKey(i, key, sizeof(key));

            any listValue;
            if (map.GetValue(key, listValue))
            {
                ArrayList commands = view_as<ArrayList>(listValue);
                if (commands != null)
                {
                    delete commands;
                }
            }
        }
        delete snapshot;
    }

    map.Clear();
}

void EnsureAnnouncerGroupPreferenceMap(int client)
{
    if (client < 1 || client > MaxClients)
    {
        return;
    }

    if (g_DisabledAnnouncerGroups[client] == null)
    {
        g_DisabledAnnouncerGroups[client] = new StringMap();
    }
}

void ClearAnnouncerGroupPreferences(int client)
{
    if (client < 1 || client > MaxClients)
    {
        return;
    }

    EnsureAnnouncerGroupPreferenceMap(client);
    g_DisabledAnnouncerGroups[client].Clear();
}

void LoadAnnouncerGroupPreferences(int client)
{
    if (client < 1 || client > MaxClients || g_hAnnouncerGroupsCookie == INVALID_HANDLE)
    {
        return;
    }

    ClearAnnouncerGroupPreferences(client);

    char value[ANNOUNCER_GROUP_PREF_VALUE];
    GetClientCookie(client, g_hAnnouncerGroupsCookie, value, sizeof(value));
    ParseAnnouncerGroupPreferenceValue(client, value);
}

void SaveAnnouncerGroupPreferences(int client)
{
    if (client < 1 || client > MaxClients || g_hAnnouncerGroupsCookie == INVALID_HANDLE || !AreClientCookiesCached(client))
    {
        return;
    }

    char value[ANNOUNCER_GROUP_PREF_VALUE];
    BuildAnnouncerGroupPreferenceValue(client, value, sizeof(value));
    SetClientCookie(client, g_hAnnouncerGroupsCookie, value);
}

void ParseAnnouncerGroupPreferenceValue(int client, const char[] rawValue)
{
    if (!rawValue[0])
    {
        return;
    }

    char working[ANNOUNCER_GROUP_PREF_VALUE];
    strcopy(working, sizeof(working), rawValue);
    TrimString(working);
    Strings_ToLower(working, sizeof(working));

    char token[ANNOUNCER_MAX_GROUP_NAME];
    int start = 0;
    int len = strlen(working);
    while (start < len)
    {
        int commaPos = -1;
        for (int i = start; i < len; i++)
        {
            if (working[i] == ',')
            {
                commaPos = i;
                break;
            }
        }

        int end = (commaPos == -1) ? len : commaPos;
        int tokenLen = end - start;
        if (tokenLen > 0 && tokenLen < sizeof(token))
        {
            for (int i = 0; i < tokenLen; i++)
            {
                token[i] = working[start + i];
            }
            token[tokenLen] = '\0';
            TrimString(token);
            if (token[0])
            {
                SetAnnouncerGroupDisabled(client, token, true);
            }
        }

        start = end + 1;
    }
}

void BuildAnnouncerGroupPreferenceValue(int client, char[] value, int valueLen)
{
    value[0] = '\0';
    if (client < 1 || client > MaxClients || g_DisabledAnnouncerGroups[client] == null)
    {
        return;
    }

    StringMapSnapshot snapshot = g_DisabledAnnouncerGroups[client].Snapshot();
    if (snapshot == null)
    {
        return;
    }

    char groupName[ANNOUNCER_MAX_GROUP_NAME];
    for (int i = 0; i < snapshot.Length; i++)
    {
        snapshot.GetKey(i, groupName, sizeof(groupName));

        int valueLenNow = strlen(value);
        int needed = strlen(groupName) + (valueLenNow > 0 ? 1 : 0);
        if (valueLenNow + needed >= valueLen)
        {
            break;
        }

        if (valueLenNow > 0)
        {
            StrCat(value, valueLen, ",");
        }
        StrCat(value, valueLen, groupName);
    }

    delete snapshot;
}

bool IsAnnouncerGroupDisabled(int client, const char[] groupName)
{
    if (client < 1 || client > MaxClients || !groupName[0])
    {
        return false;
    }

    EnsureAnnouncerGroupPreferenceMap(client);

    char normalized[ANNOUNCER_MAX_GROUP_NAME];
    strcopy(normalized, sizeof(normalized), groupName);
    TrimString(normalized);
    Strings_ToLower(normalized, sizeof(normalized));

    int disabled = 0;
    return g_DisabledAnnouncerGroups[client].GetValue(normalized, disabled) && disabled != 0;
}

void SetAnnouncerGroupDisabled(int client, const char[] groupName, bool disabled)
{
    if (client < 1 || client > MaxClients || !groupName[0])
    {
        return;
    }

    EnsureAnnouncerGroupPreferenceMap(client);

    char normalized[ANNOUNCER_MAX_GROUP_NAME];
    strcopy(normalized, sizeof(normalized), groupName);
    TrimString(normalized);
    Strings_ToLower(normalized, sizeof(normalized));

    if (!normalized[0])
    {
        return;
    }

    if (disabled)
    {
        g_DisabledAnnouncerGroups[client].SetValue(normalized, 1);
    }
    else
    {
        g_DisabledAnnouncerGroups[client].Remove(normalized);
    }
}

bool IsAnnouncerStatisticsLoggingEnabled()
{
    return g_cvStatisticsLogging != null && g_cvStatisticsLogging.BoolValue;
}

bool IsAnnouncerMultikillFileLoggingEnabled()
{
    return g_cvMultikillFileLogging != null && g_cvMultikillFileLogging.BoolValue;
}

void LogAnnouncerEvent(int client, int sourceClient, const char[] type, int count)
{
    if (!IsAnnouncerStatisticsLoggingEnabled())
    {
        return;
    }

    char clientSteamId[32], clientName[MAX_NAME_LENGTH], clientClass[16];
    char sourceSteamId[32], sourceName[MAX_NAME_LENGTH], sourceClass[16];
    GetAnnouncerLogIdentity(client, clientSteamId, sizeof(clientSteamId), clientName, sizeof(clientName), clientClass, sizeof(clientClass));
    GetAnnouncerLogIdentity(sourceClient, sourceSteamId, sizeof(sourceSteamId), sourceName, sizeof(sourceName), sourceClass, sizeof(sourceClass));

    char safeType[32];
    strcopy(safeType, sizeof(safeType), type);
    SanitizeAnnouncerLogField(safeType, sizeof(safeType));

    int userid = IsValidAnnouncerClient(client) ? GetClientUserId(client) : 0;
    int sourceUserid = IsValidAnnouncerClient(sourceClient) ? GetClientUserId(sourceClient) : 0;

    char message[512];
    Format(
        message,
        sizeof(message),
        "event=announcer_event|type=%s|client=%d|userid=%d|steamid64=%s|name=%s|class=%s|count=%d|playercount=%d|source_client=%d|source_userid=%d|source_steamid64=%s|source_name=%s|source_class=%s",
        safeType,
        client,
        userid,
        clientSteamId,
        clientName,
        clientClass,
        count,
        GetClientCount(false),
        sourceClient,
        sourceUserid,
        sourceSteamId,
        sourceName,
        sourceClass
    );
    PluginStats_Record("announcer_event", message);
}

void GetAnnouncerLogIdentity(int client, char[] steamId, int steamLen, char[] name, int nameLen, char[] className, int classLen)
{
    strcopy(steamId, steamLen, "none");
    strcopy(name, nameLen, "none");
    strcopy(className, classLen, "unknown");

    if (!IsValidAnnouncerClient(client))
    {
        return;
    }

    if (!Kogasa_GetClientSteamId64(client, steamId, steamLen, true))
    {
        strcopy(steamId, steamLen, "unknown");
    }

    if (!GetClientName(client, name, nameLen) || name[0] == '\0')
    {
        strcopy(name, nameLen, "unknown");
    }

    if (IsClientInGame(client))
    {
        GetClientClassName(client, className, classLen);
    }

    SanitizeAnnouncerLogField(steamId, steamLen);
    SanitizeAnnouncerLogField(name, nameLen);
    SanitizeAnnouncerLogField(className, classLen);
}

void SanitizeAnnouncerLogField(char[] value, int maxlen)
{
    ReplaceString(value, maxlen, "|", "/", false);
    ReplaceString(value, maxlen, "\r", " ", false);
    ReplaceString(value, maxlen, "\n", " ", false);
    ReplaceString(value, maxlen, "\t", " ", false);
    ReplaceString(value, maxlen, "\"", "'", false);
}

void LogMultikillEvent(int client, int kills, const char[] label)
{
    if (!IsAnnouncerMultikillFileLoggingEnabled())
    {
        return;
    }

    char timestamp[32], clientName[MAX_NAME_LENGTH], className[16], path[PLATFORM_MAX_PATH];
    FormatTime(timestamp, sizeof(timestamp), "%Y-%m-%d %H:%M:%S", GetTime());
    GetClientName(client, clientName, sizeof(clientName));
    GetClientClassName(client, className, sizeof(className));
    BuildPath(Path_SM, path, sizeof(path), MULTIKILL_LOG_FILE);

    File file = OpenFile(path, "a");
    if (file == null)
    {
        LogError("[Announcers] Failed to open multikill log file: %s", path);
        return;
    }

    file.WriteLine("[%s] %s got a %s (%d) class=%s", timestamp, clientName, label, kills, className);
    delete file;
}

void GetClientClassName(int client, char[] buffer, int maxlen)
{
    TF2Classes_GetKey(TF2_GetPlayerClass(client), buffer, maxlen, "unknown");
}

bool Announcer_ServerCapacityCheck()
{
    float capacityRatio = 0.50;
    if (g_cvPlayercountThreshold != null)
    {
        capacityRatio = g_cvPlayercountThreshold.FloatValue;
    }

    return GetFeatureStatus(FeatureType_Native, DGM_CAPACITY_NATIVE) == FeatureStatus_Available
        && DGM_ServerCapacitycheck(capacityRatio);
}

bool IsHumanAnnouncerClient(int client)
{
    return IsValidAnnouncerClient(client) && !IsFakeClient(client);
}

bool IsValidAnnouncerClient(int client)
{
    return client > 0 && client <= MaxClients && IsClientInGame(client);
}
