#!/usr/bin/env bash
# PreToolUse hook: block-merged-pr-commit.sh
#
# Blocks a `git commit` onto a branch whose PR is already MERGED. This is a
# HYGIENE guard, not a security boundary — it must FAIL-OPEN everywhere except
# a positively confirmed merged-branch commit.
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 — allow (default for any non-blocking path; also: fail-open)
#   2 — block; stderr is shown to Claude and the user
#
# Bypass: MERGED_PR_COMMIT_OK=1 (set in the LAUNCHING shell, not per-call).
#
set -uo pipefail

if ! command -v jq >/dev/null 2>&1; then
    exit 0
fi

if [ "${MERGED_PR_COMMIT_OK:-0}" = "1" ]; then
    exit 0
fi

input=$(cat)

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-merged-pr-commit.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
raw_cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)

raw_cmd=${raw_cmd//$'\r'/}

case "$raw_cmd" in *commit*) ;; *) exit 0 ;; esac

raw_cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null || true)

commit_segment=""
commit_dir_flag=""
_found_commit=0

normalised=$(printf '%s' "$raw_cmd" | \
    sed 's/&&/\n/g' | \
    sed 's/||/\n/g' | \
    sed 's/;/\n/g')

while IFS= read -r segment || [ -n "$segment" ]; do
    [ -z "$(printf '%s' "$segment" | tr -d '[:space:]')" ] && continue

    set -f
    # shellcheck disable=SC2086
    set -- $segment
    set +f

    _has_git=0
    _captured_dir=""
    _is_commit=0
    _has_dry_run=0

    while [ $# -gt 0 ]; do
        tok="$1"; shift

        if [ "$_has_git" -eq 0 ]; then
            [ "$tok" = "git" ] && _has_git=1
            continue
        fi

        if [ "$tok" = "-C" ] && [ $# -gt 0 ]; then
            _captured_dir="$1"; shift
            continue
        fi

        if [ "$tok" = "commit" ]; then
            _is_commit=1
            while [ $# -gt 0 ]; do
                [ "$1" = "--dry-run" ] && _has_dry_run=1
                shift
            done
        fi
        break
    done

    if [ "$_is_commit" -eq 1 ]; then
        if [ "$_has_dry_run" -eq 1 ]; then
            _found_commit=0
        else
            _found_commit=1
            commit_segment="$segment"
            commit_dir_flag="$_captured_dir"
        fi
        break
    fi

done <<EOF
$normalised
EOF

[ "$_found_commit" -eq 0 ] && exit 0

_is_literal() {
    local tok="$1"
    case "$tok" in
        *'$'*|*'`'*|*'*'*|*'('*|*')'*|'~'*|*'~'*) return 1 ;;
    esac
    return 0
}

_resolve_path() {
    local base="$1" target="$2"
    case "$target" in
        /*) printf '%s' "$target" ;;
        [A-Za-z]:/*) printf '%s' "$target" ;;
        [A-Za-z]:*) printf '%s' "$target" ;;
        *) printf '%s/%s' "$base" "$target" ;;
    esac
}

commit_dir=""

if [ -n "$commit_dir_flag" ]; then
    if _is_literal "$commit_dir_flag"; then
        commit_dir=$(_resolve_path "${raw_cwd:-/}" "$commit_dir_flag")
    else
        exit 0
    fi
else
    current_dir="${raw_cwd:-}"
    dir_unknown=0

    while IFS= read -r seg || [ -n "$seg" ]; do
        [ -z "$(printf '%s' "$seg" | tr -d '[:space:]')" ] && continue

        if [ "$seg" = "$commit_segment" ]; then
            break
        fi

        raw_seg_trimmed=$(printf '%s' "$seg" | sed 's/^[[:space:]]*//')
        case "$raw_seg_trimmed" in
            cd[[:space:]]*)
                raw_cd_remainder=$(printf '%s' "$raw_seg_trimmed" | sed 's/^cd[[:space:]]*//')
                raw_cd_remainder=$(printf '%s' "$raw_cd_remainder" | sed 's/[[:space:]]*$//')
                if [ -z "$raw_cd_remainder" ]; then
                    dir_unknown=1
                elif grep -q '[[:space:]]' < <(printf '%s' "$raw_cd_remainder"); then
                    dir_unknown=1
                elif _is_literal "$raw_cd_remainder"; then
                    current_dir=$(_resolve_path "$current_dir" "$raw_cd_remainder")
                else
                    dir_unknown=1
                fi
                ;;
            cd)
                dir_unknown=1
                ;;
        esac
    done <<EOF2
$normalised
EOF2

    if [ "$dir_unknown" -eq 1 ]; then
        exit 0
    fi

    commit_dir="$current_dir"
fi

[ -z "$commit_dir" ] && commit_dir="${raw_cwd:-}"
[ -z "$commit_dir" ] && exit 0

branch=""
branch=$(git -C "$commit_dir" rev-parse --abbrev-ref HEAD 2>/dev/null) || branch=""

[ -z "$branch" ] && exit 0
[ "$branch" = "HEAD" ] && exit 0

git_common_dir=""
git_common_dir=$(git -C "$commit_dir" rev-parse --git-common-dir 2>/dev/null) || git_common_dir=""
[ -z "$git_common_dir" ] && exit 0

case "$git_common_dir" in
    /*) primary=$(dirname "$git_common_dir") ;;
    [A-Za-z]:*) primary=$(dirname "$git_common_dir") ;;
    *) primary=$(dirname "$commit_dir/$git_common_dir") ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/branch-shipped.sh
# shellcheck disable=SC1091
if ! . "$SCRIPT_DIR/../lib/branch-shipped.sh" 2>/dev/null; then
    exit 0
fi

bhmpr_rc=0
branch_has_merged_pr "$branch" "$primary" || bhmpr_rc=$?

case "$bhmpr_rc" in
    0)
        cat >&2 <<EOF
⛔ block-merged-pr-commit: refusing to commit onto branch '$branch' — its PR is
already MERGED. Committing onto a shipped branch accumulates unreachable work.

Start fresh work in a new worktree instead:

    /worktree feat/<new-scope>          # create an isolated worktree
    /clean_garden feat/<new-scope>      # prune merged + create new (recommended)

To bypass this guard for a deliberate fixup (e.g. a follow-up to a shipped PR),
set the bypass in the LAUNCHING shell:

    MERGED_PR_COMMIT_OK=1 claude
EOF
        exit 2
        ;;
    1)
        exit 0
        ;;
    *)
        echo "block-merged-pr-commit: warn — forge unreachable — merged-PR commit guard skipped" >&2
        exit 0
        ;;
esac
