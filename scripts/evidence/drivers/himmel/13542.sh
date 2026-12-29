#!/usr/bin/env bash
# evidence: the doctor reads INFO, not FAIL, where no pipeline job is installed, and still names an installed job whose runner writes no status.
# verify: fix
# mutate: scripts/lib/doctor-luna-checks.sh::0:*) printf
# not-shown: a real crontab or scheduler and a scheduled run of a pipeline job; the crontab is a stub and the status files are written by the driver
set -uo pipefail

w="$(mktemp -d "${TMPDIR:?}/ev-13542.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
now=1800000000
export HOME="$w/home" HIMMEL_STATE_DIR="$w/state" HIMMEL_JOBS_DIR="$w/state/jobs" LUNA_VAULT_PATH="$w/vault" HIMMEL_DOCTOR_NOW=$now
export OSTYPE=linux-gnu PIPELINE_BAT_DIR="$w/bat" PIPELINE_CRONTAB="$w/crontab" CRON_OUT="$w/cron.out"
mkdir -p "$HOME" "$HIMMEL_JOBS_DIR" "$LUNA_VAULT_PATH/Clippings" "$PIPELINE_BAT_DIR"
cat > "$PIPELINE_CRONTAB" <<'SH'
#!/bin/sh
cat "$CRON_OUT"
SH
chmod +x "$PIPELINE_CRONTAB"
printf -- '---\ndate_clipped: 2026-01-01\nneeds_thread: true\n---\nbody\n' > "${LUNA_VAULT_PATH}/Clippings/a.md"
for job in pipeline-harvest pipeline-synthesize; do
    printf '{"job": "%s", "last_run_ts": %s, "last_success_ts": %s, "exit_code": 0, "status": "ok", "error_code": ""}\n' \
        "$job" "$((now - 500000))" "$((now - 500000))" > "$HIMMEL_JOBS_DIR/$job.json"
done
bad=""

doctor() {
    echo "\$ himmel-doctor.sh --only $1"
    bash scripts/himmel-doctor.sh --only "$1" --no-color --root "$PWD" > "$w/out" 2>&1
    sed -e "s|$w|<scratch>|g" -e "s|$PWD|<checkout>|g" -e 's/^/  /' "$w/out"
}

echo "== no pipeline job installed, old status files and an old note"
: > "$CRON_OUT"
doctor C134
grep -q "^INFO C134-.*not switched on here" "$w/out" || bad="$bad heartbeats-not-info"
if grep -q "^FAIL C134-" "$w/out"; then bad="$bad heartbeats-wrong-red"; fi
doctor C136
grep -q "^INFO C136-.*not switched on here" "$w/out" || bad="$bad queue-not-info"

echo "== a job installed, its runner writes no status"
printf '00 02 * * * x # HIMMEL-Pipeline-Harvest\n' > "$CRON_OUT"
printf 'echo nothing\n' > "${PIPELINE_BAT_DIR}/pipeline-harvest.sh"
doctor C134
grep -q "^FAIL C134-.*pipeline-harvest is installed but its runner writes no status" "$w/out" || bad="$bad silent-runner-unnamed"
doctor C136
grep -q "^FAIL C136-" "$w/out" || bad="$bad queue-red-lost"

[ -z "$bad" ] || { echo "EVIDENCE-CLAIM fails:$bad"; exit 1; }
echo "EVIDENCE-CLAIM holds"
