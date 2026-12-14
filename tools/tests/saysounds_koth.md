# SaySounds final countdown regression

Use a disposable TF2 server with SourceMod, SaySounds and a valid precached
countdown replacement. Use an active round with waiting for players over.
Keep the server console visible and count only SaySounds countdown messages
with phase `live`. Client audio checks need a listening player. Bots can
contest the point but are excluded from sound delivery.

The reference is [Valve's teamplay_round_timer.cpp](https://github.com/ValveSoftware/source-sdk-2013/blob/master/src/game/shared/teamplay_round_timer.cpp).
Check `CalculateOutputMessages`, `ClientThink` and `SendTimeWarning`.
The last five thresholds are 6, 5, 4, 3 and 2 seconds remaining. A paused
timer should retain its unspent warnings.

## Two clocks on koth_viaduct

On the isolated server, enable cheats for entity inputs. Keep both teams
off the point during the input test. During preround or waiting for players
the game can recreate the timers, so wait until the round is running.

```text
sv_cheats 1
ent_fire zz_red_koth_timer SetTime 7
ent_fire zz_blue_koth_timer SetTime 7
ent_fire tf_gamerules SetRedKothClockActive
```

1. After RED's 5, run `ent_fire tf_gamerules SetBlueKothClockActive`.
   BLU should start with its own 5. Switch back to RED after BLU's 5.
   RED should continue at 4. Switch again and expect BLU's 4.
2. Pause both with `ent_fire team_round_timer Pause`. Check that no cues fire.
   Check the two gamerules handles independently of the HUD timer, which can
   be zero. Both clocks should have `m_bAutoCountdown` clear while suppressed.
3. Unload SaySounds. Both previously enabled values should return to 1.
   Load it again and resume one clock. No cue should repeat. Repeat the
   test with a clock whose automatic countdown was disabled before loading
   SaySounds. That clock must stay silent and disabled.
4. Set both clocks to 12 and verify suppression releases. Set the active
   clock to 7. Run `sm plugins reload saysounds` between 5 and 4. Expect
   4, 3, 2, 1 once each. Reset to 7 again and expect a fresh sequence.
   Shortening a paused clock to 3 should only arm 3, 2 and 1.
5. Restart the round to reset ownership. Capture the point normally. Have
   the opposing team start capturing while the active timer has seven seconds
   left. Keep the point contested until overtime. Verify no repeats at zero.
   Complete the recapture and check that the other clock runs independently.
6. With real clients, check that an opted-in listener hears the configured
   sample and an opted-out listener hears the stock warning once per threshold.

## HUD control

Change to `cp_process_final`, start the round and run
`ent_fire team_round_timer SetTime 7`. Expect one sequence from the HUD
timer. Extend it to 60 seconds and verify automatic countdown is restored.
Check for SourceMod exceptions after the map change and plugin reloads.
