#!/usr/bin/env bash
# Pre-commit hook: refuse commits on the `main` branch. A branch is enough; a
# separate worktree is not required.
# Predicate sourced from scripts/guardrails/lib.sh.
set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../guardrails/lib.sh"

if ! git rev-parse --verify -q HEAD >/dev/null 2>&1; then
    exit 0
fi

if is_single_writer_repo; then
    exit 0
fi

is_on_main
rc=$?
case "$rc" in
    0)
        echo "ERROR: Committing directly on 'main' is not allowed."
        echo "       Switch to a branch first: 'git switch -c <type>/<slug>' (a separate worktree is not required)."
        exit 1
        ;;
    1)
        exit 0
        ;;
    *)
        echo "ERROR: worktree-isolation could not determine current branch (is_on_main rc=$rc)." >&2
        echo "       Refusing to allow commit. Fix the repository state and retry." >&2
        exit 1
        ;;
esac
