#!/usr/bin/env bash
# evidence: route.mjs escalate judges a request to widen a T3 thread and writes its audit row, and the pool listing shows live builds and open PRs against the pool-budget caps
# verify: feature
# mutate: scripts/handover/chief-kit/next-dispatchable.sh::        print(pool_budget_line())
# not-shown: a chief widening a live T3 thread (https://github.com/pingdotgg/t3code) on the answer, and the listing over the live fleet
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
T=$(tmpdir) || fail "mktemp failed"
trap 'rm -rf "$T"' EXIT

export HOME="$T/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$T/home/no-lane-policy.json"
ledger="$T/escalation-ledger.jsonl"
escalate() {
    printf '{"threadId":"t-1","caller":"%s","harness":"claude","trigger":"mode-step-up","from":"approval","to":"auto"}\n' "$1" >"$T/req.json"
    HIMMEL_ESCALATION_LEDGER="$ledger" node scripts/lanes/route.mjs escalate "$T/req.json" >/dev/null 2>&1
}
escalate chief; first=$?
escalate chief; second=$?
escalate worker; worker=$?
echo "escalate: chief $first, chief again $second, worker $worker"
[ "$first/$second/$worker" = 0/3/4 ] || fail "route.mjs escalate did not step once, then ask, and refuse a worker"
[ "$(grep -c '"ruleId"' "$ledger")" = 3 ] || fail "a decision left no audit row"

export HANDOVER_DIR="$T/ho" USER_SLUG=tester
export NEXT_DISPATCH_GIT_DIR="$T/main"
export NEXT_DISPATCH_MIRROR="$T/mirror/ACME"
export TICKET_STATUS_STATE_DIR="$T/none"
export HIMMEL_ADMISSIONS_LEDGER="$T/none.jsonl"
export HIMMEL_BUILD_WIP_CAP=1 HIMMEL_PARKED_PR_CAP=4
mkdir -p "$HOME" "$HANDOVER_DIR" "$NEXT_DISPATCH_MIRROR"
printf 'v1.0.1\tfalse\t\n' >"$T/mirror/ACME.versions.tsv"
git init -q -b main "$T/main"
git -C "$T/main" -c user.name=ev -c user.email=ev -c commit.gpgsign=false commit -q --allow-empty -m init || fail "fixture main"
git -C "$T/main" update-ref refs/remotes/origin/main HEAD || fail "fixture origin/main"
cat >"$T/gh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    "pr list"*isCrossRepository*) printf '7\tfeat: a slice\tfeat/x\tfalse\t2026-11-01T00:00:00Z\n' ;;
    "pr list"*) echo 7 ;;
    "api --paginate"*) ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$T/gh"
export NEXT_DISPATCH_GH_CMD="$T/gh"
line=$(bash scripts/handover/chief-kit/next-dispatchable.sh --priority-pool-only --no-classify --owners ACME-900 2>/dev/null | grep '^# pool-budget')
[ "$line" = '# pool-budget build=1/1 parked=1/4 blocked=build-full' ] || fail "the pool listing does not show the budget"
echo "pool listing shows: build 1 of 1, parked 1 of 4, blocked on build full"
echo "EVIDENCE-CLAIM holds"
