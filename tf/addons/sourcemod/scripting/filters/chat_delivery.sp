bool Filters_ShouldReceiveChat(int receiver, int sender)
{
    if (receiver <= 0 || !IsClientInGame(receiver) || Uncle_Restricted(receiver))
    {
        return false;
    }



    if (!Filters_RedlistEnabled())
    {
        return true;
    }

    if (!g_PlayerState[receiver].isredlisted)
    {
        return true;
    }

    return (sender > 0 && sender <= MaxClients && g_PlayerState[sender].isredlisted);
}

void Filters_PrintToChatAll(const char[] message, bool skipArchivedMuted = false, bool serverAuthored = false)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!Filters_ShouldReceiveChat(i, 0))
        {
            continue;
        }
        if (skipArchivedMuted && Filters_HasMutedArchivedSpeakers(i))
        {
            continue;
        }
        // MoreColors defaults to the recipient as author. Robot chat has no player sender.
        if (serverAuthored)
        {
            Filters_PrintRecreatedChat(i, 0, message);
        }
        else
        {
            CPrintToChat(i, "%s", message);
        }
    }
}

static void Filters_PrintRecreatedChat(int receiver, int sender, const char[] message)
{

    char rendered[MAX_BUFFER_LENGTH];
    FormatEx(rendered, sizeof(rendered), "\x01%s", message);

    if (sender > 0 && sender <= MaxClients && IsClientInGame(sender))
    {
        switch (GetClientTeam(sender))
        {
            case 2: ReplaceString(rendered, sizeof(rendered), "{teamcolor}", "{red}", false);
            case 3: ReplaceString(rendered, sizeof(rendered), "{teamcolor}", "{blue}", false);
            default: ReplaceString(rendered, sizeof(rendered), "{teamcolor}", "{gray}", false);
        }
    }
    else
    {
        ReplaceString(rendered, sizeof(rendered), "{teamcolor}", "{gray}", false);
    }

    CReplaceColorCodes(rendered);

    char output[MAX_MESSAGE_LENGTH];
    strcopy(output, sizeof(output), rendered);

    UserMsg sayText2 = GetUserMessageId("SayText2");
    if (sayText2 == INVALID_MESSAGE_ID)
    {
        PrintToChat(receiver, "%s", output);
        return;
    }

    Handle buffer = StartMessageOne(
        "SayText2",
        receiver,
        USERMSG_RELIABLE | USERMSG_BLOCKHOOKS);

    if (GetFeatureStatus(FeatureType_Native, "GetUserMessageType") == FeatureStatus_Available
        && GetUserMessageType() == UM_Protobuf)
    {
        PbSetInt(buffer, "ent_idx", 0);
        PbSetBool(buffer, "chat", true);
        PbSetString(buffer, "msg_name", output);
        PbAddString(buffer, "params", "");
        PbAddString(buffer, "params", "");
        PbAddString(buffer, "params", "");
        PbAddString(buffer, "params", "");
    }
    else
    {
        BfWriteByte(buffer, 0);
        BfWriteByte(buffer, true);
        BfWriteString(buffer, output);
    }

    EndMessage();
}

bool Filters_HidesMutedSender(int receiver, int sender)
{
    return g_bMuteMode[receiver]
        && MuteCheck_HasMuted(receiver, sender)
        && Filters_GetAdminsDbLevel(receiver) >= FILTERS_MUTE_MODE_MIN_LEVEL;
}

void Filters_SendChatToReceiver(int receiver, int sender, const char[] message, const char[] senderMessage = "")
{
    if (receiver <= 0 || !IsClientInGame(receiver) || Uncle_Restricted(receiver))
    {
        return;
    }
    // Sender is routing context only. Keep the existing rendered chat payload.
    if (Filters_HidesMutedSender(receiver, sender))
    {
        return;
    }

    if (Filters_HasMutedArchivedSpeakers(receiver) && Filters_IsConnectedParseeClient(sender))
    {
        return;
    }

    char renderedMessage[MAX_MESSAGE_LENGTH];
    Filters_DisguiseMessageForReceiver(
        receiver,
        sender,
        receiver == sender && senderMessage[0] ? senderMessage : message,
        renderedMessage,
        sizeof(renderedMessage));

    if (Filters_RedlistEnabled()
        && sender > 0
        && sender <= MaxClients
        && g_PlayerState[sender].isredlisted
        && !g_PlayerState[receiver].isredlisted)
    {
        if (g_PlayerState[receiver].isWhitelisted && Filters_PChatEnabled())
        {
            char fakeMessage[MAX_MESSAGE_LENGTH];
            FormatEx(fakeMessage, sizeof(fakeMessage), "{axis}[Fake] %s", renderedMessage);
            Filters_PrintRecreatedChat(receiver, sender, fakeMessage);
        }
        return;
    }

    Filters_PrintRecreatedChat(receiver, sender, renderedMessage);
}

static void Filters_PrintToChatAllEx(int sender, const char[] message, const char[] senderMessage = "")
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!Filters_ShouldReceiveChat(i, sender))
        {
            continue;
        }
        Filters_SendChatToReceiver(i, sender, message, senderMessage);
    }
}

void Filters_AssignVoiceGroup(int client)
{
    if (Filters_IsRealClientInGame(client) && g_iVoiceGroup[client] == 0)
    {
        g_iVoiceGroup[client] = GetRandomInt(1, 2);
    }
}

// The matrix tracks Filters' policy, not the current shared SDKTools value.
void Filters_EnsureVoiceBlock(int receiver, int sender)
{
    if (GetListenOverride(receiver, sender) != Listen_No)
    {
        SetListenOverride(receiver, sender, Listen_No);
    }
    g_VoiceBlocked[receiver][sender] = true;
}

// TeamChat resets every listener for this sender after the command listener runs.
public Action Filters_OnTeamTalkEnd(int client, const char[] command, int argc)
{
    if (Filters_IsRealClientInGame(client))
    {
        RequestFrame(Filters_RestoreSenderBlocks, GetClientSerial(client));
    }
    return Plugin_Continue;
}

public void Filters_RestoreSenderBlocks(int serial)
{
    int sender = GetClientFromSerial(serial);
    if (!Filters_IsRealClientInGame(sender)) return;

    for (int receiver = 1; receiver <= MaxClients; receiver++)
    {
        if (g_VoiceBlocked[receiver][sender] && IsClientInGame(receiver))
        {
            Filters_EnsureVoiceBlock(receiver, sender);
        }
    }
}

void Filters_UpdateVoiceOverrides()
{
    int filterMode = Filters_GetFilterMode();
    bool cordMode = filterMode != 0;
    bool redlistEnabled = Filters_RedlistEnabled();
    bool splitVoiceGroups = g_hFiltersAlltalk != null && g_hFiltersAlltalk.BoolValue;
    int clients[MAXPLAYERS], count;
    bool human[MAXPLAYERS + 1];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i)) continue;
        clients[count++] = i;
        human[i] = !IsFakeClient(i);
    }
    for (int i = 0; i < count; i++)
    {
        int sender = clients[i];
        bool senderBlacklisted = g_PlayerState[sender].isBlacklisted;
        for (int j = 0; j < count; j++)
        {
            int receiver = clients[j];
            if (receiver == sender)
            {
                continue;
            }

            bool shouldBlock = false;
            if (g_MuteDeafened[receiver] || FiltersDeafen_IsClientDeafened(receiver))
            {
                shouldBlock = true;
            }
            else if (redlistEnabled && g_PlayerState[receiver].isredlisted)
            {
                shouldBlock = !g_PlayerState[sender].isredlisted;
            }
            else if (cordMode)
            {
                bool receiverBlacklisted = g_PlayerState[receiver].isBlacklisted;
                bool receiverWhitelisted = g_PlayerState[receiver].isWhitelisted;
                if (receiverBlacklisted)
                {
                    shouldBlock = !senderBlacklisted && !(g_PlayerState[sender].isWhitelisted && filterMode == 1);
                }
                else
                {
                    shouldBlock = senderBlacklisted && !receiverWhitelisted;
                }
            }



            // This is an additional restriction, not an override of mutes or
            // quarantine rules. Block pending post-admin assignments as well.
            if (splitVoiceGroups && human[sender] && human[receiver]
                && (g_iVoiceGroup[receiver] == 0
                    || g_iVoiceGroup[receiver] != g_iVoiceGroup[sender]))
            {
                shouldBlock = true;
            }

            if (shouldBlock)
            {
                Filters_EnsureVoiceBlock(receiver, sender);
            }
            else if (g_VoiceBlocked[receiver][sender])
            {
                SetListenOverride(receiver, sender, Listen_Default);
                g_VoiceBlocked[receiver][sender] = false;
            }
        }
    }
}

void ApplyFiltersIfNeeded(char[] message, int maxlen, const ChatContext context)
{
    if (context.isFilterWhitelisted)
    {
        return;
    }

    FilterString(message, maxlen);
}

bool HandleCordModeBlacklistedChat(int client, const char[] message, const ChatContext context, bool teamChat)
{
    if (!context.isBlacklisted || !context.cordMode)
    {
        return false;
    }

    bool teamOnly = teamChat || (g_hFiltersTeamChat != null && g_hFiltersTeamChat.BoolValue);
    int senderTeam = GetClientTeam(client);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i != client && Filters_ShouldReceiveChat(i, client)
            && g_PlayerState[i].isBlacklisted && (!teamOnly || GetClientTeam(i) == senderTeam))
        {
            Filters_SendChatToReceiver(i, client, message);
        }
    }

    if (Filters_CordModeWhitelistedCanReceiveBlacklisted())
    {
        SendToWhitelistedAdminsBlacklisted(client, message, "fm1:");
    }
    Filters_PrintChatToServer(message, "x: ");
    return true;
}

bool HandleRestrictedMessage(int client, const char[] message, const ChatContext context)
{
    if (((context.hasBlacklistedTerm && !context.isWhitelisted) && !context.cordMode) || context.isGagged)
    {
        Filters_PrintChatToServer(message, "x: ");
        SendToWhitelistedAdmins(client, message, "x:");
        if (context.isBlacklistRateLimited)
        {
            Filters_LogChatMessage(client, message);
        }
        else if (context.isGagged)
        {
            Filters_RelayChatToServers(client, message);
        }
        return true;
    }

    return false;
}

bool HandleEnabledChat(int client, const char[] message, const ChatContext context, const char[] senderMessage = "")
{
    if (!context.pluginEnabled)
    {
        return false;
    }

    bool teamChatOnly = g_hFiltersTeamChat != null && g_hFiltersTeamChat.BoolValue;

    if (!context.cordMode)
    {
        if (context.isBlacklisted)
        {
            int senderTeam = GetClientTeam(client);
            char prefixed[256];
            bool prefixedReady = false;
            for (int i = 1; i <= MaxClients; i++)
            {
                if (!IsClientInGame(i) || !Filters_ShouldReceiveChat(i, client))
                {
                    continue;
                }

                if (!teamChatOnly)
                {
                    Filters_SendChatToReceiver(i, client, message, senderMessage);
                    continue;
                }

                if (GetClientTeam(i) == senderTeam)
                {
                    Filters_SendChatToReceiver(i, client, message, senderMessage);
                }
                else if (Filters_CanSeeEnemyTeamChat(i))
                {
                    if (!prefixedReady)
                    {
                        Format(prefixed, sizeof(prefixed), "t: %s", message);
                        prefixedReady = true;
                    }
                    Filters_SendChatToReceiver(i, client, prefixed);
                }
            }
        }
        else if (teamChatOnly)
        {
            CPrintToChatTeam(GetClientTeam(client), client, message, senderMessage);
        }
        else
        {
            Filters_PrintToChatAllEx(client, message, senderMessage);
        }
    }
    else
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i))
            {
                continue;
            }
            if (!Filters_ShouldReceiveChat(i, client))
            {
                continue;
            }
            if ((!g_PlayerState[i].isBlacklisted || (context.isWhitelisted && Filters_CordModeBlacklistedCanReceiveWhitelisted()))
                && (!teamChatOnly || GetClientTeam(i) == GetClientTeam(client)))
            {
                Filters_SendChatToReceiver(i, client, message, senderMessage);
            }
        }
    }

    Filters_PrintChatToServer(message);
    if (!teamChatOnly)
    {
        Filters_LogChatMessage(client, message);
    }
    return true;
}

void SendFallbackMessage(int client)
{
    char displayName[384];
    BuildChatDisplayName(client, displayName, sizeof(displayName));

    char output[256];
    Format(output, sizeof(output), "%s: {gold}nigger", displayName);
    Filters_PrintToChatAllEx(client, output);
    Filters_LogChatMessage(client, output);
}

public Action Command_WebSay(int client, int args)
{
    // Console-only intended, but allow any caller
    char raw[256];
    GetCmdArgString(raw, sizeof(raw));
    TrimString(raw);
    if (!raw[0] || GetConVarInt(g_hChatFrontend) < 1)
    {
        return Plugin_Handled;
    }
    char hash[32];
    char msgPart[256];
    int idx = BreakString(raw, hash, sizeof(hash));
    if (idx == -1)
    {
        strcopy(msgPart, sizeof(msgPart), hash);
        strcopy(hash, sizeof(hash), "web");
    }
    else
    {
        strcopy(msgPart, sizeof(msgPart), raw[idx]);
        if (!hash[0])
        {
            strcopy(hash, sizeof(hash), "web");
        }
    }
    TrimString(msgPart);
    if (!msgPart[0])
    {
        return Plugin_Handled;
    }

    char colorTag[32];
    if (!Filters_GetWebNameColor(hash, colorTag, sizeof(colorTag)))
    {
        strcopy(colorTag, sizeof(colorTag), "{gold}");
    }

    char label[96];
    Format(label, sizeof(label), "%s[%s]{default}", colorTag, hash);
    char out[256];
    Format(out, sizeof(out), "%s %s", label, msgPart);
    Filters_PrintToChatAll(out);
    Filters_LogDebug("sm_websay broadcast hash %s message %s", hash, msgPart);
    // Log web message
    if (g_bDbReady)
    {
        char sanitizedMsg[512];
        char escapedMsg[512];
        char escapedHash[64];
        Filters_SanitizeDbMessage(msgPart, sanitizedMsg, sizeof(sanitizedMsg));
        Db_Escape(g_hFiltersDb, sanitizedMsg, escapedMsg, sizeof(escapedMsg), "filters");
        Db_Escape(g_hFiltersDb, hash, escapedHash, sizeof(escapedHash), "filters");
        char escapedServerTag[FILTERS_CROSS_SERVER_TAG_MAX * 2];
        Filters_GetEscapedCrossServerTag(escapedServerTag, sizeof(escapedServerTag));
        char query[1024];
        Format(query, sizeof(query),
            "INSERT INTO whaletracker_chat (created_at, steamid, personaname, iphash, server_tag, message, alert) VALUES (%d, NULL, NULL, '%s', '%s', '%s', 1)",
            GetTime(), escapedHash, escapedServerTag, escapedMsg);
        g_hFiltersDb.Query(Filters_InsertChatCallback, query);
        Filters_QueueOutboxMessage(GetTime(), hash, "", msgPart, false, true);
    }
    else
    {
        Filters_LogDebug("DB not ready; unable to log sm_websay message");
    }
    return Plugin_Handled;
}

// Helper function to send message to whitelisted admins
void SendToWhitelistedAdmins(int sender, const char[] message, const char[] prefix = "")
{
    if (!Filters_PChatEnabled())
    {
        return;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == sender || !Filters_IsRealClientInGame(i))
            continue;

        if (Filters_GetAdminsDbLevel(i) >= 2)
        {
            if (prefix[0] != '\0')
            {
                char out[512];
                Format(out, sizeof(out), "%s %s", prefix, message);
                Filters_SendChatToReceiver(i, sender, out);
            }
            else
                Filters_SendChatToReceiver(i, sender, message);
        }
    }
}

void SendToWhitelistedAdminsBlacklisted(int sender, const char[] message, const char[] prefix = "")
{
    SendToWhitelistedAdmins(sender, message, prefix);
}
