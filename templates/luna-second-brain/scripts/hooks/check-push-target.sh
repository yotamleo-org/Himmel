#!/usr/bin/env bash
# Pre-push hook: block direct push to main.
# Input from git: "local_ref local_sha remote_ref remote_sha" per line on stdin.
set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../guardrails/lib.sh"

if is_single_writer_repo; then
    exit 0
fi

block_main() {
    echo "ERROR: Direct push to 'main' is not allowed." >&2
    echo "       Open a PR from a worktree branch instead." >&2
    exit 1
}

push_ref_lines=""
if [ ! -t 0 ]; then
    push_ref_lines=$(cat)
fi

if [ -n "$push_ref_lines" ]; then
    while read -r _local_ref _local_sha remote_ref _remote_sha; do
        is_main_ref "$remote_ref" && block_main
    done <<REF_LINES
$push_ref_lines
REF_LINES
    exit 0
fi

if [ "${PRE_COMMIT:-}" = "1" ]; then
    if [ -n "${PRE_COMMIT_REMOTE_BRANCH:-}" ]; then
        is_main_ref "$PRE_COMMIT_REMOTE_BRANCH" && block_main
        exit 0
    fi
    echo "ERROR: check-push-target: pre-commit reports a pre-push hook run (PRE_COMMIT=1) but never set PRE_COMMIT_REMOTE_BRANCH — refusing the push (cannot determine the pushed ref)." >&2
    exit 1
fi

exit 0
