#!/usr/bin/env bash
# scripts/lib/test-doctor-luna-checks.sh - suite for job-status.sh and the doctor's five Luna checks (C132-C136).
# Promise: a stale, failed or bank-skipped Luna job FAILs with its remedy, a fresh one is quiet, and a missing watermark is not a failure.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
W="$(mktemp -d "${TMPDIR:-/tmp}/doctor-luna-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" HIMMEL_STATE_DIR="$W/state" HIMMEL_JOBS_DIR="$W/state/jobs" LUNA_VAULT_PATH="$W/vault"
mkdir -p "$HOME" "$HIMMEL_JOBS_DIR" "$LUNA_VAULT_PATH/Clippings"
NOW=1800000000
export HIMMEL_DOCTOR_NOW=$NOW
fails=0
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] contains [$3]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }
doctor()   { bash "$ROOT/scripts/himmel-doctor.sh" --only "$1" --no-color --root "$ROOT" 2>&1; }
job()      { printf '{"job": "%s", "last_run_ts": %s, "last_success_ts": %s, "exit_code": %s, "status": "%s", "error_code": "%s"}\n' "$1" "$2" "$3" "$4" "$5" "${6:-}" > "$HIMMEL_JOBS_DIR/$1.json"; }
hours()    { echo $((NOW - $1 * 3600)); }

. "$HERE/job-status.sh"
job_status_write demo 0 ok
contains "1 the writer leaves one complete json file" "$(jq -r '"\(.exit_code) \(.status)"' "$HIMMEL_JOBS_DIR/demo.json")" "0 ok"
contains "1 no temp file is left behind" "$(find "$HIMMEL_JOBS_DIR" -mindepth 1 -printf "%f\n" | sort | tr '\n' ' ')" "demo.json "
first=$(jq -r .last_success_ts "$HIMMEL_JOBS_DIR/demo.json")
job_status_write demo 3 failed rc-3
contains "1 a failed run keeps the previous success time" "$(jq -r '"\(.exit_code) \(.last_success_ts == '"$first"') \(.error_code)"' "$HIMMEL_JOBS_DIR/demo.json")" "3 true rc-3"
job_status_write 'bad/name' 0 ok
contains "1 an unsafe job name writes nothing" "$(find "$HIMMEL_JOBS_DIR" -mindepth 1 -printf "%f\n" | sort | tr '\n' ' ')" "demo.json "

rm -f "$HIMMEL_JOBS_DIR"/*.json
out=$(doctor C132)
contains "2 no status file is INFO, not FAIL" "$out" "INFO C132-luna-job-heartbeats"
job pipeline-harvest "$(hours 1)" "$(hours 1)" 0 ok
job pipeline-synthesize "$(hours 1)" "$(hours 1)" 0 ok
contains "2 fresh heartbeats are OK" "$(doctor C132)" "OK   C132-luna-job-heartbeats: pipeline-harvest last succeeded 1h ago"
job pipeline-harvest "$(hours 1)" "$(hours 30)" 0 skipped bank-at-threshold
contains "2 a last success 30h ago is WARN" "$(doctor C132)" "WARN C132-luna-job-heartbeats: pipeline-harvest last succeeded 30h ago"
job pipeline-harvest "$(hours 1)" "$(hours 40)" 0 skipped bank-at-threshold
contains "2 RED control: a last success 40h ago must FAIL" "$(doctor C132)" "FAIL C132-luna-job-heartbeats: pipeline-harvest last succeeded 40h ago"
job pipeline-synthesize "$(hours 1)" "$(hours 1)" 2 failed rc-2
contains "2 a non-zero exit is FAIL even when recent" "$(doctor C132)" "FAIL C132-luna-job-heartbeats: pipeline-synthesize last run exited 2"

rm -f "$HIMMEL_JOBS_DIR/clip-relevance.json"
contains "3 no clip-relevance file is INFO" "$(doctor C133)" "INFO C133-luna-clip-relevance"
job clip-relevance "$(hours 24)" "$(hours 24)" 0 ok
contains "3 a run a day ago is OK" "$(doctor C133)" "OK   C133-luna-clip-relevance"
job clip-relevance "$(hours 216)" "$(hours 216)" 0 ok
contains "3 a run 9 days ago is WARN" "$(doctor C133)" "WARN C133-luna-clip-relevance: the weekly clip-relevance run is overdue"
job clip-relevance "$(hours 24)" "$(hours 200)" 0 BANK-STALE skipped
out=$(doctor C133)
contains "3 RED control: a BANK-STALE skip must FAIL" "$out" "FAIL C133-luna-clip-relevance"
contains "3 the FAIL prints the bank refresh command" "$out" "usage-cache-producer.sh"
job clip-relevance "$(hours 24)" "$(hours 200)" 4 failed claude-rc-4
contains "3 a non-zero exit is FAIL" "$(doctor C133)" "FAIL C133-luna-clip-relevance: the weekly clip-relevance run exited 4"

day() { date -u -d "@$((NOW - $1 * 3600))" +%Y-%m-%dT%H:%M:%SZ; }
clip() { printf -- '---\ntitle: %s\ndate_clipped: %s\n%s\n---\nbody\n' "$1" "$(day "$2")" "$3" > "$LUNA_VAULT_PATH/Clippings/$1.md"; }
contains "4 an empty queue is OK" "$(doctor C134)" "OK   C134-luna-enrichment-sla: 0 notes"
clip a 1 "x_media_pending: true"
clip b 2 "pending_stages: [thread]"
clip c 1 "pending_stages: []"
clip d 500 "needs_thread: true
enrichment_state: degraded_terminal"
contains "4 two young active notes are OK; empty stages and degraded_terminal are excluded" "$(doctor C134)" "OK   C134-luna-enrichment-sla: 2 notes"
clip e 10 "evidence_pending: true"
contains "4 an active note older than 6h lifts p95 to WARN" "$(doctor C134)" "WARN C134-luna-enrichment-sla"
clip f 30 "needs_thread: true"
contains "4 RED control: an active note older than 24h must FAIL" "$(doctor C134)" "FAIL C134-luna-enrichment-sla"

contains "5 no watermark is OK not yet armed" "$(doctor C135)" "not yet armed"
printf '{"index_lag_s": 600, "tier2_backlog": 100}\n' > "$HIMMEL_STATE_DIR/qmd-luna-watermark.json"
contains "5 a 10m lag is OK" "$(doctor C135)" "OK   C135-luna-qmd-freshness"
printf '{"index_lag_s": 1200, "tier2_backlog": 100}\n' > "$HIMMEL_STATE_DIR/qmd-luna-watermark.json"
contains "5 a 20m lag is WARN" "$(doctor C135)" "WARN C135-luna-qmd-freshness"
printf '{"index_lag_s": 600, "tier2_backlog": 3500}\n' > "$HIMMEL_STATE_DIR/qmd-luna-watermark.json"
contains "5 RED control: a 3500 backlog must FAIL" "$(doctor C135)" "FAIL C135-luna-qmd-freshness"

contains "6 no head watermark is OK not yet armed" "$(doctor C136)" "not yet armed"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
