typedef EREntitySpawned = function void(const int client, const int iEntity);
typedef EREntityClassnameFilter = function bool(const char[] sClassname);
typedef EREntityOwnerRetriever = function int(const int iEntity);
typedef ERConditionChange = function void(const int client, const TFCond eCondition);
typedef ERPlayerAttacked = function void(const int client, const int iVictim, const int iDamage, const int iRemainingHealth);
typedef ERPlayer = function void(const int client);
typedef ERAttackCritCheck = function bool(const int client, const int iWeapon);
typedef ERPlayerRunCmd = function bool(const int client, int& iButtons, float fVel[3], float fAng[3]);
typedef ERUberchargeDeployed = function void(const int client, const int iTarget);
typedef ERSound = function bool(const int client, const char[] sSound);

public int Retriever_OwnerEntity(const int iEnt)
{
	return GetEntPropEnt(iEnt, Prop_Send, "m_hOwnerEntity");
}

public int Retriever_AccountId(const int iEnt)
{
	return AccountIDToClient(GetEntProp(iEnt, Prop_Send, "m_iAccountID"));
}

public bool Classname_DroppedWeapon(const char[] sClassname)
{
	return StrEqual(sClassname, "tf_dropped_weapon");
}

enum SubscriptionType
{
	SubscriptionType_Roller,
	SubscriptionType_Any,
}

// Only compiled-in perks can register these handlers. Bind on perk changes
// so the event path needs no handle lookups, DataPack reads or cancelled calls.
// A bit per listener preserves initialization order and supports multiple
// subscribers per perk, including listeners for non-rollers.
enum struct RtdListeners
{
	int count;
	int everyone;
	Perk owners[32];
	Function callbacks[32];
	int masks[MAXPLAYERS + 1];

	void Clear()
	{
		this.count = 0;
		this.everyone = 0;
		for (int i = 0; i <= MAXPLAYERS; i++)
			this.masks[i] = 0;
	}

	void Add(Perk perk, Function callback, SubscriptionType scope = SubscriptionType_Roller)
	{
		if (this.count >= sizeof(this.owners))
			SetFailState("Too many built-in RTD handlers for one event");
		int index = this.count++;
		this.owners[index] = perk;
		this.callbacks[index] = callback;
		if (scope == SubscriptionType_Any)
			this.everyone |= 1 << index;
	}

	void Bind(int client, Perk perk)
	{
		int mask = this.everyone;
		if (perk != null)
			for (int i = 0; i < this.count; i++)
				if (this.owners[i] == perk)
					mask |= 1 << i;
		this.masks[client] = mask;
	}
}

enum struct EventRegistrar
{
	RtdListeners _onConditionAdded;
	RtdListeners _onConditionRemoved;
	RtdListeners _onPlayerAttacked;
	RtdListeners _onPlayerDied;
	RtdListeners _onPlayerDisconnected;
	RtdListeners _onAttackCritCheck;
	RtdListeners _onPlayerRunCmd;
	RtdListeners _onUberchargeDeployed;
	RtdListeners _onResupply;
	RtdListeners _onVoice;
	RtdListeners _onSound;

	ArrayList _OnEntitySpawned;
	ArrayList _OnEntitySpawnedSubscribers;
	StringMap _classMasks;

	void Init()
	{
		this._OnEntitySpawned = new ArrayList();
		this._OnEntitySpawnedSubscribers = new ArrayList();
		this._classMasks = new StringMap();
	}

	void Bind(int client, Perk perk)
	{
		int previous = this.BridgeFlags(client);
		this._onConditionAdded.Bind(client, perk);
		this._onConditionRemoved.Bind(client, perk);
		this._onPlayerAttacked.Bind(client, perk);
		this._onPlayerDied.Bind(client, perk);
		this._onPlayerDisconnected.Bind(client, perk);
		this._onAttackCritCheck.Bind(client, perk);
		this._onPlayerRunCmd.Bind(client, perk);
		this._onUberchargeDeployed.Bind(client, perk);
		this._onResupply.Bind(client, perk);
		this._onVoice.Bind(client, perk);
		this._onSound.Bind(client, perk);
		if (!client)
			return;
		RefreshRtdHooks(client);
		if (previous != this.BridgeFlags(client))
			UpdateRtdBridge(client);
	}

	int BridgeFlags(int client)
	{
		// Global condition handlers only care about spy and charge transitions.
		// Lucky Sandvich grants a single crit that can outlast the roll.
		int flags;
		if (this._onPlayerRunCmd.masks[client])
			flags |= RTD_INPUT;
		if (this._onConditionAdded.masks[client] & ~this._onConditionAdded.everyone)
			flags |= RTD_ADD_COND;
		if (this._onConditionRemoved.masks[client] & ~this._onConditionRemoved.everyone)
			flags |= RTD_REMOVE_COND;
		if ((this._onAttackCritCheck.masks[client] & ~this._onAttackCritCheck.everyone) || LuckySandvichHasCrit(client))
			flags |= RTD_CRIT;
		return flags;
	}

	bool WantsSound(int client)
	{
		return this._onSound.masks[client] != 0;
	}

	bool WantsDamage(int client)
	{
		return this._onPlayerAttacked.masks[client] != 0;
	}

	void Cleanup()
	{
		this._onConditionAdded.Clear();
		this._onConditionRemoved.Clear();
		this._onPlayerAttacked.Clear();
		this._onPlayerDied.Clear();
		this._onPlayerDisconnected.Clear();
		this._onAttackCritCheck.Clear();
		this._onPlayerRunCmd.Clear();
		this._onUberchargeDeployed.Clear();
		this._onResupply.Clear();
		this._onVoice.Clear();
		this._onSound.Clear();
		for (int i = 0; i < this._OnEntitySpawned.Length; i++)
			CloseHandle(view_as<DataPack>(this._OnEntitySpawned.Get(i)));
		delete this._OnEntitySpawned;
		delete this._OnEntitySpawnedSubscribers;
		delete this._classMasks;
	}

	void OnEntitySpawned(const Perk perk, EREntitySpawned hSpawned, EREntityClassnameFilter hFilter, EREntityOwnerRetriever hOwner)
	{
		if (this._OnEntitySpawned.Length >= 32)
			SetFailState("Too many built-in RTD entity handlers");
		this._classMasks.Clear();
		DataPack hData = new DataPack();
		hData.WriteFunction(hFilter);
		hData.WriteFunction(hOwner);
		hData.WriteCell(perk);
		hData.WriteFunction(hSpawned);

		this._OnEntitySpawnedSubscribers.Push(perk);
		this._OnEntitySpawned.Push(hData);
	}

	bool SubscribesToEntitySpawned(const Perk perk)
	{
		for (int i = 0; i < this._OnEntitySpawnedSubscribers.Length; ++i)
			if (this._OnEntitySpawnedSubscribers.Get(i) == perk)
				return true;

		return false;
	}

	// All built-in class filters depend on the classname alone. Cache both
	// hits and misses for this configuration, bounding custom map entries.
	int ClassMask(const char[] classname)
	{
		int mask;
		if (this._classMasks.GetValue(classname, mask))
			return mask;

		int count = this._OnEntitySpawned.Length;
		for (int i = 0; i < count; ++i)
		{
			DataPack data = this._OnEntitySpawned.Get(i);
			data.Reset();
			Call_StartFunction(INVALID_HANDLE, data.ReadFunction());
			Call_PushString(classname);
			bool matched;
			Call_Finish(matched);
			if (matched)
				mask |= 1 << i;
		}
		if (this._classMasks.Size >= 256)
			this._classMasks.Clear();
		this._classMasks.SetValue(classname, mask);
		return mask;
	}

	bool ClassnameHasSubscribers(const char[] classname)
	{
		return this.ClassMask(classname) != 0;
	}

	void EntitySpawned(const int iEntity)
	{
		char classname[64];
		GetEntityClassname(iEntity, classname, sizeof(classname));
		int mask = this.ClassMask(classname);
		Function lastOwner = INVALID_FUNCTION;
		int client;
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;

			DataPack data = this._OnEntitySpawned.Get(i);
			data.Reset();
			data.ReadFunction(); // matched class filter
			Function owner = data.ReadFunction();
			if (lastOwner != owner)
			{
				Call_StartFunction(INVALID_HANDLE, owner);
				Call_PushCell(iEntity);
				Call_Finish(client);
				lastOwner = owner;
			}

			Perk perk = data.ReadCell();
			if (1 <= client <= MaxClients && IsClientInGame(client) && IsRecentPerk(client, perk))
			{
				Call_StartFunction(INVALID_HANDLE, data.ReadFunction());
				Call_PushCell(client);
				Call_PushCell(iEntity);
				Call_Finish();
				// A handler may transfer ownership or spawn other entities.
				lastOwner = INVALID_FUNCTION;
			}
		}
	}

	void OnConditionAdded(const Perk perk, ERConditionChange hCallback, const SubscriptionType eSubType=SubscriptionType_Roller)
	{
		this._onConditionAdded.Add(perk, hCallback, eSubType);
	}

	void ConditionAdded(const int client, const TFCond eCondition)
	{
		int mask = this._onConditionAdded.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onConditionAdded.callbacks[i]);
			Call_PushCell(client);
			Call_PushCell(eCondition);
			Call_Finish();
		}
	}

	void OnConditionRemoved(const Perk perk, ERConditionChange hCallback, const SubscriptionType eSubType=SubscriptionType_Roller)
	{
		this._onConditionRemoved.Add(perk, hCallback, eSubType);
	}

	void ConditionRemoved(const int client, const TFCond eCondition)
	{
		int mask = this._onConditionRemoved.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onConditionRemoved.callbacks[i]);
			Call_PushCell(client);
			Call_PushCell(eCondition);
			Call_Finish();
		}
	}

	void OnPlayerAttacked(const Perk perk, ERPlayerAttacked hCallback)
	{
		this._onPlayerAttacked.Add(perk, hCallback);
	}

	void PlayerAttacked(const int client, const int iVictim, const int iDamage, const int iRemainingHealth)
	{
		int mask = this._onPlayerAttacked.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onPlayerAttacked.callbacks[i]);
			Call_PushCell(client);
			Call_PushCell(iVictim);
			Call_PushCell(iDamage);
			Call_PushCell(iRemainingHealth);
			Call_Finish();
		}
	}

	void OnPlayerDied(const Perk perk, ERPlayer hCallback, const SubscriptionType eSubType=SubscriptionType_Roller)
	{
		this._onPlayerDied.Add(perk, hCallback, eSubType);
	}

	void PlayerDied(const int client)
	{
		int mask = this._onPlayerDied.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onPlayerDied.callbacks[i]);
			Call_PushCell(client);
			Call_Finish();
		}
	}

	void OnPlayerDisconnected(const Perk perk, ERPlayer hCallback, const SubscriptionType eSubType=SubscriptionType_Roller)
	{
		this._onPlayerDisconnected.Add(perk, hCallback, eSubType);
	}

	void PlayerDisconnected(const int client)
	{
		int mask = this._onPlayerDisconnected.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onPlayerDisconnected.callbacks[i]);
			Call_PushCell(client);
			Call_Finish();
		}
	}

	void OnAttackCritCheck(const Perk perk, ERAttackCritCheck hCallback, const SubscriptionType eSubType=SubscriptionType_Roller)
	{
		this._onAttackCritCheck.Add(perk, hCallback, eSubType);
	}

	bool AttackCritCheck(const int client, const int iWeapon)
	{
		bool bShouldCrit = false;
		int mask = this._onAttackCritCheck.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onAttackCritCheck.callbacks[i]);
			Call_PushCell(client);
			Call_PushCell(iWeapon);

			bool bResult;
			Call_Finish(bResult);

			bShouldCrit |= bResult;
		}

		return bShouldCrit;
	}

	void OnPlayerRunCmd(const Perk perk, ERPlayerRunCmd hCallback)
	{
		this._onPlayerRunCmd.Add(perk, hCallback);
	}

	bool PlayerRunCmd(const int client, int& iButtons, float fVel[3], float fAng[3])
	{
		int mask = this._onPlayerRunCmd.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onPlayerRunCmd.callbacks[i]);
			Call_PushCell(client);
			Call_PushCellRef(iButtons);
			Call_PushArrayEx(fVel, sizeof(fVel), SM_PARAM_COPYBACK);
			Call_PushArrayEx(fAng, sizeof(fAng), SM_PARAM_COPYBACK);

			bool bResult;
			Call_Finish(bResult);

			if (bResult)
				return true;
		}

		return false;
	}

	void OnUberchargeDeployed(const Perk perk, ERUberchargeDeployed hCallback)
	{
		this._onUberchargeDeployed.Add(perk, hCallback);
	}

	void UberchargeDeployed(const int client, const int iTarget)
	{
		int mask = this._onUberchargeDeployed.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onUberchargeDeployed.callbacks[i]);
			Call_PushCell(client);
			Call_PushCell(iTarget);
			Call_Finish();
		}
	}

	void OnResupply(const Perk perk, ERPlayer hCallback, const SubscriptionType eSubType=SubscriptionType_Roller)
	{
		this._onResupply.Add(perk, hCallback, eSubType);
	}

	void Resupply(const int client)
	{
		int mask = this._onResupply.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onResupply.callbacks[i]);
			Call_PushCell(client);
			Call_Finish();
		}
	}

	void OnVoice(const Perk perk, ERPlayer hCallback)
	{
		this._onVoice.Add(perk, hCallback);
	}

	void Voice(const int client)
	{
		int mask = this._onVoice.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onVoice.callbacks[i]);
			Call_PushCell(client);
			Call_Finish();
		}
	}

	void OnSound(const Perk perk, ERSound hCallback)
	{
		this._onSound.Add(perk, hCallback);
	}

	bool Sound(const int client, const char[] sClassname)
	{
		bool bAllow = true;
		int mask = this._onSound.masks[client];
		for (int i = 0; mask; ++i, mask >>>= 1)
		{
			if (!(mask & 1))
				continue;
			Call_StartFunction(INVALID_HANDLE, this._onSound.callbacks[i]);
			Call_PushCell(client);
			Call_PushString(sClassname);

			bool bResult = true;
			Call_Finish(bResult);

			bAllow &= bResult;
		}

		return bAllow;
	}
}

EventRegistrar Events;
