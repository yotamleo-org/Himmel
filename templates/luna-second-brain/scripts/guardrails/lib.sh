#!/usr/bin/env bash
# scripts/guardrails/lib.sh — shared git-state predicates, sourced by the check-worktree-isolation, check-push-target and check-no-force-push hooks.
# Each predicate returns 0 true, 1 false, 2 internal error (callers MUST fail closed on 2; predicates stay silent on stderr).
# Each takes an optional DIR first arg (default PWD), except `is_main_ref`, which takes a ref string.

set -uo pipefail

guard_call() {
    local name="$1"; shift
    "$name" "$@"
    local rc=$?
    if [ "$rc" -eq 2 ]; then
        echo "guardrails: $name returned rc=2 (internal error) - fail-closed" >&2
        exit 2
    fi
    return "$rc"
}

_branch() {
    local dir="${1:-.}"
    local git_dir
    git_dir=$(git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null) || return 2
    local head_file="${git_dir}/HEAD"
    if [ ! -f "$head_file" ]; then
        return 2
    fi
    local ref
    ref=$(cat "$head_file") || return 2
    case "$ref" in
        "ref: refs/heads/"*)
            printf '%s' "${ref#ref: refs/heads/}"
            ;;
        *)
            printf ''
            return 1
            ;;
    esac
}

is_on_main() {
    local b rc
    b=$(_branch "${1:-.}"); rc=$?
    if [ "$rc" -eq 2 ]; then return 2; fi
    [ "$b" = "main" ]
}

is_main_ref() {
    [ "${1:-}" = "refs/heads/main" ]
}

is_dirty() {
    local dir="${1:-.}"
    local out
    out=$(git -C "$dir" status --porcelain 2>/dev/null) || {
        echo "is_dirty: git status failed in $dir - treating as dirty" >&2
        return 0
    }
    [ -n "$out" ]
}

is_single_writer_repo() {
    local dir="${1:-.}"
    local top
    top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || return 2
    [ -f "$top/.single-writer" ]
}
