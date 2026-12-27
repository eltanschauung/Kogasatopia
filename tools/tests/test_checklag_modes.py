"""Offline policy checks; in-engine regression probe covers actual execution."""
from pathlib import Path
import re
import unittest

ROOT=Path(__file__).resolve().parents[2]/'tf/addons/sourcemod/scripting'
def source(name): return (ROOT/name).read_text()
def uncomment(text): return re.sub(r'//[^\n]*|/\*.*?\*/','',text,flags=re.S)
def body(text,name):
    start=text.index('{',text.index(name))
    depth=0
    for index in range(start,len(text)):
        depth += (text[index]=='{')-(text[index]=='}')
        if not depth: return text[start+1:index]
    raise AssertionError('Unbalanced source')
MAIN=source('checklag.sp')
DIAG=source('checklag_diagnostics.inc')
MODE=source('checklag_mode.inc')
HOST=source('checklag_host.inc')
PERF=source('include/kogasa_performance.inc')
def constant(text,name): return float(re.search(r'#define '+name+r' ([0-9.]+)',text)[1])

class ModePolicy(unittest.TestCase):
    def test_default_and_reload_bound(self):
        self.assertIn('CreateConVar("sm_checklag_mode", "1"',MAIN)
        self.assertIn('SetBounds(ConVarBound_Upper, true, 3.0)',MAIN)
    def test_mode_two_cannot_enable_producers(self):
        enabled=body(MODE,'Native_CheckLagIsProfilingEnabled')
        self.assertIn('g_CheckLagMode == 3',enabled)
        self.assertIn('CHECKLAG_PROFILE_STRIDE',enabled)
        self.assertLess(enabled.index('g_CheckLagMode == 3'),enabled.index('GetGameTickCount()'))
        native=body(DIAG,'Native_CheckLagRecordScope')
        self.assertLess(native.index('g_CheckLagMode != 3'),native.index('GetNativeString'))
    def test_no_expensive_work_on_frame_path(self):
        frame=uncomment(body(DIAG,'public void OnGameFrame()'))
        for forbidden in ['Profiler','CheckLag_SelfBegin','CheckLag_HostPoll','OpenFile','PluginStats_Record','FormatEx','LogMessage','StringMap']:
            self.assertNotIn(forbidden,frame)
        self.assertIn('CHECKLAG_SLOW_FRAME_MS',frame)
        basic=frame[frame.index('else'):]
        self.assertLess(basic.index('if (!slow) return'),basic.index('GetGameTickCount()'))
    def test_inventory_profiling_is_detached_outside_mode_three(self):
        diagnostics=source('weapons/inventory_diagnostics.sp')
        begin=body(PERF,'stock int KogasaPerfBegin(')
        self.assertLess(begin.index('!g_KogasaPerfActive'),begin.index('GetGameTickCount()'))
        self.assertIn('KogasaPerfSetActive(s_CheckLagMode != null && s_CheckLagMode.IntValue == 3)',diagnostics)
        refresh=body(diagnostics,'public void WeaponsInventoryDiagnostics_Refresh(')
        self.assertLess(refresh.index('s_CheckLagMode.IntValue != 3'),refresh.index('WeaponsInventoryDiagnostics_Shutdown()'))
        self.assertLess(refresh.index('return;'),refresh.index('DynamicDetour.FromConf'))
    def test_basic_snapshot_precedes_detailed_work(self):
        snapshot=body(DIAG,'void CheckLag_LogSnapshot(')
        self.assertLess(snapshot.index('g_CheckLagMode == 2'),snapshot.index('GetClientAvgLoss'))
        basic=uncomment(body(DIAG,'void CheckLag_LogBasicSnapshot('))
        self.assertEqual(basic.count('PluginStats_Record('),1)
        self.assertNotRegex(basic,r'GetClient|HostPoll|GetEntityCount')
    def test_kernel_sampling_cannot_cascade_during_stalls(self):
        poll=uncomment(body(HOST,'int CheckLag_HostPoll('))
        self.assertIn('g_CheckLagMode != 3',poll)
        self.assertIn('if (now < g_LagHostNextAt) return 0;',poll)
        self.assertNotIn('!stalled',poll)
        self.assertEqual(constant(HOST,'CHECKLAG_HOST_INTERVAL'),1)
    def test_round_tail_records_once_without_chat(self):
        close=body(MAIN,'void CheckLag_FinishActiveWindow()')
        self.assertIn('g_LagRate.pendingFrames > 0',close)
        self.assertIn('!g_LagRateActive',close)
        self.assertLess(close.index('CheckLag_LogBasicSnapshot'),close.index('CheckLag_RateStop'))
        self.assertNotRegex(close,r'PrintToChat|HostPoll|GetClient|CheckLag_LogSnapshot')
        self.assertIn('CheckLag_FinishActiveWindow()',body(MAIN,'public void OnMapEnd()'))
        self.assertIn('CheckLag_FinishActiveWindow()',body(MAIN,'public void Event_RoundQuietPeriod('))
        self.assertIn('CheckLag_FinishActiveWindow()',body(MAIN,'Action CheckLag_MonitorTickrate()'))
        self.assertIn('closing=1',body(DIAG,'void CheckLag_LogBasicSnapshot('))

    def test_quiet_transition_is_separate_from_live_alerts(self):
        record=uncomment(body(DIAG,'Action CheckLag_SaveRoundSample('))
        self.assertIn('generation != s_RoundGeneration',record)
        self.assertIn('s_RoundInventory < 10 && s_RoundInterval < 25.0',record)
        self.assertIn('PluginStats_Record("lag_round_start"',record)
        self.assertNotRegex(record,r'PrintToChat|tickrate_drop|g_NextAdminAlertAt|HostPoll')
        frame=uncomment(body(DIAG,'static void CheckLag_ObserveRoundBoundary('))
        self.assertNotRegex(frame,r'PluginStats_Record|OpenFile|FormatEx|LogMessage|MaxClients')
        self.assertIn('elapsed == 1',frame)
        self.assertIn('CheckLag_CancelRoundSample()',body(DIAG,'void CheckLag_ResetFrames()'))

    def test_per_tick_and_output_budgets(self):
        self.assertEqual(constant(DIAG,'CHECKLAG_SCOPE_TICK_BUDGET'),32)
        self.assertIn('g_KogasaPerfStarts >= 32',PERF)
        self.assertIn('milliseconds >= 0.25',PERF)
        detail_events=1+constant(DIAG,'CHECKLAG_SNAPSHOT_FRAME_LIMIT')+1+constant(DIAG,'CHECKLAG_SNAPSHOT_SCOPE_LIMIT')+constant(DIAG,'CHECKLAG_SNAPSHOT_CALL_LIMIT')+2
        self.assertLessEqual(detail_events,10)
        self.assertGreaterEqual(constant(DIAG,'CHECKLAG_DETAIL_INTERVAL'),15)
    def test_mode_one_and_two_share_producer_fast_path(self):
        begin=body(PERF,'stock int KogasaPerfBegin()')
        self.assertEqual(begin.count('CheckLag_IsProfilingEnabled()'),1)
        self.assertLess(begin.index('tick != g_KogasaPerfCachedTick'),begin.index('CheckLag_IsProfilingEnabled()'))
        self.assertLess(begin.index('!g_KogasaPerfEnabled'),begin.index('.Start()'))
    def test_frame_boundaries_do_not_reuse_stale_calls(self):
        reset=uncomment(body(DIAG,'void CheckLag_ResetFrames()'))
        self.assertNotIn('g_LagBoundary = 0',reset)
        match=body(DIAG,'int CheckLag_FrameMeasuredCall(')
        self.assertIn('now - g_LagSlowAt[row] < CHECKLAG_SCOPE_WINDOW',match)
        self.assertIn('g_LagSlowBoundary[row] == g_LagFrameBoundary[frame]',match)
    def test_sampling_budget_is_bounded(self):
        stride=int(constant(DIAG,'CHECKLAG_PROFILE_STRIDE'))
        budget=int(constant(DIAG,'CHECKLAG_SCOPE_TICK_BUDGET'))
        def sampled(tick):
            return tick % stride == (tick // stride * 5) % stride
        self.assertEqual({t%stride for t in range(stride**2) if sampled(t)},set(range(stride)))
        for start in range(stride**2):
            self.assertLessEqual(sum(sampled(t) for t in range(start,start+66))*budget,160)

    def test_stall_policy_replays_scheduler_and_frame_windows(self):
        # Replay the actual numeric comparisons in the SourcePawn monitor.
        stall=body(DIAG,'void CheckLag_CheckStall(')
        fraction=float(re.search(r'waitMs >= windowMs [*] ([0-9.]+)',stall)[1])
        count,seconds=re.search(r'slow < (\d+) && peak < ([0-9.]+)',stall).groups()
        def alerts(gaps,wait=-1,window=0):
            slow=[g for g in gaps if g>=constant(DIAG,'CHECKLAG_SLOW_FRAME_MS')]
            return (len(slow)>=int(count) or max(slow,default=0)>=1000*float(seconds)
                    or (window>0 and wait>=window*fraction))
        for wait in (1.39,10.56,1.08,1.0,0.5,1.83,4.16,5.42,0.34):
            self.assertFalse(alerts([],wait,1000))
        for wait in (44.05,147.43):
            self.assertTrue(alerts([],wait,1000))
        self.assertTrue(alerts([],191.48,2000))
        self.assertFalse(alerts([],31,2000))
        self.assertFalse(alerts([30]))
        self.assertTrue(alerts([30,31]))
        self.assertTrue(alerts([45]))
        self.assertFalse(alerts([15,17],-1,1000))
        self.assertIn('g_LagFrameAt[row] <= since',stall)
        self.assertIn('now + CHECKLAG_DETAIL_INTERVAL',stall)
        self.assertNotIn('g_NextAdminAlertAt =',stall)
        self.assertEqual(stall.count('PluginStats_Record('),1)
        self.assertNotRegex(stall,r'GetClientAvg|HostPoll|OpenFile|LogSnapshot')
        self.assertIn('if (delay > 0.0)',HOST)
        self.assertNotIn('g_LagHostWaitEnabled',HOST)
        monitor=body(MAIN,'Action CheckLag_MonitorTickrate()')
        self.assertEqual(monitor.count('CheckLag_HostPoll('),1)
        self.assertIn('g_CheckLagMode >= 2 && now >= g_LagNextStallAlertAt',monitor)

if __name__=='__main__': unittest.main()
