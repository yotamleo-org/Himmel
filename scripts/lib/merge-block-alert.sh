#!/usr/bin/env bash
# scripts/lib/merge-block-alert.sh — the ONE alert for "GitHub blocks this merge".
#
# WHY: a merge/CI-watch path that GitHub blocks (a required check FAILED or never
# reported, a required review outstanding, a ruleset refusing) fails fast and calls
# merge_block_alert ONCE. It always prints one `MERGE-BLOCKED` line naming the
# rule, then reaches exactly one recipient:
#   1. nobody, for a transient exit-5 read check-ci marked for this head (below);
#   2. the chief that owns the PR, when that chief is LIVE (_mba_live_chief): the
#      block is appended to its bridge inbox. A runner with HIMMEL_CONSOLE_NAME set
#      (a chief worker) names its chief; a runner without it (a T3 worker) gets the
#      chief whose fleet manifest lists the PR's branch, else the newest live chief;
#   3. otherwise the operator, ONE Telegram DM through the bridge reply path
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
#   MERGE_BLOCK_ALERT_TIMEOUT_SECS  bound on the sender, the bun send or the census (default 30)
#   MERGE_BLOCK_ALERT_PR_BRANCH_CMD  replaces the PR head-branch read; called as `$CMD <owner/repo> <pr>`
#                           (under HIMMEL_TEST_FIXTURE=1 the default read never reaches GitHub)
#   MERGE_BLOCK_ALERT_HANDOVER_DIR  replaces the handover root (default handover_root) whose <chief>.fleet.json manifests name each
#                           worker's doc; a doc's resume_cwd names the worktree of the branch (the
#                           newest 30 manifests, found at most two directory levels below the root,
#                           are read, the first match wins)
#   MERGE_WATCH_ALERT_BRIDGE_ROOT, CLAUDE_SESSIONS_PROC, CLAUDE_SESSIONS_PGREP
#                           the bridge root and census seams _mba_live_chief reads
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
    # One 30 s bound for the seam and the bun send alike; no GNU
    # timeout (stock macOS) runs both unbounded.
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
    # A test on the station never pages the operator. Only exit 77 stops the send: a missing or
    # crashing guard must never cost a real alert.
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

_mba_live_chief() {
    local name="${1:-}" root guard_rc=0 inbox next nextin L hops=0 seen=" " raw age out census_rc=0
    local hbre='^hb=([0-9]{1,16}) pid=[0-9]+ key=[^[:space:]]+ tick=(ok|fail|-) state=(waiting|sampling|exited)( exit=([^[:space:]]+))?$'
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-}" ] && [ -z "${BRIDGE_ROOT:-}" ]; then
        return 1
    fi
    root="${MERGE_WATCH_ALERT_BRIDGE_ROOT:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}}"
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
        [ -f "$nextin" ] || break
        seen="$seen$L "; L="$next"; inbox="$nextin"; hops=$((hops + 1))
    done
    [ -f "$inbox" ] || return 1
    raw=$(cat "$inbox.wait" 2>/dev/null) || return 1
    raw="${raw#"${raw%%[![:space:]]*}"}"; raw="${raw%"${raw##*[![:space:]]}"}"
    [[ $raw =~ $hbre ]] || return 1
    age=$(( $(date +%s) - 10#${BASH_REMATCH[1]} ))
    [ "$age" -ge 0 ] || return 1
    case "${BASH_REMATCH[3]}" in
        waiting|sampling) [ "$age" -lt 300 ] || return 1 ;;
        exited)
            case "${BASH_REMATCH[5]}" in wake-*) ;; *) return 1 ;; esac
            [ "$age" -lt 1800 ] || return 1 ;;
    esac
    command -v timeout >/dev/null 2>&1 || return 1
    [ -d "${CLAUDE_SESSIONS_PROC:-/proc}" ] || return 1
    out=$(timeout -k 5 "${MERGE_BLOCK_ALERT_TIMEOUT_SECS:-30}" bash "$_MBA_LIB_DIR/../telegram/chief-census.sh" 2>/dev/null) || census_rc=$?
    [ "$census_rc" = 0 ] || return 1
    printf '%s\n' "$out" | awk -F'\t' -v n="$L" '$2 == n { f = 1 } END { exit !f }' || return 1
    printf '%s\n' "$L"
}

_mba_bridge_root() {
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-}" ] && [ -z "${BRIDGE_ROOT:-}" ]; then
        return 1
    fi
    printf '%s\n' "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}}"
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
    local branch="$1" root="${MERGE_BLOCK_ALERT_HANDOVER_DIR:-}" want f doc cwd
    # shellcheck source=scripts/lib/handover-path.sh
    [ -n "$root" ] || root=$( . "$_MBA_LIB_DIR/handover-path.sh" 2>/dev/null && handover_root 2>/dev/null ) || root=""
    if [ ! -d "$root" ] || [ ! -r "$root" ] || [ ! -x "$root" ]; then
        echo "merge-block-alert: handover root unreadable, branch owner lookup skipped" >&2
        return 1
    fi
    [ -n "$branch" ] && command -v jq >/dev/null 2>&1 || return 1
    want="${branch//\//+}"
    # shellcheck disable=SC2012  # manifest names are chief console names (alnum, - and _), never odd bytes
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        while IFS= read -r doc; do
            [ -r "$doc" ] || continue
            cwd=$(grep -m1 '^resume_cwd:' "$doc" 2>/dev/null) || continue
            cwd="${cwd#resume_cwd:}"; cwd="${cwd#"${cwd%%[![:space:]]*}"}"; cwd="${cwd%"${cwd##*[![:space:]]}"}"
            [ "${cwd##*/}" = "$want" ] || continue
            f="${f##*/}"
            printf '%s\n' "${f%.fleet.json}"
            return 0
        done < <(jq -r '(.workers // .legs // [])[]?.doc // empty' "$f" 2>/dev/null)
    done < <(ls -t "$root"/*.fleet.json "$root"/*/*.fleet.json "$root"/*/*/*.fleet.json 2>/dev/null | head -30)
    return 1
}

_mba_newest_live_chief() {
    local root f name L
    root=$(_mba_bridge_root) || return 1
    # shellcheck disable=SC2012  # inbox names are chief console names (alnum, - and _), never odd bytes
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        name="${f##*/}"; name="${name%.md}"
        if L=$(_mba_live_chief "$name") && [ -n "$L" ]; then printf '%s\n' "$L"; return 0; fi
    done < <(ls -t "$root"/consoles/*.md 2>/dev/null | head -20)
    return 1
}

_mba_resolve_chief() {
    local repo="$1" pr="$2" branch="" owner="" L="" why="no branch"
    if branch=$(_mba_pr_branch "$repo" "$pr"); then
        why="no fleet manifest owns $branch"
        if owner=$(_mba_branch_owner "$branch"); then
            if L=$(_mba_live_chief "$owner") && [ -n "$L" ]; then
                echo "merge-block-alert: route=owner chief=$L (branch $branch, fleet manifest $owner)" >&2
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

    [ ! -e "$sentinel" ] || return 0
    local chief_key chief_told="" L route=1
    if chief_key=$(_mba_sentinel_path "$repo" "$pr" "$head" .chief) && [ -f "$chief_key" ]; then
        IFS= read -r chief_told < "$chief_key" 2>/dev/null || true
        if [ -n "$chief_told" ] && _mba_live_chief "$chief_told" >/dev/null; then return 0; fi
        route=0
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
        if ( set -o noclobber; printf '%s\n' "$L" > "$chief_key" ) 2>/dev/null; then
            if _mba_route_chief "$repo" "$pr" "$L" "MERGE-BLOCKED ${repo}#${pr} @${short}: ${rule}"; then return 0; fi
            rm -f "$chief_key" 2>/dev/null
        elif [ -e "$chief_key" ]; then
            return 0
        fi
    fi

    # Atomic create: the loser of a race sees the file and stays silent.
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
    case "$(printf '%s' "${HIMMEL_SIGNER:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) ;;
        *) return 0 ;;
    esac
    case "$(printf '%s' "${HIMMEL_CONSOLE_LEG:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}

# merge_watch_alert — the alert for a MID-WORK check-ci red (this
# worker's own CI watch, not an actual merge attempt). merge_block_alert above is
# still called directly by merge-on-green.sh/pr-merge.sh for a
# genuinely refused merge, so those route by the chief-or-operator order above.
#
# --red marks a red check-ci saw (a required check ran and FAILED). A pre-GO --red call whose head is an ancestor of this
# checkout's HEAD is the author's own watch: it prints the MERGE-BLOCKED line with "(your own PR's watch: not sent)",
# records <key>.author once (lane=leg|unmarked cwd= at=) and sends nothing. A chief-spawned worker's other pre-GO --red
# stops the same way, unsent; its pre-GO call without --red falls through to merge_block_alert. The chief route below
# applies ONLY post-GO (MERGE_WATCH_POST_GO=1, set by merge-on-green.sh around its check-ci call).
#
#   merge_watch_alert [--red] <owner/repo> <pr-number> <head-sha> <rule text...>
#
# Always returns 0. Dedupe: a SEPARATE sentinel per (repo, PR, head) from
# merge_block_alert's own (suffixed .watch), so a chief-routed watch alert
# never suppresses a later real merge-refusal operator DM for the same head,
# and vice versa.
#
# Seam: MERGE_WATCH_ALERT_BRIDGE_ROOT overrides BRIDGE_ROOT for the chief
# inbox path only (hermetic suites; a caller who can set this can already set
# PATH).
_mba_chief_inbox_path() {
    local root="$1" name="$2"
    [ -n "$name" ] || return 1
    case "$name" in
        *[/\\]*|*..*) return 1 ;;
        *[[:space:]]*) return 1 ;;
    esac
    printf '%s/consoles/%s.md' "$root" "$name"
}

# Append $2 (no trailing newline) to file $1 ONLY if it already
# exists — an O_WRONLY|O_APPEND open with NO O_CREAT, so a route attempt
# against an inbox deleted moments earlier can never recreate it (a separate
# `[ -f ]` check followed by `>>` has a TOCTOU window: `>>` implies O_CREAT,
# so a deletion between the two silently recreates the file and reports
# delivery). Bash has no redirection operator that opens
# append-only-without-create (`>>` and `<>` both imply O_CREAT), so this
# shells out to node. No node found is treated the same as ENOENT: "not
# delivered". Mirrors bus.ts's appendIfExists(file, line): the newline is
# added HERE, not by the caller — a `line=$(printf ...)` capture already
# strips any trailing newline the caller embedded, so a caller-supplied
# newline can never survive the shell round-trip.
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

# Mirrors scripts/telegram/chief-route.ts's consoleInboxPath + routeToConsole
# (bash-native: this lib is sourced by plain-bash callers, not bun). The open
# itself is the existence check (see _mba_append_if_exists above) — there is
# no separate check-then-act step left to race.
_mba_route_chief() {
    local repo="$1" pr="$2" name="$3" text="$4"
    local root file
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${MERGE_WATCH_ALERT_BRIDGE_ROOT:-}" ] && [ -z "${BRIDGE_ROOT:-}" ]; then
        return 0
    fi
    root="${MERGE_WATCH_ALERT_BRIDGE_ROOT:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}}"
    # A test on the station never writes a real bridge inbox; only exit 77 stops the route.
    local guard_rc=0
    bash "$_MBA_LIB_DIR/test-run-guard" check --quiet merge-watch-route "$root" || guard_rc=$?
    [ "$guard_rc" != 77 ] || return 1   # refused, not delivered: merge_watch_alert drops its sentinel and falls through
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
        local _mba_operator_only=1
    elif chief_worker; then
        local key L
        L=$(_mba_live_chief "${HIMMEL_CONSOLE_NAME:-}") || L=""
        [ -n "$L" ] || local _mba_operator_only=1
        if [ -n "$L" ] \
            && mkdir -p "$(_mba_sentinel_dir)" 2>/dev/null && key=$(_mba_sentinel_path "$repo" "$pr" "$head" .watch); then
            if ( set -o noclobber; : > "$key" ) 2>/dev/null; then
                if _mba_route_chief "$repo" "$pr" "$L" "MERGE-BLOCKED ${repo}#${pr} @${short}: ${rule}"; then
                    echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2
                    return 0
                fi
                rm -f "$key" 2>/dev/null
            elif [ -e "$key" ]; then
                # Sentinel already exists: already alerted for this
                # (repo, pr, head) — dedup, stay silent (no fallback).
                echo "MERGE-BLOCKED ${repo}#${pr} @${short:-unknown-head}: ${rule}" >&2
                return 0
            fi
            # Sentinel create failed for a reason OTHER than already
            # existing (unwritable dir, disk full, ...): unknown alert
            # state, so fall through to merge_block_alert below rather
            # than silently dropping the alert.
        fi
    fi

    merge_block_alert "$repo" "$pr" "$head" "$rule"
    return 0
}
