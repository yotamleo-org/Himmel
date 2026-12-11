#!/usr/bin/env bash
# Usage: state-ledger.sh run
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${LEDGER_STATE_DIR:-${HOME:-}/.himmel/state}"
LOG="$STATE_DIR/state-ledger.log"
ALERT="${LEDGER_ALERT:-$HERE/../luna/cadence-alert.sh}"
TO="${LEDGER_TIMEOUT:-timeout}"

resolve_cli() {
    local common
    if [ -n "${LEDGER_CLI:-}" ]; then
        [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] || { echo "state-ledger: LEDGER_CLI is honoured only under HIMMEL_TEST_FIXTURE=1" >&2; return 1; }
        printf '%s' "$LEDGER_CLI"; return 0
    fi
    common="$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    printf '%s/scripts/state/himmel-state.mjs' "$(dirname "$common")"
}

resolve_bucket() {
    local root slug common
    if [ -n "${HIMMEL_BUCKET_DIR:-}" ]; then printf '%s' "$HIMMEL_BUCKET_DIR"; return 0; fi
    # shellcheck source=../lib/load-dotenv.sh
    . "$HERE/../lib/load-dotenv.sh" || return 1
    # shellcheck source=../lib/user-slug.sh
    . "$HERE/../lib/user-slug.sh" || return 1
    # shellcheck source=../lib/handover-path.sh
    . "$HERE/../lib/handover-path.sh" || return 1
    load_dotenv --root "$(_load_dotenv_primary_for "$HERE/../..")" HANDOVER_DIR USER_SLUG >/dev/null 2>&1 || true
    root="$(handover_root 2>/dev/null)" || return 1
    slug="$(cd "$HERE/../.." && user_slug 2>/dev/null)" || return 1
    common="$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    printf '%s/%s/%s' "$root" "$slug" "$(basename "$(dirname "$common")")"
}

step() {
    local id="$1" out rc
    shift
    out="$("$TO" 300 "$@" 2>&1 </dev/null)"; rc=$?
    { printf '== %s %s rc=%s\n' "$(date -u +%FT%TZ)" "$id" "$rc"; printf '%s\n' "$out" | tail -n 20; } >> "$LOG" 2>/dev/null
    [ "$rc" -eq 0 ] || FAILED="${FAILED:+$FAILED; }$id rc=$rc: $(printf '%s' "$out" | tail -n 1)"
}

FAILED=""

cmd_run() {
    local cli bucket lock_rc
    mkdir -p "$STATE_DIR" || return 1
    command -v node >/dev/null 2>&1 || { echo "state-ledger: FAILED node is not installed" >&2; return 1; }
    command -v flock >/dev/null 2>&1 || { echo "state-ledger: FAILED the file-lock tool is not installed" >&2; return 1; }
    # prim-ok: one non-blocking lock held on fd 8 for the whole pass, so two runs never append the same events twice
    exec 8>"$STATE_DIR/state-ledger.lock"
    # prim-ok: a pass in flight owns the ledger; a second one exits quietly
    flock -n 8; lock_rc=$?
    case "$lock_rc" in 0) ;; 1) return 0 ;; *) echo "state-ledger: FAILED the lock could not be taken (rc=$lock_rc)" >&2; return 1 ;; esac
    [ ! -f "$LOG" ] || [ "$(wc -c < "$LOG")" -lt 1000000 ] || mv -f "$LOG" "$LOG.prev"
    cli="$(resolve_cli)" || { echo "state-ledger: cannot resolve the primary checkout" >&2; return 1; }
    bucket="$(resolve_bucket)" || bucket=""
    step backup node "$cli" backup
    if [ -z "$bucket" ]; then
        FAILED="${FAILED:+$FAILED; }export: no handover bucket resolved"
    else
        step export node "$cli" export "$bucket/state-ledger"
    fi
    if [ -n "$FAILED" ]; then
        echo "state-ledger: FAILED $FAILED" >&2
        CADENCE_ALERT_SEVERITY=CRITICAL bash "$ALERT" fail state-ledger "$FAILED" "$LOG" || true
        return 1
    fi
    bash "$ALERT" clear state-ledger >/dev/null 2>&1 || true
    return 0
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    *) echo "Usage: state-ledger.sh run" >&2; exit 64 ;;
esac
