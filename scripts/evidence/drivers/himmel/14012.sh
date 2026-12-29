#!/usr/bin/env bash
# verify: fix
# evidence: while the closed file named by the run config exists, the Boat pool starts no machine, the trial run named in the file still starts one, and drain still deletes it.
# mutate: scripts/vm/boat/lib/boat-gates.sh::! boat_closed || { printf 'closed'; return 0; }
# not-shown: the real Boat service, replaced by a made-up boat command line (https://docs.boat.dev/cli-reference.md), and the single run of boat-run.sh, which its own suite covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
BOAT="$ROOT/scripts/vm/boat"
w="$(mktemp -d "${TMPDIR:?}/ev-14012.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/fake" "$w/state" "$w/evidence/gates" "$w/home"
cli=fake-boat-cli
{ cp "$BOAT/fixtures/$cli.sh" "$w/bin/boat" && chmod +x "$w/bin/boat"; } || fail "no made-up boat"
jq -cn --arg f "$w/closed" '{account_id: "acct_1", plan: "trial", closed_file: $f}' > "$w/state/config.json"
for g in go-live:both oc1:trial oc4:both oc5:both; do
    jq -cn --arg g "${g%:*}" --arg p "${g#*:}" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-12-19T09:00:00Z",
        recorded_by: "operator", key_sha256: ("0" * 64), key_id: "key_1", trial_end: "2026-12-27T00:00:00Z"}' > "$w/evidence/gates/${g%:*}.json"
done
jq -cn '{canStart: true, billingStatus: "trialing", nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 100, sandboxPlanKey: "trial",
    keepGoing: {mode: "fail"}, trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
    starts: {minute: {limit: 12, used: 0}, hour: {limit: 60, used: 0}, day: {limit: 200, used: 0}}}' > "$w/fake/limits.json"
echo 1797768000 > "$w/clock"

pool() {
    env -i PATH="$PATH" HOME="$w/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$w/bin/boat" HIMMEL_BOAT_STATE="$w/state" \
        HIMMEL_BOAT_EVIDENCE="$w/evidence" HIMMEL_BOAT_POOL_STATE="$w/pool" HIMMEL_BOAT_CLOCK="$w/clock" BOAT_TRIAL_NAME="$trial" \
        bash "$BOAT/boat-pool.sh" "$@" > "$w/out" 2>&1
    rc=$?
}
starts() { grep -c '^new' "$w/fake/calls.log" 2>/dev/null; }
show() { echo "$1: exit $rc, machines started $(starts || true)"; tail -n 3 "$w/out" | sed 's/ (slot [^)]*)//'; }

trial=""
echo "trial-run: trial-1" > "$w/closed"
pool acquire --billed --no-watch
show "closed"
{ [ "$rc" -eq 2 ] && grep -q 'gate closed is not yes' "$w/out" && ! grep -q '^new' "$w/fake/calls.log" 2>/dev/null; } || fail "a closed Boat did not refuse the start"

trial="trial-1"
pool acquire --billed --no-watch
show "closed, the named trial run"
{ [ "$rc" -eq 0 ] && [ "$(starts)" = 1 ]; } || fail "the named trial run did not start"

trial=""
pool drain
echo "closed, drain: exit $rc, machines started $(starts || true)"; tail -n 1 "$w/out"
{ [ "$rc" -eq 0 ] && grep -q '^delete ' "$w/fake/calls.log"; } || fail "drain did not delete the machine while closed"
echo "EVIDENCE-CLAIM holds"
