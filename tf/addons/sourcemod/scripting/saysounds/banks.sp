// group|file.mp3@offset_ms,duration_ms[,volume_percent]. Keep the descriptor for selection and statistics.
// Keep the first two bank voices off the player's item and body channels.
// Reserve player channels for bursts that exceed both world voices.
#define BANK_SLOTS 4
static float deadline[MAXPLAYERS+1][BANK_SLOTS];
static char activeBank[MAXPLAYERS+1][BANK_SLOTS][PLATFORM_MAX_PATH];
static int pendingBanks;
static float nextBankStop;

enum struct BankClip
{
    char file[PLATFORM_MAX_PATH];
    int start;
    int duration;
    float percent;
}

bool ParseBank(const char[] spec, char[] file, int size, int &start, int &duration, float &percent = 100.0)
{
    int at = FindCharInString(spec, '@', true);
    if (at <= 0 || at >= size) return false;
    strcopy(file, at+1, spec);
    int n = StringToIntEx(spec[at+1], start);
    if (!n || spec[at+1+n] != ',') return false;
    int pos = at+2+n;
    int len = StringToIntEx(spec[pos], duration);
    if (!len) return false;
    pos += len;
    percent = 100.0;
    if (spec[pos] == ',')
    {
        pos++;
        len = StringToFloatEx(spec[pos], percent);
        if (!len || !(percent >= 1.0 && percent <= 100.0)) return false;
        pos += len;
    }
    return !spec[pos] && start >= 0 && start <= 10000 && duration > 0 && duration <= 41000;
}

void CacheSaySample(const char[] spec)
{
    char file[PLATFORM_MAX_PATH];
    int start, duration;
    if (FindCharInString(spec, '@') == -1) PrecacheSound(spec, true);
    else if (ParseBank(spec, file, sizeof(file), start, duration)) PrecacheSound(file, true);
    else LogError("Invalid bank clip: %s", spec);
}

static int SelectBankSlot(int client)
{
    int earliest = 0;
    for (int i = 0; i < BANK_SLOTS; i++)
    {
        if (deadline[client][i] == 0.0) return i;
        if (deadline[client][i] < deadline[client][earliest]) earliest = i;
    }
    return earliest;
}

static void EmitBank(int client, int slot, int flags, float volume, float when)
{
    int source = slot < 2 ? SOUND_FROM_WORLD : client;
    int channel = slot % 2 == 0 ? SNDCHAN_ITEM : SNDCHAN_BODY;
    // World sounds must be non-spatial. Only this listener receives the event.
    EmitSoundToClient(client, activeBank[client][slot], source, channel, SNDLEVEL_NONE,
        flags, volume, SNDPITCH_NORMAL, -1, NULL_VECTOR, NULL_VECTOR, true, when);
}

static void StopBank(int client, int slot, bool send)
{
    if (!deadline[client][slot]) return;
    deadline[client][slot] = 0.0;
    pendingBanks--;
    if (send && IsClientInGame(client))
        EmitBank(client, slot, SND_STOP, 0.0, 0.0);
}

void ClearBanks(int client = 0)
{
    if (!pendingBanks) return;
    for (int c=1; c<=MaxClients; c++)
        if (!client || c == client)
            for (int i=0; i<BANK_SLOTS; i++) StopBank(c, i, !client);
}

// Replacing or clearing a voice can leave an early wakeup. A new clip
// can only move the next check earlier, so a stop is never delayed.
static void ScheduleBankStop(float when)
{
    if (nextBankStop == 0.0 || when < nextBankStop) nextBankStop = when;
}

public void OnGameFrame()
{
    if (!pendingBanks) return;
    float now = GetGameTime();
    if (now < nextBankStop) return;

    nextBankStop = 0.0;
    for (int c=1; c<=MaxClients; c++)
    {
        for (int i=0; i<BANK_SLOTS; i++)
        {
            float end = deadline[c][i];
            if (end <= 0.0) continue;
            if (now >= end) StopBank(c, i, true);
            else ScheduleBankStop(end);
        }
    }
}

bool ParseBankClip(const char[] spec, BankClip clip)
{
    return ParseBank(spec, clip.file, sizeof(clip.file), clip.start, clip.duration, clip.percent);
}

bool PlayBank(int client, const char[] spec, float volume)
{
    BankClip clip;
    if (!ParseBankClip(spec, clip)) return false;
    PlayBankClip(client, clip, volume);
    return true;
}

void PlayBankClip(int client, const BankClip clip, float volume)
{
    volume *= clip.percent / 100.0;
    int start = clip.start;
    int slot = SelectBankSlot(client);
    // A new emission on an occupied pair replaces its previous clip. Do not
    // queue a separate stop that could arrive after the replacement.
    StopBank(client, slot, false);
    float now = GetGameTime();
    float when = start ? now-start/1000.0 : 0.0;
    if (start && when == 0.0) when = 0.001;
    strcopy(activeBank[client][slot], PLATFORM_MAX_PATH, clip.file);
    deadline[client][slot] = now + clip.duration/1000.0;
    if (!pendingBanks) nextBankStop = 0.0;
    pendingBanks++;
    ScheduleBankStop(deadline[client][slot]);
    EmitBank(client, slot, start ? SND_DELAY : SND_NOFLAGS, volume, when);
}
