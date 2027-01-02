#!/usr/bin/env bash
# failure-route-notify.sh — the failure router's door to the running chief and the release manager.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || COMMON=""
ROOT="$(dirname "${COMMON:-$HERE/../../../.git}")"
ALERT="$ROOT/scripts/luna/cadence-alert.sh"
LOG="${HOME:-}/.claude/failure-review-cadence/failure-review-cadence.log"

alert() { bash "$ALERT" fail failure-review-route "$1" "$LOG" "$2" "$3" >/dev/null 2>&1 || true; }

refused_as_test() {
    local rc=0
    bash "$HERE/../../lib/test-run-guard" check "$@" || rc=$?
    [ "$rc" = 77 ]
}

cmd_chief() {
    local text="${1:-}" t3_rc=3 target=(--real failure-route-notify-chief)
    [ -n "$text" ] || { echo "ERR failure-route-notify: chief needs a text" >&2; return 64; }
    # shellcheck source=../../lib/merge-block-alert.sh
    if . "$HERE/../../lib/merge-block-alert.sh"; then
        t3_rc=0
        MERGE_BLOCK_ALERT_TIMEOUT_SECS=25 chief_alert_t3 "$text" || t3_rc=$?
    fi
    case "$t3_rc" in
        0|77) return "$t3_rc" ;;
        1) alert "no chief was told: $text" "the T3 send could not be confirmed" "read the digest and the router log"; return 1 ;;
    esac
    [ -z "${BRIDGE_ROOT:-}" ] || target=(failure-route-notify-chief "$BRIDGE_ROOT")
    if refused_as_test "${target[@]}"; then return 77; fi
    alert "no chief is live to tell: $text" "no T3 Code thread is registered as the live chief" "read the digest and the router log"
    return 1
}

cmd_intake() {
    local key="${1:-}" why="${2:-}" rel jira=() out
    [ -n "$key" ] && [ -n "$why" ] || { echo "ERR failure-route-notify: intake needs a key and a why" >&2; return 64; }
    if [ -z "${FAILURE_ROUTE_JIRA:-}" ] && refused_as_test --real failure-route-notify-intake; then return 77; fi
    cd "$ROOT" 2>/dev/null || return 1
    # shellcheck disable=SC1091
    if . "$ROOT/scripts/lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR USER_SLUG 2>/dev/null || true; fi
    if [ -n "${FAILURE_ROUTE_JIRA:-}" ]; then jira=("$FAILURE_ROUTE_JIRA"); else jira=(node "$ROOT/scripts/jira/dist/index.js"); fi
    rel="$("${jira[@]}" versions 2>/dev/null | awk -F'\t' '$2 == "false" && $4 == "false" { print $1; exit }')"
    if [ -z "$rel" ]; then
        alert "the failure review filed $key but found no unreleased version to request its INTAKE into" \
            "jira versions listed none" "request INTAKE for $key by hand"
        return 1
    fi
    if ! out="$("${jira[@]}" release request "$rel" --verb INTAKE --key "$key" --from backlog --to "$rel" --why "$why" 2>&1)"; then
        alert "the failure review filed $key but its INTAKE request into $rel failed" \
            "$(printf '%s' "$out" | head -n 1)" "request INTAKE for $key by hand"
        return 1
    fi
    printf '%s\n' "$out"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    chief|console) cmd_chief "$@" ;;
    intake) cmd_intake "$@" ;;
    *) echo "Usage: failure-route-notify.sh <chief <text> | intake <key> <why>>" >&2; exit 64 ;;
esac
