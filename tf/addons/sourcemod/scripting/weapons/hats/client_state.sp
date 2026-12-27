public Action Command_Hats(int client, int args)
{
	if (!Client_IsInGame(client))
	{
		return Plugin_Handled;
	}

	if (!HasEnabledHats())
	{
		ReplyToCommand(client, "[Hats] No hats are available right now.");
		return Plugin_Handled;
	}

	if (!WeaponsCommands_TryShowHatsPage(client))
	{
		ShowHatMenu(client);
	}
	return Plugin_Handled;
}

int CustomHats_OnGiveNamedItemPost(int client)
{
	if (!Client_IsInGame(client) || g_bHatApplyPending[client])
	{
		return 0;
	}
	if (!g_bHatStateLoaded[client] && AreClientCookiesCached(client))
	{
		LoadHatStateCookie(client);
		g_bHatStateLoaded[client] = true;
	}
	if (!HasEnabledHats())
	{
		return 0;
	}
	if (!HasClientEnabledHats(client))
	{
		return 0;
	}

	g_bHatApplyPending[client] = true;
	return 0;
}

void CustomHats_OnInventoryApplied(int client)
{
	if (!g_bHatStateLoaded[client] && AreClientCookiesCached(client))
	{
		LoadHatStateCookie(client);
		g_bHatStateLoaded[client] = true;
	}
	if (TF2_GetPlayerClass(client) == TFClass_Unknown)
	{
		g_bHatApplyPending[client] = false;
		SchedulePostInventoryRefresh(client);
		return;
	}
	// TF2 can still be retiring its old wearables inside the inventory
	// event. Test the final entities in the bounded frame callback, never
	// here on a transient state that can go stale before the next frame.
	bool check = g_bHatApplyPending[client] || (HasEnabledHats() && HasClientEnabledHats(client));
	g_bHatApplyPending[client] = false;
	if (check) WeaponsVisual_QueueHats(client);
	SchedulePostInventoryRefresh(client);
}

static void SchedulePostInventoryRefresh(int client)
{
	if (!HasEnabledHats() || !HasClientEnabledHats(client))
	{
		return;
	}
	g_iPostInventoryRetry[client] = 0;
	g_iPostInventoryUserId[client] = GetClientUserId(client);
	if (g_hPostInventoryTimer[client] != INVALID_HANDLE)
	{
		delete g_hPostInventoryTimer[client];
		g_hPostInventoryTimer[client] = INVALID_HANDLE;
	}
	g_hPostInventoryTimer[client] = CreateTimer(HAT_POSTINVENTORY_DELAY, Timer_PostInventoryRefresh, client);
}

public Action Timer_PostInventoryRefresh(Handle timer, any client)
{
	int index = view_as<int>(client);
	if (index <= 0 || index > MaxClients)
	{
		return Plugin_Stop;
	}
	g_hPostInventoryTimer[index] = INVALID_HANDLE;
	if (!Client_IsInGame(index))
	{
		return Plugin_Stop;
	}
	if (g_iPostInventoryUserId[index] != GetClientUserId(index))
	{
		return Plugin_Stop;
	}
	if (!g_bHatStateLoaded[index] && !AreClientCookiesCached(index))
	{
		return Plugin_Stop;
	}
	if (TF2_GetPlayerClass(index) == TFClass_Unknown)
	{
		if (g_iPostInventoryRetry[index] < HAT_POSTINVENTORY_MAX_RETRIES)
		{
			g_iPostInventoryRetry[index]++;
			g_hPostInventoryTimer[index] = CreateTimer(HAT_POSTINVENTORY_DELAY, Timer_PostInventoryRefresh, index);
		}
		return Plugin_Stop;
	}
	g_iPostInventoryRetry[index] = 0;
	// The fallback already tests both missing and unexpected wearables.
	// A second scan could ignore a newly disabled slot and leave it behind.
	if (!CookieMatchesEquippedHats(index))
	{
		WeaponsVisual_QueueHats(index);
	}
	return Plugin_Stop;
}

void ResetClientHatSelections(int client)
{
	for (int i = 0; i < MAX_HATS; i++)
	{
		g_bHatEnabled[client][i] = false;
		g_iHatPaintChoice[client][i] = 0;
	}
	for (int i = 0; i < g_iHatCount; i++)
	{
		g_iHatPaintChoice[client][i] = ClampPaintIndex(g_Hats[i].defaultPaint);
	}
	RecalculateClientEnabledHatCount(client);
}

void RecalculateClientEnabledHatCount(int client)
{
	if (client <= 0 || client > MaxClients)
	{
		return;
	}
	int count = 0;
	for (int i = 0; i < g_iHatCount; i++)
	{
		if (IsHatEquippedForClient(client, i))
		{
			count++;
		}
	}
	g_iClientEnabledHatCount[client] = count;
}

void RecalculateAllClientEnabledHatCounts()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		RecalculateClientEnabledHatCount(i);
	}
}

bool NormalizeClientHatSlots(int client)
{
	bool changed = false;
	for (int i = 0; i < g_iHatCount; i++)
	{
		if (!g_bHatEnabled[client][i])
		{
			continue;
		}
		for (int j = 0; j < i; j++)
		{
			if (g_bHatEnabled[client][j]
				&& CustomHats_FindSharedSlot(i, j) >= 0)
			{
				g_bHatEnabled[client][i] = false;
				RemoveHatIndex(client, i);
				changed = true;
				break;
			}
		}
	}
	RecalculateClientEnabledHatCount(client);
	return changed;
}

void SetClientHatEnabled(int client, int hatIndex, bool enabled, bool announceConflicts = false)
{
	if (client <= 0 || client > MaxClients)
	{
		return;
	}
	if (!IsHatIndexValid(hatIndex))
	{
		return;
	}
	if (enabled)
	{
		for (int i = 0; i < g_iHatCount; i++)
		{
			if (i == hatIndex || !g_bHatEnabled[client][i])
			{
				continue;
			}
			int sharedSlot = CustomHats_FindSharedSlot(i, hatIndex);
			if (sharedSlot < 0) continue;

			g_bHatEnabled[client][i] = false;
			RemoveHatIndex(client, i);
			if (announceConflicts && Client_IsInGame(client))
			{
				char color[32];
				GetHatChatColorForClientTeam(client, i, color, sizeof(color));
				CPrintToChat(client,
					"{gold}[CustomHats]{default} {%s}%s{default} was uneqipped due to sharing slot '%s'.",
					color, g_Hats[i].name, g_szHatSlots[i][sharedSlot]);
			}
		}
	}
	if (g_bHatEnabled[client][hatIndex] == enabled)
	{
		RecalculateClientEnabledHatCount(client);
		return;
	}
	g_bHatEnabled[client][hatIndex] = enabled;
	RecalculateClientEnabledHatCount(client);
}

bool HasClientEnabledHats(int client)
{
	if (client <= 0 || client > MaxClients)
	{
		return false;
	}
	return g_iClientEnabledHatCount[client] > 0;
}

bool TryParseNonNegativeInt(const char[] text, int &value)
{
	if (!text[0])
	{
		return false;
	}
	value = StringToInt(text);
	if (value == 0 && !StrEqual(text, "0"))
	{
		return false;
	}
	return value >= 0;
}

void UpdateHatForClient(int client)
{
	int profile = KogasaPerfBegin();
	CustomHats_UpdateProfiled(client);
	WeaponsPerf_EndClient(profile, "CustomHats/refresh", client);
}

void CustomHats_UpdateProfiled(int client)
{
	if (!HasEnabledHats() || !HasClientEnabledHats(client))
	{
		RemoveHat(client, -1);
		return;
	}

	if (GetClientTeam(client) <= 1)
	{
		RemoveHat(client, -1);
		return;
	}

	TFClassType playerClass = TF2_GetPlayerClass(client);
	if (playerClass == TFClass_Unknown)
	{
		return;
	}
	int classIndex = view_as<int>(playerClass);
	for (int i = 0; i < g_iHatCount; i++)
	{
		bool enabled = IsHatEquippedForClient(client, i)
			&& CanClientUseHatForClass(client, i, playerClass);
		if (!enabled)
		{
			if (g_iHatRef[client][i] != INVALID_ENT_REFERENCE || g_iHideHatRef[client][i] != INVALID_ENT_REFERENCE)
				RemoveHatIndex(client, i);
			continue;
		}

		bool hatValid = CustomHats_HasValidEntRef(g_iHatRef[client][i]);
		bool hideValid = CustomHats_HasValidEntRef(g_iHideHatRef[client][i]);
		bool shouldHaveHide = (GetHideDefIndexForClass(i, classIndex) > 0);
		if (hatValid && g_iHatEquippedClass[client][i] == classIndex
			&& CustomHats_VariantMatchesWearable(EntRefToEntIndex(g_iHatRef[client][i]), i, classIndex)
			&& ((shouldHaveHide && hideValid) || (!shouldHaveHide && !hideValid)))
		{
			CustomHats_AttachParticle(client, EntRefToEntIndex(g_iHatRef[client][i]), i);
			continue;
		}

		EquipHat(client, i);
	}
}

bool CustomHats_HasValidEntRef(int entRef)
{
	int ent = EntRefToEntIndex(entRef);
	return ent != INVALID_ENT_REFERENCE;
}

static bool CookieMatchesEquippedHats(int client)
{
	if (client <= 0 || client > MaxClients)
	{
		return true;
	}
	if (!g_bHatStateLoaded[client])
	{
		return false;
	}

	TFClassType playerClass = TF2_GetPlayerClass(client);
	if (playerClass == TFClass_Unknown)
	{
		return false;
	}
	int classIndex = view_as<int>(playerClass);
	for (int i = 0; i < g_iHatCount; i++)
	{
		bool enabled = IsHatEquippedForClient(client, i)
			&& CanClientUseHatForClass(client, i, playerClass);
		bool hatValid = CustomHats_HasValidEntRef(g_iHatRef[client][i]);
		bool hideValid = CustomHats_HasValidEntRef(g_iHideHatRef[client][i]);
		bool shouldHaveHide = enabled && (GetHideDefIndexForClass(i, classIndex) > 0);

		if (enabled && !hatValid)
		{
			return false;
		}
		if (!enabled && hatValid)
		{
			return false;
		}
		if (shouldHaveHide && !hideValid)
		{
			return false;
		}
		if (!shouldHaveHide && hideValid)
		{
			return false;
		}
	}

	return true;
}

