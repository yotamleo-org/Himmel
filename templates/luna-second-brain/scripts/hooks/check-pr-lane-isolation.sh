#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! . "$SCRIPT_DIR/../guardrails/lib.sh" 2>/dev/null; then
    echo "ERROR: pr-lane-isolation cannot source guardrails/lib.sh — refusing to allow commit." >&2
    exit 1
fi

if [ "$#" -eq 0 ]; then
    exit 0
fi

is_on_main
rc=$?
case "$rc" in
    1)
        exit 0
        ;;
    0)
        echo "ERROR: commit on 'main' touches PR-lane path(s):"
        for f in "$@"; do
            echo "         $f"
        done
        echo "       Two-lane rule: structural changes go through worktree + branch + PR."
        echo "       Create a branch (e.g. 'git switch -c chore/<slug>') and open a PR."
        echo "       Deliberate exception: SKIP=pr-lane-isolation git commit ..."
        exit 1
        ;;
    *)
        echo "ERROR: pr-lane-isolation could not determine current branch (is_on_main rc=$rc)." >&2
        echo "       Refusing to allow commit. Fix the repository state and retry." >&2
        exit 1
        ;;
esac
