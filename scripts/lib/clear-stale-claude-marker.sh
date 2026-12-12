# shellcheck shell=sh
# scripts/lib/clear-stale-claude-marker.sh -- source from ~/.zshrc / ~/.bashrc.
#
# Drops an inherited claude session marker unless CLAUDE_PID names a live ancestor of this shell.

_himmel_claude_marker_live() {
    [ -n "${CLAUDE_PID:-}" ] || return 1
    _hcm_p=$$
    while [ -n "$_hcm_p" ] && [ "$_hcm_p" -gt 1 ] 2>/dev/null; do
        [ "$_hcm_p" = "$CLAUDE_PID" ] && return 0
        _hcm_p=$(ps -o ppid= -p "$_hcm_p" 2>/dev/null | tr -d ' ')
    done
    return 1
}

if [ -n "${CLAUDE_CODE_CHILD_SESSION:-}${CLAUDE_PID:-}" ] && ! _himmel_claude_marker_live; then
    unset CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDECODE CLAUDE_CODE_SESSION_ID \
        CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_JOB_DIR
fi
unset _hcm_p
unset -f _himmel_claude_marker_live
