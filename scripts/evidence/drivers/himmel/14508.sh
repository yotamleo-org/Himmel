#!/usr/bin/env bash
# evidence: the last check's pool takes its day limit from vm.places, so a setting above 120 admits start 121, a setting of 50 refuses start 51, and a start the wallet would pay is refused, all against a fake boat CLI.
# verify: fix
# mutate: scripts/vm/boat/boat-pool.sh::INCLUDED_ONLY=1
# not-shown: a real boat.dev account; nothing is started or bought there (https://docs.boat.dev/billing.md)
# not-shown: the waiting on a day refusal and the printed reason, which the last check's own suite covers (https://github.com/yotamleo-org/Himmel)
set -u
umask 022
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool
. scripts/vm/boat/fixtures/pool-home.sh || fail setup-home

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14508.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" gates="$case_dir/evidence/gates"
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$gates" "$case_dir/home" || fail setup-dirs
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$case_dir/bin/boat" || fail setup-cli
chmod +x "$case_dir/bin/boat" || fail setup-cli
echo '{"account_id":"acct_1","plan":"paid100"}' >"$case_dir/state/config.json"
now=1797768000
echo "$now" >"$case_dir/clock"
echo '{"plan_A":{"share":0.5,"active":7}}' >"$case_dir/boat-limits.json" || fail setup-limits

yes_to() {
    jq -cn --arg g "$1" --arg d "$2" --argjson x "$3" \
        '{gate: $g, decision: "yes", account_id: "acct_1", plan: "paid100", date: $d, recorded_by: "operator"} + $x' >"$gates/$1.json" || fail setup-gates
}
yes_to go-live 2026-12-19T09:00:00Z '{}'
yes_to oc4 2026-12-19T09:00:00Z '{}'
yes_to oc5 2026-12-19T09:00:00Z '{}'
yes_to oc6 2026-12-19T10:00:00Z '{"price_dollars": 7, "plan_key": "plan_A", "asked_at": "2026-12-19T09:30:00Z", "quote_ref": "note#1"}'

boat_says() {
    jq -cn --argjson price "$1" --arg mode "$2" '{canStart: true, billingStatus: "active", nextStartDollars: $price, activeSandboxes: 0, maxActiveSandboxes: 500,
        sandboxPlanKey: "plan_A", sandboxPlanDollars: 7, keepGoing: {mode: $mode, enabled: false}, wallet: {balanceDollars: (if $mode == "wallet" then 5 else 0 end)},
        startLimitsWithWallet: (if $mode == "wallet" then {perDay: 6000, perHour: 2400, perMinute: 240} else null end),
        subscriptionCurrentPeriodEnd: "2027-01-20T00:00:00Z", planIncluded: {vmHoursRemaining: 100, periodEnd: "2027-01-20T00:00:00Z"},
        starts: {minute: {limit: 100, used: 0}, hour: {limit: 1000, used: 0}, day: {limit: 2000, used: 0}}}' >"$fake/limits.json" || fail setup-limits
}
wallet_record() {
    yes_to oc1 2026-12-19T11:00:00Z "$(jq -cn --arg m "$1" '{extra_starts: $m, auto_topup: "off", wallet_dollars: (if $m == "wallet" then 8 else 0 end)}')"
}
acquire() {
    mkdir -p "$case_dir/pool/$1" || fail setup-pool
    jq -cn --argjson n "$2" --argjson t "$now" '{version: 1, sandboxes: [], starts: [range($n) | $t]}' >"$case_dir/pool/$1/pool.json" || fail setup-pool
    jq -cn --argjson e "$3" '{vm: {places: [{kind: "boat"} + $e]}}' | pool_settings "$case_dir/home" || fail setup-places
    env -i PATH="$PATH" HOME="$case_dir/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh acquire --billed --pool "$1" --max-starts-per-day place >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
    case "$(tail -n 1 "$case_dir/err")" in
    *local-day-budget*) said="day budget" ;;
    *included-starts-used*) said="included used" ;;
    *"boat-pool: started "*) said="started" ;;
    *) said="other" ;;
    esac
    echo "$4: exit $rc, $said"
}

wallet_record fail
boat_says 0 fail
acquire above 120 '{"startsPerDay": 200}' "a setting of 200, 120 starts made"
[ "$rc" = 0 ] || fail start-121-not-admitted
acquire at 50 '{"startsPerDay": 50}' "a setting of 50, 50 starts made"
[ "$rc" = 4 ] || fail setting-not-held
grep -q 'admission refused: local-day-budget' "$case_dir/err" || fail setting-not-named
wallet_record wallet
boat_says 0.5 wallet
acquire paid 0 '{}' "no setting, the next start is paid from the wallet"
[ "$rc" = 4 ] || fail paid-start-admitted
grep -q 'admission refused: included-starts-used' "$case_dir/err" || fail paid-start-not-named

echo "EVIDENCE-CLAIM holds"
