#!/usr/bin/env bash
# scripts/lib/test-state-health.sh - suite for state-health.sh and state-health-registry.tsv.
# Promise: a periodic store past its limit, or whose writer last exited non-zero, is reported; a fresh one is quiet.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d -t state-health-test.XXXXXX)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME/st" "$W/health" "$W/other"
export HIMMEL_STATE_HEALTH_ALLOW_DIR="$W"
. "$HERE/state-health.sh" || exit 1
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }

REG="$HERE/state-health-registry.tsv"
check "1 every shipped row has nine columns" "$(awk -F'\t' 'NF!=9' "$REG" | wc -l | tr -d ' ')" 0
check "1 every class is active or scheduled" "$(awk -F'\t' '$2!="active" && $2!="scheduled"' "$REG" | wc -l | tr -d ' ')" 0
check "1 an active row never exceeds one hour" "$(awk -F'\t' '$2=="active" && $4+0>3600' "$REG" | wc -l | tr -d ' ')" 0
check "1 the usage store is an active row" "$(awk -F'\t' '$1=="usage" && $2=="active"' "$REG" | wc -l | tr -d ' ')" 1

printf 'fresh\tactive\t600\t3600\t~/st/fresh.json\tfresh\tw\t-\to\nold\tactive\t600\t3600\t~/st/old.json\told\tw\t-\to\ngone\tactive\t600\t3600\t~/st/none.json\tgone\tw\t-\to\nhealed\tactive\t600\t3600\t~/st/healed.json\thealed\tw\t-\to\n' > "$W/reg.tsv"
echo '{}' > "$HOME/st/fresh.json"; echo '{}' > "$HOME/st/old.json"; echo '{}' > "$HOME/st/healed.json"
old_stamp="$(date -d "@$(($(date +%s) - 7200))" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$(($(date +%s) - 7200))" +%Y%m%d%H%M.%S)" # gnu-ok: BSD date -r is the fallback
touch -t "$old_stamp" "$HOME/st/old.json" "$HOME/st/healed.json"
out="$(state_health_eval "$W/reg.tsv" "$W/health")"
contains "2 a store two hours old past a one hour limit fails" "$out" "CRITICAL old stale 12"
case "$out" in *"fresh"*|*"gone"*) echo "FAIL - 2 a fresh or never-written store stays quiet: [$out]"; fails=$((fails+1)) ;; *) echo "ok - 2 a fresh or never-written store stays quiet" ;; esac

state_health_record "$W/health" healed 0 "built"
check "3 a record writes one json file" "$(find "$W/health" -type f | wc -l | tr -d " ")" 1
case "$(state_health_eval "$W/reg.tsv" "$W/health")" in *healed*) echo "FAIL - 3 a recent last_ok_ts clears an old artifact"; fails=$((fails+1)) ;; *) echo "ok - 3 a recent last_ok_ts clears an old artifact" ;; esac

state_health_record "$W/health" fresh 124 "timed out: line one
line two"
out="$(state_health_eval "$W/reg.tsv" "$W/health")"
contains "4 a non-zero last_rc fails even on a fresh store" "$out" "CRITICAL fresh last_rc=124"
contains "4 the note keeps no newline" "$(cat "$W/health/fresh.json")" '"note":"timed out: line one line two"'
state_health_record "$W/health" healed 3 "boom"
contains "4 a failed record stores its rc" "$(cat "$W/health/healed.json")" '"last_rc":3'
case "$(cat "$W/health/healed.json")" in *'"last_ok_ts":0,'*) echo "FAIL - 4 a failed record keeps the earlier last_ok_ts"; fails=$((fails+1)) ;; *) echo "ok - 4 a failed record keeps the earlier last_ok_ts" ;; esac
check "4 an id with a slash is refused" "$(state_health_record "$W/health" ../x 0 n; echo $?)" 2

printf '{"id":"gone","last_rc":0,"last_ts":1,"last_ok_ts":1,"consecutive_skips":2,"note":""}\n' > "$W/health/gone.json"
out="$(state_health_eval "$W/reg.tsv" "$W/health")"
contains "5 two skips in a row warn" "$out" "WARN gone skipped_x2"

state_health_eval "$W/none.tsv" "$W/health" >/dev/null; check "6 an unreadable registry is rc 2" "$?" 2

HIMMEL_STATE_HEALTH_ALLOW_DIR="$W/other" state_health_eval "$W/reg.tsv" "$W/health" >/dev/null; check "7 a registry outside the allowed directory is refused" "$?" 2
HIMMEL_STATE_HEALTH_ALLOW_DIR="$W/other" state_health_eval "$W/other/../reg.tsv" "$W/health" >/dev/null; check "7 and a .. path out of it is refused too" "$?" 2
HIMMEL_STATE_HEALTH_ALLOW_DIR="" state_health_eval "$W/reg.tsv" "$W/health" >/dev/null; check "7 with no allowed directory only the repo registry is read" "$?" 2
rm -f "$W/health/gone.json"
state_health_skip "$W/health" gone; check "8 a skip with no health record yet succeeds" "$?" 0
case "$(state_health_eval "$W/reg.tsv" "$W/health")" in *"CRITICAL gone"*) echo "FAIL - 8 a skip before any build of a store that was never written stays quiet"; fails=$((fails+1)) ;; *) echo "ok - 8 a skip before any build of a store that was never written stays quiet" ;; esac
state_health_record "$W/health" fresh 124 "boom"
state_health_skip "$W/health" fresh; state_health_skip "$W/health" fresh
contains "8 two skips in a row count" "$(cat "$W/health/fresh.json")" '"consecutive_skips":2'
contains "8 a skip keeps the failed rc" "$(cat "$W/health/fresh.json")" '"last_rc":124'
state_health_record "$W/health" fresh 0 "built"
contains "8 a build resets the skip count" "$(cat "$W/health/fresh.json")" '"consecutive_skips":0'
state_health_record "$W/health" gone 0 "built" "$(($(date +%s) - 7200))"
contains "9 a store deleted after a successful build still goes stale" "$(state_health_eval "$W/reg.tsv" "$W/health")" "CRITICAL gone stale"
printf 'lead\tactive\t600\t0900\t~/st/old.json\tlead\tw\t-\to\n' > "$W/lead.tsv"
contains "10 a limit with a leading zero is read as decimal" "$(state_health_eval "$W/lead.tsv" "$W/health" 2>&1)" "CRITICAL lead stale 120m over the limit of 15m"
ln -s "$W/other/../reg.tsv" "$W/link.tsv"; check "7 the symlink fixture was created" "$([ -L "$W/link.tsv" ] && echo yes || echo no)" yes
state_health_eval "$W/link.tsv" "$W/health" >/dev/null; check "7 a symlink to a registry is refused even inside the allowed directory" "$?" 2
state_health_eval "$REG" "$W/health" >/dev/null; check "7 control: the shipped registry is read" "$?" 0

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
