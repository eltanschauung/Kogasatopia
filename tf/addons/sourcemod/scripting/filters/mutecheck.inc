#define MUTECHECK_VERSION "1.9.3"

char g_MuteCheckTag[20];
ConVar g_MuteCheckTagCvar = null;

static bool g_MuteCheckMuted[MAXPLAYERS + 1][MAXPLAYERS + 1];
static bool g_MuteCheckRefreshPending[MAXPLAYERS + 1];
static int g_MuteCheckSlotGeneration[MAXPLAYERS + 1];
static int g_MuteCheckMaskGeneration[MAXPLAYERS + 1];
static int g_MuteCheckGeneration;

static bool MuteCheck_IsHumanConnected(int client)
{
    return client > 0
        && client <= MaxClients
        && IsClientConnected(client)
        && !IsFakeClient(client);
}

static void MuteCheck_RefreshListener(int listener, int maskGeneration)
{
    for (int target = 1; target <= MaxClients; target++)
    {
        g_MuteCheckMuted[listener][target] = target != listener
            && g_MuteCheckSlotGeneration[target] <= maskGeneration
            && MuteCheck_IsHumanConnected(target)
            && IsClientMuted(listener, target);
    }
}

void MuteCheck_ResetClient(int client)
{
    g_MuteCheckRefreshPending[client] = false;
    g_MuteCheckSlotGeneration[client] = ++g_MuteCheckGeneration;
    for (int other = 1; other <= MaxClients; other++)
    {
        g_MuteCheckMuted[client][other] = false;
        g_MuteCheckMuted[other][client] = false;
    }
}

public void MuteCheck_RefreshAfterMask(int serial)
{
    int listener = GetClientFromSerial(serial);
    if (!MuteCheck_IsHumanConnected(listener))
    {
        return;
    }

    g_MuteCheckRefreshPending[listener] = false;
    MuteCheck_RefreshListener(listener, g_MuteCheckMaskGeneration[listener]);
}

public Action MuteCheck_OnVoiceMask(int listener, const char[] command, int args)
{
    // TF2 sends vban for both mute and unmute. SDKTools reads the mask in its
    // ClientCommand post hook, so read the resulting state on the next frame.
    if (args > 0 && MuteCheck_IsHumanConnected(listener))
    {
        g_MuteCheckMaskGeneration[listener] = g_MuteCheckGeneration;
        if (!g_MuteCheckRefreshPending[listener])
        {
            g_MuteCheckRefreshPending[listener] = true;
            RequestFrame(MuteCheck_RefreshAfterMask, GetClientSerial(listener));
        }
    }
    return Plugin_Continue;
}

bool MuteCheck_HasMuted(int listener, int target)
{
    return listener > 0 && listener <= MaxClients
        && target > 0 && target <= MaxClients
        && g_MuteCheckMuted[listener][target];
}

void MuteCheck_Initialize()
{
    g_MuteCheckTagCvar = CreateConVar(
        "sm_mutecheck_tag",
        "[SM]",
        "Tag to be prepended to MuteCheck replies"
    );
    CreateConVar(
        "sm_mutecheck_version",
        MUTECHECK_VERSION,
        "MuteCheck Version",
        FCVAR_DONTRECORD | FCVAR_NOTIFY
    );
    RegAdminCmd(
        "sm_mutecheck",
        MuteCheck_Command,
        0,
        "Determine if anyone has muted a specific player and who"
    );

    g_MuteCheckTagCvar.GetString(g_MuteCheckTag, sizeof(g_MuteCheckTag));
    g_MuteCheckTagCvar.AddChangeHook(MuteCheck_OnTagChanged);
    AddCommandListener(MuteCheck_OnVoiceMask, "vban");

    // A plugin reload can happen after connected clients sent their masks.
    for (int listener = 1; listener <= MaxClients; listener++)
    {
        if (MuteCheck_IsHumanConnected(listener))
        {
            MuteCheck_RefreshListener(listener, g_MuteCheckGeneration);
        }
    }
}

public void MuteCheck_OnTagChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    convar.GetString(g_MuteCheckTag, sizeof(g_MuteCheckTag));
}

static bool MuteCheck_IsHumanInGame(int client)
{
    return client > 0
        && client <= MaxClients
        && IsClientInGame(client)
        && !IsFakeClient(client);
}

// The caller supplies a snapshot of in-game humans. Avoid repeating native
// validity checks on each listener/target pair for the once-a-second sweep.
bool MuteCheck_HasAnyMuted(int listener, const int[] humans, int count)
{
    for (int i = 0; i < count; i++)
        if (g_MuteCheckMuted[listener][humans[i]]) return true;
    return false;
}

int MuteCheck_CountMutedClients(int listener)
{
    if (!MuteCheck_IsHumanInGame(listener))
    {
        return 0;
    }

    int count = 0;
    for (int target = 1; target <= MaxClients; target++)
    {
        if (target != listener
            && MuteCheck_IsHumanInGame(target)
            && MuteCheck_HasMuted(listener, target))
        {
            count++;
        }
    }
    return count;
}

public any Native_MuteCheck_GetMutedClientCount(Handle plugin, int numParams)
{
    return MuteCheck_CountMutedClients(GetNativeCell(1));
}

static void MuteCheck_AppendClientName(char[] buffer, int maxLength, int client)
{
    char name[MAX_NAME_LENGTH];
    GetClientName(client, name, sizeof(name));

    if (buffer[0] != 0)
    {
        StrCat(buffer, maxLength, ", ");
    }
    StrCat(buffer, maxLength, name);
}

static void MuteCheck_ReplyForTarget(int client, int target)
{
    char muteMessage[512];
    char unmuteMessage[512];
    int mutedCount = 0;
    int unmutedCount = 0;

    for (int listener = 1; listener <= MaxClients; listener++)
    {
        if (!MuteCheck_IsHumanInGame(listener))
        {
            continue;
        }

        if (MuteCheck_HasMuted(listener, target))
        {
            mutedCount++;
            MuteCheck_AppendClientName(muteMessage, sizeof(muteMessage), listener);
        }
        else
        {
            unmutedCount++;
            MuteCheck_AppendClientName(unmuteMessage, sizeof(unmuteMessage), listener);
        }
    }

    if (muteMessage[0] == 0)
    {
        ReplyToCommand(client, "%s %N is muted by nobody.", g_MuteCheckTag, target);
    }
    else
    {
        ReplyToCommand(client, "%s %N is muted by %s.", g_MuteCheckTag, target, muteMessage);
    }

    // muted / unmuted > 0.4; integer comparison also handles zero unmuted clients.
    if (mutedCount * 5 <= unmutedCount * 2)
    {
        return;
    }

    if (unmuteMessage[0] == 0)
    {
        ReplyToCommand(client, "%s %N is not muted by nobody.", g_MuteCheckTag, target);
    }
    else
    {
        ReplyToCommand(client, "%s %N is not muted by %s.", g_MuteCheckTag, target, unmuteMessage);
    }
}

public Action MuteCheck_Command(int client, int args)
{
    if (args != 0 && args != 1)
    {
        ReplyToCommand(
            client,
            "%s Usage: sm_mutecheck to check yourself or sm_mutecheck [target] to check a target",
            g_MuteCheckTag
        );
        return Plugin_Handled;
    }

    if (args == 0)
    {
        if (client == 0)
        {
            ReplyToCommand(client, "%s Use sm_mutecheck [target] from the console.", g_MuteCheckTag);
            return Plugin_Handled;
        }

        MuteCheck_ReplyForTarget(client, client);
        return Plugin_Handled;
    }

    if (!CheckCommandAccess(client, "sm_mutecheck_override", ADMFLAG_GENERIC))
    {
        ReplyToCommand(client, "%s Usage: sm_mutecheck", g_MuteCheckTag);
        return Plugin_Handled;
    }

    char targetArgument[MAX_NAME_LENGTH];
    GetCmdArg(1, targetArgument, sizeof(targetArgument));

    int targets[MAXPLAYERS];
    char targetName[MAX_NAME_LENGTH];
    bool targetNameIsMl;
    int total = ProcessTargetString(
        targetArgument,
        client,
        targets,
        sizeof(targets),
        COMMAND_FILTER_NO_IMMUNITY | COMMAND_FILTER_NO_BOTS,
        targetName,
        sizeof(targetName),
        targetNameIsMl
    );
    if (total < 1)
    {
        ReplyToTargetError(client, total);
        return Plugin_Handled;
    }

    for (int i = 0; i < total; i++)
    {
        MuteCheck_ReplyForTarget(client, targets[i]);
    }
    return Plugin_Handled;
}
