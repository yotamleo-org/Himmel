#!/usr/bin/env bash
# reap-mcp-orphans.sh — find (and optionally kill) MCP/LSP children that outlived their claude session. Usage: reap-mcp-orphans.sh [--kill]
# REPORT-ONLY by default (logs what WOULD be killed), --kill arms it; only the caller's own processes; REAP_ORPHANS_LOG sets the log (default ~/.cache/himmel/reap-mcp-orphans.log).
# Exit: 0 done; 1 a kill failed or the log is not writable; 2 usage error, no way to enumerate, or --kill on the REAP_ORPHANS_INPUT test seam (unless REAP_ORPHANS_TEST_KILL=1).
set -uo pipefail
set -f

KILL=0
case "${1:-}" in
    "") ;;
    --kill) KILL=1 ;;
    *) echo "Usage: reap-mcp-orphans.sh [--kill]" >&2; exit 2 ;;
esac

if [ "$KILL" -eq 1 ] && [ -n "${REAP_ORPHANS_INPUT:-}" ] && [ -z "${REAP_ORPHANS_TEST_KILL:-}" ]; then
    echo "reap-mcp-orphans: --kill refuses the REAP_ORPHANS_INPUT test seam" >&2
    exit 2
fi

LOG="${REAP_ORPHANS_LOG:-${XDG_CACHE_HOME:-$HOME/.cache}/himmel/reap-mcp-orphans.log}"

if [ -n "${REAP_ORPHANS_INPUT:-}" ]; then
    TABLE=$(cat "$REAP_ORPHANS_INPUT") || exit 2
else
    TABLE=$(ps -u "$(id -u)" -o pid=,ppid=,args= 2>/dev/null | awk '{
        pid=$1; ppid=$2; $1=$2=""; sub(/^ +/,"");
        print pid "|" ppid "|" $0 }') || exit 2
fi
[ -n "$TABLE" ] || { echo "reap-mcp-orphans: empty process table" >&2; exit 2; }

SIG='context7-mcp|graphify-mcp|tsserver|typescript-language-server|typingsInstaller|/\.claude/plugins/cache/'
KEEP='qmd.* --http|telegram.*(supervisor|poller)|hermes.*gateway|flow-exporter|openrgb-bridge|ggs.*bridge'

PPID_OF=(); CMD_OF=()
while IFS='|' read -r pid ppid cmd; do
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    PPID_OF[pid]=$ppid
    CMD_OF[pid]=$cmd
done <<< "$TABLE"

prog_of() {
    local tok first=1
    for tok in $1; do
        if [ "$first" -eq 1 ]; then
            first=0
            case "${tok##*/}" in
                node|nodejs|bun|bunx|deno|npx|tsx|ts-node|uv|python|python3|python3.*) continue ;;
                *) printf '%s' "$tok"; return ;;
            esac
        fi
        case "$tok" in -*|run|exec|x) continue ;; esac
        printf '%s' "$tok"
        return
    done
}

sig_match() {
    local p
    p=$(prog_of "$1")
    [ -n "$p" ] && grep -Eq "$SIG" <<< "$p"
}

has_owner_ancestor() {
    local p=$1 hops=0
    while [ "$hops" -lt 64 ]; do
        [ -n "${PPID_OF[p]:-}" ] || return 0
        p=${PPID_OF[p]}
        [ "$p" = "0" ] && return 1
        [ "$p" = "1" ] && return 1
        grep -Eq "$KEEP" <<< "${CMD_OF[p]:-}" && return 0
        sig_match "${CMD_OF[p]:-}" || return 0
        hops=$((hops+1))
    done
    return 0
}

fold() { printf '%s' "$1" | tr '\0' ' ' | tr -s '[:space:]' ' ' | sed 's/^ //;s/ $//'; }

start_of() {
    local s
    s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
    s=${s##*) }
    # shellcheck disable=SC2086
    set -- $s
    [ -n "${20:-}" ] && printf '%s' "${20}"
}

mkdir -p "$(dirname "$LOG")" || { echo "reap-mcp-orphans: cannot create log dir for $LOG" >&2; exit 1; }
verb="would kill"; [ "$KILL" -eq 1 ] && verb="killing"
found=0; killed=0; failed=0; skipped=0
logw() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$1" >> "$LOG" || { echo "reap-mcp-orphans: cannot write $LOG" >&2; exit 1; }; }
while IFS='|' read -r pid ppid cmd; do
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    [ "$pid" = "$$" ] && continue
    sig_match "$cmd" || continue
    grep -Eq "$KEEP" <<< "$cmd" && continue
    has_owner_ancestor "$pid" && continue
    found=$((found+1))
    line="ORPHAN $pid $verb: $cmd"
    echo "$line"
    logw "$line"
    [ "$KILL" -eq 1 ] || continue
    st0=$(start_of "$pid") || st0=""
    live=$(fold "$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)")
    st1=$(start_of "$pid") || st1=""
    if [ -z "$st0" ] || [ "$st0" != "$st1" ] || [ "$live" != "$(fold "$cmd")" ]; then
        skipped=$((skipped+1))
        echo "reap-mcp-orphans: skipped $pid (identity changed or unverifiable)" >&2
        logw "skipped $pid (identity changed or unverifiable)"
    elif kill "$pid" 2>/dev/null; then
        killed=$((killed+1))
    else
        failed=$((failed+1))
        echo "reap-mcp-orphans: kill FAILED for $pid" >&2
        logw "kill FAILED for $pid"
    fi
done <<< "$TABLE"

summary="reap-mcp-orphans: $found orphan(s) ($verb)"
[ "$KILL" -eq 1 ] && summary="$summary, $killed signalled, $skipped skipped, $failed failed"
echo "$summary"
logw "$summary"
[ "$failed" -eq 0 ]
