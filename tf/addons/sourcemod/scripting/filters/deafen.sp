// Admin deafening is separate from sm_filters_mute_deafen's automatic state.
Handle g_hCookiePermanentDeafen;
bool g_bAdminDeafened[MAXPLAYERS + 1];
bool g_bPermanentlyDeafened[MAXPLAYERS + 1];

void FiltersDeafen_Initialize()
{
    g_hCookiePermanentDeafen = RegClientCookie(
        "permamute-deafen", "Permanent incoming player voice restriction", CookieAccess_Protected);

    RegAdminCmd("sm_deafen", Command_Deafen, ADMFLAG_CHAT,
        "sm_deafen <player> - Removes a player's ability to hear other players' voice.");
    RegAdminCmd("sm_undeafen", Command_Undeafen, ADMFLAG_CHAT,
        "sm_undeafen <player> - Restores a player's ability to hear other players' voice.");
    RegAdminCmd("sm_pdeafen", Command_PDeafen, ADMFLAG_CHAT,
        "sm_pdeafen <player> - Permanently removes a player's ability to hear other players' voice.");
    RegAdminCmd("sm_pundeafen", Command_PUndeafen, ADMFLAG_CHAT,
        "sm_pundeafen <player> - Removes a player's permanent incoming voice restriction.");
}

void FiltersDeafen_ResetClient(int client)
{
    g_bAdminDeafened[client] = false;
    g_bPermanentlyDeafened[client] = false;
}

void FiltersDeafen_LoadCookie(int client)
{
    if (!Filters_IsRealClientInGame(client) || !AreClientCookiesCached(client))
    {
        return;
    }

    char value[8];
    GetClientCookie(client, g_hCookiePermanentDeafen, value, sizeof(value));
    g_bPermanentlyDeafened[client] = StrEqual(value, "1");
}

bool FiltersDeafen_IsClientDeafened(int client)
{
    return g_bAdminDeafened[client] || g_bPermanentlyDeafened[client] || Uncle_Restricted(client);
}

static bool FiltersDeafen_SetState(int target, bool deafened, bool permanent)
{
    if (!Filters_IsRealClientInGame(target))
    {
        return false;
    }

    if (permanent)
    {
        // Never overwrite a pending cookie load or claim persistence for bots.
        if (!AreClientCookiesCached(target))
        {
            return false;
        }

        SetClientCookie(target, g_hCookiePermanentDeafen, deafened ? "1" : "0");
        g_bPermanentlyDeafened[target] = deafened;
        // Permanent commands supersede any temporary administrative restriction.
        g_bAdminDeafened[target] = false;
    }
    else
    {
        if (!deafened && g_bPermanentlyDeafened[target])
        {
            return false;
        }

        g_bAdminDeafened[target] = deafened;
    }

    return true;
}

static void FiltersDeafen_ShowActivity(
    int client, const char[] prefix, const char[] action, const char[] targetName, bool targetIsPhrase)
{
    if (targetIsPhrase)
    {
        ShowActivity2(client, prefix, "%s %t.", action, targetName);
    }
    else
    {
        ShowActivity2(client, prefix, "%s %s.", action, targetName);
    }
}

// Bypass group parsing for recovery, retaining SourceMod admin immunity.
// Only remove the temporary flag. The voice matrix still applies all other gates.
static Action FiltersDeafen_RecoverAll(int client)
{
    int cleared, immune, remaining, eligible;
    for (int target = 1; target <= MaxClients; target++)
    {
        if (!Filters_IsRealClientInGame(target)) continue;
        if (client != 0 && !CanUserTarget(client, target))
        {
            immune++;
            continue;
        }
        eligible++;
        if (g_bAdminDeafened[target])
        {
            g_bAdminDeafened[target] = false;
            cleared++;
            LogAction(client, target, "\"%L\" cleared temporary deafen for \"%L\"", client, target);
        }
        if (FiltersDeafen_IsClientDeafened(target) || g_MuteDeafened[target]) remaining++;
    }

    // Reconcile tracked overrides even on a repeated recovery request.
    Filters_UpdateVoiceOverrides();
    LogAction(client, -1, "\"%L\" sm_undeafen @all: eligible=%d cleared=%d still_deafened=%d immune=%d",
        client, eligible, cleared, remaining, immune);
    ReplyToCommand(client, "[SM] Checked %d players. Cleared %d temporary deafens. Still deafened: %d. Immune: %d.",
        eligible, cleared, remaining, immune);
    if (cleared > 0)
        ShowActivity2(client, "[SM] ", "Cleared %d temporary voice restrictions.", cleared);
    return Plugin_Handled;
}

static Action FiltersDeafen_Command(
    int client, int args, const char[] command, bool deafened, bool permanent)
{
    char prefix[16];
    strcopy(prefix, sizeof(prefix), permanent ? "[PERMAMUTE] " : "[SM] ");

    if (args < 1)
    {
        LogAction(client, -1, "\"%L\" %s failed: missing target", client, command);
        ReplyToCommand(client, "%sUsage: %s <player>", prefix, command);
        return Plugin_Handled;
    }

    char argument[64];
    GetCmdArg(1, argument, sizeof(argument));
    LogAction(client, -1, "\"%L\" requested %s target=\"%s\"", client, command, argument);
    if (!permanent && !deafened && StrEqual(argument, "@all", false))
        return FiltersDeafen_RecoverAll(client);

    char targetName[MAX_TARGET_LENGTH];
    int targets[MAXPLAYERS];
    bool targetIsPhrase;
    int targetCount = ProcessTargetString(
        argument, client, targets, sizeof(targets), COMMAND_FILTER_NO_BOTS,
        targetName, sizeof(targetName), targetIsPhrase);
    if (targetCount <= 0)
    {
        LogAction(client, -1, "\"%L\" %s target resolution failed: code=%d", client, command, targetCount);
        ReplyToTargetError(client, targetCount);
        return Plugin_Handled;
    }

    char action[32];
    if (permanent)
    {
        strcopy(action, sizeof(action), deafened ? "Permanently Deafened" : "Permanently Undeafened");
    }
    else
    {
        strcopy(action, sizeof(action), deafened ? "Deafened" : "Undeafened");
    }

    bool applied[MAXPLAYERS];
    int appliedCount;
    for (int i = 0; i < targetCount; i++)
    {
        int target = targets[i];
        if (permanent && !AreClientCookiesCached(target))
        {
            LogAction(client, target, "%s skipped %L: cookies pending", command, target);
            ReplyToCommand(client, "%sCookie data for %N is not ready; please try again.", prefix, target);
            continue;
        }
        if (!permanent && !deafened && g_bPermanentlyDeafened[target])
        {
            LogAction(client, target, "%s skipped %L: permanent deafen", command, target);
            ReplyToCommand(client, "%s%N is permanently deafened; use sm_pundeafen.", prefix, target);
            continue;
        }

        if (FiltersDeafen_SetState(target, deafened, permanent))
        {
            applied[i] = true;
            appliedCount++;
            LogAction(client, target, "\"%L\" %s \"%L\"", client, action, target);
        }
        else
        {
            LogAction(client, target, "%s failed for slot %d: state change rejected", command, target);
            ReplyToCommand(client, "[SM] %s failed for slot %d.", command, target);
        }
    }

    if (appliedCount == 0)
    {
        return Plugin_Handled;
    }

    // One matrix refresh for a multi-target command, retaining every other gate.
    Filters_UpdateVoiceOverrides();
    if (appliedCount == targetCount)
    {
        FiltersDeafen_ShowActivity(client, prefix, action, targetName, targetIsPhrase);
    }
    else
    {
        // Do not claim an entire target group was changed when some were skipped.
        for (int i = 0; i < targetCount; i++)
        {
            if (!applied[i]) continue;
            GetClientName(targets[i], targetName, sizeof(targetName));
            FiltersDeafen_ShowActivity(client, prefix, action, targetName, false);
        }
    }

    return Plugin_Handled;
}

public Action Command_Deafen(int client, int args)
{
    return FiltersDeafen_Command(client, args, "sm_deafen", true, false);
}

public Action Command_Undeafen(int client, int args)
{
    return FiltersDeafen_Command(client, args, "sm_undeafen", false, false);
}

public Action Command_PDeafen(int client, int args)
{
    return FiltersDeafen_Command(client, args, "sm_pdeafen", true, true);
}

public Action Command_PUndeafen(int client, int args)
{
    return FiltersDeafen_Command(client, args, "sm_pundeafen", false, true);
}
