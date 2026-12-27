#define CHECKLAG_SCOPE_LIMIT 256
#define CHECKLAG_SCOPE_WINDOW 5.0
#define CHECKLAG_CONTEXT_LENGTH 160
#define CHECKLAG_SNAPSHOT_SCOPE_LIMIT 2
#define CHECKLAG_SLOW_CALL_LIMIT 64
#define CHECKLAG_SNAPSHOT_CALL_LIMIT 2
#define CHECKLAG_SLOW_CALL_MS 1.0
#define CHECKLAG_FRAME_LIMIT 64
#define CHECKLAG_SNAPSHOT_FRAME_LIMIT 2
#define CHECKLAG_SLOW_FRAME_MS 30.0
// Include the shorter frames that explain a bad one-second rate without
// treating each one as a standalone stall.
#define CHECKLAG_EVIDENCE_FRAME_MS 20.0
#define CHECKLAG_PROFILE_STRIDE 16
#define CHECKLAG_SCOPE_TICK_BUDGET 32
#define CHECKLAG_DETAIL_INTERVAL 15.0

#include <profiler>
#include "checklag_math.inc"
#include "checklag_host.inc"

StringMap g_LagScopeIndexes;
char g_LagScopeNames[CHECKLAG_SCOPE_LIMIT][160];
char g_LagScopePeakContext[CHECKLAG_SCOPE_LIMIT][CHECKLAG_CONTEXT_LENGTH];
float g_LagScopeTotal[CHECKLAG_SCOPE_LIMIT], g_LagScopePeak[CHECKLAG_SCOPE_LIMIT];
float g_LagScopeStarted[CHECKLAG_SCOPE_LIMIT], g_LagScopeUpdated[CHECKLAG_SCOPE_LIMIT];
float g_LagScopePeakAt[CHECKLAG_SCOPE_LIMIT];
int g_LagScopePeakTick[CHECKLAG_SCOPE_LIMIT];
int g_LagScopePeakStartTick[CHECKLAG_SCOPE_LIMIT], g_LagScopePeakSpan[CHECKLAG_SCOPE_LIMIT];
int g_LagScopePeakParent[CHECKLAG_SCOPE_LIMIT];
float g_LagScopePeakChildren[CHECKLAG_SCOPE_LIMIT];
int g_LagScopeCalls[CHECKLAG_SCOPE_LIMIT], g_LagScopeCount, g_LagScopeDropped;
int g_LagSlowScope[CHECKLAG_SLOW_CALL_LIMIT], g_LagSlowTick[CHECKLAG_SLOW_CALL_LIMIT];
int g_LagSlowSequence[CHECKLAG_SLOW_CALL_LIMIT], g_LagCallSequence;
float g_LagSlowDuration[CHECKLAG_SLOW_CALL_LIMIT], g_LagSlowAt[CHECKLAG_SLOW_CALL_LIMIT];
char g_LagSlowContext[CHECKLAG_SLOW_CALL_LIMIT][CHECKLAG_CONTEXT_LENGTH];
int g_LagSlowCount, g_LagSlowCursor;
int g_LagSlowStartTick[CHECKLAG_SLOW_CALL_LIMIT], g_LagSlowSpan[CHECKLAG_SLOW_CALL_LIMIT];
int g_LagSlowParent[CHECKLAG_SLOW_CALL_LIMIT], g_LagSlowOverwritten;
int g_LagSlowBoundary[CHECKLAG_SLOW_CALL_LIMIT];
int g_LagFrameBoundary[CHECKLAG_FRAME_LIMIT], g_LagBoundary;
int g_LagScopeBudgetTick = -1, g_LagScopeBudgetUsed;
float g_LagNextDetailedAt;
float g_LagSlowChildren[CHECKLAG_SLOW_CALL_LIMIT];
float g_LagFrameGap[CHECKLAG_FRAME_LIMIT], g_LagFrameAt[CHECKLAG_FRAME_LIMIT];
int g_LagFrameTick[CHECKLAG_FRAME_LIMIT], g_LagFrameCount, g_LagFrameCursor;
int g_LagFrameStartTick[CHECKLAG_FRAME_LIMIT], g_LagFrameHost[CHECKLAG_FRAME_LIMIT];
int g_LastFrameTick;
Profiler g_LagFrameClock;
#include "checklag_rate.inc"
CheckLagRateWindow g_LagRate;
bool g_LagRateActive;
int g_LagRateUntilSample, g_LagRatePreviousTick;
float g_LagRateThreshold, g_LagWindowLimit;
int g_LagInventoryTick, g_LagInventoryCount;
int g_LagBatchPeak, g_LagBatchTick;
int g_LagObservedCount, g_LagObservedTick, g_LagObservedEnd;
int g_LagFrameInventories[CHECKLAG_FRAME_LIMIT];
bool g_LagWatchingInventory;

// Team changes and TF2's own full-roster inventory pass can happen in
// the same tick, even when gameplay and its admin alerts are suspended.
static bool s_RoundFramePending;
static int s_RoundGeneration, s_RoundTick, s_RoundInventory;
static float s_RoundBefore, s_RoundInterval;

void CheckLag_CancelRoundSample()
{
    s_RoundGeneration++;
    s_RoundFramePending = false;
}

void CheckLag_BeginRoundSample(float previousFrame, int tick, int alreadyApplied)
{
    if (g_CheckLagMode < 2) return;
    s_RoundTick = tick;
    s_RoundInventory = alreadyApplied;
    s_RoundBefore = previousFrame;
    s_RoundInterval = 0.0;
    s_RoundFramePending = true;
    CreateTimer(0.20, CheckLag_SaveRoundSample, s_RoundGeneration, TIMER_FLAG_NO_MAPCHANGE);
}

static void CheckLag_ObserveRoundBoundary(float now)
{
    int elapsed = GetGameTickCount() - s_RoundTick;
    if (!elapsed) return;
    s_RoundFramePending = false;
    if (elapsed == 1 && s_RoundBefore > 0.0 && now > s_RoundBefore && now - s_RoundBefore < 60.0)
        s_RoundInterval = (now - s_RoundBefore) * 1000.0;
}

Action CheckLag_SaveRoundSample(Handle timer, int generation)
{
    if (generation != s_RoundGeneration || g_CheckLagMode < 2) return Plugin_Stop;
    s_RoundFramePending = false;
    if (s_RoundInventory < 10 && s_RoundInterval < 25.0) return Plugin_Stop;
    // A transition interval is context. It is neither a rolling TPS
    // measurement nor a reason to page administrators in pre-round.
    char text[240];
    FormatEx(text, sizeof(text),
        "v=4|mode=%d|snapshot_kind=round_start|round_tick=%d|frame_tick=%d|frame_ms=%.3f|inventory_count=%d|gap_clock=engine_time",
        g_CheckLagMode, s_RoundTick, s_RoundTick + 1, s_RoundInterval, s_RoundInventory);
    PluginStats_Record("lag_round_start", text);
    LogMessage("[CheckLag][RoundStart] %s", text);
    return Plugin_Stop;
}

public void CheckLag_InventoryEvent(Event event, const char[] name, bool dontBroadcast)
{
    // No payload, no identity lookup, no per-player output.
    int tick = GetGameTickCount();
    if (tick != g_LagInventoryTick)
    {
        g_LagInventoryTick = tick;
        g_LagInventoryCount = 0;
    }
    g_LagInventoryCount++;
    if (s_RoundFramePending && tick == s_RoundTick) s_RoundInventory++;
    if (!g_LagRateActive) return;
    if (g_LagInventoryCount >= g_LagBatchPeak || tick - g_LagBatchTick > 66)
    {
        g_LagBatchPeak = g_LagInventoryCount;
        g_LagBatchTick = tick;
    }
}

float CheckLag_EffectiveTarget()
{
    float target = g_CheckLagTarget.FloatValue;
    float interval = GetTickInterval();
    if (interval > 0.0 && target * interval > 0.995) target = 0.995 / interval;
    return target;
}

void CheckLag_RateStop()
{
    g_LagRateActive = false;
    g_LagObservedEnd = g_LagObservedCount = g_LagObservedTick = 0;
    g_LagInventoryTick = g_LagInventoryCount = g_LagBatchTick = g_LagBatchPeak = 0;
    g_LagRate.Clear();
    delete g_LagFrameClock;
}

public void CheckLag_TargetChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    CheckLag_RateStop();
}

void CheckLag_RateStart()
{
    g_LagRateThreshold = CheckLag_EffectiveTarget();
    g_LagWindowLimit = 66.0 / g_LagRateThreshold;
    g_LagFrameClock = new Profiler();
    g_LagRateUntilSample = 1;
    g_LagRateActive = true;
}

// One reusable clock per active period. The first frame establishes
// a boundary, then the high resolution clock is read every 16 frames.
void CheckLag_RatePulse()
{
    int tick = GetGameTickCount();
    // Hibernating servers can receive callbacks with no simulated ticks.
    // A pause or discontinuity cannot be joined to the next live window.
    if (g_LagRate.primed && tick - g_LagRatePreviousTick == CHECKLAG_RATE_STRIDE)
    {
        g_LagFrameClock.Stop();
        float seconds = g_LagFrameClock.Time;
        g_LagFrameClock.Start();
        g_LagRate.Add(seconds, tick, g_LagRateThreshold);
    }
    else
    {
        g_LagRate.Clear();
        g_LagFrameClock.Start();
        g_LagRate.primed = true;
    }
    g_LagRatePreviousTick = tick;
    g_LagRateUntilSample = CHECKLAG_RATE_STRIDE;
}

void CheckLag_AnnotateRate(char[] text, int size, bool manual)
{
    if (manual || !g_LagRate.pendingFrames) return;
    char suffix[80];
    FormatEx(suffix, sizeof(suffix), "|rate_frames=%d|rate_end_tick=%d|target=%.2f",
        g_LagRate.pendingFrames, g_LagRate.pendingTick, g_LagRateThreshold);
    if (strlen(text) + strlen(suffix) < size) StrCat(text, size, suffix);
    if (g_LagRate.lowCount > 1)
    {
        FormatEx(suffix, sizeof(suffix), "|low_windows=%d|first_low=%d|last_low=%d",
            g_LagRate.lowCount, g_LagRate.firstLow, g_LagRate.lastLow);
        if (strlen(text) + strlen(suffix) < size) StrCat(text, size, suffix);
    }
    int count = g_LagObservedCount;
    int tick = g_LagObservedTick;
    // If there was no batch in the worst window, mark another measured
    // low window only when a batch does lie inside the coalesced range.
    if (!count && g_LagRate.lowCount > 1 && g_LagBatchTick >= g_LagRate.firstLow
        && g_LagBatchTick <= g_LagRate.lastLow)
    {
        count = g_LagBatchPeak;
        tick = g_LagBatchTick;
    }
    if (count)
    {
        FormatEx(suffix, sizeof(suffix), "|inventory_tick=%d|inventory_count=%d", tick, count);
        if (strlen(text) + strlen(suffix) < size) StrCat(text, size, suffix);
    }
}
float g_LagLastFrameAt;
float g_LagLastMonitorAt, g_LagNextStallAlertAt;
char g_LastLagScopeLines[CHECKLAG_SNAPSHOT_SCOPE_LIMIT][384];
int g_LastLagScopeLineCount, g_LastLagAlertTick;
bool g_LastLagSnapshotReady, g_LastLagWasStall;
float g_LastLagAlertAt, g_LastLagAlertRate, g_LastLagAlertFrame;
char g_LastLagFrameDetail[384];

void CheckLag_ResetFrames()
{
    CheckLag_CancelRoundSample();
    g_LagLastMonitorAt = 0.0;
    g_LagNextStallAlertAt = 0.0;
    g_LagFrameCount = 0;
    g_LagFrameCursor = 0;
    g_LastFrameTick = GetGameTickCount();
    g_LagLastFrameAt = 0.0;
    CheckLag_RateStop();
    delete g_LagHostClock;
    delete g_LagHostIntervalClock;
    g_LagHostReady = false;
    CheckLag_HostReset();
}

void CheckLag_SanitizeField(char[] value, int maxlen)
{
    ReplaceString(value, maxlen, "|", "/", false);
    ReplaceString(value, maxlen, "\r", " ", false);
    ReplaceString(value, maxlen, "\n", " ", false);
}

public any Native_CheckLagRecordScope(Handle plugin, int params)
{
    if (g_CheckLagMode != 3 || g_LagScopeIndexes == null) return 0;
    int tick = GetGameTickCount();
    if (tick != g_LagScopeBudgetTick) { g_LagScopeBudgetTick = tick; g_LagScopeBudgetUsed = 0; }
    if (++g_LagScopeBudgetUsed > CHECKLAG_SCOPE_TICK_BUDGET) { g_LagScopeDropped++; return 0; }
    float duration = GetNativeCell(2);
    if (!(duration >= 0.25 && duration < 60000.0)) return 0;
    int self = CheckLag_SelfBegin(Self_RecordScope);
    char filename[80], scope[72], context[CHECKLAG_CONTEXT_LENGTH];
    GetPluginFilename(plugin, filename, sizeof(filename));
    GetNativeString(1, scope, sizeof(scope));
    // Existing compiled callers pass two arguments.
    if (params >= 3) GetNativeString(3, context, sizeof(context));
    int startTick = params >= 4 ? GetNativeCell(4) : -1;
    int span = params >= 5 ? GetNativeCell(5) : 0;
    int parent = params >= 6 ? GetNativeCell(6) : 0;
    float children = params >= 7 ? view_as<float>(GetNativeCell(7)) : -1.0;
    CheckLag_RecordScopeFields(filename, scope, duration, context, startTick, span, parent, children);
    CheckLag_SelfEnd(self);
    return 0;
}

void CheckLag_RecordScopeFields(const char[] filename, char scope[72], float duration,
    char context[CHECKLAG_CONTEXT_LENGTH], int startTick = -1, int span = 0, int parent = 0, float children = -1.0)
{
    if (g_CheckLagMode != 3) return;
    char key[160];
    CheckLag_SanitizeField(scope, sizeof(scope));
    CheckLag_SanitizeField(context, sizeof(context));
    if (!scope[0] || !(duration >= 0.0 && duration < 60000.0)) return;
    float now = GetEngineTime();
    int tick = GetGameTickCount();
    FormatEx(key, sizeof(key), "%s / %s", filename, scope);
    int index;
    if (!g_LagScopeIndexes.GetValue(key, index))
    {
        if (g_LagScopeCount >= CHECKLAG_SCOPE_LIMIT) { g_LagScopeDropped++; return; }
        index = g_LagScopeCount++;
        g_LagScopeIndexes.SetValue(key, index);
        strcopy(g_LagScopeNames[index], sizeof(g_LagScopeNames[]), key);
        g_LagScopeStarted[index] = now;
        g_LagScopeTotal[index] = 0.0;
        g_LagScopePeak[index] = 0.0;
        g_LagScopeCalls[index] = 0;
    }
    if (now - g_LagScopeStarted[index] >= CHECKLAG_SCOPE_WINDOW)
    {
        g_LagScopeStarted[index] = now;
        g_LagScopeTotal[index] = 0.0;
        g_LagScopePeak[index] = 0.0;
        g_LagScopeCalls[index] = 0;
    }
    g_LagScopeUpdated[index] = now;
    g_LagScopeTotal[index] += duration;
    g_LagScopeCalls[index]++;
    if (duration >= g_LagScopePeak[index])
    {
        g_LagScopePeak[index] = duration;
        g_LagScopePeakAt[index] = now;
        g_LagScopePeakTick[index] = tick;
        g_LagScopePeakStartTick[index] = startTick;
        g_LagScopePeakSpan[index] = span;
        g_LagScopePeakParent[index] = parent;
        g_LagScopePeakChildren[index] = children;
        strcopy(g_LagScopePeakContext[index], sizeof(g_LagScopePeakContext[]), context);
    }
    if (duration >= CHECKLAG_SLOW_CALL_MS)
    {
        int row = g_LagSlowCursor;
        if (g_LagSlowCount == CHECKLAG_SLOW_CALL_LIMIT && now - g_LagSlowAt[row] < CHECKLAG_SCOPE_WINDOW)
            g_LagSlowOverwritten++;
        g_LagSlowScope[row] = index;
        g_LagSlowTick[row] = tick;
        g_LagSlowAt[row] = now;
        g_LagSlowDuration[row] = duration;
        g_LagSlowSequence[row] = ++g_LagCallSequence;
        g_LagSlowStartTick[row] = startTick;
        g_LagSlowSpan[row] = span;
        g_LagSlowParent[row] = parent;
        g_LagSlowBoundary[row] = g_LagBoundary;
        g_LagSlowChildren[row] = children;
        strcopy(g_LagSlowContext[row], sizeof(g_LagSlowContext[]), context);
        g_LagSlowCursor = (row + 1) % CHECKLAG_SLOW_CALL_LIMIT;
        if (g_LagSlowCount < CHECKLAG_SLOW_CALL_LIMIT) g_LagSlowCount++;
    }
}

public void OnGameFrame()
{
    if (g_CheckLagMode < 2) return;
    // The gap ring is coarse on long-running servers. Rate windows below
    // use an independent high-resolution sample every sixteen intervals.
    float now = GetEngineTime();
    if (s_RoundFramePending) CheckLag_ObserveRoundBoundary(now);
    if (g_LagRateActive)
    {
        if (--g_LagRateUntilSample == 0) CheckLag_RatePulse();
        int tick = g_LagRatePreviousTick + CHECKLAG_RATE_STRIDE - g_LagRateUntilSample;
        g_LagRate.SampleFrame(now, tick, g_LagWindowLimit);
        // A later inventory event must not replace the evidence for a
        // pending drop before the one-second monitor or cooldown fires.
        if (g_LagRate.pendingTick != g_LagObservedEnd)
        {
            g_LagObservedEnd = g_LagRate.pendingTick;
            int age = g_LagObservedEnd - g_LagBatchTick;
            g_LagObservedCount = (age >= 0 && age < g_LagRate.pendingFrames) ? g_LagBatchPeak : 0;
            g_LagObservedTick = g_LagBatchTick;
        }
    }
    float gap = g_LagLastFrameAt > 0.0 ? now - g_LagLastFrameAt : 0.0;
    g_LagLastFrameAt = now;
    float minimum = g_LagRateActive ? CHECKLAG_EVIDENCE_FRAME_MS : CHECKLAG_SLOW_FRAME_MS;
    bool slow = gap >= (minimum / 1000.0) && now >= g_RoundQuietUntil && gap <= 60.0;
    // Only sampled mode correlates work between consecutive frame boundaries.
    if (g_CheckLagMode == 3)
    {
        int previousTick = g_LastFrameTick;
        g_LastFrameTick = GetGameTickCount();
        int boundary = g_LagBoundary++;
        if (!slow) return;
        g_LagFrameStartTick[g_LagFrameCursor] = previousTick;
        g_LagFrameBoundary[g_LagFrameCursor] = boundary;
        g_LagFrameHost[g_LagFrameCursor] = 0;
    }
    else
    {
        if (!slow) return;
        g_LastFrameTick = GetGameTickCount();
    }
    int row = g_LagFrameCursor;
    g_LagFrameGap[row] = gap;
    g_LagFrameAt[row] = now;
    g_LagFrameTick[row] = g_LastFrameTick;
    // Keep inventory evidence near its own tick even after the rate recovers.
    int delta = g_LastFrameTick - g_LagInventoryTick;
    g_LagFrameInventories[row] = (delta == 0 || delta == 1) ? g_LagInventoryCount : 0;
    g_LagFrameCursor = (row + 1) % CHECKLAG_FRAME_LIMIT;
    if (g_LagFrameCount < CHECKLAG_FRAME_LIMIT) g_LagFrameCount++;
}

// Consume only newly recorded gaps. A healthy one-second average can include
// catch-up ticks after a pause. Never re-alert on an old five-second peak.
void CheckLag_CheckStall(float now, float since, float rate, int hostSequence)
{
    float waitMs = -1.0, windowMs;
    if (hostSequence > 0)
    {
        int host = (g_LagHostCursor + CHECKLAG_HOST_LIMIT - 1) % CHECKLAG_HOST_LIMIT;
        waitMs = g_LagHostSamples[host].waitMs;
        windowMs = g_LagHostSamples[host].windowMs;
    }

    int slow, frameTick;
    float peak;
    int row = g_LagFrameCursor;
    for (int i = 0; i < g_LagFrameCount; i++)
    {
        if (--row < 0) row = CHECKLAG_FRAME_LIMIT - 1;
        if (g_LagFrameAt[row] <= since) break;
        if (g_LagFrameGap[row] < CHECKLAG_SLOW_FRAME_MS / 1000.0) continue;
        slow++;
        if (g_LagFrameGap[row] > peak)
        {
            peak = g_LagFrameGap[row];
            frameTick = g_LagFrameTick[row];
        }
    }
    // Three tick periods in one gap, two missed deadlines, or at least
    // 30 ms runnable but unscheduled per second of measured wall time.
    bool pressure = windowMs > 0.0 && waitMs >= windowMs * 0.03;
    if (slow < 2 && peak < 0.045 && !pressure) return;

    // One compact record per 15s. Leave the tickrate-drop cooldown untouched.
    g_LagNextStallAlertAt = now + CHECKLAG_DETAIL_INTERVAL;
    int tick = GetGameTickCount();
    float peakMs = peak * 1000.0;
    char message[320];
    FormatEx(message, sizeof(message),
        "v=4|mode=%d|alert_tick=%d|rate=%.3f|snapshot_kind=stall|frame_peak_ms=%.2f|frame_tick=%d|slow_frames=%d|runnable_wait_ms=%.2f|window_ms=%.2f|host_seq=%d",
        g_CheckLagMode, tick, rate, peakMs, frameTick, slow, waitMs, windowMs, hostSequence);
    PluginStats_Record("tick_stall", message);
    LogMessage("[CheckLag] %s", message);
    g_LastLagWasStall = true;
    g_LastLagSnapshotReady = true;
    g_LastLagAlertAt = now;
    g_LastLagAlertTick = tick;
    g_LastLagAlertRate = rate;
    g_LastLagAlertFrame = peakMs;
    g_LastLagScopeLineCount = 0;
    if (pressure)
        FormatEx(g_LastLagFrameDetail, sizeof(g_LastLagFrameDetail),
            "Main thread waited %.1f ms for CPU over %.2f s. Frames of 30 ms or more: %d.", waitMs, windowMs / 1000.0, slow);
    else
        FormatEx(g_LastLagFrameDetail, sizeof(g_LastLagFrameDetail),
            "Frame gap %.1f ms at tick #%d. Frames of 30 ms or more: %d.", peakMs, frameTick, slow);

    for (int client = 1; client <= MaxClients; client++)
    {
        if (IsClientInGame(client) && !IsFakeClient(client) && (GetUserFlagBits(client) & ADMFLAG_ROOT))
            CPrintToChat(client, "{gold}[CheckLag]{default} %s ({green}%.1f tick/s{default})", g_LastLagFrameDetail, rate);
    }
}

int CheckLag_RecentFrameRow()
{
    float now = GetEngineTime();
    int best = -1;
    for (int row = 0; row < g_LagFrameCount; row++)
        if (now - g_LagFrameAt[row] < CHECKLAG_SCOPE_WINDOW
            && (best < 0 || g_LagFrameGap[row] > g_LagFrameGap[best])) best = row;
    return best;
}

int CheckLag_FrameMeasuredCall(int frame)
{
    if (frame < 0) return -1;
    float now = GetEngineTime();
    int best = -1;
    for (int row = 0; row < g_LagSlowCount; row++)
        if (now - g_LagSlowAt[row] < CHECKLAG_SCOPE_WINDOW
            && g_LagSlowBoundary[row] == g_LagFrameBoundary[frame]
            && (best < 0 || g_LagSlowDuration[row] > g_LagSlowDuration[best])) best = row;
    return best;
}

void CheckLag_LogFrames(int alertTick)
{
    if (g_CheckLagMode != 3) return;
    bool shown[CHECKLAG_FRAME_LIMIT];
    float now = GetEngineTime();
    g_LastLagFrameDetail[0] = '\0';
    for (int rank = 0; rank < CHECKLAG_SNAPSHOT_FRAME_LIMIT; rank++)
    {
        int best = -1;
        for (int row = 0; row < g_LagFrameCount; row++)
            if (!shown[row] && now - g_LagFrameAt[row] < CHECKLAG_SCOPE_WINDOW
                && g_LagFrameGap[row] * 1000.0 >= CHECKLAG_SLOW_FRAME_MS
                && (best < 0 || g_LagFrameGap[row] > g_LagFrameGap[best])) best = row;
        if (best < 0) break;
        shown[best] = true;
        int call = CheckLag_FrameMeasuredCall(best);
        char scope[160] = "none", message[512];
        float duration = g_LagFrameGap[best] * 1000.0, measured;
        int sequence;
        if (call >= 0)
        {
            measured = g_LagSlowDuration[call]; sequence = g_LagSlowSequence[call];
            strcopy(scope, sizeof(scope), g_LagScopeNames[g_LagSlowScope[call]]);
        }
        float outside = duration > measured ? duration - measured : 0.0;
        FormatEx(message, sizeof(message),
            "v=4|mode=3|gap_clock=engine_time|alert_tick=%d|rank=%d|frame_tick=%d|previous_tick=%d|frame_ms=%.3f|budget_ms=%.3f|age_ms=%.1f|same_tick_scope=%s|scope_ms=%.3f|call_seq=%d|outside_largest_ms=%.3f|host_seq=%d",
            alertTick, rank + 1, g_LagFrameTick[best], g_LagFrameStartTick[best],
            duration, GetTickInterval() * 1000.0, (now - g_LagFrameAt[best]) * 1000.0,
            scope, measured, sequence, outside, g_LagFrameHost[best]);
        char inventory[40];
        FormatEx(inventory, sizeof(inventory), "|inventory_near_frame=%d", g_LagFrameInventories[best]);
        if (strlen(message) + strlen(inventory) < sizeof(message)) StrCat(message, sizeof(message), inventory);
        PluginStats_Record("lag_frame", message);
        LogMessage("[CheckLag][Frame] %s", message);
        if (rank == 0)
            FormatEx(g_LastLagFrameDetail, sizeof(g_LastLagFrameDetail),
                "Worst frame: %.3f ms at tick %d (work tick %d); matching interval: %s %.3f ms; outside that largest interval %.3f ms. This is not exclusive CPU attribution.",
                duration, g_LagFrameTick[best], g_LagFrameStartTick[best], scope, measured, outside);
    }
}

float CheckLag_RecentFramePeak(int &tick)
{
    int row = CheckLag_RecentFrameRow();
    tick = row < 0 ? 0 : g_LagFrameTick[row];
    return row < 0 ? 0.0 : g_LagFrameGap[row] * 1000.0;
}

int CheckLag_RecentMeasuredScope()
{
    if (g_CheckLagMode != 3) return -1;
    int best = -1;
    float now = GetEngineTime();
    for (int i = 0; i < g_LagScopeCount; i++)
        if (g_LagScopeCalls[i] > 0 && now - g_LagScopePeakAt[i] < CHECKLAG_SCOPE_WINDOW
            && (best < 0 || g_LagScopePeak[i] > g_LagScopePeak[best])) best = i;
    return best;
}

void CheckLag_LogBasicSnapshot(int tick, float current, float maximum, bool manual, bool closing = false)
{
    int row = CheckLag_RecentFrameRow();
    int frameTick = row < 0 ? 0 : g_LagFrameTick[row];
    float peak = row < 0 ? 0.0 : g_LagFrameGap[row] * 1000.0;
    g_LastLagAlertAt = GetEngineTime();
    float age = row < 0 ? -1.0 : (g_LastLagAlertAt - g_LagFrameAt[row]) * 1000.0;
    char message[512];
    FormatEx(message, sizeof(message),
        "v=4|mode=%d|alert_tick=%d|rate=%.3f|expected=%.3f|frame_peak_ms=%.2f|frame_tick=%d|window_s=5|detailed=0|scope_sampling=%s|gap_clock=engine_time|snapshot_kind=%s|frame_age_ms=%.1f",
        g_CheckLagMode, tick, current, maximum, peak, frameTick, g_CheckLagMode == 3 ? "sampled" : "off", manual ? "manual" : "automatic", age);
    if (closing) StrCat(message, sizeof(message), "|closing=1");
    CheckLag_AnnotateRate(message, sizeof(message), manual);
    PluginStats_Record(manual ? "lag_manual_snapshot" : "tickrate_drop", message, manual ? 0.0 : current);
    LogMessage("[CheckLag] %s", message);
    g_LastLagAlertTick = tick;
    g_LastLagAlertRate = current;
    g_LastLagAlertFrame = peak;
    g_LastLagScopeLineCount = 0;
    g_LastLagWasStall = false;
    g_LastLagSnapshotReady = true;
    FormatEx(g_LastLagFrameDetail, sizeof(g_LastLagFrameDetail),
        "Coarse frame-gap estimate %.2f ms at tick %d. No callback attribution in this snapshot; mode 3 samples detail.", peak, frameTick);
}

void CheckLag_LogSnapshot(int alertTick, float current, float maximum, int measured, bool manual = false)
{
    if (g_CheckLagMode < 2) return;
    // Basic mode is one record. Detailed mode adds at most seven records per
    // 15s, rather than flooding the asynchronous statistics/database service.
    if (g_CheckLagMode == 2 || GetEngineTime() < g_LagNextDetailedAt)
    {
        CheckLag_LogBasicSnapshot(alertTick, current, maximum, manual);
        return;
    }
    g_LagNextDetailedAt = GetEngineTime() + CHECKLAG_DETAIL_INTERVAL;
    float now = GetEngineTime(), loss, choke;
    int frameTick, humans, bots;
    float framePeak = CheckLag_RecentFramePeak(frameTick);
    int entities = GetEntityCount();
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client)) continue;
        if (IsFakeClient(client))
        {
            if (!IsClientReplay(client) && !IsClientSourceTV(client)) bots++;
            continue;
        }
        humans++;
        float l = GetClientAvgLoss(client, NetFlow_Outgoing), h = GetClientAvgChoke(client, NetFlow_Outgoing);
        if (l > loss) loss = l;
        if (h > choke) choke = h;
    }
    // Keep the compact headline under the statistics provider's 512-byte cap.
    // Full scope names/context remain in the separately bounded detail rows.
    char message[512], scope[64] = "none";
    float peak;
    int calls;
    if (measured >= 0)
    {
        strcopy(scope, sizeof(scope), g_LagScopeNames[measured]);
        peak = g_LagScopePeak[measured];
        calls = g_LagScopeCalls[measured];
    }
    FormatEx(message, sizeof(message),
        "v=4|mode=3|alert_tick=%d|rate=%.3f|expected=%.3f|snapshot_kind=%s|sample_stride=16|detailed=1|frame_peak_ms=%.2f|frame_tick=%d|humans=%d|bots=%d|entities=%d|loss_pct=%.2f|choke_pct=%.2f|measured=%s|peak_ms=%.3f|calls=%d|dropped_scopes=%d|overwritten_calls=%d|measured_role=sampled_context",
        alertTick, current, maximum, manual ? "manual" : "automatic", framePeak, frameTick,
        humans, bots, entities, loss * 100.0, choke * 100.0,
        scope, peak, calls, g_LagScopeDropped, g_LagSlowOverwritten);
    CheckLag_AnnotateRate(message, sizeof(message), manual);
    PluginStats_Record(manual ? "lag_manual_snapshot" : "tickrate_drop", message, manual ? 0.0 : current);
    LogMessage("[CheckLag] %s", message);
    g_LastLagAlertTick = alertTick;
    g_LastLagAlertAt = now;
    g_LastLagAlertRate = current;
    g_LastLagAlertFrame = framePeak;
    g_LastLagScopeLineCount = 0;
    g_LastLagWasStall = false;
    g_LastLagSnapshotReady = true;
    CheckLag_LogFrames(alertTick);
    if (g_LagHostReady)
    {
        int host = (g_LagHostCursor + CHECKLAG_HOST_LIMIT - 1) % CHECKLAG_HOST_LIMIT;
        CheckLag_HostLog(g_LagHostSamples[host].sequence, alertTick, 0);
    }

    // Bounded, queued telemetry only on alerts. Nested inclusive timings must
    // not be summed as exclusive CPU time. Bucket/peak ages show freshness.
    bool shown[CHECKLAG_SCOPE_LIMIT];
    for (int rank = 0; rank < CHECKLAG_SNAPSHOT_SCOPE_LIMIT; rank++)
    {
        int best = -1;
        for (int i = 0; i < g_LagScopeCount; i++)
            if (!shown[i] && g_LagScopeCalls[i] > 0 && now - g_LagScopeUpdated[i] < CHECKLAG_SCOPE_WINDOW
                && now - g_LagScopePeakAt[i] < CHECKLAG_SCOPE_WINDOW
                && (best < 0 || g_LagScopePeak[i] > g_LagScopePeak[best])) best = i;
        if (best < 0) break;
        shown[best] = true;
        FormatEx(message, sizeof(message),
            "v=3|alert_tick=%d|rank=%d|scope=%s|total_ms=%.3f|calls=%d|peak_ms=%.3f|peak_tick=%d|peak_age_ms=%.1f|bucket_age_ms=%.1f|start_tick=%d|span_id=%d|parent_id=%d|children_ms=%.3f|remainder_ms=%.3f|context=%s",
            alertTick, rank + 1, g_LagScopeNames[best], g_LagScopeTotal[best],
            g_LagScopeCalls[best], g_LagScopePeak[best], g_LagScopePeakTick[best],
            (now - g_LagScopePeakAt[best]) * 1000.0, (now - g_LagScopeStarted[best]) * 1000.0,
            g_LagScopePeakStartTick[best], g_LagScopePeakSpan[best], g_LagScopePeakParent[best],
            g_LagScopePeakChildren[best],
            CheckLag_UninstrumentedRemainder(g_LagScopePeak[best], g_LagScopePeakChildren[best]),
            g_LagScopePeakContext[best]);
        PluginStats_Record("lag_scope_snapshot", message);
        LogMessage("[CheckLag][Scope] %s", message);
        FormatEx(g_LastLagScopeLines[g_LastLagScopeLineCount++], sizeof(g_LastLagScopeLines[]),
            "%s: %.3f ms peak / %.3f ms total / %d calls; peak_tick=%d; %s",
            g_LagScopeNames[best], g_LagScopePeak[best], g_LagScopeTotal[best],
            g_LagScopeCalls[best], g_LagScopePeakTick[best], g_LagScopePeakContext[best]);
    }
    bool callsShown[CHECKLAG_SLOW_CALL_LIMIT];
    for (int rank = 0; rank < CHECKLAG_SNAPSHOT_CALL_LIMIT; rank++)
    {
        int best = -1;
        for (int i = 0; i < g_LagSlowCount; i++)
            if (!callsShown[i] && now - g_LagSlowAt[i] < CHECKLAG_SCOPE_WINDOW
                && (best < 0 || g_LagSlowDuration[i] > g_LagSlowDuration[best])) best = i;
        if (best < 0) break;
        callsShown[best] = true;
        FormatEx(message, sizeof(message),
            "v=3|alert_tick=%d|seq=%d|scope=%s|ms=%.3f|end_tick=%d|start_s=%.3f|end_s=%.3f|age_ms=%.1f|start_tick=%d|span_id=%d|parent_id=%d|children_ms=%.3f|remainder_ms=%.3f|context=%s",
            alertTick, g_LagSlowSequence[best], g_LagScopeNames[g_LagSlowScope[best]],
            g_LagSlowDuration[best], g_LagSlowTick[best],
            g_LagSlowAt[best] - g_LagSlowDuration[best] / 1000.0, g_LagSlowAt[best],
            (now - g_LagSlowAt[best]) * 1000.0, g_LagSlowStartTick[best],
            g_LagSlowSpan[best], g_LagSlowParent[best], g_LagSlowChildren[best],
            CheckLag_UninstrumentedRemainder(g_LagSlowDuration[best], g_LagSlowChildren[best]),
            g_LagSlowContext[best]);
        PluginStats_Record("lag_slow_call", message);
        LogMessage("[CheckLag][Call] %s", message);
    }
}

public Action Command_LagSnapshot(int client, int args)
{
    if (g_CheckLagMode < 2)
    {
        ReplyToCommand(client, "[CheckLag] Use sm_checklag_mode 2 for basic snapshots or 3 for sampled detail.");
        return Plugin_Handled;
    }
    int tick = GetGameTickCount();
    CheckLag_LogSnapshot(tick, PluginStats_GetObservedTickrate(), PluginStats_GetExpectedTickrate(),
        CheckLag_RecentMeasuredScope(), true);
    ReplyToCommand(client, "[CheckLag] Manual snapshot saved for Tick #%d (not a tickrate-drop event).", tick);
    return Plugin_Handled;
}

public Action Command_LagDetails(int client, int args)
{
    if (g_CheckLagMode < 2)
    {
        ReplyToCommand(client, "[CheckLag] Use sm_checklag_mode 2 for cheap frame evidence or 3 for sampled callback detail.");
        return Plugin_Handled;
    }
    ReplyToCommand(client,"[CheckLag] Rolling 64/192 frames %.3f/%.3f TPS, target %.2f, pending %.3f at tick %d (zero means unavailable).",
        g_LagRate.shortTPS, g_LagRate.longTPS, CheckLag_EffectiveTarget(), g_LagRate.pendingRate, g_LagRate.pendingTick);
    if (g_LastLagSnapshotReady)
    {
        if (g_LastLagWasStall)
        {
            ReplyToCommand(client, "[CheckLag] Stall at tick #%d (%.1f s ago), %.1f tick/s. %s",
                g_LastLagAlertTick, GetEngineTime() - g_LastLagAlertAt, g_LastLagAlertRate, g_LastLagFrameDetail);
            return Plugin_Handled;
        }
        ReplyToCommand(client, "[CheckLag] Saved alert Tick #%d (%.1f seconds ago): %.1f tick/s; recent frame peak %.1f ms. Inclusive times:",
            g_LastLagAlertTick, GetEngineTime() - g_LastLagAlertAt, g_LastLagAlertRate, g_LastLagAlertFrame);
        if (g_LastLagFrameDetail[0]) ReplyToCommand(client, "[CheckLag] %s", g_LastLagFrameDetail);
        if (g_CheckLagMode == 2) return Plugin_Handled;
        ReplyToCommand(client, "[CheckLag] Sampled five-second context, not exclusive CPU attribution. Host samples cover one second, not one frame.");
        int count = g_LastLagScopeLineCount < 12 ? g_LastLagScopeLineCount : 12;
        for (int i = 0; i < count; i++) ReplyToCommand(client, "  %s", g_LastLagScopeLines[i]);
        ReplyToCommand(client, "[CheckLag] Full snapshot is stored in plugin_statistics_events and SourceMod logs; join on session + alert_tick.");
        return Plugin_Handled;
    }
    int frameTick;
    float framePeak = CheckLag_RecentFramePeak(frameTick);
    ReplyToCommand(client, "[CheckLag] Recent server frame peak: %.1f ms (tick %d). Live inclusive timings:", framePeak, frameTick);
    bool shown[CHECKLAG_SCOPE_LIMIT];
    float now = GetEngineTime();
    for (int rank = 0; rank < 8; rank++)
    {
        int best = -1;
        for (int i = 0; i < g_LagScopeCount; i++)
            if (!shown[i] && g_LagScopeCalls[i] > 0 && now - g_LagScopeUpdated[i] < CHECKLAG_SCOPE_WINDOW
                && (best < 0 || g_LagScopeTotal[i] > g_LagScopeTotal[best])) best = i;
        if (best < 0) break;
        shown[best] = true;
        ReplyToCommand(client, "  %s: %.3f ms total / %d calls; %.3f ms peak; %s",
            g_LagScopeNames[best], g_LagScopeTotal[best], g_LagScopeCalls[best],
            g_LagScopePeak[best], g_LagScopePeakContext[best]);
    }
    if (CheckLag_RecentMeasuredScope() < 0)
        ReplyToCommand(client, "  No recent instrumented scopes. Other plugins, engine or I/O can still cause stalls.");
    return Plugin_Handled;
}
