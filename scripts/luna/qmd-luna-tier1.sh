#!/usr/bin/env bash
# qmd-luna-tier1.sh — fast lexical QMD refresh of the luna collection for new clips, plus a bounded embed drain.
# Usage: qmd-luna-tier1.sh tier1|tier2|print-cron|enqueue <path> [--vault D] [--state-dir D] [--collection NAME] [--qmd-bin P [--qmd-js J]]
set -uo pipefail

TIER2_MAX_DOCS=50
TIER2_TIMEOUT_MIN=2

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

while [ $# -gt 0 ]; do
    case "$1" in
        --vault) VAULT="$2"; shift 2 ;;
        --state-dir) STATE_DIR="$2"; shift 2 ;;
        --collection) COLLECTION="$2"; shift 2 ;;
        --qmd-bin) QMD_BIN="$2"; shift 2 ;;
        --qmd-js) QMD_JS="$2"; shift 2 ;;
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
    exec 7>"$STATE_DIR/qmd-luna-watermark.lock" || return 1
    flock -w 10 7 || return 1 # prim-ok: a bounded wait for the other tier's short write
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

take_lock() {
    local fd="$1" name="$2"
    command -v flock >/dev/null 2>&1 || { echo "ERR qmd-luna-tier1: flock is not installed" >&2; return 2; }
    if [ "$fd" = 8 ]; then
        exec 8>"$STATE_DIR/$name.lock" || { echo "ERR qmd-luna-tier1: cannot open $STATE_DIR/$name.lock" >&2; return 2; }
    else
        exec 9>"$STATE_DIR/$name.lock" || { echo "ERR qmd-luna-tier1: cannot open $STATE_DIR/$name.lock" >&2; return 2; }
    fi
    flock -n "$fd" || return 1 # prim-ok: a non-blocking skip, with_lock would wait for the holder
}

tier1() {
    local lrc=0
    take_lock 9 qmd-luna-tier1 || lrc=$?
    [ "$lrc" -ne 2 ] || return 2
    [ "$lrc" -eq 0 ] || { echo "qmd-luna-tier1: another run holds the lock"; return 0; }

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
    qmd_run update -c "$COLLECTION" >/dev/null 2>&1 || rc=$?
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
    take_lock 8 qmd-luna-tier2 || lrc=$?
    [ "$lrc" -ne 2 ] || return 2
    [ "$lrc" -eq 0 ] || { echo "qmd-luna-tier2: another run holds the lock"; return 0; }
    local rc=0 tmp
    local cmd=("$QMD_BIN")
    [ -z "$QMD_JS" ] || cmd+=("$QMD_JS")
    nice -n 15 "${cmd[@]}" embed -c "$COLLECTION" --max-docs-per-batch "$TIER2_MAX_DOCS" --timeout "$TIER2_TIMEOUT_MIN" >/dev/null 2>&1 || rc=$?
    if lock_watermark && [ -f "$WATERMARK" ]; then
        tmp="$WATERMARK.tmp.$$"
        jq --arg ts "$(iso "$(date +%s)")" --argjson d "$TIER2_MAX_DOCS" \
            '.tier2_last_run_ts=$ts | .tier2_max_docs=$d' "$WATERMARK" >"$tmp" && mv "$tmp" "$WATERMARK" # prim-ok: same-directory rename of a checked jq output
        exec 7>&-
    fi
    echo "qmd-luna-tier2: rc=$rc max_docs=$TIER2_MAX_DOCS"
    return "$rc"
}

print_cron() {
    local self qmd_bin qmd_line
    self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/qmd-luna-tier1.sh"
    qmd_bin="$(command -v "$QMD_BIN" || echo "$QMD_BIN")"
    printf -v qmd_line -- '--vault %q --state-dir %q --collection %q --qmd-bin %q' "$VAULT" "$STATE_DIR" "$COLLECTION" "$qmd_bin"
    [ -z "$QMD_JS" ] || qmd_line="$qmd_line --qmd-js $(printf '%q' "$QMD_JS")"
    printf '*/2 * * * * bash %q tier1 %s\n' "$self" "$qmd_line"
    printf '*/10 * * * * bash %q tier2 %s\n' "$self" "$qmd_line"
}

case "$MODE" in
    print-cron) print_cron ;;
    tier1) tier1 ;;
    tier2) tier2 ;;
    enqueue)
        case "$NOTE_PATH" in ''|*$'\n'*) echo "ERR qmd-luna-tier1: enqueue needs one path" >&2; exit 1 ;; esac
        printf '%s\n' "$NOTE_PATH" >>"$QUEUE" ;;
    *) echo "Usage: qmd-luna-tier1.sh tier1|tier2|print-cron|enqueue <path> [flags]" >&2; exit 1 ;;
esac
