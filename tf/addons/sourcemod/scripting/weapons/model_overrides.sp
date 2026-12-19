/**
 * Weapon model overrides.
 * 
 * Provides three attributes "viewmodel override", "worldmodel override",
 * and "clientmodel override".  Attribute values are full paths to models (include "models/"
 * prefix).
 * 
 * - "viewmodel override" is used exclusively for the owning player's view.
 * - "worldmodel override" is used for other players' views, dropped weapons, and attached
 * sappers.
 * - "clientmodel override" can be used in place of both if they share the same model, and will
 * take priority.
 */
#define EF_NODRAW (1 << 5)
#define EF_BONEMERGE (1 << 0)

#define MODEL_NONE_ACTIVE    0
#define MODEL_VIEW_ACTIVE    (1 << 0)
#define MODEL_ARM_ACTIVE     (1 << 1)
#define MODEL_WORLD_ACTIVE   (1 << 2)
#define MODEL_OFFHAND_ACTIVE (1 << 3)

#define TF_ITEM_DEFINDEX_GUNSLINGER 142
#define WEAPONS_MODEL_VALIDATION_DELAY 0.25

#define ATTR_EXTRA_WEARABLE_MODEL_OVERRIDE "extra wearable model override"
#define ATTR_PROJECTILE_MODEL_OVERRIDE "projectile model override"
#define ATTR_NAME_KILLSTREAK_IDLEEFFECT "killstreak idleeffect"
#define ATTR_CLASS_KILLSTREAK_IDLEEFFECT "killstreak_idleeffect"

bool g_bIgnoreWeaponSwitch[MAXPLAYERS + 1];
bool g_bClientModelUpdateQueued[MAXPLAYERS + 1];
ConVar sm_weapons_model_edict_reserve;
bool g_bLoggedEdictReserve;

int g_iLastViewmodelRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_iLastArmModelRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_iLastWorldModelRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_iLastHiddenWorldWeaponRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_iAppliedWeaponRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
int g_iOverrideFlipWeaponRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };
bool g_bOverrideOriginalFlip[MAXPLAYERS + 1];

void RestoreOverrideViewmodelFlip(int client) {
    int weapon = EntRefToEntIndex(g_iOverrideFlipWeaponRef[client]);
    if (weapon > MaxClients && IsValidEntity(weapon) && HasEntProp(weapon, Prop_Send, "m_bFlipViewModel"))
        SetEntProp(weapon, Prop_Send, "m_bFlipViewModel", g_bOverrideOriginalFlip[client]);
    g_iOverrideFlipWeaponRef[client] = INVALID_ENT_REFERENCE;
}

void ApplyOverrideViewmodelFlip(int client, int weapon) {
    char classname[64];GetEntityClassname(weapon, classname, sizeof(classname));
    if (!StrEqual(classname, "tf_weapon_compound_bow") || !HasEntProp(weapon, Prop_Send, "m_bFlipViewModel")) return;
    char handedness[8];GetClientInfo(client, "cl_flipviewmodels", handedness, sizeof(handedness));
    // Left-handed Huntsman already has an unmirrored parent; retain that path.
    if (StringToInt(handedness) != 0) return;
    // Huntsman's item definition mirrors its native viewmodel. Our attached
    // tf_wearable_vm uses ordinary winding, so mirroring the parent bones
    // reverses its faces. Override only the weapon's authored handedness bit;
    // do not change the player's cl_flipviewmodels preference.
    g_iOverrideFlipWeaponRef[client] = EntIndexToEntRef(weapon);
    g_bOverrideOriginalFlip[client] = GetEntProp(weapon, Prop_Send, "m_bFlipViewModel") != 0;
    SetEntProp(weapon, Prop_Send, "m_bFlipViewModel", false);
}

int g_iLastOffHandViewmodelRef[MAXPLAYERS + 1] = { INVALID_ENT_REFERENCE, ... };

enum ModelAvailability {
	ModelAvailability_Unknown,
	ModelAvailability_Found,
	ModelAvailability_NotFound
};

StringMap g_ModelAvailabilityCache;

void WeaponsModels_OnPluginStart() {
	sm_weapons_model_edict_reserve = CreateConVar("sm_weapons_model_edict_reserve", "128",
		"Minimum free edicts kept before spawning cosmetic override wearables. Set to 0 to disable.",
		_, true, 0.0);
	HookEvent("player_death", WeaponsModels_OnPlayerDeath);
	HookEvent("player_sapped_object", WeaponsModels_OnObjectSappedPost);

	ResetModelAvailabilityCache();
	for (int i = 1; i <= MaxClients; i++) {
		if (IsClientInGame(i)) {
			WeaponsModels_OnClientPutInServer(i);
		}
	}
}

void WeaponsModels_OnMapStart() {
	ResetModelAvailabilityCache();
	g_bLoggedEdictReserve = false;
}

void WeaponsModels_PrecacheItemAssets(KeyValues attributes) {
	if (attributes == null) {
		return;
	}

	static const char modelAttributes[][] = {
		"clientmodel override",
		"viewmodel override",
		"worldmodel override",
		"arm model override",
		ATTR_PROJECTILE_MODEL_OVERRIDE,
		ATTR_EXTRA_WEARABLE_MODEL_OVERRIDE
	};

	for (int i; i < sizeof(modelAttributes); i++) {
		char model[PLATFORM_MAX_PATH];
		attributes.GetString(modelAttributes[i], model, sizeof(model));
		if (model[0] && FileExistsAndLog(model, true)) {
			PrecacheModelAndLog(model);
		}
	}
}

void WeaponsModels_OnPluginEnd() {
	for (int i = 1; i <= MaxClients; i++) {
		if (IsClientInGame(i)) {
			DetachVMs(i);
		}
	}
}

void WeaponsModels_OnClientPutInServer(int client) {
	ResetClientModelRefs(client);
	SDKHook(client, SDKHook_Spawn, WeaponsModels_OnPlayerSpawnPre);
	SDKHook(client, SDKHook_SpawnPost, WeaponsModels_OnPlayerSpawnPost);
}

void WeaponsModels_OnClientDisconnect(int client) {
	DetachVMs(client);
	ResetClientModelRefs(client);
}

void WeaponsModels_OnEntityCreated(int entity, const char[] className) {
	if (StrEqual(className, "tf_dropped_weapon")) {
		SDKHook(entity, SDKHook_SpawnPost, WeaponsModels_OnDroppedWeaponSpawnPost);
	} else if (StrEqual(className, "tf_projectile_arrow")) {
		SDKHook(entity, SDKHook_SpawnPost, WeaponsModels_OnProjectileSpawnPost);
	}
}

void WeaponsModels_OnProjectileSpawnPost(int projectile) {
	RequestFrame(WeaponsModels_ApplyProjectileModelFrame, EntIndexToEntRef(projectile));
}

void WeaponsModels_ApplyProjectileModelFrame(any projectileRef) {
	int projectile = EntRefToEntIndex(projectileRef);
	if (projectile == INVALID_ENT_REFERENCE || !IsValidEntity(projectile)
			|| !HasEntProp(projectile, Prop_Send, "m_hLauncher")) {
		return;
	}

	int launcher = GetEntPropEnt(projectile, Prop_Send, "m_hLauncher");
	if (launcher <= MaxClients || !IsValidEntity(launcher)
			|| !WeaponsUtil_IsEntityWeapon(launcher)) {
		return;
	}

	char model[PLATFORM_MAX_PATH];
	if (!TF2CustAttr_GetString(launcher, ATTR_PROJECTILE_MODEL_OVERRIDE,
			model, sizeof(model)) || !FileExistsAndLog(model, true)) {
		return;
	}

	PrecacheModelAndLog(model);
	SetEntityModel(projectile, model);
}

/**
 * Hotfix to ensure any attached Sniper Rifle is rendered when coming out of being in scope.
 */
void WeaponsModels_OnConditionRemoved(int client, TFCond cond) {
	int weaponvm = EntRefToEntIndex(g_iLastViewmodelRef[client]);
	if (cond == TFCond_Slowed && TF2_GetPlayerClass(client) == TFClass_Sniper
			&& weaponvm != INVALID_ENT_REFERENCE && IsValidEntity(weaponvm)) {
		UpdateClientWeaponModel(client);
	}
}

/**
 * Sets the world model of a dropped weapon.
 */
void WeaponsModels_OnDroppedWeaponSpawnPost(int weapon) {
	char wm[PLATFORM_MAX_PATH];
	if (TF2CustAttr_GetString(weapon, "clientmodel override", wm, sizeof(wm))
			|| TF2CustAttr_GetString(weapon, "worldmodel override", wm, sizeof(wm))) {
		if (FileExists(wm, true)) {
			SetEntityModel(weapon, wm);
			SetWeaponWorldModel(weapon, wm);
			Weapons_MarkValidatedAttachedEntity(weapon, GetEntityOwner(weapon), "dropped_weapon");
		}
	}
}

/**
 * Called when the player's loadout is applied.  Note that other plugins may not have finished
 * applying weapons by this time; however, they should implicitly invoke WeaponSwitchPost
 * (because of GiveNamedItem, etc.) so viewmodels should be correct.
 */
void WeaponsModels_OnInventoryAppliedPost(int client) {
	if (!Weapons_IsValidClient(client)) {
		return;
	}
	QueueClientModelUpdate(client);
	ScheduleClientModelValidation(client);
	
	/**
	 * start processing weapon switches, since other plugins may be equipping new weapons in
	 * post_inventory_application -- and that's still within the player's spawn function call
	 */
	g_bIgnoreWeaponSwitch[client] = false;
}

void Frame_UpdateClientWeaponModel(any userid) {
	int client = GetClientOfUserId(userid);
	if (client > 0 && client <= MaxClients) {
		g_bClientModelUpdateQueued[client] = false;
	}
	if (Weapons_IsValidClient(client)
			&& ClientWeaponModelNeedsRefresh(client)) {
		UpdateClientWeaponModel(client);
	}
}

void QueueClientModelUpdate(int client) {
	if (!Weapons_IsValidClient(client) || g_bClientModelUpdateQueued[client]) {
		return;
	}

	g_bClientModelUpdateQueued[client] = true;
	RequestFrame(Frame_UpdateClientWeaponModel, GetClientUserId(client));
}

void WeaponsModels_ApplyWeaponPaint(int client, int weapon) {
	if (!Weapons_IsValidClient(client) || weapon <= MaxClients || !IsValidEntity(weapon)
			|| g_iAppliedWeaponRef[client] != EntIndexToEntRef(weapon)) return;
	if (WeaponsModels_PaintNeedsRefresh(client, weapon)) QueueClientModelUpdate(client);
}

bool WeaponsModels_PaintNeedsRefresh(int client, int weapon) {
	// The offhand model belongs to Demoman's shield, not this weapon. Like the
	// arms, it must neither inherit the melee paint nor invalidate its renderers.
	int wearables[2];
	wearables[0] = EntRefToEntIndex(g_iLastViewmodelRef[client]);
	wearables[1] = EntRefToEntIndex(g_iLastWorldModelRef[client]);
	for (int i; i < sizeof(wearables); i++) {
		if (wearables[i] > MaxClients && IsValidEntity(wearables[i])
				&& !WeaponsPaint_WearableMatches(weapon, wearables[i])) return true;
	}
	return false;
}

/**
 * Defers an equip / switch refresh by one frame and binds it to the exact weapon
 * that caused the callback.  This prevents callbacks from other loadout weapons
 * rebuilding models for whichever weapon happens to be active later.
 */
void QueueWeaponBoundModelUpdate(int client, int weapon) {
	if (!Weapons_IsValidClient(client) || !IsValidEntity(weapon)) {
		return;
	}

	DataPack pack = new DataPack();
	pack.WriteCell(GetClientUserId(client));
	pack.WriteCell(EntIndexToEntRef(weapon));
	RequestFrame(Frame_UpdateClientWeaponModelForWeapon, pack);
}

void Frame_UpdateClientWeaponModelForWeapon(any data) {
	DataPack pack = view_as<DataPack>(data);
	pack.Reset();
	int userid = pack.ReadCell();
	int weaponRef = pack.ReadCell();
	delete pack;

	int client = GetClientOfUserId(userid);
	int weapon = EntRefToEntIndex(weaponRef);
	if (!Weapons_IsValidClient(client) || !IsValidEntity(weapon)
			|| weapon != TF2_GetClientActiveWeapon(client)
			|| !ClientWeaponModelNeedsRefresh(client)) {
		return;
	}

	UpdateClientWeaponModel(client, weapon);
}

void ScheduleClientModelValidation(int client) {
	if (Weapons_IsValidClient(client)) {
		CreateTimer(WEAPONS_MODEL_VALIDATION_DELAY, Timer_ValidateClientWeaponModel,
			GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
	}
}

void ScheduleWeaponBoundModelValidation(int client, int weapon) {
	if (!Weapons_IsValidClient(client) || weapon <= MaxClients || !IsValidEntity(weapon)) {
		return;
	}

	DataPack pack;
	CreateDataTimer(WEAPONS_MODEL_VALIDATION_DELAY,
		Timer_ValidateClientWeaponModelForWeapon, pack, TIMER_FLAG_NO_MAPCHANGE);
	pack.WriteCell(GetClientUserId(client));
	pack.WriteCell(EntIndexToEntRef(weapon));
}

Action Timer_ValidateClientWeaponModel(Handle timer, any userid) {
	int client = GetClientOfUserId(userid);
	if (Weapons_IsValidClient(client) && ClientWeaponModelNeedsRefresh(client)) {
		UpdateClientWeaponModel(client);
	}
	return Plugin_Stop;
}

Action Timer_ValidateClientWeaponModelForWeapon(Handle timer, any data) {
	DataPack pack = view_as<DataPack>(data);
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	int weapon = EntRefToEntIndex(pack.ReadCell());
	if (Weapons_IsValidClient(client) && weapon > MaxClients && IsValidEntity(weapon)
			&& weapon == TF2_GetClientActiveWeapon(client)
			&& ClientWeaponModelNeedsRefresh(client)) {
		UpdateClientWeaponModel(client, weapon);
	}
	return Plugin_Stop;
}

Action WeaponsModels_OnPlayerSpawnPre(int client) {
	g_bIgnoreWeaponSwitch[client] = true;
	return Plugin_Continue;
}

void WeaponsModels_OnPlayerSpawnPost(int client) {
	g_bForceReequipItems[client] = false;
	g_bIgnoreWeaponSwitch[client] = false;
}

void WeaponsModels_OnItemRuntimeStateReady(int client, int entity) {
	if (!Weapons_IsValidClient(client) || !IsValidEntity(entity)) {
		return;
	}
	if (WeaponsUtil_IsEntityWearable(entity)) {
		char model[PLATFORM_MAX_PATH];
		if (GetEntityClientModelOverride(entity, model, sizeof(model))) {
			ApplyWearableModelOverride(entity, model);
			QueueClientModelUpdate(client);
		}
		return;
	}
	if (TF2_GetClientActiveWeapon(client) != entity) {
		return;
	}

	QueueWeaponBoundModelUpdate(client, entity);
}

void WeaponsModels_OnWeaponSwitchPost(int client, int weapon) {
	if (!g_bIgnoreWeaponSwitch[client]) {
		QueueWeaponBoundModelUpdate(client, weapon);
		ScheduleWeaponBoundModelValidation(client, weapon);
	}
}

static void CopyKillstreakSheen(int weapon, int wearable) {
	if (!IsValidEntity(weapon) || !IsValidEntity(wearable)) {
		return;
	}

	int sheen = WeaponsAttrib_HookValueInt(0, ATTR_CLASS_KILLSTREAK_IDLEEFFECT, weapon);
	if (sheen <= 0) {
		return;
	}

	char value[16];
	IntToString(sheen, value, sizeof(value));

	WeaponsAttrib_SetFromStringValue(
		wearable,
		ATTR_NAME_KILLSTREAK_IDLEEFFECT,
		value
	);
}

static void EquipWeaponModelWearable(int client, int wearable, int weapon) {
	WeaponsUtil_EquipPlayerWearable(client, wearable);

	if (IsValidEntity(weapon)
			&& HasEntProp(wearable, Prop_Send, "m_hWeaponAssociatedWith")) {
		SetEntPropEnt(wearable, Prop_Send, "m_hWeaponAssociatedWith", weapon);
	}
}

static void AssociateWorldModelWearable(int weapon, int wearable) {
	if (!IsValidEntity(weapon) || !IsValidEntity(wearable)
			|| !HasEntProp(weapon, Prop_Send, "m_hExtraWearable")) {
		return;
	}

	int existingWearable = GetEntPropEnt(weapon, Prop_Send, "m_hExtraWearable");
	if (existingWearable > MaxClients && IsValidEntity(existingWearable)) {
		return;
	}

	SetEntPropEnt(weapon, Prop_Send, "m_hExtraWearable", wearable);
}

static void ClearWorldModelWearableAssociation(int client) {
	int weapon = EntRefToEntIndex(g_iAppliedWeaponRef[client]);
	int wearable = EntRefToEntIndex(g_iLastWorldModelRef[client]);
	if (!IsValidEntity(weapon) || !IsValidEntity(wearable)
			|| !HasEntProp(weapon, Prop_Send, "m_hExtraWearable")) {
		return;
	}

	if (GetEntPropEnt(weapon, Prop_Send, "m_hExtraWearable") == wearable) {
		SetEntPropEnt(weapon, Prop_Send, "m_hExtraWearable", -1);
	}
}

/**
 * Called on weapon switch.  Detaches any old viewmodel overrides and attaches replacements.
 */
void UpdateClientWeaponModel(int client, int expectedWeapon = INVALID_ENT_REFERENCE) {
	if (!Weapons_IsValidClient(client)) {
		ResetClientModelRefs(client);
		return;
	}

	UpdateClientWearableModels(client);
	
	int weapon = TF2_GetClientActiveWeapon(client);
	if (!IsValidEntity(weapon)
			|| (expectedWeapon != INVALID_ENT_REFERENCE && weapon != expectedWeapon)) {
		return;
	}
	
	DetachVMs(client);
	// Record identity as well as model refs; otherwise valid wearables from a
	// previous weapon can make validation incorrectly report success.
	g_iAppliedWeaponRef[client] = EntIndexToEntRef(weapon);
	
	int bitsActiveModels = MODEL_NONE_ACTIVE;
	
	char cm[PLATFORM_MAX_PATH];
	TF2CustAttr_GetString(weapon, "clientmodel override", cm, sizeof(cm));
	
	char vm[PLATFORM_MAX_PATH];
	if (TF2CustAttr_GetString(weapon, "viewmodel override", vm, sizeof(vm), cm)
			&& FileExistsAndLog(vm, true)) {
		// override viewmodel by attaching arm and weapon viewmodels
		PrecacheModelAndLog(vm);
		
		int weaponvm = TF2_SpawnWearableViewmodel();
		if (IsValidEntity(weaponvm)) {
			SetEntityModel(weaponvm, vm);
			CopyKillstreakSheen(weapon, weaponvm);
			WeaponsPaint_CopyToWearable(weapon, weaponvm);
			EquipWeaponModelWearable(client, weaponvm, weapon);
			Weapons_MarkValidatedAttachedEntity(weaponvm, client, "viewmodel_wearable_vm", true, weapon);
			
			g_iLastViewmodelRef[client] = EntIndexToEntRef(weaponvm);
			ApplyOverrideViewmodelFlip(client, weapon);
			bitsActiveModels |= MODEL_VIEW_ACTIVE;
		}
	}
	
	char wm[PLATFORM_MAX_PATH];
	if (TF2CustAttr_GetString(weapon, "worldmodel override", wm, sizeof(wm), cm)
			&& FileExistsAndLog(wm, true)) {
		// this allows other players to see the given weapon with the correct model
		SetWeaponWorldModel(weapon, wm);
		Weapons_MarkValidatedAttachedEntity(weapon, client, "active_weapon_worldmodel", false, weapon);
		
		// the following shows the weapon in third-person, as m_nModelIndexOverrides is messy
		int weaponwm = CanCreateOverrideWearable() ? TF2_SpawnWearable() : -1;
		if (IsValidEntity(weaponwm)) {
			SetEntityModel(weaponwm, wm);
			CopyKillstreakSheen(weapon, weaponwm);
			WeaponsPaint_CopyToWearable(weapon, weaponwm);
			
			EquipWeaponModelWearable(client, weaponwm, weapon);
			Weapons_MarkValidatedAttachedEntity(weaponwm, client, "worldmodel_wearable", true, weapon);
			g_iLastWorldModelRef[client] = EntIndexToEntRef(weaponwm);
			AssociateWorldModelWearable(weapon, weaponwm);
			
			SetEntityRenderMode(weapon, RENDER_TRANSCOLOR);
			SetEntityRenderColor(weapon, 0, 0, 0, 0);
			g_iLastHiddenWorldWeaponRef[client] = EntIndexToEntRef(weapon);
			
			bitsActiveModels |= MODEL_WORLD_ACTIVE;
		}
	}
	
	if (bitsActiveModels & (MODEL_VIEW_ACTIVE | MODEL_WORLD_ACTIVE)) {
		// custom view- / world- model positioning options
		KeyValues attrKv = TF2CustAttr_GetAttributeKeyValues(weapon);
		if (attrKv) {
			if (bitsActiveModels & MODEL_VIEW_ACTIVE
					&& attrKv.JumpToKey("viewmodel override offset")) {
				int weaponvm = EntRefToEntIndex(g_iLastViewmodelRef[client]);
					if (weaponvm == INVALID_ENT_REFERENCE || !IsValidEntity(weaponvm)) {
						attrKv.GoBack();
						delete attrKv;
						return;
					}
				
				int weapomvm_effects = GetEntProp(weaponvm, Prop_Send, "m_fEffects");
				weapomvm_effects &= ~EF_BONEMERGE;
				SetEntProp(weaponvm, Prop_Send, "m_fEffects", weapomvm_effects);
				
				SetVariantString("!activator");
				AcceptEntityInput(weaponvm, "SetParent", weapon);
				
				SetVariantString("weapon_bone");
				AcceptEntityInput(weaponvm, "SetParentAttachment");
				
				float posOffset[3];
				attrKv.GetVector("pos", posOffset);
				SetEntPropVector(weaponvm, Prop_Send, "m_vecOrigin", posOffset);
				
				float angOffset[3];
				attrKv.GetVector("ang", angOffset);
				SetEntPropVector(weaponvm, Prop_Send, "m_angRotation", angOffset);
				
				float modelScale = attrKv.GetFloat("scale", 1.0);
				SetEntPropFloat(weaponvm, Prop_Send, "m_flModelScale", modelScale);
				
				attrKv.GoBack();
			}
			if (bitsActiveModels & MODEL_WORLD_ACTIVE
					&& attrKv.JumpToKey("worldmodel override offset")) {
				int weaponwm = EntRefToEntIndex(g_iLastWorldModelRef[client]);
					if (weaponwm == INVALID_ENT_REFERENCE || !IsValidEntity(weaponwm)) {
						attrKv.GoBack();
						delete attrKv;
						return;
					}
				
				int weaponwm_effects = GetEntProp(weaponwm, Prop_Send, "m_fEffects");
				weaponwm_effects &= ~EF_BONEMERGE;
				SetEntProp(weaponwm, Prop_Send, "m_fEffects", weaponwm_effects);
				
				SetVariantString("!activator");
				AcceptEntityInput(weaponwm, "SetParent", weapon);
				
				SetVariantString("weapon_bone");
				AcceptEntityInput(weaponwm, "SetParentAttachment");
				
				float posOffset[3];
				attrKv.GetVector("pos", posOffset);
				SetEntPropVector(weaponwm, Prop_Send, "m_vecOrigin", posOffset);
				
				float angOffset[3];
				attrKv.GetVector("ang", angOffset);
				SetEntPropVector(weaponwm, Prop_Send, "m_angRotation", angOffset);
				
				float modelScale = attrKv.GetFloat("scale", 1.0);
				SetEntPropFloat(weaponwm, Prop_Send, "m_flModelScale", modelScale);
				
				attrKv.GoBack();
			}
			delete attrKv;
		}
	}
	
	if (TF2_GetPlayerClass(client) == TFClass_DemoMan) {
		// display shield if player has their melee weapon out on demoman
		int shield = WeaponsUtil_GetPlayerLoadoutEntity(client, 1);
		char ohvm[PLATFORM_MAX_PATH];
		if (IsValidEntity(shield) && WeaponsUtil_IsEntityWearable(shield)
				&& TF2CustAttr_GetString(shield, "clientmodel override", ohvm, sizeof(ohvm))
				&& FileExistsAndLog(ohvm, true)) {
			PrecacheModelAndLog(ohvm);
			SetEntityModel(shield, ohvm);
			Weapons_MarkValidatedAttachedEntity(shield, client, "demoman_shield", false, weapon);
			
			if (WeaponsUtil_IsEntityWeapon(weapon)
					&& WeaponsUtil_GetWeaponSlot(weapon) == TFWeaponSlot_Melee) {
				int offhandwearable = TF2_SpawnWearableViewmodel();
				if (IsValidEntity(offhandwearable)) {
					SetEntityModel(offhandwearable, ohvm);
					
					EquipWeaponModelWearable(client, offhandwearable, weapon);
					Weapons_MarkValidatedAttachedEntity(offhandwearable, client, "demoman_offhand_vm", true, weapon);
					g_iLastOffHandViewmodelRef[client] = EntIndexToEntRef(offhandwearable);
					
					bitsActiveModels |= MODEL_OFFHAND_ACTIVE;
				}
			}
		}
	}
	
	char armvmPath[PLATFORM_MAX_PATH];
	if (!TF2CustAttr_GetString(weapon, "arm model override", armvmPath, sizeof(armvmPath))
			&& bitsActiveModels & (MODEL_VIEW_ACTIVE | MODEL_OFFHAND_ACTIVE | MODEL_WORLD_ACTIVE) == 0) {
		// we need to attach arm viewmodels if we render a new weapon viewmodel
		// or if we have something attached to our offhand
		// ... or if we have a new worldmodel as of the 2021-06-22 update
		// ... or if we are using a custom arm model
		return;
	}
	
	if ((armvmPath[0] || GetArmViewModel(client, armvmPath, sizeof(armvmPath)))
			&& FileExistsAndLog(armvmPath, true)) {
		// armvmPath might not be precached on the server
		// mainly an issue with the gunslinger variation of the arm model for stock
		PrecacheModelAndLog(armvmPath);
		
		int armvm = TF2_SpawnWearableViewmodel();
		if (!IsValidEntity(armvm)) {
			return;
		}
		
		SetEntityModel(armvm, armvmPath);
		EquipWeaponModelWearable(client, armvm, weapon);
		Weapons_MarkValidatedAttachedEntity(armvm, client, "arm_viewmodel", true, weapon);
		
		g_iLastArmModelRef[client] = EntIndexToEntRef(armvm);
		
		int clientView = GetEntPropEnt(client, Prop_Send, "m_hViewModel");
		if (IsValidEntity(clientView)) {
			SetEntProp(clientView, Prop_Send, "m_fEffects", EF_NODRAW);
		}
		
		bitsActiveModels |= MODEL_ARM_ACTIVE;
		
		if (bitsActiveModels & MODEL_VIEW_ACTIVE == 0) {
			// we didn't create a custom weapon viewmodel, so we need to render the original one
			// for that weapon
			int itemdef = GetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex");
			
			if (!TF2Econ_GetItemDefinitionString(itemdef, "model_player", vm, sizeof(vm))) {
				return;
			}
			
			PrecacheModelAndLog(vm);
			
			int weaponvm = TF2_SpawnWearableViewmodel();
			if (IsValidEntity(weaponvm)) {
				SetEntityModel(weaponvm, vm);
				CopyKillstreakSheen(weapon, weaponvm);
				WeaponsPaint_CopyToWearable(weapon, weaponvm);
				EquipWeaponModelWearable(client, weaponvm, weapon);
				Weapons_MarkValidatedAttachedEntity(weaponvm, client, "fallback_weapon_viewmodel", true, weapon);
				
				g_iLastViewmodelRef[client] = EntIndexToEntRef(weaponvm);
				
				ApplyOverrideViewmodelFlip(client, weapon);
			bitsActiveModels |= MODEL_VIEW_ACTIVE;
			}
		}
	}
}

void UpdateClientWearableModels(int client) {
	bool noExtraSources = false;
	int count = WeaponsUtil_GetPlayerWearableCount(client);
	for (int i = 0; i < count; i++) {
		int wearable = WeaponsUtil_GetPlayerWearable(client, i);
		if (!IsValidEntity(wearable)) {
			continue;
		}

		char model[PLATFORM_MAX_PATH];
		if (GetEntityClientModelOverride(wearable, model, sizeof(model))) {
			ApplyWearableModelOverride(wearable, model);
			noExtraSources = false;
		} else if (!noExtraSources && GetExtraWearableModelOverride(client, wearable, model, sizeof(model), noExtraSources)) {
			ApplyWearableModelOverride(wearable, model);
		}
	}
}

bool GetEntityClientModelOverride(int entity, char[] model, int maxlen) {
	return TF2CustAttr_GetString(entity, "clientmodel override", model, maxlen)
			|| TF2CustAttr_GetString(entity, "worldmodel override", model, maxlen);
}

bool GetExtraWearableModelOverride(int client, int wearable, char[] model, int maxlen, bool &noExtraSources) {
	int wearableDefIndex = GetEntityItemDefinitionIndex(wearable);
	if (wearableDefIndex <= 0) {
		return false;
	}

	bool hasSource = false;
	int activeWeapon = TF2_GetClientActiveWeapon(client);
	if (TryGetExtraWearableModelOverrideFromEntity(activeWeapon, wearableDefIndex, model, maxlen, hasSource)) {
		return true;
	}

	for (int slot = 0; slot < 7; slot++) {
		int loadoutEntity = WeaponsUtil_GetPlayerLoadoutEntity(client, slot);
		if (TryGetExtraWearableModelOverrideFromEntity(loadoutEntity, wearableDefIndex, model, maxlen, hasSource)) {
			return true;
		}
	}

	for (int slot = 0; slot <= 5; slot++) {
		int weapon = GetPlayerWeaponSlot(client, slot);
		if (TryGetExtraWearableModelOverrideFromEntity(weapon, wearableDefIndex, model, maxlen, hasSource)) {
			return true;
		}
	}

	// A non-matching source may still apply to a later wearable in this pass.
	noExtraSources = !hasSource;
	return false;
}

bool TryGetExtraWearableModelOverrideFromEntity(int entity, int wearableDefIndex, char[] model, int maxlen, bool &hasSource) {
	if (!IsValidEntity(entity)) {
		return false;
	}

	char overrideModel[PLATFORM_MAX_PATH];
	if (!TF2CustAttr_GetString(entity, ATTR_EXTRA_WEARABLE_MODEL_OVERRIDE, overrideModel, sizeof(overrideModel))) {
		return false;
	}

	hasSource = true;
	int entityDefIndex = GetEntityItemDefinitionIndex(entity);
	if (entityDefIndex != wearableDefIndex && !ItemDefsShareDefaultLoadoutSlot(entityDefIndex, wearableDefIndex)) {
		return false;
	}

	strcopy(model, maxlen, overrideModel);
	return true;
}

bool ItemDefsShareDefaultLoadoutSlot(int firstDefIndex, int secondDefIndex) {
	if (firstDefIndex <= 0 || secondDefIndex <= 0) {
		return false;
	}

	int firstSlot = TF2Econ_GetItemDefaultLoadoutSlot(firstDefIndex);
	int secondSlot = TF2Econ_GetItemDefaultLoadoutSlot(secondDefIndex);
	return firstSlot != -1 && firstSlot == secondSlot;
}

int GetEntityItemDefinitionIndex(int entity) {
	if (!IsValidEntity(entity) || !HasEntProp(entity, Prop_Send, "m_iItemDefinitionIndex")) {
		return -1;
	}
	return GetEntProp(entity, Prop_Send, "m_iItemDefinitionIndex");
}

bool ApplyWearableModelOverride(int wearable, const char[] model) {
	if (!IsValidEntity(wearable) || !WeaponsUtil_IsEntityWearable(wearable)) {
		return false;
	}

	if (!FileExistsAndLog(model, true)) {
		return false;
	}

	PrecacheModelAndLog(model);
	SetEntityModel(wearable, model);
	Weapons_MarkValidatedAttachedEntity(wearable, GetEntityOwner(wearable),
		"wearable_model_override", false, wearable);
	return true;
}

bool ClientWeaponModelNeedsRefresh(int client) {
	int weapon = TF2_GetClientActiveWeapon(client);
	if (!IsValidEntity(weapon)) {
		return false;
	}

	if (g_iAppliedWeaponRef[client] != EntIndexToEntRef(weapon)) {
		return true;
	}

	char vm[PLATFORM_MAX_PATH];
	char wm[PLATFORM_MAX_PATH];
	bool hasViewOverride;
	bool hasWorldOverride;
	if (!GetWeaponOverrideModels(weapon, vm, sizeof(vm), wm, sizeof(wm), hasViewOverride, hasWorldOverride)) {
		return HasValidEntRef(g_iLastViewmodelRef[client])
				|| HasValidEntRef(g_iLastArmModelRef[client])
				|| HasValidEntRef(g_iLastWorldModelRef[client])
				|| HasValidEntRef(g_iLastOffHandViewmodelRef[client]);
	}

	if ((hasViewOverride || hasWorldOverride) && !OriginalViewmodelHidden(client)) {
		return true;
	}

	if ((hasViewOverride || hasWorldOverride) && !HasValidEntRef(g_iLastArmModelRef[client])) {
		return true;
	}

	if (hasViewOverride && !EntityRefHasModel(g_iLastViewmodelRef[client], vm)) {
		return true;
	}

	if (hasWorldOverride && !EntityRefHasModel(g_iLastWorldModelRef[client], wm)) {
		return true;
	}

	// CEconItemView caches its first paint lookup on the client. Recreate the
	// render wearables instead of changing attributes on an already-drawn item.
	return WeaponsModels_PaintNeedsRefresh(client, weapon);
}

bool GetWeaponOverrideModels(int weapon, char[] vm, int vmLen, char[] wm, int wmLen, bool &hasViewOverride, bool &hasWorldOverride) {
	hasViewOverride = false;
	hasWorldOverride = false;
	if (!IsValidEntity(weapon)) {
		return false;
	}

	char cm[PLATFORM_MAX_PATH];
	TF2CustAttr_GetString(weapon, "clientmodel override", cm, sizeof(cm));

	hasViewOverride = TF2CustAttr_GetString(weapon, "viewmodel override", vm, vmLen, cm) > 0
			&& FileExistsAndLog(vm, true);
	hasWorldOverride = TF2CustAttr_GetString(weapon, "worldmodel override", wm, wmLen, cm) > 0
			&& FileExistsAndLog(wm, true);
	return hasViewOverride || hasWorldOverride;
}

bool HasValidEntRef(int entityRef) {
	int entity = EntRefToEntIndex(entityRef);
	return entity != INVALID_ENT_REFERENCE && IsValidEntity(entity);
}

bool EntityRefHasModel(int entityRef, const char[] expectedModel) {
	int entity = EntRefToEntIndex(entityRef);
	if (entity == INVALID_ENT_REFERENCE || !IsValidEntity(entity) || !expectedModel[0]) {
		return false;
	}

	if (HasEntProp(entity, Prop_Data, "m_ModelName")) {
		char currentModel[PLATFORM_MAX_PATH];
		GetEntPropString(entity, Prop_Data, "m_ModelName", currentModel, sizeof(currentModel));
		if (StrEqual(currentModel, expectedModel, false)) {
			return true;
		}
	}

	if (!HasEntProp(entity, Prop_Send, "m_nModelIndex")) {
		return false;
	}

	int expectedModelIndex = PrecacheModelAndLog(expectedModel);
	return expectedModelIndex > 0
			&& GetEntProp(entity, Prop_Send, "m_nModelIndex") == expectedModelIndex;
}

bool OriginalViewmodelHidden(int client) {
	int clientView = GetEntPropEnt(client, Prop_Send, "m_hViewModel");
	if (!IsValidEntity(clientView)) {
		return true;
	}
	return (GetEntProp(clientView, Prop_Send, "m_fEffects") & EF_NODRAW) != 0;
}

int GetEntityOwner(int entity) {
	if (!IsValidEntity(entity) || !HasEntProp(entity, Prop_Send, "m_hOwnerEntity")) {
		return 0;
	}
	return GetEntPropEnt(entity, Prop_Send, "m_hOwnerEntity");
}

/**
 * Destroys wearable worldmodels on death so ragdolls aren't holding them.
 */
void WeaponsModels_OnPlayerDeath(Event event, const char[] name, bool dontBroadcast) {
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client) {
		DetachVMs(client);
	}
}

/**
 * Allows the use of custom models on sappers attached to buildings.
 */
void WeaponsModels_OnObjectSappedPost(Event event, const char[] name, bool dontBroadcast) {
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (!IsValidEntity(client)) {
		return;
	}
	
	int sapper = GetPlayerWeaponSlot(client, TFWeaponSlot_Secondary);
	if (!IsValidEntity(sapper)) {
		return;
	}
	
	char wm[PLATFORM_MAX_PATH];
	if (TF2CustAttr_GetString(sapper, "clientmodel override", wm, sizeof(wm))
			|| TF2CustAttr_GetString(sapper, "worldmodel override", wm, sizeof(wm))) {
		int attachedSapper = event.GetInt("sapperid");
		if (SetAttachedSapperModel(attachedSapper, wm)) {
			Weapons_MarkValidatedAttachedEntity(attachedSapper, client, "attached_sapper", false, sapper);
		}
	}
}

bool SetWeaponWorldModel(int weapon, const char[] worldmodel) {
	if (!FileExists(worldmodel, true)) {
		return false;
	}
	
	int model = PrecacheModelAndLog(worldmodel);
	if (HasEntProp(weapon, Prop_Send, "m_iWorldModelIndex")) {
		SetEntProp(weapon, Prop_Send, "m_iWorldModelIndex", model);
	}
	
	/**
	 * setting m_nModelIndexOverrides causes firing animations to break, but prevents the
	 * weapon from showing up with the overwritten model in taunts
	 * 
	 * to display the overwritten world model on dropped items see OnDroppedWeaponSpawnPost
	 */
	for (int i = 1; i < GetEntPropArraySize(weapon, Prop_Send, "m_nModelIndexOverrides"); i++) {
		// SetEntProp(weapon, Prop_Send, "m_nModelIndexOverrides", model, .element = i);
	}
	return true;
}

/**
 * Sets the model on the given building-attached sapper.
 */
bool SetAttachedSapperModel(int sapper, const char[] worldmodel) {
	if (!FileExists(worldmodel, true)) {
		return false;
	}
	SetEntityModel(sapper, worldmodel);
	return true;
}

/**
 * Detaches any custom viewmodels on the client and displays the original viewmodel.
 */
void DetachVMs(int client) {
    if (client > 0 && client <= MaxClients) RestoreOverrideViewmodelFlip(client);
	if (!Weapons_IsValidClient(client)) {
		ResetClientModelRefs(client);
		return;
	}
	ClearWorldModelWearableAssociation(client);
	g_iAppliedWeaponRef[client] = INVALID_ENT_REFERENCE;

	MaybeRemoveWearable(client, g_iLastViewmodelRef[client]);
	g_iLastViewmodelRef[client] = INVALID_ENT_REFERENCE;
	MaybeRemoveWearable(client, g_iLastArmModelRef[client]);
	g_iLastArmModelRef[client] = INVALID_ENT_REFERENCE;
	
	MaybeRemoveWearable(client, g_iLastWorldModelRef[client]);
	RestoreHiddenWorldWeapon(client);
	g_iLastWorldModelRef[client] = INVALID_ENT_REFERENCE;
	
	MaybeRemoveWearable(client, g_iLastOffHandViewmodelRef[client]);
	g_iLastOffHandViewmodelRef[client] = INVALID_ENT_REFERENCE;
	
	int clientView = GetEntPropEnt(client, Prop_Send, "m_hViewModel");
	if (IsValidEntity(clientView)) {
		int effects = GetEntProp(clientView, Prop_Send, "m_fEffects");
		SetEntProp(clientView, Prop_Send, "m_fEffects", effects & ~EF_NODRAW);
	}
}

void RestoreHiddenWorldWeapon(int client) {
	int hiddenWeapon = EntRefToEntIndex(g_iLastHiddenWorldWeaponRef[client]);
	if (IsValidEntity(hiddenWeapon)) {
		SetEntityRenderMode(hiddenWeapon, RENDER_NORMAL);
		SetEntityRenderColor(hiddenWeapon, 255, 255, 255, 255);
	}
	g_iLastHiddenWorldWeaponRef[client] = INVALID_ENT_REFERENCE;
}

/**
 * Returns the arm viewmodel appropriate for the given player.
 */
int GetArmViewModel(int client, char[] buffer, int maxlen) {
	static char armModels[TFClassType][] = {
		"",
		"models/weapons/c_models/c_scout_arms.mdl",
		"models/weapons/c_models/c_sniper_arms.mdl",
		"models/weapons/c_models/c_soldier_arms.mdl",
		"models/weapons/c_models/c_demo_arms.mdl",
		"models/weapons/c_models/c_medic_arms.mdl",
		"models/weapons/c_models/c_heavy_arms.mdl",
		"models/weapons/c_models/c_pyro_arms.mdl",
		"models/weapons/c_models/c_spy_arms.mdl",
		"models/weapons/c_models/c_engineer_arms.mdl"
	};
	
	TFClassType playerClass = TF2_GetPlayerClass(client);
	
	// special case kludge: use gunslinger vm if gunslinger is active on engineer
	if (playerClass == TFClass_Engineer) {
		int meleeWeapon = GetPlayerWeaponSlot(client, TFWeaponSlot_Melee);
		if (IsValidEntity(meleeWeapon)
				&& TF2_GetItemDefinitionIndex(meleeWeapon) == TF_ITEM_DEFINDEX_GUNSLINGER) {
			return strcopy(buffer, maxlen, "models/weapons/c_models/c_engineer_gunslinger.mdl");
		}
	}
	
	return strcopy(buffer, maxlen, armModels[ view_as<int>(playerClass) ]);
}

void ResetClientModelRefs(int client) {
    g_iOverrideFlipWeaponRef[client] = INVALID_ENT_REFERENCE;
	g_iLastViewmodelRef[client] = INVALID_ENT_REFERENCE;
	g_iLastArmModelRef[client] = INVALID_ENT_REFERENCE;
	g_iLastWorldModelRef[client] = INVALID_ENT_REFERENCE;
	g_iLastHiddenWorldWeaponRef[client] = INVALID_ENT_REFERENCE;
	g_iLastOffHandViewmodelRef[client] = INVALID_ENT_REFERENCE;
	g_iAppliedWeaponRef[client] = INVALID_ENT_REFERENCE;
	g_bIgnoreWeaponSwitch[client] = false;
	g_bClientModelUpdateQueued[client] = false;
}

bool MaybeRemoveWearable(int client, int wearableRef) {
	int wearable = EntRefToEntIndex(wearableRef);
	if (wearable != INVALID_ENT_REFERENCE && IsValidEntity(wearable)) {
		TF2_RemoveWearable(client, wearable);
		RemoveEntity(wearable);
		return true;
	}
	return false;
}

/**
 * Creates a wearable viewmodel.
 * This sets EF_BONEMERGE | EF_BONEMERGE_FASTCULL when equipped.
 */
stock int TF2_SpawnWearableViewmodel() {
	if (!CanCreateOverrideWearable()) {
		return -1;
	}

	int wearable = CreateEntityByName("tf_wearable_vm");
	
	if (IsValidEntity(wearable)) {
		SetEntProp(wearable, Prop_Send, "m_iItemDefinitionIndex", DEFINDEX_UNDEFINED);
		DispatchSpawn(wearable);
	}
	return wearable;
}

bool CanCreateOverrideWearable() {
	if (sm_weapons_model_edict_reserve == null) {
		return true;
	}

	int reserve = sm_weapons_model_edict_reserve.IntValue;
	int freeEdicts = GetMaxEntities() - GetEntityCount();
	if (reserve > 0 && freeEdicts <= reserve) {
		if (!g_bLoggedEdictReserve) {
			LogError("Skipping model-override wearable: only %d free edicts (reserve %d)",
					freeEdicts, reserve);
			g_bLoggedEdictReserve = true;
		}
		return false;
	}

	return true;
}

void ResetModelAvailabilityCache() {
	delete g_ModelAvailabilityCache;
	g_ModelAvailabilityCache = new StringMap();
}

bool FileExistsAndLog(const char[] path, bool use_valve_fs = false,
		const char[] valve_path_id = "GAME") {
	ModelAvailability availability = ModelAvailability_Unknown;
	
	if (g_ModelAvailabilityCache.GetValue(path, availability)) {
		return availability == ModelAvailability_Found;
	}
	
	if (FileExists(path, use_valve_fs, valve_path_id)) {
		g_ModelAvailabilityCache.SetValue(path, ModelAvailability_Found);
		return true;
	}
	
	LogError("Missing file '%s'", path);
	g_ModelAvailabilityCache.SetValue(path, ModelAvailability_NotFound);
	return false;
}

int PrecacheModelAndLog(const char[] model, bool preload = false) {
	int modelIndex = PrecacheModel(model, preload);
	if (!modelIndex) {
		LogError("Failed to precache model '%s'", model);
	}
	return modelIndex;
}
