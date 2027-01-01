#!/usr/bin/env bash
# scripts/ci/check-started-head.sh - a run of the pull request checks that was started by workflow_dispatch counts for the head of its branch, so that head must show its whole change.
# The checks read HEAD^1..HEAD. That is the whole change only when HEAD is a merge whose first parent is a commit of main, the shape GitHub gives a pull request.
# Usage: check-started-head.sh, in the checkout, with GITHUB_REPOSITORY and GH_TOKEN. Exit 0 when it is so, 1 when not. Platform guard: POSIX bash 3.2+, git, gh.
set -uo pipefail

die() { echo "started checks: $*" >&2; exit 1; }
git rev-parse --verify --quiet 'HEAD^2^{commit}' > /dev/null || die "the head is no merge commit, so its last commit could hide the others"
base=$(git rev-parse --verify --quiet 'HEAD^1^{commit}') || die "the first parent of the head is missing"
place=$(gh api "repos/$GITHUB_REPOSITORY/compare/$base...main" --jq .status) || die "cannot ask whether $base is on main"
case "$place" in
    ahead|identical) echo "started checks: the change is read against $base of main" ;;
    *) die "the first parent $base is not on main" ;;
esac
