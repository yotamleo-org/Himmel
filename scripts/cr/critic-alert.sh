#!/usr/bin/env bash
# critic-alert.sh — the loud Telegram alert for a Claude critic (decision 1084).
#
#   critic_loud_alert <class> <kind> <message...>
#
# Sent EVERY time, never deduplicated: a Claude critic that runs because codex is
# exhausted, and a critic that tried to use the subscription, are both events the
# operator must see each time they happen. <kind> is the router's message kind:
# critic-floor-only when the Claude floor reviewed the PR (a monitor line, the alerts
# chat), critic-no-review when no critic answered (an escalate line, the errors group).
# The line goes through the bridge reply path (merge-block-alert.sh _mba_send ->
# chief-route.ts reply --kind <kind> <operator chat>), whole: the router splits a long
# line into parts. A salus repo's line carries no content. Every API key variable is
# removed from the sender's environment. The line always goes to stderr as well, so a
# failed send is never silent, and one line goes to the chief's bridge inbox
# (_cra_route_chief below).
#
# Seam: CR_CRITIC_ALERT_CMD replaces the sender; it runs as `$CMD notification`
# with TG_REPO_NAME, TG_NOTIFICATION_TYPE ("critic <class>"), TG_KIND and TG_MESSAGE
# in its environment (the HIMMEL_API_ALERT_CMD shape). The default sender refuses a
# test fixture or a test on the station (_mba_send's own guards).
#
# Sourceable: functions only, always returns 0. bash 3.2-safe.

_cra_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

critic_loud_alert() {
    local class="${1:-alert}" kind="${2:-critic-no-review}" msg text repo_name
    shift 2 || shift $#
    msg="$(printf '%s' "$*" | tr '\000-\011\013-\037' ' ' | sed -E 's/sk-ant-[A-Za-z0-9_-]+/[key]/g')"
    echo "CRITIC-ALERT ($class): $msg" >&2
    repo_name="$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")"  # swallow-ok: the repo name only labels the message
    text="$msg"
    case "$(printf '%s' "$repo_name" | tr '[:upper:]' '[:lower:]')" in
        *salus*) text="A critic alert ($class) in $repo_name: content redacted (salus)" ;;
    esac
    (
        for v in $(compgen -e); do
            case "$v" in ANTHROPIC_*|LQ_API_*|CLAUDE_CODE_OAUTH_TOKEN) unset "$v" ;; esac
        done
        export TG_REPO_NAME="$repo_name" TG_NOTIFICATION_TYPE="critic $class" TG_KIND="$kind" TG_MESSAGE="$text"
        [ -z "${CR_CRITIC_ALERT_CMD:-}" ] || exec "$CR_CRITIC_ALERT_CMD" notification
        # shellcheck source=scripts/lib/merge-block-alert.sh
        . "$_cra_dir/../lib/merge-block-alert.sh" || exit 1
        chat="$(_mba_operator_chat)" || exit 1
        [ -n "$chat" ] || exit 1
        _mba_send "$chat" "$text" "$kind"
    ) </dev/null >/dev/null 2>&1 || echo "critic-alert: the Telegram send failed (the CRITIC-ALERT line above stands)" >&2
    _cra_route_chief "$(printf '%s' "$msg" | tr '\n' ' ')" || echo "critic-alert: no chief inbox reached (HIMMEL_CONSOLE_NAME unset or its inbox absent)" >&2
    return 0
}

# One line to the chief's bridge inbox (<bridge root>/consoles/<HIMMEL_CONSOLE_NAME>.md),
# the path merge-block-alert.sh routes a merge-watch red through; the inbox is
# appended to only when it already exists. BRIDGE_ROOT is the seam.
_cra_route_chief() {
    local root file guard_rc=0
    [ -r "$_cra_dir/../lib/merge-block-alert.sh" ] || return 1
    # shellcheck source=scripts/lib/merge-block-alert.sh
    . "$_cra_dir/../lib/merge-block-alert.sh"
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${BRIDGE_ROOT:-}" ]; then return 0; fi
    root="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}"
    bash "$_cra_dir/../lib/test-run-guard" check --quiet critic-alert-route "$root" || guard_rc=$?
    [ "$guard_rc" != 77 ] || return 0
    file=$(_mba_chief_inbox_path "$root" "${HIMMEL_CONSOLE_NAME:-}") || return 1
    _mba_append_if_exists "$file" "$(printf -- '- %s [critic-alert] CRITIC-ALERT: %s' "$(date +%H:%M)" "$1")"
}
