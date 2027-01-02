#!/usr/bin/env bash
# test-bank-preflight.sh — Hermetic: fixture caches, stub producer.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/lib/usage-preflight.sh"
PASS=0; FAIL=0
W="$(mktemp -d -t bank-preflight.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 1
unset FLEET_LAUNCH_WORKER_INTENT FLEET_LAUNCH_ATTEMPT FLEET_LAUNCH_DOC FLEET_LAUNCH_MANIFEST \
  HIMMEL_CONSOLE_LEG WORKER_SESSION_PROFILE WORKER_SESSION_DOC WORKER_SESSION_ATTEMPT_ID \
  CLAUDE_ACCOUNT_CONFIG CLAUDE_CONFIG_DIR CADENCE_USAGE_BURST_CAP
export HIMMEL_FLEET_SLOTS="$W/fleet-slots" HIMMEL_FLEET_CAP=4 CADENCE_USAGE_LANE=native
export CADENCE_USAGE_MAX_PCT=85 CADENCE_USAGE_MAX_AGE=600
export GEMINI_QUOTA_AGY="$W/no-agy" GEMINI_QUOTA_STATE_FILE="$W/gq-state-default"

NO_FLEET="$W/no-fleet-ps.sh"; printf '%s\n' '#!/usr/bin/env bash' 'true' > "$NO_FLEET"; chmod +x "$NO_FLEET"
export CADENCE_USAGE_STATUS_CMD="$NO_FLEET"

export HOME="$W/home"; mkdir -p "$HOME"
export HIMMEL_POLICY_FOLLOWS_HOME=1
set_cap() { mkdir -p "$HOME/.himmel"; printf '{"policy":{"HIMMEL_FLEET_CAP":%s}}\n' "$1" > "$HOME/.himmel/config.json"; }
with_cap() { local cap="$1" rc; shift; set_cap "$cap"; "$@"; rc=$?; set_cap 4; return "$rc"; }
REAL_PATH=$PATH
set_cap 4
export USAGE_LIFT_FILE="$W/home/.himmel/state/usage-lift.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-bank-preflight-test"}}' > "$HOME/.claude.json"
IDLIB="$REPO/scripts/lib/usage-cache-identity.sh"
# shellcheck source=usage-cache-identity.sh
# shellcheck disable=SC1091
. "$IDLIB"
ACCT="$(current_account_hash)"
stamp_account() { local body="${1:1}"; printf '{"account":"%s",%s' "$ACCT" "$body"; }

Q_DOT='"."'; Q_VER='"1.2.3"'
fx() {
  local ex='' st=''
  [ -n "${4:-}" ] && ex=',"extra_usage":{"utilization":'"$4"'}'
  [ -n "${3:-}" ] && st=',"primaries_refreshed_at":'"$3"
  printf '{"five_hour":{"utilization":%s},"seven_day":{"utilization":%s}%s%s}' "$1" "$2" "$ex" "$st"
}
verdict() {
  printf '%s' "$(stamp_account "$1")" > "$W/c.json"
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
  FLEET_PS_CMD="$NO_FLEET" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3' (acct-hash-len=${#ACCT} sut-stderr: $(tr '\n' ' ' < "$W/err.log" 2>/dev/null | cut -c1-200))"; fi; }
NOW=$(date +%s)

check "below threshold -> PROCEED" PROCEED \
 "$(verdict "$(fx 10 20 "$NOW" "")")"
check "at threshold -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(fx 85 20 "$NOW" "")")"
check "no override: default ceiling 100 permits five_hour=99" PROCEED \
 "$(CADENCE_USAGE_MAX_PCT='' verdict "$(fx 99 20 "$NOW" "")")"
check "no override: default ceiling 100 refuses five_hour=100" 'bank-preflight: at/over 100% — skipping worker=testleg' \
 "$(CADENCE_USAGE_MAX_PCT='' verdict "$(fx 100 20 "$NOW" "")" >/dev/null; grep -o 'bank-preflight: at/over .*' "$W/err.log")"
check "explicit override 90 is honoured at five_hour=90" SKIPPED-BANK \
 "$(CADENCE_USAGE_MAX_PCT=90 verdict "$(fx 90 20 "$NOW" "")")"
check "mixed, seven_day over -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(fx 10 93 "$NOW" "")")"
check "extra_usage high, primaries low -> PROCEED" PROCEED \
 "$(verdict "$(fx 10 20 "$NOW" 99)")"
check "one primary null, other below -> PROCEED" PROCEED \
 "$(verdict "$(fx null 20 "$NOW" "")")"
check "one primary null, other over -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(fx null 91 "$NOW" "")")"
check "both primaries null -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(verdict "$(fx null null "$NOW" "")")"
check "bare dot utilization -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(verdict "$(fx "$Q_DOT" null "$NOW" "")")"
check "stamp absent -> BANK-STALE" BANK-STALE \
 "$(verdict "$(fx 10 20 "" "")")"
check "non-numeric max age -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CADENCE_USAGE_MAX_AGE=abc verdict "$(fx 10 20 "$NOW" "")")"
check "non-numeric max pct -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CADENCE_USAGE_MAX_PCT=abc verdict "$(fx 10 20 "$NOW" "")")"
check "valid max age, stamp too old -> BANK-STALE" BANK-STALE \
 "$(CADENCE_USAGE_MAX_AGE=600 verdict "$(fx 10 20 $((NOW-99999)) "")")"
check "non-integer stamp -> BANK-STALE" BANK-STALE \
 "$(verdict "$(fx 10 20 "$Q_VER" "")")"
check "missing cache -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CADENCE_USAGE_CACHE="$W/gone.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>/dev/null)"

printf '%s' "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW,\"account\":\"deadbeefdeadbeef\"}" > "$W/mismatch.json"
mismatch_out=$(CADENCE_USAGE_CACHE="$W/mismatch.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/mismatch.err")
check "account-mismatched cache -> BANK-UNKNOWN" BANK-UNKNOWN "$mismatch_out"
if grep -q 'account does not match' "$W/mismatch.err"; then
  PASS=$((PASS+1)); echo "ok - account mismatch surfaces the reason on stderr"
else
  FAIL=$((FAIL+1)); echo "FAIL - no account-mismatch reason on stderr"
fi

mkdir -p "$W/cfg-a" "$W/cfg-b" "$W/loggedout"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-config-dir-a"}}' > "$W/cfg-a/.claude.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-config-dir-b"}}' > "$W/cfg-b/.claude.json"
cp -R "$W/home/.himmel" "$W/loggedout/.himmel"
ACCT_A="$(current_account_hash "$W/cfg-a/.claude.json")"
printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":20},"primaries_refreshed_at":%s,"account":"%s"}' "$NOW" "$ACCT_A" > "$W/cfg-a-cache.json"
cfg_verdict() {
  CADENCE_USAGE_CACHE="$W/cfg-a-cache.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
  FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/err.log"
}
check "config dir matches cache, default home logged out -> PROCEED" PROCEED \
 "$(HOME="$W/loggedout" CLAUDE_CONFIG_DIR="$W/cfg-a" cfg_verdict)"
check "config dir matches cache, default home on another account -> PROCEED" PROCEED \
 "$(CLAUDE_CONFIG_DIR="$W/cfg-a" cfg_verdict)"
mkdir -p "$W/cfg-empty" || exit 1
check "config dir without a .claude.json keeps the default home's account -> PROCEED" PROCEED \
 "$(CLAUDE_CONFIG_DIR="$W/cfg-empty" verdict "$(fx 10 20 "$NOW" "")")"
check "config dir without a .claude.json still checks the default account -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CLAUDE_CONFIG_DIR="$W/cfg-empty" cfg_verdict)"
check "an empty CLAUDE_CONFIG_DIR keeps the default home's account -> PROCEED" PROCEED \
 "$(CLAUDE_CONFIG_DIR='' verdict "$(fx 10 20 "$NOW" "")")"
check "config dir on another account than the cache -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CLAUDE_CONFIG_DIR="$W/cfg-b" cfg_verdict)"
check "explicit CLAUDE_ACCOUNT_CONFIG wins over CLAUDE_CONFIG_DIR -> PROCEED" PROCEED \
 "$(CLAUDE_ACCOUNT_CONFIG="$W/cfg-a/.claude.json" CLAUDE_CONFIG_DIR="$W/cfg-b" cfg_verdict)"
check "explicit CLAUDE_ACCOUNT_CONFIG wins over a matching CLAUDE_CONFIG_DIR -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(CLAUDE_ACCOUNT_CONFIG="$W/cfg-b/.claude.json" CLAUDE_CONFIG_DIR="$W/cfg-a" cfg_verdict)"

home_unset_out=$(env -u HOME CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_CACHE="$W/gone-home.json" \
  CADENCE_USAGE_SKIP_REFRESH=1 FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>/dev/null)
home_unset_rc=$?
case "$home_unset_out" in
  PROCEED|SKIPPED-BANK|BANK-STALE|BANK-UNKNOWN) home_unset_token=true ;;
  *) home_unset_token=false ;;
esac
if [ "$home_unset_rc" -eq 0 ] && [ "$home_unset_token" = true ]; then
  PASS=$((PASS+1)); echo "ok - HOME unset still yields a verdict"
else
  FAIL=$((FAIL+1)); echo "FAIL - HOME unset returned rc=$home_unset_rc output='$home_unset_out'"
fi

if grep -q '"verdict":"PROCEED"' "$W/ledger.jsonl" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - ledger row written"
else
  FAIL=$((FAIL+1)); echo "FAIL - no ledger row"
fi

rm -f "$W/ledger.jsonl"
verdict "{\"five_hour\":{\"utilization\":null},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW}" >/dev/null
single_degraded=false; grep -q '"degraded":true' "$W/ledger.jsonl" && single_degraded=true
rm -f "$W/ledger.jsonl"
verdict "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW}" >/dev/null
two_healthy=false; grep -q '"degraded":false' "$W/ledger.jsonl" && two_healthy=true
if [ "$single_degraded" = true ] && [ "$two_healthy" = true ]; then
  PASS=$((PASS+1)); echo "ok - ledger records degraded state"
else
  FAIL=$((FAIL+1)); echo "FAIL - ledger does not record degraded state"
fi

rm -f "$W/ledger.jsonl"
blind_out="$(verdict "$(fx null null "$NOW" "")")"
check "zero usable primaries -> BANK-UNKNOWN" BANK-UNKNOWN "$blind_out"
blind_degraded=false; grep -q '"verdict":"BANK-UNKNOWN".*"degraded":true' "$W/ledger.jsonl" && blind_degraded=true
check "zero-usable BANK-UNKNOWN row logs degraded:true" true "$blind_degraded"

rm -f "$W/ledger.jsonl"
bad_out=$(verdict "{\"five_hour\":{\"utilization\":55},\"seven_day\":{\"utilization\":\"5\\\"}x\"},\"primaries_refreshed_at\":$NOW}")
check "non-numeric seven_day -> BANK-UNKNOWN (malformed primary refuses)" BANK-UNKNOWN "$bad_out"
check "non-numeric seven_day -> ledger row is valid JSON" true "$(tail -1 "$W/ledger.jsonl" | jq -e . >/dev/null 2>&1 && echo true || echo false)"
check "non-numeric seven_day -> numeric five_hour kept" 55 "$(tail -1 "$W/ledger.jsonl" | jq -r '.five_hour' 2>/dev/null)"

rm -f "$W/ledger.jsonl"
fh_bad_out=$(verdict "{\"five_hour\":{\"utilization\":\"5\\\"}x\"},\"seven_day\":{\"utilization\":30},\"primaries_refreshed_at\":$NOW}")
check "quote+brace five_hour -> BANK-UNKNOWN (malformed primary refuses)" BANK-UNKNOWN "$fh_bad_out"
check "quote+brace five_hour -> ledger row is valid JSON" true "$(tail -1 "$W/ledger.jsonl" | jq -e . >/dev/null 2>&1 && echo true || echo false)"
check "quote+brace five_hour -> five_hour blanked in the row" "" "$(tail -1 "$W/ledger.jsonl" | jq -r '.five_hour' 2>/dev/null)"
check "quote+brace five_hour -> numeric seven_day kept" 30 "$(tail -1 "$W/ledger.jsonl" | jq -r '.seven_day' 2>/dev/null)"
rm -f "$W/ledger.jsonl"
fh_junk_out=$(verdict "{\"five_hour\":{\"utilization\":\"55abc\"},\"seven_day\":{\"utilization\":30},\"primaries_refreshed_at\":$NOW}")
check "numeric five_hour with trailing junk -> BANK-UNKNOWN" BANK-UNKNOWN "$fh_junk_out"
check "numeric five_hour with trailing junk -> ledger row is valid JSON" true "$(tail -1 "$W/ledger.jsonl" | jq -e . >/dev/null 2>&1 && echo true || echo false)"
check "numeric five_hour with trailing junk -> five_hour blanked in the row" "" "$(tail -1 "$W/ledger.jsonl" | jq -r '.five_hour' 2>/dev/null)"
check "numeric five_hour with trailing junk -> numeric seven_day kept" 30 "$(tail -1 "$W/ledger.jsonl" | jq -r '.seven_day' 2>/dev/null)"

rm -f "$W/ledger.jsonl"
nl_out=$(verdict "{\"five_hour\":{\"utilization\":\"10\\n10\\n\\n$NOW\"},\"seven_day\":{\"utilization\":95},\"primaries_refreshed_at\":$NOW}")
check "newline in five_hour string cannot forge sd+stamp -> BANK-UNKNOWN" BANK-UNKNOWN "$nl_out"
check "newline in five_hour string -> real seven_day=95 was read" 95 "$(tail -1 "$W/ledger.jsonl" | jq -r '.seven_day' 2>/dev/null)"
rm -f "$W/ledger.jsonl"
nl_stamp_out=$(verdict "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":\"20\\n\\n$NOW\"},\"primaries_refreshed_at\":1}")
check "newline in seven_day string cannot forge stamp -> BANK-UNKNOWN" BANK-UNKNOWN "$nl_stamp_out"
check "newline in seven_day string -> real five_hour=10 was read" 10 "$(tail -1 "$W/ledger.jsonl" | jq -r '.five_hour' 2>/dev/null)"
check "malformed five_hour, healthy seven_day -> BANK-UNKNOWN" BANK-UNKNOWN \
 "$(verdict "{\"five_hour\":{\"utilization\":\"95\\n\"},\"seven_day\":{\"utilization\":10},\"primaries_refreshed_at\":$NOW}")"
WRAP_STAMP=$(python3 -c "print(2**64 + $NOW)")
check "oversized stamp (wraps to now) -> BANK-STALE" BANK-STALE \
 "$(verdict "$(fx 10 20 "$WRAP_STAMP" "")")"
rm -f "$W/ledger.jsonl"
printf '%s' "$(stamp_account "$(fx 10 20 "$NOW")")" > "$W/c.json"
CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
  CADENCE_USAGE_WORKER="$(printf 'worker\377x')" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null >/dev/null 2>&1
strict_utf8() { python3 -I -c 'import sys; sys.stdin.buffer.read().decode("utf-8")' < "$1" >/dev/null 2>&1 && echo true || echo false; }
printf 'worker\377x\n' > "$W/badbyte.txt"
check "strict decoder rejects a raw invalid byte (control)" false "$(strict_utf8 "$W/badbyte.txt")"
check "non-UTF-8 WORKER -> ledger row is strict-valid UTF-8" true "$(strict_utf8 "$W/ledger.jsonl")"

future=$(( $(date +%s) + 86400 ))
printf '%s' "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$future,\"account\":\"$ACCT\"}" > "$W/c.json"
future_out=$(CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" 2>/dev/null || true)
if [ "$future_out" = "BANK-STALE" ]; then
  PASS=$((PASS+1)); echo "ok - future-dated stamp is stale"
else
  FAIL=$((FAIL+1)); echo "FAIL - future-dated stamp did not yield BANK-STALE"
fi

watchdog_after_25s() {
  local watched_pid="$1" sleeper_pid
  sleep 25 &
  sleeper_pid=$!
  trap 'kill "$sleeper_pid" 2>/dev/null; wait "$sleeper_pid" 2>/dev/null; exit 0' TERM INT
  wait "$sleeper_pid"
  kill -TERM "-$watched_pid" 2>/dev/null
}

stub="$W/prod.sh"; printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' > "$stub"; chmod +x "$stub"
printf '%s' "{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW,\"account\":\"$ACCT\"}" > "$W/c.json"
set -m
if mkfifo "$W/fifo" 2>/dev/null; then
  exec 3<>"$W/fifo"
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_PRODUCER="$stub" FLEET_PS_CMD="$NO_FLEET" \
    CADENCE_USAGE_LEDGER="$W/ledger.jsonl" bash "$SUT" <&3 >/dev/null 2>&1 &
  sut_pid=$!
else
  (
    set +m
    exec 4< <(sleep 60)
    holder_pid=$!
    CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_PRODUCER="$stub" FLEET_PS_CMD="$NO_FLEET" \
      CADENCE_USAGE_LEDGER="$W/ledger.jsonl" bash "$SUT" <&4 >/dev/null 2>&1
    rc=$?
    exec 4<&-
    kill "$holder_pid" 2>/dev/null || true
    wait "$holder_pid" 2>/dev/null || true
    exit "$rc"
  ) &
  sut_pid=$!
fi
set +m
watchdog_after_25s "$sut_pid" &
watchdog_pid=$!
if wait "$sut_pid"; then rc=0; else rc=$?; fi
kill "$watchdog_pid" 2>/dev/null || true
wait "$watchdog_pid" 2>/dev/null || true
[ -e "$W/fifo" ] && exec 3>&-
if [ "$rc" -eq 0 ]; then PASS=$((PASS+1)); echo "ok - does not block on held-open stdin"
else FAIL=$((FAIL+1)); echo "FAIL - blocked on held-open stdin (missing </dev/null?)"; fi

mk_ps_stub() {
  local dir="$1"; shift
  mkdir -p "$dir/proc"
  local data="$dir/ps.data" entry pid comm argv
  : > "$data"
  for entry in "$@"; do
    pid="${entry%%:*}"; entry="${entry#*:}"
    comm="${entry%%:*}"; argv="${entry#*:}"
    printf '%s %s\n' "$pid" "$argv" >> "$data"
    mkdir -p "$dir/proc/$pid"
    printf '%s' "$comm" > "$dir/proc/$pid/comm"
  done
  printf '%s\n' '#!/usr/bin/env bash' "cat '$data'" > "$dir/ps"
  chmod +x "$dir/ps"
}

HEALTHY_CACHE="{\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":20},\"primaries_refreshed_at\":$NOW,\"account\":\"$ACCT\"}"

fleet_verdict() {
  local dir="$1"; shift
  printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
  local _slots
  _slots="$(mktemp -d "$W/slots.XXXXXX")" || { echo "fleet_verdict: mktemp -d failed" >&2; return 1; }
  env -u FLEET_CAP_OK "$@" CADENCE_USAGE_LAUNCH="${FLEET_VERDICT_LAUNCH-1}" \
    CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
    CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
    FLEET_PS_CMD="$dir/ps" FLEET_PROC="$dir/proc" \
    HIMMEL_FLEET_SLOTS="$_slots" \
    bash -o pipefail "$SUT" </dev/null 2>"$W/err.log"
}

p4="$W/ps4"; mk_ps_stub "$p4" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-w1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-w1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-w1002-worker load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-w1003-worker load doc'
check "4 workers, cap=4 -> SKIPPED-FLEET" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=4)"

p3="$W/ps3"; mk_ps_stub "$p3" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-w1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-w1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n LUNA-w2000-worker load doc'
check "3 workers (HIMMEL+LUNA), cap=4 -> PROCEED" PROCEED \
  "$(fleet_verdict "$p3" HIMMEL_FLEET_CAP=4)"

check "4 workers, cap=4, FLEET_CAP_OK=1 -> PROCEED (bypass)" PROCEED \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=4 FLEET_CAP_OK=1)"

pconsole="$W/psconsole"; mk_ps_stub "$pconsole" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-w1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-w1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-w1002-worker load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-nextleg-2026-09-05V-console load doc'
check "3 workers + 1 console-named chief, cap=4 -> PROCEED (console excluded)" PROCEED \
  "$(fleet_verdict "$pconsole" HIMMEL_FLEET_CAP=4)"

pchief="$W/pschief"; mk_ps_stub "$pchief" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-w1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-w1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-w1002-worker load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-nextleg-2026-10-25A-roadmap-chief load doc'
check "3 workers + 1 chief, cap=4 -> PROCEED (chief excluded)" PROCEED \
  "$(fleet_verdict "$pchief" HIMMEL_FLEET_CAP=4)"

pslug="$W/psslug"; mk_ps_stub "$pslug" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-w1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-w1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-w7600-N3001-chief-handoff-2026-10-26 load doc' \
  '9004:claude:--model claude-opus-5 -n HIMMEL-w7601-N3002-console-wait-fix-2026-10-26 load doc'
check "2 workers + 2 workers with chief/console in the slug, cap=4 -> SKIPPED-FLEET" SKIPPED-FLEET \
  "$(fleet_verdict "$pslug" HIMMEL_FLEET_CAP=4)"

check "3 workers, cap=2 (HIMMEL_FLEET_CAP override) -> SKIPPED-FLEET" SKIPPED-FLEET \
  "$(with_cap 2 fleet_verdict "$p3")"

check "3 workers, config cap=4, env HIMMEL_FLEET_CAP=2 -> PROCEED (env ignored)" PROCEED \
  "$(fleet_verdict "$p3" HIMMEL_FLEET_CAP=2)"
check "4 workers, config cap=4, env HIMMEL_FLEET_CAP=50 -> SKIPPED-FLEET (env ignored)" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=50)"
printf '{' > "$HOME/.himmel/config.json"
check "4 workers, unparseable config.json, env HIMMEL_FLEET_CAP=50 -> SKIPPED-FLEET (default 4)" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=50)"
set_cap 4

fleet_verdict "$p3" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=3 claudex=0 openrouter=0 reserved=0 total=3/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - FLEET n/CAP printed on a PROCEED call"
else
  FAIL=$((FAIL+1)); echo "FAIL - FLEET n/CAP not printed on a PROCEED call"
fi

mk_ps_stub_environ() {
  local dir="$1"; shift
  mkdir -p "$dir/proc"
  local data="$dir/ps.data" entry pid comm argv env_body
  : > "$data"
  for entry in "$@"; do
    pid="${entry%%:*}"; entry="${entry#*:}"
    comm="${entry%%:*}"; entry="${entry#*:}"
    env_body="${entry%%:*}"; argv="${entry#*:}"
    printf '%s %s\n' "$pid" "$argv" >> "$data"
    mkdir -p "$dir/proc/$pid"
    printf '%s' "$comm" > "$dir/proc/$pid/comm"
    printf '%s' "$env_body" | tr ',' '\0' > "$dir/proc/$pid/environ"
  done
  printf '%s\n' '#!/usr/bin/env bash' "cat '$data'" > "$dir/ps"
  chmod +x "$dir/ps"
}
pclaudex="$W/psclaudex"; mk_ps_stub_environ "$pclaudex" \
  '9001:claude:HOME=/home/x,CLAUDEX_LANE_OK=1:--model gpt-6.1-sol -n HIMMEL-w1000-worker load doc' \
  '9002:claude:HOME=/home/x:--model claude-opus-5 -n HIMMEL-w1001-worker load doc'
fleet_verdict "$pclaudex" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=1 claudex=1 openrouter=0 reserved=0 total=2/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - claudex candidate named separately in the FLEET line"
else
  FAIL=$((FAIL+1)); echo "FAIL - claudex candidate not named separately in the FLEET line"
fi

plarge="$W/pslarge"; mk_ps_stub_environ "$plarge" \
  '9001:claude:CLAUDEX_LANE_OK=1:--model gpt-6.1-sol -n HIMMEL-w1000-worker load doc' \
  '9002:claude:WORKER_SESSION_LANE=openrouter:--model sonnet -n HIMMEL-w1001-worker load doc'
for pid in 9001 9002; do
  awk 'BEGIN { for (i=0;i<32768;i++) printf "%cFILLER_%d=padding-padding-padding", 0, i }' >> "$plarge/proc/$pid/environ"
done
fleet_verdict "$plarge" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=0 claudex=1 openrouter=1 reserved=0 total=2/4' "$W/err.log"; then
  PASS=$((PASS+1)); echo "ok - pipefail keeps both lane labels with a large environ"
else
  FAIL=$((FAIL+1)); echo "FAIL - pipefail mislabels lanes with a large environ"
fi

pminimal="$W/psminimal"; mk_ps_stub "$pminimal" \
  '9001:claude:-n HIMMEL-w1000-worker load doc' \
  '9002:claude:-n HIMMEL-w1001-worker load doc' \
  '9003:claude:-n HIMMEL-w1002-worker load doc' \
  '9004:claude:-n HIMMEL-w1003-worker load doc'
check "4 workers with NO args before -n, cap=4 -> SKIPPED-FLEET (codex-1)" SKIPPED-FLEET \
  "$(fleet_verdict "$pminimal" HIMMEL_FLEET_CAP=4)"

pwrapper="$W/pswrapper"; mk_ps_stub "$pwrapper" \
  '9001:konsole:--workdir /repo -e env -u X claude --model claude-opus-5 -n HIMMEL-w1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-w1000-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-w1001-worker load doc'
check "wrapper + its real child count as ONE worker, cap=3 -> PROCEED (comm-filtered, codex-3)" PROCEED \
  "$(with_cap 3 fleet_verdict "$pwrapper")"

fleet_verdict_no_procfs() {
  local dir="$1"; shift
  printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
  local _slots
  _slots="$(mktemp -d "$W/slots.XXXXXX")" || { echo "fleet_verdict_no_procfs: mktemp -d failed" >&2; return 1; }
  env -u FLEET_CAP_OK "$@" CADENCE_USAGE_LAUNCH="${FLEET_VERDICT_LAUNCH-1}" \
    CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
    CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
    FLEET_PS_CMD="$dir/ps" FLEET_PROC="$dir/no-such-proc-dir" \
    HIMMEL_FLEET_SLOTS="$_slots" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
check "no procfs at FLEET_PROC, cap=3 -> SKIPPED-FLEET (argv-only fallback, codex-2)" SKIPPED-FLEET \
  "$(with_cap 3 fleet_verdict_no_procfs "$pwrapper")"
if grep -q 'comm unreadable for at least one fleet candidate' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - no-procfs fallback logs the degradation loudly"
else
  FAIL=$((FAIL+1)); echo "FAIL - no-procfs fallback did not log the degradation"
fi

ppartial="$W/pspartial"; mk_ps_stub "$ppartial" \
  '9001:claude:--model claude-opus-5 -n HIMMEL-w1000-worker load doc' \
  '9002:claude:--model claude-opus-5 -n HIMMEL-w1001-worker load doc' \
  '9003:claude:--model claude-opus-5 -n HIMMEL-w1002-worker load doc'
rm -f "$ppartial/proc/9003/comm"
check "readable procfs root, one unreadable comm file, cap=3 -> SKIPPED-FLEET (per-candidate fallback, codex-2 round 3)" SKIPPED-FLEET \
  "$(with_cap 3 fleet_verdict "$ppartial")"

pbroken="$W/psbroken"; mkdir -p "$pbroken"
printf '%s\n' '#!/usr/bin/env bash' 'echo "ps: command not found" >&2' 'exit 127' > "$pbroken/ps"
chmod +x "$pbroken/ps"
check "census command fails (rc=127), cap=4 -> SKIPPED-FLEET (fail-safe, codex-3 round 3)" SKIPPED-FLEET \
  "$(fleet_verdict "$pbroken" HIMMEL_FLEET_CAP=4)"
if grep -q 'fleet process census failed' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - failed census logs the reason loudly"
else
  FAIL=$((FAIL+1)); echo "FAIL - failed census did not log the reason"
fi

check "census command fails, FLEET_CAP_OK=1 -> PROCEED (bypass reaches the census-failure path too, codex-2 round 4)" PROCEED \
  "$(fleet_verdict "$pbroken" HIMMEL_FLEET_CAP=4 FLEET_CAP_OK=1)"

check "4 workers, cap=4, FLEET_CAP_OK=0 -> SKIPPED-FLEET (exact-match bypass)" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=4 FLEET_CAP_OK=0)"

# shellcheck disable=SC1007  # deliberate empty-string prefix assignment, not a typo'd `VAR =`
check "4 workers, cap=4, no CADENCE_USAGE_LAUNCH -> PROCEED (read-only, not refused)" PROCEED \
  "$(FLEET_VERDICT_LAUNCH= fleet_verdict "$p4" HIMMEL_FLEET_CAP=4)"

# shellcheck disable=SC1007  # deliberate empty-string prefix assignment, not a typo'd `VAR =`
FLEET_VERDICT_LAUNCH= fleet_verdict "$p4" HIMMEL_FLEET_CAP=4 >/dev/null
if grep -q 'FLEET native=4 claudex=0 openrouter=0 reserved=0 total=4/4' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - a plain read still prints the FLEET line"
else
  FAIL=$((FAIL+1)); echo "FAIL - a plain read suppressed the FLEET line"
fi

claudex_verdict() {
  local status_line="$1"
  local stub="$W/claudex-status.sh"
  printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' '$status_line'" > "$stub"
  chmod +x "$stub"
  printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
  FLEET_PS_CMD="$NO_FLEET" CADENCE_USAGE_LANE=claudex CADENCE_USAGE_STATUS_CMD="$stub" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}

check "claudex lane, codex bank funded -> PROCEED" PROCEED \
  "$(claudex_verdict "claudex funded measured weekly used=10% free=90%")"
check "claudex lane, codex bank spent -> SKIPPED-BANK (parks on the codex bank, never the Claude check)" SKIPPED-BANK \
  "$(claudex_verdict "claudex spent measured weekly used=99% free=1%")"
check "claudex lane, codex bank unknown -> PROCEED (WARN, never refuses on an unmeasurable claudex bank)" PROCEED \
  "$(claudex_verdict "claudex unknown unmeasurable reason=probe-failure")"
if grep -q 'claudex lane state unmeasurable/unknown' "$W/err.log" 2>/dev/null; then
  PASS=$((PASS+1)); echo "ok - unmeasurable claudex bank WARNs by name"
else
  FAIL=$((FAIL+1)); echo "FAIL - unmeasurable claudex bank did not WARN by name"
fi

check "claudex lane, status command produces nothing -> PROCEED (WARN)" PROCEED \
  "$(claudex_verdict "")"

check "native lane (no CADENCE_USAGE_LANE): still governed by the Claude bank check" PROCEED \
  "$(verdict "$HEALTHY_CACHE")"

SPACE_DIR="$W/dir with space"
mkdir -p "$SPACE_DIR"
SPACE_STUB="$SPACE_DIR/bank-status.sh"
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' 'claudex spent measured weekly used=99% free=1%'" > "$SPACE_STUB"
chmod +x "$SPACE_STUB"
printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
check "claudex lane, CADENCE_USAGE_STATUS_CMD path contains a space -> SKIPPED-BANK (not word-split into a bogus command)" SKIPPED-BANK \
  "$(CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
     CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
     FLEET_PS_CMD="$NO_FLEET" CADENCE_USAGE_LANE=claudex CADENCE_USAGE_STATUS_CMD="$SPACE_STUB" \
       bash "$SUT" </dev/null 2>"$W/err.log")"

# shellcheck source=scripts/lib/timeout-bin.sh
. "$REPO/scripts/lib/timeout-bin.sh"
native_codex_run() {
  if [ -n "${2:-}" ]; then printf '%s' "$(stamp_account "$2")" > "$W/c.json"; else printf '%s' "$HEALTHY_CACHE" > "$W/c.json"; fi
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg \
  FLEET_PS_CMD="$NO_FLEET" CADENCE_USAGE_STATUS_CMD="$1" \
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 20} bash "$SUT" </dev/null 2>"$W/err.log"
}
bank_line() { grep -E '^bank-preflight: worker=' "$W/err.log" | head -1; }
stub_status() {
  local p="$W/$1.sh"; shift
  printf '%s\n' '#!/usr/bin/env bash' "$@" > "$p"; chmod +x "$p"; printf '%s' "$p"
}

S_BOTH="$(stub_status codex-both "printf '%s\n' 'haiku funded measured 5h used=26% free=74%; weekly used=13% free=87%' 'claudex funded measured 5h used=12% free=88%; weekly used=34% free=66% resets=2026-09-20T00:00:00Z'")"
if [ -n "$_TIMEOUT_BIN" ]; then
  check "native lane, codex funded -> PROCEED (verdict untouched)" PROCEED "$(native_codex_run "$S_BOTH")"
  check "bank line prints BOTH banks: Claude five_hour/seven_day AND codex=5h12/wk34" \
    "bank-preflight: worker=testleg five_hour=10 seven_day=20 extra_usage=n/a age=0s codex=5h12/wk34" "$(bank_line | sed 's/age=[0-9]*s/age=0s/')"

  S_WK="$(stub_status codex-wk "printf '%s\n' 'claudex funded measured weekly used=6% free=94% resets=2026-10-20T05:00:09.000Z'")"
  native_codex_run "$S_WK" >/dev/null
  case "$(bank_line)" in *' codex=5hnone/wk6') PASS=$((PASS+1)); echo "ok - weekly-only codex reading (real row) -> codex=5hnone/wk6" ;;
    *) FAIL=$((FAIL+1)); echo "FAIL - weekly-only codex reading: '$(bank_line)'" ;; esac
else
  echo "skip - funded codex readings: no timeout binary on this host (codex=? asserted below)"
fi

S_UNMEAS="$(stub_status codex-unmeas "printf '%s\n' 'claudex unknown unmeasurable reason=\"codex bank cache stale\"'")"
S_FAIL="$(stub_status codex-fail 'exit 7')"
S_EMPTY="$(stub_status codex-empty 'true')"
S_PRINTFAIL="$(stub_status codex-printfail "printf '%s\n' 'claudex funded measured 5h used=12% free=88% weekly used=14% free=86%'; exit 7")"
S_JUNK="$(stub_status codex-junk "printf '%s\n' 'claudex funded measured weekly used=oops% free=?'")"
for _c in "missing:$W/no-such-status-cmd" "failing:$S_FAIL" "empty:$S_EMPTY" "unmeasurable:$S_UNMEAS" "junk:$S_JUNK" "print-then-fail:$S_PRINTFAIL"; do
  _kind="${_c%%:*}"; _cmd="${_c#*:}"
  check "codex probe $_kind, healthy Claude bank -> PROCEED (rc/verdict unchanged)" PROCEED "$(native_codex_run "$_cmd")"
  case "$(bank_line)" in *' codex=?') PASS=$((PASS+1)); echo "ok - codex probe $_kind -> codex=?" ;;
    *) FAIL=$((FAIL+1)); echo "FAIL - codex probe $_kind: '$(bank_line)'" ;; esac
  check "codex probe $_kind, Claude bank at threshold -> SKIPPED-BANK (refusal unchanged)" SKIPPED-BANK \
    "$(native_codex_run "$_cmd" "$(fx 90 20 "$NOW" "")")"
done
check "codex funded but Claude bank at threshold -> SKIPPED-BANK (the codex figure never rescues a spent Claude bank)" SKIPPED-BANK \
  "$(native_codex_run "$S_BOTH" "$(fx 90 20 "$NOW" "")")"

S_HANG="$(stub_status codex-hang 'sleep 30' 'echo unreachable')"
if [ -n "$_TIMEOUT_BIN" ]; then
  _t0=$(date +%s)
  _hung_verdict="$(CADENCE_USAGE_CODEX_TIMEOUT=1 native_codex_run "$S_HANG")"
  _elapsed=$(( $(date +%s) - _t0 ))
  check "hung codex probe -> PROCEED (bounded, verdict unchanged)" PROCEED "$_hung_verdict"
  if [ "$_elapsed" -lt 10 ]; then PASS=$((PASS+1)); echo "ok - hung codex probe bounded (${_elapsed}s < 10s)"
  else FAIL=$((FAIL+1)); echo "FAIL - hung codex probe took ${_elapsed}s"; fi
  case "$(bank_line)" in *' codex=?') PASS=$((PASS+1)); echo "ok - hung codex probe -> codex=?" ;;
    *) FAIL=$((FAIL+1)); echo "FAIL - hung codex probe: '$(bank_line)'" ;; esac
else
  echo "skip - hung codex probe: no timeout binary"
fi

NOTO_BIN="$W/no-timeout-bin"; mkdir -p "$NOTO_BIN"
for _t in bash env cat grep head sed awk date jq mkdir dirname tr rm ps printf sleep cut sha256sum shasum; do
  _p="$(command -v "$_t" 2>/dev/null)"; case "$_p" in /*) ln -sf "$_p" "$NOTO_BIN/$_t" ;; esac
done
printf '%s' "$HEALTHY_CACHE" > "$W/c.json"
_noto_verdict="$(PATH="$NOTO_BIN" CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" \
  CADENCE_USAGE_STATUS_CMD="$S_BOTH" "$NOTO_BIN/bash" "$SUT" </dev/null 2>"$W/err.log")"
check "no timeout binary -> PROCEED, codex read skipped (never unbounded)" PROCEED "$_noto_verdict"
case "$(bank_line)" in *' codex=?') PASS=$((PASS+1)); echo "ok - no timeout binary -> codex=?" ;;
  *) FAIL=$((FAIL+1)); echo "FAIL - no timeout binary: '$(bank_line)'" ;; esac

printf '%s' "$(stamp_account "$(fx 99 99 "$NOW" "")")" > "$W/c.json"
OR_STATUS="$(stub_status openrouter-status "echo called >> '$W/or-status-calls'" "echo 'claudex spent measured weekly used=99% free=1%'")"
mkdir -p "$W/openrouter-repo/scripts/lib" "$W/openrouter-repo/scripts/lanes"
cp "$REPO/scripts/lib/"*.sh "$W/openrouter-repo/scripts/lib/"
printf '%s\n' '#!/usr/bin/env bash' "echo 'balance=10.00:credit spend=?'" \
  > "$W/openrouter-repo/scripts/lanes/openrouter-cost.sh"
check "OpenRouter lane, native bank 99 -> PROCEED" PROCEED \
  "$(CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
     CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" \
     WORKER_SESSION_LANE=openrouter CADENCE_USAGE_LANE=openrouter CADENCE_USAGE_STATUS_CMD="$OR_STATUS" \
     OPENROUTER_MIN_CREDIT_USD=3 \
       bash "$W/openrouter-repo/scripts/lib/usage-preflight.sh" </dev/null 2>"$W/err.log")"
check "OpenRouter skips codex status read" absent "$(if [ -e "$W/or-status-calls" ]; then echo present; else echo absent; fi)"
check "native lane without lane env, native bank 99 -> SKIPPED-BANK" SKIPPED-BANK \
  "$(env -u WORKER_SESSION_LANE -u CADENCE_USAGE_LANE CADENCE_USAGE_CACHE="$W/c.json" \
     CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" \
     FLEET_PS_CMD="$NO_FLEET" CADENCE_USAGE_STATUS_CMD="$OR_STATUS" \
       bash "$SUT" </dev/null 2>"$W/err.log")"
check "OpenRouter launch still refuses fleet at cap" SKIPPED-FLEET \
  "$(fleet_verdict "$p4" HIMMEL_FLEET_CAP=4 CADENCE_USAGE_LANE=openrouter WORKER_SESSION_LANE=openrouter)"
por="$W/psopenrouter"; mk_ps_stub_environ "$por" \
  '9001:claude:WORKER_SESSION_LANE=openrouter:--model sonnet -n HIMMEL-w1000-worker load doc' \
  '9002:claude:CLAUDEX_LANE_OK=1:--model gpt-6.1-sol -n HIMMEL-w1001-worker load doc' \
  '9003:claude:HOME=/home/x:--model claude-opus-5 -n HIMMEL-w1002-worker load doc'
fleet_verdict "$por" HIMMEL_FLEET_CAP=4 >/dev/null
check "fleet reports all three lanes and total" \
  'bank-preflight: FLEET native=1 claudex=1 openrouter=1 reserved=0 total=3/4' \
  "$(grep '^bank-preflight: FLEET ' "$W/err.log")"
check "OpenRouter processes count toward fleet refusal" SKIPPED-FLEET \
  "$(with_cap 3 fleet_verdict "$por" CADENCE_USAGE_LANE=openrouter)"

export USAGE_LIFT_FILE="$W/home/.himmel/state/usage-lift.json"; mkdir -p "$W/home/.himmel/state"
write_lift() {
  printf '{"window":"%s","until":%s,"account":"%s","set_by":"t","set_at":"x"}' "${3:-seven_day}" "$1" "$2" > "$USAGE_LIFT_FILE"
}
LRESET=$((NOW+7200))
lfx() {
  fx "$@" | sed "s/\"seven_day\":{\"utilization\":\([^}]*\)}/\"seven_day\":{\"utilization\":\1,\"resets_at\":$LRESET}/"
}
rm -f "$USAGE_LIFT_FILE"
check "no lift, sd=98 -> SKIPPED-BANK (RED control)" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((NOW+3600)) "$ACCT"
check "lift valid, sd=98 -> PROCEED" PROCEED \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
check "lift valid, ledger row carries lift:true" true \
 "$(tail -1 "$W/ledger.jsonl" | jq -r '.lift')"
check "lift valid + fh=90 -> SKIPPED-BANK (five_hour ceiling binds)" SKIPPED-BANK \
 "$(verdict "$(lfx 90 98 "$NOW" "")")"
write_lift $((NOW-10)) "$ACCT"
check "lift expired, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
check "no valid lift, ledger row carries lift:false" false \
 "$(tail -1 "$W/ledger.jsonl" | jq -r '.lift')"
write_lift $((NOW+3600)) "deadbeefdeadbeef"
check "lift for another account, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((NOW+3600)) "$ACCT" five_hour
check "lift for wrong window, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
printf '%s' '{not json' > "$USAGE_LIFT_FILE"
check "malformed lift file, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((NOW+3600)) "$ACCT"; printf '%s' '{not json' >> "$USAGE_LIFT_FILE"
check "valid lift object then trailing garbage, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
printf '%s' '{"window":"seven_day","until":"soon","account":"x"}' > "$USAGE_LIFT_FILE"
check "non-numeric lift until, sd=98 -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((NOW+3600)) "$ACCT"
check "lift + CADENCE_USAGE_MAX_PCT=95 still binds five_hour" SKIPPED-BANK \
 "$(CADENCE_USAGE_MAX_PCT=95 verdict "$(lfx 96 98 "$NOW" "")")"
write_lift 9999999999 "$ACCT"
check "far-future until (hand-written) outlives resets_at -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift $((LRESET+2)) "$ACCT"
check "until beyond one-second jitter -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
write_lift "$LRESET" "$ACCT"
check "until == resets_at -> PROCEED" PROCEED \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
check "valid lift, cache without resets_at -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(fx 10 98 "$NOW" "")")"
printf '%s' "$(stamp_account "$(lfx 10 98 "$NOW" "")")" > "$W/c.json"
sed -i.bak 's/"resets_at":[0-9]*/"resets_at":"not-a-date"/' "$W/c.json"
check "valid lift, unparseable resets_at -> SKIPPED-BANK" SKIPPED-BANK \
 "$(CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>/dev/null)"
lift_rc() { ( . "$REPO/scripts/lib/usage-lift.sh"; usage_lift_valid "$1" >/dev/null 2>&1; echo $? ); }
printf '%s' "$(stamp_account "$(lfx 10 98 "$NOW" "")")" > "$W/c.json"
check "usage_lift_valid, matching cache -> valid (control)" 0 "$(lift_rc "$W/c.json")"
printf '%s' "$(lfx 10 98 "$NOW" "" | sed 's/^{/{"account":"deadbeefdeadbeef",/')" > "$W/c2.json"
check "usage_lift_valid, cache of a different account -> no lift" 1 "$(lift_rc "$W/c2.json")"
check "usage_lift_valid, cache file missing -> no lift" 1 "$(lift_rc "$W/absent.json")"
mv "$HOME/.claude.json" "$HOME/.claude.json.off"
check "usage_lift_valid, no identity (~/.claude.json absent) -> no lift" 1 "$(lift_rc "$W/c.json")"
mv "$HOME/.claude.json.off" "$HOME/.claude.json"
chmod 666 "$USAGE_LIFT_FILE"
check "lift file world-writable -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
chmod 620 "$USAGE_LIFT_FILE"
check "lift file group-writable -> SKIPPED-BANK" SKIPPED-BANK \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
chmod 600 "$USAGE_LIFT_FILE"
check "lift file owner-only 600 -> PROCEED (mode control)" PROCEED \
 "$(verdict "$(lfx 10 98 "$NOW" "")")"
mkdir -p "$W/idstub"; printf '%s\n' '#!/usr/bin/env bash' 'echo 4242424' > "$W/idstub/id"; chmod +x "$W/idstub/id"
check "lift file owned by another uid -> no lift" 1 "$(PATH="$W/idstub:$PATH" lift_rc "$W/c.json")"
check "lift file owned by the current uid -> valid (owner control)" 0 "$(lift_rc "$W/c.json")"
check "valid lift, sd=100 -> SKIPPED-BANK (never extra_usage)" SKIPPED-BANK \
 "$(verdict "$(lfx 10 100 "$NOW" "")")"
check "valid lift, sd=99.9 -> PROCEED" PROCEED \
 "$(verdict "$(lfx 10 99.9 "$NOW" "")")"
lift=true; export lift
check "no lift, inherited env lift=true cannot leak into the ledger row" false \
 "$(rm -f "$USAGE_LIFT_FILE"; verdict "$(fx null null "$NOW" "")" >/dev/null; tail -1 "$W/ledger.jsonl" | jq -r '.lift')"
unset lift
rm -f "$USAGE_LIFT_FILE"

LIFT="$REPO/scripts/lib/usage-lift.sh"
RESET_ISO="$(date -u -d "@$((NOW+7200))" +%Y-%m-%dT%H:%M:%S.123456+00:00 2>/dev/null || date -u -r "$((NOW+7200))" +%Y-%m-%dT%H:%M:%S.123456+00:00)"  # gnu-ok: BSD -r fallback
printf '%s' "{\"account\":\"$ACCT\",\"five_hour\":{\"utilization\":10},\"seven_day\":{\"utilization\":98,\"resets_at\":\"$RESET_ISO\"},\"primaries_refreshed_at\":$NOW}" > "$W/lc.json"
bash "$LIFT" set "$W/lc.json" >/dev/null 2>&1
check "usage-lift set -> file holds until == resets_at" "$((NOW+7200))" "$(jq -r '.until' "$USAGE_LIFT_FILE" 2>/dev/null)"
check "usage-lift set -> account bound" "$ACCT" "$(jq -r '.account' "$USAGE_LIFT_FILE" 2>/dev/null)"
check "usage-lift show reports VALID" "usage-lift: VALID" "$(bash "$LIFT" show "$W/lc.json" 2>/dev/null | tail -1)"
check "set lift lets sd=98 PROCEED" PROCEED "$(verdict "$(lfx 10 98 "$NOW" "")")"
bash "$LIFT" clear >/dev/null 2>&1
( umask 0002; bash "$LIFT" set "$W/lc.json" >/dev/null 2>&1 )
check "usage-lift set under umask 0002 is still VALID" "usage-lift: VALID" "$(bash "$LIFT" show "$W/lc.json" 2>/dev/null | tail -1)"
check "usage-lift set writes mode 600" 600 "$(stat -c '%a' "$USAGE_LIFT_FILE" 2>/dev/null || stat -f '%Lp' "$USAGE_LIFT_FILE" 2>/dev/null)"  # gnu-ok: BSD stat fallback
bash "$LIFT" clear >/dev/null 2>&1
check "usage-lift clear removes the file" absent "$([ -e "$USAGE_LIFT_FILE" ] && echo present || echo absent)"
printf '%s' "{\"account\":\"deadbeefdeadbeef\",\"seven_day\":{\"resets_at\":\"$RESET_ISO\"}}" > "$W/lc2.json"
bash "$LIFT" set "$W/lc2.json" >/dev/null 2>&1
check "usage-lift set refuses another account's cache" absent "$([ -e "$USAGE_LIFT_FILE" ] && echo present || echo absent)"

printf '%s' "{\"account\":\"$ACCT\",\"seven_day\":{\"resets_at\":\"2026-10-09T20:59:59.996777+00:00\"}}" > "$W/jitter.json"
# shellcheck disable=SC1090,SC2317,SC2329 # sourced fixture; date override invoked by validator
jitter_rc() { ( . "$LIFT"; date() { if [ "$*" = '+%s' ]; then echo 1791400000; else command date "$@"; fi; }; usage_lift_valid "$W/jitter.json"; echo $? ); }
write_lift 1791579600 "$ACCT"
check "exact live 4ms reset jitter remains valid" 0 "$(jitter_rc)"
write_lift 1790974800 "$ACCT"
check "previous weekly window remains invalid" 1 "$(jitter_rc)"
write_lift 1792184400 "$ACCT"
check "next weekly window remains invalid" 1 "$(jitter_rc)"
RESET_996="${RESET_ISO%%.*}.996777+00:00"
printf '%s' "{\"account\":\"$ACCT\",\"seven_day\":{\"resets_at\":\"$RESET_996\"}}" > "$W/lc.json"
bash "$LIFT" set "$W/lc.json" >/dev/null 2>&1
check "set against .996 timestamp records stable whole seconds" "$((NOW+7200))" "$(jq -r '.until' "$USAGE_LIFT_FILE")"
check "set against .996 then validate" 0 "$(lift_rc "$W/lc.json")"
( env -u USER bash "$LIFT" set --standing "$W/lc.json" >/dev/null 2>&1 )
check "standing set with USER unset stamps set_by from id -un" "$(id -un)" "$(jq -r '.set_by' "$USAGE_LIFT_FILE")"
bash "$LIFT" set --standing "$W/lc.json" >/dev/null 2>&1
check "standing set stamps set_by from id -un" "$(id -un)" "$(jq -r '.set_by' "$USAGE_LIFT_FILE")"
check "operator standing set persists policy in fenced lift file" true "$(jq -r '.standing' "$USAGE_LIFT_FILE")"
jq '.until=1' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "standing policy renews into next current window" 0 "$(lift_rc "$W/lc.json")"
# shellcheck disable=SC1090,SC2317,SC2329 # jq function called indirectly by validator
crlf_lift() { (
  . "$LIFT"
  jq() {
    local arg last=''
    for arg; do last="$arg"; done
    if [ "$last" = "$USAGE_LIFT_FILE" ]; then command jq "$@" | sed 's/$/\r/'; else command jq "$@"; fi
  }
  usage_lift_valid "$W/lc.json"
  local rc=$?
  # shellcheck disable=SC2031 # validator sets it in this same subshell
  printf '%s:%s' "$rc" "$USAGE_LIFT_STANDING"
); }
check "CRLF jq output renews standing policy" '0:true' "$(crlf_lift)"
check "standing default ceiling permits both banks at 99" PROCEED "$(CADENCE_USAGE_MAX_PCT='' verdict "$(lfx 99 99 "$NOW" "")")"
check "standing ceiling still refuses full five-hour bank" SKIPPED-BANK "$(CADENCE_USAGE_MAX_PCT='' verdict "$(lfx 100 99 "$NOW" "")")"
check "standing ceiling still refuses full weekly bank" SKIPPED-BANK "$(CADENCE_USAGE_MAX_PCT='' verdict "$(lfx 99 100 "$NOW" "")")"
check "standing set by the user wins over the exported ceiling of 85" PROCEED "$(verdict "$(lfx 90 99 "$NOW" "")")"
check "standing set by the user wins over CADENCE_USAGE_MAX_PCT=85 in the call" PROCEED "$(CADENCE_USAGE_MAX_PCT=85 verdict "$(lfx 90 99 "$NOW" "")")"
jq --arg a "1234abcd1234abcd" --arg me "$(id -un)" '.account=$a | .set_by=$me' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "renewed standing lift from another account, set_by the user -> follows" 'usage-lift: VALID' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
jq '.set_by="t"' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "renewed standing lift from another account, set_by another user -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
jq --arg a "$ACCT" '.account=$a' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 666 "$USAGE_LIFT_FILE"
check "standing cannot renew from untrusted file" 1 "$(lift_rc "$W/lc.json")"
chmod 600 "$USAGE_LIFT_FILE"
check "standing cannot renew without a current reset" 1 "$(lift_rc "$W/absent.json")"
jq '.seven_day.resets_at=1' "$W/lc.json" > "$W/old-window.json"
check "standing cannot renew against an expired cache reset" 1 "$(lift_rc "$W/old-window.json")"
write_lift "$((NOW+3600))" "$ACCT"
jq --arg a "$ACCT" '.account=($a+"\ntrue")' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "multiline account cannot smuggle standing authorization" 1 "$(lift_rc "$W/lc.json")"
write_lift "$((NOW+3600))" "$ACCT"
jq --arg a "$ACCT" --arg u "$((NOW+3600))" '.window=("seven_day\n"+$u+"\n"+$a+"\ntrue")' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "multiline window cannot smuggle standing authorization" 1 "$(lift_rc "$W/lc.json")"
write_lift "$((NOW+3600))" "$ACCT"
printf '\n%s' "{\"window\":\"seven_day\",\"until\":1,\"account\":\"$ACCT\",\"standing\":true}" >> "$USAGE_LIFT_FILE"
check "multiple lift objects cannot smuggle standing policy" 1 "$(lift_rc "$W/lc.json")"
write_lift "$((NOW+3600))" "$ACCT"
jq '.standing="true"' "$USAGE_LIFT_FILE" > "$W/standing.json"; mv "$W/standing.json" "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
check "string standing flag fails closed" 1 "$(lift_rc "$W/lc.json")"
write_lift $((NOW-10)) "$ACCT"
check "show explains expired lift" 'usage-lift: INVALID: expired' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
write_lift $((NOW+3600)) deadbeefdeadbeef
check "show explains account mismatch" 'usage-lift: INVALID: account' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
write_lift $((NOW+604800)) "$ACCT"
check "show explains wrong reset window" 'usage-lift: INVALID: window' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
chmod 666 "$USAGE_LIFT_FILE"
check "show explains untrusted file" 'usage-lift: INVALID: trust' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
chmod 600 "$USAGE_LIFT_FILE"
printf '%s' '{broken' > "$USAGE_LIFT_FILE"
check "show explains malformed file" 'usage-lift: INVALID: parse' "$(bash "$LIFT" show "$W/lc.json" | tail -1)"
rm -f "$USAGE_LIFT_FILE"

FA_CFG="$W/follow-a.json"; FB_CFG="$W/follow-b.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-lift-follow-a"}}' > "$FA_CFG"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-lift-follow-b"}}' > "$FB_CFG"
HA="$(current_account_hash "$FA_CFG")"; HB="$(current_account_hash "$FB_CFG")"
ME="$(id -un)"
follow_lift() {
  if [ -n "${3-}" ]; then
    jq -cn --arg a "$1" --argjson s "$2" --argjson u "$((NOW+3600))" --argjson by "$3" \
      '{window:"seven_day",until:$u,standing:$s,account:$a,set_by:$by,set_at:"x"}'
  else
    jq -cn --arg a "$1" --argjson s "$2" --argjson u "$((NOW+3600))" \
      '{window:"seven_day",until:$u,standing:$s,account:$a,set_at:"x"}'
  fi > "$USAGE_LIFT_FILE"; chmod 600 "$USAGE_LIFT_FILE"
}
fcache() {
  printf '{"account":"%s","five_hour":{"utilization":%s},"seven_day":{"utilization":%s,"resets_at":%s},"primaries_refreshed_at":%s}' \
    "$1" "$2" "$3" "$LRESET" "$NOW" > "$W/fc.json"
}
fshow() { CLAUDE_ACCOUNT_CONFIG="$FB_CFG" bash "$LIFT" show "$W/fc.json" 2>/dev/null; }
fverdict() {
  fcache "$HB" "$1" "$2"
  CLAUDE_ACCOUNT_CONFIG="$FB_CFG" CADENCE_USAGE_CACHE="$W/fc.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
FOLLOWED_LINE="usage-lift: followed: standing lift set on ${HA:0:4}…, now on ${HB:0:4}…"
follow_lift "$HA" true "\"$ME\""; fcache "$HB" 90 90
check "standing lift on another account follows: show" "$FOLLOWED_LINE
usage-lift: VALID" "$(fshow | tail -2)"
check "followed standing lift, five_hour=90 seven_day=90, no ceiling -> PROCEED" PROCEED \
  "$(CADENCE_USAGE_MAX_PCT='' fverdict 90 90)"
check "followed standing lift, ledger row carries lift_followed:true" true \
  "$(tail -1 "$W/ledger.jsonl" | jq -r '.lift_followed')"
fline="$(fshow | grep -E '^usage-lift: followed: standing lift set on [0-9a-f]{4}…, now on [0-9a-f]{4}…$')"
check "followed line prints at most 4 hex of each account" match "$([ -n "$fline" ] && echo match)"
lrow="$(tail -1 "$W/ledger.jsonl" | jq -c 'del(.account)' | grep -E "${HA:0:5}|${HB:0:5}")"
check "ledger row of a followed lift carries no account hash outside its account field" none "$([ -n "$lrow" ] && echo hash || echo none)"
follow_lift "$HA" false "\"$ME\""; fcache "$HB" 10 90
check "window lift on another account -> INVALID: account" 'usage-lift: INVALID: account' "$(fshow | tail -1)"
check "window lift on another account, seven_day=90 -> SKIPPED-BANK" SKIPPED-BANK "$(fverdict 10 90)"
follow_lift "$HA" true '"not-the-operator"'; fcache "$HB" 90 90
check "standing lift set by another user -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(fshow | tail -1)"
check "standing lift set by another user -> SKIPPED-BANK" SKIPPED-BANK "$(fverdict 10 90)"
follow_lift "$HA" true '"unknown"'; fcache "$HB" 90 90
check "standing lift set_by unknown -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(fshow | tail -1)"
follow_lift "$HA" true "$(jq -cn --arg me "$ME" '$me+"\nx"')"; fcache "$HB" 90 90
check "standing lift with a multiline set_by -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(fshow | tail -1)"
follow_lift "$HA" true 42; fcache "$HB" 90 90
check "standing lift with a numeric set_by -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(fshow | tail -1)"
follow_lift "$HA" true "\"$ME\""; fcache "$HA" 90 90
check "standing lift set by the user, cache still on the origin account -> VALID" \
  'usage-lift: VALID' "$(fshow | tail -1)"
follow_lift "$HB" true '"t"'
check "standing lift set by another user, cache of another account -> INVALID: cache-account" \
  'usage-lift: INVALID: cache-account' "$(fshow | tail -1)"
follow_lift "$HA" true "\"$ME\""
check "followed lift, seven_day=100 -> SKIPPED-BANK (no extra_usage)" SKIPPED-BANK "$(CADENCE_USAGE_MAX_PCT='' fverdict 10 100)"
check "followed lift wins over an explicit ceiling of 85, five_hour=90" PROCEED "$(CADENCE_USAGE_MAX_PCT=85 fverdict 90 10)"
follow_lift "$HB" true "\"$ME\""; fcache "$HB" 90 90
check "standing lift on its origin account -> VALID" 'usage-lift: VALID' "$(fshow | tail -1)"
check "standing lift on its origin account prints no followed line" 0 "$(fshow | grep -c '^usage-lift: followed:')"
check "standing lift on its origin account, ledger row carries lift_followed:false" false \
  "$(CADENCE_USAGE_MAX_PCT='' fverdict 90 90 >/dev/null; tail -1 "$W/ledger.jsonl" | jq -r '.lift_followed')"
follow_lift "$HB" true '"t"'
check "standing lift on its origin account, set_by t -> VALID" 'usage-lift: VALID' "$(fshow | tail -1)"
follow_lift "$HB" true '"unknown"'
check "standing lift on its origin account, set_by unknown -> VALID" 'usage-lift: VALID' "$(fshow | tail -1)"
follow_lift "$HB" true
check "standing lift on its origin account, no set_by -> VALID" 'usage-lift: VALID' "$(fshow | tail -1)"
follow_lift "$HA" true "\"$ME\""; fcache "$HB" 90 90
# shellcheck disable=SC1090,SC2030,SC2317,SC2329 # jq function called indirectly by validator
crlf_follow() { (
  export CLAUDE_ACCOUNT_CONFIG="$FB_CFG"
  . "$LIFT"
  jq() {
    local arg last=''
    for arg; do last="$arg"; done
    if [ "$last" = "$USAGE_LIFT_FILE" ]; then command jq "$@" | sed 's/$/\r/'; else command jq "$@"; fi
  }
  usage_lift_valid "$W/fc.json"
  local rc=$?
  # shellcheck disable=SC2031 # validator sets them in this same subshell
  printf '%s:%s:%s' "$rc" "$USAGE_LIFT_STANDING" "${USAGE_LIFT_FOLLOWED:-}"
); }
check "CRLF jq output still follows" '0:true:true' "$(crlf_follow)"
lift_state() {
  local sum mtime
  sum="$(sha256sum "$USAGE_LIFT_FILE" 2>/dev/null || shasum -a 256 "$USAGE_LIFT_FILE")"
  mtime="$(stat -c '%y' "$USAGE_LIFT_FILE" 2>/dev/null || stat -f '%Fm' "$USAGE_LIFT_FILE")"  # gnu-ok: BSD stat -f fallback
  # shellcheck disable=SC2012 # the listing itself (names, sizes, mtimes) is what is compared
  printf '%s|%s|%s' "$sum" "$mtime" "$(ls -la "$(dirname "$USAGE_LIFT_FILE")" | sed 1d)"
}
before_state="$(lift_state)"
fshow >/dev/null
# shellcheck disable=SC1090,SC2031 # $LIFT is the lib under test, read in its own subshell
( export CLAUDE_ACCOUNT_CONFIG="$FB_CFG"; . "$LIFT"; usage_lift_valid "$W/fc.json" >/dev/null 2>&1 )
CADENCE_USAGE_MAX_PCT='' fverdict 90 90 >/dev/null
check "reading a followed lift leaves the lift file and state dir unchanged" "$before_state" "$(lift_state)"
mkdir -p "$W/id-un-empty"
printf '%s\n' '#!/usr/bin/env bash' "if [ \"\${1:-}\" = -un ]; then echo ''; else exec $(command -v id) \"\$@\"; fi" > "$W/id-un-empty/id"; chmod +x "$W/id-un-empty/id"
follow_lift "$HA" true '""'; fcache "$HB" 90 90
check "empty id -un and empty set_by never follow -> INVALID: set_by" 'usage-lift: INVALID: set_by' "$(PATH="$W/id-un-empty:$PATH" fshow | tail -1)"
printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":10,"resets_at":%s}}' "$LRESET" > "$W/fc-noacct.json"
follow_lift "$HA" true "\"$ME\""
check "standing lift set by the user, login unreadable and cache without account -> VALID" 'usage-lift: VALID' \
  "$(CLAUDE_ACCOUNT_CONFIG="$W/absent-login.json" bash "$LIFT" show "$W/fc-noacct.json" 2>/dev/null | tail -1)"
follow_lift "$HA" true '"t"'
check "standing lift set by another user, login unreadable and cache without account -> INVALID: account" 'usage-lift: INVALID: account' \
  "$(CLAUDE_ACCOUNT_CONFIG="$W/absent-login.json" bash "$LIFT" show "$W/fc-noacct.json" 2>/dev/null | tail -1)"
rm -f "$USAGE_LIFT_FILE"
lift_followed=true; export lift_followed
check "no lift, inherited env lift_followed=true cannot leak into the ledger row" false \
  "$(fverdict null null >/dev/null; tail -1 "$W/ledger.jsonl" | jq -r '.lift_followed')"
unset lift_followed

NEWL="$W/home/.himmel/state/usage-lift.json"
put_lift() {
  printf '{"window":"seven_day","until":%s,"standing":%s,"account":"%s","set_by":"t","set_at":"x"}' "$2" "${3:-false}" "$ACCT" > "$1"; chmod 600 "$1"
}
# shellcheck disable=SC1090,SC2031 # $LIFT is the lib under test, read in its own subshell
rb_lift() { ( unset USAGE_LIFT_FILE; . "$LIFT"; usage_lift_valid "$W/lc.json" >/dev/null 2>&1; printf '%s:%s' "$?" "$USAGE_LIFT_STANDING" ); }
# shellcheck disable=SC1090,SC2030
env_lift() { ( unset USAGE_LIFT_FILE; [ -z "$1" ] || export USAGE_LIFT_FILE="$1"; . "$LIFT"; usage_lift_valid "$W/lc.json" >/dev/null 2>&1; echo $? ); }
rm -f "$NEWL"
check "no lift file -> no lift" 1:false "$(rb_lift)"
put_lift "$NEWL" $((NOW+3600))
check "usage-lift.json alone lifts" 0:false "$(rb_lift)"
put_lift "$NEWL" $((NOW-10))
check "an expired usage-lift.json -> no lift" 1:false "$(rb_lift)"
put_lift "$NEWL" $((NOW+3600)) true
check "a standing usage-lift.json -> standing" 0:true "$(rb_lift)"
rm -f "$NEWL"
put_lift "$W/alt-new.json" $((NOW-10))
check "USAGE_LIFT_FILE names the lift file" 1 "$(env_lift "$W/alt-new.json")"
( unset USAGE_LIFT_FILE; bash "$LIFT" set "$W/lc.json" >/dev/null 2>&1 )
check "set writes usage-lift.json" present "$([ -e "$NEWL" ] && echo present || echo absent)"
( unset USAGE_LIFT_FILE; bash "$LIFT" clear >/dev/null 2>&1 )
check "clear removes the lift" absent "$([ -e "$NEWL" ] && echo present || echo absent)"
rm -f "$NEWL" "$W/alt-new.json"

mkdir -p "$W/bsddate"
cat > "$W/bsddate/date" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "-d" ] && exit 1
if [ "$1" = "-j" ]; then
  # Portable epoch (days-from-civil), no GNU-only flags: runs on BSD/macOS too.
  v="${4:0:19}"
  y=$((10#${v:0:4})); m=$((10#${v:5:2})); d=$((10#${v:8:2}))
  H=$((10#${v:11:2})); M=$((10#${v:14:2})); S=$((10#${v:17:2}))
  [ "$m" -le 2 ] && y=$((y-1))
  era=$((y/400)); yoe=$((y-era*400))
  mp=$(( (m+9)%12 )); doy=$(( (153*mp+2)/5 + d-1 ))
  doe=$(( yoe*365 + yoe/4 - yoe/100 + doy ))
  days=$(( era*146097 + doe - 719468 ))
  echo $(( days*86400 + H*3600 + M*60 + S )); exit 0
fi
exec /usr/bin/date "$@"
STUB
chmod +x "$W/bsddate/date"
bsd_epoch() { ( PATH="$W/bsddate:$PATH"; . "$REPO/scripts/lib/usage-lift.sh"; _usage_lift_epoch "$1" 2>/dev/null || echo FAIL ); }
check "BSD fallback: +00:00 with fraction -> UTC epoch (control)" 1781006400 "$(bsd_epoch '2026-06-09T12:00:00.123456+00:00')"
check "BSD fallback: Z -> UTC epoch (control)" 1781006400 "$(bsd_epoch '2026-06-09T12:00:00Z')"
check "BSD fallback: +05:30 offset -> rejected, never read as UTC" FAIL "$(bsd_epoch '2026-06-09T12:00:00+05:30')"
check "BSD fallback: -07:00 offset -> rejected, never read as UTC" FAIL "$(bsd_epoch '2026-06-09T12:00:00.5-07:00')"
check "BSD fallback: +0530 offset -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00+0530')"
check "BSD fallback: -0700 offset -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00-0700')"
check "BSD fallback: +05 offset -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00+05')"
check "BSD fallback: -07 offset -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00-07')"
check "BSD fallback: +0000 -> UTC epoch (control)" 1781006400 "$(bsd_epoch '2026-06-09T12:00:00+0000')"
check "BSD fallback: +00 -> UTC epoch (control)" 1781006400 "$(bsd_epoch '2026-06-09T12:00:00+00')"
check "BSD fallback: offset-less -> rejected" FAIL "$(bsd_epoch '2026-06-09T12:00:00')"
gnu_epoch() { ( . "$REPO/scripts/lib/usage-lift.sh"; _usage_lift_epoch "$1" 2>/dev/null || echo FAIL ); }
check "GNU path: offset-less -> rejected" FAIL "$(gnu_epoch '2026-06-09T12:00:00')"
check "GNU path: +00:00 -> UTC epoch (control)" 1781006400 "$(gnu_epoch '2026-06-09T12:00:00+00:00')"
if date -d @0 +%s >/dev/null 2>&1; then  # gnu-ok: probing for GNU date
  check "GNU path: +05:30 -> parsed correctly (control)" 1780986600 "$(gnu_epoch '2026-06-09T12:00:00+05:30')"
fi
check "BSD stub is portable (no GNU date -d)" 0 "$(grep -cE 'date .*-u -d|date -d' "$W/bsddate/date")"

lift_cache() { bash -c '. "$1/scripts/lib/usage-lift.sh"; _usage_lift_default_cache' _ "$REPO"; }
check "usage-lift default cache: CADENCE_USAGE_CACHE is read" "$W/u.json" \
  "$(CADENCE_USAGE_CACHE="$W/u.json" lift_cache)"
verdict_new() {
  printf '%s' "$(stamp_account "$1")" > "$W/c.json"
  CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_LEDGER="$W/ledger-new.jsonl" CADENCE_USAGE_WORKER=newleg CADENCE_USAGE_LANE=native \
  FLEET_PS_CMD="$NO_FLEET" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
check "CADENCE_USAGE_CACHE is read" PROCEED \
  "$(verdict_new "$(fx 10 20 "$NOW" "")")"
check "ledger row goes to CADENCE_USAGE_LEDGER with CADENCE_USAGE_WORKER" newleg \
  "$(tail -1 "$W/ledger-new.jsonl" 2>/dev/null | jq -r '.worker' 2>/dev/null)"
check "a new ledger row carries no pre-rename leg key" false \
  "$(tail -1 "$W/ledger-new.jsonl" 2>/dev/null | jq -r 'has("leg")' 2>/dev/null)"
check "CADENCE_USAGE_MAX_PCT is the ceiling" SKIPPED-BANK \
  "$(CADENCE_USAGE_MAX_PCT=50 verdict_new "$(fx 60 20 "$NOW" "")")"
check "a non-numeric CADENCE_USAGE_MAX_PCT -> BANK-UNKNOWN" BANK-UNKNOWN \
  "$(CADENCE_USAGE_MAX_PCT=abc verdict_new "$(fx 10 20 "$NOW" "")")"
check "CADENCE_USAGE_MAX_AGE is read" BANK-STALE \
  "$(CADENCE_USAGE_MAX_AGE=5 verdict_new "$(fx 10 20 "$((NOW-60))" "")")"
_new_slots="$(mktemp -d "$W/slots.XXXXXX")" || exit 1
check "CADENCE_USAGE_LAUNCH=1 with the fleet at cap -> SKIPPED-FLEET" SKIPPED-FLEET \
  "$(printf '%s' "$(stamp_account "$(fx 10 20 "$NOW" "")")" > "$W/c.json"; CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
     CADENCE_USAGE_LEDGER="$W/ledger-new.jsonl" CADENCE_USAGE_WORKER=newleg CADENCE_USAGE_LAUNCH=1 HIMMEL_FLEET_CAP=4 \
     FLEET_PS_CMD="$p4/ps" FLEET_PROC="$p4/proc" HIMMEL_FLEET_SLOTS="$_new_slots" \
     env -u FLEET_CAP_OK bash -o pipefail "$SUT" </dev/null 2>"$W/err.log")"
_new_stub="$W/claudex-status-new.sh"
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' 'claudex spent measured weekly used=99% free=1%'" > "$_new_stub"; chmod +x "$_new_stub"
check "CADENCE_USAGE_LANE=claudex with CADENCE_USAGE_STATUS_CMD parks on the codex bank" SKIPPED-BANK \
  "$(printf '%s' "$HEALTHY_CACHE" > "$W/c.json"; CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
     CADENCE_USAGE_LEDGER="$W/ledger-new.jsonl" CADENCE_USAGE_WORKER=newleg FLEET_PS_CMD="$NO_FLEET" \
     CADENCE_USAGE_LANE=claudex CADENCE_USAGE_STATUS_CMD="$_new_stub" bash "$SUT" </dev/null 2>"$W/err.log")"
_agy_pay() {
  printf '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":%s,"reset_time":"2026-11-30T20:10:26Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":%s,"reset_time":"2026-11-30T20:10:26Z"}]}]}}}' "$1" "$1" > "$W/agy-usage.json"
  # shellcheck disable=SC2016  # the stub body is written literally
  printf '#!/bin/sh\n[ "$1" = usage ] && [ "$2" = --json ] || exit 64\ncat "%s"\n' "$W/agy-usage.json" > "$W/agy-stub"; chmod +x "$W/agy-stub"
}
for _agy_pair in "0:SKIPPED-BANK" "0.9:PROCEED"; do
  _agy_pay "${_agy_pair%%:*}"
  rm -f "$W/gq-state" "$W/gq-state.third-party"
  check "the chief lane runs the Gemini bank probe: remaining ${_agy_pair%%:*} -> ${_agy_pair#*:}" "${_agy_pair#*:}" \
    "$(printf '%s' "$HEALTHY_CACHE" > "$W/c.json"; CADENCE_USAGE_CACHE="$W/c.json" CADENCE_USAGE_SKIP_REFRESH=1 \
       CADENCE_USAGE_LEDGER="$W/ledger-new.jsonl" CADENCE_USAGE_WORKER=newleg FLEET_PS_CMD="$NO_FLEET" \
       CADENCE_USAGE_LANE=antigravity-t3-chief CADENCE_USAGE_MODEL=gemini-4-neon GEMINI_QUOTA_AGY="$W/agy-stub" GEMINI_QUOTA_TEST_MODE=1 \
       GEMINI_QUOTA_NOW=1795000000 GEMINI_QUOTA_STATE_FILE="$W/gq-state" GEMINI_QUOTA_FLOOR=0.02 GEMINI_QUOTA_TIMEOUT=20 bash "$SUT" </dev/null 2>"$W/err.log")"
done

# shellcheck disable=SC2031
rm -f "$USAGE_LIFT_FILE"
burst_decide() {
  CADENCE_USAGE_CACHE="$1/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/burst-ledger.jsonl" \
    CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/err.log"
}
burst_verdict() {
  local d now; now=$(date +%s); d="$(mktemp -d "$W/burst.XXXXXX")" || return 1; printf '%s' "$d" > "$W/burst-last"
  printf '{"account":"%s","five_hour":{"utilization":%s},"seven_day":{"utilization":%s,"resets_at":"%s"},"primaries_refreshed_at":%s}' \
    "$ACCT" "$1" "$2" "$RESET_ISO" "$now" > "$d/c.json"
  [ "$3" = - ] || printf '%s %s\n' "$((now - ${4:-3420}))" "$3" > "$d/usage-burst-history.tsv"
  [ -z "${5:-}" ] || printf '%s %s\n' "$((now - 1200))" "$5" >> "$d/usage-burst-history.tsv"
  [ -z "${6:-}" ] || printf '%s %s\n' "$((now - 600))" "$6" >> "$d/usage-burst-history.tsv"
  burst_decide "$d"
}
check "burst: degraded, +10 in 57 min, no lift -> SKIPPED-BANK" SKIPPED-BANK "$(burst_verdict null 20 10)"
check "burst: refusal names the cap variable" 1 "$(grep -c 'CADENCE_USAGE_BURST_CAP of 3 points' "$W/err.log")"
burst_rows() { wc -l < "$W/burst-ledger.jsonl" | tr -d ' '; }
burst_rows_before="$(burst_rows)"
check "burst: fresh five_hour, same +10 -> PROCEED" PROCEED "$(burst_verdict 10 20 10)"
check "burst: fresh five_hour decision appended a row" 1 "$(( $(burst_rows) - burst_rows_before ))"
check "burst: fresh five_hour omits the baseline" false \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq 'has("burst_base")')"
burst_rows_before="$(burst_rows)"
check "burst: degraded, +1 under the cap -> PROCEED" PROCEED "$(burst_verdict null 11 10)"
check "burst: quiet degraded decision appended a row" 1 "$(( $(burst_rows) - burst_rows_before ))"
check "burst: quiet degraded decision omits the baseline" false \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq 'has("burst_base")')"
check "burst: degraded, first run with no prior reading -> PROCEED" PROCEED "$(burst_verdict null 20 -)"
burst_verdict null 20 - >/dev/null
check "burst: first run records a reading" 1 "$(wc -l < "$(cat "$W/burst-last")/usage-burst-history.tsv" | tr -d ' ')"
check "burst: reading older than the hour is no baseline -> PROCEED" PROCEED "$(burst_verdict null 20 10 4000)"
check "burst: malformed history row is skipped -> PROCEED" PROCEED "$(burst_verdict null 20 junk)"
check "burst: a high pre-reset reading does not hide a post-reset rise -> SKIPPED-BANK" SKIPPED-BANK "$(burst_verdict null 20 95 3000 08.50 30)"
check "burst: refusal records the numeric minimum, not the newest sample" true \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq '.verdict == "SKIPPED-BANK" and .burst_base == 8.5')"
burst_receipt_line="$(wc -l < "$W/burst-ledger.jsonl" | tr -d ' ')"
burst_dir="$(cat "$W/burst-last")"
printf '%s 19\n' "$(date +%s)" > "$burst_dir/usage-burst-history.tsv"
check "burst: later history changes the next verdict -> PROCEED" PROCEED "$(burst_decide "$burst_dir")"
check "burst: later history leaves the original baseline in the receipt" true \
  "$(sed -n "${burst_receipt_line}p" "$W/burst-ledger.jsonl" | jq '.burst_base == 8.5')"
burst_switch() {
  local d now; now=$(date +%s); d="$(mktemp -d "$W/burst.XXXXXX")" || return 1
  printf '%s 16 %s\n' "$((now - 600))" "$1" > "$d/usage-burst-history.tsv"
  printf '{"account":"%s","five_hour":{},"seven_day":{"utilization":60,"resets_at":"%s"},"primaries_refreshed_at":%s}' \
    "$ACCT" "$RESET_ISO" "$now" > "$d/c.json"
  printf '%s %s' "$(burst_decide "$d")" "$(awk 'END { print NR, $3 }' "$d/usage-burst-history.tsv")"
}
check "burst: 16% of another account, then 60% of this one -> PROCEED" "PROCEED 2 $ACCT" "$(burst_switch 0123456789abcdef)"
check "burst: 16%, then 60% of the same account -> SKIPPED-BANK" "SKIPPED-BANK 2 $ACCT" "$(burst_switch "$ACCT")"
check "burst: cap from the environment is honoured -> PROCEED" PROCEED "$(CADENCE_USAGE_BURST_CAP=12 burst_verdict null 20 10)"
check "burst: explicit off lets a degraded burst through -> PROCEED" PROCEED \
  "$(CADENCE_USAGE_BURST_CAP=off burst_verdict null 20 10)"
check "burst: invalid cap keeps the default brake -> SKIPPED-BANK" SKIPPED-BANK \
  "$(CADENCE_USAGE_BURST_CAP=-1 burst_verdict null 20 10)"
check "burst: invalid cap warns with the value and default" 1 \
  "$(grep -cF 'warning: invalid CADENCE_USAGE_BURST_CAP=-1, using default 3' "$W/err.log")"

check "burst: off still enforces the weekly ceiling -> SKIPPED-BANK" SKIPPED-BANK \
  "$(CADENCE_USAGE_BURST_CAP=off burst_verdict null 100 10)"
check "burst: unrelated ceiling refusal omits the baseline" false \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq 'has("burst_base")')"

bash "$LIFT" set --standing "$W/lc.json" >/dev/null 2>&1
# shellcheck disable=SC2031
check "burst lift: the standing lift is installed" true "$(jq -r '.standing' "$USAGE_LIFT_FILE")"
check "burst lift: standing lift, degraded +10 in 57 min -> PROCEED" PROCEED "$(burst_verdict null 20 10)"
check "burst lift: standing lift warns on stderr" 1 \
  "$(grep -cF 'warning: seven_day rose 10% to 20% within the hour' "$W/err.log")"
check "burst lift: standing lift names the lift in the warning" 1 \
  "$(grep -cF 'proceeding because usage-lift is active' "$W/err.log")"
check "burst lift: standing lift prints no skip line" 0 "$(grep -c 'skipping worker=' "$W/err.log")"
check "burst lift: standing lift ledger row is PROCEED with lift:true" true \
  "$(tail -1 "$W/burst-ledger.jsonl" | jq '.verdict == "PROCEED" and .lift == true')"
check "burst lift: standing lift, seven_day 100 still -> SKIPPED-BANK" SKIPPED-BANK "$(burst_verdict null 100 10)"
check "burst lift: standing lift, burst cap off -> PROCEED" PROCEED \
  "$(CADENCE_USAGE_BURST_CAP=off burst_verdict null 20 10)"
check "burst lift: standing lift, burst cap off prints no burst warning" 0 \
  "$(grep -c 'warning: seven_day rose' "$W/err.log")"
write_lift $((NOW+3600)) "$ACCT"
# shellcheck disable=SC2031
check "burst lift: window lift is installed" false "$(jq -r '.standing // false' "$USAGE_LIFT_FILE")"
check "burst lift: window lift, degraded +10 in 57 min -> PROCEED" PROCEED "$(burst_verdict null 20 10)"
check "burst lift: window lift warns on stderr" 1 \
  "$(grep -cF 'warning: seven_day rose 10% to 20% within the hour' "$W/err.log")"
check "burst lift: window lift, seven_day 100 still -> SKIPPED-BANK" SKIPPED-BANK "$(burst_verdict null 100 10)"
# shellcheck disable=SC2031
rm -f "$USAGE_LIFT_FILE"
check "burst lift: lift cleared, same burst -> SKIPPED-BANK" SKIPPED-BANK "$(burst_verdict null 20 10)"

# shellcheck disable=SC2031
rm -f "$USAGE_LIFT_FILE"
T=2000000000
H=3600
OTHER=bbbbbbbbbbbbbbbb
iso() { jq -rn --argjson t "$1" '$t|todateiso8601'; }
lrow() {
  printf '{"ts":"%s","worker":"w","verdict":"PROCEED","five_hour":"1","seven_day":"%s","age":"0","account":"%s","seven_day_reset":"%s","fable_used":"%s","fable_reset":"%s"}\n' \
    "$(iso "$1")" "$2" "${3:-$ACCT}" "$(iso "${4:-$((T+72*H))}")" "${5:-0}" "$(iso "${4:-$((T+72*H))}")"
}
spare_cache() {
  jq -n --arg a "${A:-$ACCT}" --argjson stamp "${STAMP:-$T}" --argjson sd "$1" --arg sdr "$(iso "$2")" \
    --argjson fu "$3" --arg fr "$(iso "$4")" --argjson fh "${5:-10}" --argjson xu "${6:-0}" \
    '{account:$a, primaries_refreshed_at:$stamp, five_hour:{utilization:$fh}, seven_day:{utilization:$sd, resets_at:$sdr},
      extra_usage:{utilization:$xu}, model_scoped:[{display_name:"Other",utilization:99,resets_at:$fr},{display_name:"Fable",utilization:$fu,resets_at:$fr}]}' > "$W/sc.json"
}
spare_ledger() { { lrow $((T-24*H)) 30; lrow $((T-12*H)) 35; lrow "$T" 40; } > "$W/spare.jsonl"; }
spare() {
  CADENCE_USAGE_CACHE="$W/sc.json" CADENCE_USAGE_LEDGER="$W/spare.jsonl" CADENCE_USAGE_NOW="${NOW_AT:-$T}" \
  CADENCE_USAGE_SKIP_REFRESH=1 FLEET_PS_CMD="$NO_FLEET" PATH="${JQ_DIR:-}$REAL_PATH" bash "$SUT" --fable-spare </dev/null 2>"$W/err.log"
}
in_use() { spare | grep -v 'fable_spare=idle'; }
field() { in_use | grep -o " $1=[^ ]*" | cut -d= -f2; }
YES="bank-preflight: fable_spare=yes left=30.0 reset_in=72h window=fable account=$ACCT window_binding=weekly"

spare_ledger; spare_cache 40 $((T+72*H)) 0 $((T+72*H))
check "spare: 40% used 96h in, rising 30->40 over 24h, Fable at index 1 -> yes left=30.0" "$YES" "$(in_use)"
spare >/dev/null; check "spare: --fable-spare exits 0" 0 "$?"
comma="$(locale -a 2>/dev/null | grep -iE '^de_DE\.utf-?8$' | head -1)"
if [ -n "$comma" ]; then
  check "spare: a comma-decimal locale gives the same line and no number error" "$YES 0" \
    "$(export LC_ALL='' LC_NUMERIC="$comma"; in_use) $(grep -c 'invalid number' "$W/err.log")"
else
  echo "SKIP - spare: no de_DE locale on this machine"
fi

{ lrow $((T-6*H)) 0 "$ACCT" $((T+42*H)); lrow $((T-3*H)) 12 "$ACCT" $((T+42*H)); lrow "$T" 24 "$ACCT" $((T+42*H)); } > "$W/spare.jsonl"
spare_cache 24 $((T+42*H)) 0 $((T+42*H))
check "spare: a login switched to 6h ago that rose 0->24 reads no" no "$(field fable_spare)"
check "spare: ... because the trailing rate leaves nothing" 0.0 "$(field left)"

{ lrow $((T-24*H)) 46.3; lrow "$T" 46.3; } > "$W/spare.jsonl"; spare_cache 46.3 $((T+72*H)) 0 $((T+72*H))
check "spare: left 19 reads no" "no 19.0" "$(field fable_spare) $(field left)"
check "spare: a Fable window with room but a weekly window without reads no" weekly "$(field window_binding)"

spare_ledger; spare_cache 40 $((T+72*H)) 0 $((T+72*H)) 80
check "spare: 5-hour at 80 reads no" no "$(field fable_spare)"
{ lrow $((T-5*H)) 39; lrow "$T" 40; } > "$W/spare.jsonl"; spare_cache 40 $((T+72*H)) 0 $((T+72*H))
check "spare: under 6 hours of the login's ledger rows reads no" no "$(field fable_spare)"
spare_ledger; spare_cache 99 $((T+72*H)) 0 $((T+72*H)) 10 5
check "spare: extra usage spent with the allowance at 99% reads no" no "$(field fable_spare)"

spare_cache 40 $((T+72*H)) 0 $((T+72*H))
bash "$LIFT" set --standing "$W/lc.json" >/dev/null 2>&1
# shellcheck disable=SC2031
check "spare: a standing usage lift is installed" true "$(jq -r '.standing' "$USAGE_LIFT_FILE")"
check "spare: a standing usage lift does not change the reading" "$YES" "$(in_use)"
# shellcheck disable=SC2031
rm -f "$USAGE_LIFT_FILE"

spare_cache 10 $((T+72*H)) 60 $((T+24*H))
{ lrow $((T-24*H)) 10 "$ACCT" $((T+72*H)) 60; lrow "$T" 10 "$ACCT" $((T+72*H)) 60; } > "$W/spare.jsonl"
check "spare: window_binding names the lower window and prints its reset_in" \
  "bank-preflight: fable_spare=yes left=30.0 reset_in=24h window=fable account=$ACCT window_binding=fable" "$(in_use)"

jq 'del(.model_scoped[1])' "$W/sc.json" > "$W/sc2.json" && mv "$W/sc2.json" "$W/sc.json"
UNKNOWN="bank-preflight: fable_spare=unknown left=? reset_in=?h window=? account=? window_binding=? reason="
check "spare: no Fable entry in model_scoped reads unknown" "${UNKNOWN}no-fable-window" "$(in_use)"
rm -f "$W/sc.json"
check "spare: a missing cache reads unknown" "${UNKNOWN}missing" "$(in_use)"
printf 'not json' > "$W/sc.json"
check "spare: a malformed cache reads unknown" "${UNKNOWN}malformed" "$(in_use)"
spare_cache '"x"' $((T+72*H)) 0 $((T+72*H))
check "spare: a malformed weekly reading reads unknown" "${UNKNOWN}malformed" "$(in_use)"
STAMP=$((T-601)) spare_cache 40 $((T+72*H)) 0 $((T+72*H))
check "spare: a stale cache reads unknown" "${UNKNOWN}stale" "$(in_use)"
spare_cache 40 $((T-H)) 0 $((T+72*H))
check "spare: a reset already past reads unknown" "${UNKNOWN}reset" "$(in_use)"
A=deadbeefdeadbeef spare_cache 40 $((T+72*H)) 0 $((T+72*H))
check "spare: a cache stamped by another login reads unknown with account=?" "${UNKNOWN}account" "$(in_use)"

{ lrow $((T-192*H)) 20 cccccccccccccccc $((T+100*H)); lrow $((T-156*H)) 70 dddddddddddddddd $((T+100*H))
  lrow $((T-24*H)) 30; lrow $((T-12*H)) 35; lrow $((T-H)) 55 "$OTHER" $((T+100*H)); lrow "$T" 40; } > "$W/spare.jsonl"
spare_cache 40 $((T+72*H)) 0 $((T+72*H))
idle="$(spare | grep 'fable_spare=idle')"
check "spare: another login sampled within 7 days prints an idle line" \
  "bank-preflight: fable_spare=idle left<=45.0 reset_in=100h account=$OTHER seen=1h" "$(printf '%s\n' "$idle" | grep "$OTHER")"
check "spare: one sampled 8 days ago prints none, this login prints none" "0 0" \
  "$(printf '%s\n' "$idle" | grep -c cccccccccccccccc) $(printf '%s\n' "$idle" | grep -c "$ACCT")"
check "spare: the 6.5-day-old login is listed now" 1 "$(printf '%s\n' "$idle" | grep -c dddddddddddddddd)"
check "spare: a day later the same stale cache reads unknown" "${UNKNOWN}stale" "$(NOW_AT=$((T+24*H)) in_use)"
STAMP=$((T+24*H)) spare_cache 40 $((T+72*H)) 0 $((T+72*H))
check "spare: a day later hours to reset have moved" 48h "$(NOW_AT=$((T+24*H)) field reset_in)"
check "spare: a day later the 7-day idle cutoff has moved" 0 "$(NOW_AT=$((T+24*H)) spare | grep -c dddddddddddddddd)"
printf '%s\n' "$(lrow $((T-24*H)) 10)" "$(lrow $((T+23*H)) 40)" > "$W/spare.jsonl"
check "spare: a day later the 24-hour trailing window has moved (1h of history left)" no "$(NOW_AT=$((T+24*H)) field fable_spare)"

normal() {
  CADENCE_USAGE_CACHE="$W/sc.json" CADENCE_USAGE_LEDGER="$W/normal.jsonl" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" PATH="${JQ_DIR:-}$REAL_PATH" bash "$SUT" </dev/null 2>"$W/err.log"
}
real=$(date +%s)
rm -f "$W/normal.jsonl"
for case_ in 40:0 70:0 40:none; do
  STAMP=$real spare_cache "${case_%:*}" $((real+72*H)) 0 $((real+72*H))
  [ "${case_#*:}" = none ] && { jq 'del(.model_scoped)' "$W/sc.json" > "$W/sc2.json" && mv "$W/sc2.json" "$W/sc.json"; }
  v="$(normal)"; rc=$?
  check "spare: a normal run's verdict, exit code and output ignore the spare state ($case_)" "PROCEED 0 0" \
    "$v $rc $(grep -c fable_spare "$W/err.log")"
done
rm -f "$W/normal.jsonl"
STAMP=$real spare_cache 40 $((real+72*H)) 5 $((real+48*H)); normal >/dev/null
check "spare: the ledger row has exactly the fixed schema" \
  "account,age,degraded,fable_reset,fable_used,five_hour,lift,lift_followed,seven_day,seven_day_reset,ts,verdict,worker" \
  "$(jq -r 'keys|join(",")' "$W/normal.jsonl")"
check "spare: the ledger row carries account, resets and Fable use" \
  "$ACCT $(iso $((real+72*H))) 5 $(iso $((real+48*H)))" \
  "$(jq -r '"\(.account) \(.seven_day_reset) \(.fable_used) \(.fable_reset)"' "$W/normal.jsonl")"
rm -f "$W/normal.jsonl"
STAMP=$real spare_cache 40 $((real+96*H)) 9 $((real+96*H)); cp "$W/sc.json" "$W/sc-next.json"
STAMP=$real spare_cache 40 $((real+72*H)) 5 $((real+48*H))
mkdir -p "$W/jq-next" "$W/jq-other"
cat > "$W/jq-next/jq" <<'EOF'
#!/usr/bin/env bash
W=${0%/*/*} PATH=${PATH#*:}
if [[ "$*" != *extra_usage.utilization* ]]; then exec jq "$@"; fi
jq "$@" > "$W/sc.read" &&
  cp "$W/sc-next.json" "$W/sc.tmp" && mv "$W/sc.tmp" "$W/sc.json" &&
  cat "$W/sc.read"
EOF
cat > "$W/jq-other/jq" <<'EOF'
#!/usr/bin/env bash
W=${0%/*/*} PATH=${PATH#*:}
jq "$@"; rc=$?
if [[ "$*" == *'then .account else empty'* ]]; then cp "$W/sc-other.json" "$W/sc.tmp" && mv "$W/sc.tmp" "$W/sc.json"; fi
exit "$rc"
EOF
chmod +x "$W/jq-next/jq" "$W/jq-other/jq"
JQ_DIR="$W/jq-next:" normal >/dev/null
check "spare: a cache rewritten mid-run does not mix its fields into the ledger row" \
  "40 $(iso $((real+72*H))) 5" "$(command jq -r '"\(.seven_day) \(.seven_day_reset) \(.fable_used)"' "$W/normal.jsonl")"
check "spare: ... and the rewrite did happen" "$(iso $((real+96*H)))" "$(command jq -r .seven_day.resets_at "$W/sc.json")"
rm -f "$W/normal.jsonl"
A=deadbeefdeadbeef STAMP=$real spare_cache 11 $((real+72*H)) 5 $((real+48*H)); cp "$W/sc.json" "$W/sc-other.json"
STAMP=$real spare_cache 40 $((real+72*H)) 5 $((real+48*H)); cp "$W/sc.json" "$W/sc-next.json"; cp "$W/sc-other.json" "$W/sc.json"
raced="$(JQ_DIR="$W/jq-next:" normal)"
check "spare: another login's reading followed by this login's cache is BANK-UNKNOWN" BANK-UNKNOWN "$raced"
rm -f "$W/normal.jsonl"
A=deadbeefdeadbeef spare_cache 11 $((T+72*H)) 0 $((T+72*H)); cp "$W/sc.json" "$W/sc-other.json"
spare_ledger; spare_cache 40 $((T+72*H)) 0 $((T+72*H))
raced="$(JQ_DIR="$W/jq-other:" in_use)"
check "spare: another login's cache written after the account check reads unknown" "${UNKNOWN}account" "$raced"
A=deadbeefdeadbeef STAMP=$real spare_cache 40 $((real+72*H)) 5 $((real+48*H)); normal >/dev/null
check "spare: a mismatched cache writes account=? and no reset" "? " "$(jq -r '"\(.account) \(.seven_day_reset)"' "$W/normal.jsonl")"

spare_ledger; spare_cache 40 $((T+72*H)) 0 $((T+72*H))
before_sum="$(cksum < "$W/spare.jsonl")"
HIMMEL_FLEET_SLOTS="$W/spare-slots" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=spareleg spare >/dev/null
check "spare: --fable-spare writes no ledger row and reserves nothing" "$before_sum no" \
  "$(cksum < "$W/spare.jsonl") $([ -e "$W/spare-slots" ] && echo yes || echo no)"

printf '#!/usr/bin/env bash\nexit 1\n' > "$W/producer-fails.sh"; chmod +x "$W/producer-fails.sh"
STAMP=$((real-4000)) spare_cache 40 $((real+72*H)) 0 $((real+72*H))
check "spare: a failing producer leaves a stale cache -> unknown stale" "${UNKNOWN}stale" \
  "$(CADENCE_USAGE_CACHE="$W/sc.json" CADENCE_USAGE_LEDGER="$W/spare.jsonl" CADENCE_USAGE_PRODUCER="$W/producer-fails.sh" bash "$SUT" --fable-spare </dev/null 2>/dev/null)"

printf '#!/usr/bin/env bash\necho call >> "%s/oauth-calls"\necho "{}"\n' "$W" > "$W/oauth.sh"; chmod +x "$W/oauth.sh"
refresh_run() {
  CADENCE_USAGE_CACHE="$W/sc.json" CADENCE_USAGE_LEDGER="$W/spare.jsonl" USAGE_OAUTH_CMD="$W/oauth.sh" \
  HUD_USAGE_SNAPSHOT="$W/hud.json" bash "$SUT" --fable-spare </dev/null >/dev/null 2>&1
}
rm -f "$W/oauth-calls"
refresh_run; refresh_run
check "spare: a stale cache is refreshed once and not again within 5 minutes" 1 "$(wc -l < "$W/oauth-calls" 2>/dev/null | tr -d ' ')"
STAMP=$real spare_cache 40 $((real+72*H)) 0 $((real+72*H)); rm -f "$W/oauth-calls"; refresh_run
check "spare: a fresh cache is not refreshed" no "$([ -e "$W/oauth-calls" ] && echo yes || echo no)"

cat > "$W/swap-producer.sh" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
printf '%s' "${USAGE_FORCE_REFRESH:-}" > "$SWAP_SEEN"
if [ "${USAGE_FORCE_REFRESH:-}" = 1 ] && [ -n "${SWAP_NEW:-}" ]; then printf '%s' "$SWAP_NEW" > "$CLAUDE_USAGE_CACHE"; fi
EOF
chmod +x "$W/swap-producer.sh"
swap_run() {
  printf '{"five_hour":{},"seven_day":{"utilization":0},"primaries_refreshed_at":%s,"account":"%s"}' "$NOW" "$1" > "$W/swap.json"
  rm -f "$W/swap-seen"
  SWAP_SEEN="$W/swap-seen" SWAP_NEW="$2" CADENCE_USAGE_CACHE="$W/swap.json" CADENCE_USAGE_PRODUCER="$W/swap-producer.sh" \
    CADENCE_USAGE_LEDGER="$W/swap.jsonl" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/err.log"
}
NOW=$(date +%s)
fresh="{\"five_hour\":{},\"seven_day\":{\"utilization\":0},\"primaries_refreshed_at\":$NOW,\"account\":\"$ACCT\"}"
check "account swap -> forced refresh, then PROCEED" PROCEED "$(swap_run deadbeefdeadbeef "$fresh")"
check "account swap -> producer saw USAGE_FORCE_REFRESH=1" 1 "$(cat "$W/swap-seen")"
check "account swap, probe fails -> BANK-UNKNOWN" BANK-UNKNOWN "$(swap_run deadbeefdeadbeef "")"
check "same account -> PROCEED" PROCEED "$(swap_run "$ACCT" "")"
check "same account -> refresh not forced" "" "$(cat "$W/swap-seen")"

printf '%s\n' '#!/usr/bin/env bash' "echo '$(fx 12 34 "" "")'" > "$W/fetch-ok.sh"
chmod +x "$W/fetch-ok.sh"
stamp_account "$(fx 95 95 "$((NOW-900))" "")" | jq '.oauth_checked_at = .primaries_refreshed_at' > "$W/aged.json"
check "same account: the old reading refuses without refresh" BANK-STALE \
  "$(CADENCE_USAGE_CACHE="$W/aged.json" CADENCE_USAGE_LEDGER="$W/aged.jsonl" CADENCE_USAGE_SKIP_REFRESH=1 FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/aged.err")"
aged_verdict="$(CADENCE_USAGE_CACHE="$W/aged.json" CADENCE_USAGE_LEDGER="$W/aged.jsonl" HUD_USAGE_SNAPSHOT="$W/aged-hud.json" \
  USAGE_OAUTH_TTL=3540 USAGE_OAUTH_CMD="$W/fetch-ok.sh" FLEET_PS_CMD="$NO_FLEET" bash "$SUT" </dev/null 2>"$W/aged.err")"
check "same account: the refreshed reading replaces a stale refusal" PROCEED "$aged_verdict"
check "same account: both windows and the timestamp are refreshed together" true \
  "$(jq --arg a "$ACCT" --argjson now "$NOW" '.account == $a and .primaries_refreshed_at >= $now and .five_hour.utilization == 12 and .seven_day.utilization == 34' "$W/aged.json")"

NULL_CLAUDE="$W/null-claude.js"
cat > "$NULL_CLAUDE" <<'NULL_EOF'
#!/usr/bin/env node
const { createInterface } = require("node:readline");
const reply = (id, response) => process.stdout.write(JSON.stringify({ type: "control_response", response: { subtype: "success", request_id: id, response } }) + "\n");
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  if (m.request.subtype === "initialize") return reply(m.request_id, { commands: [], account: {} });
  if (m.request.subtype === "get_usage") reply(m.request_id, { rate_limits_available: true, rate_limits: null });
});
setInterval(() => {}, 1000);
NULL_EOF
chmod +x "$NULL_CLAUDE"
null_probe_verdict() {
  printf '{"account":"%s","five_hour":{"utilization":%s},"seven_day":{"utilization":%s},"primaries_refreshed_at":%s}' "$ACCT" "$1" "$2" "$3" > "$W/np.json"
  rm -f "$W/np.json.probe-failed"
  CADENCE_USAGE_CACHE="$W/np.json" CLAUDE_USAGE_PROBE_BIN="$NULL_CLAUDE" CLAUDE_USAGE_PROBE_TIMEOUT_MS=4000 \
  CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_WORKER=testleg FLEET_PS_CMD="$NO_FLEET" \
    bash "$SUT" </dev/null 2>"$W/err.log"
}
check "13097: a stale low-utilisation cache stays BANK-STALE when the probe has no limits to report" BANK-STALE "$(null_probe_verdict 25 25 $((NOW-7200)))"
check "13097: a stale high-utilisation cache stays refused when the probe has no limits to report" BANK-STALE "$(null_probe_verdict 95 95 $((NOW-7200)))"
check "13097: the probe's no-limits reason is recorded for the operator" "claude-usage-probe: CLI has no rate limits to report right now" "$(head -n 1 "$W/np.json.probe-failed" 2>/dev/null)"
check "13097: a fresh over-cap cache is still SKIPPED-BANK when the probe has no limits to report" SKIPPED-BANK "$(null_probe_verdict 95 95 "$(date +%s)")"
check "13097: a fresh under-cap cache still PROCEEDs" PROCEED "$(null_probe_verdict 25 25 "$(date +%s)")"

t3_verdict() {
  local at i
  at=$(jq -rn --argjson t "$(($(date +%s) - $3))" '$t | todateiso8601')
  mkdir -p "$HOME/.t3/caches"
  printf '%s' '{"oauthAccount":{"accountUuid":"uuid-bank-preflight-test","emailAddress":"a@example.invalid","organizationUuid":"org-1"}}' > "$HOME/.claude.json"
  for i in "" _chief; do
    printf '{"driver":"claudeAgent","enabled":true,"auth":{"status":"authenticated","email":"a@example.invalid","workspaceId":"org-1"},"usageLimits":{"checkedAt":"%s","windows":[{"id":"five_hour","label":"Session","usedPercent":%s},{"id":"seven_day","label":"Weekly","usedPercent":%s}]}}' \
      "$at" "$1" "$2" > "$HOME/.t3/caches/claudeAgent$i.json"
  done
  null_probe_verdict 25 25 $((NOW-7200))
  rm -rf "$HOME/.t3"
}
check "13097: a stale cache PROCEEDs on a fresh under-cap T3 Code reading" PROCEED "$(t3_verdict 30 40 120)"
check "13097: a T3 Code reading of an exhausted five_hour is SKIPPED-BANK" SKIPPED-BANK "$(t3_verdict 100 40 120)"
check "13097: a T3 Code reading of an exhausted seven_day is SKIPPED-BANK" SKIPPED-BANK "$(t3_verdict 30 100 120)"
check "13097: a T3 Code reading past the age limit stays BANK-STALE" BANK-STALE "$(t3_verdict 30 40 3600)"

printf '%s\n' '#!/usr/bin/env bash' 'echo "WARN usage-cache-producer: usage fetch failed (claude-usage-probe: spawn failed: EPERM); keeping previous cache" >&2' > "$W/producer-warns.sh"
printf '%s' "$(stamp_account "$(fx 10 20 "$(date +%s)" "")")" > "$W/warn.json"
CADENCE_USAGE_CACHE="$W/warn.json" CADENCE_USAGE_PRODUCER="$W/producer-warns.sh" CADENCE_USAGE_LEDGER="$W/ledger.jsonl" FLEET_PS_CMD="$NO_FLEET" \
  bash "$SUT" </dev/null >/dev/null 2>"$W/warn.err"
check "13036: the usage probe's failure reason reaches the preflight's stderr" "1" "$(grep -c 'spawn failed: EPERM' "$W/warn.err")"

echo "passed=$PASS failed=$FAIL"; [ "$FAIL" -eq 0 ]
