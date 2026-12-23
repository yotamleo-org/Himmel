#!/usr/bin/env bash
# run-bun.sh — runtime bun launcher for this plugin's MCP server: resolves an absolute
# `bun` at spawn time, so the server starts even on a PATH-less GUI launch.
set -u

_resolve_bun() {
    if command -v bun >/dev/null 2>&1; then command -v bun; return 0; fi

    local dirs d save_ifs="$IFS"
    if [ "${RESOLVE_BUN_PROBE_DIRS+set}" = set ]; then
        dirs="$RESOLVE_BUN_PROBE_DIRS"
    else
        dirs="${BUN_INSTALL:-${HOME:-}/.bun}/bin:${HOME:-}/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin"
    fi
    IFS=:
    for d in $dirs; do
        [ -n "$d" ] || continue
        if [ -x "$d/bun" ]; then printf '%s\n' "$d/bun"; IFS="$save_ifs"; return 0; fi
        if [ -x "$d/bun.exe" ]; then printf '%s\n' "$d/bun.exe"; IFS="$save_ifs"; return 0; fi
    done
    IFS="$save_ifs"
    return 1
}

_bun="$(_resolve_bun)" || _bun=""
if [ -n "$_bun" ]; then
    exec "$_bun" "$@"
fi

_log_dir="${CLAUDE_DIR:-${HOME:-.}/.claude}"
mkdir -p "$_log_dir" 2>/dev/null || true
printf '%s bun not found; MCP server not started: %s\n' "$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || echo '?')" "$*" \
    >> "$_log_dir/himmel-bun.log" 2>/dev/null || true
exit 127
