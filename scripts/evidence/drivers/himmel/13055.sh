#!/usr/bin/env bash
# evidence: a trial account that boat.dev reports as trialing is admitted while a past_due one is refused (the first live T0a run was refused), and boat-run.sh still refuses a forbidden station variable and a key-shaped argument before any API call, sends noEnv true and never env on every create and fork, withholds key-shaped output, and deletes every recorded sandbox on exit, all against the fake boat API.
# verify: feature
# mutate: scripts/vm/boat/lib/boat-ledger.sh:172
# not-shown: a live boat.dev account, real forks, the tunnel and billing (https://docs.boat.dev), which the T0a and T0b run logs record
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-run.sh ] || fail no-boat-run

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13055.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir" "$case_dir.err"' EXIT
out="$(timeout 120 bash scripts/vm/boat/fixtures/netns.sh "$case_dir" bash scripts/vm/boat/fixtures/driver-cases.sh "$case_dir" evidence-claims 2>"$case_dir.err")"
rc=$?
grep -q '^EVIDENCE-SETUP ok$' <<<"$out" || fail "setup-netns-rc-$rc"
grep -vE '^(ok|bad) ' <<<"$out"
claims="$(sed -n 's/^bad evidence-claims: \(claim-[1-5]\):.*/\1/p' <<<"$out" | sort -u | tr '\n' ' ')"

admit() {
    (
        export BOAT_STATE="$case_dir/admit" BOAT_NOW=1797768000
        mkdir -p "$BOAT_STATE/runs" && : >"$BOAT_STATE/starts.jsonl"
        . scripts/vm/boat/lib/boat-ledger.sh
        boat_admission trial "$(jq -cn --arg s "$1" '{canStart: true, billingStatus: $s, nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 2,
            subscriptionTrialEndsAt: "2026-12-27T00:00:00Z", trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
            starts: {minute: {limit: 5, used: 0}, hour: {limit: 25, used: 0}, day: {limit: 75, used: 0}}}')" \
            "$BOAT_NOW" "$(boat_reservation 3600 0.5)" '{}' '{"run_id": "r1", "run": 1, "month": 5}'
    )
}
for status in trialing past_due; do
    reason="$(admit "$status")"
    admitted=$?
    echo "trial admission, billingStatus $status: exit $admitted ${reason:-admitted}"
    case "$status:$admitted:$reason" in trialing:0: | past_due:4:account-cannot-start) ;; *) claims+="claim-6 " ;; esac
done
[ -z "$claims" ] || fail "${claims% }"
[ "$rc" = 0 ] && [ "$(grep -c '^ok evidence-claims: claim-' <<<"$out")" -ge 5 ] || fail "setup-case-rc-$rc"
echo "EVIDENCE-CLAIM holds"
