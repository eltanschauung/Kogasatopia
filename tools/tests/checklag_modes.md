# CheckLag 1.8.3

The default is still `sm_checklag_mode 1`. Use mode 2 for rolling detection in ordinary play. Use mode 3 when callback and scheduler evidence is useful.

| Mode | Collection | Reporting |
|---|---|---|
| 0 | Disabled | No automatic alerts |
| 1 | The one-second Plugin Statistics estimate | Legacy 62 TPS warning threshold |
| 2 | Rolling rates, frame gaps and aggregate inventory activity | Compact alert with recent frame and loadout evidence |
| 3 | Mode 2 plus sampled callback spans and host counters | Bounded timing, host and network detail |

## Rate detection

The default rolling target is 66 TPS. `sm_checklag_min_tps` is capped at 99.5 percent of the engine target to allow for lower-tickrate configurations. An independent high-resolution clock covers four and twelve consecutive 16-frame blocks. On a 15 ms TF2 server these cover about one and three seconds. Every frame also checks the last 66 intervals using the engine time already read by the gap observer. The latter check catches a missed deadline that would otherwise disappear during catch-up ticks. A drop in any eligible 66-frame window is latched. The high-resolution short path requires two samples close to target, or one below 64 TPS. The longer path checks the full 192-frame measurement.

The monitor runs once per simulated second. It retains the worst pending measurement through the four-second notification cooldown. A long-lived low rate can produce one alert for an entire episode. When a round or map ends, a pending observation produces one compact log entry marked `closing=1` without another chat message. Explicit mode or target changes discard old state. Map and round starts, suspension and discontinuous simulation ticks also reset affected state. Active play during the initial quiet period can contribute data. Notifications wait until the quiet period ends. The DGM round native remains authoritative when available. Standalone TF2 installations can fall back to the engine round state with connected clients.

The frame ring retains gaps from 20 ms for context during active sampling. Only gaps of at least 30 ms count toward the separate stall rule. With an otherwise healthy rate, two such gaps between polls or a single gap of at least 45 ms can trigger `tick_stall`. Mode 3 also detects runnable wait of at least three percent of a measured host window. This path has a separate 15-second cooldown. A process-wide counter or a nearby loadout alone does not prove causation.

## Round transitions

Modes 2 and 3 separately retain the first frame after teamplay_round_start. If the same round-start tick had at least ten inventory applications or the frame interval reached 25 ms, a delayed timer writes one `lag_round_start` record. It has `round_tick`, `frame_tick`, `inventory_count` and a coarse `frame_ms`. A missing or discontinuous frame reports zero. This record stays separate from gameplay rates, has no chat output and cannot consume the gameplay alert cooldown. No player or file scans occur in its frame callback.

## Reading the data

- `rate` is the reported TPS. Plugin Statistics 1.1.1 gives this same value to the numeric rate column for a measured CheckLag drop. Ordinary periodic samples and session aggregates remain independent. Older two-argument producers still work.
- `alert_tick` is the notification time. `rate_end_tick` and `rate_frames` identify the worst sampled interval. If several 66-frame windows were combined, `low_windows`, `first_low` and `last_low` describe their count and range. Overlapping windows share ticks.
- `inventory_count` and `inventory_tick` identify a nearby burst of post-inventory events when available. `inventory_near_frame` is contextual. Inventory events count applications and can include bots. They are not unique player counts.
- `frame_peak_ms` reports the largest retained gap in the last five seconds. Zero means the ring has no qualifying gap. It can be zero during a smooth slowdown. `frame_tick` can differ from the end of the measured rate window. Engine time uses single-precision seconds, so a value right at the cutoff can differ slightly from an independent profiler.
- The monitor is disabled outside active gameplay. Mode 0, gaps between telemetry samples and unobserved code paths all limit historical inference.

## Overhead and diagnostics

The rate rings have fixed capacity. No formatting, network operations or file reads happen inside the per-frame rate path. The high-resolution clock is reused, with a sample every 16 frames. Mode 2 does not enable producer timing or kernel reads. Mode 3 rotates its sampling phase across blocks. It accepts up to 32 timing starts from a producer on an admitted tick and up to 32 submitted spans on the receiving tick. Spans below 0.25 ms are omitted. A missing sampled callback does not rule out a cost. Timings can nest and must not be added.

The optional inventory stage detours attach only in mode 3 when `sm_weapons_inventory_diagnostics` is enabled. SourceMod installs or removes these on the next frame. Host sampling is limited to once a second. A missing counter reports -1. No external profiler is launched.

Server administrators can inspect `sm_lagdetails`, `sm_lagself`, `sm_lagsnapshot`, `sm_weapons_visual_status`, `sm_weapons_loadout_status` and `sm_weapons_ext_status`. Manual snapshots are distinct from automatic alerts. The self report excludes the continuous frame path. The test kit measures that path separately.
