#!/usr/bin/env bash
# scripts/ci/check-started-head.sh - a run of the pull request checks that was started by workflow_dispatch counts for the head of its branch, so that head must show its whole change.
# The checks read HEAD^1..HEAD. That is the whole change only when HEAD is a merge whose first parent is a commit of main, the shape GitHub gives a pull request.
# A branch on an older main brings that main's checks along, so nothing that decides them may have changed on main since.
# Usage: check-started-head.sh, in the checkout, with GITHUB_REPOSITORY and GH_TOKEN. Exit 0 when it is so, 1 when not. Platform guard: POSIX bash 3.2+, git, gh.
set -uo pipefail

die() { echo "started checks: $*" >&2; exit 1; }
git rev-parse --verify --quiet 'HEAD^2^{commit}' > /dev/null || die "the head is no merge commit, so its last commit could hide the others"
base=$(git rev-parse --verify --quiet 'HEAD^1^{commit}') || die "the first parent of the head is missing"
answer=$(gh api "repos/$GITHUB_REPOSITORY/compare/$base...main" --jq '.status, (.files | length), (.files[] | .filename, (.previous_filename // empty))') || die "cannot ask whether $base is on main"
{ read -r place; read -r many; files=$(cat); } <<< "$answer"
case "$place" in ahead|identical) ;; *) die "the first parent $base is not on main" ;; esac
[ "$many" -lt 300 ] || die "main is too far ahead of $base to see what changed"
newer=$(grep -E '^(\.github|scripts/(ci|guardrails|hooks|lint))/|^\.(gitleaks\.toml|leak-classes-ignore)$' <<< "$files")
[ -z "$newer" ] || die "main has newer checks than $base; join main first: $(head -n 1 <<< "$newer")"
echo "started checks: the change is read against $base of main"
