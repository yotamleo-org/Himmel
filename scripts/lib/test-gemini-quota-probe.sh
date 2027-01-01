#!/usr/bin/env bash
set -uo pipefail
unset GEMINI_QUOTA_GROUP GEMINI_QUOTA_FLOOR GEMINI_QUOTA_TIMEOUT GEMINI_QUOTA_STATE_FILE GEMINI_QUOTA_AGY GEMINI_QUOTA_NOW GEMINI_QUOTA_TEST_MODE PF_LANE
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="${GEMINI_PROBE_SUT:-$REPO/scripts/lib/gemini-quota-probe.sh}"
PASS=0; FAIL=0
W="$(mktemp -d -t gemini-quota-probe.XXXXXX)" || { echo "FAIL - mktemp" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
# shellcheck source=scripts/lib/timeout-bin.sh
. "$REPO/scripts/lib/timeout-bin.sh" 2>/dev/null

NOW=1795000000
FUT="2026-11-30T20:10:26Z"; FUT2="2026-12-01T00:00:00Z"
PAST="2026-11-01T00:00:00Z"; EPOCH="1970-01-01T00:00:00Z"

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }
has() { case "$3" in *"$2"*) PASS=$((PASS+1)); echo "ok - $1";; *) FAIL=$((FAIL+1)); echo "FAIL - $1: '$3' lacks '$2'";; esac; }

payload() {
  cat <<EOF
{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
 {"name":"Gemini Models","buckets":[
  {"id":"gemini-weekly","window":"weekly","remaining_fraction":$1,"reset_time":"$2"},
  {"id":"gemini-5h","window":"5h","remaining_fraction":$3,"reset_time":"$4"}]},
 {"name":"Claude and GPT models","buckets":[
  {"id":"3p-weekly","window":"weekly","remaining_fraction":0,"reset_time":"$FUT"}]}]}}}
EOF
}
stub_json() { printf '#!/bin/sh\ncat "%s"\n' "$2" > "$W/$1"; chmod +x "$W/$1"; }

probe() {
  local agy="$1"; shift
  OUT="$(GEMINI_QUOTA_FLOOR=0.02 GEMINI_QUOTA_TIMEOUT=20 GEMINI_QUOTA_AGY="$agy" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" GEMINI_QUOTA_STATE_FILE="$W/state" \
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 30} bash "$SUT" "$@" 2>/dev/null)"; RC=$?
}

echo "== 1. empty bucket refuses (RED on base: admitted) =="
payload 0.4 "$FUT" 0 "$FUT2" > "$W/empty5h.json"; stub_json agy-empty5h "$W/empty5h.json"
probe "$W/agy-empty5h"
check "empty 5h bucket, future reset → exit 1" 1 "$RC"
has "empty 5h bucket → GEMINI-EMPTY token" "GEMINI-EMPTY until=2026-12-01T00:00:00Z" "$OUT"
has "per-bucket state line printed" "gemini-5h" "$OUT"
payload 0 "$FUT" 1 "$FUT2" > "$W/emptywk.json"; stub_json agy-emptywk "$W/emptywk.json"
probe "$W/agy-emptywk"
check "empty weekly bucket alone → exit 1" 1 "$RC"
payload 0 "$FUT" 0 "$FUT2" > "$W/emptyboth.json"; stub_json agy-emptyboth "$W/emptyboth.json"
probe "$W/agy-emptyboth"
has "both empty → empty_until is the LATER reset" "until=2026-12-01T00:00:00Z" "$OUT"
payload 1 "$FUT" 0.01 "$FUT2" > "$W/floor.json"; stub_json agy-floor "$W/floor.json"
probe "$W/agy-floor"
check "five hours at 0.01, under the 0.02 floor → exit 1" 1 "$RC"
payload 0.01 "$FUT" 1 "$FUT2" > "$W/week99.json"; stub_json agy-week99 "$W/week99.json"
probe "$W/agy-week99"
check "a week used to 99 percent still admits → exit 0" 0 "$RC"

echo "== 2. full bucket admits (control) =="
payload 0.5 "$FUT" 0.99 "$FUT2" > "$W/full.json"; stub_json agy-full "$W/full.json"
probe "$W/agy-full"
check "full buckets → exit 0" 0 "$RC"
has "full buckets → GEMINI-ADMIT" "GEMINI-ADMIT" "$OUT"
check "the Claude and GPT group is ignored when empty" 0 "$RC"

echo "== 3. a reset in the past, or no window running, admits =="
payload 0 "$PAST" 0 "$PAST" > "$W/past.json"; stub_json agy-past "$W/past.json"
probe "$W/agy-past"
check "empty fraction, reset already past → exit 0" 0 "$RC"
payload 0 "$EPOCH" 0 "$EPOCH" > "$W/epoch.json"; stub_json agy-epoch "$W/epoch.json"
probe "$W/agy-epoch"
check "epoch reset (no window running) → exit 0" 0 "$RC"

echo "== 4. probe failure → unknown, non-zero (the caller default refuses) =="
probe "$W/no-such-agy"
check "agy missing → exit 2" 2 "$RC"
has "agy missing → GEMINI-UNKNOWN" "GEMINI-UNKNOWN" "$OUT"
printf 'not json at all' > "$W/garbage.json"; stub_json agy-garbage "$W/garbage.json"
probe "$W/agy-garbage"
check "unreadable JSON → exit 2" 2 "$RC"
printf '{"status":"SUCCESS","command":{"data":{"groups":[]}}}' > "$W/nogroup.json"; stub_json agy-nogroup "$W/nogroup.json"
probe "$W/agy-nogroup"
check "no Gemini group in the payload → exit 2" 2 "$RC"
printf '{"status":"ERROR","command":{"data":{"groups":[]}}}' > "$W/err.json"; stub_json agy-err "$W/err.json"
probe "$W/agy-err"
check "status not SUCCESS → exit 2" 2 "$RC"
printf '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"x","remaining_fraction":"high","reset_time":"%s"}]}]}}}' "$FUT" > "$W/badfrac.json"
stub_json agy-badfrac "$W/badfrac.json"
probe "$W/agy-badfrac"
check "non-numeric remaining_fraction → exit 2" 2 "$RC"
printf '#!/bin/sh\necho oops >&2\nexit 2\n' > "$W/agy-rc2"; chmod +x "$W/agy-rc2"
probe "$W/agy-rc2"
check "agy exits non-zero → exit 2" 2 "$RC"
sed 's/"status":"SUCCESS"/"status":"ERROR"/' "$W/full.json" > "$W/errfull.json"; stub_json agy-errfull "$W/errfull.json"
probe "$W/agy-errfull"
check "status ERROR with full Gemini buckets → exit 2" 2 "$RC"
for bad in null false; do
  sed "s/\"status\":\"SUCCESS\"/\"status\":$bad/" "$W/full.json" > "$W/st$bad.json"; stub_json "agy-st$bad" "$W/st$bad.json"
  probe "$W/agy-st$bad"
  check "status $bad with full Gemini buckets → exit 2" 2 "$RC"
done
printf '#!/bin/sh\ncat "%s"\nexit 2\n' "$W/full.json" > "$W/agy-rc2full"; chmod +x "$W/agy-rc2full"
probe "$W/agy-rc2full"
check "agy exits non-zero while printing a full SUCCESS payload → exit 2" 2 "$RC"
if [ -n "$_TIMEOUT_BIN" ]; then
  printf '#!/bin/sh\nsleep 30\n' > "$W/agy-hang"; chmod +x "$W/agy-hang"
  T0="$(date +%s)"
  OUT="$(GEMINI_QUOTA_TIMEOUT=1 GEMINI_QUOTA_AGY="$W/agy-hang" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" GEMINI_QUOTA_STATE_FILE="$W/state" \
    "$_TIMEOUT_BIN" 20 bash "$SUT" 2>/dev/null)"; RC=$?
  check "a hung agy is cut off → exit 2" 2 "$RC"
  check "the hang is bounded under 10s" 1 "$([ $(( $(date +%s) - T0 )) -lt 10 ] && echo 1 || echo 0)"
else
  echo "skip - no timeout binary: the bounded-hang rows"
fi

echo "== 5. the output-line backstop =="
rm -f "$W/state"
LINE='⚠ Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 3h26m16s.'
probe "$W/agy-full" --record "$LINE"
check "--record of the quota line → exit 0" 0 "$RC"
check "state file holds now + 3h26m16s" "$((NOW + 3*3600 + 26*60 + 16))" "$(cat "$W/state" 2>/dev/null)"
probe "$W/agy-full"
check "a recorded cap marks the group empty although /usage reads full → exit 1" 1 "$RC"
has "backstop empty carries its until" "GEMINI-EMPTY until=" "$OUT"
printf '%s\n' "$((NOW - 5))" > "$W/state"
probe "$W/agy-full"
check "an expired backstop admits again" 0 "$RC"
for case_ in "Resets in 59m51s.|3591" "Resets in 26m47s|1607" "Resets in 1d2h.|93600" "Resets in 45s|45"; do
  want="${case_##*|}"; txt="${case_%|*}"
  rm -f "$W/state"
  probe "$W/agy-full" --record "Individual quota reached. ... $txt"
  check "parse '$txt'" "$((NOW + want))" "$(cat "$W/state" 2>/dev/null)"
done
rm -f "$W/state"
probe "$W/agy-full" --record "all good, nothing to see"
check "a line that is not the quota line → exit 2" 2 "$RC"
check "…and writes no state" "no" "$([ -e "$W/state" ] && echo yes || echo no)"
probe "$W/agy-full" --record "Individual quota reached. Resets in soon"
check "the quota line without a duration → exit 2" 2 "$RC"
printf 'garbage' > "$W/state"
probe "$W/agy-full"
check "a garbled state file is ignored, /usage decides" 0 "$RC"

rm -f "$W/state"
probe "$W/agy-full" --record "Individual quota reached. Resets in 40h"
probe "$W/agy-full" --record "Individual quota reached. Resets in 5m"
check "a shorter later cap does not erase a longer one" "$((NOW + 40*3600))" "$(cat "$W/state" 2>/dev/null)"
rm -f "$W/state"
PIDS=""
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do
  GEMINI_QUOTA_FLOOR=0.02 GEMINI_QUOTA_AGY="$W/agy-full" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" GEMINI_QUOTA_STATE_FILE="$W/state" \
    bash "$SUT" --record "Individual quota reached. Resets in ${n}h" >/dev/null 2>&1 &
  PIDS="$PIDS $!"
done
BAD=0
for p in $PIDS; do wait "$p" || BAD=$((BAD + 1)); done
check "every concurrent record exits 0" 0 "$BAD"
check "twelve concurrent records keep the longest deadline" "$((NOW + 12*3600))" "$(cat "$W/state" 2>/dev/null)"
rm -f "$W/state"

echo "== 6. an unreadable reset_time =="
payload 0 "not-a-date" 1 "$FUT2" > "$W/badreset.json"; stub_json agy-badreset "$W/badreset.json"
probe "$W/agy-badreset"
check "empty bucket with an unreadable reset_time → exit 2, not admitted" 2 "$RC"
payload 0.9 "not-a-date" 1 "$FUT2" > "$W/badresetfull.json"; stub_json agy-badresetfull "$W/badresetfull.json"
probe "$W/agy-badresetfull"
check "a full bucket with an unreadable reset_time still admits" 0 "$RC"

echo "== 7. the Claude and GPT pool, selected by group =="
payload3p() {
  cat <<EOF
{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
 {"name":"Gemini Models","buckets":[
  {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.9,"reset_time":"$FUT"},
  {"id":"gemini-5h","window":"5h","remaining_fraction":0.9,"reset_time":"$FUT2"}]},
 {"name":"Claude and GPT models","buckets":[
  {"id":"3p-weekly","window":"weekly","remaining_fraction":$1,"reset_time":"$2"},
  {"id":"3p-5h","window":"5h","remaining_fraction":$3,"reset_time":"$4"}]}]}}}
EOF
}
probe3p() {
  local agy="$1"; shift
  OUT="$(GEMINI_QUOTA_GROUP="Claude and GPT models" GEMINI_QUOTA_FLOOR=0.02 GEMINI_QUOTA_TIMEOUT=20 GEMINI_QUOTA_AGY="$agy" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" GEMINI_QUOTA_STATE_FILE="$W/state3p" \
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 30} bash "$SUT" "$@" 2>/dev/null)"; RC=$?
}
payload3p 0 "$FUT" 1 "$FUT2" > "$W/3p-empty.json"; stub_json agy-3p-empty "$W/3p-empty.json"
probe3p "$W/agy-3p-empty"
check "empty Claude weekly bucket, Gemini full → exit 1" 1 "$RC"
has "the verdict names the third-party pool" "THIRD-PARTY-EMPTY until=2026-11-30T20:10:26Z" "$OUT"
payload3p 1 "$FUT" 1 "$FUT2" > "$W/3p-full.json"; stub_json agy-3p-full "$W/3p-full.json"
probe3p "$W/agy-3p-full"
check "full Claude buckets → exit 0 (control)" 0 "$RC"
has "full Claude buckets → THIRD-PARTY-ADMIT" "THIRD-PARTY-ADMIT" "$OUT"
payload3p 0 "$PAST" 0 "$PAST" > "$W/3p-past.json"; stub_json agy-3p-past "$W/3p-past.json"
probe3p "$W/agy-3p-past"
check "empty Claude fraction, reset already past → exit 0" 0 "$RC"
printf '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","remaining_fraction":0,"reset_time":"%s"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","remaining_fraction":1,"reset_time":"%s"}]}]}}}' "$FUT2" "$FUT" > "$W/gem-empty-3p-full.json"
stub_json agy-gem-empty "$W/gem-empty-3p-full.json"
probe3p "$W/agy-gem-empty"
check "an empty Gemini group does not block the Claude pool" 0 "$RC"
rm -f "$W/state3p.third-party"
probe3p "$W/agy-3p-full" --record "⚠ Third-party quota reached. Please switch to Gemini models or upgrade your subscription to increase your limits. Resets in 4h48m18s."
check "--record of the Third-party line → exit 0" 0 "$RC"
check "Claude state file holds now + 4h48m18s" "$((NOW + 4*3600 + 48*60 + 18))" "$(cat "$W/state3p.third-party" 2>/dev/null)"
check "the Claude record leaves the Gemini state untouched" "no" "$([ -e "$W/state3p" ] && echo yes || echo no)"
probe3p "$W/agy-3p-full"
check "a recorded Third-party cap marks the Claude pool empty although /usage reads full → exit 1" 1 "$RC"
probe3p "$W/agy-3p-full" --record "Individual quota reached. Resets in 1h"
check "the Gemini line is not the Claude pool's line → exit 2" 2 "$RC"
OUT="$(GEMINI_QUOTA_GROUP="Nope" GEMINI_QUOTA_AGY="$W/agy-3p-full" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" bash "$SUT" 2>/dev/null)"; RC=$?
check "an unknown group → exit 2" 2 "$RC"
rm -f "$W/state3p.third-party"

echo "== 8. the lane preflight refuses a dispatch onto an empty pool =="
PF="$REPO/scripts/lib/usage-preflight.sh"
PFH="$W/pf-home"; mkdir -p "$PFH/.himmel"
printf '{"policy":{"HIMMEL_FLEET_CAP":4}}\n' > "$PFH/.himmel/config.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-pool-preflight-test"}}' > "$PFH/.claude.json"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$W/no-fleet-ps.sh"; chmod +x "$W/no-fleet-ps.sh"
# shellcheck source=scripts/lib/usage-cache-identity.sh
. "$REPO/scripts/lib/usage-cache-identity.sh"
PF_ACCT="$(HOME="$PFH" current_account_hash)"
printf '{"account":"%s","five_hour":{"utilization":10},"seven_day":{"utilization":20},"primaries_refreshed_at":%s}' "$PF_ACCT" "$(date +%s)" > "$W/pf-cache.json"
pf() {
  PFOUT="$(env -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_ATTEMPT -u FLEET_LAUNCH_DOC -u FLEET_LAUNCH_MANIFEST -u CADENCE_USAGE_LAUNCH \
    HOME="$PFH" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_SLOTS="$W/pf-slots" FLEET_PS_CMD="$W/no-fleet-ps.sh" \
    CADENCE_USAGE_CACHE="$W/pf-cache.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/pf-ledger.jsonl" CADENCE_USAGE_WORKER=pooltest \
    CADENCE_USAGE_MODEL="$1" CADENCE_USAGE_STATUS_CMD="$W/no-fleet-ps.sh" \
    GEMINI_QUOTA_AGY="$2" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="${3:-$NOW}" GEMINI_QUOTA_STATE_FILE="$W/pf-state" GEMINI_QUOTA_FLOOR=0.02 GEMINI_QUOTA_TIMEOUT=20 \
    CADENCE_USAGE_LANE="${PF_LANE:-antigravity-t3}" bash "$PF" </dev/null 2>"$W/pf-err.log")"
}
rm -f "$W/pf-state"
pf gemini-4-neon "$W/agy-empty5h"
check "Gemini pool empty, a Gemini model → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
pf gemini-4-hydrogen "$W/agy-empty5h"
check "Gemini pool empty, another Gemini model → SKIPPED-BANK (one pool)" SKIPPED-BANK "$PFOUT"
pf gemini-4-neon "$W/agy-full"
check "Gemini pool full → PROCEED (control)" PROCEED "$PFOUT"
for ORCH in gemini-pro-orchestrator-neon gemini-pro-orchestrator gemini-pro-orchestrator-argon; do
  pf "$ORCH" "$W/agy-empty5h"
  check "Gemini pool empty, $ORCH → SKIPPED-BANK (Orchestrators draw the Gemini pool)" SKIPPED-BANK "$PFOUT"
  pf "$ORCH" "$W/agy-full"
  check "Gemini pool full, $ORCH → PROCEED (control)" PROCEED "$PFOUT"
done
epoch_of() { jq -nr --arg t "$1" '$t | fromdateiso8601'; }
pf gemini-4-neon "$W/agy-empty5h" "$(( $(epoch_of "$FUT2") + 1 ))"
check "Gemini pool admits again after its reset time" PROCEED "$PFOUT"
pf claude-opus-5-5 "$W/agy-3p-empty"
check "Claude pool empty, claude-opus-5-5 → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
pf claude-sonnet-5-5 "$W/agy-3p-empty"
check "Claude pool empty, claude-sonnet-5-5 → SKIPPED-BANK (one pool)" SKIPPED-BANK "$PFOUT"
pf claude-opus-5-5 "$W/agy-3p-full"
check "Claude pool full → PROCEED (control)" PROCEED "$PFOUT"
pf claude-opus-5-5 "$W/agy-3p-empty" "$(( $(epoch_of "$FUT") + 1 ))"
check "Claude pool admits again after its reset time" PROCEED "$PFOUT"
pf claude-opus-5-5 "$W/agy-gem-empty"
check "an empty Gemini pool does not refuse a Claude model" PROCEED "$PFOUT"
pf gemini-4-neon "$W/agy-3p-empty"
check "an empty Claude pool does not refuse a Gemini model" PROCEED "$PFOUT"
pf gemini-4-neon "$W/no-such-agy"
check "pool state unreadable → SKIPPED-BANK, the dispatch is refused" SKIPPED-BANK "$PFOUT"
pf no-such-model "$W/agy-full"
check "a model the lane does not list → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
pf "" "$W/agy-full"
check "no model named → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
PF_LANE=antigravity-t3-design pf claude-opus-5-5 "$W/agy-3p-empty"
check "the design lane draws the same pools → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
PF_LANE=antigravity-t3-creative pf gemini-4-neon "$W/agy-gem-empty"
check "the creative lane draws the same pools → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
rm -f "$W/pf-state" "$W/pf-state.third-party"
GEMINI_QUOTA_AGY="$W/agy-full" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" GEMINI_QUOTA_STATE_FILE="$W/pf-state" bash "$SUT" --record "Individual quota reached. Resets in 2h" >/dev/null 2>&1
pf gemini-4-neon "$W/agy-3p-full"
check "a recorded Gemini cap refuses a Gemini model" SKIPPED-BANK "$PFOUT"
pf claude-opus-5-5 "$W/agy-3p-full"
check "a recorded Gemini cap does not refuse a Claude model sharing the state setting" PROCEED "$PFOUT"
rm -f "$W/pf-state" "$W/pf-state.third-party"

echo "== 9. the clock override needs the test marker =="
REAL="$(date +%s)"
payload 1 "$(jq -nr --argjson e "$((REAL + 3600))" '$e | todate')" 0 "$(jq -nr --argjson e "$((REAL + 3600))" '$e | todate')" > "$W/live-empty.json"
stub_json agy-live-empty "$W/live-empty.json"
AHEAD=$((REAL + 7 * 86400))
OUT="$(GEMINI_QUOTA_AGY="$W/agy-live-empty" GEMINI_QUOTA_NOW="$AHEAD" GEMINI_QUOTA_STATE_FILE="$W/live-state" bash "$SUT" 2>/dev/null)"; RC=$?
check "a production run with a stray GEMINI_QUOTA_NOW a week ahead uses the real clock → exit 1" 1 "$RC"
OUT="$(GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_AGY="$W/agy-live-empty" GEMINI_QUOTA_NOW="$AHEAD" GEMINI_QUOTA_STATE_FILE="$W/live-state" bash "$SUT" 2>/dev/null)"; RC=$?
check "with the test marker the clock override is honoured → exit 0 (control)" 0 "$RC"
rm -f "$W/live-state"

echo "== 10. native agy usage --json (decision 2123) =="
# shellcheck disable=SC2016  # the stub body is written literally
printf '#!/bin/sh\necho "$*" > "%s/argv"\necho "$HOME" > "%s/home"\ncat "%s"\n' "$W" "$W" "$W/full.json" > "$W/agy-argv"; chmod +x "$W/agy-argv"
probe "$W/agy-argv"
check "the probe runs the native 'agy usage --json'" "usage --json" "$(cat "$W/argv" 2>/dev/null)"
check "the native read admits a full pool → exit 0" 0 "$RC"
grep -q 'GEMINI_QUOTA_TIMEOUT:-5}' "$SUT"; check "the default timeout is 5 seconds" 0 "$?"
printf '#!/bin/sh\necho "Error: Please sign in to view account usage" >&2\nexit 1\n' > "$W/agy-signin"; chmod +x "$W/agy-signin"
probe "$W/agy-signin"
check "agy not signed in → exit 2" 2 "$RC"
has "agy not signed in names the reason, not a generic failure" "GEMINI-UNKNOWN reason=agy-not-signed-in" "$OUT"
OUT="$(GEMINI_QUOTA_GROUP="Claude and GPT models" GEMINI_QUOTA_AGY="$W/agy-signin" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" GEMINI_QUOTA_STATE_FILE="$W/state" bash "$SUT" 2>/dev/null)"; RC=$?
has "the Claude pool says the same under its own prefix" "THIRD-PARTY-UNKNOWN reason=agy-not-signed-in" "$OUT"
printf '#!/bin/sh\necho "Please sign in to view account usage"\nexit 0\n' > "$W/agy-signin-out"; chmod +x "$W/agy-signin-out"
probe "$W/agy-signin-out"
has "the sign-in notice on stdout of a zero exit still refuses" "reason=agy-not-signed-in" "$OUT"
printf '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","reset_time":"%s"}]}]}}}' "$FUT" > "$W/nofrac.json"
stub_json agy-nofrac "$W/nofrac.json"
probe "$W/agy-nofrac"
check "agy 1.5.28 omits remaining_fraction → fail closed, exit 2" 2 "$RC"
has "the omitted fraction reads as unreadable usage" "reason=unreadable-usage-json" "$OUT"
printf '{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"w","remaining_fraction":0.5,"reset_time":"%s"}]}]}}' "$FUT" > "$W/flat1.json"
stub_json agy-flat1 "$W/flat1.json"
probe "$W/agy-flat1"
check "a payload with no status and the groups under .data → exit 0" 0 "$RC"
printf '{"groups":[{"name":"Gemini Models","buckets":[{"id":"w","remaining_fraction":0,"reset_time":"%s"}]}]}' "$FUT" > "$W/flat2.json"
stub_json agy-flat2 "$W/flat2.json"
probe "$W/agy-flat2"
check "a payload with the groups at the top level still refuses an empty bucket → exit 1" 1 "$RC"
printf '{"status":"SUCCESS","groups":[{"name":"Gemini Models","buckets":[{"id":"w","remaining_fraction":0.5}]}]}' > "$W/noreset.json"
stub_json agy-noreset "$W/noreset.json"
probe "$W/agy-noreset"
check "a full bucket with no reset_time admits → exit 0" 0 "$RC"
printf '{"status":"SUCCESS","groups":[{"name":"Gemini Models","buckets":[{"id":"w","remaining_fraction":0}]}]}' > "$W/noreset-empty.json"
stub_json agy-noreset-empty "$W/noreset-empty.json"
probe "$W/agy-noreset-empty"
check "an empty bucket with no reset_time cannot be timed → exit 2" 2 "$RC"
mkdir -p "$W/other-home"
OUT="$(GEMINI_QUOTA_HOME="$W/other-home" GEMINI_QUOTA_AGY="$W/agy-argv" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" GEMINI_QUOTA_STATE_FILE="$W/state" bash "$SUT" 2>/dev/null)"; RC=$?
check "GEMINI_QUOTA_HOME runs agy under that home" "$W/other-home" "$(cat "$W/home" 2>/dev/null)"
check "GEMINI_QUOTA_HOME leaves the verdict unchanged → exit 0" 0 "$RC"
case "$(cat "$W/argv")$OUT" in *oauth*|*token*) FAIL=$((FAIL+1)); echo "FAIL - the probe output carries token words";; *) PASS=$((PASS+1)); echo "ok - the probe prints no token material";; esac

echo "== 11. a refusing Claude bank names the third-party lane only while that pool has headroom =="
printf '{"account":"%s","five_hour":{"utilization":10},"seven_day":{"utilization":100},"primaries_refreshed_at":%s}' "$PF_ACCT" "$(date +%s)" > "$W/pf-cache-over.json"
pfc() {
  PFOUT="$(env -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_ATTEMPT -u FLEET_LAUNCH_DOC -u FLEET_LAUNCH_MANIFEST -u CADENCE_USAGE_LAUNCH \
    HOME="$PFH" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_SLOTS="$W/pf-slots" FLEET_PS_CMD="$W/no-fleet-ps.sh" \
    CADENCE_USAGE_CACHE="$1" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$W/pf-ledger.jsonl" CADENCE_USAGE_WORKER=pooltest \
    CADENCE_USAGE_STATUS_CMD="$W/no-fleet-ps.sh" \
    GEMINI_QUOTA_AGY="$2" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW="$NOW" GEMINI_QUOTA_STATE_FILE="$W/pf-state" GEMINI_QUOTA_FLOOR=0.02 GEMINI_QUOTA_TIMEOUT=20 \
    CADENCE_USAGE_LANE=native bash "$PF" </dev/null 2>"$W/pf-err.log")"
  PFERR="$(cat "$W/pf-err.log")"
}
rm -f "$W/pf-state" "$W/pf-state.third-party"
pfc "$W/pf-cache-over.json" "$W/agy-3p-full"
check "Claude bank at its limit, third-party pool open → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
has "the refusal names antigravity-t3" "lane antigravity-t3 " "$PFERR"
has "the refusal names the third-party pool" "antigravity-third-party pool" "$PFERR"
has "the refusal carries the pool's admit token" "THIRD-PARTY-ADMIT" "$PFERR"
pfc "$W/pf-cache-over.json" "$W/agy-3p-empty"
check "Claude bank at its limit, third-party pool empty → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
case "$PFERR" in *"lane antigravity-t3"*) FAIL=$((FAIL+1)); echo "FAIL - both banks exhausted must name no lane";; *) PASS=$((PASS+1)); echo "ok - both banks exhausted name no lane";; esac
pfc "$W/pf-cache-over.json" "$W/no-such-agy"
check "Claude bank at its limit, third-party pool unreadable → SKIPPED-BANK" SKIPPED-BANK "$PFOUT"
case "$PFERR" in *"lane antigravity-t3"*) FAIL=$((FAIL+1)); echo "FAIL - an unreadable pool must name no lane";; *) PASS=$((PASS+1)); echo "ok - an unreadable pool names no lane";; esac
pfc "$W/pf-cache.json" "$W/agy-3p-full"
check "Claude bank with headroom → PROCEED, no fallback needed" PROCEED "$PFOUT"
case "$PFERR" in *"lane antigravity-t3"*) FAIL=$((FAIL+1)); echo "FAIL - a funded Claude bank must not name a fallback";; *) PASS=$((PASS+1)); echo "ok - a funded Claude bank names no fallback";; esac
pf unlisted-model "$W/agy-3p-full"
check "an unmapped Antigravity model still fails closed on an open pool" SKIPPED-BANK "$PFOUT"
rm -f "$W/pf-state" "$W/pf-state.third-party"

echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
