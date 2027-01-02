#!/usr/bin/env bash
# evidence: with vm.places naming Boat then InstaBox, a run Boat cannot start goes to InstaBox and its machine is deleted; with no setting InstaBox is never asked, and with no room on either the run is refused, all against fake boat and instabox CLIs.
# verify: feature
# mutate: scripts/vm/boat/boat-pool.sh::instabox.lock" instabox_start
# not-shown: a real boat.dev or InstaBox account; nothing was started or bought there (https://docs.boat.dev/billing.md)
# not-shown: the secret scan, the upload rules and the limits, which the pool suite covers (https://github.com/yotamleo-org/Himmel)
set -u
umask 022
unset "${!GIT_@}"

ticket=123
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool
[ -f scripts/vm/boat/fixtures/pool-home.sh ] || fail no-second-service

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14371.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" gates="$case_dir/evidence/gates" wt="$case_dir/wt" home="$case_dir/home"
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$gates" "$case_dir/policy" "$wt" || fail setup-dirs
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$case_dir/bin/boat" || fail setup-cli
. scripts/vm/boat/fixtures/pool-home.sh || fail setup-home
if [ -f scripts/vm/boat/fixtures/fake-instabox.sh ]; then
    cp scripts/vm/boat/fixtures/fake-instabox.sh "$case_dir/bin/instabox" || fail setup-cli
else
    printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$case_dir/bin/instabox" || fail setup-cli
fi
cat >"$case_dir/bin/gitleaks" <<'STUB' || fail setup-cli
#!/usr/bin/env bash
if [ "$1" = stdin ]; then cat >/dev/null; fi
STUB
chmod +x "$case_dir/bin/boat" "$case_dir/bin/instabox" "$case_dir/bin/gitleaks" || fail setup-cli

echo '{"account_id":"acct_1","plan":"trial"}' >"$case_dir/state/config.json"
echo 1797768000 >"$case_dir/clock"
pool_barred "$home" 98765 || fail setup-barred
for g in golive:go-live:both oc1:oc1:trial oc4:oc4:both oc5:oc5:both; do
    IFS=: read -r file kind plan <<<"$g"
    jq -cn --arg g "$kind" --arg p "$plan" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-12-19T09:00:00Z",
        recorded_by: "operator", key_sha256: ("0" * 64), key_id: "key_1", trial_end: "2026-12-27T00:00:00Z"}' >"$gates/$file.json" || fail setup-gates
done
boat_says() {
    jq -cn --argjson next "$1" '{canStart: true, billingStatus: "trialing", nextStartDollars: $next, activeSandboxes: 0, maxActiveSandboxes: 100,
        sandboxPlanKey: "trial", keepGoing: {mode: "fail"}, trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
        starts: {minute: {limit: 12, used: 0}, hour: {limit: 60, used: 0}, day: {limit: 200, used: 3}}}' >"$fake/limits.json" || fail setup-limits
}
instabox_says() {
    jq -cn --argjson machines "$1" '{org: {id: "demo"}, machines: $machines, limits: {maxMachines: 4}, cost: {autoTopUp: false, allowanceUSD: 4,
        creditsUSD: 6, costUSD: 1, extraStartsUSD: 0, overageUSD: 0, starts: {enforced: true, extraMonthUSD: 0, nextStartUSD: 0, extraStarts: "fail",
        windows: [("day", "hour", "minute") | {window: ., used: 1, included: 8}]}}}' >"$fake/usage" || fail setup-usage
    echo '{"limits":{"spendCapUSD":9}}' >"$fake/workspace"
}
cat >"$case_dir/policy/boat-fallback.sh" <<'POLICY'
INSTA_HOME=${BASH_SOURCE[0]%/*}
insta_may() { :; }
POLICY
echo 98765 >"$case_dir/policy/stay-on-boat"

cp .gitleaks.toml "$wt/" || fail setup-repo
printf '#!/usr/bin/env bash\necho ok-suite\n' >"$wt/test-ok.sh"
(cd "$wt" && git init -q . && git add . && git -c user.name=t -c user.email=t@localhost commit -qm base &&
    git checkout -qb "feat/himmel-$ticket-test" && git remote add origin https://github.com/example/project &&
    git update-ref refs/remotes/origin/main HEAD) || fail setup-repo
{ pool_public "$case_dir/bin" && pool_publishes "$case_dir/bin" "$wt"; } || fail setup-cli

run() {
    env -i PATH="$case_dir/bin:$PATH" HOME="$home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh run --billed --again --worktree "$wt" -- bash test-ok.sh >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
    made="$(grep -c '^create ' "$fake/second" 2>/dev/null)"
    removed="$(grep -c '^rm ' "$fake/second" 2>/dev/null)"
    where="$(grep -o 'provider=[a-z]*' "$case_dir/err" | head -n 1)"
    echo "$1: exit $rc, ${where:-no machine}, InstaBox machines made ${made:-0}, deleted ${removed:-0}"
}

boat_says 1
instabox_says 0
run "no setting, Boat's next start would be paid"
[ "$rc" = 125 ] && [ ! -f "$fake/second" ] || fail second-service-used-without-the-setting

jq -n --arg policy "$case_dir/policy" '{vm: {places: [{kind: "boat", atOnce: 12, startsPerDay: 60},
    {kind: "instabox", atOnce: 3, startsPerDay: 7, org: "demo", snapshot: "clean", repository: "https://github.com/example/project", policyDir: $policy}]}}' |
    pool_settings "$home" || fail setup-places
run "Boat then InstaBox, Boat's next start would be paid"
[ "$rc" = 0 ] && [ "$where" = provider=instabox ] || fail no-run-on-the-second-service
[ "$made" = 1 ] && [ "$removed" = 1 ] || fail machine-not-deleted

instabox_says 3
run "InstaBox full too"
[ "$rc" = 125 ] && [ "$made" = 1 ] || fail started-with-no-room
grep -q 'instabox refused' "$case_dir/err" || fail refusal-not-named

echo "EVIDENCE-CLAIM holds"
