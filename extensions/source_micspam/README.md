# Source Micspam for TF2

Whale Concert broadcasts music over the existing SourceTV slot. No mic key or extra player slot is required. Each listener can type `mute` or `!mute` in either chat to toggle a private 12-hour clientprefs cookie. Targeted admin commands keep their normal meaning. The companion change in filters prevents manual chat relay of these two commands.

## Build and install

Use the same Linux x86 TF2 SDK, Metamod, SourceMod SDKTools and AMBuild checkout as the dedicated server, with Clang multilib, 32-bit libopus.so.0 and zlib. Run `bash build.sh` here. Install `build/source_micspam.ext.2.tf2/linux-x86/source_micspam.ext.2.tf2.so` into the SourceMod extensions directory. Compile source_micspam.sp and filters.sp with the server's spcomp and includes and install both SMX files in plugins. Keep clientprefs enabled and create the service account's ~/.local/state directory if absent.

The default game port is 27015. Other ports require LAN mode for isolated testing. Enable SourceTV, sv_voiceenable and sv_voicecodec steam. The socket directory must be private (0700). Only the same OS user can connect to ~/.local/state/whale-concert/micspam-27015.sock. The most recent local publisher replaces the previous connection. Use SSH with a verified host and an authorized key. Never expose the socket to the network.

## Operation

- `sm_source_micspam` gates delivery. `sm_source_micspam_account` identifies the publisher's Steam account for mute checks, RTV and track attribution. Authentication is through SSH. Leaving TF2 does not disconnect the desktop stream.
- `sm_sourcemic` shows transport state, the last speaker slot and recipient count, cumulative frames, sends, queue drops and personal mute time. Sleeping servers can remove SourceTV. Delivery requires a real connected TV client, active recipients with loaded cookies, and permission to hear that slot.
- Input is 24 kHz mono signed little-endian 16-bit PCM. One 20 ms Opus audio frame at an 80 kb/s target is encoded once for all eligible listeners. The Steam voice header uses the engine's game server Steam ID, separate from the publisher's mic. Until a valid server ID is available the bridge drains input without broadcasting. Each connection has a separate 16-bit packet index. Mutes and publisher pauses do not consume indexes. The console version of `sm_sourcemic` reports identity availability, skipped frames while waiting for the ID, and failed send requests separately from queue drops. Sustained silence is skipped. The receiver drops queued audio to bound latency.
- Test on a private server with a known tone in VLC. Verify the SourceTV HUD and tone in captured TF2 audio, toggle both commands, reload the plugin while muted and recheck the expiry. Check a targeted admin mute separately. Use silence to check production connectivity.

## Packet regression test

Run `bash tests/voice.sh >/dev/null` on the build host. The test exercises the extension's real encoder and TF2 bit buffers for 66,000 frames with 32 simulated recipients, checking CRCs, sequence rollover, join and mute gaps, slot reuse, a publisher reconnect and a rejected send. Stdout contains the first 36 seconds of one simulated listener's test packets for offline decoder checks. It never connects to a running server.

The 1.2 bridge uses 80 kb/s constant bitrate (222 bytes per Steam packet),
six frames of initial buffering and bounded drift correction. The server
console sm_sourcemic reports input underflows, rebuffer events, late game
ticks and queue depth. A hibernating server can drop input without listeners.
These counters do not measure client UDP loss or local mixer underruns.

## Listener recovery (extension 1.3 and plugin 1.9)

For up to three consecutive rejected sends shortly after a successful send,
skip the missing sequence numbers on the next packet. Steam can then account
for those missing 20 ms intervals. Four consecutive failures within 120 ms
of the last success pause that listener for 750 ms, at most once per minute.
Long pauses resume without a sequence jump. Other listeners keep playing.

Use `!musicfix` or `sm_musicfix` to pause only your delivery for one second
and let the client drain its voice buffer. It requires recent playback and
has a ten-second cooldown. It never modifies cookies or forces a client command.
Normal permission checks apply to every resumed frame. Install filters.smx
with the plugin to keep the command private.

Run `sm_sourcemic` in the server console during an incident. Compare failed
sends, signalled gaps, automatic drains and manual requests by user ID.
Outgoing loss and choke are connection-wide estimates. Successful server
sends do not establish client receipt or mixer health.

Version 1.3.1 with plugin 1.9.1 allows up to 30 seconds without input
and accepts fresh data even after the game thread paused during a map load.
During broadcasts, SourceMod logs "Music health" every ten game seconds.
Compare the longest successful input interval with the longest pump interval:
both increase during server stalls. Peak is absolute pre-encode PCM (0–32768).
Drops are discarded input frames, rejects are failed server sends, and the
network estimates are maxima across recent listeners, not measured audio loss.
Drain totals are lifetime counts for currently sampled listeners. A manual
refresh logs the transient user ID and connection metrics, not audio.

## Sample pacing and track transitions (extension 1.4, plugin 1.10)

Steam returned 882 samples per 20 ms message at 44.1 kHz in testing. The
Linux TF2 interpolator queued 881. The default send interval is therefore
881/44100 s, still limited to one packet per game tick. Set
`sm_source_micspam_compensate 0` for the original 20 ms pacing. This
corrects long-term drift, not network loss. Deadlines can catch up after
short game stalls but rebase after 160 ms of lateness.

Whale Concert inserts 13 PCM frames of alternating +1/-1 samples when
VLC switches tracks. The bridge consumes these before rate adjustment,
holds voice packets for at least 250 ms, and restarts the encoder without
skipping listener sequence numbers. This only drains music; it never
disconnects SourceTV or restarts recording. Check the cumulative track
drains with `sm_sourcemic` in the server console. A drain is not an
acknowledgement that every client reset its mixer.
