#!/usr/bin/env bash
# qmd-luna-tier1.sh — fast lexical QMD refresh of the luna collection for new clips, plus a bounded embed drain.
# Usage: qmd-luna-tier1.sh tier1|tier2|print-cron|enqueue <path>|arm|status|disarm [--vault D] [--state-dir D] [--collection NAME] [--qmd-bin P [--qmd-js J]] [--every-minutes N] [--dry-run]
set -uo pipefail
case "$OSTYPE" in linux*) ;; *) echo "qmd-luna-tier1: runs on Linux only" >&2; exit 1 ;; esac

TIER2_MAX_DOCS=50
TIER2_TIMEOUT_MIN=2
TASK_PREFIX="HIMMEL-LunaQmd-"
CRONTAB_BIN="${QMD_LUNA_CRONTAB:-crontab}"

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)"
# shellcheck source=../lib/qmd-bin.sh
. "$LIB_DIR/qmd-bin.sh"

MODE="${1:-}"
[ $# -gt 0 ] && shift
NOTE_PATH=""
if [ "$MODE" = "enqueue" ]; then
    NOTE_PATH="${1:-}"
    [ $# -gt 0 ] && shift
fi

VAULT="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/luna}"
STATE_DIR="${LUNA_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/luna}"
COLLECTION="luna"
QMD_BIN="qmd"
QMD_JS=""
EVERY_MINUTES=2
DRY_RUN=0

while [ $# -gt 0 ]; do
    case "$1" in
        --vault) VAULT="$2"; shift 2 ;;
        --state-dir) STATE_DIR="$2"; shift 2 ;;
        --collection) COLLECTION="$2"; shift 2 ;;
        --qmd-bin) QMD_BIN="$2"; shift 2 ;;
        --qmd-js) QMD_JS="$2"; shift 2 ;;
        --every-minutes) EVERY_MINUTES="${2:-}"; shift 2 || exit 1 ;;
        --dry-run) DRY_RUN=1; shift ;;
        *) echo "ERR qmd-luna-tier1: unknown flag $1" >&2; exit 1 ;;
    esac
done

QUEUE="$STATE_DIR/qmd-dirty-paths.queue"
WATERMARK="$STATE_DIR/qmd-luna-watermark.json"
mkdir -p "$STATE_DIR"

qmd_run() {
    if [ -n "$QMD_JS" ]; then "$QMD_BIN" "$QMD_JS" "$@"; else "$QMD_BIN" "$@"; fi
}

iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.%3NZ; }

watermark_field() {
    [ -f "$WATERMARK" ] || return 0
    jq -r --arg k "$1" '.[$k] // empty' "$WATERMARK" 2>/dev/null || true
}

lock_watermark() {
    local rc=0
    exec 7>"$STATE_DIR/qmd-luna-watermark.lock" || return 2
    flock -w 10 7 || rc=$? # prim-ok: a bounded wait for the other tier's short write
    [ "$rc" -le 1 ] || { echo "ERR qmd-luna: cannot take the watermark lock (lock call exit $rc)" >&2; return 2; }
    return "$rc"
}

write_watermark() {
    local wm_ts="$1" status="$2" rc="$3" queued="$4" newer="$5" tmp wrc=0
    lock_watermark || return 1
    tmp="$WATERMARK.tmp.$$"
    jq -n --arg wm "$wm_ts" --arg run "$(iso "$(date +%s)")" --arg st "$status" \
        --argjson rc "$rc" --argjson q "$queued" --argjson n "$newer" \
        --arg t2ts "$(watermark_field tier2_last_run_ts)" --arg t2d "$(watermark_field tier2_max_docs)" \
        --arg t2b "$(watermark_field tier2_backlog)" \
        '{schema:1, watermark_ts:$wm, last_run_ts:$run, last_run_status:$st, last_run_rc:$rc,
          queued_paths:$q, newer_paths:$n,
          tier2_backlog:(if $t2b=="" then null else ($t2b|tonumber) end),
          tier2_last_run_ts:(if $t2ts=="" then null else $t2ts end),
          tier2_max_docs:(if $t2d=="" then 0 else ($t2d|tonumber) end)}' >"$tmp" && mv "$tmp" "$WATERMARK" || wrc=1 # prim-ok: same-directory rename of a checked jq output
    exec 7>&-
    return "$wrc"
}

lock_tier() {
    local fd="$1" name="$2" rc=0 dir="${QMD_CADENCE_BAT_DIR:-$HOME/.claude/qmd-cadence}" pid
    command -v flock >/dev/null 2>&1 || { echo "ERR qmd-luna-tier1: flock is not installed" >&2; return 2; }
    if [ "$fd" = 8 ]; then
        exec 8>"$STATE_DIR/$name.lock" || { echo "ERR qmd-luna-tier1: cannot open $STATE_DIR/$name.lock" >&2; return 2; }
    else
        exec 9>"$STATE_DIR/$name.lock" || { echo "ERR qmd-luna-tier1: cannot open $STATE_DIR/$name.lock" >&2; return 2; }
    fi
    flock -n "$fd" || rc=$? # prim-ok: a non-blocking skip, with_lock would wait for the holder
    [ "$rc" -le 1 ] || { echo "ERR qmd-luna-tier1: cannot take $STATE_DIR/$name.lock (lock call exit $rc)" >&2; return 2; }
    [ "$rc" -eq 0 ] || { echo "$name: another run holds the lock"; exit 0; }
    mkdir -p "$dir" || return 2
    exec 6>>"$dir/qmd-reindex.log.refresh.lock" || return 2
    flock -s -n 6 || rc=$? # prim-ok: both tiers can run, the daily writer takes this lock exclusively
    [ "$rc" -le 1 ] || { echo "ERR $name: cannot take $dir/qmd-reindex.log.refresh.lock (lock call exit $rc)" >&2; return 2; }
    pid=$(cat "$dir/qmd-reindex.log.lock/pid" 2>/dev/null) || pid=""
    if [ "$rc" -eq 1 ] || { [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; }; then
        echo "$name: the daily reindex is running"
        exit 0
    fi
}

tier1() {
    lock_tier 9 qmd-luna-tier1 || return 2

    local t_start taken queued newer prev_wm prev_epoch rc stranded
    t_start=$(date +%s.%N)
    taken="$QUEUE.taking.$$"
    queued=0
    for stranded in "$QUEUE".taking.*; do
        [ -f "$stranded" ] || continue
        [ "$stranded" = "$taken" ] || { cat "$stranded" >>"$QUEUE" && rm -f "$stranded"; }
    done
    if [ -s "$QUEUE" ]; then
        mv "$QUEUE" "$taken" # prim-ok: claims the queue file by rename
        queued=$(sort -u "$taken" | wc -l)
    fi

    newer=0
    prev_wm=$(watermark_field watermark_ts)
    if [ -d "$VAULT/Clippings" ]; then
        if [ -n "$prev_wm" ]; then prev_epoch=$(date -u -d "$prev_wm" +%s); else prev_epoch=$(( $(date +%s) - 86400 )); fi
        newer=$(find "$VAULT/Clippings" -type f -name '*.md' -newermt "@$prev_epoch" 2>/dev/null | wc -l)
    fi

    if [ "$queued" -eq 0 ] && [ "$newer" -eq 0 ]; then
        echo "qmd-luna-tier1: nothing dirty"
        return 0
    fi

    rc=0
    { _qmd_egress_ok update -c "$COLLECTION" && qmd_run update -c "$COLLECTION" >/dev/null 2>&1; } || rc=$?
    if [ "$rc" -eq 0 ]; then
        if write_watermark "$(iso "$t_start")" ok 0 "$queued" "$newer"; then
            [ ! -f "$taken" ] || rm -f "$taken"
            echo "qmd-luna-tier1: ok queued=$queued newer=$newer"
            return 0
        fi
        [ ! -f "$taken" ] || { cat "$taken" >>"$QUEUE" && rm -f "$taken"; }
        echo "ERR qmd-luna-tier1: qmd update ok but the watermark could not be written" >&2
        return 3
    fi
    [ ! -f "$taken" ] || { cat "$taken" >>"$QUEUE" && rm -f "$taken"; }
    if [ -n "$prev_wm" ]; then write_watermark "$prev_wm" failed "$rc" "$queued" "$newer"; fi
    echo "qmd-luna-tier1: update failed rc=$rc" >&2
    return "$rc"
}

tier2() {
    local lrc=0
    lock_tier 8 qmd-luna-tier2 || return 2
    local rc=0 tmp
    local cmd=("$QMD_BIN")
    [ -z "$QMD_JS" ] || cmd+=("$QMD_JS")
    _qmd_egress_ok embed -c "$COLLECTION" || return $?
    nice -n 15 "${cmd[@]}" embed -c "$COLLECTION" --max-docs-per-batch "$TIER2_MAX_DOCS" --timeout "$TIER2_TIMEOUT_MIN" >/dev/null 2>&1 || rc=$?
    lock_watermark || lrc=$?
    [ "$lrc" -ne 2 ] || return 2
    if [ "$lrc" -eq 0 ] && [ -f "$WATERMARK" ]; then
        tmp="$WATERMARK.tmp.$$"
        jq --arg ts "$(iso "$(date +%s)")" --argjson d "$TIER2_MAX_DOCS" \
            '.tier2_last_run_ts=$ts | .tier2_max_docs=$d' "$WATERMARK" >"$tmp" && mv "$tmp" "$WATERMARK" # prim-ok: same-directory rename of a checked jq output
        exec 7>&-
    fi
    echo "qmd-luna-tier2: rc=$rc max_docs=$TIER2_MAX_DOCS"
    return "$rc"
}

print_cron() {
    local self qmd_bin qmd_line minutes="1-59/$EVERY_MINUTES"
    self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/qmd-luna-tier1.sh"
    qmd_bin="$(command -v "$QMD_BIN" || echo "$QMD_BIN")"
    printf -v qmd_line -- '--vault %q --state-dir %q --collection %q --qmd-bin %q' "$VAULT" "$STATE_DIR" "$COLLECTION" "$qmd_bin"
    [ -z "$QMD_JS" ] || qmd_line="$qmd_line --qmd-js $(printf '%q' "$QMD_JS")"
    [ "$EVERY_MINUTES" != 1 ] || minutes='*'
    printf '%s * * * * bash %q tier1 %s\n' "$minutes" "$self" "$qmd_line"
    printf '4-59/10 * * * * bash %q tier2 %s\n' "$self" "$qmd_line"
}

cron_path() {
    local tool dir out="" tools=(bash node jq flock date) # prim-ok: names the tool to find its directory, takes no lock
    case "$(command -v date)" in
        /bin/date|/usr/bin/date) ;;
        *) case "$(command -v node)" in
               /bin/*|/usr/bin/*) tools=(date "${tools[@]}") ;;
               *) tools=(node date "${tools[@]}") ;;
           esac ;;
    esac
    for tool in "${tools[@]}"; do
        dir=$(command -v "$tool") || continue
        dir=${dir%/*}
        case ":$out:" in *":$dir:"*) ;; *) out="$out${out:+:}$dir" ;; esac
    done
    printf '%s:/usr/bin:/bin' "$out"
}

armed_lines() {
    local path line tier=0
    path=$(printf '%q' "$(cron_path)")
    [ -z "${XDG_CACHE_HOME:-}" ] || path="$path XDG_CACHE_HOME=$(printf '%q' "$XDG_CACHE_HOME")"
    [ -z "${QMD_CADENCE_BAT_DIR:-}" ] || path="$path QMD_CADENCE_BAT_DIR=$(printf '%q' "$QMD_CADENCE_BAT_DIR")"
    while IFS= read -r line; do
        tier=$((tier + 1))
        line="${line%% bash *} PATH=$path bash ${line#* bash } >$(printf '%q' "$STATE_DIR/qmd-luna-tier$tier.log") 2>&1"
        printf '%s # %sTier%s\n' "${line//%/\\%}" "$TASK_PREFIX" "$tier"
    done < <(print_cron)
}

other_entries() {
    [ -n "$CRON_TAB" ] || return 0
    printf '%s\n' "$CRON_TAB" | grep -vE "# ${TASK_PREFIX}Tier[12]\$" || [ $? -eq 1 ]
}

edit_arm() { other_entries && printf '%s\n' "$ARMED"; }

resolve_qmd() {
    local pinned
    if [ "$QMD_BIN" = qmd ]; then
        pinned=$(qmd_pinned_invocation) || { echo "ERR qmd-luna-tier1: no usable qmd at arm time" >&2; return 2; }
        QMD_BIN=$(printf '%s\n' "$pinned" | sed -n 1p)
        QMD_JS=$(printf '%s\n' "$pinned" | sed -n 2p)
    fi
    case "$QMD_BIN" in /*) ;; *) echo "ERR qmd-luna-tier1: qmd must be an absolute path, got '$QMD_BIN'" >&2; return 2 ;; esac
    local probe=("$QMD_BIN")
    [ -z "$QMD_JS" ] || probe+=("$QMD_JS")
    qmd_bounded "${QMD_PROBE_TIMEOUT_SECS:-60}" "${probe[@]}" collection list >/dev/null 2>&1 \
        || { echo "ERR qmd-luna-tier1: '${probe[*]} collection list' failed; not arming a refresh that would fail on every tick" >&2; return 2; }
}

validate_interval() {
    case "$EVERY_MINUTES" in
        [1-9]|1[0-5]) ;;
        *) echo "ERR qmd-luna-tier1: --every-minutes must be 1 to 15 (doctor C137 warns at 15 minutes of lag), got '$EVERY_MINUTES'" >&2; return 1 ;;
    esac
}

arm() {
    validate_interval || return 1
    [ -d "$VAULT" ] || { echo "ERR qmd-luna-tier1: no vault at $VAULT" >&2; return 1; }
    if ! command -v flock >/dev/null || ! command -v jq >/dev/null || ! iso 0 >/dev/null 2>&1; then
        echo "ERR qmd-luna-tier1: the refresh needs flock, jq and GNU date on PATH" >&2
        return 2
    fi
    resolve_qmd || return
    local p
    for p in "$VAULT" "$STATE_DIR" ${QMD_JS:+"$QMD_JS"} ${QMD_CADENCE_BAT_DIR:+"$QMD_CADENCE_BAT_DIR"} ${XDG_CACHE_HOME:+"$XDG_CACHE_HOME"}; do
        case "$p" in /*) ;; *) echo "ERR qmd-luna-tier1: cron starts in \$HOME, so give an absolute path, got '$p'" >&2; return 2 ;; esac
    done
    local cp cron_date cron_node
    cp=$(cron_path)
    cron_date=$(PATH=$cp; command -v date)
    cron_node=$(PATH=$cp; command -v node)
    if [ "$(PATH=$cp; date -u -d 1970-01-01T00:00:00.123Z +%3N 2>/dev/null)" != 123 ] || [ "$cron_node" != "$(command -v node)" ]; then
        local here_date here_node
        here_date=$(command -v date); here_node=$(command -v node)
        echo "ERR qmd-luna-tier1: not arming: GNU date is in '${here_date%/*}', node is in '${here_node%/*}', and the cron PATH '$cp' would run date '$cron_date' and node '$cron_node'" >&2
        return 2
    fi
    ARMED=$(armed_lines)
    if [ "$DRY_RUN" -eq 1 ]; then printf '%s\n' "$ARMED"; return 0; fi
    crontab_locked_rmw "$CRONTAB_BIN" edit_arm || return
    cadence_prov_record "${TASK_PREFIX}Tier1"
    cadence_prov_record "${TASK_PREFIX}Tier2"
    echo "qmd-luna-tier1: armed tier-1 every $EVERY_MINUTES min and tier-2 every 10 min"
}

disarm() {
    if [ "$DRY_RUN" -eq 1 ]; then echo "qmd-luna-tier1: would remove both $TASK_PREFIX entries"; return 0; fi
    crontab_locked_rmw "$CRONTAB_BIN" other_entries || return
    echo "qmd-luna-tier1: disarmed"
}

status() {
    local tab rc=0 tier entry log
    tab=$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then
        crontab_is_empty "$rc" "$tab" || { echo "ERR qmd-luna-tier1: cannot read the crontab: $tab" >&2; return 2; }
        tab=""
    fi
    for tier in 1 2; do
        log="$STATE_DIR/qmd-luna-tier$tier.log"
        entry=$(printf '%s\n' "$tab" | grep -E "# ${TASK_PREFIX}Tier$tier\$" | grep -v '^[[:space:]]*#' | head -n 1)
        if [ -n "$entry" ]; then
            echo "ARMED      ${TASK_PREFIX}Tier$tier (cron: $(printf '%s' "$entry" | cut -d' ' -f1-5))"
        elif printf '%s\n' "$tab" | grep -E "# ${TASK_PREFIX}Tier$tier\$" >/dev/null; then
            echo "PAUSED     ${TASK_PREFIX}Tier$tier"
        else
            echo "not armed  ${TASK_PREFIX}Tier$tier"
        fi
        [ ! -f "$log" ] || echo "  last run   $(tail -n 1 "$log")"
    done
}

case "$MODE" in
    arm|disarm|status)
        # shellcheck source=../lib/crontab-locked-rmw.sh
        . "$LIB_DIR/crontab-locked-rmw.sh" || exit 2
        # shellcheck source=../lib/cadence-format.sh
        . "$LIB_DIR/cadence-format.sh" || exit 2
        "$MODE" ;;
    print-cron) validate_interval && print_cron ;;
    tier1) tier1 ;;
    tier2) tier2 ;;
    enqueue)
        case "$NOTE_PATH" in ''|*$'\n'*) echo "ERR qmd-luna-tier1: enqueue needs one path" >&2; exit 1 ;; esac
        printf '%s\n' "$NOTE_PATH" >>"$QUEUE" ;;
    *) echo "Usage: qmd-luna-tier1.sh tier1|tier2|print-cron|enqueue <path>|arm|status|disarm [flags]" >&2; exit 1 ;;
esac
