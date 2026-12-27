#!/usr/bin/env bash
# hook-trust-alarm.sh <state-dir> — session-start alarm for himmel hook entries Codex does not run (https://developers.openai.com/codex/hooks).
set -uo pipefail
export LC_ALL=C

MAX_AGE=86400
LIMIT=5
STATE_DIR="${1:?state dir}"
bin="${HIMMEL_CODEX_BIN:-codex}"
command -v "$bin" >/dev/null 2>&1 || exit 0

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 0
root="${CLAUDE_PROJECT_DIR:-}"
[ -n "$root" ] || root="$(cd "$here/../.." && pwd)" || exit 0
common="$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common="" # swallow-ok: a tarball install has no git; its own root is the checkout
case "$common" in
    */.git) root="${common%/.git}" ;;
    ?*) if top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)"; then root="$top"; fi ;;
esac
codex_home="${CODEX_HOME:-${HOME:-}/.codex}"
place="$(printf '%s\n' "$codex_home" "$root" | cksum)"
STORE="$STATE_DIR/himmel-codex-hook-trust.${place%% *}"

fingerprint() {
    {
        printf '%s\n' "$codex_home" "$root" "$codex_home"/plugins/cache/himmel/*/*/hooks/hooks.json
        cat "$root/.codex/hooks.json" "$root/.codex/config.toml" "$codex_home"/plugins/cache/himmel/*/*/hooks/hooks.json
        ROOT="$root" awk '
            /^[ \t]*\[/ {
                own = index($0, "\"" ENVIRON["ROOT"] "\"") || index($0, "\047" ENVIRON["ROOT"] "\047")
                keep = /^[ \t]*\[+[ \t]*(hooks|plugins)/ || (/^[ \t]*\[+[ \t]*projects/ && own)
            }
            keep' "$codex_home/config.toml"
    } 2>/dev/null | cksum
}

load() {
    local reason=""
    seen="" at="" answer=""
    if [ -r "$STORE" ]; then
        { IFS= read -r seen; IFS= read -r at; IFS= read -r answer; IFS= read -r reason; } 2>/dev/null < "$STORE"
    fi
    case "$at" in ''|*[!0-9]*) at=0 ;; esac
    case "$answer" in
        trusted) if [ -n "$reason" ]; then seen="" answer=""; fi ;;
        unchecked) reason="${reason:-no-result}" ;;
        off\ *) case "${answer#off }" in ''|*[!0-9]*) seen="" answer="" ;; esac ;;
        *) seen="" answer="" ;;
    esac
    now="$(date +%s)"
    [ "$seen" = "$print" ] && [ "$at" -le "$now" ] && [ $((now - at)) -lt "$MAX_AGE" ] || return 1
    [ -z "$reason" ] || report_failure "$reason"
}

not_checked() {
    cat <<EOF
<system-reminder>
WARNING: codex hook approval not checked: $1. Details: bash scripts/himmel-doctor.sh --only C148
</system-reminder>
EOF
}

report_failure() {
    case "$1" in
        no-node) not_checked "node is missing" ;;
        launch) not_checked "cannot run codex" ;;
        timeout-[1-5]) not_checked "codex app-server gave no answer in ${1#timeout-}s" ;;
        refused) not_checked "codex app-server refused the request" ;;
        exited) not_checked "codex app-server exited before answering" ;;
        list) not_checked "unrecognized hooks/list answer" ;;
        entry) not_checked "unrecognized hook entry" ;;
        trust) not_checked "unrecognized trust status" ;;
        load) not_checked "Codex reported a hook load error" ;;
        no-project) not_checked "Codex lists no project hook entry for this checkout" ;;
        no-himmel) not_checked "Codex lists no himmel hook entry" ;;
        no-result) not_checked "the probe gave no result" ;;
        *) return 1 ;;
    esac
}

check() {
    local rc=0 out off=0 reason="" known="" left=$((LIMIT - SECONDS))
    if [ "$left" -lt 1 ]; then
        not_checked "no time was left for the check"
        [ "$seen" = "$print" ] || answer=""
        return 0
    fi
    if command -v node >/dev/null 2>&1; then
        case "${HIMMEL_CODEX_HOOK_PROBE_TIMEOUT:-}" in
            [1-9]) if [ "$HIMMEL_CODEX_HOOK_PROBE_TIMEOUT" -lt "$left" ]; then left="$HIMMEL_CODEX_HOOK_PROBE_TIMEOUT"; fi ;;
        esac
        out="$(HIMMEL_CODEX_HOOK_PROBE_TIMEOUT="$left" node "$here/hook-trust-probe.mjs" "$root" 2>/dev/null 9>&-)" || rc=$?
    else
        rc=3
        out=$'unchecked\tnode is missing'
    fi
    if [ "$seen" = "$print" ]; then known="$answer"; fi
    [ "$rc" -ne 10 ] || off="$(printf '%s\n' "$out" | grep -c '^off')"
    answer=unchecked
    if [ "$off" -gt 0 ]; then
        answer="off $off"
    elif [ "$rc" -eq 0 ] && [[ "$out" == $'trusted\t'* ]]; then
        answer=trusted
    else
        case "$known" in off\ *) answer="$known" ;; esac
        case "${out#*$'\t'}" in
            "node is missing") reason=no-node ;;
            "cannot run "*) reason=launch ;;
            "codex app-server gave no answer in "*) reason="timeout-$left" ;;
            "codex app-server refused the request:"*) reason=refused ;;
            "codex app-server exited "*) reason=exited ;;
            "unrecognized hooks/list answer"*) reason=list ;;
            "unrecognized hook entry"*) reason=entry ;;
            "unrecognized trust status "*) reason=trust ;;
            "Codex reported a hook load error:"*) reason=load ;;
            "Codex lists no project hook entry "*) reason=no-project ;;
            "Codex lists no himmel hook entry"*) reason=no-himmel ;;
            *) reason=no-result ;;
        esac
        report_failure "$reason"
    fi
    printf '%s\n' "$print" "$now" "$answer" ${reason:+"$reason"} | atomic_write "$STORE" 2>/dev/null ||
        not_checked "the answer cannot be stored"
}

if ! { [ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR" 2>/dev/null; } || [ ! -O "$STATE_DIR" ] || [ ! -w "$STATE_DIR" ] || [ -d "$STORE" ]; then
    not_checked "the state folder cannot be written or belongs to another user"
    exit 0
fi
print="$(fingerprint)"
if ! load; then
    # shellcheck source=scripts/lib/flock.sh disable=SC1091
    if ! { [ -r "$here/../lib/flock.sh" ] && . "$here/../lib/flock.sh" && command -v himmel_flock >/dev/null && exec 9>> "$STORE.lock"; } 2>/dev/null; then
        not_checked "the check cannot be locked"
        exit 0
    fi
    # shellcheck source=scripts/lib/prim.sh disable=SC1091
    if ! { [ -r "$here/../lib/prim.sh" ] && . "$here/../lib/prim.sh"; } 2>/dev/null; then
        not_checked "the answer cannot be stored"
        exit 0
    fi
    wait_left=$((LIMIT - SECONDS))
    if [ "$wait_left" -lt 1 ] || ! himmel_flock -w "$wait_left" 9; then
        not_checked "another session start did not end its check"
        exit 0
    fi
    print="$(fingerprint)"
    load || check
fi

case "$answer" in
    off\ *)
        cat <<EOF
<system-reminder>
WARNING: ${answer#off } himmel hook entries are not approved in Codex, so Codex does not run them. Tell the operator.
Fix: open codex in the primary checkout (the first line of: git worktree list; without git, the himmel folder), type /hooks, review and approve.
</system-reminder>
EOF
        ;;
esac
exit 0
