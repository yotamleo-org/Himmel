#!/usr/bin/env bash
# test-usage-opt-out.sh - the usage pre-check with and without the user's standing opt-out.
# Promise: with the opt-out only a used-up account, a lock, a paused fleet or a money limit stops a launch.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/lib/usage-preflight.sh"
LIFT="$REPO/scripts/lib/usage-lift.sh"
PASS=0; FAIL=0
W="$(mktemp -d -t usage-opt-out.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 1
unset FLEET_LAUNCH_WORKER_INTENT FLEET_LAUNCH_ATTEMPT FLEET_LAUNCH_DOC FLEET_LAUNCH_MANIFEST FLEET_CAP_OK \
  HIMMEL_CONSOLE_LEG WORKER_SESSION_PROFILE WORKER_SESSION_DOC WORKER_SESSION_ATTEMPT_ID WORKER_SESSION_LANE \
  CLAUDE_ACCOUNT_CONFIG CLAUDE_CONFIG_DIR CADENCE_USAGE_BURST_CAP CADENCE_USAGE_MAX_PCT CADENCE_USAGE_MAX_AGE \
  HIMMEL_API_LANE CADENCE_USAGE_CALLER_PID

export HOME="$W/home"; mkdir -p "$HOME/.himmel/state"
export HIMMEL_POLICY_FOLLOWS_HOME=1 USAGE_LIFT_FILE="$HOME/.himmel/state/usage-lift.json"
export GEMINI_QUOTA_AGY="$W/no-agy" GEMINI_QUOTA_STATE_FILE="$W/gq-state"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-usage-opt-out"}}' > "$HOME/.claude.json"
set_cap() { printf '{"policy":{"HIMMEL_FLEET_CAP":%s}}\n' "$1" > "$HOME/.himmel/config.json"; }
set_cap 4
# shellcheck source=usage-cache-identity.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/usage-cache-identity.sh"
# shellcheck disable=SC2119
ME="$(current_account_hash)"; OTHER=0123456789abcdef
NOW="$(date +%s)"

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3' (stderr: $(tr '\n' ' ' < "$W/err.log" 2>/dev/null | cut -c1-400))"; fi; }

opt_out() {
  rm -f "$USAGE_LIFT_FILE"
  case "$1" in
    without) return 0 ;;
    set-by-another) jq -n --arg a "$ME" '{window:"seven_day",until:1,standing:true,account:$a,set_by:"somebody-else"}' ;;
    *) jq -n --arg a "$OTHER" --arg by "$(id -un)" '{window:"seven_day",until:1,standing:true,account:$a,set_by:$by}' ;;
  esac > "$USAGE_LIFT_FILE"
  chmod 600 "$USAGE_LIFT_FILE"
  [ "$1" != untrusted ] || chmod 666 "$USAGE_LIFT_FILE"
}

cache() {
  local account="$1" five_hour="$2" seven_day="$3" age="$4" reset="$5"
  jq -n --arg a "$account" --argjson f "$five_hour" --argjson s "$seven_day" --argjson at "$((NOW - age))" --argjson r "$reset" \
    '{account:$a,five_hour:{utilization:$f,resets_at:$r},seven_day:{utilization:$s,resets_at:$r},primaries_refreshed_at:$at}' > "$R/cache.json"
}

running_workers() {
  local count="$1" i=0
  P="$(mktemp -d "$W/proc.XXXXXX")" || exit 1
  while [ "$i" -lt "$count" ]; do
    i=$((i + 1))
    mkdir -p "$P/900$i"; printf claude > "$P/900$i/comm"
    echo "900$i claude -n HIMMEL-t100$i-worker load doc"
  done > "$W/ps.data"
}
fresh_run() { R="$(mktemp -d "$W/run.XXXXXX")" || exit 1; running_workers "$1"; }
printf '%s\n' '#!/usr/bin/env bash' "cat '$W/ps.data'" > "$W/ps"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$W/failing"
mkdir "$W/clock"
printf '%s\n' '#!/usr/bin/env bash' "[ \"\$*\" != +%s ] || { echo $NOW; exit 0; }" "exec '$(command -v date)' \"\$@\"" > "$W/clock/date"
chmod +x "$W/ps" "$W/failing" "$W/clock/date"

verdict() {
  env FLEET_PS_CMD="$W/ps" FLEET_PROC="$P" HIMMEL_FLEET_SLOTS="$R/slots" CADENCE_USAGE_STATUS_CMD="$W/failing" \
    CADENCE_USAGE_PRODUCER="$W/failing" CADENCE_USAGE_CACHE="$R/cache.json" CADENCE_USAGE_LEDGER="$R/ledger.jsonl" \
    CADENCE_USAGE_LANE=native CADENCE_USAGE_WORKER=HIMMEL-t9001-new CADENCE_USAGE_CALLER_PID="$$" "$@" bash "$SUT" </dev/null 2>"$W/err.log"
}
launch() { verdict CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_SKIP_REFRESH=1 "$@"; }

managed_launch() { launch FLEET_LAUNCH_DOC="$F/HIMMEL-t9001-new.md" FLEET_LAUNCH_MANIFEST="$M"; }
activate() {
  local generation
  generation="$(bash "$REPO/scripts/handover/chief-kit/fleet-manifest.sh" control show "$M" | jq -r .generation)"
  if bash "$REPO/scripts/handover/chief-kit/fleet-manifest.sh" control set "$M" --mode active --expect-gen "$generation" >/dev/null 2>&1; then
    echo accepted; else echo refused; fi
}

AHEAD=$((NOW + 3600)); PASSED=$((NOW - 60))
PASSED_EAST="$(jq -n --argjson t "$((PASSED + 3600))" '$t | todate | sub("Z$"; "+01:00")')"
AHEAD_WEST="$(jq -n --argjson t "$((AHEAD - 19800))" '$t | todate | sub("Z$"; ".123456-05:30")')"
CASES="no value|-|0|BANK-UNKNOWN|PROCEED
another account's value|$OTHER 10 50 0 $AHEAD|0|BANK-UNKNOWN|PROCEED
another account's value at 100|$OTHER 100 100 0 $AHEAD|0|BANK-UNKNOWN|PROCEED
an old value|$ME 10 99 7200 $AHEAD|0|BANK-STALE|PROCEED
a damaged file|damaged|0|BANK-UNKNOWN|PROCEED
a damaged number|$ME 10 \"1.2.3\" 0 $AHEAD|0|BANK-UNKNOWN|PROCEED
a list in place of a number|$ME 10 [100] 0 $AHEAD|0|BANK-UNKNOWN|PROCEED
99, current|$ME 99 99 0 $AHEAD|0|PROCEED|PROCEED
100 of the week, current|$ME 10 100 0 $AHEAD|0|SKIPPED-BANK|SKIPPED-BANK
100 of five hours, current|$ME 100 10 0 $AHEAD|0|SKIPPED-BANK|SKIPPED-BANK
100 of the week, current, reset passed|$ME 10 100 0 $PASSED|0|SKIPPED-BANK|PROCEED
100 of the week, old|$ME 10 100 7200 $AHEAD|0|BANK-STALE|SKIPPED-BANK
100 of five hours, old|$ME 100 10 7200 $AHEAD|0|BANK-STALE|SKIPPED-BANK
100, old, reset not readable|$ME 10 100 7200 null|0|BANK-STALE|SKIPPED-BANK
100 beside a damaged number|$ME \"1.2.3\" 100 0 $AHEAD|0|BANK-UNKNOWN|SKIPPED-BANK
100 of the week beside a damaged five-hour window|broken-window $ME 100|0|BANK-UNKNOWN|SKIPPED-BANK
100, old, reset passed|$ME 10 100 7200 $PASSED|0|BANK-STALE|PROCEED
100, old, reset passed, written as +01:00|$ME 10 100 7200 $PASSED_EAST|0|BANK-STALE|PROCEED
100, old, reset ahead, written as -05:30|$ME 10 100 7200 $AHEAD_WEST|0|BANK-STALE|SKIPPED-BANK
100, old, reset of 0|$ME 10 100 7200 0|0|BANK-STALE|SKIPPED-BANK
a fifth worker|$ME 10 20 0 $AHEAD|4|SKIPPED-FLEET|PROCEED"

for state in without untrusted set-by-another with; do
  opt_out "$state"
  while IFS='|' read -r name value workers plain opted; do
    fresh_run "$workers"
    read -r account five_hour seven_day age reset <<<"$value"
    case "$account" in
      -) ;;
      broken-window) jq -n --arg a "$five_hour" --argjson s "$seven_day" --argjson at "$NOW" --argjson r "$AHEAD" \
        '{account:$a,five_hour:"broken",seven_day:{utilization:$s,resets_at:$r},primaries_refreshed_at:$at}' > "$R/cache.json" ;;
      damaged) printf '{"five_hour":{"utili' > "$R/cache.json" ;;
      *) cache "$account" "$five_hour" "$seven_day" "$age" "$reset" ;;
    esac
    want="$plain"; [ "$state" != with ] || want="$opted"
    check "opt-out $state: $name" "$want" "$(launch)"
  done <<<"$CASES"

  fresh_run 0; cache "$ME" 100 10 0 "$AHEAD"
  want=PROCEED; [ "$state" != with ] || want=SKIPPED-BANK
  check "opt-out $state: 100 of five hours under a ceiling set above 100" "$want" "$(launch CADENCE_USAGE_MAX_PCT=150)"
  while IFS='|' read -r name five_hour seven_day age ceiling plain opted; do
    fresh_run 0; cache "$ME" "$five_hour" "$seven_day" "$age" "$AHEAD"
    want="$plain"; [ "$state" != with ] || want="$opted"
    case "$state $name" in "set-by-another 95 of the week,"*) want=PROCEED ;; esac
    check "opt-out $state: $name" "$want" "$(launch CADENCE_USAGE_MAX_PCT="$ceiling")"
    want=0; [ "$state" != with ] || want=1
    check "opt-out $state: $name: one line says the opt-out wins" "$want" "$(grep -c 'opt-out wins over CADENCE_USAGE_MAX_PCT' "$W/err.log")"
  done <<CEILINGS
95 of five hours, ceiling 90|95|10|0|90|SKIPPED-BANK|PROCEED
95 of the week, ceiling 90|10|95|0|90|SKIPPED-BANK|PROCEED
95 of five hours, old, ceiling 90|95|10|7200|90|BANK-STALE|PROCEED
95 beside a damaged number, ceiling 90|95|"1.2.3"|0|90|BANK-UNKNOWN|PROCEED
a ceiling of 0|10|10|0|0|SKIPPED-BANK|PROCEED
a ceiling that is no number|10|10|0|abc|BANK-UNKNOWN|PROCEED
100 of five hours, ceiling 90|100|10|0|90|SKIPPED-BANK|SKIPPED-BANK
100 of the week, old, ceiling 90|10|100|7200|90|BANK-STALE|SKIPPED-BANK
CEILINGS
  fresh_run 0; cache "$ME" 10 100 0 "$AHEAD"; mv "$R/cache.json" "$R/full.json"; cache "$ME" 10 95 0 "$AHEAD"
  printf '%s\n' '#!/usr/bin/env bash' "cp '$R/full.json' '$R/cache.json'" > "$R/fills-up"; chmod +x "$R/fills-up"
  want=PROCEED; [ "$state" != with ] || want=SKIPPED-BANK
  check "opt-out $state: the week fills up while the check runs" "$want" "$(launch CADENCE_USAGE_STATUS_CMD="$R/fills-up")"
  for part in .5 .000; do
    fresh_run 0; cache "$ME" 10 100 7200 "$(jq -n --argjson t "$NOW" --arg part "$part" '$t | todate | sub("Z$"; $part + "Z")')"
    want=BANK-STALE; [ "$state" != with ] || { want=PROCEED; [ "$part" = .000 ] || want=SKIPPED-BANK; }
    check "opt-out $state: 100, old, the clock reads the reset's second, reset written with $part" "$want" "$(launch PATH="$W/clock:$PATH")"
  done
  for used in 95 100; do
    fresh_run 0; cache "$ME" 10 "$used" 0 "$AHEAD"
    want=BANK-UNKNOWN; [ "$state" != with ] || { want=PROCEED; [ "$used" = 95 ] || want=SKIPPED-BANK; }
    check "opt-out $state: $used of the week, an age limit that is no number" "$want" "$(launch CADENCE_USAGE_MAX_AGE=abc)"
  done
  fresh_run 0; cache "$ME" 10 100 0 "$AHEAD"; mv "$R/cache.json" "$R/full.json"; cache "$ME" 10 95 0 "$AHEAD"
  printf '%s\n' "cp '$R/full.json' '$R/cache.json'" > "$R/refresh"
  check "opt-out $state: that age limit, and the refresh reads 100" "$want" "$(verdict CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_MAX_AGE=abc CADENCE_USAGE_PRODUCER="$R/refresh")"
  fresh_run 0; cache "$ME" 10 10 0 "$AHEAD"; launch >/dev/null
  check "opt-out $state: no ceiling set, no line about one" 0 "$(grep -c 'opt-out wins' "$W/err.log")"

  fresh_run 0; cache "$OTHER" 100 100 0 "$AHEAD"
  want=BANK-UNKNOWN; [ "$state" != with ] || want=PROCEED
  check "opt-out $state: a failed refresh after a switch" "$want" "$(verdict CADENCE_USAGE_LAUNCH=1)"

  fresh_run 0; cache "$ME" 10 20 0 "$AHEAD"
  mkdir -p "$R/slots/.admit"; echo "$$" > "$R/slots/.admit/pid"; date +%s > "$R/slots/.admit/acquired"
  check "opt-out $state: a held admission lock still refuses" SKIPPED-FLEET "$(launch FLEET_ADMIT_LAUNCH_WAIT_SECS=1 FLEET_ADMIT_RETRY_ITERS=2)"
  fresh_run 0; cache "$ME" 10 20 0 "$AHEAD"
  check "opt-out $state: the first launch of a worker goes on" PROCEED "$(launch)"
  running_workers 5
  check "opt-out $state: a second launch of the same worker is refused" SKIPPED-FLEET "$(launch)"

  fresh_run 0; cache "$ME" 10 20 0 "$AHEAD"
  F="$(mktemp -d "$W/fleet.XXXXXX")" || exit 1
  M="$F/chief.fleet.json"; echo '# a worker' > "$F/HIMMEL-t9001-new.md"
  bash "$REPO/scripts/handover/chief-kit/fleet-manifest.sh" control init "$M" --target 8 >/dev/null 2>&1
  check "opt-out $state: a paused fleet still refuses" SKIPPED-FLEET "$(managed_launch)"
  check "opt-out $state: the pause is the reason" 1 "$(grep -c '^fleet-runtime: fleet-paused: fleet-paused$' "$W/err.log")"

  want=refused; [ "$state" != with ] || want=accepted
  check "opt-out $state: a fleet target above the default cap" "$want" "$(activate)"
  set_cap 0; check "opt-out $state: a fleet target under a cap of 0" refused "$(activate)"
  set_cap 8; activate >/dev/null; set_cap 4
  fresh_run 4; cache "$ME" 10 20 0 "$AHEAD"
  want=SKIPPED-FLEET; [ "$state" != with ] || want=PROCEED
  check "opt-out $state: a fifth worker of a managed fleet" "$want" "$(managed_launch)"
  fresh_run 8; cache "$ME" 10 20 0 "$AHEAD"
  check "opt-out $state: a managed fleet at its own target still refuses" SKIPPED-FLEET "$(managed_launch)"
  want=8/4; [ "$state" != with ] || want=8/8
  check "opt-out $state: the count is the reason" 1 "$(grep -c "fleet at/over cap ($want)" "$W/err.log")"
  set_cap 0
  check "opt-out $state: a managed fleet under a cap of 0 still refuses" SKIPPED-FLEET "$(managed_launch)"
  fresh_run 0; cache "$ME" 10 20 0 "$AHEAD"
  check "opt-out $state: a cap of 0 still refuses" SKIPPED-FLEET "$(launch)"
  set_cap 4
  check "opt-out $state: the OpenRouter balance still decides" BANK-UNKNOWN "$(verdict CADENCE_USAGE_LANE=openrouter)"
  want=BANK-UNKNOWN; [ "$state" != with ] || want=PROCEED
  check "opt-out $state: the Codex lane without a reading" "$want" "$(verdict CADENCE_USAGE_LANE=claudex CADENCE_USAGE_STATUS_CMD=true)"
  check "opt-out $state: a billed start stays off" SKIPPED-BANK "$(launch CADENCE_USAGE_LANE=api)"
done

opted_out() { if bash "$LIFT" opted-out 2>/dev/null; then echo yes; else echo no; fi; }
opt_out with; fresh_run 0
before="$(cat "$USAGE_LIFT_FILE")"
check "opted-out answers yes without any reading" yes "$(opted_out)"
launch >/dev/null
check "the ledger row names the opt-out" true "$(tail -1 "$R/ledger.jsonl" | jq -r .lift)"
check "the warning names the opt-out" 1 "$(grep -c 'the user has opted out of the usage limits' "$W/err.log")"
check "nothing rewrites the opt-out" "$before" "$(cat "$USAGE_LIFT_FILE")"
jq '.standing=false' <<<"$before" > "$USAGE_LIFT_FILE"
check "a one-window override is no opt-out" no "$(opted_out)"
for state in without untrusted set-by-another; do
  opt_out "$state"
  check "opted-out answers no: $state" no "$(opted_out)"
done

opt_out with; mv "$USAGE_LIFT_FILE" "$W/elsewhere.json"
check "a file named only in the environment does not lift a fleet's target" refused "$(USAGE_LIFT_FILE="$W/elsewhere.json" activate)"

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
