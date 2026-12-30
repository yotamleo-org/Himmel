#!/usr/bin/env bash
# evidence: with a paid plan in its settings, boat-pool.sh starts a machine once the five yeses are recorded, starts none without the money yes, and starts none when the plan's hours don't cover it, all against a fake boat CLI.
# verify: feature
# mutate: scripts/vm/boat/lib/boat-ledger.sh::[ -z "$reason" ] || { echo
# not-shown: a real boat.dev account on a paid plan; nothing was started or bought there (https://docs.boat.dev/billing.md)
# not-shown: the single run, the limits, the lock and cleaning up, which the two boat suites cover (https://github.com/yotamleo-org/Himmel)
set -u
umask 022
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13680.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" gates="$case_dir/evidence/gates"
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$gates" "$case_dir/home" || fail setup-dirs
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$case_dir/bin/boat" || fail setup-cli
chmod +x "$case_dir/bin/boat" || fail setup-cli
echo '{"account_id":"acct_1","plan":"paid100"}' >"$case_dir/state/config.json"
echo 1797768000 >"$case_dir/clock"
echo '{"plan_A":{"share":0.25,"active":7}}' >"$case_dir/boat-limits.json" || fail setup-limits

yes_to() {
    jq -cn --arg g "$1" --arg d "$2" --argjson x "$3" \
        '{gate: $g, decision: "yes", account_id: "acct_1", plan: "paid100", date: $d, recorded_by: "operator"} + $x' >"$gates/$1.json" || fail setup-gates
}
yes_to go-live 2026-12-19T09:00:00Z '{}'
yes_to oc4 2026-12-19T09:00:00Z '{}'
yes_to oc5 2026-12-19T09:00:00Z '{}'
yes_to oc6 2026-12-19T10:00:00Z '{"price_dollars": 7, "plan_key": "plan_A", "asked_at": "2026-12-19T09:30:00Z", "quote_ref": "note#1"}'
yes_to oc1 2026-12-19T11:00:00Z '{"extra_starts": "fail", "auto_topup": "off", "wallet_dollars": 0}'
hours_left() {
    jq -cn --argjson h "$1" '{canStart: true, billingStatus: "active", nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 500,
        sandboxPlanKey: "plan_A", sandboxPlanDollars: 7, keepGoing: {mode: "fail"}, startLimitsWithWallet: null, wallet: {balanceDollars: 0},
        subscriptionCurrentPeriodEnd: "2027-01-20T00:00:00Z", planIncluded: {vmHoursRemaining: $h, periodEnd: "2027-01-20T00:00:00Z"},
        starts: {minute: {limit: 40, used: 0}, hour: {limit: 400, used: 0}, day: {limit: 1000, used: 0}}}' >"$fake/limits.json" || fail setup-limits
}
acquire() {
    env -i PATH="$PATH" HOME="$case_dir/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh acquire --billed --pool "$1" >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
    starts="$(grep -c '^new ' "$fake/calls.log" 2>/dev/null)"
    echo "$2: exit $rc, machines started so far ${starts:-0}, $(tail -n 1 "$case_dir/err" | sed 's/(slot .*//')"
}

hours_left 100
mv "$gates/oc6.json" "$case_dir/oc6.json" || fail setup-gates
acquire one "without the money yes"
[ "$rc" = 2 ] && [ "${starts:-0}" = 0 ] || fail started-without-the-money-yes
grep -q 'gate oc6 is not yes' "$case_dir/err" || fail money-yes-not-named
mv "$case_dir/oc6.json" "$gates/oc6.json" || fail setup-gates

hours_left 5.9
acquire two "5.9 hours left, 6 are needed"
[ "$rc" = 4 ] && [ "${starts:-0}" = 0 ] || fail started-without-enough-hours
grep -q 'admission refused: included-hours' "$case_dir/err" || fail hours-not-named

hours_left 100
acquire three "five yeses and 100 hours left"
[ "$rc" = 0 ] && [ "$starts" = 1 ] || fail no-start-with-five-yeses

echo "EVIDENCE-CLAIM holds"
