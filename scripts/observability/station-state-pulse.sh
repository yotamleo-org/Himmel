#!/usr/bin/env bash
set -uo pipefail

TASK_NAME="HIMMEL-StatePulse"
UNIT_BASE="himmel-station-pulse"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${PULSE_STATE_DIR:-${HOME:-}/.himmel/state}"
STATION_STATE="${SS_STATE:-$STATE_DIR/station-sync.state}"
HEALTH_DIR="${PULSE_HEALTH_DIR:-${SS_HEALTH_DIR:-$STATE_DIR/health}}"
CHIEF_TARGET="${PULSE_CHIEF_TARGET:-$STATE_DIR/cp/chief-target.json}"
UNIT_DIR="${PULSE_UNIT_DIR:-${HOME:-}/.config/systemd/user}"
SC="${PULSE_SYSTEMCTL:-systemctl}"
CRONTAB_BIN="${PULSE_CRONTAB:-crontab}"
TO="${PULSE_TIMEOUT:-timeout}"
ALERT="${PULSE_ALERT:-$HERE/../luna/cadence-alert.sh}"
LOG="$STATE_DIR/state-pulse.log"
RETRY_HELD_SECONDS=2700
STEPS="node_health station_follow station_sync station_heal jira_copy owe_spool usage chief_load board_json branch_list unsigned_designs ticket_drift ticket_use"
DAILY_DIR="$STATE_DIR/daily"
RUN_LIMIT="${PULSE_RUN_LIMIT:-2950}"
PATH_RE='^/[A-Za-z0-9._/@+-]+$'

# shellcheck source=../lib/state-health.sh
. "$HERE/../lib/state-health.sh" || exit 2
# shellcheck source=../lib/redact.sh
. "$HERE/../lib/redact.sh" || exit 2
# shellcheck source=../lib/flock.sh
. "$HERE/../lib/flock.sh" || exit 2
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$HERE/../lib/crontab-locked-rmw.sh" || exit 2
# shellcheck source=../lib/resolve-bun.sh
. "$HERE/../lib/resolve-bun.sh" || exit 2
# shellcheck source=../lib/canon-path.sh
. "$HERE/../lib/canon-path.sh" || exit 2
# shellcheck source=../lib/update-channel.sh
. "$HERE/../lib/update-channel.sh" || exit 2
# shellcheck source=../cadence-cron.sh
. "$HERE/../cadence-cron.sh" || exit 2

SELF_ROOT="$(canon_path "$HERE/../..")" || exit 2

resolve_primary() {
    local common
    if [ -n "${PULSE_REPO:-}" ]; then
        [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] || { echo "station-state-pulse: PULSE_REPO is honoured only under HIMMEL_TEST_FIXTURE=1" >&2; return 1; }
        printf '%s' "$PULSE_REPO"; return 0
    fi
    common="$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

newest_chief_doc() {
    local doc best="" best_m=-1 m
    [ -r "$CHIEF_TARGET" ] || return 0
    while IFS= read -r doc; do
        [ -f "$doc" ] || continue
        m="$(stat -c %Y "$doc" 2>/dev/null || stat -f %m "$doc" 2>/dev/null)" || continue # gnu-ok: the BSD stat -f is the fallback
        if [ "$m" -gt "$best_m" ]; then best="$doc"; best_m="$m"; fi
    done < <(jq -r '(.chiefs // {}) | to_entries[] | select(.value.state == "active") | .value.doc // empty' "$CHIEF_TARGET" 2>/dev/null)
    printf '%s' "$best"
}

FAILED=""
LOCKED=0

alert_fail() {
    local rc
    CADENCE_ALERT_SEVERITY=CRITICAL CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 bash "$ALERT" fail station-pulse "$1" "$LOG"; rc=$?
    [ "$rc" -eq 0 ] || echo "station-state-pulse: the alert call failed rc=$rc, the failure above was not delivered" >&2
    return 0
}

alert_clear() {
    local rc
    bash "$ALERT" clear station-pulse >/dev/null; rc=$?
    [ "$rc" -eq 0 ] || echo "station-state-pulse: the alert clear failed rc=$rc, an earlier alert may still be showing" >&2
    return 0
}

write_cursor() { printf '%s\n' "$1" | atomic_write "$STATE_DIR/state-pulse-head"; }

cursor_fail() {
    step_done station_sync 1 "cannot write $STATE_DIR/state-pulse-head"
    FAILED="$FAILED (state-pulse-head unwritable)"
}

step_done() {
    local id="$1" rc="$2" note="$3"
    [ "$rc" -eq 0 ] || FAILED="${FAILED:+$FAILED; }$id rc=$rc"
    state_health_record "$HEALTH_DIR" "$id" "$rc" "$note" || FAILED="${FAILED:+$FAILED; }$id health-record-unwritable"
    return 0
}

step_run() {
    local id="$1" secs="$2" out rc
    shift 2
    out="$("$TO" "$secs" "$@" 2>&1 </dev/null)"; rc=$?
    { printf '== %s %s rc=%s\n' "$(date -u +%FT%TZ)" "$id" "$rc"; printf '%s\n' "$out" | tail -n 40; } >> "$LOG" 2>/dev/null
    step_done "$id" "$rc" "$(printf '%s' "$out" | tail -n 5)"
}

step_skip() { step_done "$1" 0 "skipped:$2"; }

step_no_doc() { state_health_skip "$HEALTH_DIR" "$1" "" "no-chief-doc" || FAILED="${FAILED:+$FAILED; }$1 skip-unwritable"; }

step_node() {
    local repo="$1" pkg="$1/package.json" why="" out rc
    if [ -e "$pkg" ]; then
        if [ ! -s "$pkg" ]; then why="$pkg is empty, delete or restore it"
        elif ! jq -e . "$pkg" >/dev/null 2>&1; then why="$pkg is not valid JSON, delete or restore it"
        fi
    fi
    out="$("$TO" 30 node --check "$repo/scripts/hooks/run-hook-with-bash.js" 2>&1 </dev/null)"; rc=$?
    if [ "$rc" -ne 0 ] && [ -z "$why" ]; then
        case "$out" in
            *ERR_INVALID_PACKAGE_CONFIG*) why="node fails in $repo with ERR_INVALID_PACKAGE_CONFIG" ;;
            *) why="the node smoke run in $repo failed rc=$rc" ;;
        esac
    fi
    if [ -z "$why" ]; then step_done node_health 0 ok; return 0; fi
    printf '== %s node_health rc=%s %s\n%s\n' "$(date -u +%FT%TZ)" "$rc" "$why" "$(printf '%s' "$out" | tail -n 40)" >> "$LOG" 2>/dev/null
    step_done node_health 1 "$why"
    FAILED="$FAILED: primary node is broken, $why"
    alert_fail "$FAILED"
}

healable_count() {
    case "$1" in BEHIND:*) printf '%s\n' "${1#BEHIND:}" | tr ',' '\n' | grep -v '_stale$' | grep -Ec '^(plugins|jira_cli|qmd_fork)$' ;; *) echo 0 ;; esac # t13b-ok: bypass_daemon is a component name matched as text, nothing is started
}

station_setting() {
    local key="$1" cfg="${HOME:-}/.himmel/config.json" v
    [ -e "$cfg" ] || [ -L "$cfg" ] || { echo on; return 0; }
    v="$(jq -r --arg k "$key" 'if type != "object" then "bad" elif has("station") | not then "on" elif (.station | type) != "object" then "bad" elif .station | has($k) | not then "on" elif .station[$k] == "on" or .station[$k] == "off" then .station[$k] else "bad" end' "$cfg" 2>/dev/null)" || v=""
    case "$v" in
        on) echo on ;;
        off) echo off ;;
        bad) echo "station.$key is not on or off" ;;
        *) echo "config.json cannot be read" ;;
    esac
}

heal_setting() { station_setting heal; }

follow_reason() {
    local repo="$1" head="$2" v
    v="$(station_setting follow)"
    case "$v" in on) ;; off) echo "station.follow is off"; return 0 ;; *) echo "$v"; return 0 ;; esac
    v="$(_resolve_update_channel 2>&1)" || { echo "the update channel cannot be read"; return 0; }
    [ -z "$v" ] || { echo "this computer follows the $v releases"; return 0; }
    v="$("${PULSE_GIT:-git}" -C "$repo" symbolic-ref -q --short HEAD)" || v="no branch"
    [ "$v" = main ] || { echo "the folder is on $v, not on main"; return 0; }
    v="$("${PULSE_GIT:-git}" -C "$repo" status --porcelain --untracked-files=no 2>&1)" || { echo "git status failed"; return 0; }
    [ -z "$v" ] || { echo "the folder has changes that are not committed"; return 0; }
    "${PULSE_GIT:-git}" -C "$repo" merge-base --is-ancestor HEAD "$head" || { echo "main has commits of its own"; return 0; }
    "${PULSE_GIT:-git}" -C "$repo" diff --quiet HEAD "$head" -- scripts/himmel/runtime.pointer || echo "this version brings another Go program, run: bash scripts/himmel-update.sh"
}

step_follow() {
    local repo="$1" head="$2" from why out rc
    MOVED_FROM=""
    if "${PULSE_GIT:-git}" -C "$repo" merge-base --is-ancestor "$head" HEAD; then step_skip station_follow "up to date"; return 0; fi
    why="$(follow_reason "$repo" "$head")"
    if [ -n "$why" ]; then
        printf '== %s station_follow skipped: %s\n' "$(date -u +%FT%TZ)" "$why" >> "$LOG" 2>/dev/null
        step_skip station_follow "$why"
        return 0
    fi
    from="$("${PULSE_GIT:-git}" -C "$repo" rev-parse HEAD)" || { step_done station_follow 1 "HEAD not readable"; return 0; }
    out="$("${PULSE_GIT:-git}" -C "$repo" merge -q --ff-only "$head" 2>&1 </dev/null)"; rc=$?
    printf '== %s station_follow rc=%s %s..%s\n%s\n' "$(date -u +%FT%TZ)" "$rc" "$from" "$head" "$out" >> "$LOG" 2>/dev/null
    [ "$rc" -eq 0 ] || ! "${PULSE_GIT:-git}" -C "$repo" merge-base --is-ancestor "$head" HEAD || rc=0
    [ "$rc" -ne 0 ] || MOVED_FROM="$from"
    step_done station_follow "$rc" "$out"
}

heal_off() {
    local why="station.heal is off" since="$STATE_DIR/station-heal-off-since"
    [ "$1" = off ] || why="$1"
    if [ "$1" = off ] && [ ! -s "$since" ]; then
        date +%s | atomic_write "$since" || FAILED="${FAILED:+$FAILED; }station_heal since-unwritable"
    fi
    printf '== %s station_heal skipped: %s\n' "$(date -u +%FT%TZ)" "$why" >> "$LOG" 2>/dev/null
    state_health_skip "$HEALTH_DIR" station_heal "" "$why" || FAILED="${FAILED:+$FAILED; }station_heal skip-unwritable"
}

heal_refresh() {
    local cur
    [ "$(heal_setting)" = on ] || return 0
    case "$FAILED" in *"station_heal rc="*) return 0 ;; esac
    grep -Eq '"last_rc":[1-9]' "$HEALTH_DIR/station_heal.json" 2>/dev/null || return 0
    cur="$(cat "$STATION_STATE" 2>/dev/null)"
    case "$cur" in *pending*|*unverified*|*-failed*) return 0 ;; ok|BEHIND:*) ;; *) return 0 ;; esac
    [ "$(healable_count "$cur")" -eq 0 ] || return 0
    step_done station_heal 0 "cleared: no marker left to heal"
}

behind_reason() {
    local why=""
    case "$1" in
        *pending*|*config_ui-waiting*) ;;
        BEHIND:*) why="$(printf '%s\n' "${1#BEHIND:}" | tr ',' '\n' | grep -v '_stale$' | paste -sd, -)" ;;
    esac
    [ -z "$why" ] || printf '%s%s\n' "$why" "${2:+ chief $2}"
}

retry_held() {
    local ts n why
    [ -n "$1" ] || return 1
    read -r ts n why 2>/dev/null < "$STATE_DIR/state-pulse-retry" || return 1
    case "$ts$n" in ''|*[!0-9]*) return 1 ;; esac
    [ "$why" = "$1" ] && [ "$n" -ge 2 ] && [ $(($(date +%s) - 10#$ts)) -lt "$RETRY_HELD_SECONDS" ]
}

retry_note() {
    local ts n why new
    new="$(behind_reason "$(cat "$STATION_STATE" 2>/dev/null)" "$1")"
    if [ -z "$new" ]; then rm -f "$STATE_DIR/state-pulse-retry"; return 0; fi
    read -r ts n why 2>/dev/null < "$STATE_DIR/state-pulse-retry" || { n=0; why=""; }
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    [ "$why" = "$new" ] || n=0
    [ "$why" != "$new" ] || [ "${2:-0}" -eq 0 ] || return 0
    printf '%s %s %s\n' "$(date +%s)" "$((10#$n + 1))" "$new" | atomic_write "$STATE_DIR/state-pulse-retry"
}

step_station() {
    local repo="$1" bucket="$2" stem="$3" head rec statefile cur out rc sync filelist behind heal held=0 tried=0
    local chief="${bucket:+$bucket/$stem}"
    statefile="$STATION_STATE"
    sync=(bash "$repo/scripts/handover/station-sync.sh")
    [ -z "${PULSE_SYNC:-}" ] || sync=("$PULSE_SYNC")
    "$TO" 120 "${PULSE_GIT:-git}" -C "$repo" fetch -q origin main </dev/null >>"$LOG" 2>&1; rc=$?
    if [ "$rc" -ne 0 ]; then step_done station_sync "$rc" "git fetch origin main failed"; return 0; fi
    head="$("${PULSE_GIT:-git}" -C "$repo" rev-parse origin/main 2>/dev/null)" || { step_done station_sync 1 "origin/main not readable"; return 0; }
    step_follow "$repo" "$head"
    cur="$(cat "$statefile" 2>/dev/null)"
    behind="$(healable_count "$cur")"
    heal="$(heal_setting)"
    [ "$heal" != on ] || rm -f "$STATE_DIR/station-heal-off-since"
    [ "$heal" = on ] || chief=""
    [ "$cur" != ok ] || rm -f "$STATE_DIR/state-pulse-retry"
    ! retry_held "$(behind_reason "$cur" "$chief")" || held=1
    if [ "$behind" -gt 0 ]; then
        if [ "$heal" != on ]; then
            heal_off "$heal"
        elif [ -z "$bucket" ]; then
            state_health_skip "$HEALTH_DIR" station_heal "" "no-chief-doc" || FAILED="${FAILED:+$FAILED; }station_heal skip-unwritable"
        elif [ "$held" -eq 0 ]; then
            step_run station_heal 900 "${sync[@]}" --heal --bucket "$bucket" --chief "$stem"
            tried=1
        fi
        cur="$(cat "$statefile" 2>/dev/null)"
    fi
    rec="$(cat "$STATE_DIR/state-pulse-head" 2>/dev/null)"
    if [ -n "$MOVED_FROM" ] && { [ -z "$rec" ] || "${PULSE_GIT:-git}" -C "$repo" merge-base --is-ancestor "$MOVED_FROM" "$rec"; }; then rec="$MOVED_FROM"; fi
    if [ -z "$rec" ]; then
        write_cursor "$head" || { cursor_fail; return 0; }
        step_skip station_sync "baseline"
        return 0
    fi
    filelist="$STATE_DIR/state-pulse-files.txt"
    if [ "$rec" = "$head" ]; then
        case "$cur" in
            BEHIND:*)
                if [ "$held" -eq 1 ]; then step_skip station_sync "behind-unchanged-retry-later"; return 0; fi
                : > "$filelist" || { step_done station_sync 1 "cannot write $filelist"; return 0; }
                step_run station_sync 900 "${sync[@]}" --files "$filelist"
                rm -f "$filelist"
                tried=1
                ;;
            *) step_skip station_sync "origin-main-unchanged" ;;
        esac
        [ "$tried" -eq 0 ] || retry_note "$chief"
        return 0
    fi
    out="$("${PULSE_GIT:-git}" -C "$repo" diff --name-only "$rec..$head" 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ]; then step_done station_sync "$rc" "git diff $rec..$head failed: $out"; return 0; fi
    printf '%s\n' "$out" > "$filelist" || { step_done station_sync 1 "cannot write $filelist"; return 0; }
    step_run station_sync 900 "${sync[@]}" --files "$filelist"
    rm -f "$filelist"
    retry_note "$chief" "$held"
    case "$FAILED" in *"station_sync rc="*) ;; *) write_cursor "$head" || cursor_fail ;; esac
}

step_jira_copy() {
    local repo="$1" key dir jira out rc tmp
    jira=(node "$repo/scripts/jira/dist/index.js")
    [ -z "${PULSE_JIRA:-}" ] || jira=("$PULSE_JIRA")
    key="$(. "$repo/scripts/lib/jira-project.sh" >/dev/null 2>&1 && jira_project_key 2>/dev/null)" || key=""
    if [ -z "$key" ]; then step_done jira_copy 1 "cannot look up the project key with scripts/lib/jira-project.sh"; return 0; fi
    dir="$(. "$repo/scripts/lib/jira-project.sh" >/dev/null 2>&1 && jira_mirror_dir 2>/dev/null)" || dir=""
    if [ -z "$dir" ]; then step_done jira_copy 1 "cannot look up the copy folder with scripts/lib/jira-project.sh"; return 0; fi
    if [ ! -f "$dir/.cursor.json" ]; then step_skip jira_copy "no-copy"; return 0; fi
    if [ -z "${PULSE_JIRA:-}" ] && [ ! -f "$repo/scripts/jira/dist/index.js" ]; then
        state_health_skip "$HEALTH_DIR" jira_copy "" "no-jira-command" || FAILED="${FAILED:+$FAILED; }jira_copy skip-unwritable"
        return 0
    fi
    out="$(JIRA_PROJECT_KEY="$key" "$TO" 180 "${jira[@]}" mirror --root "$dir" 2>&1 </dev/null)"; rc=$?
    if [ "$rc" -eq 0 ]; then
        if tmp="$(mktemp "$dir.versions.tsv.XXXXXX")"; then
            out="$(JIRA_PROJECT_KEY="$key" "$TO" 60 "${jira[@]}" versions 2>&1 >"$tmp" </dev/null)"; rc=$?
            if [ "$rc" -ne 0 ]; then out="versions: $out"
            elif [ ! -s "$tmp" ]; then rc=1; out="versions answered nothing, the old list is kept"
            elif ! mv -f "$tmp" "$dir.versions.tsv"; then rc=1; out="cannot replace $dir.versions.tsv" # prim-ok: a rename inside one directory, so a reader sees the old or the new list
            fi
            rm -f "$tmp"
        else
            rc=1; out="cannot write beside $dir"
        fi
    fi
    { printf '== %s jira_copy rc=%s\n' "$(date -u +%FT%TZ)" "$rc"; printf '%s\n' "$out" | tail -n 40; } >> "$LOG" 2>/dev/null
    step_done jira_copy "$rc" "$(printf '%s' "$out" | tail -n 5)"
}

step_spool() {
    local repo="$1" bucket="$2" stem="$3" key root owed rc=0 out
    owed=(python3 -I "$repo/scripts/handover/chief-kit/owed-events.py")
    [ -z "${PULSE_OWED:-}" ] || owed=("$PULSE_OWED")
    if [ -z "$bucket" ]; then step_no_doc owe_spool; return 0; fi
    key="$(. "$repo/scripts/lib/jira-project.sh" >/dev/null 2>&1 && jira_project_key 2>/dev/null)" || key=""
    if [ -z "$key" ]; then step_done owe_spool 1 "cannot look up the project key with scripts/lib/jira-project.sh"; return 0; fi
    root="$(cd "$repo" 2>/dev/null && { . scripts/lib/load-dotenv.sh && load_dotenv --root "$PWD" HANDOVER_DIR && . scripts/lib/handover-path.sh && handover_root; } 2>/dev/null)" || root=""
    if [ -z "$root" ]; then step_done owe_spool 1 "cannot look up the handover folder with scripts/lib/handover-path.sh"; return 0; fi
    case "$(canon_path "$bucket")/" in
        "$(canon_path "$root")"/*) ;;
        *) step_done owe_spool 1 "the chief folder $bucket is not inside the handover folder $root"; return 0 ;;
    esac
    out="$(PROOF_WAKE_BUDGET=40 "$TO" 120 "${owed[@]}" --bucket "$bucket" --now "$(date +%s)" --stale-seconds "${OWED_STALE_SECS:-14400}" \
        --spool "$STATE_DIR/owe-spool.jsonl" --project "$key" --chief "$stem" --handover-root "$root" --repo "$repo" 2>&1 <<<"[]")"; rc=$?
    if [ "$rc" -ne 0 ]; then
        printf '== %s owe_spool owed-events rc=%s\n%s\n' "$(date -u +%FT%TZ)" "$rc" "$(printf '%s' "$out" | tail -n 40)" >> "$LOG" 2>/dev/null
        step_done owe_spool "$rc" "owed-events: $(printf '%s' "$out" | tail -n 3)"
        return 0
    fi
    step_done owe_spool 0 ok
}

usage_alert() {
    local store="$1" rc="$2" err="$3" n=0 stale="" now mt lw yday
    local diag="${SS_USAGE_DIAG_DIR:-$store}"
    now="${SS_USAGE_NOW:-$(date +%s)}"
    if [ "${4:-}" != 0 ] && [ -f "$diag/sync-failures" ]; then
        n="$(cat "$diag/sync-failures" 2>/dev/null)" || n=0 # swallow-ok: an unreadable counter restarts at one
    fi
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    if [ "$rc" = 0 ]; then
        n=0
        rm -f "$diag/sync-failures" "$diag/last-failure.txt"
    elif [ "$rc" != skipped ]; then
        mkdir -p "$diag" || echo "WARN usage_store diagnostics dir not writable" >&2
        n=$((n + 1))
        printf '%s\n' "$n" > "$diag/sync-failures"
        { printf 'ts=%s rc=%s\n' "$now" "$rc"
          printf '%s' "$err" | tr -c 'A-Za-z0-9 ._:=/\n-' ' ' | tail -c 600
        } > "$diag/last-failure.txt" 2>/dev/null
    fi
    mt="$(_sh_mtime "$store/records.jsonl")"
    if [ -n "$mt" ] && [ $((now - mt)) -gt 86400 ]; then stale="records_age=$((now - mt))s"; fi
    if [ -f "$store/build-checkpoint.json" ]; then
        lw="$(jq -r '.last_window // empty' "$store/build-checkpoint.json" 2>/dev/null)" || lw="" # swallow-ok: an unreadable checkpoint is judged by records age alone
        yday="$(date -u -d "@$((now - 86400))" +%F 2>/dev/null || date -u -r "$((now - 86400))" +%F)" # gnu-ok: BSD date -r is the fallback; swallow-ok: GNU date failing selects the BSD form
        case "$lw" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) if [ "$lw" \< "$yday" ]; then stale="${stale:+$stale,}last_window=$lw"; fi ;; esac
    fi
    [ "$n" -ge 2 ] || [ -n "$stale" ] || return 0
    if [ "$rc" = skipped ]; then rc="${4:-unknown}"; fi
    local message="ALERT usage_store stale=${stale:-no} consecutive_failures=$n last_rc=${rc:-unknown} diag=$diag/last-failure.txt"
    echo "$message" >&2
    echo "$message" >> "$LOG"
}

usage_health() {
    state_health_eval "${SS_STATE_HEALTH_REGISTRY:-$HERE/../lib/state-health-registry.tsv}" "$HEALTH_DIR" |
        awk '$2 == "usage" {print "HEALTH", $0}'
}

refresh_usage_state() (
    local state="$STATION_STATE" cur health rest
    [ -f "$state" ] || return 0
    # prim-ok: recheck the current health and state together under the station writer lock
    exec 9>"$state.lock" || return 1
    # prim-ok: never hold the station lock during the count
    himmel_flock -w 10 9 || return 0
    cur="$(cat "$state")" || return 1
    case "$cur" in
        BEHIND:pending*) return 0 ;;
        ok) rest="" ;;
        BEHIND:*) rest=",${cur#BEHIND:},"; rest="${rest/,usage_stale,/,}"; rest="${rest#,}"; rest="${rest%,}" ;;
        *) return 0 ;;
    esac
    health="$(usage_health)" || return 0
    case "$health" in *"HEALTH CRITICAL usage "*) rest="${rest:+$rest,}usage_stale" ;; esac
    if [ -n "$rest" ]; then rest="BEHIND:$rest"; else rest=ok; fi
    [ "$rest" = "$cur" ] || printf '%s\n' "$rest" | atomic_write "$state"
)

step_usage() {
    local repo="$1" store usage last="" previous="" now err="" rc=skipped
    usage=(bash "$repo/scripts/usage/usage-compute.sh")
    [ -z "${PULSE_USAGE:-}" ] || usage=("$PULSE_USAGE")
    store="${HIMMEL_USAGE_STORE:-$STATE_DIR/usage}"
    now="$(date +%s)"
    if [ -r "$HEALTH_DIR/usage.json" ]; then
        last="$(_sh_num "$HEALTH_DIR/usage.json" last_ok_ts)"
        previous="$(_sh_num "$HEALTH_DIR/usage.json" last_rc)"
    fi
    if [ "${last:-0}" -le $((now - 3000)) ] || [ "${last:-0}" -gt "$now" ]; then
        if [ -d "$store/.lock" ]; then
            printf 'SKIP usage_compute store-locked\n' >> "$LOG"
            state_health_skip "$HEALTH_DIR" usage "" "store-locked" || FAILED="${FAILED:+$FAILED; }usage skip-unwritable"
        else
            err="$(cd "$repo" && "$TO" 180 nice -n 10 "${usage[@]}" --budget-seconds 90 2>&1 >/dev/null </dev/null)"; rc=$?
            err="$(redact "$err" | tail -c 600)"
            printf '== %s usage rc=%s\n%s\n' "$(date -u +%FT%TZ)" "$rc" "$err" >> "$LOG"
            step_done usage "$rc" "$err"
        fi
    fi
    usage_alert "$store" "$rc" "$err" "$previous"
    usage_health >&2
    refresh_usage_state || FAILED="${FAILED:+$FAILED; }usage state refresh failed"
}

step_ticket_use() {
    local repo="$1" secs=60 use bun
    if [ $((SECONDS + secs)) -gt "$RUN_LIMIT" ]; then step_skip ticket_use "too-little-time"; return 0; fi
    use=("${PULSE_TICKET_USE:-}")
    if [ -z "${use[0]}" ]; then
        if ! bun="$(resolve_bun)"; then step_skip ticket_use "no-bun"; return 0; fi
        use=("$bun" run "$repo/scripts/config-ui/ticket-estimate.ts")
    fi
    step_run ticket_use "$secs" env HIMMEL_USAGE_STORE="${HIMMEL_USAGE_STORE:-$STATE_DIR/usage}" nice -n 10 "${use[@]}" --budget-seconds 30
}

step_chief_load() {
    local repo="$1" bucket="$2" cl
    cl=(bash "$repo/scripts/handover/chief-load-row.sh")
    [ -z "${PULSE_CHIEF_LOAD:-}" ] || cl=("$PULSE_CHIEF_LOAD")
    if [ -z "$bucket" ]; then
        bucket="$STATE_DIR/chief-load"
        mkdir -p "$bucket" || { step_done chief_load 1 "cannot create $bucket"; return 0; }
    fi
    step_run chief_load 120 "${cl[@]}" --bucket "$bucket" --live-checkpoint
}

step_board() {
    local repo="$1" doc="$2" board out rc why="board too slow, not refreshed"
    board=(node "$repo/scripts/handover/chief-kit/board.mjs")
    [ -z "${PULSE_BOARD:-}" ] || board=("$PULSE_BOARD")
    board=(env TICK_NO_SCAN=1 "${board[@]}")
    if [ -z "$doc" ]; then step_no_doc board_json; return 0; fi
    out="$(TICK_DOCTOR_TTL_MIN=0 "$TO" 120 "${board[@]}" --doc "$doc" 2>&1 </dev/null)"; rc=$?
    { printf '== %s board_json rc=%s\n' "$(date -u +%FT%TZ)" "$rc"; printf '%s\n' "$out" | tail -n 40; } >> "$LOG" 2>/dev/null
    case "$rc" in
        3|124)
            printf '== %s board_json skipped: %s\n' "$(date -u +%FT%TZ)" "$why" >> "$LOG" 2>/dev/null
            state_health_skip "$HEALTH_DIR" board_json "" "$why" || FAILED="${FAILED:+$FAILED; }board_json skip-unwritable"
            ;;
        *) step_done board_json "$rc" "$(printf '%s' "$out" | tail -n 5)" ;;
    esac
}

step_branch_list() {
    local repo="$1" list
    list=(python3 "$repo/scripts/handover/branch-owners.py")
    [ -z "${PULSE_BRANCHES:-}" ] || list=("$PULSE_BRANCHES")
    step_run branch_list 60 "${list[@]}" collect --background --repo "$repo"
}

jira_copy_dir() { (. "$HERE/../lib/jira-project.sh" && cd "$1" && jira_mirror_dir 2>/dev/null); }

jira_copy_age() {
    local dir at
    dir="$(jira_copy_dir "$1")"
    at="$(jq -r '.lastSync | sub("\\.[0-9]+"; "") | fromdateiso8601' "$dir/.cursor.json" 2>/dev/null)"
    case "$at" in ''|*[!0-9]*) echo "Jira copy: age unknown" ;; *) echo "Jira copy: $((($(date +%s) - at) / 3600)) h old" ;; esac
}

daily_due() { DAILY_DAY="$(date -u +%F)"; [ "$(cat "$DAILY_DIR/$1.day" 2>/dev/null)" != "$DAILY_DAY" ]; }

daily_unknown() {
    printf '== %s %s unknown: %s\n' "$(date -u +%FT%TZ)" "$1" "$2" >> "$LOG" 2>/dev/null
    step_done "$1" 3 "unknown: $2"
    FAILED="$FAILED unknown"
}

daily_fits() {
    [ $((SECONDS + $2)) -gt "$RUN_LIMIT" ] || return 0
    daily_unknown "$1" "too little time is left in this run"
    return 1
}

daily_spend() {
    { mkdir -p "$DAILY_DIR" && printf '%s\n' "$DAILY_DAY" | atomic_write "$DAILY_DIR/$1.day"; } || FAILED="${FAILED:+$FAILED; }$1 day-unwritable"
}

daily_close() {
    step_done "$1" 0 "$2"
    daily_spend "$1"
}

daily_clean() {
    if [ -e "$DAILY_DIR/$1.txt" ]; then
        { "$TO" 30 bash "$ALERT" clear "$1" >/dev/null && rm -f "$DAILY_DIR/$1.txt"; } \
            || { step_done "$1" 1 "the old result could not be taken away"; return 0; }
    fi
    daily_close "$1" "ok, $2"
}

daily_finding() {
    local id="$1" owner="$2" what="$3" age="$4" rows="$5" names="$6" file="$DAILY_DIR/$1.txt" day="$DAILY_DAY"
    { mkdir -p "$DAILY_DIR" && printf '%s: %s\nowner: %s\n%s\n\n%s\n' "$day" "$what" "$owner" "$age" "$rows" | atomic_write "$file"; } \
        || { step_done "$id" 1 "cannot write $file"; return 0; }
    CADENCE_ALERT_KIND=cadence:station-pulse CADENCE_ALERT_EACH=1 CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 "$TO" 30 bash "$ALERT" fail "$id" "$what on $day" "$file" "$names" "$owner: act on the list ($age)" \
        || { step_done "$id" 1 "the finding was not delivered"; return 0; }
    daily_close "$id" "$what, owner: $owner, $age"
}

step_ticket_drift() {
    local repo="$1" id=ticket_drift secs=60 out rc age drift why=""
    drift=(bash "$repo/scripts/handover/chief-kit/ticket-work-check.sh" --repo "$repo")
    [ -z "${PULSE_DRIFT:-}" ] || drift=("$PULSE_DRIFT")
    daily_due "$id" || return 0
    if [ -z "${PULSE_DRIFT:-}" ]; then
        [ -f "${T3_USERDATA:-${T3CODE_HOME:-${HOME:-}/.t3}/userdata}/statev2.sqlite" ] || why=no-t3-store
        [ -f "$(jira_copy_dir "$repo")/.cursor.json" ] || why=no-copy
    fi
    if [ -n "$why" ]; then state_health_skip "$HEALTH_DIR" "$id" "" "$why" || FAILED="${FAILED:+$FAILED; }$id skip-unwritable"; return 0; fi
    daily_fits "$id" "$secs" || return 0
    out="$("$TO" "$secs" "${drift[@]}" 2>>"$LOG" </dev/null)"; rc=$?
    age="$(jira_copy_age "$repo")"
    if [ "$rc" -eq 0 ] && [ -z "$out" ]; then daily_clean "$id" "$age"; return 0; fi
    if [ "$rc" -ne 1 ] || [ -z "$out" ]; then daily_unknown "$id" "the ticket check did not finish, rc=$rc"; daily_spend "$id"; return 0; fi
    daily_finding "$id" "ticket list owner" "ticket states to correct: $(printf '%s\n' "$out" | grep -c .)" "$age" "$out" \
        "$(printf '%s\n' "$out" | awk 'NR <= 5 { printf "%s%s %s", (NR > 1 ? ", " : ""), $2, $1 } END { if (NR > 5) printf " and %d more", NR - 5 }')"
}

# shellcheck disable=SC2016
UNSIGNED_PLAN='
($rows | split("\n") | map(select(startswith("{")) | fromjson? | objects)) as $r
| (["C119-unsigned-ready", "C120-build-unsigned"] | map(. as $c
    | (if $fail != "" then [] else [$r[] | select(.id == $c)] end) as $mine
    | [$mine[] | select(.sev == "WARN" or .sev == "FAIL") | .msg] as $warn
    | [$mine[] | select(.sev == "INFO") | .msg] as $info
    | any($warn[]; contains("(spec-check NO-SPEC)") | not) as $odd
    | [$warn[] | select(contains("(spec-check NO-SPEC)")) | sub("^.*\\(spec-check NO-SPEC\\)[^:]*: "; "") | split("; ")[]] as $all
    | ([$all[] | capture("^\\+(?<n>[0-9]+) more$").n | tonumber] | add // 0) as $more
    | {c: $c, items: [$all[] | select(test("^\\+[0-9]+ more$") | not)], more: $more, rows: ($mine != []),
       unread: (if $fail != "" then $fail elif $mine == [] then "no \($c) row" elif $odd then "a row in an unknown shape" else $info | join("; ") end),
       keep: ($mine == [] or $odd or $more > 0 or any($info[]; contains("name no valid ticket key") | not))}
  )) as $checks
| ($old.threads[$tid] // {}) as $mine
| [$checks[] | . as $k | ($mine[$k.c] // {}) as $o
    | {c: .c, new: (.items - ($o.items // [])), over: ([.more - ($o.more // 0), 0] | max),
       unread: (if .unread != "" and .unread != ($o.unread // "") then .unread else "" end)}] as $say
| ([$say[] | (.new | length) + .over] | add) as $n
| ([$say[] | .c as $c
      | (.new[] | (capture("^(?<k>[^ ]+) \\((?<d>.*)\\)$") // {k: ., d: ""}) | if $c == "C120-build-unsigned" then "\(.k): in phase:build with no sign record" else "\(.k): \(.d)" end),
        (if .over > 0 then "\(.over) more the doctor does not name (\($c))" else empty end)]) as $lines
| [$say[] | select(.unread != "") | "Unsigned work could not be read (\(.c)): \(.unread)"] as $unread
| def pruned: . as $t | reduce $checks[] as $k ({}; ($t[$k.c] // {}) as $o | .[$k.c] = {
      items: (($o.items // []) as $i | if $k.keep then $i else $i - ($i - $k.items) end),
      more: (if $k.rows then [$o.more // 0, $k.more] | min else $o.more // 0 end),
      unread: (if $k.unread == "" then "" else $o.unread // "" end)});
  (reduce ($live[]) as $t ({}; if $old.threads[$t] then .[$t] = ($old.threads[$t] | pruned) else . end)) as $kept
| ($mine | pruned) as $base
| {msg: (if ($lines + $unread) == [] then "" else
      (if $n > 0 then ["Unsigned designs and builds you have not been told about: \($n)"] + $lines else [] end) + $unread
      + ["List them again: bash \($repo)/scripts/himmel-doctor.sh --only C119,C120"] | join("\n") end),
   unsent: {v: 1, threads: $kept},
   sent: {v: 1, threads: ($kept + {($tid): (reduce $checks[] as $k ({}; .[$k.c] = {
      items: ($base[$k.c].items + $k.items | unique),
      more: (if $k.rows then $k.more else $base[$k.c].more end),
      unread: $k.unread}))})}}'

step_unsigned() {
    local repo="$1" id=unsigned_designs told="$STATE_DIR/unsigned-told.json" doctor send rows rc fail="" tid="" live="[]" nwo t doc m best=-1 old plan msg key out send_rc=0 state
    doctor=(bash "$repo/scripts/himmel-doctor.sh")
    [ -z "${PULSE_DOCTOR:-}" ] || doctor=("$PULSE_DOCTOR")
    send=(bash "$repo/scripts/t3/t3-send.sh")
    [ -z "${PULSE_SEND:-}" ] || send=("$PULSE_SEND")
    nwo="$("${PULSE_GIT:-git}" -C "$repo" remote get-url origin 2>/dev/null | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##' | tr '[:upper:]' '[:lower:]')"
    while IFS=$'\t' read -r t doc; do
        m=0
        [ ! -f "$doc" ] || m="$(stat -c %Y "$doc" 2>/dev/null || stat -f %m "$doc" 2>/dev/null)" || m=0 # gnu-ok: the BSD stat -f is the fallback
        if [ "$m" -gt "$best" ]; then tid="$t"; best="$m"; fi
        live="$(jq -cn --argjson l "$live" --arg t "$t" '$l + [$t]')"
    done < <(jq -r --arg nwo "$nwo" '(.chiefs // {})[] | select(.state == "active" and .mode == "t3" and (.threadId // "") != "" and (.nwo // "" | ascii_downcase) == $nwo) | "\(.threadId)\t\(.doc // "")"' "$CHIEF_TARGET" 2>/dev/null)
    if [ -z "$tid" ]; then step_skip "$id" "no-t3-chief"; return 0; fi
    rows="$("$TO" 60 "${doctor[@]}" --only C119,C120 --json --no-color 2>>"$LOG" </dev/null)"; rc=$?
    case "$rc" in 0|1) rc=0 ;; *) fail="the doctor call failed rc=$rc" ;; esac
    { printf '== %s %s rc=%s\n' "$(date -u +%FT%TZ)" "$id" "$rc"; printf '%s\n' "$rows" | tail -n 40; } >> "$LOG" 2>/dev/null
    # swallow-ok: an absent or unreadable told file only tells the open ones once more
    old="$(jq -c 'select(.v == 1)' "$told" 2>/dev/null)" && [ -n "$old" ] || old='{"v":1,"threads":{}}'
    plan="$(jq -cn --arg rows "$rows" --arg fail "$fail" --arg tid "$tid" --arg repo "$repo" --argjson live "$live" --argjson old "$old" "$UNSIGNED_PLAN" 2>>"$LOG")" \
        || { step_done "$id" 1 "cannot judge the doctor output"; return 0; }
    msg="$(printf '%s' "$plan" | jq -r '.msg')"
    state=unsent
    if [ -n "$msg" ]; then
        key="pulse-unsigned-$(printf '%s\n%s' "$tid" "$msg" | cksum | tr ' ' '-')"
        out="$(printf '%s\n' "$msg" | "$TO" 30 "${send[@]}" --idempotency-key "$key" --refuse-settled "$tid" - 2>&1)"; send_rc=$?
        printf '== %s %s send rc=%s\n%s\n' "$(date -u +%FT%TZ)" "$id" "$send_rc" "$(printf '%s' "$out" | tail -n 5)" >> "$LOG" 2>/dev/null
        [ "$send_rc" -ne 0 ] || state=sent
    fi
    printf '%s' "$plan" | jq -c --arg s "$state" '.[$s]' | atomic_write "$told" || { step_done "$id" 1 "cannot write $told"; return 0; }
    if [ "$send_rc" -ne 0 ]; then step_done "$id" "$send_rc" "send failed: $(printf '%s' "$out" | tail -n 3)"; return 0; fi
    step_done "$id" "$rc" "${fail:-$state}"
}

step_coderabbit() {
    local repo="$1" id=coderabbit_look look out rc why="the run failed"
    look=(node "$repo/scripts/cr/coderabbit-green.mjs")
    [ -z "${PULSE_CODERABBIT:-}" ] || look=("$PULSE_CODERABBIT")
    out="$("$TO" 1200 "${look[@]}" 2>&1 </dev/null)"; rc=$?
    { printf '== %s %s rc=%s\n' "$(date -u +%FT%TZ)" "$id" "$rc"; printf '%s\n' "$out" | tail -n 40; } >> "$LOG" 2>/dev/null
    if [ "$rc" -eq 0 ]; then
        "$TO" 30 bash "$ALERT" clear coderabbit-look >/dev/null || echo "station-state-pulse: the alert coderabbit-look may still be showing" >&2
    else
        [ "$rc" -ne 3 ] || why="no look for a day"
        "$TO" 30 bash "$ALERT" fail coderabbit-look "$why" "$LOG" "$(printf '%s' "$out" | tail -n 1)" "run node scripts/cr/coderabbit-green.mjs and read why" >/dev/null; rc=$?
    fi
    step_done "$id" "$rc" "$(printf '%s' "$out" | tail -n 5)"
}

cmd_run() {
    local rc
    run_body "$@"; rc=$?
    [ "$LOCKED" -eq 0 ] || printf '== %s run rc=%s\n' "$(date -u +%FT%TZ)" "$rc" >> "$LOG" 2>/dev/null
    return "$rc"
}

run_body() {
    local repo doc="" bucket="" stem="" lock_rc
    mkdir -p "$STATE_DIR" "$HEALTH_DIR" || return 1
    if ! command -v himmel_flock >/dev/null 2>&1; then
        echo "station-state-pulse: FAILED the file-lock tool is not installed, so no run can be guarded" >&2
        alert_fail "the file-lock tool is not installed"
        return 1
    fi
    # prim-ok: one non-blocking lock held on fd 8 for the whole run, so the timer and the cron line never overlap
    exec 8>"$STATE_DIR/state-pulse.lock"
    # prim-ok: a run in flight owns the pulse; a second one exits quietly
    himmel_flock -n 8; lock_rc=$?
    case "$lock_rc" in
        0) LOCKED=1 ;;
        1) return 0 ;;
        *)
            echo "station-state-pulse: FAILED the lock could not be taken (rc=$lock_rc)" >&2
            alert_fail "the lock could not be taken rc=$lock_rc"
            return 1
            ;;
    esac
    [ ! -f "$LOG" ] || [ "$(wc -c < "$LOG")" -lt 1000000 ] || mv -f "$LOG" "$LOG.prev"
    printf '== %s run start\n' "$(date -u +%FT%TZ)" >> "$LOG" 2>/dev/null
    repo="$(resolve_primary)" || { echo "station-state-pulse: cannot resolve the primary checkout" >&2; return 1; }
    if [ -e "$CHIEF_TARGET" ] && ! jq -e . "$CHIEF_TARGET" >/dev/null 2>&1; then FAILED="chief-target unreadable"; fi
    doc="$(newest_chief_doc)"
    if [ -n "$doc" ]; then bucket="$(dirname "$doc")"; stem="$(basename "$doc" .md)"; fi
    step_node "$repo"
    step_station "$repo" "$bucket" "$stem"
    heal_refresh
    step_jira_copy "$repo"
    step_spool "$repo" "$bucket" "$stem"
    step_usage "$repo"
    step_chief_load "$repo" "$bucket"
    step_board "$repo" "$doc"
    step_branch_list "$repo"
    step_unsigned "$repo"
    step_ticket_drift "$repo"
    step_ticket_use "$repo"
    step_coderabbit "$repo"
    if [ -n "$FAILED" ]; then
        echo "station-state-pulse: FAILED $FAILED" >&2
        alert_fail "$FAILED"
        return 1
    fi
    alert_clear
    return 0
}

unit_active() { command -v "$SC" >/dev/null 2>&1 && "$SC" --user show-environment >/dev/null 2>&1; }
timer_enabled() { unit_active && "$SC" --user is-enabled "$UNIT_BASE.timer" >/dev/null 2>&1; }

render_unit() {
    local src="$1" root="$2" line out="" real
    real="$(canon_path "$(dirname "$src")")/$(basename "$src")" || { echo "ERR station-state-pulse: cannot resolve the unit template $src" >&2; return 1; }
    [ ! -L "$src" ] || { echo "ERR station-state-pulse: the unit template $src is a symlink" >&2; return 1; }
    case "$real" in
        "$SELF_ROOT/scripts/station-ops/units/$UNIT_BASE.service"|"$SELF_ROOT/scripts/station-ops/units/$UNIT_BASE.timer") ;;
        *) echo "ERR station-state-pulse: the unit template $real is not one of this checkout's own units" >&2; return 1 ;;
    esac
    while IFS= read -r line || [ -n "$line" ]; do out+="${line//@HIMMEL_ROOT@/${root//%/%%}}"$'\n'; done < "$real"
    printf '%s' "$out"
}

cron_line() { printf '%s\n' "$CRON_TAB" | grep -F "# $TASK_NAME" || true; }
cron_read() {
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    CRON_TAB="$(env LC_ALL=C "$CRONTAB_BIN" -l 2>&1)" && return 0
    crontab_is_empty "$?" "$CRON_TAB" && { CRON_TAB=""; return 0; }
    echo "ERR station-state-pulse: cannot read the crontab: $CRON_TAB" >&2; CRON_TAB=""; return 1
}

CRON_ENTRY=""
cron_add_edit() { { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; } | sed '/^$/d'; printf '%s\n' "$CRON_ENTRY"; }; }
cron_drop_edit() { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; }; }

cmd_arm() {
    local dry=0 root bash_bin f svc tmr
    while [ $# -gt 0 ]; do
        case "$1" in --dry-run) dry=1; shift ;; *) echo "ERR station-state-pulse: unknown arg: $1" >&2; return 1 ;; esac
    done
    case "$(uname -s 2>/dev/null)" in Linux|Darwin) ;; *) echo "ERR station-state-pulse: Linux and macOS only" >&2; return 2 ;; esac
    command -v flock >/dev/null 2>&1 || { echo "ERR station-state-pulse: arm needs flock on PATH, because a run is guarded by it (macOS has none by default)" >&2; return 2; }
    command -v "$TO" >/dev/null 2>&1 || { echo "ERR station-state-pulse: arm needs GNU timeout ($TO) on PATH, because every step is bounded by it (macOS: GNU coreutils)" >&2; return 2; }
    root="$(resolve_primary)" || { echo "ERR station-state-pulse: cannot resolve the primary checkout" >&2; return 2; }
    [[ "$root" =~ $PATH_RE ]] || { echo "ERR station-state-pulse: the checkout path '$root' holds a character a unit cannot carry" >&2; return 2; }
    [ "$(canon_path "$root")" = "$SELF_ROOT" ] || { echo "ERR station-state-pulse: arm from the primary checkout $root, this script runs from $SELF_ROOT" >&2; return 2; }
    for f in "$UNIT_BASE.service" "$UNIT_BASE.timer"; do
        [ -f "$SELF_ROOT/scripts/station-ops/units/$f" ] || { echo "ERR station-state-pulse: no unit template $f" >&2; return 2; }
    done
    if unit_active; then
        if [ "$dry" -eq 1 ]; then echo "DRY station-state-pulse: would install $UNIT_BASE.service and .timer in $UNIT_DIR and enable the timer"; return 0; fi
        mkdir -p "$UNIT_DIR" || return 4
        svc="$(render_unit "$SELF_ROOT/scripts/station-ops/units/$UNIT_BASE.service" "$root")" && [ -n "$svc" ] || { echo "ERR station-state-pulse: the service unit did not render, nothing was written" >&2; return 4; }
        tmr="$(render_unit "$SELF_ROOT/scripts/station-ops/units/$UNIT_BASE.timer" "$root")" && [ -n "$tmr" ] || { echo "ERR station-state-pulse: the timer unit did not render, nothing was written" >&2; return 4; }
        printf '%s\n' "$svc" | atomic_write "$UNIT_DIR/$UNIT_BASE.service" || return 4
        printf '%s\n' "$tmr" | atomic_write "$UNIT_DIR/$UNIT_BASE.timer" || return 4
        "$SC" --user daemon-reload || { echo "ERR station-state-pulse: systemctl --user daemon-reload failed" >&2; return 4; } # t13b-ok: operator-run arm reloads the user manager once, starts no process of its own
        "$SC" --user enable --now "$UNIT_BASE.timer" || { echo "ERR station-state-pulse: enabling the timer failed" >&2; return 4; }
        cron_read || return 4
        if [ -n "$(cron_line)" ]; then crontab_locked_rmw "$CRONTAB_BIN" cron_drop_edit || return 4; fi
        echo "station-state-pulse ARMED: timer (status: bash scripts/observability/station-state-pulse.sh status)"
        return 0
    fi
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR station-state-pulse: no working systemctl --user and no '$CRONTAB_BIN' on PATH" >&2; return 2; }
    bash_bin="$(command -v bash)"
    CRON_ENTRY="*/15 * * * * \"$bash_bin\" \"${root//%/\\%}/scripts/observability/station-state-pulse.sh\" run >> \"${LOG//%/\\%}\" 2>&1 # $TASK_NAME"
    if [ "$dry" -eq 1 ]; then echo "DRY station-state-pulse: would install: $CRON_ENTRY"; return 0; fi
    mkdir -p "$STATE_DIR" || { echo "ERR station-state-pulse: cannot create $STATE_DIR for the cron log" >&2; return 4; }
    crontab_locked_rmw "$CRONTAB_BIN" cron_add_edit || { echo "ERR station-state-pulse: crontab install failed" >&2; return 4; }
    echo "station-state-pulse ARMED: cron (status: bash scripts/observability/station-state-pulse.sh status)"
}

fmt_ts() {
    date -d "@$1" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$1" '+%Y-%m-%d %H:%M' 2>/dev/null || echo unknown
}

cmd_status() {
    local mode=none id f mt last
    cron_read || return 1
    if timer_enabled; then mode=timer; elif [ -n "$(printf '%s\n' "$CRON_TAB" | cadence_live_entries "# $TASK_NAME")" ]; then mode=cron; fi
    if [ "$mode" = none ]; then
        echo "not armed  $TASK_NAME"
    else
        echo "ARMED      $TASK_NAME (*/15 * * * *)"
        echo "  mode       $mode"
        if [ -r "$LOG" ]; then
            mt="$(stat -c %Y "$LOG" 2>/dev/null || stat -f %m "$LOG" 2>/dev/null)"
            last="$(grep -E '^== [^ ]+ run (start|rc=[0-9]+)$' "$LOG" 2>/dev/null | tail -n 1)"
            echo "  run log    $LOG (last write: $(fmt_ts "${mt:-0}"))"
            case "$last" in
                *" run rc=0") echo "             last line: [exit rc=0]" ;;
                *" run rc="*)
                    echo "             last line: [exit rc=${last##*rc=}]"
                    began="$(grep -E '^== [^ ]+ run start$' "$LOG" 2>/dev/null | tail -n 1 | cut -d' ' -f2)"
                    [ -z "$began" ] || began="$(date -u -d "$began" +%s 2>/dev/null || date -j -u -f %Y-%m-%dT%H:%M:%SZ "$began" +%s 2>/dev/null)"  # gnu-ok: BSD date -j is paired on the same line
                    ended="$(cut -d' ' -f2 <<<"$last")"
                    ended="$(date -u -d "$ended" +%s 2>/dev/null || date -j -u -f %Y-%m-%dT%H:%M:%SZ "$ended" +%s 2>/dev/null)"  # gnu-ok: BSD date -j is paired on the same line
                    for id in ${began:+$STEPS}; do
                        f="$HEALTH_DIR/$id.json"
                        if [ ! -r "$f" ] || ! grep -Eq '"last_rc":[1-9]' "$f"; then continue; fi
                        at="$(sed -n 's/.*"last_ts":\([0-9]*\).*/\1/p' "$f")"
                        [ "${at:-0}" -ge "$began" ] && [ "${at:-0}" -le "${ended:-0}" ] || continue
                        echo "             last error: $id: $(sed -n 's/.*"note":"\([^"]*\)".*/\1/p' "$f")"
                    done ;;
                *" run start") echo "             last line: [no exit recorded]" ;;
                *) echo "             last line: [no run recorded]" ;;
            esac
        fi
    fi
    for id in $STEPS; do
        f="$HEALTH_DIR/$id.json"
        [ -r "$f" ] || { echo "  $id: no record"; continue; }
        echo "  $id: $(tr -d '\n' < "$f")"
    done
    return 0
}

cmd_disarm() {
    local dry=0 had=0
    [ "${1:-}" != "--dry-run" ] || dry=1
    cron_read || return 4
    if [ -f "$UNIT_DIR/$UNIT_BASE.timer" ] || [ -f "$UNIT_DIR/$UNIT_BASE.service" ] || timer_enabled; then had=1; fi
    [ -z "$(cron_line)" ] || had=1
    if [ "$had" -eq 0 ]; then echo "station-state-pulse: nothing armed, disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY station-state-pulse: would disable the timer, remove its units and the $TASK_NAME crontab line"; return 0; fi
    if unit_active && { [ -f "$UNIT_DIR/$UNIT_BASE.timer" ] || timer_enabled; }; then "$SC" --user disable --now "$UNIT_BASE.timer" >/dev/null 2>&1 || { echo "ERR station-state-pulse: disabling the timer failed, nothing was removed" >&2; return 4; }; fi
    rm -f "$UNIT_DIR/$UNIT_BASE.service" "$UNIT_DIR/$UNIT_BASE.timer" || { echo "ERR station-state-pulse: cannot remove the unit files in $UNIT_DIR" >&2; return 4; }
    if unit_active; then "$SC" --user daemon-reload >/dev/null 2>&1 || { echo "ERR station-state-pulse: systemctl --user daemon-reload failed" >&2; return 4; }; fi # t13b-ok: operator-run disarm reloads the user manager, starts nothing
    if [ -n "$(cron_line)" ]; then crontab_locked_rmw "$CRONTAB_BIN" cron_drop_edit || return 4; fi
    echo "station-state-pulse: disarmed"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    heal-setting) heal_setting ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: station-state-pulse.sh <run|arm|status|disarm|heal-setting>" >&2; exit 64 ;;
esac
