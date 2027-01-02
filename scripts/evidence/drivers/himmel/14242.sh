#!/usr/bin/env bash
# evidence: at the local start cap, the pool can reuse an awake machine but refuses to wake a stopped one.
# verify: fix
# mutate: scripts/vm/boat/boat-pool.sh::refused_start "$(jq -r . <<<"$booked")"
# not-shown: a real wake and the provider's counters (https://docs.boat.dev/cli-reference.md). The CLI here is a fixture.
set -u
umask 022
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
d="$(mktemp -d "$TMPDIR/ev-14242.XXXXXX")" || fail scratch # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$d"' EXIT
gates="$d/evidence/gates"
mkdir -p "$d/bin" "$d/fake" "$d/home" "$d/state" "$d/payload" "$gates" || fail setup
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$d/bin/boat" || fail cli
chmod +x "$d/bin/boat" || fail cli
echo '{"account_id":"acct_1","plan":"trial"}' >"$d/state/config.json"
echo 1797768000 >"$d/clock"
for gate in go-live oc1 oc4 oc5; do
    jq -cn --arg g "$gate" '{gate:$g, decision:"yes", account_id:"acct_1", plan:(if $g == "oc1" then "trial" else "both" end),
        date:"2026-12-19T09:00:00Z", recorded_by:"operator", key_sha256:("0"*64), key_id:"key_1", trial_end:"2026-12-27T00:00:00Z"}' >"$gates/$gate.json" || fail gate
done
jq -cn '{canStart:true, billingStatus:"trialing", nextStartDollars:0, activeSandboxes:0, maxActiveSandboxes:5, sandboxPlanKey:"trial",
    keepGoing:{mode:"fail"}, trialComputeUsedSeconds:0, trialComputeCapSeconds:90000,
    starts:{minute:{limit:10,used:0}, hour:{limit:20,used:0}, day:{limit:30,used:0}}}' >"$d/fake/limits.json" || fail limits
echo ok >"$d/payload/file"
run() {
    env -i PATH="$PATH" HOME="$d/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$d/bin/boat" HIMMEL_BOAT_STATE="$d/state" \
        HIMMEL_BOAT_EVIDENCE="$d/evidence" HIMMEL_BOAT_POOL_STATE="$d/pool" HIMMEL_BOAT_CLOCK="$d/clock" \
        bash scripts/vm/boat/boat-pool.sh run --billed --max-starts-per-day 1 --payload "$d/payload" -- cat file >"$d/out" 2>"$d/err"
}
run || fail initial
run || fail awake
{ jq -er .stdout "$d/out" 2>/dev/null || cat "$d/out"; } | grep -qx ok || fail output
grep -qF 'reused bx_fake1 (0 starts)' "$d/err" || fail awake
meta="$d/fake/sandboxes/bx_fake1/meta.json"
jq '.state = "stopped"' "$meta" >"$d/stopped" || fail stop
mv "$d/stopped" "$meta" || fail stop
run
[ "$?" = 125 ] || fail wake
grep -qF 'admission refused: local-day-budget' "$d/err" || fail budget
echo 'awake machine reused at no start, sleeping machine refused: yes'
echo "EVIDENCE-CLAIM holds"
