// Kogasa's Linux TF2 rules use SourceMod gameplay callbacks and Valve's named methods.
enum struct KogasaWrenchUse
{
    int target;
    int player;
    int wrench;
    int shells;
    int rockets;
    int metal;
    bool arrow;
}
ArrayList g_WrenchUses;
int g_CapRef[2049], g_ShellCapacity[2049], g_RocketCapacity[2049];
ConVar g_ShellPrice, g_RocketPrice, g_MeleeCrits;
Handle g_RepairAmount, g_RemoveMetal, g_AssistAchievement;
bool g_MethodRules, g_CritSettingOwned;
int g_SavedCritFlags;
int g_RespecSerial[MAXPLAYERS+1];
int g_CritItemRef[2049];
bool g_SetNoCrit[2049], g_PreviousNoCrit[2049];
float g_PreviousCritValue[2049];
static const char kHiddenCrit[]="crit mod disabled hidden";

void KogasaRestoreItemCrit(int weapon)
{
    if (!g_SetNoCrit[weapon]) return;
    g_SetNoCrit[weapon]=false;
    Address current=WeaponsAttrib_GetByName(weapon,kHiddenCrit);
    if (current==Address_Null || WeaponsAttrib_GetValue(current)!=0.0) return;
    if (g_PreviousNoCrit[weapon]) WeaponsAttrib_SetByName(weapon,kHiddenCrit,g_PreviousCritValue[weapon]);
    else WeaponsAttrib_RemoveByName(weapon,kHiddenCrit);
}

void KogasaSyncItemCrit(int weapon,bool given=false,int knownOverride=-1)
{
    if (!g_MethodRules || weapon<=MaxClients || weapon>=sizeof(g_CritItemRef) || !IsValidEntity(weapon)){
        if(given && IsValidEntity(weapon)) WeaponsAttrib_SetByName(weapon,kHiddenCrit,0.0);
        return;
    }
    int ref=EntIndexToEntRef(weapon);
    if (g_CritItemRef[weapon]!=ref){
        if (!given) return;
        g_CritItemRef[weapon]=ref;
        g_SetNoCrit[weapon]=false;
    }
    bool allowCrit = knownOverride < 0 ? TF2CustAttr_GetInt(weapon,ATTR_RANDOM_CRITS_OVERRIDE,0)!=0 : knownOverride!=0;
    if (allowCrit){
        KogasaRestoreItemCrit(weapon);
        return;
    }
    if (g_SetNoCrit[weapon]) return;
    Address previous=WeaponsAttrib_GetByName(weapon,kHiddenCrit);
    g_PreviousNoCrit[weapon]=previous!=Address_Null;
    if (previous!=Address_Null) g_PreviousCritValue[weapon]=WeaponsAttrib_GetValue(previous);
    g_SetNoCrit[weapon]=WeaponsAttrib_SetByName(weapon,kHiddenCrit,0.0);
}

void KogasaCleanupCrits()
{
    KogasaRestoreCritSetting();
    for(int i=MaxClients+1;i<sizeof(g_CritItemRef);i++)
        if(g_SetNoCrit[i] && g_CritItemRef[i] && EntRefToEntIndex(g_CritItemRef[i])==i && IsValidEntity(i)) KogasaRestoreItemCrit(i);
}

DynamicDetour KogasaMethod(GameData data,const char[] name,ReturnType result)
{
    DynamicDetour hook=new DynamicDetour(Address_Null,CallConv_THISCALL,result,ThisPointer_CBaseEntity);
    if (!hook.SetFromConf(data,SDKConf_Signature,name)) SetFailState("Missing gameplay method %s",name);
    return hook;
}

void KogasaEnable(DynamicDetour hook,HookMode mode,DHookCallback fn)
{
    if (!hook.Enable(mode,fn)) SetFailState("Failed to register a TF2 gameplay callback");
}

bool KogasaBindMethods(GameData original)
{
    GameData methods=new GameData("kogasa-weapon-methods");
    if (methods==null) SetFailState("Missing kogasa-weapon-methods gamedata");
    char platform[12];
    if (!methods.GetKeyValue("RulePlatform",platform,sizeof(platform)) || !StrEqual(platform,"linux")){delete methods;return false;}
    g_WrenchUses=new ArrayList(sizeof(KogasaWrenchUse));
    g_ShellPrice=FindConVar("tf_sentrygun_metal_per_shell");
    g_RocketPrice=FindConVar("tf_sentrygun_metal_per_rocket");
    g_MeleeCrits=FindConVar("tf_weapon_criticals_melee");
    if (g_ShellPrice==null || g_RocketPrice==null || g_MeleeCrits==null) SetFailState("Missing TF2 ammo or melee settings");

    StartPrepSDKCall(SDKCall_Entity);
    if (!PrepSDKCall_SetFromConf(methods,SDKConf_Signature,"CTFWrench::GetRepairAmount")) SetFailState("Missing wrench repair method");
    PrepSDKCall_SetReturnInfo(SDKType_Float,SDKPass_Plain);g_RepairAmount=EndPrepSDKCall();
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(methods,SDKConf_Signature,"CTFPlayer::RemoveAmmo")) SetFailState("Missing player ammo method");
    PrepSDKCall_AddParameter(SDKType_PlainOldData,SDKPass_Plain);PrepSDKCall_AddParameter(SDKType_PlainOldData,SDKPass_Plain);
    g_RemoveMetal=EndPrepSDKCall();
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(methods,SDKConf_Signature,"CTFPlayer::AwardAchievement")) SetFailState("Missing sentry assist method");
    PrepSDKCall_AddParameter(SDKType_PlainOldData,SDKPass_Plain);PrepSDKCall_AddParameter(SDKType_PlainOldData,SDKPass_Plain);
    g_AssistAchievement=EndPrepSDKCall();
    if (g_RepairAmount==null||g_RemoveMetal==null||g_AssistAchievement==null) SetFailState("Unable to bind wrench resource accounting");

    DynamicDetour h=KogasaMethod(original,"CTFPlayer::ApplyPunchImpulseX",ReturnType_Bool);
    h.AddParam(HookParamType_Float);KogasaEnable(h,Hook_Pre,KogasaPunch);
    h=KogasaMethod(original,"CObjectSentrygun::OnWrenchHit",ReturnType_Bool);
    h.AddParam(HookParamType_CBaseEntity);h.AddParam(HookParamType_CBaseEntity);h.AddParam(HookParamType_Object,12);
    KogasaEnable(h,Hook_Pre,KogasaWrenchPre);KogasaEnable(h,Hook_Post,KogasaWrenchPost);
    h=KogasaMethod(original,"CTFProjectile_Arrow::BuildingHealingArrow",ReturnType_Void);
    h.AddParam(HookParamType_CBaseEntity);KogasaEnable(h,Hook_Pre,KogasaArrowPre);KogasaEnable(h,Hook_Post,KogasaArrowPost);
    h=KogasaMethod(methods,"CBaseObject::Command_Repair",ReturnType_Int);
    h.AddParam(HookParamType_CBaseEntity);h.AddParam(HookParamType_Float);h.AddParam(HookParamType_Float);
    h.AddParam(HookParamType_Float);h.AddParam(HookParamType_Bool);
    KogasaEnable(h,Hook_Pre,KogasaRepairPre);KogasaEnable(h,Hook_Post,KogasaAfterSpend);
    h=KogasaMethod(methods,"CBaseObject::CheckUpgradeOnHit",ReturnType_Bool);
    h.AddParam(HookParamType_CBaseEntity);KogasaEnable(h,Hook_Post,KogasaAfterSpend);
    h=KogasaMethod(methods,"CObjectSentrygun::StartUpgrading",ReturnType_Void);
    KogasaEnable(h,Hook_Post,KogasaUpgrade);
    // The game spends a respec credit and then respawns the same player.
    // Track the server operations without registering a client KeyValues forward.
    h=KogasaMethod(methods,"CPopulationManager::RemoveRespecFromPlayer",ReturnType_Void);
    h.AddParam(HookParamType_CBaseEntity);
    KogasaEnable(h,Hook_Pre,KogasaBeginRespec);
    h=KogasaMethod(methods,"CTFPlayer::ForceRespawn",ReturnType_Void);
    KogasaEnable(h,Hook_Post,KogasaEndRespec);
    delete methods;
    g_MethodRules=true;
    int entity=-1;
    while ((entity=FindEntityByClassname(entity,"obj_sentrygun"))!=-1) KogasaAttachSentry(entity,true);
    return true;
}

public MRESReturn KogasaBeginRespec(int manager,DHookParam params)
{
    int client=params.Get(1);
    if(!Weapons_LoadoutClientValid(client))return MRES_Ignored;
    int serial=GetClientSerial(client);
    g_RespecSerial[client]=serial;
    g_bForceReequipItems[client]=true;
    RequestFrame(KogasaExpireRespec,serial);
    return MRES_Ignored;
}

void KogasaClearRespec(int client,int serial)
{
    if(client<1||client>MaxClients||g_RespecSerial[client]!=serial)return;
    g_RespecSerial[client]=0;
    g_bForceReequipItems[client]=false;
}

public void KogasaExpireRespec(any serial)
{
    KogasaClearRespec(GetClientFromSerial(serial),serial);
}

public MRESReturn KogasaEndRespec(int client)
{
    if(client>=1&&client<=MaxClients&&g_RespecSerial[client]&&IsClientInGame(client))
        KogasaClearRespec(client,GetClientSerial(client));
    return MRES_Ignored;
}

public MRESReturn KogasaPunch(int client,DHookReturn result,DHookParam params)
{
    if (!WeaponsGameplay_IsEnabled()||client<1||client>MaxClients||!IsClientInGame(client)
        ||TF2_GetPlayerClass(client)!=TFClass_Sniper||!TF2_IsPlayerInCondition(client,TFCond_Slowed))return MRES_Ignored;
    int weapon=GetEntPropEnt(client,Prop_Send,"m_hActiveWeapon");
    if (weapon<=MaxClients||!IsValidEntity(weapon))return MRES_Ignored;
    char name[64];GetEntityClassname(weapon,name,sizeof(name));
    if (!StrEqual(name,"tf_weapon_sniperrifle")&&!StrEqual(name,"tf_weapon_sniperrifle_decap")&&!StrEqual(name,"tf_weapon_sniperrifle_classic"))return MRES_Ignored;
    if (WeaponsAttrib_HookValueInt(0,"aiming_no_flinch",client)<=0)return MRES_Ignored;
    result.Value=false;return MRES_Supercede;
}

void KogasaRestoreCritSetting()
{
    if (!g_CritSettingOwned)return;
    g_MeleeCrits.SetInt(0,false,false);g_MeleeCrits.Flags=g_SavedCritFlags;g_CritSettingOwned=false;
}

public void KogasaCritCleanup(any unused){KogasaRestoreCritSetting();}

bool KogasaRollOverride(int client,int weapon)
{
    bool scoped=g_MethodRules && !g_CritSettingOwned && g_MeleeCrits.IntValue==0
        && GetPlayerWeaponSlot(client,TFWeaponSlot_Melee)==weapon;
    if (scoped){
        // Only the synchronous stock roll for this marked melee weapon uses
        // the enabled branch. Leave normal crit bucket, seed and boosts to TF2.
        g_CritSettingOwned=true;g_SavedCritFlags=g_MeleeCrits.Flags;
        RequestFrame(KogasaCritCleanup);
        g_MeleeCrits.Flags=g_SavedCritFlags & ~(FCVAR_REPLICATED|FCVAR_NOTIFY);
        g_MeleeCrits.SetInt(1,false,false);
    }
    bool result=view_as<bool>(SDKCall(g_SDKCalcIsAttackCriticalHelper,weapon));
    if (scoped)KogasaRestoreCritSetting();
    return result;
}

int KogasaMetal(int player){return GetEntProp(player,Prop_Send,"m_iAmmo",4,3);}
bool KogasaNormalShield(int entity)
{
    return entity>MaxClients && IsValidEntity(entity) && HasEntProp(entity,Prop_Send,"m_nShieldLevel")
        && GetEntProp(entity,Prop_Send,"m_nShieldLevel")==1;
}
void KogasaCapacity(int entity,bool initial)
{
    int builder=GetEntPropEnt(entity,Prop_Send,"m_hBuilder");
    float mult=(builder>0 && builder<=MaxClients && IsClientInGame(builder))?WeaponsAttrib_HookValueFloat(1.0,"mvm_sentry_ammo",builder):1.0;
    int level=GetEntProp(entity,Prop_Send,"m_iUpgradeLevel");
    g_CapRef[entity]=EntIndexToEntRef(entity);
    g_ShellCapacity[entity]=RoundToZero((level>=2?200.0:150.0)*mult);
    if(initial)g_RocketCapacity[entity]=RoundToZero(20.0*mult);
}
void KogasaAttachSentry(int entity,bool existing=false)
{
    if(!g_MethodRules||entity<=MaxClients||entity>=sizeof(g_CapRef))return;
    SDKHook(entity,SDKHook_OnTakeDamage,KogasaShieldDamage);
    SDKHook(entity,SDKHook_SpawnPost,KogasaSentrySpawn);
    if(existing)KogasaCapacity(entity,true);
}
public void KogasaSentrySpawn(int entity){KogasaCapacity(entity,true);}
public MRESReturn KogasaUpgrade(int entity){if(entity>MaxClients&&entity<sizeof(g_CapRef))KogasaCapacity(entity,false);return MRES_Ignored;}

public Action KogasaShieldDamage(int sentry,int &attacker,int &inflictor,float &damage,int &type,int &weapon,float force[3],float point[3],int custom)
{
    if(!WeaponsGameplay_IsEnabled()||!KogasaNormalShield(sentry)||GetEntProp(sentry,Prop_Send,"m_bHasSapper")||GetEntProp(sentry,Prop_Send,"m_bPlasmaDisable"))return Plugin_Continue;
    if(weapon>0&&IsValidEntity(weapon)&&WeaponsAttrib_HookValueInt(0,"mod_pierce_resists_absorbs",weapon)!=0)return Plugin_Continue;
    damage*=g_flWranglerCustomShieldValue/0.33;return Plugin_Changed;
}

public MRESReturn KogasaWrenchPre(int entity,DHookReturn result,DHookParam p)
{
    KogasaWrenchUse use;
    int player=p.Get(1),wrench=p.Get(2);
    if(WeaponsGameplay_IsEnabled()&&KogasaNormalShield(entity)&&!GetEntProp(entity,Prop_Send,"m_bDisposableBuilding")
        &&player>0&&player<=MaxClients&&IsClientInGame(player)&&wrench>MaxClients&&IsValidEntity(wrench)){
        use.target=EntIndexToEntRef(entity);use.player=GetClientSerial(player);use.wrench=EntIndexToEntRef(wrench);
        use.shells=GetEntProp(entity,Prop_Send,"m_iAmmoShells");use.rockets=GetEntProp(entity,Prop_Send,"m_iAmmoRockets");use.metal=KogasaMetal(player);
    }
    g_WrenchUses.PushArray(use,sizeof(use));return MRES_Ignored;
}
public MRESReturn KogasaArrowPre(int arrow,DHookParam p)
{
    KogasaWrenchUse use;use.arrow=true;
    int target=p.Get(1);
    if(WeaponsGameplay_IsEnabled()&&KogasaNormalShield(target))use.target=EntIndexToEntRef(target);
    g_WrenchUses.PushArray(use,sizeof(use));return MRES_Ignored;
}
public MRESReturn KogasaArrowPost(int arrow,DHookParam p)
{
    if(g_WrenchUses.Length)g_WrenchUses.Erase(g_WrenchUses.Length-1);
    return MRES_Ignored;
}
public MRESReturn KogasaRepairPre(int target,DHookReturn result,DHookParam p)
{
    int top=g_WrenchUses.Length-1;if(top<0)return MRES_Ignored;
    KogasaWrenchUse use;g_WrenchUses.GetArray(top,use,sizeof(use));
    if(!use.target||EntRefToEntIndex(use.target)!=target||!KogasaNormalShield(target))return MRES_Ignored;
    int player=p.Get(1);
    if(use.arrow){
        if(player<1||player>MaxClients||!IsClientInGame(player))return MRES_Ignored;
        int base=WeaponsAttrib_HookValueInt(0,"arrow_heals_buildings",player);
        p.Set(2,float(RoundToZero(float(base)*g_flWranglerCustomShieldValue)));
    }else{
        int wrench=EntRefToEntIndex(use.wrench);
        if(GetClientFromSerial(use.player)!=player||wrench<=MaxClients)return MRES_Ignored;
        float amount=SDKCall(g_RepairAmount,wrench);p.Set(2,amount*g_flWranglerCustomShieldValue);
    }
    return MRES_ChangedHandled;
}
public MRESReturn KogasaAfterSpend(int target,DHookReturn result,DHookParam p)
{
    int top=g_WrenchUses.Length-1;if(top<0)return MRES_Ignored;
    KogasaWrenchUse use;g_WrenchUses.GetArray(top,use,sizeof(use));
    if(use.target&&!use.arrow&&EntRefToEntIndex(use.target)==target&&GetClientFromSerial(use.player)==p.Get(1)){
        use.metal=KogasaMetal(p.Get(1));g_WrenchUses.SetArray(top,use,sizeof(use));
    }
    return MRES_Ignored;
}
int KogasaRefill(int free,int perHit,int metal,float price)
{
    if(free<=0||metal<=0||price<=0.0)return 0;
    int amount=RoundToZero(float(metal)/price);
    if(amount>perHit)amount=perHit;if(amount>free)amount=free;
    return RoundToZero(float(amount)*g_flWranglerCustomShieldValue);
}
public MRESReturn KogasaWrenchPost(int target,DHookReturn result,DHookParam p)
{
    int top=g_WrenchUses.Length-1;if(top<0)return MRES_Ignored;
    KogasaWrenchUse use;g_WrenchUses.GetArray(top,use,sizeof(use));g_WrenchUses.Erase(top);
    if(!use.target||EntRefToEntIndex(use.target)!=target||target>=sizeof(g_CapRef)||GetEntProp(target,Prop_Send,"m_iState")==3)return MRES_Ignored;
    int player=GetClientFromSerial(use.player);if(!player||!IsClientInGame(player))return MRES_Ignored;
    if(g_CapRef[target]!=use.target)KogasaCapacity(target,true);
    bool invader=GameRules_GetProp("m_bPlayingMannVsMachine")!=0&&GetEntProp(target,Prop_Send,"m_iTeamNum")==3;
    int shellCap=invader?200:g_ShellCapacity[target], rocketCap=invader?20:g_RocketCapacity[target];
    float shellPrice=g_ShellPrice.FloatValue, rocketPrice=g_RocketPrice.FloatValue;
    if(shellPrice<=0.0||rocketPrice<=0.0)return MRES_Ignored;
    int shells=KogasaRefill(shellCap-use.shells,40,use.metal,shellPrice);
    int oldShells=GetEntProp(target,Prop_Send,"m_iAmmoShells")-use.shells;
    int oldRockets=GetEntProp(target,Prop_Send,"m_iAmmoRockets")-use.rockets;
    if(oldShells<0||oldRockets<0)return MRES_Ignored;
    // Repairs and upgrades have already been paid for. Reprice only this
    // swing's refill in Valve's shell-then-rocket order using real ammo rules.
    if(KogasaMetal(player)!=use.metal)SetEntProp(player,Prop_Send,"m_iAmmo",use.metal,4,3);
    if(shells>0)SDKCall(g_RemoveMetal,player,shells*g_ShellPrice.IntValue,3);
    int rockets;
    if(GetEntProp(target,Prop_Send,"m_iUpgradeLevel")==3)
        rockets=KogasaRefill(rocketCap-use.rockets,8,KogasaMetal(player),rocketPrice);
    if(rockets>0)SDKCall(g_RemoveMetal,player,RoundToZero(float(rockets)*rocketPrice),3);
    if(shells!=oldShells)SetEntProp(target,Prop_Send,"m_iAmmoShells",use.shells+shells);
    if(rockets!=oldRockets)SetEntProp(target,Prop_Send,"m_iAmmoRockets",use.rockets+rockets);
    if(!result.Value&&(shells>0||rockets>0)){
        if(GetEntPropEnt(target,Prop_Send,"m_hBuilder")!=player&&GetEntProp(target,Prop_Send,"m_bPlayerControlled"))
            SDKCall(g_AssistAchievement,player,1829,1);
        result.Value=true;return MRES_Override;
    }
    return MRES_Ignored;
}
