#!/usr/bin/env bash
# telegram-notification.sh — Claude Code Notification hook.
#
# Fires when Claude Code needs the operator's attention while unattended
# (a permission prompt, an idle-wait timeout, an AskUserQuestion / elicitation
# dialog). Fire-and-forget by contract (exit code ignored) — this hook mirrors
# that posture and additionally detaches so it never adds latency before the
# operator-facing prompt renders.
#
# The line goes to the bridge router as the monitor kind session-notification
# (the alerts chat), through scripts/telegram/session-status.ts. Silent no-op:
# HIMMEL_SESSION_STATUS=0, a legacy TELEGRAM_GROUP_CHAT_ID set empty, no
# monitoring chat configured, or no operator chat in access.json -> nothing sent.
#
# Salus/PHI guard: if the session's repo NAME matches /salus/i, the
# notification message text is NEVER forwarded to the relay (cleared before
# it leaves this process). session-status.ts re-applies the same check on the
# repo name it receives (defense-in-depth, not the only guard).
#
# Wiring: himmel-ops plugin hooks.json Notification (exec-if-exists) — see
# marketplace/plugins/CLAUDE.md; .claude/settings.json is NOT touched.

set +e
set -u 2>/dev/null || true
trap 'exit 0' EXIT

if [ "${1:-}" != "__himmel_detached" ]; then
    PAYLOAD=""
    if [ -t 0 ]; then :; else PAYLOAD="$(cat 2>/dev/null || true)"; fi
    [ -n "$PAYLOAD" ] || exit 0
    _tmp="$(mktemp "${TMPDIR:-/tmp}/telegram-notification-payload.XXXXXX" 2>/dev/null)" || exit 0
    printf '%s' "$PAYLOAD" > "$_tmp" 2>/dev/null || { rm -f "$_tmp"; exit 0; }
    _dlib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/detach.sh"
    if [ -r "$_dlib" ]; then
        # shellcheck source=/dev/null
        . "$_dlib"
        detach_run bash "${BASH_SOURCE[0]}" __himmel_detached "$_tmp"
    else
        rm -f "$_tmp"
    fi
    exit 0
fi

# === Detached child: the real work (parent already returned 0) ==============

PAYLOAD="$(cat "${2:-}" 2>/dev/null || true)"
rm -f "${2:-}" 2>/dev/null || true

HOOK_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib"
ROOT="$(cd "$HOOK_LIB/.." && pwd)"
# shellcheck source=/dev/null
[ -r "$HOOK_LIB/detach.sh" ] && . "$HOOK_LIB/detach.sh"

command -v jq  >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0
command -v bun >/dev/null 2>&1 || exit 0

[ -n "$PAYLOAD" ] || exit 0
printf '%s' "$PAYLOAD" | jq -e . >/dev/null 2>&1 || exit 0

SESSION_CWD="$(printf '%s' "$PAYLOAD" | jq -r '.cwd // empty')"
NOTIFICATION_TYPE="$(printf '%s' "$PAYLOAD" | jq -r '.notification_type // empty')"
MESSAGE="$(printf '%s' "$PAYLOAD" | jq -r '.message // empty')"
[ -n "$SESSION_CWD" ] || exit 0
[ -d "$SESSION_CWD" ] || exit 0

# --- Off switch: HIMMEL_SESSION_STATUS=0 sends nothing ------------------------
[ "${HIMMEL_SESSION_STATUS:-}" != 0 ] || exit 0
if [ "${TELEGRAM_GROUP_CHAT_ID+set}" = set ] && [ -z "$TELEGRAM_GROUP_CHAT_ID" ]; then exit 0; fi

# --- repo name (read-only; never `git fetch`) --------------------------------
REMOTE_URL="$(git -C "$SESSION_CWD" remote get-url origin 2>/dev/null || true)"
if [ -n "$REMOTE_URL" ]; then
    REPO_NAME="$(basename "$REMOTE_URL" .git)"
else
    REPO_NAME="$(basename "$SESSION_CWD")"
fi
[ -n "$REPO_NAME" ] || REPO_NAME="unknown-repo"

# --- Salus/PHI guard: never forward the notification message for salus ------
case "$(printf '%s' "$REPO_NAME" | tr '[:upper:]' '[:lower:]')" in
    *salus*) MESSAGE="" ;;
esac

# --- Relay via session-status.ts (the bridge router's reply path). Detached so
# it never delays the operator-facing prompt.
detach_run env \
    TG_REPO_NAME="$REPO_NAME" TG_NOTIFICATION_TYPE="$NOTIFICATION_TYPE" TG_MESSAGE="$MESSAGE" \
    bun run "$ROOT/scripts/telegram/session-status.ts" notification

exit 0
