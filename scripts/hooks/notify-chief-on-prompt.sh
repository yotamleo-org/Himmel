#!/usr/bin/env bash
# notify-chief-on-prompt.sh — Notification hook: tell the chief when its
# worker stops on a permission prompt.
#
# WHY: a headed worker parked on the auto-mode dialog keeps a fresh lock heartbeat
# and reads as busy; the tick's parked= field catches it only on its next poll.
# This sends ONE line to the live chief's T3 Code thread within half a minute
# (parked-on-prompt.sh / tick parked= stay the poll-side detector; this is the push side).
#
# Fires only for a chief-spawned worker (HIMMEL_CONSOLE_LEG=1 with
# HIMMEL_CONSOLE_NAME set) on a permission_prompt notification. Debounced per
# session (HIMMEL_PROMPT_ALERT_DEBOUNCE seconds, default 600). The line names
# the worker's worktree basename and session id prefix only — never the
# notification text, which can carry the denied command. The chief must NOT
# answer the prompt for the worker (no cross-session approval); it only learns of it.
#
# An observability tap: never blocks, always exits 0, fails open.
# env: HIMMEL_PROMPT_ALERT_DIR (debounce state). The sender is always
# lib/merge-block-alert.sh beside this hook; tests run a copy of the hook next to a stub.
#
# PLATFORM GUARD: Linux-only chief-kit worker surface.
# Bash 3.2-compatible.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "notify-chief-on-prompt.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
trap 'exit 0' EXIT

[ "${HIMMEL_CONSOLE_LEG:-}" = "1" ] && [ -n "${HIMMEL_CONSOLE_NAME:-}" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
input=""
IFS= read -r -d '' input 2>/dev/null || true
[ -n "$input" ] || exit 0

ntype="$(printf '%s' "$input" | jq -r '.notification_type // ""' 2>/dev/null)" || exit 0
[ "$ntype" = "permission_prompt" ] || exit 0
sid="$(printf '%s' "$input" | jq -r '.session_id // ""' 2>/dev/null)" || exit 0
cwd="$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null)" || exit 0
case "$sid" in ''|*[!0-9A-Za-z-]*) exit 0 ;; esac

debounce="${HIMMEL_PROMPT_ALERT_DEBOUNCE:-600}"
case "$debounce" in ''|*[!0-9]*) debounce=600 ;; esac
dir="${HIMMEL_PROMPT_ALERT_DIR:-$HOME/.himmel/state/prompt-alerts}"
umask 077
mkdir -p "$dir" 2>/dev/null || exit 0
stamp="$dir/$sid"
now="$(date +%s)"
if [ -f "$stamp" ]; then
    last="$(stat -c %Y "$stamp" 2>/dev/null || stat -f %m "$stamp" 2>/dev/null || echo 0)"
    [ $((now - last)) -ge "$debounce" ] || exit 0
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sender="$here/../lib/merge-block-alert.sh"
[ -r "$sender" ] || exit 0
worker="$(basename "${cwd:-unknown}")"
case "$worker" in ""|*[!0-9A-Za-z._+-]*) worker=unknown ;; esac
# shellcheck source=../lib/merge-block-alert.sh
if ( . "$sender" && MERGE_BLOCK_ALERT_TIMEOUT_SECS=30 chief_alert_t3 "PARKED-ON-PROMPT worker=$worker session=${sid%%-*} - stopped on a permission prompt; the operator answers it, the chief never does" ) >/dev/null 2>&1; then
    : > "$stamp" 2>/dev/null
fi
exit 0
