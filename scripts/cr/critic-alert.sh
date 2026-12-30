#!/usr/bin/env bash
# critic_loud_alert <class> <kind> <message...>
# A CR_CRITIC_ALERT_CMD sender receives the argument notification and the variables
# TG_REPO_NAME, TG_NOTIFICATION_TYPE, TG_KIND and TG_MESSAGE.

_cra_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

critic_loud_alert() {
    local class="${1:-alert}" kind="${2:-critic-no-review}" msg text repo_name by_row=0
    shift 2 || shift $#
    msg="$(printf '%s' "$*" | tr '\000-\011\013-\037' ' ' | sed -E 's/sk-ant-[A-Za-z0-9_-]+/[key]/g')"
    echo "CRITIC-ALERT ($class): $msg" >&2
    repo_name="$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")"  # swallow-ok: the repo name only labels the message
    text="$msg"
    case "$(printf '%s' "$repo_name" | tr '[:upper:]' '[:lower:]')" in
        *salus*) text="A critic alert ($class) in $repo_name: content redacted (salus)" ;;
    esac
    # A missing review is the chief's: where the chief has an inbox it is an alert row, told once per cause.
    [ "$kind" != critic-no-review ] || [ -n "${CR_CRITIC_ALERT_CMD:-}" ] || [ ! -f "${HOME:-}/.himmel/state/chief-inbox.tsv" ] || by_row=1
    if (
        for v in $(compgen -e); do
            case "$v" in ANTHROPIC_*|LQ_API_*|CLAUDE_CODE_OAUTH_TOKEN) unset "$v" ;; esac
        done
        export TG_REPO_NAME="$repo_name" TG_NOTIFICATION_TYPE="critic $class" TG_KIND="$kind" TG_MESSAGE="$text"
        [ -z "${CR_CRITIC_ALERT_CMD:-}" ] || exec "$CR_CRITIC_ALERT_CMD" notification
        if [ "$by_row" = 1 ]; then
            CADENCE_ALERT_KIND="$kind" CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 exec bash "$_cra_dir/../luna/cadence-alert.sh" \
                fail "$(_cra_worker)" "a change got no review ($class)" "" "$text" "run the review again once a critic answers"
        fi
        # shellcheck source=scripts/lib/merge-block-alert.sh
        . "$_cra_dir/../lib/merge-block-alert.sh" || exit 1
        chat="$(_mba_operator_chat)" || exit 1
        [ -n "$chat" ] || exit 1
        _mba_send "$chat" "$text" "$kind"
    ) </dev/null >/dev/null 2>&1; then
        [ "$by_row" = 0 ] || return 0
    else
        echo "critic-alert: the Telegram send failed (the CRITIC-ALERT line above stands)" >&2
        # the row may have left the words out for a secret in them, so this inbox gets none either
        [ "$by_row" = 0 ] || text="a change got no review ($class)"
    fi
    # Without that inbox each one is told as before, and its row is kept for the page.
    [ "$kind" != critic-no-review ] || [ -n "${CR_CRITIC_ALERT_CMD:-}" ] || [ "$by_row" = 1 ] \
        || bash "$_cra_dir/../luna/cadence-alert.sh" noted "$(_cra_worker)" "a change got no review ($class)" "" </dev/null >/dev/null 2>&1
    _cra_route_chief "$(printf '%s' "$text" | tr '\n' ' ')" || echo "critic-alert: no chief inbox reached (HIMMEL_CONSOLE_NAME unset or its inbox absent)" >&2
    return 0
}

# The change under review, as the name its alert row has.
_cra_worker() {
    local common repo change id
    common="$(git -C "${REVIEW_ROOT:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common="$(pwd)/."  # swallow-ok: outside a repository the folder's name is read
    repo="$(basename "$(dirname "$common")" | tr -c 'A-Za-z0-9_\n-' '_')"
    change="${CR_TARGET_BRANCH:-${REVIEW_BRANCH:-${CR_TARGET_PR:-unknown}}}"
    id="$(printf '%s' "$change" | cksum | cut -d' ' -f1)"
    case "$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')" in
        *salus*) printf 'critic-review/private-%s' "$id" ;;
        *) printf 'critic-review/%s-%s-%s' "$repo" "$(printf '%s' "$change" | tr -c 'A-Za-z0-9_-' '_')" "$id" ;;
    esac
}

# This change has its review, so the alert about the missing one is over.
critic_alert_over() {
    bash "$_cra_dir/../luna/cadence-alert.sh" clear "$(_cra_worker)" </dev/null >/dev/null 2>&1
}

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
