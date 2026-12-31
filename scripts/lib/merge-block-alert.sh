#!/usr/bin/env bash
# scripts/lib/merge-block-alert.sh — the ONE alert for "GitHub blocks this merge".
#
# WHY: a merge/CI-watch path that GitHub blocks (a required check FAILED or never
# reported, a required review outstanding, a ruleset refusing) fails fast and calls
# merge_block_alert ONCE. It always prints one `MERGE-BLOCKED` line naming the
# rule, then reaches exactly one recipient:
#   1. nobody, for a transient exit-5 read check-ci marked for this head (below);
#   2. the live T3 chief for the project, when there is one;
#   3. the registered T3 chief (chief-route.ts t3-register), using the worker's console name or the PR's
#      fleet owner, then the newest registered chief when the worker is unnamed;
#   4. otherwise, or after an unconfirmed T3 send, the operator, ONE Telegram DM
#      (scripts/telegram/chief-route.ts reply -> replyViaOutbox).
#
#   merge_block_alert <owner/repo> <pr-number> <head-sha> <rule text...>
#
# Always returns 0. A delivery failure NEVER changes the caller's exit code: the
# alert is an addition to the verdict, not part of it.
#
# Seams (hermetic suites; a caller who can set these can already set PATH):
#   MERGE_BLOCK_ALERT_DIR   sentinel directory (default <git common dir>/himmel-merge-block-alert)
#   MERGE_BLOCK_ALERT_CMD   replaces the sender; called as `$CMD <chat_id> <text>`
#   TELEGRAM_ACCESS_PATH    access.json to read the operator id from (gate.ts's own override)
#   MERGE_BLOCK_ALERT_TIMEOUT_SECS  bound on the sender and each T3 send (default 30)
#   MERGE_BLOCK_ALERT_T3_SEND  replaces t3-send.sh for the send to a registered chief
#   MERGE_BLOCK_ALERT_PR_BRANCH_CMD  replaces the PR head-branch read; called as `$CMD <owner/repo> <pr>`
#                           (under HIMMEL_TEST_FIXTURE=1 the default read never reaches GitHub)
#   MERGE_BLOCK_ALERT_HANDOVER_DIR  replaces the handover root (default handover_root) whose <chief>.fleet.json manifests name each
#                           worker's doc; a doc's resume_cwd names the worktree of the branch, else a lane-t3 doc with none
#                           matches by the ticket key in its file name (newest 30 manifests, at most two directory
#                           levels below the root; an exact match wins over a key match, then the newest manifest)
#   MERGE_WATCH_ALERT_BRIDGE_ROOT
#                           the bridge root _mba_live_chief reads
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

_MBA_TRANSIENT_TTL=600
merge_block_transient() {
    local op="${1:-}" repo="${2:-}" pr="${3:-}" head="${4:-}" marker
    case "$repo$pr$head" in *[!A-Za-z0-9._/-]*|'') return 0 ;; esac
    [ -n "$repo" ] && [ -n "$pr" ] && [ -n "$head" ] || return 0
    marker=$(_mba_sentinel_path "$repo" "$pr" "$head" .transient) || return 0
    case "$op" in
        clear) rm -f "$marker" 2>/dev/null ;;
        set)
            mkdir -p "$(_mba_sentinel_dir)" 2>/dev/null || return 0
            printf 'ppid=%s at=%s\n' "$PPID" "$(date +%s)" > "$marker" 2>/dev/null
            ;;
    esac
    return 0
}

_mba_transient_bound() {
    local marker="$1" line re='^ppid=([0-9]{1,10}) at=([0-9]{1,12})$' bound_rc=1 age
    [ -f "$marker" ] || return 1
    case "$marker" in "$(_mba_sentinel_dir)"/*) ;; *) return 1 ;; esac
    line=$(cat "$marker" 2>/dev/null)
    if [[ $line =~ $re ]] && [ "${BASH_REMATCH[1]}" = "$$" ]; then
        age=$(( $(date +%s) - 10#${BASH_REMATCH[2]} ))
        if [ "$age" -ge 0 ] && [ "$age" -lt "$_MBA_TRANSIENT_TTL" ]; then bound_rc=0; fi
    fi
    rm -f "$marker" 2>/dev/null
    return "$bound_rc"
}

_mba_t3_thread() {
    local file="$1/consoles/$2.t3.json" thread
    [ -f "$file" ] && command -v jq >/dev/null 2>&1 || return 1
    thread=$(jq -r '.thread // empty' "$file" 2>/dev/null) || return 1
    [ -n "$thread" ] || return 1
    ! jq -e --arg t "$thread" 'type == "array" and any(.[]; . == $t)' "$1/consoles/retired-chiefs.json" >/dev/null 2>&1 || return 1
    printf '%s\n' "$thread"
}

_mba_live_chief() {
    local name="${1:-}" root guard_rc=0 inbox next nextin L hops=0 seen=" "
    root=$(_mba_bridge_root) || return 1
    bash "$_MBA_LIB_DIR/test-run-guard" check --quiet merge-watch-route "$root" || guard_rc=$?
    [ "$guard_rc" != 77 ] || return 1
    L="$name"
    inbox=$(_mba_chief_inbox_path "$root" "$L") || return 1
    while [ "$hops" -lt 1000 ]; do
        next=""
        if [ -r "$inbox.handover" ]; then IFS= read -r next < "$inbox.handover" || true; fi
        next="${next#"${next%%[![:space:]]*}"}"; next="${next%"${next##*[![:space:]]}"}"
        [ -n "$next" ] || break
        nextin=$(_mba_chief_inbox_path "$root" "$next") || break
        case "$seen$L " in *" $next "*) break ;; esac
        [ -f "$nextin" ] || [ -f "$root/consoles/$next.t3.json" ] || break
        seen="$seen$L "; L="$next"; inbox="$nextin"; hops=$((hops + 1))
    done
    _mba_t3_thread "$root" "$L" >/dev/null || return 1
    printf '%s\n' "$L"
}

# name text -> one T3 message to that chief's registered thread; 0 only when t3-send confirms it.
_mba_send_thread() {
    local root="$1" name="$2" text="$3" thread common guard_rc=0
    bash "$_MBA_LIB_DIR/test-run-guard" check --quiet merge-watch-route "$root" || guard_rc=$?
    [ "$guard_rc" != 77 ] || return 1
    thread=$(_mba_t3_thread "$root" "$name") || return 1
    common=$(git -C "$_MBA_LIB_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
    printf '%s' "$text" | T3_SEND_PROJECT="${T3_SEND_PROJECT:-${common%/.git}}" T3_SEND_TIMEOUT=8 \
        _mba_bounded bash "${MERGE_BLOCK_ALERT_T3_SEND:-$_MBA_LIB_DIR/../t3/t3-send.sh}" \
        --refuse-settled --refuse-retired "$thread" - >/dev/null 2>&1
}

chief_alert_registered() {
    local root L
    if [ -n "${MERGE_BLOCK_ALERT_CMD:-}${HIMMEL_API_ALERT_CMD:-}" ] \
        && [ -z "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-}${BRIDGE_ROOT:-}" ]; then
        return 1
    fi
    root=$(_mba_bridge_root) || return 1
    L=$(_mba_live_chief "${HIMMEL_CONSOLE_NAME:-}") || { [ -z "${2:-}" ] && L=$(_mba_newest_live_chief); } || return 1
    _mba_send_thread "$root" "$L" "$1"
}

_mba_bridge_root() {
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-}" ] && [ -z "${BRIDGE_ROOT:-}" ]; then
        return 1
    fi
    printf '%s\n' "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}}"
}

# Prints the bridge root when it holds a T3 pointer this process may use. A suite that replaces
# a sender but names no bridge root gets none: on macOS the test guard would not refuse it.
_mba_t3_root() {
    local root guard_rc=0
    if [ -n "${FAILURE_ROUTE_INBOX_SEND:-}${MERGE_BLOCK_ALERT_CMD:-}${HIMMEL_API_ALERT_CMD:-}" ] \
        && [ -z "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-}${BRIDGE_ROOT:-}" ]; then
        return 1
    fi
    root=$(_mba_bridge_root) && [ -f "$root/consoles/live-chief.json" ] || return 1
    bash "$_MBA_LIB_DIR/test-run-guard" check --quiet merge-watch-route "$root" || guard_rc=$?
    [ "$guard_rc" != 77 ] || return 1
    printf '%s\n' "$root"
}

# 0 delivered, 3 no T3 route, 77 refused, 1 delivery failed or is unknown.
chief_alert_t3() {
    local root rc=0 path="$PATH:${HOME:-}/.bun/bin"
    root=$(_mba_t3_root) || return 3
    PATH="$path" command -v bun >/dev/null || return 3
    printf '%s' "$1" | PATH="$path" BRIDGE_ROOT="$root" bun --no-env-file "$_MBA_LIB_DIR/../telegram/live-chief.ts" alert \
        "${MERGE_BLOCK_ALERT_TIMEOUT_SECS:-30}" "${2:-}" >/dev/null 2>&1 || rc=$?
    case "$rc" in 0|3|77) return "$rc" ;; *) return 1 ;; esac
}

chief_alert() {
    local rc=0
    if [ -n "${2:-}" ]; then HIMMEL_CONSOLE_NAME="$2" chief_alert_registered "$1" named; return; fi
    chief_alert_t3 "$1" || rc=$?
    [ "$rc" = 3 ] || return "$rc"
    chief_alert_registered "$1"
}

_mba_t3_once() (
    local mark="$1"
    [ "${_mba_operator_only:-}" != 1 ] || return 3
    [ -e "$mark.t3-lock" ] || _mba_t3_root >/dev/null || return 3
    mkdir -p "$(_mba_sentinel_dir)" 2>/dev/null || return 3
    # shellcheck source=./prim.sh
    # shellcheck disable=SC1091
    . "$_MBA_LIB_DIR/prim.sh" || return 3
    with_lock "$mark.t3-lock" _mba_t3_locked "$@" || return 3
)

_mba_t3_locked() {
    local mark="$1" key="$2" prefix="$3" text="$4" rc=0 paged="${1%.watch-t3}"
    [ ! -e "$mark" ] || return 0
    chief_alert_t3 "$prefix ${text//$'\n'/ }" "$key" || rc=$?
    case "$rc" in
        0) : > "$mark" 2>/dev/null || true ;;
        1)
            if ( set -o noclobber; : > "$paged" ) 2>/dev/null; then _mba_page_operator "$paged" "$text"; fi
            if [ -e "$paged" ]; then : > "$mark" 2>/dev/null || true; fi ;;
        *) return 3 ;;
    esac
}

_mba_bounded() {
    if command -v timeout >/dev/null 2>&1; then
        timeout -k 5 "${MERGE_BLOCK_ALERT_TIMEOUT_SECS:-30}" "$@"
    else
        "$@"
    fi
}

_mba_pr_branch() {
    local repo="$1" pr="$2" out
    if [ -n "${MERGE_BLOCK_ALERT_PR_BRANCH_CMD:-}" ]; then
        out=$(_mba_bounded "$MERGE_BLOCK_ALERT_PR_BRANCH_CMD" "$repo" "$pr" 2>/dev/null </dev/null) || return 1
    elif [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ]; then
        return 1
    else
        out=$(_mba_bounded bash "$_MBA_LIB_DIR/gh-read.sh" pr view "$pr" -R "$repo" --json headRefName -q .headRefName 2>/dev/null </dev/null) || return 1
    fi
    out="${out%%$'\n'*}"
    [ -n "$out" ] || return 1
    printf '%s\n' "$out"
}

_mba_branch_owner() {
    local branch="$1" root="${MERGE_BLOCK_ALERT_HANDOVER_DIR:-}" want f doc cwd lane lower="" key_re name_re by_key="" found
    # shellcheck source=scripts/lib/handover-path.sh
    [ -n "$root" ] || root=$( . "$_MBA_LIB_DIR/handover-path.sh" 2>/dev/null && handover_root 2>/dev/null ) || root=""
    if [ ! -d "$root" ] || [ ! -r "$root" ] || [ ! -x "$root" ]; then
        echo "merge-block-alert: handover root unreadable, branch owner lookup skipped" >&2
        return 1
    fi
    [ -n "$branch" ] && command -v jq >/dev/null 2>&1 || return 1
    want="${branch//\//+}"
    name_re='^([a-z]+-[0-9]+)-n[0-9]+[a-z]*-t3-'
    lower=$(printf '%s' "$branch" | tr '[:upper:]' '[:lower:]')
    # shellcheck disable=SC2012  # manifest names are chief console names (alnum, - and _), never odd bytes
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        while IFS=$'\t' read -r lane doc; do
            [ -f "$doc" ] && [ -r "$doc" ] || continue
            found=0
            cwd=$(grep -m1 '^resume_cwd:' "$doc" 2>/dev/null) || found=$?
            if [ "$found" != 0 ]; then
                if [ "$found" = 1 ] && [ -z "$by_key" ] && [ "$lane" = t3 ] \
                    && [[ $(printf '%s' "${doc##*/}" | tr '[:upper:]' '[:lower:]') =~ $name_re ]]; then
                    key_re="(^|[^a-z0-9])${BASH_REMATCH[1]}(\$|[^a-z0-9])"
                    [[ $lower =~ $key_re ]] && by_key="$f"
                fi
                continue
            fi
            cwd="${cwd#resume_cwd:}"; cwd="${cwd#"${cwd%%[![:space:]]*}"}"; cwd="${cwd%"${cwd##*[![:space:]]}"}"
            [ "${cwd##*/}" = "$want" ] || continue
            f="${f##*/}"
            printf '%s\n' "${f%.fleet.json}"
            return 0
        done < <(jq -r '(.workers // .legs // [])[]? | select((.doc // "") != "") | "\(if (.lane // "") == "" then "-" else .lane end)\t\(.doc)"' "$f" 2>/dev/null)
    done < <(ls -t "$root"/*.fleet.json "$root"/*/*.fleet.json "$root"/*/*/*.fleet.json 2>/dev/null | head -30)
    [ -n "$by_key" ] || return 1
    by_key="${by_key##*/}"
    printf '%s\n' "${by_key%.fleet.json}"
    return 3
}

_mba_live_thread() {
    local root L
    root=$(_mba_bridge_root) && L=$(_mba_live_chief "$1") && _mba_t3_thread "$root" "$L"
}

_mba_newest_live_chief() {
    local root f name L
    root=$(_mba_bridge_root) || return 1
    # shellcheck disable=SC2012  # record names are chief console names (alnum, - and _), never odd bytes
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        name="${f##*/}"; name="${name%.t3.json}"
        if L=$(_mba_live_chief "$name") && [ -n "$L" ]; then printf '%s\n' "$L"; return 0; fi
    done < <(ls -t "$root"/consoles/*.t3.json 2>/dev/null | head -20)
    return 1
}

_mba_resolve_chief() {
    local repo="$1" pr="$2" branch="" owner="" L="" why="no branch"
    if branch=$(_mba_pr_branch "$repo" "$pr"); then
        why="no fleet manifest owns $branch"
        local how="" found=0
        owner=$(_mba_branch_owner "$branch") || found=$?
        [ "$found" != 3 ] || how=", by ticket key"
        if [ "$found" = 0 ] || [ "$found" = 3 ]; then
            if L=$(_mba_live_chief "$owner") && [ -n "$L" ]; then
                echo "merge-block-alert: route=owner chief=$L (branch $branch, fleet manifest $owner$how)" >&2
                printf '%s\n' "$L"; return 0
            fi
            why="owner $owner is not live"
        fi
    fi
    if L=$(_mba_newest_live_chief) && [ -n "$L" ]; then
        echo "merge-block-alert: route=newest-live-chief chief=$L ($why)" >&2
        printf '%s\n' "$L"; return 0
    fi
    echo "merge-block-alert: route=operator ($why, no live chief)" >&2
    return 1
}

merge_block_alert() {
    local repo="${1:-}" pr="${2:-}" head="${3:-}"
    shift 3 2>/dev/null || shift $#
    local rule="$*"
    local short="${head:0:12}"
    echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2

    case "$repo$pr$head" in *[!A-Za-z0-9._/-]*|'') return 0 ;; esac
    [ -n "$repo" ] && [ -n "$pr" ] && [ -n "$head" ] || return 0

    case "$rule" in
        *"required set is unreadable (check-ci exit 5)"*)
            local tmark
            if tmark=$(_mba_sentinel_path "$repo" "$pr" "$head" .transient) && _mba_transient_bound "$tmark"; then
                echo "merge-block-alert: transient required-set read — no message sent; re-run once GitHub answers" >&2
                return 0
            fi ;;
    esac

    mkdir -p "$(_mba_sentinel_dir)" 2>/dev/null || return 0
    local sentinel
    sentinel=$(_mba_sentinel_path "$repo" "$pr" "$head") || return 0

    case "$rule" in
        *"(check-ci exit 5)"*) [ ! -e "$sentinel.watch-t3" ] || return 0 ;;
    esac
    [ ! -e "$sentinel" ] || return 0
    local chief_key chief_told="" told_thread="" L route=1
    if chief_key=$(_mba_sentinel_path "$repo" "$pr" "$head" .chief-thread) && [ -f "$chief_key" ]; then
        read -r chief_told told_thread < "$chief_key" 2>/dev/null || true
        if [ -n "$told_thread" ] && [ "$(_mba_live_thread "$chief_told")" = "$told_thread" ]; then return 0; fi
        route=0
    fi

    local text="MERGE-BLOCKED ${repo}#${pr} @${short}: ${rule}"
    if _mba_t3_once "$sentinel" "merge-block:$repo#$pr@$head" "[merge-watch $repo#$pr]" "$text"; then
        return 0
    fi

    L=""
    if [ "$route" = 1 ] && [ "${_mba_operator_only:-}" != 1 ]; then
        if [ -z "${HIMMEL_CONSOLE_NAME:-}" ]; then
            L=$(_mba_resolve_chief "$repo" "$pr") || L=""
        elif chief_worker && _mba_chief_inbox_path x "${HIMMEL_CONSOLE_NAME}" >/dev/null; then
            L=$(_mba_live_chief "$HIMMEL_CONSOLE_NAME") || L=""
        fi
    fi
    if [ -n "$L" ]; then
        if ( set -o noclobber; printf '%s %s\n' "$L" "$(_mba_live_thread "$L")" > "$chief_key" ) 2>/dev/null; then
            if _mba_route_chief "$repo" "$pr" "$L" "$text"; then return 0; fi
            rm -f "$chief_key" 2>/dev/null
        elif [ -e "$chief_key" ]; then
            return 0
        fi
    fi

    ( set -o noclobber; : > "$sentinel" ) 2>/dev/null || return 0
    _mba_page_operator "$sentinel" "$text"
    return 0
}

_mba_page_operator() {
    local sentinel="$1" text="$2"
    local chat
    chat=$(_mba_operator_chat) || chat=""
    if [ -z "$chat" ]; then
        rm -f "$sentinel" 2>/dev/null
        echo "merge-block-alert: no operator chat id readable — DM not sent (the line above is the only alert)" >&2
        return 0
    fi
    local send_rc=0
    _mba_send "$chat" "$text" merge-blocked || send_rc=$?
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
    case "$(printf '%s' "${HIMMEL_SIGNER:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) ;;
        *) return 0 ;;
    esac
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
    local repo="$1" pr="$2" name="$3" text="$4" root
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-}" ] && [ -z "${BRIDGE_ROOT:-}" ]; then
        return 0
    fi
    root="${MERGE_WATCH_ALERT_BRIDGE_ROOT:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}}"
    _mba_send_thread "$root" "$name" "[merge-watch $repo#$pr] ${text//$'\n'/ }"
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
        local _mba_operator_only=1
    elif chief_worker; then
        local key="" L="" thread="" text="MERGE-BLOCKED ${repo}#${pr} @${short}: ${rule}"
        key=$(_mba_sentinel_path "$repo" "$pr" "$head" .watch-thread) || key=""
        if [ -n "$key" ]; then
            thread=$(_mba_live_thread "${HIMMEL_CONSOLE_NAME:-}") || thread=""
            if [ -e "$key" ] && [ "$(cat "$key" 2>/dev/null)" != "$thread" ]; then rm -f "$key"; fi
            if [ -e "$key" ] || _mba_t3_once "${key%-thread}-t3" "merge-watch:$repo#$pr@$head" "[merge-watch $repo#$pr]" "$text"; then
                echo "$text" >&2
                return 0
            fi
        fi
        L=$(_mba_live_chief "${HIMMEL_CONSOLE_NAME:-}") || L=""
        if [ -n "$key" ] && [ -e "${key%.watch-thread}" ]; then L=""; fi
        [ -n "$L" ] || local _mba_operator_only=1
        if [ -n "$L" ] && [ -n "$key" ] && mkdir -p "$(_mba_sentinel_dir)" 2>/dev/null; then
            if ( set -o noclobber; printf '%s\n' "$thread" > "$key" ) 2>/dev/null; then
                if _mba_route_chief "$repo" "$pr" "$L" "$text"; then
                    echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2
                    return 0
                fi
                rm -f "$key" 2>/dev/null
                local _mba_operator_only=1
            elif [ -e "$key" ]; then
                echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2
                return 0
            fi
        fi
    fi

    merge_block_alert "$repo" "$pr" "$head" "$rule"
    return 0
}
