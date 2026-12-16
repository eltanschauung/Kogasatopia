enum { SongStart, SongWin, SongLoss, SongCount }
static const char SongLabels[][] = {"Round Start", "Round Win", "Round Loss"};
static StringMap songNames[SongCount], songCookies[SongCount], songColors;
static int songCursor[SongCount];
static float lastResult[SongCount];

void Songs_ResetRotation()
{
    for (int i = 0; i < SongCount; i++)
    {
        songCursor[i] = GetRandomInt(0, 1000000);
        lastResult[i] = -9999.0;
    }
}

// A category has one shared position, never a separate roll per viewer.
int Songs_BeginEvent(int category)
{
    float now = GetGameTime();
    // Split team broadcasts for one result must use the same cursor.
    if (category != SongStart && now - lastResult[category] <= ROUND_RESULT_PAIR_WINDOW)
        return songCursor[category] - 1;
    lastResult[category] = now;
    return songCursor[category]++;
}

void Songs_ResetCatalog()
{
    for (int i = 0; i < SongCount; i++)
    {
        if (songNames[i] == null)
        {
            songNames[i] = new StringMap();
            songCookies[i] = new StringMap();
        }
        songNames[i].Clear();
    }

    delete songColors;
    songColors = new StringMap();
    char file[PLATFORM_MAX_PATH], key[MAX_GROUP_NAME], color[48];
    BuildPath(Path_SM, file, sizeof(file), "configs/points_store.cfg");
    KeyValues store = new KeyValues("points_store");
    if (store.ImportFromFile(file) && store.GotoFirstSubKey())
    {
        do
        {
            if (store.GetNum("price") <= 0) continue;
            store.GetSectionName(key, sizeof(key));
            Strings_ToLower(key, sizeof(key));
            store.GetString("color", color, sizeof(color), "gold");
            TrimString(color);
            if (color[0]) songColors.SetString(key, color);
        } while (store.GotoNextKey());
    }
    delete store;
}

void Songs_Register(int category, const char[] path, const char[] label, const char[] identity)
{
    songNames[category].SetString(path, label);
    Cookie cookie;
    if (songCookies[category].GetValue(path, cookie)) return;

    // Keep cookie names short and stable even when config entries move.
    int hash = 5381;
    for (int i = 0; identity[i]; i++)
        hash = hash * 33 + identity[i];
    char key[32];
    FormatEx(key, sizeof(key), "ss_song_%d_%08x", category, hash);
    cookie = new Cookie(key, "Disabled round song", CookieAccess_Private);
    songCookies[category].SetValue(path, cookie);
}

static void SongLists(int category, ArrayList &paths, ArrayList &groups)
{
    switch (category)
    {
        case SongStart: { paths = gReadyRoundStartSirenReplacements; groups = gReadyRoundStartSirenGroups; }
        case SongWin: { paths = gReadyRoundWinReplacements; groups = gReadyRoundWinGroups; }
        case SongLoss: { paths = gReadyRoundLoseReplacements; groups = gReadyRoundLoseGroups; }
    }
}

static bool SongsReady(int client)
{
    if (!client || !IsClientInGame(client)) return false;
    if (AreClientCookiesCached(client)) return true;
    CPrintToChat(client, "{green}[SaySounds]{default} Preferences are still loading.");
    return false;
}

public Action Command_Songs(int client, int args)
{
    if (!SongsReady(client)) return Plugin_Handled;
    Menu menu = new Menu(SongCategories);
    menu.SetTitle("Round Songs");
    for (int i = 0; i < SongCount; i++)
        menu.AddItem(SongLabels[i], SongLabels[i]);
    menu.Display(client, MENU_TIME_FOREVER);
    return Plugin_Handled;
}

public int SongCategories(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End) delete menu;
    else if (action == MenuAction_Select) ShowSongs(client, item, 0);
    return 0;
}

static void ShowSongs(int client, int category, int page)
{
    ArrayList paths, groups;
    SongLists(category, paths, groups);
    Menu menu = new Menu(SongOptions);
    menu.SetTitle("%s", SongLabels[category]);
    menu.ExitBackButton = true;
    char path[PLATFORM_MAX_PATH], group[MAX_GROUP_NAME], title[MAX_COMMAND_NAME], row[160], info[PLATFORM_MAX_PATH + 4];
    for (int i = 0; i < paths.Length; i++)
    {
        paths.GetString(i, path, sizeof(path));
        groups.GetString(i, group, sizeof(group));
        songNames[category].GetString(path, title, sizeof(title));
        FormatEx(info, sizeof(info), "%d:%s", category, path);
        bool owned = CanClientUsePaidSaysoundGroup(client, group);
        Cookie cookie;
        songCookies[category].GetValue(path, cookie);
        if (!owned)
            FormatEx(row, sizeof(row), "%s (!store - %s)", title, group);
        else
            FormatEx(row, sizeof(row), "%s (%s)", title, cookie.GetInt(client) ? "disabled" : "enabled");
        menu.AddItem(info, row, owned ? ITEMDRAW_DEFAULT : ITEMDRAW_DISABLED);
    }
    if (!menu.ItemCount) menu.AddItem("", "No songs configured", ITEMDRAW_DISABLED);
    menu.DisplayAt(client, page < menu.ItemCount ? page : 0, MENU_TIME_FOREVER);
}

public int SongOptions(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End) delete menu;
    else if (action == MenuAction_Cancel && item == MenuCancel_ExitBack)
        Command_Songs(client, 0);
    else if (action == MenuAction_Select && SongsReady(client))
    {
        char info[PLATFORM_MAX_PATH + 4], group[MAX_GROUP_NAME];
        menu.GetItem(item, info, sizeof(info));
        int category = StringToInt(info);
        ArrayList paths, groups;
        SongLists(category, paths, groups);
        int index = paths.FindString(info[2]);
        Cookie cookie;
        if (index >= 0 && songCookies[category].GetValue(info[2], cookie))
        {
            groups.GetString(index, group, sizeof(group));
            if (CanClientUsePaidSaysoundGroup(client, group))
                cookie.SetInt(client, cookie.GetInt(client) ? 0 : 1);
        }
        ShowSongs(client, category, GetMenuSelectionPosition());
    }
    return 0;
}

// Read-only: viewing a playlist never consumes an entry.
int NextSong(int client, int category, ArrayList paths, ArrayList groups, int cursor, float &volume)
{
    if (!paths.Length || !AreClientCookiesCached(client)) return -1;
    int[] eligible = new int[paths.Length];
    int count = 0;
    char path[PLATFORM_MAX_PATH], group[MAX_GROUP_NAME];
    Cookie cookie;
    float candidateVolume;
    for (int i = 0; i < paths.Length; i++)
    {
        paths.GetString(i, path, sizeof(path));
        groups.GetString(i, group, sizeof(group));
        if (songCookies[category].GetValue(path, cookie) && !cookie.GetInt(client)
            && CanPlaySaySoundToClient(client, group, candidateVolume)
            && CanClientUsePaidSaysoundGroup(client, group))
            eligible[count++] = i;
    }
    if (!count) return -1;
    int index = eligible[cursor % count];
    groups.GetString(index, group, sizeof(group));
    return CanPlaySaySoundToClient(client, group, volume) ? index : -1;
}

public Action Command_Playlist(int client, int args)
{
    if (!SongsReady(client)) return Plugin_Handled;
    static const char labels[][] = {
        "{default} Round Start - ", "{lightgreen} Round Win - ", " {tomato}Round Loss{default} - "
    };
    for (int category = 0; category < SongCount; category++)
    {
        ArrayList paths, groups;
        SongLists(category, paths, groups);
        float volume;
        int index = NextSong(client, category, paths, groups, songCursor[category], volume);
        char song[144] = "None";
        if (index >= 0)
        {
            char path[PLATFORM_MAX_PATH], group[MAX_GROUP_NAME], title[MAX_COMMAND_NAME], color[48];
            paths.GetString(index, path, sizeof(path));
            groups.GetString(index, group, sizeof(group));
            songNames[category].GetString(path, title, sizeof(title));
            if (IsGroupPaid(group))
            {
                if (!songColors.GetString(group, color, sizeof(color))) strcopy(color, sizeof(color), "gold");
                FormatEx(song, sizeof(song), "{%s}%s{default}", color, title);
            }
            else strcopy(song, sizeof(song), title);
        }
        CPrintToChat(client, "{green}[SaySounds]%s%s", labels[category], song);
    }
    return Plugin_Handled;
}
