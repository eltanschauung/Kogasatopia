#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
afk="$root/tf/addons/sourcemod/scripting/afkmanager/module.sp"
module="$root/tf/addons/sourcemod/scripting/afkmanager/spec-when-full.sp"
scripting=${1:-$HOME/hlserver/tf2/tf/addons/sourcemod/scripting}
output=${2:-/tmp/activity_queue_probe.smx}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# Compile actual production functions against isolated simulated clients.
for type in AFKClientState AFKAction; do
    sed -n "/^enum\( struct\)\? $type {/,/^}/p" "$afk"
done > "$work/activity_queue_state.inc"
for function in SpecQueue_ResetAutoQueueActivityBaselines SpecQueue_SuppressActivityAutoQueue SpecQueue_CheckActivity SpecQueue_BlocksAFKKick SpecQueue_IsPlayingTeam SpecQueue_ClearPendingJoin SpecQueue_ClearAllPendingJoins SpecQueue_Timer_ExpirePendingJoin; do
    sed -n "/^\(void\|bool\|public Action\) $function(/,/^}/p" "$module"
done > "$work/activity_queue_under_test.inc"
for function in AFK_ResetIdle AFK_RecordActivity AFK_ResetClient AFK_AdvanceIdle AFK_HasDoubleLiveTimeout AFK_ManageClients; do
    sed -n "/^\(void\|bool\) $function(/,/^}/p" "$afk"
done >> "$work/activity_queue_under_test.inc"
join="$(dirname "$afk")/first_join.sp"
grep '^#define AFK_ACTION_BUTTONS ' "$afk" >> "$work/activity_queue_under_test.inc"
grep -E '^#define JOIN_BUTTONS |^static (bool|int|float) s_(Pending|Queued|Preserve|PreviousButtons|MouseSamples|MouseDistance|MouseSince|LastIntent)\[' "$join" | sed 's|^static ||' >> "$work/activity_queue_under_test.inc"
sed -n '/^void FirstJoin_Input(/,/^}/p; /^bool FirstJoin_KeepSpectating(/,/^}/p' "$join" >> "$work/activity_queue_under_test.inc"
cp "$root/tools/tests/afkmanager/activity_queue_probe.sp" "$work/probe.sp"
"$scripting/spcomp" "$work/probe.sp" -i "$root/tf/addons/sourcemod/scripting/include" -i "$scripting/include" -o "$output"
