// group|file.mp3@offset_ms,duration_ms. Keep the descriptor for selection and statistics.
static float deadline[MAXPLAYERS+1][2];
static char activeBank[MAXPLAYERS+1][2][PLATFORM_MAX_PATH];
static int pendingBanks;

bool ParseBank(const char[] spec, char[] file, int size, int &start, int &duration)
{
    int at = FindCharInString(spec, '@', true);
    if (at <= 0 || at >= size) return false;
    strcopy(file, at+1, spec);
    int n = StringToIntEx(spec[at+1], start);
    if (!n || spec[at+1+n] != ',') return false;
    int pos = at+2+n;
    int len = StringToIntEx(spec[pos], duration);
    return len > 0 && !spec[pos+len] && start >= 0 && start <= 10000 && duration > 0 && duration <= 41000;
}

void CacheSaySample(const char[] spec)
{
    char file[PLATFORM_MAX_PATH];
    int start, duration;
    if (FindCharInString(spec, '@') == -1) PrecacheSound(spec, true);
    else if (ParseBank(spec, file, sizeof(file), start, duration)) PrecacheSound(file, true);
    else LogError("Invalid bank clip: %s", spec);
}

static void StopBank(int client, int slot, bool send)
{
    if (!deadline[client][slot]) return;
    deadline[client][slot] = 0.0;
    pendingBanks--;
    if (send && IsClientInGame(client))
        EmitSoundToClient(client, activeBank[client][slot], client, 3+slot, SNDLEVEL_NORMAL, SND_STOP, 0.0);
}

void ClearBanks(int client = 0)
{
    if (!pendingBanks) return;
    for (int c=1; c<=MaxClients; c++)
        if (!client || c == client)
            for (int i=0; i<2; i++) StopBank(c, i, !client);
}

public void OnGameFrame()
{
    if (!pendingBanks) return;
    float now = GetGameTime();
    for (int c=1; c<=MaxClients; c++)
        for (int i=0; i<2; i++)
            if (deadline[c][i] > 0.0 && now >= deadline[c][i]) StopBank(c, i, true);
}

bool PlayBank(int client, const char[] spec, float volume)
{
    char file[PLATFORM_MAX_PATH];
    int start, duration;
    if (!ParseBank(spec, file, sizeof(file), start, duration)) return false;
    int slot = deadline[client][0] <= deadline[client][1] ? 0 : 1;
    StopBank(client, slot, true);
    float now = GetGameTime();
    float when = start ? now-start/1000.0 : 0.0;
    if (start && when == 0.0) when = 0.001;
    strcopy(activeBank[client][slot], PLATFORM_MAX_PATH, file);
    deadline[client][slot] = now + duration/1000.0;
    pendingBanks++;
    EmitSoundToClient(client, file, client, 3+slot, SNDLEVEL_NORMAL, start ? SND_DELAY : SND_NOFLAGS,
        volume, SNDPITCH_NORMAL, -1, NULL_VECTOR, NULL_VECTOR, true, when);
    return true;
}
