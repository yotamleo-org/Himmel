#!/usr/bin/env bash
# doctor-luna-checks.sh — sourced by himmel-doctor.sh: Luna job health, enrichment SLA and QMD freshness.

_luna_now() { printf '%s' "${HIMMEL_DOCTOR_NOW:-$(date +%s)}"; }
_luna_state_dir() { printf '%s' "${HIMMEL_STATE_DIR:-${HOME:-}/.himmel/state}"; }
_luna_jobs_dir() { printf '%s' "${HIMMEL_JOBS_DIR:-$(_luna_state_dir)/jobs}"; }
_luna_hours() { printf '%s' "$(( ($1) / 3600 ))h"; }

_luna_job_field() { jq -r --arg k "$2" '.[$k] // empty | tostring' "$1" 2>/dev/null; }

_luna_job_missing() {
    emit INFO "$1" "no jobs/$2.json yet — the runner has not been re-armed with job-status writes" "$3"
}

_luna_pipeline_dir() { printf '%s' "${PIPELINE_BAT_DIR:-${HOME:-}/.claude/pipeline-cadence}"; }

_luna_uncommented() {
    awk -v want="$1" '!/^[[:space:]]*#/ && index($0, want) { found = 1 } END { exit !found }'
}

_luna_pipeline_installed() {
    local f tag=''
    case "${1:-}" in pipeline-harvest) tag=Harvest ;; pipeline-synthesize) tag=Synthesize ;; esac
    case "${OSTYPE:-}" in linux*|Linux*|darwin*|Darwin*) ;; *) return 2 ;; esac
    if [ -n "${1:-}" ]; then
        [ ! -f "$(_luna_pipeline_dir)/$1.sh" ] || return 0
    else
        for f in "$(_luna_pipeline_dir)"/pipeline-*.sh; do [ ! -f "$f" ] || return 0; done
    fi
    _luna_cron_entry "${PIPELINE_CRONTAB:-crontab}" "HIMMEL-Pipeline-$tag"
}

_luna_cron_entry() {
    local tab rc
    tab=$(export LC_ALL=C; "$1" -l 2>&1); rc=$?
    case "$rc:$tab" in
        0:*) printf '%s\n' "$tab" | _luna_uncommented "$2"; rc=$?; [ "$rc" -le 1 ] || return 2; return "$rc" ;;
        1:*[Nn]o\ crontab*) return 1 ;;
        *) return 2 ;;
    esac
}

_luna_clip_installed() {
    case "${OSTYPE:-}" in linux*|Linux*|darwin*|Darwin*) ;; *) return 2 ;; esac
    [ ! -f "${CLIP_RELEVANCE_RUNNER_DIR:-${HOME:-}/.claude/clip-relevance-cadence}/clip-relevance-cadence.sh" ] || return 0
    _luna_cron_entry "${CLIP_RELEVANCE_CRONTAB:-crontab}" HIMMEL-ClipRelevance
}

luna_check_heartbeats() {
    local here=0 now job f rc status err ok_ts age why arm="bash $REPO_ROOT/scripts/luna/pipeline-cadence.sh arm"
    _luna_pipeline_installed || here=$?
    [ "$here" != 1 ] || { emit INFO C134-luna-job-heartbeats "not switched on here: no pipeline job is installed on this computer, so there is no real run on record" "$arm   # only if this computer should run the nightly jobs"; return; }
    command -v jq >/dev/null 2>&1 || { emit INFO C134-luna-job-heartbeats "jq missing — job status files not read"; return; }
    now=$(_luna_now)
    for job in pipeline-harvest pipeline-synthesize; do
        here=0; _luna_pipeline_installed "$job" || here=$?
        [ "$here" != 1 ] || { emit INFO C134-luna-job-heartbeats "$job is not switched on here: no runner and no crontab entry for it, so there is no real run on record" "bash $REPO_ROOT/scripts/luna/pipeline-cadence.sh status"; continue; }
        f="$(_luna_pipeline_dir)/$job.sh"
        if [ -f "$f" ] && { tr -d "\"'" < "$f" | _luna_uncommented "job-status.sh write $job "; [ $? = 1 ]; }; then
            emit FAIL C134-luna-job-heartbeats "$job is installed but its runner writes no status, so there is no real run on record" "$arm --force   # rewrites the runner with the status write"
            continue
        fi
        f="$(_luna_jobs_dir)/$job.json"
        if [ ! -f "$f" ]; then
            f="$(_luna_pipeline_dir)/$job.sh"
            if [ "$here" = 2 ]; then
                _luna_job_missing C134-luna-job-heartbeats "$job" "$arm   # regenerates the runner with the status write"
            elif age=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null) && [ $((now - age)) -lt $((36 * 3600)) ]; then  # gnu-ok: BSD stat -f is paired on the same line
                emit INFO C134-luna-job-heartbeats "$job is installed, no real run on record yet: armed $(_luna_hours $((now - age))) ago" "bash $REPO_ROOT/scripts/luna/pipeline-cadence.sh status"
            else
                emit FAIL C134-luna-job-heartbeats "$job is installed but has no run on record" "tail -n 40 ~/.claude/pipeline-cadence/$job.log"
            fi
            continue
        fi
        rc=$(_luna_job_field "$f" exit_code); status=$(_luna_job_field "$f" status)
        err=$(_luna_job_field "$f" error_code); ok_ts=$(_luna_job_field "$f" last_success_ts)
        case "$rc" in ''|*[!0-9]*) rc=1 ;; esac
        if [ "$rc" != 0 ]; then
            emit FAIL C134-luna-job-heartbeats "$job last run exited $rc (status ${status:-?}, error ${err:-none})" \
                "tail -n 40 ~/.claude/pipeline-cadence/$job.log   # then rerun ~/.claude/pipeline-cadence/$job.sh"
            continue
        fi
        why=""
        [ "$status:$err" != skipped:bank-at-threshold ] || why="; the last run was skipped because the model allowance was used up, the next run with allowance left does the work"
        case "$ok_ts" in ''|*[!0-9]*) emit WARN C134-luna-job-heartbeats "$job has no successful run on record (last status ${status:-?})$why" "tail -n 40 ~/.claude/pipeline-cadence/$job.log"; continue ;; esac
        age=$((now - ok_ts))
        if [ "$age" -gt $((36 * 3600)) ]; then
            emit FAIL C134-luna-job-heartbeats "$job last succeeded $(_luna_hours "$age") ago (limit 36h)$why" "tail -n 40 ~/.claude/pipeline-cadence/$job.log"
        elif [ "$age" -gt $((26 * 3600)) ]; then
            emit WARN C134-luna-job-heartbeats "$job last succeeded $(_luna_hours "$age") ago (limit 26h)$why" "tail -n 40 ~/.claude/pipeline-cadence/$job.log"
        else
            emit OK C134-luna-job-heartbeats "$job last succeeded $(_luna_hours "$age") ago"
        fi
    done
}

luna_check_night_code_scan() {
    local id=C159-night-code-scan runner="${HOME:-}/.claude/snyk-scan-cadence/snyk-scan-cadence.sh" f ok_ts since age
    grep -qs -- '--nightly' "$runner" || { emit OK "$id" "the nightly code scan is not switched on here"; return; }
    f="$(_luna_jobs_dir)/snyk-scan.json"
    ok_ts=$(_luna_job_field "$f" last_success_ts)
    since="${ok_ts:-$(date -r "$runner" +%s)}"
    age=$(($(_luna_now) - since))
    if [ "$age" -gt $((36 * 3600)) ]; then
        emit WARN "$id" "no code scan has finished for $(_luna_hours "$age") (limit 36h), so new findings are not known" "tail -n 40 ~/.claude/snyk-scan-cadence/snyk-scan-cadence.log"
    else
        emit OK "$id" "the last code scan finished or was switched on $(_luna_hours "$age") ago"
    fi
}

luna_check_clip_relevance() {
    command -v jq >/dev/null 2>&1 || { emit INFO C135-luna-clip-relevance "jq missing — job status file not read"; return; }
    local f now rc status err run_ts age fix here=0
    _luna_clip_installed || here=$?
    [ "$here" != 1 ] || { emit INFO C135-luna-clip-relevance "not switched on here: no runner and no crontab entry for clip-relevance" "bash $REPO_ROOT/scripts/luna/clip-relevance-cadence.sh status"; return; }
    f="$(_luna_jobs_dir)/clip-relevance.json"
    fix="bash $REPO_ROOT/scripts/statusline/usage-cache-producer.sh && bash $REPO_ROOT/scripts/lib/usage-preflight.sh   # refresh the usage bank cache, expect PROCEED; then run ~/.claude/clip-relevance-cadence/clip-relevance-cadence.sh"
    if [ ! -f "$f" ]; then
        _luna_job_missing C135-luna-clip-relevance clip-relevance "bash $REPO_ROOT/scripts/luna/clip-relevance-cadence.sh arm   # regenerates the runner with the status write"
        return
    fi
    now=$(_luna_now)
    rc=$(_luna_job_field "$f" exit_code); status=$(_luna_job_field "$f" status)
    err=$(_luna_job_field "$f" error_code); run_ts=$(_luna_job_field "$f" last_run_ts)
    case "$rc" in ''|*[!0-9]*) rc=1 ;; esac
    case "$run_ts" in ''|*[!0-9]*) run_ts=0 ;; esac
    if [ "$status" = BANK-STALE ] && [ "$err" = admitted ]; then
        emit FAIL C135-luna-clip-relevance "the clip-relevance run was admitted on a stale usage bank cache and has not finished" "tail -n 40 ~/.claude/clip-relevance-cadence/clip-relevance-cadence.log   # still running? else $fix"
    elif [ "$status" = BANK-STALE ]; then
        emit FAIL C135-luna-clip-relevance "the weekly clip-relevance run was skipped: status BANK-STALE (the usage bank cache is stale)" "$fix"
    elif [ "$rc" != 0 ]; then
        emit FAIL C135-luna-clip-relevance "the weekly clip-relevance run exited $rc (error ${err:-none})" "tail -n 40 ~/.claude/clip-relevance-cadence/clip-relevance-cadence.log"
    else
        age=$((now - run_ts))
        if [ "$age" -gt $((8 * 86400)) ]; then
            emit WARN C135-luna-clip-relevance "the weekly clip-relevance run is overdue: last run $((age / 86400))d ago (limit 8d)" "tail -n 40 ~/.claude/clip-relevance-cadence/clip-relevance-cadence.log"
        elif [ "$status" != ok ]; then
            emit WARN C135-luna-clip-relevance "the last clip-relevance run did not run its work: status $status" "$fix"
        else
            emit OK C135-luna-clip-relevance "last run $((age / 86400))d ago, status ok"
        fi
    fi
}

_luna_pending_scan() {
    local vault="$1"
    [ -d "$vault/Clippings" ] || return 0
    local cap="${HIMMEL_DOCTOR_ENRICH_MAX_FILES:-2000}" # read-sink-ok: a file-count cap, never a path
    grep -rlE --include='*.md' '^(pending_stages: *([^[ ]|\[ *[^] ]|$)|needs_thread: *true|x_media_pending: *true|evidence_pending: *true|ig_media_pending: *true|[a-z_]+: *slides-pending-digest)' "$vault/Clippings" 2>/dev/null \
        | head -n "$cap" \
        | while IFS= read -r f; do
            awk -v f="$f" '
                { sub(/\r$/, "") }
                NR == 1 { if ($0 != "---") exit; next }
                $0 == "---" { exit }
                /^enrichment_state: *degraded_terminal/ { dead = 1 }
                /^date_clipped: / { d = $2 }
                /^telegram_ts: / { gsub(/"/, "", $2); t = $2 }
                /^(needs_thread|x_media_pending|evidence_pending|ig_media_pending): *true/ { p = 1 }
                /^needs_thread: *true|^pending_stages:.*thread/ { th = 1 }
                /^(x|ig)_media_pending: *true|^pending_stages:.*media/ { me = 1 }
                /^[a-z_]+: *slides-pending-digest/ { p = 1; ev = 1 }
                /^media_enrichment_status: *"?(deferred|failed)/ { tried = 1 }
                /^pending_stages: *[^[ ]/ { p = 1 }
                /^pending_stages: *\[ *[^] ]/ { p = 1 }
                /^pending_stages: *$/ { inps = 1; next }
                /^pending_stages:/ { s = substr($0, 16); gsub(/media/, "", s); if (s ~ /[a-z]/) more = 1 }
                /^terminal_reason: *"?thread_unreadable/ { unread = 1 }
                /^evidence_pending: *true|^pending_stages:.*evidence/ { ev = 1 }
                inps && /^[ ]*- / { p = 1; if (/thread/) th = 1; if (/media/) me = 1; if (/evidence/) ev = 1; if (!/- *"?media"? *$/) more = 1; next }
                /^[^ ]/ { inps = 0 }
                END { if (dead && unread && (me || ev)) { dead = 0; th = 0 }
                      if (p && !dead) print f "\t" (th ? "t" : "") (me ? "m" : "") (me && tried && !th && !ev && !more ? "r" : "") "-\t" (t != "" ? t : d) }' "$f"
        done
}

_luna_pct95() { sort -n | awk '{ a[NR] = $1 } END { if (NR) { i = int(NR * 0.95 + 0.999999); if (i > NR) i = NR; print a[i] } else print 0 }'; }

luna_check_enrichment_sla() {
    local vault="${LUNA_VAULT_PATH:-${HOME:-}/Documents/luna}" now rows count=0 ages="" paths="" f kind stamp ts age oldest=0 oldest_kind="" threads=0 media=0 again=0 remedy queues p95 snap prev_paths cur_paths prev_drain drain_ts snap_new
    [ -d "$vault/Clippings" ] || { emit OK C136-luna-enrichment-sla "no vault Clippings directory at $vault — nothing to scan"; return; }
    _luna_pipeline_installed || [ $? != 1 ] || { emit INFO C136-luna-enrichment-sla "not switched on here: no pipeline job is installed on this computer, so this copy's queue is not drained here" "bash $REPO_ROOT/scripts/luna/pipeline-cadence.sh status"; return; }
    now=$(_luna_now)
    rows=$(_luna_pending_scan "$vault")
    while IFS=$'\t' read -r f kind stamp; do
        [ -n "$f" ] || continue
        case "$kind" in *r*) again=$((again + 1)); continue ;; esac
        ts=""
        case "$stamp" in
            '') ;;
            [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ts=$((10#$stamp)) ;;
            *) ts=$(date -d "$stamp" +%s 2>/dev/null || date -j -u -f %Y-%m-%dT%H:%M:%SZ "${stamp/.*Z/Z}" +%s 2>/dev/null || date -j -f "%Y-%m-%d %T" "${stamp%%T*} 00:00:00" +%s 2>/dev/null) ;;  # gnu-ok: BSD date -j is paired on the same line
        esac
        [ -n "$ts" ] || ts=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null) || ts=$now  # gnu-ok: BSD stat -f is paired on the same line
        age=$((now - ts)); [ "$age" -ge 0 ] || age=0
        count=$((count + 1)); ages="$ages$age"$'\n'; paths="$paths$f"$'\n'
        case "$kind" in *t*) threads=$((threads + 1)) ;; esac
        case "$kind" in *m*) media=$((media + 1)) ;; esac
        [ "$age" -le "$oldest" ] || { oldest=$age; oldest_kind=$kind; }
    done <<EOF_ROWS
$rows
EOF_ROWS
    p95=$(printf '%s' "$ages" | grep . | _luna_pct95)
    snap="$(_luna_state_dir)/luna-enrichment-sla.json"
    cur_paths=$(printf '%s' "$paths" | sort)
    prev_paths=$(jq -r '.paths[]?' "$snap" 2>/dev/null)
    prev_drain=$(jq -r '.last_drain_ts // empty' "$snap" 2>/dev/null)
    case "$prev_drain" in ''|*[!0-9]*) prev_drain=$now ;; esac
    drain_ts=$prev_drain
    [ -z "$prev_paths" ] || [ -z "$(comm -23 <(printf '%s\n' "$prev_paths") <(printf '%s\n' "$cur_paths"))" ] || drain_ts=$now
    [ "$count" -gt 0 ] || drain_ts=$now
    if mkdir -p "$(dirname "$snap")" 2>/dev/null; then
        # shellcheck source=prim.sh
        # shellcheck disable=SC1091
        . "$REPO_ROOT/scripts/lib/prim.sh" 2>/dev/null
        snap_new=$(printf '%s\n' "$cur_paths" | jq -c -R -s --argjson c "$count" --argjson d "$drain_ts" --argjson t "$now" '{count: $c, last_drain_ts: $d, checked_ts: $t, paths: (split("\n") | map(select(. != "")))}' 2>/dev/null) || snap_new=""
        [ -z "$snap_new" ] || printf '%s\n' "$snap_new" | atomic_write "$snap" 2>/dev/null || true
    fi
    queues="thread queue $threads, media queue $media"
    case "$oldest_kind" in
        *t*) remedy="node $(printf '%q' "$REPO_ROOT/marketplace/plugins/obsidian-triage/tools/x-thread-backfill.mjs") --vault $(printf '%q' "$vault") --needs-thread --apply --limit 40   # the thread queue is stuck" ;;
        *m*) remedy="bash ~/.claude/pipeline-cadence/pipeline-harvest.sh   # the media queue is stuck; log: ~/.claude/pipeline-cadence/pipeline-harvest.log" ;;
        *) remedy="bash $REPO_ROOT/scripts/luna/pipeline-cadence.sh status   # then run ~/.claude/pipeline-cadence/pipeline-harvest.sh" ;;
    esac
    if [ "$count" -gt 0 ] && [ "$oldest" -gt $((24 * 3600)) ]; then
        emit FAIL C136-luna-enrichment-sla "$count notes still enriching; the oldest has waited $(_luna_hours "$oldest") (limit 24h); $queues" "$remedy"
    elif [ "$count" -gt 0 ] && [ $((now - drain_ts)) -gt $((6 * 3600)) ]; then
        emit FAIL C136-luna-enrichment-sla "$count notes still enriching and none drained in $(_luna_hours $((now - drain_ts))) (limit 6h); $queues" "$remedy"
    elif [ "$p95" -gt $((6 * 3600)) ] || [ "$count" -gt 40 ]; then
        emit WARN C136-luna-enrichment-sla "$count notes still enriching; p95 wait $(_luna_hours "$p95") (limits 6h and 40 notes)" "tail -n 40 ~/.claude/pipeline-cadence/pipeline-harvest.log"
    else
        emit OK C136-luna-enrichment-sla "$count notes still enriching, p95 wait $(_luna_hours "$p95"); $again more wait for another try at their picture or video"
    fi
}

_luna_qmd_watermark_file() {
    local d f
    for d in "${LUNA_STATE_DIR:-}" "${XDG_STATE_HOME:-${HOME:-}/.local/state}/luna"; do
        [ -n "$d" ] || continue
        f="$d/qmd-luna-watermark.json"
        [ -f "$f" ] && { printf '%s' "$f"; return 0; }
    done
    return 1
}

_luna_unindexed_lag() {
    local vault="${LUNA_VAULT_PATH:-${HOME:-}/Documents/luna}" wts="$1" now="$2" oldest mtime=(-c %Y)
    [ "$(uname -s)" != Darwin ] || mtime=(-f %m)
    [ -d "$vault/Clippings" ] || return 1
    oldest=$(find "$vault/Clippings" -name '*.md' -exec stat "${mtime[@]}" {} + 2>/dev/null | awk -v w="$wts" '$1 > w && (!n || $1 < m) { m = $1; n = 1 } END { if (n) print m }')
    if [ -z "$oldest" ]; then printf '0'; else printf '%s' $((now - oldest)); fi
}

_luna_search_off() { [ -e "${QMD_DAEMON_OFF_FLAG:-${HOME:-}/.himmel/state/qmd-daemon.off}" ]; } # t13b-ok: reads the operator's off flag, starts nothing

luna_check_qmd_freshness() {
    local wm lag backlog now wts
    if _luna_search_off; then emit INFO C137-luna-qmd-freshness "the notes search is switched off on purpose, so its index is not judged"; return; fi
    wm=$(_luna_qmd_watermark_file) || { emit OK C137-luna-qmd-freshness "not yet armed: no qmd-luna-watermark.json"; return; }
    command -v jq >/dev/null 2>&1 || { emit INFO C137-luna-qmd-freshness "jq missing — watermark not read"; return; }
    wts=$(jq -r '.watermark_ts // empty' "$wm" 2>/dev/null)
    [ -z "$wts" ] || wts=$(date -d "$wts" +%s 2>/dev/null || date -j -u -f %Y-%m-%dT%H:%M:%SZ "$wts" +%s 2>/dev/null) || wts=""  # gnu-ok: BSD date -j is paired on the same line
    [ -n "$wts" ] || { emit WARN C137-luna-qmd-freshness "qmd-luna-watermark.json has no readable watermark_ts" "cat $wm"; return; }
    now=$(_luna_now)
    lag=$(_luna_unindexed_lag "$wts" "$now") || lag=0
    [ "$lag" -ge 0 ] || lag=0
    backlog=$(jq -r '.tier2_backlog // 0' "$wm" 2>/dev/null); case "$backlog" in ''|*[!0-9]*) backlog=0 ;; esac
    if [ "$lag" -gt 7200 ] || [ "$backlog" -gt 3000 ]; then
        emit FAIL C137-luna-qmd-freshness "luna search index lag $((lag / 60))m, tier-2 backlog $backlog (limits 2h and 3000)" "bash $REPO_ROOT/scripts/luna/qmd-reindex.sh"
    elif [ "$lag" -gt 900 ] || [ "$backlog" -gt 500 ]; then
        emit WARN C137-luna-qmd-freshness "luna search index lag $((lag / 60))m, tier-2 backlog $backlog (limits 15m and 500)" "bash $REPO_ROOT/scripts/luna/qmd-reindex.sh"
    else
        emit OK C137-luna-qmd-freshness "luna search index lag $((lag / 60))m, tier-2 backlog $backlog"
    fi
}

_luna_head_lag() {
    local sha="$1" first
    git -C "$REPO_ROOT" rev-parse -q --verify "origin/main" >/dev/null 2>&1 || return 1
    git -C "$REPO_ROOT" rev-parse -q --verify "$sha^{commit}" >/dev/null 2>&1 || return 1
    [ "$(git -C "$REPO_ROOT" rev-parse "origin/main")" != "$(git -C "$REPO_ROOT" rev-parse -q --verify "$sha^{commit}" 2>/dev/null)" ] || { printf '0'; return 0; }
    first=$(git -C "$REPO_ROOT" log --reverse --format=%H "$sha..origin/main" 2>/dev/null | head -n 1)
    first=$(bash "$SELF_DIR/lib/landed-at.sh" "$REPO_ROOT" "${first:-origin/main}" $(($(_luna_now) - 900))) || return 1
    printf '%s' $(( $(_luna_now) - first ))
}

luna_check_index_freshness() {
    local pmr fails sha lag remedy="bash $REPO_ROOT/scripts/luna/post-merge-cadence.sh status   # shows the refresh tick and its log"
    if _luna_search_off; then emit INFO C138-himmel-index-freshness "the notes search is switched off on purpose, so its index is not judged"; return 0; fi
    pmr="${PMR_STATE:-${HOME:-}/.himmel/state/post-merge-refresh}"
    fails=$(head -n 1 "$pmr/keyword.fails" 2>/dev/null | tr -d ' \t\r\n')
    case "$fails" in ''|*[!0-9]*) fails=0 ;; esac
    if [ "$fails" -ge 3 ]; then
        emit FAIL C138-himmel-index-freshness "qmd refresh failed $fails times in a row" "$remedy"
        return 0
    fi
    [ -f "$pmr/qmd_head_sha" ] || { emit OK C138-himmel-index-freshness "not yet armed: no qmd_head_sha watermark"; return 0; }
    sha=$(head -n 1 "$pmr/qmd_head_sha" 2>/dev/null | tr -d ' \t\r\n')
    if ! lag=$(_luna_head_lag "$sha"); then emit INFO C138-himmel-index-freshness "qmd watermark ${sha:-empty} not comparable with origin/main"; return 0; fi
    if [ "$lag" -gt 0 ] && [ "$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null)" = "$sha" ]; then
        remedy="bash $REPO_ROOT/scripts/observability/station-state-pulse.sh status   # the index has all of $REPO_ROOT, the folder itself is behind: the line station_follow says why it was not moved"
    fi
    if [ "$lag" -gt 3600 ]; then
        emit FAIL C138-himmel-index-freshness "qmd index is $((lag / 60))m behind origin/main (limit 60m)" "$remedy"
    elif [ "$lag" -gt 1800 ]; then
        emit WARN C138-himmel-index-freshness "qmd index is $((lag / 60))m behind origin/main (limit 30m: the folder moves every 15m, the index follows up to 5m later)" "$remedy"
    else
        emit OK C138-himmel-index-freshness "qmd index is $((lag / 60))m behind origin/main"
    fi
}
