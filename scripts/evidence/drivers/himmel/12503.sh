#!/usr/bin/env bash
# verify: fix
# evidence: a session journal deleted during the daily digest no longer fails it, and the daily run log keeps older runs than the last two.
# mutate: scripts/eval/worker-digest/failure-review-cadence.sh::mv -f "$log.new" "$log.2"
# not-shown: the live cron run and its budget; the no-gain skip, the mid-digest delete and the exit-3 deferral have rows in the two worker-digest suites (https://github.com/yotamleo-org/Himmel)
set -u

: "${TMPDIR:?}"
. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: no prim.sh"; exit 1; }
W="$(tmpdir)" || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$W"' EXIT
command -v python3 >/dev/null 2>&1 || { echo "setup: python3 is absent"; exit 2; }

mkdir -p "$W/p/proj" "$W/s" "$W/runner" "$W/home"
ln -s "$W/gone.jsonl" "$W/p/proj/4670b000-0000-4000-8000-0000000000a9.jsonl" || { echo "setup: no symlink"; exit 2; }
echo "1. the listing holds one journal whose file is gone"
rc=0
python3 -I scripts/eval/worker-digest/worker_ledger.py backfill --since 2026-10-01 --projects "$W/p" \
    --failures-ledger "$W/f.jsonl" --eval-ledger "$W/e.jsonl" --state-dir "$W/s" >"$W/out" 2>&1 || rc=$?
grep '^backfill:' "$W/out" | sed "s#$W#\$W#g" | cut -c1-150 | sed 's/^/   /'
echo "   exit $rc (want 0)"

echo "2. four daily runs under the armed runner, which keeps the log and .prev"
printf '#!/usr/bin/env bash\necho SKIPPED-BANK\n' >"$W/preflight"
chmod +x "$W/preflight"
log="$W/runner/failure-review-cadence.log"
for day in 1 2 3 4; do
    [ ! -f "$log" ] || mv -f "$log" "$log.prev"
    echo "[day $day]" >"$log"
    HOME="$W/home" FAILREV_RUNNER_DIR="$W/runner" FAILURE_REVIEW_PREFLIGHT="$W/preflight" \
        CADENCE_ALERT_FILE="$W/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$W/sent" CADENCE_ALERT_STREAK_DIR="$W/streak" \
        CADENCE_ALERT_SEND_CMD=true CADENCE_ALERT_SEND_FAILED_MARK="$W/send-failed" \
        FAILURE_REVIEW_SLOW_TESTS=true \
        bash scripts/eval/worker-digest/failure-review-cadence.sh run >>"$log" 2>&1
done
days="$(cat "$W"/runner/failure-review-cadence.log* | sed -n 's/^\[day \([0-9]\)\]$/\1/p' | sort -u | tr '\n' ' ')"
echo "   runs still readable: $days(want 1 2 3 4)"

if [ "$rc" = 0 ] && grep -q "failed=0" "$W/out" && [ "$days" = "1 2 3 4 " ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the deleted journal failed the digest (exit $rc) or older runs were dropped ($days)"
exit 1
