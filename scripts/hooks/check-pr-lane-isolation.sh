#!/usr/bin/env bash
# Pre-commit gate: refuse commits on `main` that touch PR-lane paths.
#
# Portable export of himmel's worktree-isolation posture for two-lane repos
# like luna (isolation is structurally enforced in himmel;
# other repos relied on prose). Consumed via pre-commit's remote-repo
# mechanism: the consuming repo references himmel in .pre-commit-config.yaml
# and scopes this hook with a `files:` regex listing its PR-lane paths.
# pre-commit then invokes this script ONLY when a staged file matches,
# passing the matched filenames as args:
#   - on a feature branch         -> allow (lane rule satisfied via PR flow)
#   - on main, PR-lane file(s)    -> block (structural change needs a PR)
#   - on main, no matching files  -> hook not invoked at all (vault-content /
#     plugin-lane commits to main pass untouched)
# With no `files:` filter in the consuming config, every staged file matches
# and the gate degrades to full isolation (block all commits on main, with
# the offending paths listed).
#
# Predicate sourced from scripts/guardrails/lib.sh, same as the sibling
# check-worktree-isolation.sh. This works when consumed remotely because
# pre-commit clones the ENTIRE hook repo into its cache, so SCRIPT_DIR-
# relative paths resolve inside that clone while CWD stays the consuming
# repo's root (which is the git state `is_on_main` reads).
#
# Consumer snippet + luna's concrete PR-lane regex: docs/luna/pr-lane-guard.md.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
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
