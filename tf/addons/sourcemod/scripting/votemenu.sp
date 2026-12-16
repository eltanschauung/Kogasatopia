#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <clientprefs>
#include <adt_array>

#include <morecolors>

#undef REQUIRE_PLUGIN
#include <adminsdb_api>
#include <membership_votes>
#include <filters_api>
#include <dgm_api>
#include <points_store_api>
#define REQUIRE_PLUGIN
#include <plugin_statistics>

#include "include/database.inc"
#include "include/steam_identity.inc"

// Configuration locations
#define VOTEMENU_CONFIG      "configs/votemenu.cfg"
#define VOTEMENU_CFG_PREFIX  ""          // Files are expected to be relative to tf/cfg

#define VOTEMENU_CURRENCY_SHORT_MAX 32
#define VOTEMENU_GAMEMODE_KEY_MAX 32
#define VOTEMENU_EXCLUDED_GAMEMODES_MAX 128
#define VOTEMENU_MAX_EXCLUDED_GAMEMODES 16
#define VOTEMENU_DB_CONFIG_DEFAULT "default"
#define VOTEMENU_FREE_PLAYERCOUNT_THRESHOLD 10
#define RENAME_COST 100
#define RENAME_USAGE "Usage: !voterename \"clientname\" \"the rename\" (100 Gems, 80% required)"
#define POINTS_STORE_BALANCE_TABLE "points_store_balances"
#define VOTEMENU_SHOW_VOTES 0
#define VOTEMENU_HIDE_VOTES 1
#define VOTEMENU_HIDE_AND_AUTO_YES 2
#define VOTEMENU_HIDE_AND_AUTO_NO 3
#define VOTEMENU_RIGGED_MIN_MARGIN 0.10
#define VOTEMENU_RIGGED_MAX_MARGIN 0.20
#define VOTEMENU_RIGGED_MAX_EXTRA_VOTES 100

enum struct VoteOption
{
    char id[64];
    char name[128];
    char announcer[128];
    char message[256];
    char listener[64];
    char winFile[128];
    char loseFile[128];
    char excludedGamemodes[VOTEMENU_EXCLUDED_GAMEMODES_MAX];
    float ratio;
    bool rigged;
    int renameSerial;
    char newName[32]; // TF2 MAX_PLAYER_NAME_LENGTH, including terminator
}

ArrayList g_VoteOptions = null;
VoteOption g_CurrentVote;
bool g_VoteInProgress = false;
bool g_VoteOutcomePending = false;
ConVar g_CvarShop = null;
ConVar g_CvarShopCost = null;
ConVar g_CvarAdmins = null;
ConVar g_CvarAdminsFree = null;
ConVar g_CvarDatabase = null;
ConVar g_CvarVoteDuration = null;
ConVar g_CvarFailedVoteCooldown = null;
ConVar g_CvarMapStartDelay = null;
ConVar g_CvarClientConnectDelay = null;
Database g_Database = null;
bool g_DatabaseReady = false;
Handle g_hDatabaseReconnectTimer = null;
StringMap g_FailedVoteCooldowns = null;
Handle g_NoVotesCookie = INVALID_HANDLE;
bool g_PendingVoteCharge = false;
int g_PendingChargeUserId = 0;
int g_PendingChargeCost = 0;
char g_PendingChargeSteamId64[32];
char g_PendingChargeName[MAX_NAME_LENGTH];
int g_MapStartedAt = 0;
int g_CurrentVoteInitiatorUserId = 0;
char g_CurrentVoteInitiatorSteamId64[32];
char g_CurrentVoteInitiatorName[MAX_NAME_LENGTH];
int g_WeightedVoteChoice[MAXPLAYERS + 1];
int g_WeightedVoteWeight[MAXPLAYERS + 1];

public Plugin myinfo =
{
    name = "Vote Menu",
    author = "Codex",
    description = "Config-driven yes/no vote executor",
    version = "1.0.1"
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    MarkNativeAsOptional("AdminsDB_GetClientWhitelistLevel");
    MarkNativeAsOptional("Membership_GetVoteLevel");
    MarkNativeAsOptional("Filters_GetChatName");
    MarkNativeAsOptional("PointsStore_AreBonusPointsLoaded");
    MarkNativeAsOptional("PointsStore_GetBonusPoints");
    MarkNativeAsOptional("PointsStore_SpendBonusPoints");
    MarkNativeAsOptional("DGM_GetGameModeKey");
    MarkNativeAsOptional("DGM_NormalizeMapName");
    MarkNativeAsOptional("DGM_CurrentNormalizedMap");
    MarkNativeAsOptional("DGM_RealPlayerCount");
    return APLRes_Success;
}

public void OnPluginStart()
{
    LoadTranslations("common.phrases");
    RegConsoleCmd("sm_votemenu", Command_VoteMenu, "Open the vote menu");
    RegConsoleCmd("sm_vm", Command_VoteMenu, "Open the vote menu");
    RegConsoleCmd("sm_voterename", Command_VoteRename, RENAME_USAGE);
    RegConsoleCmd("sm_novote", Command_NoVotes, "Toggle Votemenu vote visibility");
    RegConsoleCmd("sm_novotes", Command_NoVotes, "Toggle Votemenu vote visibility");
    AddCommandListener(CommandListener_VoteMenuAlias, "votemenu");
    AddCommandListener(CommandListener_VoteOption, "say");
    AddCommandListener(CommandListener_VoteOption, "say_team");
    g_CvarShop = CreateConVar("sm_votemenu_shop", "1", "Require points_store currency to start a votemenu vote when points_store is available.", _, true, 0.0, true, 1.0);
    g_CvarShopCost = CreateConVar("sm_votemenu_shop_cost", "100", "points_store currency cost to start a votemenu vote. 0 disables currency integration.", _, true, 0.0);
    g_CvarAdmins = CreateConVar("sm_votemenu_admins_only", "0", "Restrict votemenu usage to admins.", _, true, 0.0, true, 1.0);
    g_CvarAdminsFree = CreateConVar("sm_votemenu_admins_free", "0", "Let admins use votemenu without points_store currency integration.", _, true, 0.0, true, 1.0);
    g_CvarDatabase = CreateConVar("sm_votemenu_database", VOTEMENU_DB_CONFIG_DEFAULT, "Database config used for offline paid-vote charges.");
    g_CvarVoteDuration = CreateConVar("sm_votemenu_duration", "7.0", "Vote menu vote duration in seconds.", _, true, 1.0, true, 30.0);
    g_CvarFailedVoteCooldown = CreateConVar("sm_votemenu_failed_vote_cooldown", "120", "Seconds a failed votemenu selection must wait before it can be started again. 0 disables this cooldown.", _, true, 0.0);
    g_CvarMapStartDelay = CreateConVar("sm_votemenu_map_start_delay", "60", "Seconds after a map starts before votemenu votes can be called. 0 disables this gate.", _, true, 0.0);
    g_CvarClientConnectDelay = CreateConVar("sm_votemenu_connect_delay", "60", "Seconds a client must be connected before calling a votemenu vote. 0 disables this gate.", _, true, 0.0);
    g_CvarDatabase.AddChangeHook(OnVoteMenuDatabaseChanged);
    g_VoteOptions = new ArrayList(sizeof(VoteOption));
    g_FailedVoteCooldowns = new StringMap();
    g_NoVotesCookie = RegClientCookie(
        "votemenu_hide_votes",
        "Do not display Votemenu votes.",
        CookieAccess_Private
    );
    g_MapStartedAt = GetTime();
    LoadVoteMenuConfig();
    ConnectVoteMenuDatabase();
}

public void OnPluginEnd()
{
    Db_CancelTimer(g_hDatabaseReconnectTimer);
    Db_Close(g_Database, g_DatabaseReady);
}

public void OnMapStart()
{
    g_MapStartedAt = GetTime();
    LoadVoteMenuConfig();
    ClearCurrentVoteInitiator();
}

public Action Command_VoteMenu(int client, int args)
{
    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    if (AreVoteMenuAdminsRequired() && !IsVoteMenuAdmin(client))
    {
        CPrintToChat(client, "{red}[Vote]{default} You do not have access to the vote menu.");
        return Plugin_Handled;
    }

    int delayRemaining = GetVoteMenuDelayRemaining(client);
    if (delayRemaining > 0)
    {
        CPrintToChat(client, "{red}[Vote]{default} You can use {gold}!votemenu{default} in {gold}%d seconds!", delayRemaining);
        return Plugin_Handled;
    }

    if (IsVoteMenuBusy() || !IsNewVoteAllowed())
    {
        CPrintToChat(client, "{red}[Vote]{default} A vote is already running or cooling down.");
        return Plugin_Handled;
    }

    Menu menu = new Menu(VoteMenuHandler);
    char title[128];
    FormatVoteMenuTitle(client, title, sizeof(title));
    menu.SetTitle("%s", title);
    char label[256];
    char gamemodeKey[VOTEMENU_GAMEMODE_KEY_MAX];
    GetCurrentGamemodeKey(gamemodeKey, sizeof(gamemodeKey));
    VoteOption opt;
    for (int i = 0; i < g_VoteOptions.Length; i++)
    {
        g_VoteOptions.GetArray(i, opt);
        if (IsGamemodeExcluded(opt.excludedGamemodes, gamemodeKey))
        {
            continue;
        }

        char display[256];
        if (opt.name[0])
        {
            strcopy(display, sizeof(display), opt.name);
        }
        else if (opt.message[0])
        {
            strcopy(display, sizeof(display), opt.message);
        }
        else
        {
            strcopy(display, sizeof(display), opt.id);
        }

        int cooldownRemaining = GetFailedVoteCooldownRemaining(opt.id);
        int drawStyle = ITEMDRAW_DEFAULT;
        if (cooldownRemaining > 0)
        {
            Format(label, sizeof(label), "%s (%ds cooldown)", display, cooldownRemaining);
            drawStyle = ITEMDRAW_DISABLED;
        }
        else
        {
            Format(label, sizeof(label), "%s", display);
        }

        menu.AddItem(opt.id, label, drawStyle);
    }

    menu.AddItem("voterename", "Vote Rename (100 Gems) - command usage");

    menu.ExitButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
    return Plugin_Handled;
}

public Action CommandListener_VoteMenuAlias(int client, const char[] command, int argc)
{
    return Command_VoteMenu(client, 0);
}

public Action Command_NoVotes(int client, int args)
{
    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    if (!AreClientCookiesCached(client))
    {
        CPrintToChat(client, "{gold}[Votemenu]{default} Your preference is still loading.");
        return Plugin_Handled;
    }

    if (args > 0)
    {
        char preference[16];
        GetCmdArg(1, preference, sizeof(preference));
        if (StrEqual(preference, "yes", false))
        {
            SetClientCookie(client, g_NoVotesCookie, "2");
            CPrintToChat(client,
                "{gold}[Votemenu]{default} You won't receive Votemenu votes and will automatically vote {green}Yes{default}; use {gold}!novotes{default} again to toggle!");
            return Plugin_Handled;
        }

        if (StrEqual(preference, "no", false))
        {
            SetClientCookie(client, g_NoVotesCookie, "3");
            CPrintToChat(client,
                "{gold}[Votemenu]{default} You won't receive Votemenu votes and will automatically vote {red}No{default}; use {gold}!novotes{default} again to toggle!");
            return Plugin_Handled;
        }

        CPrintToChat(client, "{gold}[Votemenu]{default} Usage: {gold}!novote [yes|no]{default}");
        return Plugin_Handled;
    }

    bool hideVotes = !DoesClientHideVoteMenus(client);
    SetClientCookie(client, g_NoVotesCookie, hideVotes ? "1" : "0");

    if (hideVotes)
    {
        CPrintToChat(client,
            "{gold}[Votemenu]{default} You won't receive Votemenu votes anymore; use {gold}!novotes{default} again to toggle!");
    }
    else
    {
        CPrintToChat(client, "{gold}[Votemenu]{default} You can now see Votemenu votes again!");
    }

    return Plugin_Handled;
}

public int VoteMenuHandler(Menu menu, MenuAction action, int param1, int param2)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Select)
    {
        char itemId[64];
        menu.GetItem(param2, itemId, sizeof(itemId));
        if (StrEqual(itemId, "voterename"))
        {
            CPrintToChat(param1, "{gold}[Vote]{default} %s", RENAME_USAGE);
            return 0;
        }
        int index = FindVoteIndex(itemId);
        if (index == -1)
        {
            CPrintToChat(param1, "{red}[Vote]{default} Invalid vote option.");
            return 0;
        }

        TryStartVoteOption(param1, index);
    }
    return 0;
}

public Action CommandListener_VoteOption(int client, const char[] command, int argc)
{
    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }

    char text[128];
    GetCmdArgString(text, sizeof(text));
    StripQuotes(text);
    TrimString(text);
    if (StrEqual(text, "votemenu", false) || StrEqual(text, "vm", false))
    {
        return Command_VoteMenu(client, 0);
    }

    if (text[0] == '!' || text[0] == '/')
    {
        strcopy(text, sizeof(text), text[1]);
    }

    VoteOption option;
    for (int index = 0; index < g_VoteOptions.Length; index++)
    {
        g_VoteOptions.GetArray(index, option);
        if (option.listener[0] && StrEqual(text, option.listener, false))
        {
            TryStartVoteOption(client, index);
            return Plugin_Handled;
        }
    }

    return Plugin_Continue;
}

static bool RenameNameTaken(const char[] proposed)
{
    char existing[MAX_NAME_LENGTH];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientName(i, existing, sizeof(existing)) && StrEqual(existing, proposed, false))
            return true;
    }
    return false;
}

public Action Command_VoteRename(int client, int args)
{
    if (client <= 0 || !IsClientInGame(client))
        return Plugin_Handled;
    if (args != 2)
    {
        CPrintToChat(client, "{gold}[Vote]{default} %s", RENAME_USAGE);
        return Plugin_Handled;
    }

    char query[MAX_NAME_LENGTH], proposed[MAX_NAME_LENGTH];
    GetCmdArg(1, query, sizeof(query));
    GetCmdArg(2, proposed, sizeof(proposed));
    TrimString(proposed);
    int target = FindTarget(client, query, true, true);
    if (target < 1)
        return Plugin_Handled;

    VoteOption option;
    if (!proposed[0] || strlen(proposed) >= sizeof(option.newName)
        || StrContains(proposed, "{") != -1 || StrContains(proposed, "}") != -1
        || StrContains(proposed, "%") != -1 || proposed[0] == '#')
    {
        CPrintToChat(client, "{red}[Vote]{default} Use a plain name of 1-31 bytes without color or format codes.");
        return Plugin_Handled;
    }
    for (int i = 0; proposed[i]; i++)
    {
        if ((proposed[i] & 0xff) < 32 || proposed[i] == 127)
            return Plugin_Handled;
    }
    if (RenameNameTaken(proposed))
    {
        CPrintToChat(client, "{red}[Vote]{default} That name is already in use.");
        return Plugin_Handled;
    }

    strcopy(option.id, sizeof(option.id), "voterename");
    Format(option.name, sizeof(option.name), "Rename %N to %s?", target, proposed);
    Format(option.message, sizeof(option.message), "has called a vote to rename %N to %s!", target, proposed);
    option.ratio = 0.8;
    option.renameSerial = GetClientSerial(target);
    strcopy(option.newName, sizeof(option.newName), proposed);
    TryStartVote(client, option);
    return Plugin_Handled;
}

static void RenameChatName(int client, char[] buffer, int size, bool compact = false)
{
    if (compact || GetFeatureStatus(FeatureType_Native, "Filters_GetChatName") != FeatureStatus_Available
        || !Filters_GetChatName(client, buffer, size) || !buffer[0])
        Format(buffer, size, "{teamcolor}%N", client);

    // SayText2 has only one author. Resolve both team colors independently.
    char color[12];
    Format(color, sizeof(color), "\x07%06X", CGetTeamColor(client));
    ReplaceString(buffer, size, "{teamcolor}", color, false);
    CReplaceColorCodes(buffer, 0, false, size);
}

static void AnnounceRename(int initiator, int target)
{
    char caller[256], victim[256];
    RenameChatName(initiator, caller, sizeof(caller));
    RenameChatName(target, victim, sizeof(victim));
    // Gradients can exceed the chat packet budget.
    if (strlen(caller) + strlen(victim) > 172)
    {
        RenameChatName(initiator, caller, sizeof(caller), true);
        RenameChatName(target, victim, sizeof(victim), true);
    }
    CPrintToChatAll("%s{default} has called a vote to rename %s{default} to {gold}%s{default}!", caller, victim, g_CurrentVote.newName);
}

static bool TryStartVoteOption(int client, int index)
{
    if (client <= 0 || !IsClientInGame(client) || index < 0 || index >= g_VoteOptions.Length)
    {
        return false;
    }

    VoteOption option;
    g_VoteOptions.GetArray(index, option);
    return TryStartVote(client, option);
}

static bool TryStartVote(int client, const VoteOption option)
{
    if (AreVoteMenuAdminsRequired() && !IsVoteMenuAdmin(client))
    {
        CPrintToChat(client, "{red}[Vote]{default} You do not have access to the vote menu.");
        return false;
    }

    int delayRemaining = GetVoteMenuDelayRemaining(client);
    if (delayRemaining > 0)
    {
        CPrintToChat(client, "{red}[Vote]{default} You can use {gold}!votemenu{default} in {gold}%d seconds!", delayRemaining);
        return false;
    }

    char gamemodeKey[VOTEMENU_GAMEMODE_KEY_MAX];
    GetCurrentGamemodeKey(gamemodeKey, sizeof(gamemodeKey));
    if (IsGamemodeExcluded(option.excludedGamemodes, gamemodeKey))
    {
        CPrintToChat(client, "{red}[Vote]{default} That vote is unavailable in this game mode.");
        return false;
    }

    int cooldownRemaining = GetFailedVoteCooldownRemaining(option.id);
    if (cooldownRemaining > 0)
    {
        CPrintToChat(client, "{red}[Vote]{default} That vote selection can be called again in {gold}%d seconds{default}.", cooldownRemaining);
        return false;
    }

    if (IsVoteMenuBusy() || !IsNewVoteAllowed())
    {
        CPrintToChat(client, "{red}[Vote]{default} A vote is already running or cooling down.");
        return false;
    }

    if (!PrepareVoteMenuCharge(client, option.renameSerial ? RENAME_COST : 0))
    {
        return false;
    }

    g_CurrentVote = option;
    if (!StartYesNoVote(client))
    {
        ClearPendingVoteCharge();
        ClearCurrentVoteInitiator();
        return false;
    }
    return true;
}

public void OnVoteMenuDatabaseChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    ConnectVoteMenuDatabase();
}

public void SQL_OnVoteMenuDatabaseConnected(Handle owner, Handle hndl, const char[] error, any data)
{
    if (hndl == null)
    {
        g_DatabaseReady = false;
        LogError("[votemenu] Database connection failed: %s", error[0] ? error : "unknown error");
        ScheduleVoteMenuDatabaseReconnect();
        return;
    }

    if (g_Database != null)
    {
        delete g_Database;
    }

    g_Database = view_as<Database>(hndl);
    g_DatabaseReady = true;
    Db_CancelTimer(g_hDatabaseReconnectTimer);
}

static void ConnectVoteMenuDatabase()
{
    Db_CancelTimer(g_hDatabaseReconnectTimer);
    Db_Close(g_Database, g_DatabaseReady);

    char dbConfig[64];
    if (g_CvarDatabase != null)
    {
        g_CvarDatabase.GetString(dbConfig, sizeof(dbConfig));
        TrimString(dbConfig);
    }
    if (!dbConfig[0])
    {
        strcopy(dbConfig, sizeof(dbConfig), VOTEMENU_DB_CONFIG_DEFAULT);
    }

    if (!Db_CheckConfigOrLog("votemenu", dbConfig))
    {
        return;
    }

    SQL_TConnect(SQL_OnVoteMenuDatabaseConnected, dbConfig);
}

static void ScheduleVoteMenuDatabaseReconnect(float delay = DB_RECONNECT_DELAY)
{
    g_DatabaseReady = false;
    if (g_hDatabaseReconnectTimer == null)
    {
        g_hDatabaseReconnectTimer = CreateTimer(delay, Timer_ReconnectVoteMenuDatabase, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

public Action Timer_ReconnectVoteMenuDatabase(Handle timer, any data)
{
    g_hDatabaseReconnectTimer = null;
    ConnectVoteMenuDatabase();
    return Plugin_Stop;
}

static bool IsVoteMenuBusy()
{
    return g_VoteInProgress || g_VoteOutcomePending;
}

static bool IsPointsStoreAvailable()
{
    return GetFeatureStatus(FeatureType_Native, "PointsStore_SpendBonusPoints") == FeatureStatus_Available;
}

static bool IsVoteMenuAdmin(int client)
{
    return client > 0 && CheckCommandAccess(client, "sm_votemenu", ADMFLAG_GENERIC, true);
}

static bool DoesClientHideVoteMenus(int client)
{
    return GetClientVoteMenuPreference(client) != VOTEMENU_SHOW_VOTES;
}

static bool DoesClientAutoVoteYes(int client)
{
    return GetClientVoteMenuPreference(client) == VOTEMENU_HIDE_AND_AUTO_YES;
}

static bool DoesClientAutoVoteNo(int client)
{
    return GetClientVoteMenuPreference(client) == VOTEMENU_HIDE_AND_AUTO_NO;
}

static int GetClientVoteMenuPreference(int client)
{
    if (client <= 0 || client > MaxClients || !AreClientCookiesCached(client))
    {
        return VOTEMENU_SHOW_VOTES;
    }

    char value[4];
    GetClientCookie(client, g_NoVotesCookie, value, sizeof(value));
    int preference = StringToInt(value);
    if (preference < VOTEMENU_SHOW_VOTES || preference > VOTEMENU_HIDE_AND_AUTO_NO)
    {
        return VOTEMENU_SHOW_VOTES;
    }

    return preference;
}

static bool AreVoteMenuAdminsRequired()
{
    return g_CvarAdmins != null && g_CvarAdmins.BoolValue;
}

static bool AreVoteMenuAdminsFree()
{
    return g_CvarAdminsFree != null && g_CvarAdminsFree.BoolValue;
}

static int GetVoteMenuPlayerCount()
{
    if (GetFeatureStatus(FeatureType_Native, "DGM_RealPlayerCount") == FeatureStatus_Available)
    {
        return DGM_RealPlayerCount();
    }

    int count = 0;
    for (int client = 1; client <= MaxClients; client++)
    {
        if (IsClientInGame(client) && !IsFakeClient(client) && GetClientTeam(client) >= 2)
        {
            count++;
        }
    }

    return count;
}

static int GetVoteMenuCost()
{
    if (g_CvarShopCost == null)
    {
        return 0;
    }

    int cost = g_CvarShopCost.IntValue;
    return cost > 0 ? cost : 0;
}

static void GetVoteMenuCurrencyShort(char[] buffer, int maxlen)
{
    ConVar currency = FindConVar("sm_points_store_currency_short");
    if (currency == null)
    {
        strcopy(buffer, maxlen, "BP");
        return;
    }

    currency.GetString(buffer, maxlen);
    TrimString(buffer);
    if (buffer[0] == '\0')
    {
        strcopy(buffer, maxlen, "BP");
    }
}

static bool IsVoteMenuShopEnabled(int client)
{
    if (GetVoteMenuPlayerCount() < VOTEMENU_FREE_PLAYERCOUNT_THRESHOLD
        || (AreVoteMenuAdminsFree() && IsVoteMenuAdmin(client)))
    {
        return false;
    }

    return g_CvarShop != null && g_CvarShop.BoolValue && GetVoteMenuCost() > 0 && IsPointsStoreAvailable();
}

static int GetFailedVoteCooldownSeconds()
{
    if (g_CvarFailedVoteCooldown == null)
    {
        return 0;
    }

    int seconds = RoundToFloor(g_CvarFailedVoteCooldown.FloatValue);
    return seconds > 0 ? seconds : 0;
}

static int GetVoteMenuDelayRemaining(int client)
{
    int mapDelay = g_CvarMapStartDelay != null ? g_CvarMapStartDelay.IntValue : 0;
    int mapRemaining = mapDelay - RoundToFloor(GetGameTime());
    if (mapRemaining < 0)
    {
        mapRemaining = 0;
    }

    int clientDelay = g_CvarClientConnectDelay != null ? g_CvarClientConnectDelay.IntValue : 0;
    int clientRemaining = clientDelay - RoundToFloor(GetClientTime(client));
    if (clientRemaining < 0)
    {
        clientRemaining = 0;
    }

    return mapRemaining > clientRemaining ? mapRemaining : clientRemaining;
}

static int GetFailedVoteCooldownRemaining(const char[] optionId)
{
    if (g_FailedVoteCooldowns == null || optionId[0] == '\0')
    {
        return 0;
    }

    int expiresAt = 0;
    if (!g_FailedVoteCooldowns.GetValue(optionId, expiresAt))
    {
        return 0;
    }

    int remaining = expiresAt - GetTime();
    if (remaining <= 0)
    {
        g_FailedVoteCooldowns.Remove(optionId);
        return 0;
    }

    return remaining;
}

static void SetFailedVoteCooldown(const char[] optionId)
{
    int seconds = GetFailedVoteCooldownSeconds();
    if (seconds <= 0 || g_FailedVoteCooldowns == null || optionId[0] == '\0')
    {
        return;
    }

    g_FailedVoteCooldowns.SetValue(optionId, GetTime() + seconds);
}

static void FormatVoteMenuTitle(int client, char[] title, int maxlen)
{
    if (!IsVoteMenuShopEnabled(client))
    {
        strcopy(title, maxlen, "Start a vote");
        return;
    }

    char currency[VOTEMENU_CURRENCY_SHORT_MAX];
    GetVoteMenuCurrencyShort(currency, sizeof(currency));
    Format(title, maxlen, "Start a vote (%d %s)", GetVoteMenuCost(), currency);
}

static bool PrepareVoteMenuCharge(int client, int fixedCost)
{
    ClearPendingVoteCharge();

    if (!fixedCost && !IsVoteMenuShopEnabled(client))
    {
        return true;
    }

    if (!IsPointsStoreAvailable())
    {
        CPrintToChat(client, "{red}[Vote]{default} Vote payments are unavailable.");
        return false;
    }
    int cost = fixedCost ? fixedCost : GetVoteMenuCost();
    if (!Db_IsReady(g_Database, g_DatabaseReady))
    {
        CPrintToChat(client, "{red}[Vote]{default} Vote payments are not ready yet.");
        ConnectVoteMenuDatabase();
        return false;
    }

    char steamId[32];
    if (!Kogasa_GetClientSteamId64(client, steamId, sizeof(steamId), true))
    {
        CPrintToChat(client, "{red}[Vote]{default} Could not read your SteamID64 for the vote charge.");
        return false;
    }

    if (GetFeatureStatus(FeatureType_Native, "PointsStore_AreBonusPointsLoaded") == FeatureStatus_Available
        && !PointsStore_AreBonusPointsLoaded(client))
    {
        CPrintToChat(client, "{red}[Vote]{default} Your store balance is still loading.");
        return false;
    }

    if (GetFeatureStatus(FeatureType_Native, "PointsStore_GetBonusPoints") == FeatureStatus_Available)
    {
        int balance = PointsStore_GetBonusPoints(client);
        if (balance < cost)
        {
            char currency[VOTEMENU_CURRENCY_SHORT_MAX];
            GetVoteMenuCurrencyShort(currency, sizeof(currency));
            CPrintToChat(client, "{red}[Vote]{default} Starting a vote costs {gold}%d %s{default}; your balance is {lightgreen}%d %s{default}.", cost, currency, balance, currency);
            return false;
        }
    }

    g_PendingVoteCharge = true;
    g_PendingChargeUserId = GetClientUserId(client);
    g_PendingChargeCost = cost;
    strcopy(g_PendingChargeSteamId64, sizeof(g_PendingChargeSteamId64), steamId);
    GetClientName(client, g_PendingChargeName, sizeof(g_PendingChargeName));
    return true;
}

static bool StartYesNoVote(int initiator)
{
    if (IsVoteMenuBusy() || !IsNewVoteAllowed())
    {
        CPrintToChat(initiator, "{red}[Vote]{default} A vote is already running or cooling down.");
        return false;
    }

    int cooldownRemaining = GetFailedVoteCooldownRemaining(g_CurrentVote.id);
    if (cooldownRemaining > 0)
    {
        CPrintToChat(initiator, "{red}[Vote]{default} That vote selection can be called again in {gold}%d seconds{default}.", cooldownRemaining);
        return false;
    }

    int recipients[MAXPLAYERS];
    int recipientCount = 0;
    for (int client = 1; client <= MaxClients; client++)
    {
        if (IsClientInGame(client) && !IsFakeClient(client) && !DoesClientHideVoteMenus(client))
        {
            recipients[recipientCount++] = client;
        }
    }

    CaptureCurrentVoteInitiator(initiator);
    ResetWeightedVoteState();
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || IsFakeClient(client))
        {
            continue;
        }

        if (DoesClientAutoVoteYes(client))
        {
            g_WeightedVoteChoice[client] = 1;
            g_WeightedVoteWeight[client] = GetVoteMenuClientVoteWeight(client);
        }
        else if (DoesClientAutoVoteNo(client))
        {
            g_WeightedVoteChoice[client] = 2;
            g_WeightedVoteWeight[client] = GetVoteMenuClientVoteWeight(client);
        }
    }

    if (GetClientVoteMenuPreference(initiator) == VOTEMENU_HIDE_VOTES)
    {
        g_WeightedVoteChoice[initiator] = 1;
        g_WeightedVoteWeight[initiator] = GetVoteMenuClientVoteWeight(initiator);
    }

    int automaticYesVotes = 0;
    int automaticNoVotes = 0;
    int automaticTotalVotes = 0;
    GetWeightedVoteTotals(automaticYesVotes, automaticNoVotes, automaticTotalVotes);
    if (recipientCount == 0 && automaticTotalVotes == 0)
    {
        ClearCurrentVoteInitiator();
        CPrintToChat(initiator, "{red}[Vote]{default} No clients are accepting Votemenu votes.");
        return false;
    }

    char startMsg[384];
    char announcer[128];
    char detail[256];
    if (g_CurrentVote.announcer[0] != '\0')
    {
        strcopy(announcer, sizeof(announcer), g_CurrentVote.announcer);
    }
    else
    {
        strcopy(announcer, sizeof(announcer), "{green}Someone");
    }
    if (g_CurrentVote.message[0] != '\0')
    {
        strcopy(detail, sizeof(detail), g_CurrentVote.message);
    }
    else
    {
        strcopy(detail, sizeof(detail), g_CurrentVote.id);
    }

    if (StrContains(detail, "has started ", false) == 0)
    {
        ReplaceStringEx(detail, sizeof(detail), "has started ", "started ", -1, -1, false);
    }

    Format(startMsg, sizeof(startMsg), "%s {default}%s Required: {gold}%d%%{default}", announcer, detail, GetVoteRequiredPercent(g_CurrentVote.ratio));
    if (g_CurrentVote.renameSerial)
        AnnounceRename(initiator, GetClientFromSerial(g_CurrentVote.renameSerial));
    else
        CPrintToChatAll("%s", startMsg);
    LogVoteMenuVoteStarted(initiator, detail);

    if (recipientCount == 0)
    {
        ResolveCurrentWeightedVote();
        ResetWeightedVoteState();
        return true;
    }

    Menu vote = new Menu(YesNoVoteHandler, MENU_ACTIONS_ALL);
    char title[256];
    if (g_CurrentVote.name[0])
    {
        strcopy(title, sizeof(title), g_CurrentVote.name);
    }
    else
    {
        strcopy(title, sizeof(title), detail);
    }
    if (g_CurrentVote.renameSerial)
        vote.SetTitle("Vote: %s\n80%% required", title);
    else
        vote.SetTitle("Vote: %s", title);
    vote.AddItem("yes", "Yes");
    vote.AddItem("no", "No");
    vote.ExitButton = false;
    vote.ExitBackButton = false;

    int voteDuration = RoundToNearest(g_CvarVoteDuration.FloatValue);
    if (!vote.DisplayVote(recipients, recipientCount, voteDuration))
    {
        delete vote;
        ClearCurrentVoteInitiator();
        return false;
    }

    g_VoteInProgress = true;
    return true;
}

public int YesNoVoteHandler(Menu menu, MenuAction action, int param1, int param2)
{
    if (action == MenuAction_End)
    {
        g_VoteInProgress = false;
        ResetWeightedVoteState();
        delete menu;
    }
    else if (action == MenuAction_Select)
    {
        TrackWeightedVoteSelection(menu, param1, param2);
    }
    else if (action == MenuAction_VoteEnd)
    {
        ResolveCurrentWeightedVote();
    }
    else if (action == MenuAction_VoteCancel)
    {
        g_VoteInProgress = false;
        int reason = param1;
        if (reason == VoteCancel_NoVotes)
        {
            int yesVotes = 0;
            int noVotes = 0;
            int totalVotes = 0;
            GetWeightedVoteTotals(yesVotes, noVotes, totalVotes);
            if (totalVotes > 0 || g_CurrentVote.rigged)
            {
                ResolveCurrentWeightedVote();
                return 0;
            }

            SetFailedVoteCooldown(g_CurrentVote.id);
            CPrintToChatAll("{red}[Vote]{default} Vote failed: no votes received.");
        }
        else
        {
            CPrintToChatAll("{red}[Vote]{default} Vote cancelled.");
        }
        ResetWeightedVoteState();
        ClearPendingVoteCharge();
        ClearCurrentVoteInitiator();
    }
    return 0;
}

static void ResetWeightedVoteState()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        g_WeightedVoteChoice[client] = 0;
        g_WeightedVoteWeight[client] = 0;
    }
}

static int GetVoteMenuClientVoteWeight(int client)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
    {
        return 0;
    }

    int level = 0;
    if (GetFeatureStatus(FeatureType_Native, "AdminsDB_GetClientWhitelistLevel") == FeatureStatus_Available)
    {
        level = AdminsDB_GetClientWhitelistLevel(client);
    }

    int weight = 1 + Membership_EffectiveVoteLevel(client, level);
    return weight > 0 ? weight : 0;
}

static void TrackWeightedVoteSelection(Menu menu, int client, int item)
{
    if (client <= 0 || client > MaxClients)
    {
        return;
    }

    char info[8];
    menu.GetItem(item, info, sizeof(info));

    if (StrEqual(info, "yes"))
    {
        g_WeightedVoteChoice[client] = 1;
    }
    else if (StrEqual(info, "no"))
    {
        g_WeightedVoteChoice[client] = 2;
    }
    else
    {
        g_WeightedVoteChoice[client] = 0;
    }

    g_WeightedVoteWeight[client] = GetVoteMenuClientVoteWeight(client);
}

static void GetWeightedVoteTotals(int &yesVotes, int &noVotes, int &totalVotes)
{
    yesVotes = 0;
    noVotes = 0;
    totalVotes = 0;

    for (int client = 1; client <= MaxClients; client++)
    {
        int weight = g_WeightedVoteWeight[client];
        if (weight <= 0)
        {
            continue;
        }

        if (g_WeightedVoteChoice[client] == 1)
        {
            yesVotes += weight;
            totalVotes += weight;
        }
        else if (g_WeightedVoteChoice[client] == 2)
        {
            noVotes += weight;
            totalVotes += weight;
        }
    }
}

static void ResolveCurrentWeightedVote()
{
    if (g_CurrentVote.renameSerial)
    {
        int target = GetClientFromSerial(g_CurrentVote.renameSerial);
        int caller = GetClientOfUserId(g_PendingChargeUserId);
        if (target <= 0 || !IsClientInGame(target) || caller <= 0 || !IsClientInGame(caller)
            || !IsPendingChargeClient(caller) || !IsPointsStoreAvailable() || RenameNameTaken(g_CurrentVote.newName))
        {
            CPrintToChatAll("{red}[Vote]{default} Rename vote cancelled. No gems charged.");
            ClearPendingVoteCharge();
            ClearCurrentVoteInitiator();
            return;
        }
    }
    int yesVotes = 0;
    int noVotes = 0;
    int totalVotes = 0;
    GetWeightedVoteTotals(yesVotes, noVotes, totalVotes);

    int actualYesVotes = yesVotes;
    int actualNoVotes = noVotes;
    int actualTotalVotes = totalVotes;
    float actualRatio = (actualTotalVotes > 0) ? float(actualYesVotes) / float(actualTotalVotes) : 0.0;
    float ratio = actualRatio;

    if (g_CurrentVote.rigged)
    {
        ApplyRiggedVoteResult(yesVotes, noVotes, totalVotes, ratio);
    }

    float requiredRatio = g_CurrentVote.rigged
        ? ClampVoteRatio(g_CurrentVote.ratio)
        : g_CurrentVote.ratio;
    bool passed = (totalVotes > 0) && (ratio >= requiredRatio);

    LogVoteMenuVoteResult(
        passed ? "passed" : "failed",
        yesVotes,
        noVotes,
        totalVotes,
        ratio,
        actualYesVotes,
        actualNoVotes,
        actualTotalVotes,
        actualRatio
    );
    AnnounceVoteResult(yesVotes, noVotes, ratio, passed);
    if (passed)
    {
        ChargePassedVoteAndExecuteOutcome();
    }
    else
    {
        SetFailedVoteCooldown(g_CurrentVote.id);
        ClearPendingVoteCharge();
        ExecuteVoteOutcome(false);
    }
}

static void ApplyRiggedVoteResult(int &yesVotes, int &noVotes, int &totalVotes, float &ratio)
{
    float minimumRatio = ClampVoteRatio(g_CurrentVote.ratio);
    float maximumRatio = minimumRatio + GetRandomFloat(
        VOTEMENU_RIGGED_MIN_MARGIN,
        VOTEMENU_RIGGED_MAX_MARGIN
    );
    maximumRatio = ClampVoteRatio(maximumRatio);

    float desiredRatio = (totalVotes > 0) ? float(yesVotes) / float(totalVotes) : minimumRatio;
    if (desiredRatio < minimumRatio)
    {
        desiredRatio = minimumRatio;
    }
    else if (desiredRatio > maximumRatio)
    {
        desiredRatio = maximumRatio;
    }

    // Keep the real turnout whenever an integer yes/no split fits the selected
    // range. For very small turnouts, grow the denominator only as much as is
    // necessary to represent a passing percentage inside that range.
    int candidateTotal = totalVotes > 0 ? totalVotes : 1;
    int maximumTotal = candidateTotal + VOTEMENU_RIGGED_MAX_EXTRA_VOTES;
    int minimumYes = 0;
    int maximumYes = 0;

    while (candidateTotal <= maximumTotal)
    {
        minimumYes = RoundToCeil(minimumRatio * float(candidateTotal));
        maximumYes = RoundToFloor(maximumRatio * float(candidateTotal));
        if (minimumYes <= maximumYes)
        {
            break;
        }
        candidateTotal++;
    }

    if (minimumYes > maximumYes)
    {
        candidateTotal = 100;
        minimumYes = RoundToCeil(minimumRatio * float(candidateTotal));
        maximumYes = RoundToFloor(maximumRatio * float(candidateTotal));
    }

    int candidateYes = RoundToNearest(desiredRatio * float(candidateTotal));
    if (candidateYes < minimumYes)
    {
        candidateYes = minimumYes;
    }
    else if (candidateYes > maximumYes)
    {
        candidateYes = maximumYes;
    }

    yesVotes = candidateYes;
    totalVotes = candidateTotal;
    noVotes = totalVotes - yesVotes;
    ratio = float(yesVotes) / float(totalVotes);
}

static float ClampVoteRatio(float ratio)
{
    if (ratio < 0.0)
    {
        return 0.0;
    }
    if (ratio > 1.0)
    {
        return 1.0;
    }
    return ratio;
}

static void ChargePassedVoteAndExecuteOutcome()
{
    if (!g_PendingVoteCharge)
    {
        ExecuteVoteOutcome(true);
        return;
    }

    int client = GetClientOfUserId(g_PendingChargeUserId);
    if (client > 0 && IsClientInGame(client) && IsPendingChargeClient(client) && IsPointsStoreAvailable())
    {
        if (!PointsStore_SpendBonusPoints(client, g_PendingChargeCost))
        {
            AnnounceVoteChargeFailure("payment could not be collected");
            ClearPendingVoteCharge();
            return;
        }

        char currency[VOTEMENU_CURRENCY_SHORT_MAX];
        GetVoteMenuCurrencyShort(currency, sizeof(currency));
        CPrintToChat(client, "{green}[Vote]{default} Vote passed; spent {gold}%d %s{default}.", g_PendingChargeCost, currency);
        ClearPendingVoteCharge();
        ExecuteVoteOutcome(true);
        ClearCurrentVoteInitiator();
        return;
    }

    ChargeOfflinePendingVoteAndExecute();
}

static bool IsPendingChargeClient(int client)
{
    char steamId[32];
    if (!Kogasa_GetClientSteamId64(client, steamId, sizeof(steamId), true))
    {
        return false;
    }

    return StrEqual(steamId, g_PendingChargeSteamId64, false);
}

static void ChargeOfflinePendingVoteAndExecute()
{
    if (!g_DatabaseReady || g_Database == null)
    {
        AnnounceVoteChargeFailure("payment database is unavailable");
        ClearPendingVoteCharge();
        ConnectVoteMenuDatabase();
        return;
    }

    char escapedSteamId[65];
    if (!EscapeVoteMenuSql(g_PendingChargeSteamId64, escapedSteamId, sizeof(escapedSteamId)))
    {
        AnnounceVoteChargeFailure("payment identity could not be escaped");
        ClearPendingVoteCharge();
        return;
    }

    DataPack pack = new DataPack();
    pack.WriteString(g_CurrentVote.winFile);
    pack.WriteString(g_PendingChargeSteamId64);
    pack.WriteString(g_PendingChargeName);
    pack.WriteCell(g_PendingChargeCost);

    char query[512];
    Format(query, sizeof(query),
        "UPDATE %s SET balance = balance - %d WHERE steamid64 = '%s' AND balance >= %d",
        POINTS_STORE_BALANCE_TABLE,
        g_PendingChargeCost,
        escapedSteamId,
        g_PendingChargeCost);

    g_VoteOutcomePending = true;
    ClearPendingVoteCharge();
    g_Database.Query(SQL_OnOfflineVoteChargeComplete, query, pack);
}

public void SQL_OnOfflineVoteChargeComplete(Database db, DBResultSet results, const char[] error, any data)
{
    DataPack pack = view_as<DataPack>(data);
    pack.Reset();

    char winFile[128];
    char steamId[32];
    char playerName[MAX_NAME_LENGTH];
    pack.ReadString(winFile, sizeof(winFile));
    pack.ReadString(steamId, sizeof(steamId));
    pack.ReadString(playerName, sizeof(playerName));
    int cost = pack.ReadCell();
    delete pack;

    g_VoteOutcomePending = false;

    if (error[0] != '\0')
    {
        LogError("[votemenu] Offline vote charge failed for %s: %s", steamId, error);
        AnnounceVoteChargeFailure("payment query failed");
        return;
    }

    if (results == null || results.AffectedRows <= 0)
    {
        char currency[VOTEMENU_CURRENCY_SHORT_MAX];
        GetVoteMenuCurrencyShort(currency, sizeof(currency));
        CPrintToChatAll("{red}[Vote]{default} Vote passed, but {gold}%s{default} could not be charged {gold}%d %s{default}; no action was taken.", playerName, cost, currency);
        ClearCurrentVoteInitiator();
        return;
    }

    char currency[VOTEMENU_CURRENCY_SHORT_MAX];
    GetVoteMenuCurrencyShort(currency, sizeof(currency));
    CPrintToChatAll("{green}[Vote]{default} Charged {gold}%s{default} {gold}%d %s{default} for the passed vote.", playerName, cost, currency);
    ExecuteVoteScript(winFile);
    ClearCurrentVoteInitiator();
}

static void AnnounceVoteChargeFailure(const char[] reason)
{
    CPrintToChatAll("{red}[Vote]{default} Vote passed, but %s; no action was taken.", reason);
    ClearCurrentVoteInitiator();
}

static void ClearPendingVoteCharge()
{
    g_PendingVoteCharge = false;
    g_PendingChargeUserId = 0;
    g_PendingChargeCost = 0;
    g_PendingChargeSteamId64[0] = '\0';
    g_PendingChargeName[0] = '\0';
}

static bool EscapeVoteMenuSql(const char[] input, char[] output, int maxlen)
{
    if (g_Database == null)
    {
        strcopy(output, maxlen, input);
        return false;
    }

    int written = 0;
    return g_Database.Escape(input, output, maxlen, written);
}

static void AnnounceVoteResult(int yesVotes, int noVotes, float ratio, bool passed)
{
    char buffer[192];
    Format(buffer, sizeof(buffer), "{green}Yes{default}: %d  {red}No{default}: %d  ({gold}%.0f%% yes{default})", yesVotes, noVotes, ratio * 100.0);
    CPrintToChatAll("%s", buffer);

    if (passed)
    {
        CPrintToChatAll("{green}[Vote]{default} Vote passed.");
    }
    else
    {
        CPrintToChatAll("{red}[Vote]{default} Vote failed.");
    }
}

static int GetVoteRequiredPercent(float ratio)
{
    if (ratio < 0.0)
    {
        ratio = 0.0;
    }
    else if (ratio > 1.0)
    {
        ratio = 1.0;
    }

    return RoundToCeil((ratio * 100.0) - 0.001);
}

static void ExecuteVoteOutcome(bool passed)
{
    if (g_CurrentVote.renameSerial)
    {
        int target = GetClientFromSerial(g_CurrentVote.renameSerial);
        if (passed && target > 0 && IsClientInGame(target))
            SetClientName(target, g_CurrentVote.newName);
        ClearCurrentVoteInitiator();
        return;
    }
    char script[128];
    if (passed)
    {
        strcopy(script, sizeof(script), g_CurrentVote.winFile);
    }
    else
    {
        strcopy(script, sizeof(script), g_CurrentVote.loseFile);
    }

    if (!script[0])
    {
        ClearCurrentVoteInitiator();
        return;
    }

    ExecuteVoteScript(script);
    ClearCurrentVoteInitiator();
}

static void ExecuteVoteScript(const char[] script)
{
    if (!script[0])
    {
        return;
    }

    char cmd[192];
    Format(cmd, sizeof(cmd), "exec %s%s", VOTEMENU_CFG_PREFIX, script);
    ServerCommand("%s", cmd);
}

static void CaptureCurrentVoteInitiator(int client)
{
    g_CurrentVoteInitiatorUserId = GetClientUserId(client);
    g_CurrentVoteInitiatorSteamId64[0] = '\0';
    g_CurrentVoteInitiatorName[0] = '\0';

    Kogasa_GetClientSteamId64(client, g_CurrentVoteInitiatorSteamId64, sizeof(g_CurrentVoteInitiatorSteamId64), true);
    GetClientName(client, g_CurrentVoteInitiatorName, sizeof(g_CurrentVoteInitiatorName));
}

static void ClearCurrentVoteInitiator()
{
    g_CurrentVoteInitiatorUserId = 0;
    g_CurrentVoteInitiatorSteamId64[0] = '\0';
    g_CurrentVoteInitiatorName[0] = '\0';
}

static int GetVoteMenuMapElapsedSeconds()
{
    int now = GetTime();
    if (g_MapStartedAt <= 0 || now < g_MapStartedAt)
    {
        return 0;
    }

    return now - g_MapStartedAt;
}

static void SanitizeVoteMenuStatsField(const char[] input, char[] output, int maxlen)
{
    int pos = 0;
    for (int i = 0; input[i] != '\0' && pos < maxlen - 1; i++)
    {
        char c = input[i];
        if (c == '|' || c == '\n' || c == '\r' || c == '\t')
        {
            c = ' ';
        }

        output[pos++] = c;
    }
    output[pos] = '\0';
    TrimString(output);
}

static void GetCurrentVoteStatsFields(char[] optionId, int optionIdLen, char[] optionName, int optionNameLen)
{
    SanitizeVoteMenuStatsField(g_CurrentVote.id, optionId, optionIdLen);
    if (g_CurrentVote.name[0])
    {
        SanitizeVoteMenuStatsField(g_CurrentVote.name, optionName, optionNameLen);
        return;
    }
    if (g_CurrentVote.message[0])
    {
        SanitizeVoteMenuStatsField(g_CurrentVote.message, optionName, optionNameLen);
        return;
    }

    strcopy(optionName, optionNameLen, optionId);
}

static void GetCurrentVoteInitiatorStatsFields(char[] steamId, int steamIdLen, char[] playerName, int playerNameLen)
{
    strcopy(steamId, steamIdLen, g_CurrentVoteInitiatorSteamId64);
    SanitizeVoteMenuStatsField(g_CurrentVoteInitiatorName, playerName, playerNameLen);
}

static void LogVoteMenuVoteStarted(int client, const char[] detail)
{
    char optionId[96];
    char optionName[160];
    char playerName[MAX_NAME_LENGTH];
    char steamId[32];
    char cleanDetail[256];
    GetCurrentVoteStatsFields(optionId, sizeof(optionId), optionName, sizeof(optionName));
    GetCurrentVoteInitiatorStatsFields(steamId, sizeof(steamId), playerName, sizeof(playerName));
    SanitizeVoteMenuStatsField(detail, cleanDetail, sizeof(cleanDetail));

    char message[640];
    Format(message, sizeof(message),
        "event=vote_started|option_id=%s|option_name=%s|detail=%s|client=%d|userid=%d|steamid64=%s|name=%s|required_ratio=%.4f|required_percent=%d|rigged=%d|map_elapsed_seconds=%d|cost=%d|shop_enabled=%d",
        optionId,
        optionName,
        cleanDetail,
        client,
        g_CurrentVoteInitiatorUserId,
        steamId,
        playerName,
        g_CurrentVote.ratio,
        GetVoteRequiredPercent(g_CurrentVote.ratio),
        g_CurrentVote.rigged ? 1 : 0,
        GetVoteMenuMapElapsedSeconds(),
        g_PendingChargeCost,
        g_PendingVoteCharge ? 1 : 0);
    PluginStats_Record("vote_started", message);
}

static void LogVoteMenuVoteResult(
    const char[] result,
    int yesVotes,
    int noVotes,
    int totalVotes,
    float yesRatio,
    int actualYesVotes,
    int actualNoVotes,
    int actualTotalVotes,
    float actualYesRatio
)
{
    char optionId[96];
    char optionName[160];
    char playerName[MAX_NAME_LENGTH];
    char steamId[32];
    GetCurrentVoteStatsFields(optionId, sizeof(optionId), optionName, sizeof(optionName));
    GetCurrentVoteInitiatorStatsFields(steamId, sizeof(steamId), playerName, sizeof(playerName));

    char message[768];
    Format(message, sizeof(message),
        "event=vote_result|result=%s|option_id=%s|option_name=%s|userid=%d|steamid64=%s|name=%s|yes_votes=%d|no_votes=%d|total_votes=%d|yes_ratio=%.4f|required_ratio=%.4f|required_percent=%d|rigged=%d|actual_yes_votes=%d|actual_no_votes=%d|actual_total_votes=%d|actual_yes_ratio=%.4f|map_elapsed_seconds=%d|cost=%d|shop_enabled=%d",
        result,
        optionId,
        optionName,
        g_CurrentVoteInitiatorUserId,
        steamId,
        playerName,
        yesVotes,
        noVotes,
        totalVotes,
        yesRatio,
        g_CurrentVote.ratio,
        GetVoteRequiredPercent(g_CurrentVote.ratio),
        g_CurrentVote.rigged ? 1 : 0,
        actualYesVotes,
        actualNoVotes,
        actualTotalVotes,
        actualYesRatio,
        GetVoteMenuMapElapsedSeconds(),
        g_PendingChargeCost,
        g_PendingVoteCharge ? 1 : 0);
    PluginStats_Record("vote_result", message);
}

static int FindVoteIndex(const char[] id)
{
    VoteOption opt;
    for (int i = 0; i < g_VoteOptions.Length; i++)
    {
        g_VoteOptions.GetArray(i, opt);
        if (StrEqual(opt.id, id, false))
        {
            return i;
        }
    }
    return -1;
}

static bool GetCurrentGamemodeKey(char[] gamemodeKey, int maxlen)
{
    gamemodeKey[0] = '\0';
    if (GetFeatureStatus(FeatureType_Native, "DGM_GetGameModeKey") != FeatureStatus_Available)
    {
        return false;
    }

    return DGM_GetGameModeKey(gamemodeKey, maxlen) && gamemodeKey[0] != '\0';
}

static bool IsGamemodeExcluded(const char[] excludedGamemodes, const char[] gamemodeKey)
{
    if (excludedGamemodes[0] == '\0' || gamemodeKey[0] == '\0')
    {
        return false;
    }

    char entries[VOTEMENU_MAX_EXCLUDED_GAMEMODES][VOTEMENU_GAMEMODE_KEY_MAX];
    int count = ExplodeString(excludedGamemodes, ",", entries, sizeof(entries), sizeof(entries[]));
    for (int i = 0; i < count; i++)
    {
        TrimString(entries[i]);
        if (entries[i][0] != '\0' && StrEqual(entries[i], gamemodeKey, false))
        {
            return true;
        }
    }

    return false;
}

static bool GetVoteMenuConfigBool(KeyValues kv, const char[] key, bool defaultValue = false)
{
    char value[16];
    strcopy(value, sizeof(value), defaultValue ? "true" : "false");
    kv.GetString(key, value, sizeof(value), value);
    TrimString(value);

    return StrEqual(value, "true", false)
        || StrEqual(value, "yes", false)
        || StrEqual(value, "on", false)
        || StringToInt(value) != 0;
}

static void LoadVoteMenuConfig()
{
    g_VoteOptions.Clear();

    char path[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), "%s", VOTEMENU_CONFIG);

    KeyValues kv = new KeyValues("votemenu");
    if (!kv.ImportFromFile(path))
    {
        LogError("[votemenu] Failed to read config: %s", path);
        delete kv;
        return;
    }

    if (!kv.GotoFirstSubKey(false))
    {
        delete kv;
        return;
    }

    char section[64];
    do
    {
        kv.GetSectionName(section, sizeof(section));

        // Omit disabled entries from both menus and configured chat listeners.
        if (GetVoteMenuConfigBool(kv, "disabled"))
        {
            continue;
        }

        VoteOption opt;
        strcopy(opt.id, sizeof(opt.id), section);
        kv.GetString("name", opt.name, sizeof(opt.name), "");
        kv.GetString("announcer", opt.announcer, sizeof(opt.announcer), "");
        kv.GetString("message", opt.message, sizeof(opt.message), section);
        kv.GetString("listener", opt.listener, sizeof(opt.listener), "");
        kv.GetString("excluded_gamemodes", opt.excludedGamemodes, sizeof(opt.excludedGamemodes), "");
        opt.ratio = kv.GetFloat("ratio", 0.6);
        opt.rigged = GetVoteMenuConfigBool(kv, "rigged");
        kv.GetString("win", opt.winFile, sizeof(opt.winFile), "");
        // Accept a stray key name if the config has a typo like lose'
        kv.GetString("lose", opt.loseFile, sizeof(opt.loseFile), "");
        if (!opt.loseFile[0])
        {
            kv.GetString("lose'", opt.loseFile, sizeof(opt.loseFile), "");
        }

        g_VoteOptions.PushArray(opt);
    }
    while (kv.GotoNextKey(false));

    delete kv;
}

// Fixture-only entry points into file-private policy; absent from production.
#if defined VOTEMENU_POLICY_TEST
bool VoteMenu_TestConfigBool(KeyValues kv, const char[] key)
{
    return GetVoteMenuConfigBool(kv, key);
}
void VoteMenu_TestLoadConfig()
{
    LoadVoteMenuConfig();
}
int VoteMenu_TestFindVote(const char[] id)
{
    return FindVoteIndex(id);
}
#endif
