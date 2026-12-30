#!/usr/bin/env bash
# evidence: a run that waits 55 seconds on a full, unchanged pool waits its time and reads the pool little more often than a run that does not wait, against a fake boat CLI.
# verify: fix
# mutate: scripts/vm/boat/boat-pool.sh::pause "$2"
# not-shown: a real boat.dev account; nothing is started or bought there (https://docs.boat.dev/billing.md)
# not-shown: the watcher and the ends that wake a waiting run, which the pool's own suite covers (https://github.com/yotamleo-org/Himmel)
set -u
umask 022
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool
. scripts/vm/boat/fixtures/pool-home.sh || fail setup-home

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14538.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" gates="$case_dir/evidence/gates"
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$gates" "$case_dir/home" "$case_dir/pool/p" "$case_dir/payload" || fail setup-dirs
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$case_dir/bin/boat" || fail setup-cli
chmod +x "$case_dir/bin/boat" || fail setup-cli
real_jq="$(command -v jq)" || fail setup-jq
printf '#!/usr/bin/env bash\necho x >>"%s"\nexec "%s" "$@"\n' "$case_dir/jq.log" "$real_jq" >"$case_dir/bin/jq" || fail setup-jq
chmod +x "$case_dir/bin/jq" || fail setup-jq
echo one >"$case_dir/payload/one.txt" || fail setup-payload
echo '{"account_id":"acct_1","plan":"paid100"}' >"$case_dir/state/config.json"
now=1797768000
echo '{"plan_A":{"share":0.5,"active":7}}' >"$case_dir/boat-limits.json" || fail setup-limits

yes_to() {
    jq -cn --arg g "$1" --arg d "$2" --argjson x "$3" \
        '{gate: $g, decision: "yes", account_id: "acct_1", plan: "paid100", date: $d, recorded_by: "operator"} + $x' >"$gates/$1.json" || fail setup-gates
}
yes_to go-live 2026-12-19T09:00:00Z '{}'
yes_to oc1 2026-12-19T11:00:00Z '{"extra_starts": "fail", "auto_topup": "off", "wallet_dollars": 0}'
yes_to oc4 2026-12-19T09:00:00Z '{}'
yes_to oc5 2026-12-19T09:00:00Z '{}'
yes_to oc6 2026-12-19T10:00:00Z '{"price_dollars": 7, "plan_key": "plan_A", "asked_at": "2026-12-19T09:30:00Z", "quote_ref": "note#1"}'
jq -cn '{canStart: true, billingStatus: "active", nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 500,
    sandboxPlanKey: "plan_A", sandboxPlanDollars: 7, keepGoing: {mode: "fail", enabled: false}, wallet: {balanceDollars: 0},
    startLimitsWithWallet: null, subscriptionCurrentPeriodEnd: "2027-01-20T00:00:00Z", planIncluded: {vmHoursRemaining: 100, periodEnd: "2027-01-20T00:00:00Z"},
    starts: {minute: {limit: 100, used: 0}, hour: {limit: 1000, used: 0}, day: {limit: 2000, used: 0}}}' >"$fake/limits.json" || fail setup-limits
jq -cn '{vm: {places: [{kind: "boat"}]}}' | pool_settings "$case_dir/home" || fail setup-places
jq -cn --argjson t "$now" --argjson pid "$$" '{version: 1, starts: [], sandboxes: [{id: "bx_held", slot: "s1", state: "warm", type: "small",
    config: "held", worktree: "", created_at: $t, last_used: $t, idle_ttl: 600, busy: {pid: $pid, since: $t, until: ($t + 5000)}}]}' >"$case_dir/pool/p/pool.json" || fail setup-pool

looks() {
    echo "$now" >"$case_dir/clock"
    : >"$case_dir/jq.log"
    env -i PATH="$case_dir/bin:$PATH" HOME="$case_dir/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh run --billed --pool p --max-sandboxes 1 --max-starts-per-day place --wait-secs "$1" --payload "$case_dir/payload" -- true >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
    grep -q 'every sandbox is busy and the pool is full' "$case_dir/err" || fail "run-did-not-find-the-pool-full-exit-$rc"
    calls=$(grep -c x "$case_dir/jq.log")
    waited=$(($(cat "$case_dir/clock") - now))
}

looks 0
once=$calls
[ "$once" -gt 0 ] || fail counter-saw-nothing
looks 55
echo "no wait: $once jq programs; 55 s wait: $calls jq programs, $waited s on the clock"
[ "$waited" -ge 55 ] || fail did-not-wait-its-time
[ $((calls - once)) -le 40 ] || fail looked-again-and-again

echo "EVIDENCE-CLAIM holds"
