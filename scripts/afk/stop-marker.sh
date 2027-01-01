#!/usr/bin/env bash
# afk/stop-marker — graceful-halt marker for /afk-shift sessions.
# Exit: 0 done or marker present, 1 check found no marker, 2 usage, 3 marker directory unusable.
set -uo pipefail

# shellcheck source=project-state.sh
. "$(dirname "${BASH_SOURCE[0]}")/project-state.sh"
MARKER_DIR=$(afk_stop_dir) || {
    [ "${1:-}" = check ] && [ -f "$HOME/.claude/.overnight-stop" ] && exit 0
    exit 3
}
MARKER_PATH="$MARKER_DIR/.overnight-stop"
GLOBAL_PATH=""
if [ -z "${AFK_STOP_DIR:-}" ] && [ "$MARKER_PATH" != "$HOME/.claude/.overnight-stop" ]; then
    GLOBAL_PATH="$HOME/.claude/.overnight-stop"
fi

usage() {
    cat <<'EOF'
Usage: stop-marker.sh <set|check|clear|status>

Manages the current project's .overnight-stop marker file used by
/afk-shift's dispatch loop. When set, the dispatcher halts
gracefully before the next subagent dispatch.

Subcommands:
  set       Touch the marker (idempotent).
  check     Silent. Exit 0 if marker exists, 1 otherwise.
  clear     Remove the marker (idempotent). Aliases: reset, rm.
  status    Print human-readable state. Always exits 0.

Environment:
  AFK_STOP_DIR          Override marker directory.
                        Default: $HOME/.claude in the himmel clone,
                        $HOME/.claude/afk/<project key> in an adopted project.

In an adopted project, check also honours the marker in $HOME/.claude, so a stop
set in the himmel clone halts every shift (not when AFK_STOP_DIR is set).

Exit codes: 0 done (check: marker present), 1 check found no marker, 2 usage,
3 marker directory unresolvable or not writable.
EOF
}

cmd="${1:-}"
if [ -z "$cmd" ]; then
    usage >&2
    exit 2
fi

case "$cmd" in
    set)
        if ! mkdir -p "$MARKER_DIR" 2>/dev/null; then
            echo "ERR stop-marker: cannot create $MARKER_DIR" >&2
            exit 3
        fi
        if ! : > "$MARKER_PATH" 2>/dev/null; then
            echo "ERR stop-marker: cannot write $MARKER_PATH" >&2
            exit 3
        fi
        date -u +"%Y-%m-%dT%H:%M:%SZ" > "$MARKER_PATH" 2>/dev/null || true
        echo "stop-marker: SET at $MARKER_PATH"
        ;;
    check)
        [ -f "$MARKER_PATH" ] && exit 0
        [ -n "$GLOBAL_PATH" ] && [ -f "$GLOBAL_PATH" ] && exit 0
        exit 1
        ;;
    clear|reset|rm)
        if [ -f "$MARKER_PATH" ]; then
            if ! rm -f "$MARKER_PATH" 2>/dev/null; then
                echo "ERR stop-marker: cannot remove $MARKER_PATH" >&2
                exit 3
            fi
            echo "stop-marker: CLEARED $MARKER_PATH"
        else
            echo "stop-marker: already clear (no marker at $MARKER_PATH)"
        fi
        ;;
    status)
        if [ -f "$MARKER_PATH" ]; then
            ts=$(cat "$MARKER_PATH" 2>/dev/null || echo "?")
            echo "stop-marker: SET ($MARKER_PATH; armed at $ts)"
        else
            echo "stop-marker: CLEAR (no marker at $MARKER_PATH)"
        fi
        if [ -n "$GLOBAL_PATH" ] && [ -f "$GLOBAL_PATH" ]; then
            echo "stop-marker: global marker SET at $GLOBAL_PATH (halts every shift)"
        fi
        ;;
    -h|--help)
        usage
        ;;
    *)
        echo "ERR stop-marker: unknown subcommand '$cmd'" >&2
        usage >&2
        exit 2
        ;;
esac
exit 0
