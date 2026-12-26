#!/usr/bin/env bash
# evidence: a start runs with the limits of Boat and the private settings, and a start is refused when Boat's plan is not the one the money yes names, all against a fake boat CLI.
# verify: fix
# mutate: scripts/vm/boat/lib/boat-ledger.sh::$l.sandboxPlanKey == $key
# not-shown: a real boat.dev account on a paid plan; nothing was started or bought there (https://docs.boat.dev/billing.md)
# not-shown: the single run program (only its admission check is called here), the lock and cleaning up, which the two boat suites cover (https://github.com/yotamleo-org/Himmel)
set -u
umask 022
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14325.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" gates="$case_dir/evidence/gates"
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$case_dir/single/runs" "$gates" "$case_dir/home" || fail setup-dirs
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$case_dir/bin/boat" || fail setup-cli
chmod +x "$case_dir/bin/boat" || fail setup-cli
echo '{"account_id":"acct_1","plan":"paid100"}' >"$case_dir/state/config.json"
: >"$case_dir/single/starts.jsonl"
echo 1797768000 >"$case_dir/clock"
echo '{"plan_A":{"share":0.25,"active":7},"plan_mid":{"share":0.25,"active":7,"usd_hour":0.2}}' >"$case_dir/boat-limits.json" || fail setup-limits

yes_to() {
    jq -cn --arg g "$1" --arg p "$2" --arg d "$3" --argjson x "$4" \
        '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: $d, recorded_by: "operator"} + $x' >"$gates/$1.json" || fail setup-gates
}
yes_to go-live paid100 2026-12-19T09:00:00Z '{}'
yes_to oc4 paid100 2026-12-19T09:00:00Z '{}'
yes_to oc5 paid100 2026-12-19T09:00:00Z '{}'
yes_to oc6 paid100 2026-12-19T10:00:00Z '{"price_dollars": 7, "plan_key": "plan_A", "asked_at": "2026-12-19T09:30:00Z", "quote_ref": "note#1"}'
yes_to oc1 paid100 2026-12-19T11:00:00Z '{"extra_starts": "fail", "auto_topup": "off", "wallet_dollars": 0}'
yes_to oc3 paid20 2026-12-19T09:00:00Z '{"plan_key": "plan_mid"}'

boat_says() {
    jq -cn --arg k "$1" --argjson m "$2" --argjson u "$3" '{canStart: true, billingStatus: "active", nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 500,
        sandboxPlanKey: $k, sandboxPlanDollars: 7, keepGoing: {mode: "fail"}, startLimitsWithWallet: null, wallet: {balanceDollars: 0},
        subscriptionCurrentPeriodEnd: "2027-01-20T00:00:00Z", planIncluded: {vmHoursRemaining: 100, periodEnd: "2027-01-20T00:00:00Z"},
        starts: {minute: {limit: $m, used: $u}, hour: {limit: 400, used: $u}, day: {limit: 1000, used: $u}}}' >"$fake/limits.json" || fail setup-limits
}
acquire() {
    env -i PATH="$PATH" HOME="$case_dir/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh acquire --billed --pool "$1" >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
    starts="$(grep -c '^new ' "$fake/calls.log" 2>/dev/null)"
    echo "$2: exit $rc, machines started so far ${starts:-0}, $(tail -n 1 "$case_dir/err" | sed 's/(slot .*//')"
}
admit() {
    limits="$("$case_dir/bin/boat" limits --json)" || fail setup-limits
    env -i PATH="$PATH" HOME="$case_dir/home" BOAT_STATE="$case_dir/single" BOAT_GATES_DIR="$gates" BOAT_ACCOUNT=acct_1 BOAT_NOW=1797768000 \
        bash -s -- "$limits" >"$case_dir/out" 2>"$case_dir/err" <<'CHECK'
. scripts/vm/boat/lib/boat-gates.sh && . scripts/vm/boat/lib/boat-ledger.sh || exit 1
boat_admission paid20 "$1" 1797768000 "$(boat_reservation 3600 0.5 0.2)" '{}' '{"run_id":"run1","run":2,"month":7}'
CHECK
    rc=$?
    answer="$(cat "$case_dir/out")"
    echo "$1: exit $rc, ${answer:-admitted}"
}

boat_says plan_A 7 0
acquire one "Boat allows 7 a minute, our share is a quarter, none used"
[ "$rc" = 0 ] && [ "$starts" = 1 ] || fail no-start-within-own-limits
boat_says plan_A 7 1
acquire two "same limit, 1 used"
[ "$rc" = 4 ] && [ "$starts" = 1 ] || fail started-over-own-share
grep -q 'admission refused: remote-window-minute' "$case_dir/err" || fail minute-limit-not-named
boat_says plan_A 12 1
acquire three "Boat raises its limit to 12, 1 used"
[ "$rc" = 0 ] && [ "$starts" = 2 ] || fail raised-boat-limit-not-used

boat_says plan_mid 40 0
acquire four "warm pool, Boat answers another plan than the money yes"
[ "$rc" = 4 ] && [ "$starts" = 2 ] || fail pool-started-under-another-plan
grep -q 'admission refused: plan-mismatch' "$case_dir/err" || fail pool-plan-not-named

admit "single run, Boat answers the plan of the money yes"
[ "$rc" = 0 ] && [ -z "$answer" ] || fail named-plan-not-admitted
boat_says plan_A 40 0
admit "single run, Boat answers another plan than the money yes"
[ "$rc" = 4 ] && [ "$answer" = plan-mismatch ] || fail admitted-under-another-plan

echo "EVIDENCE-CLAIM holds"
