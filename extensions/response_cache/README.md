# TF2 Response Build Cache

This optional SourceMod extension targets the Linux x86 TF2 server. While TF2
builds a custom response system, it searches the same criteria set millions of
times. Memoize only the index (including a miss) for an exact criterion name
in that build. The scope belongs to the calling thread and ends when the
builder returns. Responses, scores, criteria values and engine strings are
never reused between builds. Other sets, long names and collisions fall back
to the original lookup.

## Build and install

From this directory, run:

    SM_SDK=/path/to/sourcemod bash src/build.sh /tmp/response-cache

Use a SourceMod 1.12 checkout with its submodules, a C++17 compiler and 32-bit
Linux development libraries. The build uses SourceMod's bundled SafetyHook
and Zydis. Install the release output in addons/sourcemod/extensions alongside
response_cache.autoload, and response_cache.games.txt in addons/sourcemod/gamedata.
Both files are in tf/addons/sourcemod in this repository.

The symbols must match the installed server. When either hook is unavailable
the extension fails to load and leaves the stock implementation in place.
For rollback, remove the autoload marker and restart at maintenance time.

## Checking an engine update

Use the verify binary instead of release on an empty test instance. It calls
the original lookup even on a cache hit, returns the original result, and
logs comparisons at map start. Require nonzero hits and zero mismatches
before using release. Do not use verify for performance measurements.

On mge_eientei_v4a the verification build compared 9,543,030 hits across 1,780
builds with zero mismatches. The release build took 7.61 seconds from OnMapEnd
to OnMapStart in one trial versus a stock median of 9.42 seconds over three
trials on the same empty server. This is not a populated-server benchmark.
