// Server gameplay state, inventory ownership, permissions and damage stay
// synchronous. Only presentation entities use this bounded FIFO.
#define WEAPONS_VISUAL_HATS 1
#define WEAPONS_VISUAL_MODEL 2
#define WEAPONS_VISUAL_BUDGET 4

static int s_VisualSlots[MAXPLAYERS + 1];
static int s_VisualHead, s_VisualCount, s_VisualGeneration;
static int s_VisualSerial[MAXPLAYERS + 1], s_VisualFlags[MAXPLAYERS + 1];
static int s_VisualWeapon[MAXPLAYERS + 1];
static bool s_VisualScheduled;
static int s_VisualHighWater, s_VisualMerged, s_VisualTicks, s_VisualPeak;
static int s_FirstQueuedTick[MAXPLAYERS + 1], s_VisualMaxAge;
static Handle s_ValidateTimer[MAXPLAYERS + 1];
static int s_ValidateWeapon[MAXPLAYERS + 1];

void WeaponsVisual_ResetClient(int client)
{
    // Keep the client's place in the FIFO until drained. A replacement
    // connection can reuse that slot but must supply all of its own flags.
    s_VisualSerial[client] = 0;
    delete s_ValidateTimer[client];
    s_ValidateWeapon[client] = INVALID_ENT_REFERENCE;
}

void WeaponsVisual_ResetMap()
{
    s_VisualGeneration++;
    s_VisualHead = 0;
    s_VisualCount = 0;
    s_VisualScheduled = false;
    s_VisualHighWater = 0;
    s_VisualMerged = 0;
    s_VisualTicks = 0;
    s_VisualPeak = 0;
    s_VisualMaxAge = 0;
    for (int client = 1; client <= MaxClients; client++)
    {
        s_VisualFlags[client] = 0;
        WeaponsVisual_ResetClient(client);
    }
}

void WeaponsVisual_QueueHats(int client)
{
    WeaponsVisual_Queue(client, WEAPONS_VISUAL_HATS);
}

void WeaponsVisual_Queue(int client, int flags, int weaponRef = INVALID_ENT_REFERENCE)
{
    if (!Client_IsInGame(client)) return;
    int serial = GetClientSerial(client);
    if (!s_VisualFlags[client])
    {
        int tail = (s_VisualHead + s_VisualCount) % sizeof(s_VisualSlots);
        s_VisualSlots[tail] = client;
        s_VisualCount++;
        if (s_VisualCount > s_VisualHighWater) s_VisualHighWater = s_VisualCount;
        s_FirstQueuedTick[client] = GetGameTickCount();
    }
    else if (serial != s_VisualSerial[client])
    {
        s_VisualFlags[client] = 0;
        s_FirstQueuedTick[client] = GetGameTickCount();
    }
    else
    {
        s_VisualMerged++;
    }
    // Inventory refreshes intentionally target the current weapon. A later
    // bound request must not narrow one of those into a stale entity check.
    if ((flags & WEAPONS_VISUAL_MODEL) && (!(s_VisualFlags[client] & WEAPONS_VISUAL_MODEL)
        || s_VisualWeapon[client] != INVALID_ENT_REFERENCE)) s_VisualWeapon[client] = weaponRef;
    s_VisualSerial[client] = serial;
    s_VisualFlags[client] |= flags;
    if (!s_VisualScheduled)
    {
        s_VisualScheduled = true;
        RequestFrame(WeaponsVisual_Drain, s_VisualGeneration);
    }
}

void WeaponsVisual_Drain(any generation)
{
    if (generation != s_VisualGeneration) return;
    // Take a snapshot of the amount of work. New requests, including those
    // made by a nested equip callback, cannot monopolize this frame.
    int work = s_VisualCount;
    if (work > WEAPONS_VISUAL_BUDGET) work = WEAPONS_VISUAL_BUDGET;
    s_VisualTicks++;
    int processed;
    int now = GetGameTickCount();
    for (int i = 0; i < work; i++)
    {
        int client = s_VisualSlots[s_VisualHead];
        // Post-inventory requests from a timer can reach RequestFrame
        // before TF2 has retired the old wearables that very same tick.
        // Defer until the next tick without rotating or duplicating a slot.
        if (s_VisualSerial[client] && (s_VisualFlags[client] & WEAPONS_VISUAL_HATS)
            && s_FirstQueuedTick[client] == now) break;
        processed++;
        s_VisualHead = (s_VisualHead + 1) % sizeof(s_VisualSlots);
        s_VisualCount--;
        int flags = s_VisualFlags[client];
        int serial = s_VisualSerial[client];
        int ref = s_VisualWeapon[client];
        s_VisualFlags[client] = 0;
        if (!serial || GetClientFromSerial(serial) != client || !Client_IsInGame(client) || !IsPlayerAlive(client)) continue;
        int age = now - s_FirstQueuedTick[client];
        if (age > s_VisualMaxAge) s_VisualMaxAge = age;
        if (flags & WEAPONS_VISUAL_HATS) UpdateHatForClient(client);
        if (!(flags & WEAPONS_VISUAL_MODEL) || GetClientFromSerial(serial) != client || !Weapons_IsValidClient(client)
            || !IsPlayerAlive(client)) continue;
        int weapon = INVALID_ENT_REFERENCE;
        if (ref != INVALID_ENT_REFERENCE)
        {
            weapon = EntRefToEntIndex(ref);
            if (weapon <= MaxClients || TF2_GetClientActiveWeapon(client) != weapon) continue;
        }
        if (ClientWeaponModelNeedsRefresh(client)) UpdateClientWeaponModel(client, weapon);
    }
    if (processed > s_VisualPeak) s_VisualPeak = processed;
    if (s_VisualCount) RequestFrame(WeaponsVisual_Drain, generation);
    else s_VisualScheduled = false;
}

void WeaponsVisual_ValidateLater(int client, int ref = INVALID_ENT_REFERENCE)
{
    if (s_ValidateTimer[client] != null)
    {
        if (ref == s_ValidateWeapon[client]) return;
        if (s_ValidateWeapon[client] == INVALID_ENT_REFERENCE && ref != INVALID_ENT_REFERENCE) return;
        delete s_ValidateTimer[client];
    }
    s_ValidateWeapon[client] = ref;
    s_ValidateTimer[client] = CreateTimer(WEAPONS_MODEL_VALIDATION_DELAY,
        WeaponsVisual_Validate, GetClientSerial(client), TIMER_FLAG_NO_MAPCHANGE);
}

Action WeaponsVisual_Validate(Handle timer, int serial)
{
    int client = GetClientFromSerial(serial);
    if (!client || s_ValidateTimer[client] != timer) return Plugin_Stop;
    s_ValidateTimer[client] = null;
    int ref = s_ValidateWeapon[client];
    if (!Client_IsInGame(client) || !IsPlayerAlive(client)) return Plugin_Stop;
    if (ref != INVALID_ENT_REFERENCE)
    {
        int weapon = EntRefToEntIndex(ref);
        if (weapon <= MaxClients || TF2_GetClientActiveWeapon(client) != weapon) return Plugin_Stop;
    }
    WeaponsVisual_Queue(client, WEAPONS_VISUAL_MODEL, ref);
    return Plugin_Stop;
}

public Action WeaponsVisual_Status(int client, int args)
{
    ReplyToCommand(client, "[WeaponsVisual] queue=%d peak=%d frames=%d max_batch=%d max_wait_ticks=%d merged=%d",
        s_VisualCount, s_VisualHighWater, s_VisualTicks, s_VisualPeak, s_VisualMaxAge, s_VisualMerged);
    return Plugin_Handled;
}
