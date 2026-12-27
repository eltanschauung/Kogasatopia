/** Unified TF2 weapon configuration, custom loadout, models, sounds and gameplay. */
#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <clientprefs>
#include <sdkhooks>
#include <sdktools>
#include <sdktools_sound>
#include <weapons_ext>
#include <weapons_view>
#include <weapons_utils>
#include <tf_econ_data>
#include <weapons_attributes>
#include <tf2_stocks>
#include <weapons_damage>
#include <morecolors>
#include <sourcescramble>
#include <dhooks>
#include <addplayerhealth>
#include <stocksoup/convars>
#include <stocksoup/handles>
#include <stocksoup/math>
#include <stocksoup/tf/econ>
#include <stocksoup/tf/entity_prop_stocks>
#include <stocksoup/tf/weapon>

#undef REQUIRE_PLUGIN
#include <dgm_api>
#include <points_store_api>
#define REQUIRE_PLUGIN
#include <plugin_statistics>
#undef REQUIRE_PLUGIN
#include <amplifier>
#define REQUIRE_PLUGIN
#include <kogasa_performance>
#define WEAPONS_INCLUDE_SHAREDDEFS_ONLY
#include <weapons>
#include "include/database.inc"
#include "include/steam_identity.inc"
#include "include/item_indexes.inc"
#include "include/client_validation.inc"
#include "include/strings.inc"
#include "include/tf2_classes.inc"

#tryinclude <autoversioning/version>
#if defined __ninjabuild_auto_version_included
    #define VERSION_SUFFIX "-" ... GIT_COMMIT_SHORT_HASH
#else
    #define VERSION_SUFFIX ""
#endif

public Plugin myinfo =
{
    name = "Weapons",
    author = "nosoop, Hombre, tsuza, Mir, Huutti, Utsuho, Sappykun, Nanochip, Leonardo, FlaminSarge, AndrewBetson, rtldg, pufftwitt, MikeJS, Jaro 'Monkeys' Vanderheijden, Codex",
    description = "Unified custom weapons, weapon behavior, models, sounds, and loadouts.",
    version = "7.5.2" ... VERSION_SUFFIX,
    url = "https://kogasa.tf"
};

#define MAX_ITEM_IDENTIFIER_LENGTH 64
#define MAX_ITEM_NAME_LENGTH 128
#define MAX_ITEM_DESCRIPTION_LENGTH 512
#define WEAPONS_CONFIG_PATH "configs/weapons.cfg"
#define WEAPONS_CONFIG_ROOT "Weapons"
#define WEAPONS_ITEM_CLASSES_SECTION "ItemClasses"
#define WEAPONS_CONFIG_ITEM_SECTION "CustomWeapons"
#define WEAPONS_CONFIG_SOUND_SECTION "SoundGroups"
#define NUM_ITEMS 7
#define NUM_PLAYER_CLASSES 10
#define WEAPONS_STATS_DB_CONFIG_DEFAULT "default"
// Preserve existing statistics and external integrations.
#define WEAPONS_STATS_STATE_TABLE "cwx_weapon_popularity"
#define ATTRIB_NAME_CUSTOM_UID "random drop line item unusual list"
#define POINTS_STORE_HAS_PURCHASE_NATIVE "PointsStore_HasPurchase"

bool g_bRetrievedLoadout[MAXPLAYERS + 1];
Cookie g_ItemPersistCookies[NUM_PLAYER_CLASSES][NUM_ITEMS];
bool g_bForceReequipItems[MAXPLAYERS + 1];
enum WeaponsHtmlMotdPreference
{
    WeaponsHtmlMotd_Unknown = 0,
    WeaponsHtmlMotd_Enabled,
    WeaponsHtmlMotd_Disabled
};
WeaponsHtmlMotdPreference g_WeaponsHtmlMotdPreference[MAXPLAYERS + 1];
ConVar sm_weapons_enable_loadout;
ConVar sm_weapons_statistics;
ConVar sm_weapons_statistics_database;
ConVar sm_weapons_validate_debug;
ConVar sm_weapons_validate_repair;
ConVar sm_weapons_hide_reskin_only;
ConVar sm_weapons_free;
ConVar mp_stalemate_meleeonly;
Database g_WeaponsStatsDb = null;
bool g_WeaponsStatsDbReady = false;
bool g_WeaponsStatsIsMySql = false;
Handle g_hWeaponsStatsDbReconnectTimer = null;
Handle g_hOnItemRuntimeStateReady = null;
int g_attrdef_AllowedInMedievalMode;

#include "weapons/custom_attributes.sp"
#include "weapons/whitelist.sp"
#include "weapons/view_preferences.sp"
#include "weapons/sentry_settings.sp"
#include "weapons/econ_attributes.sp"
#include "weapons/movement_attributes.sp"
#include "weapons/item_config.sp"
#include "weapons/item_entity.sp"
#include "weapons/hats.sp"
#include "weapons/hat_visibility.sp"
#include "weapons/item_export.sp"
#include "weapons/loadout_entries.sp"
#include "weapons/weapon_paints.sp"
#include "weapons/loadout_radio_menu.sp"
#include "weapons/sound_overrides.sp"
#include "weapons/model_overrides.sp"
#include "weapons/gameplay.sp"
#include "weapons/building_crit_damage.sp"
#include "weapons/building_restrictions.sp"
#include "weapons/commands.sp"
#include "weapons/equip_commands.sp"
#include "weapons/loadout_controller.sp"
#include "weapons/inventory_diagnostics.sp"
#include "weapons/web_loadout.sp"
#include "weapons/statistics_persistence.sp"

public APLRes AskPluginLoad2(Handle self, bool late, char[] error, int maxlen)
{
    WeaponsCustomAttributes_RegisterNatives(late);
    CustomHats_RegisterNatives();
    MarkNativeAsOptional("Amplifier_DestroyOwnedBuildings");
    MarkNativeAsOptional("DGM_CurrentNormalizedMap");
    MarkNativeAsOptional("DGM_NormalizeMapName");
    MarkNativeAsOptional("DGM_GetGameModeKey");
    RegPluginLibrary("weapons");
    WeaponsGameplay_RegisterNatives();
    CreateNative("Weapons_SetPlayerLoadoutItem", Native_SetPlayerLoadoutItem);
    CreateNative("Weapons_RemovePlayerLoadoutItem", Native_RemovePlayerLoadoutItem);
    CreateNative("Weapons_GetPlayerLoadoutItem", Native_GetPlayerLoadoutItem);
    CreateNative("Weapons_EquipPlayerItem", Native_EquipPlayerItem);
    CreateNative("Weapons_CanPlayerAccessItem", Native_CanPlayerAccessItem);
    CreateNative("Weapons_GetItemList", Native_GetItemList);
    CreateNative("Weapons_IsItemUIDValid", Native_IsItemUIDValid);
    CreateNative("Weapons_GetItemUIDFromEntity", Native_GetItemUIDFromEntity);
    CreateNative("Weapons_GetItemDisplayName", Native_GetItemDisplayName);
    CreateNative("Weapons_IsItemReskinOnly", Native_IsItemReskinOnly);
    CreateNative("Weapons_GetItemExtData", Native_GetItemExtData);
    CreateNative("Weapons_GetItemLoadoutSlot", Native_GetItemLoadoutSlot);
    CreateNative("Weapons_GetKillingWeapon", Native_GetKillingWeapon);
    return APLRes_Success;
}

public void OnPluginStart()
{
    RegAdminCmd("sm_weapons_visual_status", WeaponsVisual_Status, ADMFLAG_ROOT);
    WeaponsEcon_OnPluginStart();
    WeaponsView_OnPluginStart();
    WeaponsSentry_OnPluginStart();
    WeaponsCustomAttributes_OnPluginStart();
    WeaponsMovement_OnPluginStart();
    CustomHats_OnPluginStart();
    WeaponsHatVisibility_OnPluginStart();
    WeaponsPaint_OnPluginStart();
    LoadTranslations("weapons.phrases");
    LoadTranslations("common.phrases");
    LoadTranslations("core.phrases");
    GameData gameConf = new GameData("weapons.games");
    if (gameConf == null)
    {
        SetFailState("Failed to load gamedata (weapons.games.txt).");
    }
    Handle manageWeapons = DHookCreateFromConf(gameConf, "CTFPlayer::ManageRegularWeapons()");
    if (manageWeapons == null)
    {
        delete gameConf;
        SetFailState("Failed to create required weapon loadout detours.");
    }
    // The existing native whitelist extension now owns the sole loadout hook.
    // ManageRegularWeapons remains the cold inventory/reconciliation boundary.
    WeaponsLoadout_Bind(WeaponsNative_ResolveCustomItem, WeaponsWhitelist_QueueNotice);
    DHookEnableDetour(manageWeapons, false, OnManageRegularWeaponsPre);
    DHookEnableDetour(manageWeapons, true, OnManageRegularWeaponsPost);
    WeaponsInventoryDiagnostics_Init();
    WeaponsGameplay_OnPluginStart(gameConf);
    WeaponsSound_OnPluginStart(gameConf);
    delete gameConf;
    HookUserMessage(GetUserMessageId("PlayerLoadoutUpdated"), OnPlayerLoadoutUpdated,
        .post = OnPlayerLoadoutUpdatedPost);
    HookEvent("post_inventory_application", Weapons_OnInventoryApplied, EventHookMode_Post);
    WeaponsBuildings_OnPluginStart();
    CreateVersionConVar("sm_weapons_version", "Unified weapons plugin version.");
    sm_weapons_enable_loadout = CreateConVar("sm_weapons_enable_loadout", "1", "Allows players to receive custom items they have selected.");
    sm_weapons_enable_loadout.AddChangeHook(WeaponsNative_OnEnabledChanged);
    sm_weapons_statistics = CreateConVar("sm_weapons_statistics", "1", "Record custom weapons equip/unequip popularity statistics.", _, true, 0.0, true, 1.0);
    sm_weapons_statistics_database = CreateConVar("sm_weapons_statistics_database", WEAPONS_STATS_DB_CONFIG_DEFAULT, "Database config used for custom weapon popularity statistics.");
    sm_weapons_validate_debug = CreateConVar("sm_weapons_validate_debug", "0", "Log m_bValidatedAttachedEntity state after custom item creation and equip.", _, true, 0.0, true, 1.0);
    sm_weapons_validate_repair = CreateConVar("sm_weapons_validate_repair", "1", "Re-assert m_bValidatedAttachedEntity if TF2 clears it after attachment.", _, true, 0.0, true, 1.0);
    sm_weapons_hide_reskin_only = CreateConVar("sm_weapons_hide_reskin_only", "1", "Hide reskin-only weapons from sm_c descriptions.", _, true, 0.0, true, 1.0);
    sm_weapons_free = CreateConVar("sm_weapons_free", "0", "Treat all custom weapons as unlocked in sm_cw.", _, true, 0.0, true, 1.0);
    WeaponsWeb_OnPluginStart();
    sm_weapons_statistics.AddChangeHook(OnWeaponsStatisticsEnabledChanged);
    sm_weapons_statistics_database.AddChangeHook(OnWeaponsStatisticsDatabaseChanged);
    ConnectWeaponsStatisticsDatabase();
    g_hOnItemRuntimeStateReady = CreateGlobalForward("Weapons_OnItemRuntimeStateReady", ET_Ignore, Param_Cell, Param_Cell);
    RegAdminCmd("sm_weapons_export", ExportActiveWeapon, ADMFLAG_ROOT);
    RegAdminCmd("sm_weapons_loadout_status", WeaponsNative_CommandStatus, ADMFLAG_GENERIC);
    RegAdminCmd("sm_cw", DisplayItems, 0);
    RegAdminCmd("sm_cwc", DisplayItems, 0);
    RegAdminCmd("sm_cwx", DisplayItems, 0);
    RegAdminCmd("sm_items", DisplayItems, 0);
    RegAdminCmd("sm_weapons", DisplayItems, 0);
    RegAdminCmd("sm_weapon", DisplayItems, 0);
    RegAdminCmd("sm_custom", DisplayItems, 0);
    RegAdminCmd("sm_customweapons", DisplayItems, 0);
    RegAdminCmd("sm_weps", DisplayItems, 0);
    RegAdminCmd("sm_equip", DisplayItems, 0);
    RegAdminCmd("sm_c", DisplayItemDescriptions, 0);
    RegAdminCmd("sm_guns", DisplayItemDescriptions, 0);
    RegAdminCmd("sm_cp", DisplayItemDescriptions, 0);
    RegAdminCmd("sm_c2", DisplayItemDescriptions, 0);
    AddCommandListener(DisplayItemsCompat, "sm_cus");
    mp_stalemate_meleeonly = FindConVar("mp_stalemate_meleeonly");
    char cookieName[64], cookieDesc[128];
    for (int playerClass = 0; playerClass < NUM_PLAYER_CLASSES; playerClass++)
    {
        for (int slot = 0; slot < NUM_ITEMS; slot++)
        {
            FormatEx(cookieName, sizeof(cookieName), "cwx_loadout_%d_%d", playerClass, slot);
            FormatEx(cookieDesc, sizeof(cookieDesc), "Weapons loadout entry for class %d in slot %d", playerClass, slot);
            g_ItemPersistCookies[playerClass][slot] = new Cookie(cookieName, cookieDesc, CookieAccess_Private);
        }
    }
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientConnected(client))
        {
            continue;
        }
        OnClientConnected(client);
        if (IsClientInGame(client))
        {
            WeaponsCommands_QueryHtmlMotdPreference(client);
        }
        if (IsClientAuthorized(client))
        {
            FetchLoadoutItems(client);
        }
    }
    WeaponsModels_OnPluginStart();
    LoadWeaponsConfig();
    WeaponsCommands_OnPluginStart();
    WeaponsEquipCommands_OnPluginStart();
}

public void OnPluginEnd()
{
    WeaponsLoadout_Unbind();
    WeaponsView_Reset();
    TF2SentryNewTarget_SetEnabled(false);
    CustomHats_OnPluginEnd();
    WeaponsInventoryDiagnostics_Shutdown();
    WeaponsGameplay_OnPluginEnd();
    WeaponsModels_OnPluginEnd();
    WeaponsSound_OnPluginEnd();
    WeaponsWeb_OnPluginEnd();
    WeaponsStats_StopConnection();
    delete g_hOnItemRuntimeStateReady;
    WeaponsConfig_Close();
    WeaponsCustomAttributes_OnPluginEnd();
    delete g_WeaponsItemMetadataOffsets;
}

public void OnConfigsExecuted()
{
    WeaponsView_PublishLimits();
    WeaponsSentry_Apply();
    WeaponsMovement_OnConfigsExecuted();
    CustomHats_OnConfigsExecuted();
}

void Weapons_NotifyItemRuntimeStateReady(int client, int entity)
{
    int profile = KogasaPerfBegin();
    Weapons_NotifyItemRuntimeStateReadyImpl(client, entity);
    WeaponsPerf_EndClient(profile, "ItemReady/total", client);
}

void Weapons_NotifyItemRuntimeStateReadyImpl(int client, int entity)
{
    if (!Weapons_IsValidClient(client) || entity <= MaxClients || !IsValidEntity(entity))
    {
        return;
    }
    WeaponsView_ReconcileWeapon(client, entity);
    int serial = GetClientSerial(client);
    int ref = EntIndexToEntRef(entity);
    int profile = KogasaPerfBegin();
    Weapons_ApplyEngineOverrides(entity);
    WeaponsPerf_EndClient(profile, "ItemReady/engine_overrides", client);
    if (!Weapons_LoadoutIdentityMatches(serial, client, ref, entity)) return;
    profile = KogasaPerfBegin();
    WeaponsMovement_OnItemRuntimeStateReady(client, entity);
    WeaponsPerf_EndClient(profile, "ItemReady/movement", client);
    if (!Weapons_LoadoutIdentityMatches(serial, client, ref, entity)) return;
    profile = KogasaPerfBegin();
    WeaponsModels_OnItemRuntimeStateReady(client, entity);
    WeaponsPerf_EndClient(profile, "ItemReady/models", client);
    if (!Weapons_LoadoutIdentityMatches(serial, client, ref, entity)) return;
    profile = KogasaPerfBegin();
    WeaponsSound_OnItemRuntimeStateReady(client, entity);
    WeaponsPerf_EndClient(profile, "ItemReady/sounds", client);
    if (!Weapons_LoadoutIdentityMatches(serial, client, ref, entity)) return;
    profile = KogasaPerfBegin();
    WeaponsGameplay_OnItemRuntimeStateReady(client, entity);
    WeaponsPerf_EndClient(profile, "ItemReady/gameplay", client);
    if (!Weapons_LoadoutIdentityMatches(serial, client, ref, entity)) return;
    WeaponsBuildings_OnItemRuntimeStateReady(client, entity);
    if (!Weapons_LoadoutIdentityMatches(serial, client, ref, entity)
        || g_hOnItemRuntimeStateReady == null || !GetForwardFunctionCount(g_hOnItemRuntimeStateReady)) return;
    profile = KogasaPerfBegin();
    Call_StartForward(g_hOnItemRuntimeStateReady);
    Call_PushCell(client);
    Call_PushCell(entity);
    Call_Finish();
    WeaponsPerf_EndClient(profile, "ItemReady/forward", client);
}

public void OnAllPluginsLoaded()
{
    WeaponsInventoryDiagnostics_BindCheckLag(LibraryExists("checklag"));
    WeaponsWhitelist_OnAllPluginsLoaded();
    BuildLoadoutSlotMenu();
    g_attrdef_AllowedInMedievalMode = TF2Econ_TranslateAttributeNameToDefinitionIndex("allowed in medieval mode");
    for (int client = 1; client <= MaxClients; client++)
    {
        if (IsClientInGame(client))
        {
            WeaponsBuildings_RequestReconcile(client);
        }
    }
}

public void OnLibraryAdded(const char[] name)
{
    if (StrEqual(name, "checklag")) WeaponsInventoryDiagnostics_BindCheckLag(true);
    CustomHats_OnLibraryAdded(name);
    if (StrEqual(name, "Amplifier"))
    {
        for (int client = 1; client <= MaxClients; client++)
        {
            if (IsClientInGame(client))
            {
                WeaponsBuildings_RequestReconcile(client);
            }
        }
    }
}

public void OnLibraryRemoved(const char[] name)
{
    if (StrEqual(name, "whitelist_policy"))
        LogMessage("Whitelist companion unloaded; retaining the last committed native policy.");
    if (StrEqual(name, "checklag")) WeaponsInventoryDiagnostics_BindCheckLag(false);
    CustomHats_OnLibraryRemoved(name);
}

public void OnMapStart()
{
    WeaponsEcon_OnMapStart();
    WhitelistPolicy_ResetTransactions();
    WeaponsBuildings_ResetAll();
    WeaponsMovement_OnMapStart();
    WeaponsCustomAttributes_OnMapStart();
    WeaponsModels_OnMapStart();
    CustomHats_OnMapStart();
    LoadWeaponsConfig();
    WeaponsNative_PublishAllSelections();
    PrecacheMenuResources();
    WeaponsGameplay_OnMapStart();
}

public void OnMapEnd()
{
    WeaponsVisual_ResetMap();
    WeaponsBuildings_ResetAll();
    RemoveAllHats();
    CustomHats_ResetParticles();
    for (int client = 1; client <= MaxClients; client++)
    {
        Weapons_ResetLoadoutRequests(client);
        WeaponsPaint_ClearSelection(client);
    }
    WeaponsMovement_OnMapEnd();
    WeaponsSound_Clear();
    WeaponsGameplay_OnMapEnd();
    WeaponsCustomAttributes_OnMapEnd();
}

public void OnClientPutInServer(int client)
{
    if (AreClientCookiesCached(client)) WeaponsView_OnCookiesCached(client);
    WeaponsBuildings_ResetClient(client);
    WeaponsMovement_OnClientPutInServer(client);
    WeaponsSound_ResetClient(client, true);
    WeaponsModels_OnClientPutInServer(client);
    WeaponsGameplay_OnClientPutInServer(client);
    CustomHats_OnClientPutInServer(client);
    WeaponsHatVisibility_OnClientPutInServer(client);
}

public void OnClientPostAdminCheck(int client)
{
    WeaponsCommands_QueryHtmlMotdPreference(client);
}

public void OnClientDisconnect(int client)
{
    WeaponsVisual_ResetClient(client);
    g_IgnoredBotSwitch[client] = 0;
    WeaponsBuildings_ResetClient(client);
    WeaponsCommands_ResetClient(client);
    Weapons_ResetLoadoutRequests(client);
    WeaponsView_OnDisconnect(client);
    CustomHats_OnClientDisconnect(client);
    WeaponsHatVisibility_OnClientDisconnect(client);
    WeaponsPaint_OnClientDisconnect(client);
    WeaponsMovement_OnClientDisconnect(client);
    WeaponsWhitelist_OnClientDisconnect(client);
    WeaponsSound_ResetClient(client, true);
    WeaponsModels_OnClientDisconnect(client);
    WeaponsGameplay_OnClientDisconnect(client);
}

public Action OnClientSayCommand(int client, const char[] command, const char[] sArgs)
{
    return WeaponsPaint_OnClientSayCommand(client, sArgs);
}

// Preserve the original post-hook ordering. Attachment and tool reconciliation
// still run through their own deferred, client-scoped queues after spawn.
public void Weapons_OnInventoryApplied(Event event, const char[] name, bool dontBroadcast)
{
    int userid = event.GetInt("userid");
    int client = GetClientOfUserId(userid);
    if (!Client_IsInGame(client)) return;
    int profile = KogasaPerfBegin();
    WeaponsGameplay_WatchClass(client);
    CustomHats_OnInventoryApplied(client);
    WeaponsGameplay_OnResupply(client, userid);
    WeaponsView_ReconcileInventory(client);
    WeaponsStats_OnLoadoutApplication(client, userid);
    WeaponsBuildings_RequestReconcile(client, true);
    WeaponsModels_OnInventoryAppliedPost(client);
    WeaponsPerf_EndClient(profile, "Inventory/post_application", client);
}

void Weapons_OnWeaponSwitchPost(int client, int weapon)
{
    // SDKHooks still calls post after a rejected redundant switch.
    int ignored = g_IgnoredBotSwitch[client];
    g_IgnoredBotSwitch[client] = 0;
    if (ignored && weapon > MaxClients && EntRefToEntIndex(ignored) == weapon) return;
    Harvester_SyncCritBoost(client);
    Plasma_OnWeaponSwitchPost(client);
    WeaponsMovement_OnWeaponSwitchPost(client, weapon);
    WeaponsSound_OnWeaponSwitchPost(client, weapon);
    WeaponsModels_OnWeaponSwitchPost(client, weapon);
}

public void OnEntityCreated(int entity, const char[] className)
{
    int profile = KogasaPerfBegin();
    WeaponsCustomAttributes_OnEntityCreated(entity);
    WeaponsSound_OnEntityCreated(entity, className);
    WeaponsModels_OnEntityCreated(entity, className);
    WeaponsGameplay_OnEntityCreated(entity, className);
    WeaponsHatVisibility_OnEntityCreated(entity, className);
    KogasaPerfEnd(profile, "EntityHooks/create", className);
}

public void TF2_OnConditionRemoved(int client, TFCond condition)
{
    CustomHats_OnConditionChanged(client, condition);
    WeaponsModels_OnConditionRemoved(client, condition);
    WeaponsGameplay_OnConditionRemoved(client, condition);
}
