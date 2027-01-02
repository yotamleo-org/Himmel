#!/usr/bin/env bash
# scripts/lib/test-doctor-luna-checks.sh - suite for job-status.sh and the doctor's five Luna checks (C134-C138) and its check of the nightly code scan (C159).
# Promise: a stale, failed or bank-skipped Luna job FAILs with its remedy, a fresh one is quiet, and a missing watermark is not a failure.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
W="$(mktemp -d "${TMPDIR:?}/doctor-luna-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" HIMMEL_STATE_DIR="$W/state" HIMMEL_JOBS_DIR="$W/state/jobs" LUNA_VAULT_PATH="$W/vault"
mkdir -p "$HOME" "$HIMMEL_JOBS_DIR" "$LUNA_VAULT_PATH/Clippings"
NOW=1800000000
export HIMMEL_DOCTOR_NOW=$NOW LANDED_AT_GH="$W/landed-gh"
fails=0
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] contains [$3]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }
doctor()   { bash "$ROOT/scripts/himmel-doctor.sh" --only "$1" --no-color --root "$ROOT" 2>&1; }
job()      { printf '{"job": "%s", "last_run_ts": %s, "last_success_ts": %s, "exit_code": %s, "status": "%s", "error_code": "%s"}\n' "$1" "$2" "$3" "$4" "$5" "${6:-}" > "$HIMMEL_JOBS_DIR/$1.json"; }
hours()    { echo $((NOW - $1 * 3600)); }

. "$HERE/job-status.sh"
job_status_write demo 0 ok
contains "1 the writer leaves one complete json file" "$(jq -r '"\(.exit_code) \(.status)"' "$HIMMEL_JOBS_DIR/demo.json")" "0 ok"
contains "1 no temp file is left behind" "$(find "$HIMMEL_JOBS_DIR" -mindepth 1 | sed 's#.*/##' | sort | tr '\n' ' ')" "demo.json "
first=$(jq -r .last_success_ts "$HIMMEL_JOBS_DIR/demo.json")
job_status_write demo 3 failed rc-3
contains "1 a failed run keeps the previous success time" "$(jq -r '"\(.exit_code) \(.last_success_ts == '"$first"') \(.error_code)"' "$HIMMEL_JOBS_DIR/demo.json")" "3 true rc-3"
job_status_write 'bad/name' 0 ok
contains "1 an unsafe job name writes nothing" "$(find "$HIMMEL_JOBS_DIR" -mindepth 1 | sed 's#.*/##' | sort | tr '\n' ' ')" "demo.json "

export OSTYPE=linux-gnu PIPELINE_BAT_DIR="$W/bat" PIPELINE_CRONTAB="$W/crontab" CRON_OUT="$W/cron.out" CRON_RC=0
mkdir -p "$PIPELINE_BAT_DIR"
cat > "$PIPELINE_CRONTAB" <<'SH'
#!/bin/sh
cat "$CRON_OUT"
exit "$CRON_RC"
SH
chmod +x "$PIPELINE_CRONTAB"
installed() { printf '00 02 * * * x/pipeline-harvest.sh # HIMMEL-Pipeline-Harvest\n' > "$CRON_OUT"; CRON_RC=0; }
runner() { printf 'bash /r/scripts/lib/job-status.sh write %s 0 ok\n' "$1" > "$PIPELINE_BAT_DIR/$1.sh"; }

rm -f "$HIMMEL_JOBS_DIR"/*.json
installed
contains "2 an installed job with no status file is FAIL" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest is installed but has no run on record"
runner pipeline-harvest; runner pipeline-synthesize
job pipeline-harvest "$(hours 1)" "$(hours 1)" 0 ok
job pipeline-synthesize "$(hours 1)" "$(hours 1)" 0 ok
contains "2 fresh heartbeats are OK" "$(doctor C134)" "OK   C134-luna-job-heartbeats: pipeline-harvest last succeeded 1h ago"
job pipeline-harvest "$(hours 1)" "$(hours 30)" 0 skipped bank-at-threshold
contains "2 a last success 30h ago is WARN" "$(doctor C134)" "WARN C134-luna-job-heartbeats: pipeline-harvest last succeeded 30h ago"
job pipeline-harvest "$(hours 1)" "$(hours 40)" 0 skipped bank-at-threshold
contains "2 RED control: a last success 40h ago must FAIL" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest last succeeded 40h ago"
contains "2 and says that the last run was skipped for lack of allowance" "$(doctor C134)" "(limit 36h); the last run was skipped because the model allowance was used up"
job pipeline-harvest "$(hours 1)" null 0 skipped bank-at-threshold
contains "2 also before the first run that succeeded" "$(doctor C134)" "no successful run on record (last status skipped); the last run was skipped because the model allowance was used up"
job pipeline-harvest "$(hours 1)" "$(hours 40)" 0 skipped no-other-reason
lacks "2 another reason is not called a lack of allowance" "$(doctor C134)" "allowance"
job pipeline-synthesize "$(hours 1)" "$(hours 1)" 2 failed rc-2
contains "2 a non-zero exit is FAIL even when recent" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-synthesize last run exited 2"

job pipeline-harvest "$(hours 1)" "$(hours 1)" 0 ok
printf 'echo no status line here\n' > "$PIPELINE_BAT_DIR/pipeline-harvest.sh"
contains "7 an installed runner that writes no status says so, whatever an old file says" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest is installed but its runner writes no status"
: > "$CRON_OUT"
contains "7 a runner with no crontab entry is still installed" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest is installed"
rm -f "$PIPELINE_BAT_DIR"/*.sh
job pipeline-harvest "$(hours 1)" "$(hours 140)" 0 ok
job pipeline-synthesize "$(hours 1)" "$(hours 140)" 0 ok
out=$(doctor C134)
contains "7 no pipeline job installed is INFO, even beside old status files" "$out" "INFO C134-luna-job-heartbeats: not switched on here"
lacks "7 and it shows no hours" "$out" "140h"
CRON_RC=1; printf 'no crontab for someone\n' > "$CRON_OUT"
contains "7 a user with no crontab has no job installed" "$(doctor C134)" "not switched on here"
CRON_RC=2; printf 'crontab: permission denied\n' > "$CRON_OUT"
contains "7 a crontab that cannot be read never turns the FAIL off" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest last succeeded 140h ago"
installed
contains "7 an installed job with an old status stays FAIL" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest last succeeded 140h ago"
rm -f "$HIMMEL_JOBS_DIR"/pipeline-*.json
CRON_RC=2; printf 'crontab: permission denied\n' > "$CRON_OUT"
contains "7 with an unreadable crontab a missing status is not called installed" "$(doctor C134)" "INFO C134-luna-job-heartbeats: no jobs/pipeline-harvest.json yet"
: > "$CRON_OUT"; CRON_RC=0
contains "7 on a platform pipeline-cadence cannot arm nothing is claimed about installing" "$(OSTYPE=freebsd14 doctor C134)" "INFO C134-luna-job-heartbeats: no jobs/pipeline-harvest.json yet"
job pipeline-harvest "$(hours 1)" "$(hours 1)" 0 ok
installed; runner pipeline-harvest
out=$(doctor C134)
contains "7 a job that is not installed beside one that is says so" "$out" "INFO C134-luna-job-heartbeats: pipeline-synthesize is not switched on here"
lacks "7 and it is no FAIL" "$out" "FAIL C134-luna-job-heartbeats: pipeline-synthesize"
lacks "7 and its remedy stands apart from the message" "$out" "on recordbash "
rm -f "$PIPELINE_BAT_DIR"/*.sh
printf '# 00 02 * * * x/pipeline-harvest.sh # HIMMEL-Pipeline-Harvest\n' > "$CRON_OUT"
contains "7 a crontab line that is commented out is no installed job" "$(doctor C134)" "not switched on here: no pipeline job"
job pipeline-harvest "$(hours 1)" "$(hours 140)" 0 ok
: > "$CRON_OUT"; CRON_RC=1
contains "7 a crontab look that fails without a word is not taken as nothing there" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest last succeeded 140h ago"
installed
printf '# bash /r/scripts/lib/job-status.sh write pipeline-harvest 0 ok\n' > "$PIPELINE_BAT_DIR/pipeline-harvest.sh"
contains "7 a commented-out status write is no status write" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest is installed but its runner writes no status"
printf 'bash "/r/my checkout/scripts/lib/job-status.sh" write pipeline-harvest 0 ok\n' > "$PIPELINE_BAT_DIR/pipeline-harvest.sh"
lacks "7 a quoted script path is still a status write" "$(doctor C134)" "pipeline-harvest is installed but its runner writes no status"
rm -f "$PIPELINE_BAT_DIR"/*.sh
mkdir -p "$W/noawk" && printf '#!/bin/sh\nexit 2\n' > "$W/noawk/awk" && chmod +x "$W/noawk/awk"
contains "7 a job list that cannot be searched is not read as nothing installed" "$(PATH="$W/noawk:$PATH" doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest last succeeded 140h ago"
rm -f "$PIPELINE_BAT_DIR"/*.sh "$HIMMEL_JOBS_DIR"/pipeline-*.json
installed; runner pipeline-harvest
TZ=UTC touch -t 202701150700 "$PIPELINE_BAT_DIR/pipeline-harvest.sh"
contains "7 a job armed an hour ago with no run yet is INFO" "$(doctor C134)" "INFO C134-luna-job-heartbeats: pipeline-harvest is installed, no real run on record yet: armed 1h ago"
TZ=UTC touch -t 202701131600 "$PIPELINE_BAT_DIR/pipeline-harvest.sh"
contains "7 a job armed 40h ago with still no run is FAIL" "$(doctor C134)" "FAIL C134-luna-job-heartbeats: pipeline-harvest is installed but has no run on record"
rm -f "$PIPELINE_BAT_DIR"/*.sh
installed

rm -f "$HIMMEL_JOBS_DIR/clip-relevance.json"
export CLIP_RELEVANCE_RUNNER_DIR="$W/clip" CLIP_RELEVANCE_CRONTAB="$PIPELINE_CRONTAB"
mkdir -p "$CLIP_RELEVANCE_RUNNER_DIR"
job clip-relevance "$(hours 24)" "$(hours 24)" 4 failed claude-rc-4
contains "3 an old status beside no clip-relevance job is not a FAIL" "$(doctor C135)" "INFO C135-luna-clip-relevance: not switched on here"
printf '00 03 * * 0 x # HIMMEL-ClipRelevance\n' > "$CRON_OUT"
contains "3 a clip-relevance job armed only in the crontab is judged" "$(doctor C135)" "FAIL C135-luna-clip-relevance"
rm -f "$HIMMEL_JOBS_DIR/clip-relevance.json"
: > "$CLIP_RELEVANCE_RUNNER_DIR/clip-relevance-cadence.sh"
installed
contains "3 no clip-relevance file is INFO" "$(doctor C135)" "INFO C135-luna-clip-relevance"
job clip-relevance "$(hours 24)" "$(hours 24)" 0 ok
contains "3 a run a day ago is OK" "$(doctor C135)" "OK   C135-luna-clip-relevance"
job clip-relevance "$(hours 216)" "$(hours 216)" 0 ok
contains "3 a run 9 days ago is WARN" "$(doctor C135)" "WARN C135-luna-clip-relevance: the weekly clip-relevance run is overdue"
job clip-relevance "$(hours 24)" "$(hours 200)" 0 BANK-STALE skipped
out=$(doctor C135)
contains "3 RED control: a BANK-STALE skip must FAIL" "$out" "FAIL C135-luna-clip-relevance"
contains "3 the FAIL prints the bank refresh command" "$out" "usage-cache-producer.sh"
job clip-relevance "$(hours 1)" "$(hours 200)" 0 BANK-STALE admitted
contains "3 a BANK-STALE run admitted and never finished says so, not skipped" "$(doctor C135)" "was admitted on a stale usage bank cache and has not finished"
job clip-relevance "$(hours 24)" "$(hours 200)" 4 failed claude-rc-4
contains "3 a non-zero exit is FAIL" "$(doctor C135)" "FAIL C135-luna-clip-relevance: the weekly clip-relevance run exited 4"

utc_from_epoch() {
    date -u -d "@$1" "$2" 2>/dev/null || date -u -r "$1" "$2"
}
day() { utc_from_epoch "$((NOW - $1 * 3600))" +%Y-%m-%dT%H:%M:%SZ; }
clip() { printf -- '---\ntitle: %s\ndate_clipped: %s\n%s\n---\nbody\n' "$1" "$(day "$2")" "$3" > "$LUNA_VAULT_PATH/Clippings/$1.md"; }
contains "4 an empty queue is OK" "$(doctor C136)" "OK   C136-luna-enrichment-sla: 0 notes"
clip a 1 "x_media_pending: true"
clip b 2 "pending_stages: [thread]"
clip c 1 "pending_stages: []"
clip d 500 "needs_thread: true
enrichment_state: degraded_terminal"
contains "4 two young active notes are OK; empty stages and degraded_terminal are excluded" "$(doctor C136)" "OK   C136-luna-enrichment-sla: 2 notes"
printf -- '---\ntitle: g\ndate_clipped: %s\n---\nthe body quotes needs_thread: true\nx_media_pending: true\n' "$(day 40)" > "$LUNA_VAULT_PATH/Clippings/g.md"
contains "4 a flag quoted in the body, not the frontmatter, is not pending" "$(doctor C136)" "OK   C136-luna-enrichment-sla: 2 notes"
clip i 30 "pending_stages: []"
printf -- '---\r\ntitle: crlf\r\ndate_clipped: %s\r\nneeds_thread: true\r\n---\r\nbody\r\n' "$(day 1)" > "$LUNA_VAULT_PATH/Clippings/crlf.md"
contains "4 a CRLF clip with a pending flag counts, an empty pending_stages does not" "$(doctor C136)" "OK   C136-luna-enrichment-sla: 3 notes"
rm -f "$LUNA_VAULT_PATH/Clippings/crlf.md" "$LUNA_VAULT_PATH/Clippings/i.md"
clip h 1 "pending_stages:
  - thread"
contains "4 a block-list pending_stages counts as pending" "$(doctor C136)" "OK   C136-luna-enrichment-sla: 3 notes"
rm -f "$LUNA_VAULT_PATH/Clippings/h.md"
clip e 10 "evidence_pending: true"
contains "4 an active note older than 6h lifts p95 to WARN" "$(doctor C136)" "WARN C136-luna-enrichment-sla"
clip f 30 "needs_thread: true"
contains "4 RED control: an active note older than 24h must FAIL" "$(doctor C136)" "FAIL C136-luna-enrichment-sla"
contains "4 an old note waiting for a thread points at the thread queue" "$(doctor C136)" "x-thread-backfill.mjs"
contains "4 the FAIL counts both queues" "$(doctor C136)" "thread queue 2, media queue 1"
: > "$CRON_OUT"; CRON_RC=0
contains "7 with no pipeline job installed the queue of this copy is INFO" "$(doctor C136)" "INFO C136-luna-enrichment-sla: not switched on here"
installed
rm -f "$LUNA_VAULT_PATH/Clippings/f.md"
clip m 30 "x_media_pending: true"
contains "4 an old note waiting for media points at the media queue" "$(doctor C136)" "the media queue is stuck"
rm -f "$LUNA_VAULT_PATH/Clippings/m.md"
clip n 30 "pending_stages:
  - media"
contains "4 a media stage in a block list points at the media queue" "$(doctor C136)" "the media queue is stuck"
contains "4 and is counted there" "$(doctor C136)" "thread queue 1, media queue 2"
rm -f "$LUNA_VAULT_PATH/Clippings/n.md"
clip k 30 "needs_thread: true
x_media_pending: true
enrichment_state: degraded_terminal
terminal_reason: thread_unreadable"
contains "4 an unreadable thread does not hide media that still waits" "$(doctor C136)" "thread queue 1, media queue 2"
rm -f "$LUNA_VAULT_PATH/Clippings/k.md"
clip r 7000 "x_media_pending: true
media_enrichment_status: deferred"
clip s 7000 "x_media_pending: true
media_enrichment_status: failed"
out="$(doctor C136)"
case "$out" in *"FAIL C136"*) fail_old=yes ;; *) fail_old=no ;; esac
contains "4 clips that wait for another try at their media do not count as stuck" "$fail_old" "no"
contains "4 and the queue line without them stays as it was" "$out" "3 notes still enriching"
clip r 7000 "x_media_pending: true
needs_thread: true
media_enrichment_status: deferred"
contains "4 a failed media try does not hide a thread that is never fetched" "$(doctor C136)" "FAIL C136-luna-enrichment-sla"
for stages in " [media, visual_digest]" " visual_digest" "
  - media
  - visual_digest"; do
    clip r 7000 "x_media_pending: true
pending_stages:$stages
media_enrichment_status: deferred"
    contains "4 a failed media try does not hide another stage that waits:$stages" "$(doctor C136)" "FAIL C136-luna-enrichment-sla"
done
for stages in " [media]" "
  - media"; do
    clip r 7000 "x_media_pending: true
pending_stages:$stages
media_enrichment_status: deferred"
    out="$(doctor C136)"
    contains "4 a clip whose only stage is its media does not count as stuck:$stages" "$out" "3 notes still enriching"
done
rm -f "$LUNA_VAULT_PATH/Clippings/r.md" "$LUNA_VAULT_PATH/Clippings/s.md"
enriching() { doctor C136 | sed -n 's/.* \([0-9][0-9]*\) notes still enriching.*/\1/p'; }
before_evidence="$(enriching)"
clip v 30 "evidence_pending: true
enrichment_state: degraded_terminal
terminal_reason: thread_unreadable"
contains "4 an unreadable thread does not hide evidence that is still owed" "$(enriching)" "$((before_evidence + 1))"
rm -f "$LUNA_VAULT_PATH/Clippings/v.md"
clip v 30 "visual_digest: slides-pending-digest
enrichment_state: degraded_terminal
terminal_reason: thread_unreadable"
contains "4 an unreadable thread does not hide slides that still wait for their digest" "$(enriching)" "$((before_evidence + 1))"
rm -f "$LUNA_VAULT_PATH/Clippings/v.md"
clip q 30 "needs_thread: true"
mv "$LUNA_VAULT_PATH" "$W/my vault"
contains "4 the printed command survives a space in the vault path" "$(LUNA_VAULT_PATH="$W/my vault" doctor C136)" 'my\ vault --needs-thread'
mv "$W/my vault" "$LUNA_VAULT_PATH"
rm -f "$LUNA_VAULT_PATH/Clippings/q.md"

night_vault="$W/night-vault"; mkdir -p "$night_vault/Clippings"
night_sends="$W/night-sends"; : > "$night_sends"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$night_sends" > "$W/night-send"; chmod +x "$W/night-send"
pending() { printf -- '---\nneeds_thread: true\n---\nbody\n' > "$night_vault/Clippings/$1.md"; }
night() { ENRICH_QUEUE_TODAY="2026-01-$1" CADENCE_ALERT_SEND_CMD="$W/night-send" CADENCE_ALERT_DEDUPE_DIR="$W/night-dedupe" CADENCE_ALERT_FILE="$W/night-alerts.log" CADENCE_ALERT_SEND_FAILED_MARK="$W/night-failed" bash "$ROOT/scripts/luna/enrich-queue-alert.sh" "$night_vault" >/dev/null 2>&1; }
sends() { grep -c . "$night_sends"; }
pending one; pending two
night 01; night 02; night 03; night 03
contains "7 two nights without a fall send nothing" "$(sends)" "0"
night 04
contains "7 the third night without a fall sends one alert" "$(sends)" "1"
contains "7 the alert names the count and the cause" "$(cat "$night_sends")" "2 clips still pending, none fewer for 3 nights: 2 wait for a thread, 0 for media"
night 05
contains "7 a fourth night does not send again" "$(sends)" "1"
rm -f "$night_vault/Clippings/two.md"
night 06
pending two; night 07; night 08; night 09; night 10
contains "7 a fall clears the alert, so a new standstill sends again" "$(sends)" "2"

rm -rf "$W/night-dedupe" "$HIMMEL_STATE_DIR/enrich-queue-nights"
pending one; pending two
night 11; night 12
sent=$(sends)
chmod 000 "$night_vault/Clippings/two.md"
night 13; night 14
chmod 644 "$night_vault/Clippings/two.md"
contains "7 a clip that cannot be read for a night is no fall" "$(sends)" "$((sent + 1))"

epoch_vault="$W/epoch-vault"; mkdir -p "$epoch_vault/Clippings"
epoch_clip() { printf -- '---\ntelegram_ts: %s\nneeds_thread: true\n---\nbody\n' "$1" > "$epoch_vault/Clippings/epoch.md"; }
epoch_clip "$(hours 1)"
contains "4 a bare-epoch telegram_ts is aged from that time, not the file mtime" "$(LUNA_VAULT_PATH="$epoch_vault" doctor C136)" "OK   C136-luna-enrichment-sla: 1 notes still enriching, p95 wait 1h"
epoch_clip "\"$(hours 30)\""
contains "4 RED control: a quoted bare epoch 30h old FAILs with that age" "$(LUNA_VAULT_PATH="$epoch_vault" doctor C136)" "the oldest has waited 30h"
epoch_clip "$(utc_from_epoch "$((NOW - 3600))" +%Y%m%d)"
lacks "4 a compact eight-digit date is not read as an epoch" "$(LUNA_VAULT_PATH="$epoch_vault" doctor C136)" "waited 4"
doctor C136 > /dev/null
snap_json() { jq '.last_drain_ts = '"$((NOW - 7 * 3600))" "$HIMMEL_STATE_DIR/luna-enrichment-sla.json" > "$W/snap.new" && mv "$W/snap.new" "$HIMMEL_STATE_DIR/luna-enrichment-sla.json"; }
snap_json
contains "4 RED control: a queue with nothing drained for 7h must FAIL" "$(doctor C136)" "FAIL C136-luna-enrichment-sla: 3 notes still enriching and none drained"
snap_json
jq '.paths += ["'"$LUNA_VAULT_PATH"'/Clippings/ghost.md"]' "$HIMMEL_STATE_DIR/luna-enrichment-sla.json" > "$W/snap.new" && mv "$W/snap.new" "$HIMMEL_STATE_DIR/luna-enrichment-sla.json"
lacks "4 a drained note replaced by a new arrival counts as a drain" "$(doctor C136)" "none drained"
snap_json
cp "$HIMMEL_STATE_DIR/luna-enrichment-sla.json" "$W/snap.keep" || { echo "FAIL - 4 no baseline snapshot to compare"; fails=$((fails+1)); }
nojq="$W/nojq"; mkdir -p "$nojq"; ln -sf "$(command -v bash)" "$nojq/bash"
for t in awk sort comm grep head find stat date cat tr dirname mktemp mv rm mkdir sed git sleep; do ln -sf "$(command -v "$t")" "$nojq/$t" 2>/dev/null; done
nojq_out=$(PATH="$nojq" bash "$ROOT/scripts/himmel-doctor.sh" --only C136 --no-color --root "$ROOT" 2>&1)
contains "4 the jq-less doctor run reached the C136 check" "$nojq_out" "C136-luna-enrichment-sla"
if cmp -s "$HIMMEL_STATE_DIR/luna-enrichment-sla.json" "$W/snap.keep"; then echo "ok - 4 a doctor run without jq leaves the drain snapshot byte-identical"; else echo "FAIL - 4 a doctor run without jq changed the drain snapshot"; fails=$((fails+1)); fi

export LUNA_STATE_DIR="$W/lunastate" PMR_STATE="$W/pmr"
mkdir -p "$LUNA_STATE_DIR" "$PMR_STATE"
wm() {
    local epoch=$((NOW - $1)) stamp
    stamp=$(utc_from_epoch "$epoch" +%Y%m%d%H%M.%S) || return 1
    TZ=UTC0 find "$LUNA_VAULT_PATH/Clippings" -name '*.md' -exec touch -t "$stamp" {} +
    printf '{"watermark_ts": "%s", "tier2_backlog": %s}\n' "$(utc_from_epoch "$((NOW - $1 - 60))" +%Y-%m-%dT%H:%M:%SZ)" "$2" > "$LUNA_STATE_DIR/qmd-luna-watermark.json"
}
contains "5 no watermark is OK not yet armed" "$(doctor C137)" "not yet armed"
wm 600 100
contains "5 while the notes search is switched off its index is not judged" "$(QMD_DAEMON_OFF_FLAG="$0" doctor C137)" "INFO C137-luna-qmd-freshness: the notes search is switched off on purpose"
contains "5 a 10m lag is OK" "$(doctor C137)" "OK   C137-luna-qmd-freshness: luna search index lag 10m"
wm 1200 100
contains "5 a 20m lag is WARN" "$(doctor C137)" "WARN C137-luna-qmd-freshness"
wm 8000 100
contains "5 RED control: a clip unindexed for 133m must FAIL, even though only one clip is newer than the watermark" "$(doctor C137)" "FAIL C137-luna-qmd-freshness"
printf '{"tier2_backlog": 1}\n' > "$LUNA_STATE_DIR/qmd-luna-watermark.json"
contains "5 a watermark without watermark_ts is a WARN, not a fabricated lag" "$(doctor C137)" "WARN C137-luna-qmd-freshness: qmd-luna-watermark.json has no readable watermark_ts"
wm 600 3500
contains "5 RED control: a 3500 backlog must FAIL" "$(doctor C137)" "FAIL C137-luna-qmd-freshness"
printf '{"watermark_ts": "%s", "tier2_backlog": null}\n' "$(utc_from_epoch "$NOW" +%Y-%m-%dT%H:%M:%SZ)" > "$LUNA_STATE_DIR/qmd-luna-watermark.json"
contains "5 a null tier-2 backlog reads as 0" "$(doctor C137)" "OK   C137-luna-qmd-freshness"

contains "6 no head watermark is OK not yet armed" "$(doctor C138)" "not yet armed"
if git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1 && git -C "$ROOT" rev-parse -q --verify 'origin/main~100' >/dev/null 2>&1; then
    git -C "$ROOT" rev-parse origin/main > "$PMR_STATE/qmd_head_sha"
    contains "6 a watermark equal to origin/main is OK" "$(doctor C138)" "OK   C138-himmel-index-freshness: qmd index is 0m behind"
    git -C "$ROOT" rev-parse origin/main~100 > "$PMR_STATE/qmd_head_sha"
    tip=$(git -C "$ROOT" log -1 --format=%ct origin/main)
    contains "6 RED control: a watermark 100 commits behind, 2h after the tip, must FAIL" "$(HIMMEL_DOCTOR_NOW=$((tip + 7200)) doctor C138)" "FAIL C138-himmel-index-freshness: qmd index is"
    git -C "$ROOT" rev-parse origin/main > "$PMR_STATE/qmd_head_sha"
fi
c138_repo="$W/c138"; mkdir "$c138_repo"
c138_git() { git -C "$c138_repo" -c user.name=t -c user.email=t@example.com "$@"; }
c138_git init -q -b main; c138_git commit -q --allow-empty -m one; c138_git commit -q --allow-empty -m two
c138_git update-ref refs/remotes/origin/main HEAD; c138_git reset -q --hard HEAD~1
c138_git rev-parse HEAD > "$PMR_STATE/qmd_head_sha"
c138_row() (
    REPO_ROOT="$c138_repo" SELF_DIR="$ROOT/scripts"
    emit() { printf '%s\n' "$*"; }
    . "$ROOT/scripts/lib/doctor-luna-checks.sh" && luna_check_index_freshness
)
c138_now=$(($(git -C "$c138_repo" log -1 --format=%ct origin/main) + 1860))
contains "6 a folder that is behind itself: the advice names the job that moves it" "$(HIMMEL_DOCTOR_NOW=$c138_now c138_row)" "station-state-pulse.sh status"
contains "6 20 minutes behind is the normal rhythm" "$(HIMMEL_DOCTOR_NOW=$((c138_now - 660)) c138_row)" "OK C138-himmel-index-freshness"
contains "6 31 minutes behind is WARN" "$(HIMMEL_DOCTOR_NOW=$c138_now c138_row)" "WARN C138-himmel-index-freshness"
c138_git merge -q --ff-only origin/main
contains "6 a folder that is up to date: the advice names the refresh of the index" "$(HIMMEL_DOCTOR_NOW=$c138_now c138_row)" "post-merge-cadence.sh status"
git init -q "$W/queue" && ln -s "$ROOT/scripts" "$W/queue/scripts"
built() { GIT_COMMITTER_DATE="@$1 +0000" git -C "$W/queue" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "$2"; }
built $((NOW - 90000)) base; git -C "$W/queue" rev-parse HEAD > "$PMR_STATE/qmd_head_sha"
built $((NOW - 4200)) "one (#77)"; built $((NOW - 120)) "two (#78)"; git -C "$W/queue" update-ref refs/remotes/origin/main HEAD
queue() { bash "$ROOT/scripts/himmel-doctor.sh" --only C138 --no-color --root "$W/queue" 2>&1; }
contains "6 RED control: GitHub does not answer, the commit's own time counts" "$(queue)" "FAIL C138-himmel-index-freshness: qmd index is 70m behind"
echo "echo $((NOW - 300))" > "$W/landed-gh"
contains "6 a commit that waited in the queue counts from its merge" "$(queue)" "OK   C138-himmel-index-freshness: qmd index is 5m behind"
rm "$W/landed-gh"
printf '%s\n' 0000000000000000000000000000000000000000 > "$PMR_STATE/qmd_head_sha"
contains "6 a watermark sha this checkout cannot resolve is INFO, not a fabricated lag" "$(doctor C138)" "INFO C138-himmel-index-freshness: qmd watermark"
rm -f "$PMR_STATE/qmd_head_sha"
printf '3\n' > "$PMR_STATE/keyword.fails"
contains "6 RED control: 3 failures before any head watermark exists must FAIL" "$(doctor C138)" "FAIL C138-himmel-index-freshness: qmd refresh failed 3 times"
printf '2\n' > "$PMR_STATE/keyword.fails"
lacks "6 two failures do not FAIL" "$(doctor C138)" "refresh failed"
rm -f "$PMR_STATE/keyword.fails"

contains "8 a computer without the nightly code scan is quiet" "$(doctor C159)" "OK   C159-night-code-scan: the nightly code scan is not switched on here"
mkdir -p "$HOME/.claude/snyk-scan-cadence"
printf 'snyk-scan-cadence.sh run --repo x --nightly 1\n' > "$HOME/.claude/snyk-scan-cadence/snyk-scan-cadence.sh"
job snyk-scan "$(hours 5)" "$(hours 5)" 0 ok
contains "8 a code scan of this night is OK" "$(doctor C159)" "OK   C159-night-code-scan: the last code scan finished or was switched on 5h ago"
job snyk-scan "$(hours 5)" "$(hours 50)" 2 failed
contains "8 two nights without a finished code scan WARN" "$(doctor C159)" "WARN C159-night-code-scan: no code scan has finished for 50h"

unset HIMMEL_JOBS_DIR
job_status_write defdir 0 ok
contains "1 the jobs dir follows HIMMEL_STATE_DIR when HIMMEL_JOBS_DIR is unset" "$(find "$HIMMEL_STATE_DIR/jobs" -name "*.json" | sed 's#.*/##')" "defdir.json"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
