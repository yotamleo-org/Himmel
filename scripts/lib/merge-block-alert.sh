#!/usr/bin/env bash
# scripts/lib/merge-block-alert.sh — the ONE operator alert for "GitHub blocks
# this merge".
#
# WHY: a merge/CI-watch path that GitHub blocks (a required check FAILED or never
# reported, a required review outstanding, a ruleset refusing) used to end in a
# generic exit and silence — or, worse, a retry. Every such path now fails fast
# and calls merge_block_alert ONCE, which prints one `MERGE-BLOCKED` line naming
# the rule and sends ONE Telegram DM to the operator through the existing bridge
# reply path (scripts/telegram/chief-route.ts reply -> replyViaOutbox), so the
# alert lands in the same outbox every other bridge reply uses — no new session
# format.
#
#   merge_block_alert <owner/repo> <pr-number> <head-sha> <rule text...>
#
# Always returns 0. A delivery failure NEVER changes the caller's exit code: the
# alert is an addition to the verdict, not part of it.
#
# Dedupe: one DM per (repo, PR, head). The sentinel is created atomically
# (noclobber) BEFORE the send so two racing watchers cannot both send, and is
# removed again if the send fails so a later run may retry — the operator still
# receives at most one. A new head is a new PR state and alerts again.
#
# Seams (hermetic suites; a caller who can set these can already set PATH):
#   MERGE_BLOCK_ALERT_DIR   sentinel directory (default <git common dir>/himmel-merge-block-alert)
#   MERGE_BLOCK_ALERT_CMD   replaces the sender; called as `$CMD <chat_id> <text>`
#   TELEGRAM_ACCESS_PATH    access.json to read the operator id from (gate.ts's own override)
#   MERGE_BLOCK_ALERT_TIMEOUT_SECS  bound on the sender or the bun send (default 30)
#
# Under HIMMEL_TEST_FIXTURE=1 the DEFAULT sender refuses unless BRIDGE_ROOT names
# a sandbox — a suite that reaches this by accident must not DM the operator
# (same guard restart-bridge.sh carries). The chief-
# routing path (_mba_route_chief) carries the same refusal, keyed on
# MERGE_WATCH_ALERT_BRIDGE_ROOT/BRIDGE_ROOT — a fixture suite must not write
# into a real chief's live bridge inbox either.
#
# A refused send is neither delivered nor failed. _mba_send returns 0 and sets
# _MBA_REFUSED=1 (each call resets it): an in-process caller reads the flag right
# after a 0 and records nothing, no sent marker and no failure. A caller that is
# its own process carries the refusal across the boundary as exit 77.
#

_MBA_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_mba_operator_chat() {
    local access="${TELEGRAM_ACCESS_PATH:-$HOME/.claude/channels/telegram/access.json}"
    [ -r "$access" ] && command -v jq >/dev/null 2>&1 || return 1
    jq -r '[.allowFrom[]? | tostring | select(test("^[1-9][0-9]*$"))] | first // empty' "$access" 2>/dev/null
}

_mba_send() {
    local chat="$1" text="$2" kind="${3:-}"
    _MBA_REFUSED=0
    local tmo=""
    command -v timeout >/dev/null 2>&1 && tmo="timeout -k 5 ${MERGE_BLOCK_ALERT_TIMEOUT_SECS:-30}"
    if [ -n "${MERGE_BLOCK_ALERT_CMD:-}" ]; then
        # shellcheck disable=SC2086  # $tmo is deliberately word-split ("" or "timeout N")
        $tmo "$MERGE_BLOCK_ALERT_CMD" "$chat" "$text" ${kind:+"$kind"}
        return
    fi
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${BRIDGE_ROOT:-}" ]; then
        _MBA_REFUSED=1
        return 0
    fi
    command -v bun >/dev/null 2>&1 || return 1
    local guard_rc=0
    bash "$_MBA_LIB_DIR/test-run-guard" check --quiet --tool bun merge-block-alert || guard_rc=$?
    [ "$guard_rc" != 77 ] || { _MBA_REFUSED=1; return 0; }
    # shellcheck disable=SC2086  # $tmo is deliberately word-split ("" or "timeout N")
    $tmo bun "$_MBA_LIB_DIR/../telegram/chief-route.ts" reply ${kind:+--kind "$kind"} "$chat" "$text" >/dev/null 2>&1
}

_mba_sentinel_dir() {
    local dir="${MERGE_BLOCK_ALERT_DIR:-}"
    if [ -z "$dir" ]; then
        dir=$(git rev-parse --git-common-dir 2>/dev/null) || return 1
        dir="$dir/himmel-merge-block-alert"
    fi
    printf '%s\n' "$dir"
}

_mba_sentinel_path() {
    local dir
    dir=$(_mba_sentinel_dir) || return 1
    printf '%s/%s__%s__%s%s\n' "$dir" "${1//\//_}" "$2" "$3" "${4:-}"
}

merge_block_alert() {
    local repo="${1:-}" pr="${2:-}" head="${3:-}"
    shift 3 2>/dev/null || shift $#
    local rule="$*"
    local short="${head:0:12}"
    echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2

    case "$repo$pr$head" in *[!A-Za-z0-9._/-]*|'') return 0 ;; esac
    [ -n "$repo" ] && [ -n "$pr" ] && [ -n "$head" ] || return 0

    mkdir -p "$(_mba_sentinel_dir)" 2>/dev/null || return 0
    local sentinel
    sentinel=$(_mba_sentinel_path "$repo" "$pr" "$head") || return 0
    ( set -o noclobber; : > "$sentinel" ) 2>/dev/null || return 0

    local chat
    chat=$(_mba_operator_chat) || chat=""
    if [ -z "$chat" ]; then
        rm -f "$sentinel" 2>/dev/null
        echo "merge-block-alert: no operator chat id readable — DM not sent (the line above is the only alert)" >&2
        return 0
    fi
    local send_rc=0
    _mba_send "$chat" "MERGE-BLOCKED ${repo}#${pr} @${short}: ${rule}" merge-blocked || send_rc=$?
    if [ "$send_rc" != 0 ]; then
        rm -f "$sentinel" 2>/dev/null
        echo "merge-block-alert: DM delivery failed — exit code unchanged" >&2
    elif [ "${_MBA_REFUSED:-0}" = 1 ]; then
        rm -f "$sentinel" 2>/dev/null
        echo "merge-block-alert: refused by the test guard, nothing sent" >&2
    fi
    return 0
}

# shellcheck source=./go-gate.sh
# shellcheck disable=SC1091
. "$_MBA_LIB_DIR/go-gate.sh" 2>/dev/null || chief_worker() {
    case "$(printf '%s' "${HIMMEL_CONSOLE_LEG:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}

_mba_chief_inbox_path() {
    local root="$1" name="$2"
    [ -n "$name" ] || return 1
    case "$name" in
        *[/\\]*|*..*) return 1 ;;
        *[[:space:]]*) return 1 ;;
    esac
    printf '%s/consoles/%s.md' "$root" "$name"
}

_mba_append_if_exists() {
    local file="$1" line="$2" node
    # shellcheck source=./resolve-node.sh
    # shellcheck disable=SC1091
    node=$(. "$_MBA_LIB_DIR/resolve-node.sh" 2>/dev/null && resolve_node) || return 1
    [ -n "$node" ] || return 1
    _MBA_APPEND_FILE="$file" _MBA_APPEND_LINE="$line" "$node" -e '
        const fs = require("fs");
        const file = process.env._MBA_APPEND_FILE;
        const line = process.env._MBA_APPEND_LINE;
        let fd;
        try {
            fd = fs.openSync(file, fs.constants.O_WRONLY | fs.constants.O_APPEND);
        } catch (e) {
            process.exit(1);
        }
        try {
            // fs.writeSync can write fewer bytes than requested;
            // appendFileSync on the same fd loops until the whole buffer
            // is written (reuses that fd existing flags, no new O_CREAT).
            fs.appendFileSync(fd, line + "\n");
        } finally {
            fs.closeSync(fd);
        }
    ' 2>/dev/null
}

_mba_route_chief() {
    local repo="$1" pr="$2" name="$3" text="$4"
    local root file
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-}" ] && [ -z "${BRIDGE_ROOT:-}" ]; then
        return 0
    fi
    root="${MERGE_WATCH_ALERT_BRIDGE_ROOT:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}}"
    local guard_rc=0
    bash "$_MBA_LIB_DIR/test-run-guard" check --quiet merge-watch-route "$root" || guard_rc=$?
    [ "$guard_rc" != 77 ] || return 1
    file=$(_mba_chief_inbox_path "$root" "$name") || return 1
    local folded
    folded=$(printf '%s' "$text" | tr '\n' ' ')
    local line
    line=$(printf -- '- %s [merge-watch %s#%s] %s' "$(date +%H:%M)" "$repo" "$pr" "$folded")
    _mba_append_if_exists "$file" "$line"
}

merge_watch_alert() {
    local red=0
    if [ "${1:-}" = "--red" ]; then red=1; shift; fi
    local repo="${1:-}" pr="${2:-}" head="${3:-}"
    shift 3 2>/dev/null || shift $#
    local rule="$*"
    local short="${head:0:12}"

    case "$repo$pr$head" in *[!A-Za-z0-9._/-]*|'') merge_block_alert "$repo" "$pr" "$head" "$rule"; return 0 ;; esac
    if [ -z "$repo" ] || [ -z "$pr" ] || [ -z "$head" ]; then
        merge_block_alert "$repo" "$pr" "$head" "$rule"
        return 0
    fi

    if [ "$red" = 1 ] && [ "${MERGE_WATCH_POST_GO:-}" != "1" ] && git merge-base --is-ancestor "$head" HEAD 2>/dev/null; then
        echo "MERGE-BLOCKED ${repo}#${pr} @${short}: ${rule} (your own PR's watch: not sent)" >&2
        if [ "${HIMMEL_TEST_FIXTURE:-}" != "1" ] || [ -n "${MERGE_BLOCK_ALERT_DIR:-}" ]; then
            local lane=unmarked author
            if chief_worker; then lane=leg; fi
            if mkdir -p "$(_mba_sentinel_dir)" 2>/dev/null && author=$(_mba_sentinel_path "$repo" "$pr" "$head" .author); then
                ( set -o noclobber; printf 'lane=%s cwd=%s at=%s\n' "$lane" "$PWD" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$author" ) 2>/dev/null || true
            fi
        fi
        return 0
    fi

    if chief_worker && [ "${MERGE_WATCH_POST_GO:-}" != "1" ]; then
        if [ "$red" = 1 ]; then
            echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2
            return 0
        fi
    elif chief_worker; then
        local key
        if mkdir -p "$(_mba_sentinel_dir)" 2>/dev/null && key=$(_mba_sentinel_path "$repo" "$pr" "$head" .watch); then
            if ( set -o noclobber; : > "$key" ) 2>/dev/null; then
                if _mba_route_chief "$repo" "$pr" "${HIMMEL_CONSOLE_NAME:-}" "MERGE-BLOCKED ${repo}#${pr} @${short}: ${rule}"; then
                    echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2
                    return 0
                fi
                rm -f "$key" 2>/dev/null
            elif [ -e "$key" ]; then
                echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2
                return 0
            fi
        fi
    fi

    merge_block_alert "$repo" "$pr" "$head" "$rule"
    return 0
}
