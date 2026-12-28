#!/usr/bin/env bash
# Sourced by the git pre-commit hook: at most four commits run their checks at
# once per repository. The hook holds the lock on fd 9 and runs its checks in a
# child without it, so nothing a check leaves running keeps the slot.

himmel_commit_slot() {
    local dir i n=0 who rc
    local -a opts=("-$-")
    [[ ! -o pipefail ]] || opts+=(-o pipefail)
    [ -z "${HIMMEL_COMMIT_SLOT:-}" ] || return 0
    # shellcheck source=/dev/null
    . "${BASH_SOURCE[0]%/*}/../lib/git-clean.sh" || return 0
    if ! command -v flock >/dev/null 2>&1; then
        echo "commit-slot: flock is missing, the checks run without a slot" >&2
        return 0
    fi
    dir="$(git_clean rev-parse --git-common-dir 2>/dev/null)" || return 0 # swallow-ok: outside a repository there is nothing to slot
    for i in 1 2 3 4; do
        if ! { true >>"$dir/himmel-commit-slot.$i"; } 2>/dev/null; then
            echo "commit-slot: cannot write the lock files in $dir, the checks run without a slot" >&2
            return 0
        fi
    done
    while :; do
        for i in 1 2 3 4; do
            exec 9>>"$dir/himmel-commit-slot.$i"
            rc=0
            # prim-ok: with_lock takes one named lock, this takes any of four
            flock -n 9 || rc=$?
            if [ "$rc" -eq 0 ]; then
                printf '%s\n' "$PWD" >"$dir/himmel-commit-slot.$i"
                export HIMMEL_COMMIT_SLOT="$i"
                [ "$n" -lt 3 ] || echo "commit-slot: got a slot after ${n}s" >&2
                rc=0
                "$BASH" "${opts[@]}" "$0" "$@" 9>&- || rc=$?
                exit "$rc"
            fi
            exec 9>&-
            if [ "$rc" -ne 1 ]; then
                echo "commit-slot: the lock call failed ($rc), the checks run without a slot" >&2
                return 0
            fi
        done
        if [ "$n" -eq 3 ]; then
            who="$(cat "$dir"/himmel-commit-slot.[1-4] 2>/dev/null | tr '\n' ' ')" # swallow-ok: the names are only a hint in the wait message
            echo "commit-slot: four commits are running their checks, waiting for one of: $who" >&2
        fi
        sleep 1
        n=$((n + 1))
    done
}

himmel_commit_slot "$@"
