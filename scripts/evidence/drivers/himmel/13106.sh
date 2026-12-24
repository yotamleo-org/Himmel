#!/usr/bin/env bash
# evidence: ready-check fails closed on a branch with no producer lineage (no launch record, no signed lineage row), and still passes a branch a native launch record stamps.
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::has no producer lineage
# not-shown: the full ready-check on a real pull request and the Codex lane-verdict path, which need nested bubblewrap (https://github.com/containers/bubblewrap) and are proven by test-ready-check-b.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
kit="$PWD/scripts/handover/chief-kit"
[ -f "$kit/ready-check.sh" ] && [ -f "$kit/tests/testlib-ready-check.sh" ] || fail "no ready-check harness at this ref"

echo "1. the real ready-check on a branch with no launch record, then with a native one"
out="$(bash -c '
. "$1/tests/testlib-ready-check.sh"
seed_ledger_ok
mkdir -p "$tmp/empty-cache/launch-logs"
rc=0; unstamped="$(RUN_LAUNCH_CACHE="$tmp/empty-cache" run 2>&1)" || rc=$?
echo "UNSTAMPED-RC=$rc"
printf "%s\n" "$unstamped" | grep -o "^\[\(PASS\|FAIL\)\] 22\. lane gate: \(not owed\|branch\)\|has no producer lineage" | sed "s/^/UNSTAMPED: /"
mkdir -p "$tmp/stamped-cache/launch-logs"
printf "headed-arm-worker: profile=worker-impl lane=native model=claude-opus-5-5 role=worker session=s session_id=s0 branch=feat/%s-100-thing repo=tp-anchor launched=2026-11-28T10:00:00Z\n" "$kpl" > "$tmp/stamped-cache/launch-logs/$KP-100-N1.log"
rc=0; stamped="$(RUN_LAUNCH_CACHE="$tmp/stamped-cache" run 2>&1)" || rc=$?
echo "STAMPED-RC=$rc"
printf "%s\n" "$stamped" | grep -o "^\[\(PASS\|FAIL\)\] 22\. lane gate: \(not owed\|branch\)" | sed "s/^/STAMPED: /"
printf "%s\n" "$stamped" | grep "^\[FAIL\]" | sed "s/^/STAMPED-OTHER: /"
' "$kit/driver-shim.sh" "$kit" 2>&1)"
printf '%s\n' "$out"

grep -q '^UNSTAMPED-RC=1$' <<< "$out" || fail "an unstamped branch no longer fails the run"
{ grep -q '^UNSTAMPED: \[FAIL\] 22\. lane gate: branch$' <<< "$out" && grep -q '^UNSTAMPED: has no producer lineage$' <<< "$out"; } || fail "item 22 does not name the missing producer lineage"
grep -q '^STAMPED-RC=0$' <<< "$out" || fail "a stamped native branch no longer passes the run"
grep -q '^STAMPED: \[PASS\] 22\. lane gate: not owed' <<< "$out" || fail "item 22 does not pass a stamped native branch"
echo "EVIDENCE-CLAIM holds"
