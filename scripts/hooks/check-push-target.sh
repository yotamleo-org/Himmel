#!/usr/bin/env bash
# Pre-push hook: block direct push to main.
# Input from git: "local_ref local_sha remote_ref remote_sha" per line on stdin.
#
# Root cause note: this hook is wired as a pre-commit-configured
# `stages: [pre-push]` entry (.pre-commit-config.yaml, id: no-push-to-main).
# pre-commit's own hook-impl reads ALL of git's pre-push stdin itself, before
# invoking any configured hook (hook_impl.py: `sys.stdin.buffer.read()` —
# see check-cr-before-push.sh for the fuller writeup),
# and exposes the pushed ref to configured hooks only via PRE_COMMIT_* env
# vars. A `while read` loop here would always see an already-drained (EOF)
# stdin in that shape, run zero iterations, and fall through to `exit 0` —
# passing EVERY push, including a direct push to main, under the exact
# invocation shape pre-commit actually uses (confirmed against the installed
# pre-commit 4.6.0 source; not Windows-specific). No bypass env var or
# .single-writer marker is involved — this script never read either.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../guardrails/lib.sh"
# shellcheck source=../lib/git-clean.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/git-clean.sh"
git_env_scrub

block_main() {
    local msg="ERROR: Direct push to 'main' is not allowed."
    echo "${msg/main/${1#refs/heads/}}" >&2
    echo "       Open a PR from a worktree branch instead." >&2
    exit 1
}

branch_name_ok() {
    case "$1" in
        claude/?*) return 0 ;;
    esac
    LC_ALL=C grep -Eq \
        '^((feat|fix|chore|docs|refactor|test)/[A-Za-z0-9][A-Za-z0-9._-]*|handover/[A-Z][A-Z0-9]*-[0-9]+-[A-Za-z0-9][A-Za-z0-9._-]*)$' <<<"$1"
}

is_zero_oid() {
    case "$1" in
        ''|*[!0]*) return 1 ;;
    esac
    return 0
}

check_new_branch_name() {
    local ref="$1" branch
    [ "${BRANCH_NAME_OK:-}" = "1" ] && return 0
    case "$ref" in refs/heads/*) ;; *) return 0 ;; esac
    branch="${ref#refs/heads/}"
    branch_name_ok "$branch" && return 0
    echo "ERROR: check-push-target: branch name '$branch' is not allowed for a new branch." >&2
    echo "       Use type/slug (feat|fix|chore|docs|refactor|test), handover/<TICKET>-<slug> or claude/<slug>." >&2
    echo "       Rename: git branch -m <new-name>. Single-run bypass: BRANCH_NAME_OK=1 git push." >&2
    exit 1
}

push_ref_lines=""
if [ ! -t 0 ]; then
    push_ref_lines=$(cat)
fi

if [ -n "$push_ref_lines" ]; then
    while IFS=' ' read -r _local_ref local_sha remote_ref remote_sha; do
        [ -z "$remote_ref" ] && continue
        is_protected_ref "$remote_ref" && block_main "$remote_ref"
        if is_zero_oid "$remote_sha" && ! is_zero_oid "$local_sha"; then
            check_new_branch_name "$remote_ref"
        fi
    done <<REF_LINES
$push_ref_lines
REF_LINES
    exit 0
fi

if [ "${PRE_COMMIT:-}" = "1" ]; then
    if [ -n "${PRE_COMMIT_REMOTE_BRANCH:-}" ]; then
        is_protected_ref "$PRE_COMMIT_REMOTE_BRANCH" && block_main "$PRE_COMMIT_REMOTE_BRANCH"
        case "$PRE_COMMIT_REMOTE_BRANCH" in
            refs/heads/*)
                _short="${PRE_COMMIT_REMOTE_BRANCH#refs/heads/}"
                if [ "${BRANCH_NAME_OK:-}" != "1" ] && ! branch_name_ok "$_short"; then
                    _lsrc=0
                    _lsremote="${PRE_COMMIT_REMOTE_NAME:-origin}"
                    if [ -n "${PRE_COMMIT_REMOTE_URL:-}" ]; then
                        _lsremote="$PRE_COMMIT_REMOTE_URL"
                    else
                        _pushaddr=$(git remote get-url --push -- "$_lsremote" 2>/dev/null) || _pushaddr=""
                        [ -n "$_pushaddr" ] && _lsremote="$_pushaddr"
                    fi
                    if command -v timeout >/dev/null 2>&1; then
                        timeout 20 git ls-remote --exit-code --heads -- "$_lsremote" "refs/heads/$_short" >/dev/null 2>&1 || _lsrc=$?
                    else
                        git ls-remote --exit-code --heads -- "$_lsremote" "refs/heads/$_short" >/dev/null 2>&1 || _lsrc=$?
                    fi
                    [ "$_lsrc" -eq 2 ] && check_new_branch_name "$PRE_COMMIT_REMOTE_BRANCH"
                fi
                ;;
        esac
        exit 0
    fi
    echo "ERROR: check-push-target: pre-commit reports a pre-push hook run (PRE_COMMIT=1) but never set PRE_COMMIT_REMOTE_BRANCH — refusing the push (cannot determine the pushed ref)." >&2
    exit 1
fi

exit 0
