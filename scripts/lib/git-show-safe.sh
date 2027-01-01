#!/usr/bin/env bash
# scripts/lib/git-show-safe.sh — a loud `git show <ref>:<path>`.
git_show_safe() {
    local ref="$1" path="$2" out rc errfile
    errfile=$(mktemp "${TMPDIR:-/tmp}/git-show-safe.XXXXXX") || return 1
    if out=$(git show "${ref}:${path}" 2>"$errfile"); then
        rc=0
    else
        rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        echo "git_show_safe: git show '${ref}:${path}' failed (rc=$rc):" >&2
        cat "$errfile" >&2
        rm -f "$errfile"
        return "$rc"
    fi
    rm -f "$errfile"
    printf '%s\n' "$out"
    return 0
}
