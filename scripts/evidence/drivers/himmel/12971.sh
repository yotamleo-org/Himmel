#!/usr/bin/env bash
# evidence:the policy validator refuses the two retired budget limits as unknown, and each of the nine remaining limits in guards.json validates and names a knob that its reader file mentions.
# not-shown: that each reader applies the knob's value at run time (only that the reader names it)
# mutate: scripts/guardrails/guards.json::"fleetCap": {"type": "integer", "default": 4, "zeroDisables": false, "knob": "HIMMEL_FLEET_CAP", "knobReader": "scripts/lib/usage-preflight.sh"},
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
registry=scripts/guardrails/guards.json
policy=scripts/lib/policy.mjs
if [ ! -f "$registry" ] || [ ! -f "$policy" ]; then fail "no registry or validator"; fi

for key in usageCapThreshold apiMaxConcurrent; do
    out="$(node "$policy" validate limit "$key" 1 2>&1)"
    echo "retired $key -> $out"
    case "$out" in *"unknown policy limit"*) ;; *) fail "retired limit $key is still accepted" ;; esac
done

for key in worktreeCeiling worktreeAlarm fleetCap dispatchMaxConcurrent subagentCaps.spawnDepth \
    subagentCaps.maxConcurrent readClampLines criticTimeout afk.limit; do
    out="$(node "$policy" validate limit "$key" 1 2>&1)"
    case "$out" in *"unknown policy limit"*) fail "limit $key is missing" ;; esac
    row="$(jq -r --arg k "$key" '.limits[$k] | "\(.knob // "") \(.knobReader // "")"' "$registry")" || fail "unreadable registry"
    read -r knob reader <<<"$row"
    if [ -z "$knob" ] || [ ! -f "$reader" ]; then fail "limit $key names no knob and reader"; fi
    grep -qF -- "$knob" "$reader" || fail "the reader of $key does not mention its knob"
    echo "limit $key: reader mentions its knob"
done

echo "EVIDENCE-CLAIM holds"
