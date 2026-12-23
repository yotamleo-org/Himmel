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
    bash "$HERE/../../lib/test-run-guard" check --real "$1" || rc=$?
    [ "$rc" = 77 ]
}

live_chief() {
    local line slug age st best="" best_age=-1
    while IFS= read -r line; do
        case "$line" in slug=*) ;; *) continue ;; esac
        slug="${line#slug=}"; slug="${slug%% *}"
        age="${line#*age=}"; age="${age%%s *}"
        st="${line##*status=}"
        case "$slug" in *-console|*-chief) ;; *) continue ;; esac
        case "$st" in OK|'IDLE-HELD?') ;; *) continue ;; esac
        [[ "$age" =~ ^[0-9]+$ ]] || continue
        if [ "$best_age" -lt 0 ] || [ "$age" -lt "$best_age" ]; then best="${slug##*__}"; best_age="$age"; fi
    done < <(if [ -n "${FAILURE_ROUTE_SWEEP_CMD:-}" ]; then "$FAILURE_ROUTE_SWEEP_CMD" 2>/dev/null
             else bash "$ROOT/scripts/handover/queue-lock.sh" status --sweep 2>/dev/null; fi)
    printf '%s' "$best"
}

t3_chief_send() {
    local text="$1" dir f thread send
    if [ -z "${FAILURE_ROUTE_T3_SEND:-}" ] && refused_as_test failure-route-notify-t3; then return 1; fi
    send="${FAILURE_ROUTE_T3_SEND:-$ROOT/scripts/t3/t3-send.sh}"
    dir="${FAILURE_ROUTE_CONSOLES_DIR:-${BRIDGE_ROOT:-${HOME:-}/.claude/handover/bridge}/consoles}"
    for f in "$dir"/*.t3.json; do
        [ -f "$f" ] || continue
        thread="$(sed -n 's/.*"thread" *: *"\([0-9a-f-]\{36\}\)".*/\1/p' "$f" | head -n 1)"
        [ -n "$thread" ] || continue
        if printf '%s' "$text" | bash "$send" "$thread" - >/dev/null 2>&1; then return 0; fi
    done
    return 1
}

cmd_chief() {
    local text="${1:-}" chief
    [ -n "$text" ] || { echo "ERR failure-route-notify: chief needs a text" >&2; return 64; }
    if [ -z "${FAILURE_ROUTE_INBOX_SEND:-}" ] && refused_as_test failure-route-notify-chief; then return 77; fi
    if t3_chief_send "$text"; then return 0; fi
    chief="$(live_chief)"
    if [ -z "$chief" ]; then
        alert "no chief is live to tell: $text" "no held *-chief or *-console queue lock" "read the digest and the router log"
        return 1
    fi
    if ! bash "${FAILURE_ROUTE_INBOX_SEND:-$ROOT/scripts/handover/chief-kit/inbox-send.sh}" "$chief" "$text"; then
        alert "the chief line to $chief was not sent: $text" "inbox-send failed" "read the digest"
        return 1
    fi
}

cmd_live_chief() {
    local chief
    chief="$(live_chief)"
    [ -n "$chief" ] || return 1
    printf '%s\n' "$chief"
}

cmd_intake() {
    local key="${1:-}" why="${2:-}" rel jira=() out
    [ -n "$key" ] && [ -n "$why" ] || { echo "ERR failure-route-notify: intake needs a key and a why" >&2; return 64; }
    if [ -z "${FAILURE_ROUTE_JIRA:-}" ] && refused_as_test failure-route-notify-intake; then return 77; fi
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
    live-chief) cmd_live_chief ;;
    *) echo "Usage: failure-route-notify.sh <chief <text> | intake <key> <why> | live-chief>" >&2; exit 64 ;;
esac
