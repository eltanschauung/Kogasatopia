void ConnectImmunityDatabase()
{
    Db_CancelTimer(g_hImmunityDbReconnectTimer);

    char configName[64];
    g_hDatabaseConfig.GetString(configName, sizeof(configName));
    TrimString(configName);
    if (!configName[0])
    {
        strcopy(configName, sizeof(configName), DB_DEFAULT_CONFIG);
    }

    if (!Db_CheckConfigOrLog("whalebalance", configName))
    {
        return;
    }

    Database.Connect(SQL_OnImmunityDatabaseConnected, configName);
}

static void ScheduleImmunityDatabaseReconnect(float delay = DB_RECONNECT_DELAY)
{
    ClassLimits_InvalidateImmunityDatabase();
    g_bImmunityDbReady = false;
    g_bVolunteerDbReady = false;
    if (g_hImmunityDbReconnectTimer == null)
    {
        g_hImmunityDbReconnectTimer = CreateTimer(delay, Timer_ReconnectImmunityDatabase, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

void WhaleBalance_RequestImmunityDatabaseReconnect()
{
    ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
}

public Action Timer_ReconnectImmunityDatabase(Handle timer, any data)
{
    g_hImmunityDbReconnectTimer = null;
    ConnectImmunityDatabase();
    return Plugin_Stop;
}

public void SQL_OnImmunityDatabaseConnected(Database db, const char[] error, any data)
{
    if (db == null)
    {
        LogError("[whalebalance] Immunity DB connection failed: %s", error);
        ScheduleImmunityDatabaseReconnect();
        return;
    }

    if (g_hImmunityDb != null)
    {
        delete g_hImmunityDb;
    }

    g_hImmunityDb = db;
    ClassLimits_InvalidateImmunityDatabase();
    g_bImmunityDbReady = false;
    g_bVolunteerDbReady = false;
    g_iPersistentVolunteerCount = 0;
    Db_CancelTimer(g_hImmunityDbReconnectTimer);

    if (!g_hImmunityDb.SetCharset("utf8mb4"))
    {
        LogError("[whalebalance] Failed to set utf8mb4 charset");
    }

    g_hImmunityDb.Query(SQL_OnImmunitySchemaReady,
        "CREATE TABLE IF NOT EXISTS autobalance_immunity ("
        ... "steamid64 VARCHAR(32) NOT NULL PRIMARY KEY, "
        ... "immune TINYINT(1) NOT NULL DEFAULT 1)", g_iClassLimitImmunityGeneration);
}

public void SQL_OnImmunitySchemaReady(Database db, DBResultSet results, const char[] error, any data)
{
    if (data != g_iClassLimitImmunityGeneration) return;
    if (error[0])
    {
        LogError("[whalebalance] Immunity schema creation failed: %s", error);
        if (Db_IsTransientError(error))
        {
            ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
        }
        return;
    }

    if (g_hPersistentImmunity != null)
    {
        g_hPersistentImmunity.Clear();
    }

    g_hImmunityDb.Query(SQL_OnPersistentImmunityLoaded,
        "SELECT steamid64 FROM autobalance_immunity WHERE immune != 0");

    ClassLimits_LoadPersistentImmunity(db);

    g_hImmunityDb.Query(SQL_OnVolunteerSchemaReady,
        "CREATE TABLE IF NOT EXISTS autobalance_volunteers ("
        ... "steamid64 VARCHAR(32) NOT NULL PRIMARY KEY, "
        ... "volunteer TINYINT(1) NOT NULL DEFAULT 1, "
        ... "volunteered_at BIGINT NOT NULL DEFAULT 0)");
}

public void SQL_OnPersistentImmunityLoaded(Database db, DBResultSet results, const char[] error, any data)
{
    if (error[0])
    {
        LogError("[whalebalance] Persistent immunity preload failed: %s", error);
        if (Db_IsTransientError(error))
        {
            ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
        }
        return;
    }

    if (g_hPersistentImmunity == null)
    {
        g_hPersistentImmunity = new StringMap();
    }
    else
    {
        g_hPersistentImmunity.Clear();
    }

    if (results != null)
    {
        char steamId[32];
        while (results.FetchRow())
        {
            results.FetchString(0, steamId, sizeof(steamId));
            TrimString(steamId);
            if (!steamId[0])
            {
                continue;
            }

            g_hPersistentImmunity.SetValue(steamId, 1, true);
        }
    }

    g_bImmunityDbReady = true;
}

public void SQL_OnVolunteerSchemaReady(Database db, DBResultSet results, const char[] error, any data)
{
    if (error[0])
    {
        LogError("[whalebalance] Volunteer schema creation failed: %s", error);
        if (Db_IsTransientError(error))
        {
            ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
        }
        return;
    }

    if (g_hVolunteers != null)
    {
        g_hVolunteers.Clear();
    }
    g_iPersistentVolunteerCount = 0;

    g_hImmunityDb.Query(SQL_OnVolunteerTimestampColumnChecked,
        "SELECT volunteered_at FROM autobalance_volunteers LIMIT 0");
}

public void SQL_OnVolunteerTimestampColumnChecked(Database db, DBResultSet results, const char[] error, any data)
{
    if (!error[0])
    {
        BackfillVolunteerTimestamps(db);
        return;
    }

    if (StrContains(error, "volunteered_at", false) == -1)
    {
        LogError("[whalebalance] Volunteer timestamp schema check failed: %s", error);
        if (Db_IsTransientError(error))
        {
            ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
        }
        return;
    }

    db.Query(SQL_OnVolunteerTimestampColumnAdded,
        "ALTER TABLE autobalance_volunteers "
        ... "ADD COLUMN volunteered_at BIGINT NOT NULL DEFAULT 0");
}

public void SQL_OnVolunteerTimestampColumnAdded(Database db, DBResultSet results, const char[] error, any data)
{
    if (error[0])
    {
        LogError("[whalebalance] Volunteer timestamp schema migration failed: %s", error);
        if (Db_IsTransientError(error))
        {
            ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
        }
        return;
    }

    BackfillVolunteerTimestamps(db);
}

static void BackfillVolunteerTimestamps(Database db)
{
    char query[256];
    FormatEx(query, sizeof(query),
        "UPDATE autobalance_volunteers SET volunteered_at = %d "
        ... "WHERE volunteer != 0 AND volunteered_at <= 0",
        VOLUNTEER_LEGACY_TIMESTAMP);
    db.Query(SQL_OnVolunteerTimestampsBackfilled, query);
}

public void SQL_OnVolunteerTimestampsBackfilled(Database db, DBResultSet results, const char[] error, any data)
{
    if (error[0])
    {
        LogError("[whalebalance] Volunteer timestamp backfill failed: %s", error);
        if (Db_IsTransientError(error))
        {
            ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
        }
        return;
    }

    db.Query(SQL_OnPersistentVolunteersLoaded,
        "SELECT steamid64, volunteered_at FROM autobalance_volunteers WHERE volunteer != 0");
}

public void SQL_OnPersistentVolunteersLoaded(Database db, DBResultSet results, const char[] error, any data)
{
    if (error[0])
    {
        LogError("[whalebalance] Persistent volunteer preload failed: %s", error);
        if (Db_IsTransientError(error))
        {
            ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
        }
        return;
    }

    if (g_hVolunteers == null)
    {
        g_hVolunteers = new StringMap();
    }
    else
    {
        g_hVolunteers.Clear();
    }
    g_iPersistentVolunteerCount = 0;

    if (results != null)
    {
        char steamId[32];
        while (results.FetchRow())
        {
            results.FetchString(0, steamId, sizeof(steamId));
            TrimString(steamId);
            if (!steamId[0])
            {
                continue;
            }

            int volunteeredAt = results.FetchInt(1);
            g_hVolunteers.SetValue(steamId, volunteeredAt, true);
            g_iPersistentVolunteerCount++;
        }
    }

    g_bVolunteerDbReady = true;
}

static void AB_EscapeSql(const char[] input, char[] output, int maxlen)
{
    output[0] = '\0';
    Db_Escape(g_hImmunityDb, input, output, maxlen, "whalebalance");
}

static void PrintVolunteerStatus(int client, bool enabled)
{
    if (enabled)
    {
        CPrintToChat(client,
            "{gold}[WhaleBalance]{default} You are now an autobalance volunteer. Remain a volunteer for >6 hours to receive bonus welfare checks. At %d+ kills, everyone is immune to autobalance and scrambles. ÜberCharge also prevents volunteer autobalance.",
            TEAM_BALANCE_PROTECTED_KILLSTREAK);
        return;
    }

    CPrintToChat(client,
        "{gold}[WhaleBalance]{default} You are no longer an autobalance volunteer.");
}

public Action Command_Volunteer(int client, int args)
{
    if (g_hImmunityDb == null || !g_bVolunteerDbReady)
    {
        ReplyToCommand(client, "[whalebalance] Persistent volunteer database is not ready.");
        return Plugin_Handled;
    }

    int target = client;
    bool targetChangedByAdmin = false;

    if (args >= 1)
    {
        if (client > 0 && !CheckCommandAccess(client, "sm_volunteer_target", ADMFLAG_GENERIC, true))
        {
            ReplyToCommand(client, "[whalebalance] Usage: sm_volunteer");
            return Plugin_Handled;
        }

        char targetArg[MAX_TARGET_LENGTH];
        GetCmdArgString(targetArg, sizeof(targetArg));
        TrimString(targetArg);

        target = FindTarget(client, targetArg, true, false);
        if (target <= 0)
        {
            return Plugin_Handled;
        }

        targetChangedByAdmin = (target != client);
    }

    if (target <= 0)
    {
        ReplyToCommand(client, "[whalebalance] Usage: sm_volunteer [client name/substring]");
        return Plugin_Handled;
    }

    if (!IsClientInGame(target) || IsFakeClient(target))
    {
        ReplyToCommand(client, "[whalebalance] Invalid volunteer target.");
        return Plugin_Handled;
    }

    bool wasVolunteer = IsClientVolunteer(target);

    char steamId[32];
    if (!Kogasa_GetClientSteamId64(target, steamId, sizeof(steamId), true))
    {
        ReplyToCommand(client, "[whalebalance] Failed to read SteamID64 for %N.", target);
        return Plugin_Handled;
    }

    char escapedSteam[64];
    AB_EscapeSql(steamId, escapedSteam, sizeof(escapedSteam));

    char query[256];
    int volunteeredAt = GetTime();
    if (wasVolunteer)
    {
        FormatEx(query, sizeof(query),
            "DELETE FROM autobalance_volunteers WHERE steamid64 = '%s'",
            escapedSteam);
    }
    else
    {
        FormatEx(query, sizeof(query),
            "REPLACE INTO autobalance_volunteers (steamid64, volunteer, volunteered_at) "
            ... "VALUES ('%s', 1, %d)",
            escapedSteam,
            volunteeredAt);
    }

    DataPack pack = new DataPack();
    pack.WriteCell((client > 0) ? GetClientUserId(client) : 0);
    pack.WriteCell(GetClientUserId(target));
    pack.WriteCell(wasVolunteer ? 1 : 0);
    pack.WriteCell(targetChangedByAdmin ? 1 : 0);
    pack.WriteCell(volunteeredAt);
    pack.WriteString(steamId);

    g_hImmunityDb.Query(SQL_OnPersistentVolunteerToggled, query, pack);
    return Plugin_Handled;
}

public Action Command_Volunteers(int client, int args)
{
    if (g_hImmunityDb == null || !g_bVolunteerDbReady)
    {
        ReplyToCommand(client, "[WhaleBalance] Volunteer database is not ready.");
        return Plugin_Handled;
    }

    g_hImmunityDb.Query(SQL_OnVolunteersListed,
        "SELECT steamid64, volunteered_at FROM autobalance_volunteers "
        ... "WHERE volunteer != 0 ORDER BY volunteered_at ASC, steamid64 ASC",
        client > 0 ? GetClientUserId(client) : 0);
    return Plugin_Handled;
}

public void SQL_OnVolunteersListed(Database db, DBResultSet results, const char[] error, any userId)
{
    int client = userId > 0 ? GetClientOfUserId(userId) : 0;
    if ((userId > 0 && (client <= 0 || !IsClientInGame(client)))
        || db == null || g_hImmunityDb == null || !db.IsSameConnection(g_hImmunityDb))
    {
        return;
    }

    if (error[0])
    {
        LogError("[whalebalance] Volunteer list failed: %s", error);
        ReplyToCommand(client, "[WhaleBalance] Could not load volunteers.");
        return;
    }

    if (client > 0)
        CPrintToChat(client, "{gold}[WhaleBalance]{default} Volunteers (oldest first):");
    else
        ReplyToCommand(client, "[WhaleBalance] Volunteers (oldest first):");

    int rank = 0;
    while (results != null && results.FetchRow())
    {
        char steamId[32], displayName[160], timestamp[48];
        results.FetchString(0, steamId, sizeof(steamId));
        int volunteeredAt = results.FetchInt(1);
        strcopy(displayName, sizeof(displayName), steamId);
        for (int candidate = 1; candidate <= MaxClients; candidate++)
        {
            if (!IsClientInGame(candidate) || IsFakeClient(candidate)) continue;
            char candidateSteamId[32];
            if (Kogasa_GetClientSteamId64(candidate, candidateSteamId, sizeof(candidateSteamId), true)
                && StrEqual(candidateSteamId, steamId))
            {
                GetClientName(candidate, displayName, sizeof(displayName));
                break;
            }
        }
        if (client > 0 && GetFeatureStatus(FeatureType_Native, "Filters_GetSteamIdChatName") == FeatureStatus_Available)
        {
            char renderedName[160];
            if (Filters_GetSteamIdChatName(steamId, displayName, renderedName, sizeof(renderedName))
                && renderedName[0])
            {
                strcopy(displayName, sizeof(displayName), renderedName);
            }
        }
        else if (client == 0
            && GetFeatureStatus(FeatureType_Native, "Filters_GetLastRecordedSteamName") == FeatureStatus_Available)
        {
            char storedName[128];
            if (Filters_GetLastRecordedSteamName(steamId, storedName, sizeof(storedName))
                && storedName[0])
            {
                strcopy(displayName, sizeof(displayName), storedName);
            }
        }
        if (volunteeredAt > 0)
            FormatTime(timestamp, sizeof(timestamp), "%Y-%m-%d %H:%M", volunteeredAt);
        else
            strcopy(timestamp, sizeof(timestamp), "unknown");

        rank++;
        if (client > 0)
            CPrintToChatEx(client, client, "{gold}%d. %s {gold}%s", rank, displayName, timestamp);
        else
            ReplyToCommand(client, "%d. %s %s", rank, displayName, timestamp);
    }

    if (rank == 0)
    {
        if (client > 0) CPrintToChat(client, "{gold}[WhaleBalance]{default} No volunteers yet.");
        else ReplyToCommand(client, "[WhaleBalance] No volunteers yet.");
    }
}

public void SQL_OnPersistentVolunteerToggled(Database db, DBResultSet results, const char[] error, any data)
{
    DataPack pack = view_as<DataPack>(data);
    pack.Reset();

    int actorUserId = pack.ReadCell();
    int targetUserId = pack.ReadCell();
    bool wasVolunteer = (pack.ReadCell() != 0);
    bool targetChangedByAdmin = (pack.ReadCell() != 0);
    int volunteeredAt = pack.ReadCell();
    char steamId[32];
    pack.ReadString(steamId, sizeof(steamId));
    delete pack;

    int actor = (actorUserId > 0) ? GetClientOfUserId(actorUserId) : 0;
    int target = GetClientOfUserId(targetUserId);
    bool nowVolunteer = !wasVolunteer;

    if (error[0])
    {
        if (actorUserId == 0 || (actor > 0 && IsClientInGame(actor)))
        {
            if (actor > 0 && IsClientInGame(actor))
            {
                PrintToChat(actor, "[Autobalance] Failed to toggle volunteer status.");
            }
            else
            {
                ReplyToCommand(actor, "[Autobalance] Failed to toggle volunteer status.");
            }
        }

        LogError("[whalebalance] Persistent volunteer toggle failed for %s: %s", steamId, error);
        if (Db_IsTransientError(error))
        {
            ScheduleImmunityDatabaseReconnect(DB_RECONNECT_FAST_DELAY);
        }
        return;
    }

    SetPersistentVolunteerCache(steamId, nowVolunteer, volunteeredAt);

    if (targetChangedByAdmin)
    {
        if (actorUserId == 0 || (actor > 0 && IsClientInGame(actor)))
        {
            if (target > 0 && IsClientInGame(target))
            {
                if (actor > 0 && IsClientInGame(actor))
                {
                    PrintToChat(actor,
                        nowVolunteer
                            ? "[Autobalance] %N is now an autobalance volunteer."
                            : "[Autobalance] %N is no longer an autobalance volunteer.",
                        target);
                }
                else
                {
                    ReplyToCommand(actor,
                        nowVolunteer
                            ? "[Autobalance] %N is now an autobalance volunteer."
                            : "[Autobalance] %N is no longer an autobalance volunteer.",
                        target);
                }
            }
            else
            {
                if (actor > 0 && IsClientInGame(actor))
                {
                    PrintToChat(actor,
                        nowVolunteer
                            ? "[Autobalance] Autobalance volunteer status applied."
                            : "[Autobalance] Autobalance volunteer status removed.");
                }
                else
                {
                    ReplyToCommand(actor,
                        nowVolunteer
                            ? "[Autobalance] Autobalance volunteer status applied."
                            : "[Autobalance] Autobalance volunteer status removed.");
                }
            }
        }

        if (target > 0 && IsClientInGame(target))
        {
            PrintVolunteerStatus(target, nowVolunteer);
        }

        if (actor > 0 && IsClientInGame(actor) && target > 0 && IsClientInGame(target))
        {
            LogBalance(
                nowVolunteer
                    ? "Volunteer status applied by %N to %N"
                    : "Volunteer status removed by %N from %N",
                actor, target);
        }
        else if (target > 0 && IsClientInGame(target))
        {
            LogBalance(
                nowVolunteer
                    ? "Volunteer status applied by console to %N"
                    : "Volunteer status removed by console from %N",
                target);
        }
        else
        {
            LogBalance(
                nowVolunteer
                    ? "Volunteer status applied for %s"
                    : "Volunteer status removed for %s",
                steamId);
        }
        return;
    }

    if (target > 0 && IsClientInGame(target))
    {
        PrintVolunteerStatus(target, nowVolunteer);
        LogBalance(
            nowVolunteer
                ? "%N volunteered for autobalance"
                : "%N stopped volunteering for autobalance",
            target);
    }
}

public Action Command_Immune(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "[whalebalance] Usage: sm_immune <client name/substring>");
        return Plugin_Handled;
    }

    if (g_hImmunityDb == null || !g_bImmunityDbReady)
    {
        ReplyToCommand(client, "[whalebalance] Persistent immunity database is not ready.");
        return Plugin_Handled;
    }

    char targetArg[MAX_TARGET_LENGTH];
    GetCmdArgString(targetArg, sizeof(targetArg));
    TrimString(targetArg);

    int target = FindTarget(client, targetArg, true, false);
    if (target <= 0)
    {
        return Plugin_Handled;
    }

    char steamId[32];
    if (!Kogasa_GetClientSteamId64(target, steamId, sizeof(steamId), true))
    {
        ReplyToCommand(client, "[whalebalance] Failed to read SteamID64 for %N.", target);
        return Plugin_Handled;
    }

    bool wasImmune = false;
    if (g_hPersistentImmunity != null)
    {
        int dummy = 0;
        wasImmune = g_hPersistentImmunity.GetValue(steamId, dummy);
    }

    char escapedSteam[64];
    AB_EscapeSql(steamId, escapedSteam, sizeof(escapedSteam));

    char query[256];
    if (wasImmune)
    {
        FormatEx(query, sizeof(query),
            "DELETE FROM autobalance_immunity WHERE steamid64 = '%s'",
            escapedSteam);
    }
    else
    {
        FormatEx(query, sizeof(query),
            "REPLACE INTO autobalance_immunity (steamid64, immune) VALUES ('%s', 1)",
            escapedSteam);
    }

    DataPack pack = new DataPack();
    pack.WriteCell(GetClientUserId(client));
    pack.WriteCell(GetClientUserId(target));
    pack.WriteCell(wasImmune ? 1 : 0);
    pack.WriteString(steamId);

    g_hImmunityDb.Query(SQL_OnPersistentImmunityToggled, query, pack);
    return Plugin_Handled;
}

public void SQL_OnPersistentImmunityToggled(Database db, DBResultSet results, const char[] error, any data)
{
    DataPack pack = view_as<DataPack>(data);
    pack.Reset();

    int actorUserId = pack.ReadCell();
    int targetUserId = pack.ReadCell();
    bool wasImmune = (pack.ReadCell() != 0);
    char steamId[32];
    pack.ReadString(steamId, sizeof(steamId));
    delete pack;

    int actor = GetClientOfUserId(actorUserId);
    int target = GetClientOfUserId(targetUserId);

    if (error[0])
    {
        if (actor > 0 && IsClientInGame(actor))
        {
            ReplyToCommand(actor, "[whalebalance] Failed to toggle persistent immunity.");
        }

        LogError("[whalebalance] Persistent immunity toggle failed for %s: %s", steamId, error);
        return;
    }

    if (g_hPersistentImmunity != null)
    {
        if (wasImmune)
        {
            g_hPersistentImmunity.Remove(steamId);
        }
        else
        {
            g_hPersistentImmunity.SetValue(steamId, 1, true);
        }
    }

    if (target > 0 && IsClientInGame(target))
    {
        if (wasImmune)
        {
            CPrintToChatAllEx(target, "{lightgreen}[Server]{default} {teamcolor}%N{default} is no longer persistently autobalance-immune.", target);
            LogBalance("Persistent immunity removed by %N from %N", actor, target);
        }
        else
        {
            CPrintToChatAllEx(target, "{lightgreen}[Server]{default} {teamcolor}%N{default} is now persistently autobalance-immune.", target);
            LogBalance("Persistent immunity applied by %N to %N", actor, target);
        }
        return;
    }

    if (actor > 0 && IsClientInGame(actor))
    {
        ReplyToCommand(actor,
            wasImmune
                ? "[whalebalance] Persistent immunity removed."
                : "[whalebalance] Persistent immunity applied.");
    }
}

static void GetAutoPairScrambleImmunityPath(char[] path, int length)
{
    BuildPath(Path_SM, path, length, "data/whalescramble-auto-pair-%d.txt", GetConVarInt(FindConVar("hostport")));
}

void LoadAutoPairScrambleImmunity()
{
    char path[PLATFORM_MAX_PATH];
    GetAutoPairScrambleImmunityPath(path, sizeof(path));
    if (!FileExists(path)) return;

    KeyValues saved = new KeyValues("AutoPairScrambleImmunity");
    if (saved.ImportFromFile(path) && saved.GotoFirstSubKey(false))
    {
        int now = GetTime();
        char steamId[32];
        do
        {
            saved.GetSectionName(steamId, sizeof(steamId));
            int expiry = saved.GetNum(NULL_STRING);
            if (expiry > now) g_hAutoPairScrambleImmunity.SetValue(steamId, expiry);
        }
        while (saved.GotoNextKey(false));
    }
    delete saved;
}

void SaveAutoPairScrambleImmunity()
{
    char path[PLATFORM_MAX_PATH], temporary[PLATFORM_MAX_PATH], steamId[32];
    GetAutoPairScrambleImmunityPath(path, sizeof(path));
    FormatEx(temporary, sizeof(temporary), "%s.tmp", path);

    KeyValues saved = new KeyValues("AutoPairScrambleImmunity");
    StringMapSnapshot grants = g_hAutoPairScrambleImmunity.Snapshot();
    int now = GetTime();
    for (int i = 0; i < grants.Length; i++)
    {
        grants.GetKey(i, steamId, sizeof(steamId));
        int expiry;
        if (g_hAutoPairScrambleImmunity.GetValue(steamId, expiry) && expiry > now)
            saved.SetNum(steamId, expiry);
        else
            g_hAutoPairScrambleImmunity.Remove(steamId);
    }
    delete grants;

    if (!saved.ExportToFile(temporary) || !RenameFile(path, temporary))
    {
        LogError("[whalescramble] Failed to save automatic swap immunity");
        DeleteFile(temporary);
    }
    delete saved;
}
