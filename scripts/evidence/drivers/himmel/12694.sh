#!/usr/bin/env bash
# evidence: a clip-relevance job status file saying BANK-STALE makes himmel doctor print FAIL C135-luna-clip-relevance with the bank-refresh command, the same file with a fresh ok status gives OK, and a harvest job last successful 40h ago gives FAIL (RED control).
# not-shown: the real cron runners (the status write inside a generated runner is covered by test-pipeline-cadence.sh and test-clip-relevance-cadence.sh), the enrichment SLA and QMD freshness checks against a real vault and index, and macOS
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-12694.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

export HOME="$w/home" HIMMEL_STATE_DIR="$w/state" HIMMEL_JOBS_DIR="$w/state/jobs" LUNA_VAULT_PATH="$w/vault"
mkdir -p "$HOME" "$HIMMEL_JOBS_DIR" "$LUNA_VAULT_PATH/Clippings" || fail "no sandbox"
printf '#!/bin/sh\necho "00 02 * * * x # HIMMEL-Pipeline-Harvest"\n' > "$w/crontab"
chmod +x "$w/crontab"; export PIPELINE_CRONTAB="$w/crontab"
export CLIP_RELEVANCE_RUNNER_DIR="$w/clip"
mkdir -p "$CLIP_RELEVANCE_RUNNER_DIR" || fail "no runner folder"
: > "$CLIP_RELEVANCE_RUNNER_DIR/clip-relevance-cadence.sh"
now="$(date +%s)"
export HIMMEL_DOCTOR_NOW="$now"

job() {
    printf '{"job": "%s", "last_run_ts": %s, "last_success_ts": %s, "exit_code": %s, "status": "%s", "error_code": "%s"}\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" > "$HIMMEL_JOBS_DIR/$1.json"
}
ago() { echo $((now - $1 * 3600)); }

doctor() {
    echo "\$ himmel-doctor.sh --only $1"
    bash scripts/himmel-doctor.sh --only "$1" --no-color --root "$PWD" > "$w/out" 2>&1
    rc=$?
    sed 's/^/  /' "$w/out"
    echo "  exit $rc"
}

echo "== the weekly clip-relevance run was skipped with BANK-STALE (stale usage bank cache), 4 days ago"
job clip-relevance "$(ago 96)" "$(ago 200)" 0 BANK-STALE skipped
doctor C135
grep -q "FAIL C135-luna-clip-relevance" "$w/out" || fail "doctor did not FAIL a BANK-STALE clip-relevance status"
grep -q "BANK-STALE" "$w/out" || fail "the FAIL does not name BANK-STALE"
grep -q "usage-cache-producer.sh" "$w/out" || fail "the FAIL does not print the bank-refresh command"

echo "== after the bank cache is refreshed and the run succeeds"
job clip-relevance "$(ago 1)" "$(ago 1)" 0 ok ""
doctor C135
grep -q "OK   C135-luna-clip-relevance" "$w/out" || fail "doctor did not report OK for a fresh ok status"

echo "== RED control: harvest last succeeded 40h ago must FAIL"
job pipeline-harvest "$(ago 1)" "$(ago 40)" 0 skipped bank-at-threshold
job pipeline-synthesize "$(ago 1)" "$(ago 1)" 0 ok ""
doctor C134
grep -q "FAIL C134-luna-job-heartbeats: pipeline-harvest" "$w/out" || fail "doctor did not FAIL a harvest last successful 40h ago"
echo "EVIDENCE-CLAIM holds"
