#!/usr/bin/env bash
# scripts/lib/git-show-safe.sh — a loud `git show <ref>:<path>`.
#
# When `git show` fails, a downstream `grep -c` on the resulting empty stdout
# silently counts 0, indistinguishable from a genuine miss (the judge/chief
# incident). Sourced, not run.
#
# git_show_safe <ref> <path> — prints the blob to stdout on success. On
# failure, prints git's own stderr to the caller's stderr and returns git's
# rc — never lets a downstream command see empty stdin without a visible
# reason. Text-blob use only: command substitution strips trailing newlines
# and NUL bytes, so a blob with none/multiple trailing newlines or embedded
# NULs is not byte-faithful — fine for the ref:path config/script reads this
# is for, not for binary blobs.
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
