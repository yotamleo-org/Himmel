#!/usr/bin/env bash
# refresh-where-are-we-on-end.sh — SessionEnd hook: refresh the where-are-we
# ledger at session end so the NEXT session opens fresh.
#
# This is the END-of-session counterpart to inject-where-are-we.sh (SessionStart):
#   - SessionStart RENDERS synchronously from the existing ledger and spawns a
#     DETACHED refresh only when the ledger is already stale (next-session-warmup).
#     - SessionEnd (here) refreshes the ledger unless a collection started in the
#     last 30 minutes, so the next session's SessionStart render is recent when that
#     collection succeeds. It runs collect.mjs DETACHED (setsid/double-fork via lib/detach.sh)
#     so session exit is not blocked; such a child survives the
#     hook's process-group teardown. The collector stamps the freshness marker
#     (mtime) the SessionStart render reads ONLY on success, so "refreshed Nh ago"
#     reflects this end-of-session refresh.
#
# Same gate + bypass model as inject-where-are-we.sh: HIMMEL_WHERE_ARE_WE must be
# set truthy in the shell that LAUNCHED Claude (a per-call prefix does NOT reach
# the hook). Default OFF (adopters see no change). Advisory only — it renders no
# context and touches no permissions.
#
# Wiring: himmel-ops plugin hooks.json SessionEnd (exec-if-exists), like
# inject-where-are-we.sh — editing .claude/settings.json directly is a HARD-vetoed
# self-mod. Coexists with any user-level SessionEnd hook (e.g. end-session-wiki);
# Claude Code runs all registered SessionEnd hooks.
#
# Test seams (used only by test-refresh-where-are-we-on-end.sh):
#   WHERE_ARE_WE_STATE_DIR            override the state dir (default $root/.where-are-we)
#   HIMMEL_WHERE_ARE_WE_COLLECT_CMD   override the refresh command (default node collect.mjs)
#   HIMMEL_WHERE_ARE_WE_TEST_DELAY    sleep N seconds at the START of the detached
#                                     child body. Proves the full-body detach keeps
#                                     the PARENT fast: a regression that un-detaches
#                                     the body would make this delay block teardown,
#                                     failing the fast-return assertion (Case 5).

set -euo pipefail

trap 'exit 0' ERR

if [ "${1:-}" != "__himmel_detached" ]; then
    if [ -t 0 ]; then :; else cat >/dev/null 2>&1 || true; fi
    # shellcheck source=/dev/null
    . "$(dirname "${BASH_SOURCE[0]}")/../lib/detach.sh"
    detach_queued where-are-we-on-end bash "$0" __himmel_detached
    exit 0
fi

if [ -n "${HIMMEL_WHERE_ARE_WE_TEST_DELAY:-}" ]; then
    sleep "$HIMMEL_WHERE_ARE_WE_TEST_DELAY"
fi

_wa_root="${HIMMEL_REPO:-}"
if [ -z "$_wa_root" ]; then
    _wa_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && git rev-parse --show-toplevel 2>/dev/null) || _wa_root=""
fi
[ -n "$_wa_root" ] || exit 0

if [ -f "$_wa_root/.env" ]; then
    # shellcheck source=/dev/null
    . "$(dirname "${BASH_SOURCE[0]}")/../lib/load-dotenv.sh"
    load_dotenv --root "$_wa_root" HIMMEL_WHERE_ARE_WE HIMMEL_WHERE_ARE_WE_STALE_HOURS || true
fi

_wa_truthy() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ""|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}
_wa_truthy "${HIMMEL_WHERE_ARE_WE:-}" || exit 0

# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/../lib/resolve-node.sh"
_wa_node="$(resolve_node)" || exit 0

_wa_dir="${WHERE_ARE_WE_STATE_DIR:-$_wa_root/.where-are-we}"
_wa_ledger="$_wa_dir/ledger.jsonl"
_wa_marker="$_wa_dir/.refreshed-at"
mkdir -p "$_wa_dir" 2>/dev/null || exit 0

_wa_attempt="$_wa_dir/.refresh-started-at"
if [ -e "$_wa_attempt" ] && [ -n "$(find "$_wa_attempt" -mmin -30)" ]; then
    exit 0
fi
touch "$_wa_attempt" 2>/dev/null || true

_wa_rc=0
if [ -n "${HIMMEL_WHERE_ARE_WE_COLLECT_CMD:-}" ]; then
    bash -c "$HIMMEL_WHERE_ARE_WE_COLLECT_CMD" || _wa_rc=$?
else
    "$_wa_node" "$_wa_root/scripts/where-are-we/collect.mjs" --ledger "$_wa_ledger" --marker "$_wa_marker" || _wa_rc=$?
fi

exit "$_wa_rc"
