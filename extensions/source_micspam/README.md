# Source Micspam for TF2

Whale Concert broadcasts music over the existing SourceTV slot. No mic key or extra player slot is required. Each listener can type `mute` or `!mute` in either chat to toggle a private 12-hour clientprefs cookie. Targeted admin commands keep their normal meaning. The companion change in filters prevents manual chat relay of these two commands.

## Build and install

Use the same Linux x86 TF2 SDK, Metamod, SourceMod SDKTools and AMBuild checkout as the dedicated server, with Clang multilib, 32-bit libopus.so.0 and zlib. Run `bash build.sh` here. Install `build/source_micspam.ext.2.tf2/linux-x86/source_micspam.ext.2.tf2.so` into the SourceMod extensions directory. Compile source_micspam.sp and filters.sp with the server's spcomp and includes and install both SMX files in plugins. Keep clientprefs enabled and create the service account's ~/.local/state directory if absent.

The default game port is 27015. Other ports require LAN mode for isolated testing. Enable SourceTV, sv_voiceenable and sv_voicecodec steam. The socket directory must be private (0700). Only the same OS user can connect to ~/.local/state/whale-concert/micspam-27015.sock. The most recent local publisher replaces the previous connection. Use SSH with a verified host and an authorized key. Never expose the socket to the network.

## Operation

- `sm_source_micspam` gates delivery. `sm_source_micspam_account` identifies the publisher's Steam account for encoding and mute checks. Authentication is through SSH. Leaving TF2 does not disconnect the desktop stream.
- `sm_sourcemic` shows transport state, the last speaker slot and recipient count, cumulative frames, sends, queue drops and personal mute time. Sleeping servers can remove SourceTV. Delivery requires a real connected TV client, active recipients with loaded cookies, and permission to hear that slot.
- Input is 24 kHz mono signed little-endian 16-bit PCM. One 20 ms Opus audio frame at an 80 kb/s target is wrapped as Steam voice and reused for all eligible listeners. Sustained silence is skipped. The receiver drops queued audio to bound latency.
- Test on a private server with a known tone in VLC. Verify the SourceTV HUD and tone in captured TF2 audio, toggle both commands, reload the plugin while muted and recheck the expiry. Check a targeted admin mute separately. Use silence to check production connectivity.
