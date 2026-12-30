#!/usr/bin/env bash
# evidence: a worker digest backfill whose only digest crashes says failed=1 and exits 1, and the daily cadence opens its digest alert on it
# not-shown: a real bun digest, the timeout and missing-bun paths, the budget deferral and the status file
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
cd scripts/eval || { echo "setup: no eval directory"; exit 2; }
cd worker-digest || { echo "setup: no digest directory"; exit 2; }
ledger="$PWD/worker_ledger.py"
cad="$PWD/failure-review-cadence.sh"
[ -f "$ledger" ] && [ -f "$cad" ] || { echo "setup: the backfill or its cadence is absent"; exit 2; }

w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
. fixtures/made-up-home.sh || { echo "setup: no made-up home"; exit 2; }
made_up_home "$w/home" || { echo "setup: the made-up home cannot be built"; exit 2; }
unset CLAUDE_GLM_CONFIG_DIR
mkdir -p "$w/bin" "$w/projects/$MUH_DIR" || { echo "setup: no scratch directories"; exit 2; }
printf '#!/bin/sh\nexit 3\n' > "$w/bin/bun"
printf '#!/bin/sh\necho PROCEED\n' > "$w/bin/preflight"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/quiet"
chmod +x "$w/bin/bun" "$w/bin/preflight" "$w/bin/quiet"

sid=8942c1a5-0000-4000-8000-000000000001
stamp="$(date -u -d '1 day ago' +%FT%T.000Z)"
printf '{"type":"user","timestamp":"%s","cwd":"%s","sessionId":"%s","message":{"role":"user","content":"go"}}\n' \
    "$stamp" "$MUH_PLAIN" "$sid" > "$w/projects/$MUH_DIR/$sid.jsonl"

export HOME="$w/home" PATH="$w/bin:$PATH"
export HIMMEL_EVAL_RUNS_LEDGER="$w/runs.jsonl" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$w/failures.jsonl"

echo "the backfill over one journal whose digest crashes"
python3 "$ledger" backfill --since "$(date -u -d '7 days ago' +%F)" --projects "$w/projects" --state-dir "$w/state" > "$w/backfill.out" 2>&1
rc=$?
grep '^backfill: ' "$w/backfill.out" | sed 's/^backfill: /summary: /'
echo "backfill exit code: $rc"

echo "the daily cadence over the same journal"
printf '#!/bin/sh\nexec python3 "%s" "$@" --projects "%s" --state-dir "%s"\n' "$ledger" "$w/projects" "$w/cadence-state" > "$w/bin/backfill"
chmod +x "$w/bin/backfill"
CADENCE_ALERT_FILE="$w/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$w/alert-sent" CADENCE_ALERT_SEND_CMD="$w/bin/quiet" \
    CADENCE_ALERT_STREAK_DIR="$w/streak" CADENCE_ALERT_SEND_FAILED_MARK="$w/send-failed" FAILURE_REVIEW_BACKFILL="$w/bin/backfill" \
    FAILURE_REVIEW_SLOW_TESTS="$w/bin/quiet" \
    FAILURE_REVIEW_PREFLIGHT="$w/bin/preflight" FAILURE_REVIEW_NOTIFY_CMD="$w/bin/quiet" FAILURE_REVIEW_FRICTION_CMD="" \
    HIMMEL_FAILURE_REVIEW_DIR="$w/review" HIMMEL_FAILURE_ROUTES_STATE="$w/routes.json" HIMMEL_EVAL_CHANGES_LEDGER="$w/changes.jsonl" \
    bash "$cad" run > "$w/cadence.out" 2>&1
grep 'session digest' "$w/cadence.out"
if ls "$w"/alert-sent/failure-review-digest.* >/dev/null 2>&1; then alert=open; else alert=none; fi
echo "digest alert: $alert"

[ "$rc" -eq 1 ] || fail "the backfill exit code was $rc, not 1"
grep -q 'failed=1' "$w/backfill.out" || fail "the backfill did not count the failed digest"
[ "$alert" = open ] || fail "the cadence opened no digest alert"
grep -q 'session digest failed (exit 1)' "$w/cadence.out" || fail "the cadence did not see the backfill exit 1"
grep -q 'failed=1' "$w/cadence.out" || fail "the cadence backfill did not count the failed digest"
echo "EVIDENCE-CLAIM holds"
exit 0
