#!/usr/bin/env bash
# test-gc-launch-profiles.sh - gc-launch-profiles.sh removes stale settings dirs and keeps live ones; scratch HOME only.
# Usage: bash scripts/lanes/test-gc-launch-profiles.sh   (bash 3.2-safe)
# shellcheck disable=SC2015  # ok() cannot fail; A && ok || bad is the intended guard
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
GC="$HERE/gc-launch-profiles.sh"
PS="$HERE/profile-settings.sh"
SCRATCH="${TMPDIR:-$HOME/himmel_tmp}"
mkdir -p "$SCRATCH"
TMP=$(mktemp -d "$SCRATCH/gc-launch-profiles-test.XXXXXX") && [ -d "$TMP" ] || { echo "FAIL mktemp"; exit 1; }
LIVE_PID=""
trap '[ -z "$LIVE_PID" ] || kill "$LIVE_PID" 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export TMPDIR="$TMP/scratch"; mkdir -p "$TMPDIR"
export HIMMEL_PROFILE_SETTINGS_DIR="$TMP/profiles"
export HIMMEL_PROFILE_GC_REF_FILES=""
FAILED=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

B="$HIMMEL_PROFILE_SETTINGS_DIR"
STALE=aaaaaaaaaaaa; STALE_MCP=mcp-bbbbbbbbbbbb; FRESH=cccccccccccc
LIVE_PROC=dddddddddddd; LIVE_REF=eeeeeeeeeeee; LINKED=ffffffffffff
mkdirs() {
    rm -rf "$B"; mkdir -p "$B"
    for n in $STALE $STALE_MCP $FRESH $LIVE_PROC $LIVE_REF notes; do
        mkdir -p "$B/$n"; echo '{}' > "$B/$n/user.json"
    done
    mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$B/$LINKED"
    for n in $STALE $STALE_MCP $LIVE_PROC $LIVE_REF notes; do touch -t 202001010000 "$B/$n"; done
    touch -h -t 202001010000 "$B/$LINKED"
}
exists() { [ -e "$B/$1" ]; }

mkdirs
bash "$GC" --dry-run > "$TMP/dry.out"; rc=$?
[ "$rc" = 0 ] && ok "T1 dry-run rc=0" || bad "T1 rc=$rc"
if grep -qx "would-remove $STALE" "$TMP/dry.out" && grep -qx "would-remove $STALE_MCP" "$TMP/dry.out"; then ok "T1 dry-run names the stale dirs"; else bad "T1 dry-run output: $(cat "$TMP/dry.out")"; fi
if exists $STALE && exists $STALE_MCP; then ok "T1 dry-run deletes nothing"; else bad "T1 dry-run deleted a dir"; fi

mkdirs
bash "$GC" > "$TMP/run.out"; rc=$?
[ "$rc" = 0 ] && ok "T2 run rc=0" || bad "T2 rc=$rc"
if ! exists $STALE && ! exists $STALE_MCP; then ok "T2 stale dirs removed"; else bad "T2 a stale dir survived"; fi
if exists $FRESH; then ok "T2 fresh dir kept"; else bad "T2 fresh dir removed"; fi
if exists notes; then ok "T2 a dir not named like a hash is never touched"; else bad "T2 removed a non-hash dir"; fi
if [ -L "$B/$LINKED" ] && [ -d "$TMP/elsewhere" ]; then ok "T2 a symlink named like a hash is never followed or removed"; else bad "T2 symlink removed"; fi

mkdirs
bash -c 'sleep 60; :' "$B/$LIVE_PROC/user.json" &
LIVE_PID=$!
printf '{"settings":"%s/%s/user.json"}\n' "$B" "$LIVE_REF" > "$TMP/t3-settings.json"
HIMMEL_PROFILE_GC_REF_FILES="$TMP/t3-settings.json" bash "$GC" > "$TMP/live.out"; rc=$?
kill "$LIVE_PID" 2>/dev/null; wait "$LIVE_PID" 2>/dev/null; LIVE_PID=""
[ "$rc" = 0 ] && ok "T3 run with live references rc=0" || bad "T3 rc=$rc"
if exists $LIVE_PROC && grep -qx "kept-live $LIVE_PROC" "$TMP/live.out"; then ok "T3 a dir a live process names is kept"; else bad "T3 live-process dir removed: $(cat "$TMP/live.out")"; fi
if exists $LIVE_REF && grep -qx "kept-live $LIVE_REF" "$TMP/live.out"; then ok "T3 a dir a reference file names is kept"; else bad "T3 referenced dir removed: $(cat "$TMP/live.out")"; fi
if ! exists $STALE; then ok "T3 the unreferenced stale dir is still removed"; else bad "T3 stale dir survived"; fi

mkdirs
bash "$GC" --days 36500 > "$TMP/days.out"
if exists $STALE; then ok "T4 --days widens the window"; else bad "T4 --days ignored"; fi
bash "$GC" --days x >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "T4 a bad --days is a usage error (rc=2)" || bad "T4 rc=$rc"

mkdirs
bash "$GC" --auto >/dev/null; rc=$?
if [ "$rc" = 0 ] && ! exists $STALE; then ok "T5 --auto collects on its first run"; else bad "T5 first --auto rc=$rc"; fi
mkdir -p "$B/$STALE"; touch -t 202001010000 "$B/$STALE"
bash "$GC" --auto >/dev/null
if exists $STALE; then ok "T5 a second --auto inside a day does nothing"; else bad "T5 --auto ran twice in a day"; fi

mkdirs
OUT=$(bash "$PS" user); rc=$?
if [ "$rc" = 0 ] && [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 1 ] && [ -f "$OUT" ]; then ok "T6 profile-settings.sh still prints exactly the path"; else bad "T6 rc=$rc out=[$OUT]"; fi
if ! exists $STALE && ! exists $STALE_MCP; then ok "T6 profile-settings.sh collects the stale dirs"; else bad "T6 stale dir survived the resolve"; fi
if exists $FRESH && [ -f "$OUT" ]; then ok "T6 fresh dir and the file it just wrote survive"; else bad "T6 fresh or own dir removed"; fi

mkdirs
mkdir -p "$TMP/unreadable-ref"
HIMMEL_PROFILE_GC_REF_FILES="$TMP/unreadable-ref" bash "$GC" > "$TMP/unread.out" 2>&1; rc=$?
if [ "$rc" = 3 ] && exists $STALE && exists $STALE_MCP; then ok "T7 an unreadable reference source removes nothing (rc=3)"; else bad "T7 rc=$rc"; fi
OUT=$(HIMMEL_PROFILE_GC_REF_FILES="$TMP/unreadable-ref" bash "$PS" user); rc=$?
if [ "$rc" = 0 ] && [ -f "$OUT" ] && exists $STALE; then ok "T7 profile-settings.sh still resolves when the collector refuses"; else bad "T7 resolve rc=$rc"; fi

if [ "$FAILED" = 0 ]; then echo "ALL PASS"; else echo "$FAILED FAILED"; exit 1; fi
