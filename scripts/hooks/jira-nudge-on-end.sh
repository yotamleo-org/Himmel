#!/usr/bin/env bash
# jira-nudge-on-end.sh — Claude Code SessionEnd hook.
#
# If a session committed work clearly tied to a Jira ticket but made NO Jira
# mutation this session, emit ONE advisory nudge so the operator keeps the
# tracker in sync. ADVISORY ONLY — it never performs a Jira write and never
# blocks session teardown.
#
# Detection (all must hold, else silent exit 0 — no nudge):
#   1. Gate HIMMEL_JIRA_NUDGE is truthy (default OFF).
#   2. The `ticket` initiative worker is NOT active (when ON it already injects the
#      same reminder at SessionStart — suppress to avoid a double-nudge).
#   3. The transcript yields a parseable first-timestamp (session-start epoch).
#   4. git committed at least one commit in the session window (read-only
#      sessions never nudge).
#   5. JIRA_PROJECT_KEY resolves from the session repo's .env.
#   6. The branch name OR an in-window commit subject references <KEY>-<N>.
#   7. NO jira-mutation breadcrumb exists with epoch >= session start
#      (scripts/jira/src/breadcrumb.ts drops these on every mutating verb).
#
# Nudge surface: the Telegram relay when configured (the only operator-reaching
# channel unattended). The stdout print survives only for direct CHILD-MODE
# invocation — `bash jira-nudge-on-end.sh __himmel_detached <payload-file>`
# (tests, or a manual debug run reproducing that contract); a plain manual
# invocation goes through the detaching parent and produces no stdout, since in
# production the whole body runs full-body DETACHED (see below).
# Best-effort. NOTE: the hook depends on lib/detach.sh to do
# anything at all.
#
# Wiring: himmel-ops plugin hooks.json SessionEnd (exec-if-exists), default OFF.
# Test seams:
#   JIRA_NUDGE_RELAY_CMD    override the relay command (default: the bridge reply path);
#                           used by test-jira-nudge-on-end.sh AND
#                           test-codex-stop-hooks.sh.
#   JIRA_NUDGE_TEST_DELAY   (test-jira-nudge-on-end.sh only) sleep N seconds at
#                           the START of the detached child body. Proves the
#                           full-body detach keeps the PARENT fast: a regression
#                           that un-detaches the body would make this delay
#                           block teardown.

# This hook runs under bash on both Linux and macOS.

# Error isolation: do NOT use `set -e`/`pipefail` + an ERR trap — the many
# best-effort probes below (jq pipelines, `git log`, the `|| exit 0`
# short-circuits) routinely return non-zero on a content-free transcript or a
# missing tool, which an ERR trap would mistake for a fatal error. Instead run
# with set +e and force a clean exit via the EXIT trap (a SessionEnd advisory
# hook must NEVER block teardown, regardless of how it got here).
set +e
set -u 2>/dev/null || true
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "jira-nudge-on-end.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
trap 'exit 0' EXIT

if [ "${1:-}" != "__himmel_detached" ]; then
    PAYLOAD=""
    if [ -t 0 ]; then :; else PAYLOAD="$(cat 2>/dev/null || true)"; fi
    [ -n "$PAYLOAD" ] || exit 0
    _tlib="$(dirname "${BASH_SOURCE[0]}")/../lib/himmel-tmp.sh"
    if [ -z "${TMPDIR:-}" ] && [ -r "$_tlib" ]; then
        # shellcheck source=/dev/null
        TMPDIR="$(. "$_tlib" && _root="$(himmel_tmp_root)" && umask 077 && mkdir -p "$_root" && printf '%s\n' "$_root")" || TMPDIR=""
    fi
    _tmp="$(mktemp "${TMPDIR:-/tmp}/jira-nudge-payload.XXXXXX" 2>/dev/null)" || exit 0
    printf '%s' "$PAYLOAD" > "$_tmp" 2>/dev/null || { rm -f "$_tmp"; exit 0; }
    _dlib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/detach.sh"
    if [ -r "$_dlib" ]; then
        # shellcheck source=/dev/null
        . "$_dlib"
        detach_queued jira-nudge-on-end --cleanup "$_tmp" bash "${BASH_SOURCE[0]}" __himmel_detached "$_tmp"
    else
        rm -f "$_tmp"
    fi
    exit 0
fi

if [ -n "${JIRA_NUDGE_TEST_DELAY:-}" ]; then
    sleep "$JIRA_NUDGE_TEST_DELAY"
fi

PAYLOAD="$(cat "${2:-}" 2>/dev/null || true)"
rm -f "${2:-}" 2>/dev/null || true

command -v jq  >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0

[ -n "$PAYLOAD" ] || exit 0
printf '%s' "$PAYLOAD" | jq -e . >/dev/null 2>&1 || exit 0

TRANSCRIPT_PATH="$(printf '%s' "$PAYLOAD" | jq -r '.transcript_path // empty')"
SESSION_CWD="$(printf '%s' "$PAYLOAD" | jq -r '.cwd // empty')"
[ -n "$SESSION_CWD" ] || exit 0
[ -d "$SESSION_CWD" ] || exit 0

HOOK_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib"

ENV_ROOT="$( cd "$SESSION_CWD" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)/.." 2>/dev/null && pwd )"
[ -n "$ENV_ROOT" ] || ENV_ROOT="$SESSION_CWD"

if [ -r "$HOOK_LIB/load-dotenv.sh" ]; then
    # shellcheck source=/dev/null
    . "$HOOK_LIB/load-dotenv.sh"
    load_dotenv --root "$ENV_ROOT" \
        HIMMEL_JIRA_NUDGE HIMMEL_INITIATIVE HIMMEL_INITIATIVE_AFK HIMMEL_AFK \
        JIRA_PROJECT_KEY \
        2>/dev/null || true
fi

_truthy() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ""|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}
_truthy "${HIMMEL_JIRA_NUDGE:-}" || exit 0

if [ -r "$HOOK_LIB/initiative-workers.sh" ]; then
    # shellcheck source=/dev/null
    . "$HOOK_LIB/initiative-workers.sh"
    WORKERS="$(resolve_workers_env)"
    case " $WORKERS " in *" ticket "*) exit 0 ;; esac
fi

FIRST_TS=""
if [ -n "$TRANSCRIPT_PATH" ] && [ -r "$TRANSCRIPT_PATH" ]; then
    FIRST_TS="$(jq -r 'select(.timestamp) | .timestamp' "$TRANSCRIPT_PATH" 2>/dev/null | head -n1)"
fi
[ -n "${FIRST_TS:-}" ] || exit 0
START_EPOCH="$(date -u -d "$FIRST_TS" +%s 2>/dev/null || echo "")"
if [ -z "$START_EPOCH" ]; then
    _ts="${FIRST_TS%%.*}"
    _ts="${_ts%Z}"
    START_EPOCH="$(TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%S" "$_ts" +%s 2>/dev/null || echo "")"
fi
case "$START_EPOCH" in ''|*[!0-9]*) exit 0 ;; esac
[ "$START_EPOCH" -gt 0 ] 2>/dev/null || exit 0

COMMITS="$(git -C "$SESSION_CWD" log --since=@"$START_EPOCH" --format=%s 2>/dev/null)"
[ -n "$COMMITS" ] || exit 0

KEY="${JIRA_PROJECT_KEY:-}"
[ -n "$KEY" ] || exit 0
BRANCH="$(git -C "$SESSION_CWD" branch --show-current 2>/dev/null)"
TICKETS="$(printf '%s\n%s\n' "$BRANCH" "$COMMITS" | grep -oE "${KEY}-[0-9]+" | sort -u)"
[ -n "$TICKETS" ] || exit 0

# shellcheck source=/dev/null
. "$HOOK_LIB/jira-breadcrumb.sh"
if breadcrumb_mutated_since "$SESSION_CWD" "$START_EPOCH"; then
    exit 0
fi

TICKET_LIST="$(printf '%s' "$TICKETS" | paste -sd ',' - 2>/dev/null)"
[ -n "$TICKET_LIST" ] || TICKET_LIST="$(printf '%s' "$TICKETS" | tr '\n' ',' | sed 's/,$//')"
FIRST_TICKET="$(printf '%s\n' "$TICKETS" | head -n1)"

NUDGE="[jira-nudge] Session committed work referencing ${TICKET_LIST} but made no Jira update this session. Consider syncing the tracker, e.g.: node scripts/jira/dist/index.js transition ${FIRST_TICKET} \"In Progress\" (or comment/transition as appropriate)."

printf '%s\n' "$NUDGE"

relay_nudge() {
    local msg="$1"
    if [ -n "${JIRA_NUDGE_RELAY_CMD:-}" ]; then
        "$JIRA_NUDGE_RELAY_CMD" "$msg" >/dev/null 2>&1 || true
        return 0
    fi
    local chat
    { [ -r "$HOOK_LIB/merge-block-alert.sh" ] && . "$HOOK_LIB/merge-block-alert.sh"; } 2>/dev/null || return 0
    chat="$(_mba_operator_chat)" || return 0
    [ -n "$chat" ] || return 0
    # shellcheck source=/dev/null
    . "$HOOK_LIB/detach.sh"
    # shellcheck disable=SC2016  # $1..$3 expand in the inner shell
    detach_run bash -c '. "$1" && _mba_send "$2" "$3" jira-nudge' jira-nudge-relay "$HOOK_LIB/merge-block-alert.sh" "$chat" "$msg"
}
relay_nudge "$NUDGE"

exit 0
