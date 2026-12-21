#!/usr/bin/env bash
# Promise: critics_config_resolve never picks one of two differing critic overlays silently.
# test-critics-config-unified.sh: critics_config_resolve reads overlays.critics from the unified
# config.json, falls back to critics.local.json when the unified key is absent, and refuses when both differ.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
base="${TMPDIR:-${HOME:?}/himmel_tmp}"
mkdir -p "$base" || exit 2
tmp="$(mktemp -d "$base/critics-unified.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: got [$2] want [$3]"; fails=$((fails + 1)); fi
}

command -v node >/dev/null 2>&1 || { echo "SKIP - node not installed"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP - jq not installed"; exit 0; }

base="$tmp/critics.json"
printf '%s\n' '{"panel":[{"slug":"alpha","provider":"anthropic","mode":"hard"},{"slug":"beta","provider":"anthropic","mode":"hard"}]}' > "$base"
cfg="$tmp/config.json"
cache="$tmp/cache"
mkdir -p "$cache"

resolve() {
    ( unset CRITICS_JSON CRITICS_LOCAL_JSON
      CRITICS_BASE_JSON="$base" HIMMELCTL_CACHE_DIR="$cache" HIMMEL_LUNA_CONFIG_PATH="$cfg" \
          bash -c '. "$1/critics-config.sh"; critics_config_resolve "$2"' _ "$HERE" "$tmp/crdir" 2>"$tmp/err" )
}
modes() { jq -r '[.panel[] | "\(.slug)=\(.mode)"] | join(",")'; }

rm -f "$cfg" "$cache/critics.local.json"
check "no overlay anywhere: base modes" "$(resolve | modes)" "alpha=hard,beta=hard"

printf '%s\n' '{"overlays":{"critics":{"panel":[{"slug":"beta","mode":"advisory"}]}}}' > "$cfg"
check "unified overlays.critics is merged" "$(resolve | modes)" "alpha=hard,beta=advisory"

rm -f "$cfg"
printf '%s\n' '{"panel":[{"slug":"alpha","mode":"best-effort"}]}' > "$cache/critics.local.json"
check "legacy critics.local.json is the fallback when overlays.critics is absent" "$(resolve | modes)" "alpha=best-effort,beta=hard"

printf '%s\n' '{"version":1,"overlays":{"critics":{}}}' > "$cfg"
check "an empty overlays.critics falls back to the legacy file" "$(resolve | modes)" "alpha=best-effort,beta=hard"

printf '%s\n' '{"overlays":{"critics":{"panel":[{"mode":"best-effort","slug":"alpha"}]}}}' > "$cfg"
check "unified equal to legacy (key order aside) is not a conflict" "$(resolve | modes)" "alpha=best-effort,beta=hard"

printf '%s\n' '{"overlays":{"critics":{"panel":[{"slug":"beta","mode":"advisory"}]}}}' > "$cfg"
out=$(resolve); rc=$?
check "unified and legacy that differ: rc 2" "$rc" "2"
check "conflict is named on stderr" "$(grep -c 'overlays.critics: conflict: overlays.critics in config.json and .*hold different values' "$tmp/err")" "1"
check "conflict prints no config" "$out" ""

printf '%s\n' '{nope' > "$cfg"
resolve >/dev/null; rc=$?
check "malformed config.json is refused, not read as absent: rc 2" "$rc" "2"
check "malformed config.json is named on stderr" "$(grep -c 'config.json is not valid JSON' "$tmp/err")" "1"

printf '%s\n' '{"overlays":{"critics":{"panel":[{"slug":"beta","mode":"advisory"}]}}}' > "$cfg"
override="$tmp/override.json"
printf '%s\n' '{"panel":[{"slug":"alpha","mode":"advisory"}]}' > "$override"
got=$( ( unset CRITICS_JSON
    CRITICS_LOCAL_JSON="$override" CRITICS_BASE_JSON="$base" HIMMELCTL_CACHE_DIR="$cache" HIMMEL_LUNA_CONFIG_PATH="$cfg" \
        bash -c '. "$1/critics-config.sh"; critics_config_resolve "$2"' _ "$HERE" "$tmp/crdir" ) | modes)
check "an explicit CRITICS_LOCAL_JSON wins outright over the unified key" "$got" "alpha=advisory,beta=hard"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
