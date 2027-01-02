#!/usr/bin/env bash
# scripts/ci/check-started-head.sh - a run of the pull request checks that was started by workflow_dispatch counts for the head of its branch. So it is for the robot's proposal of new checksums alone, and that head must show its whole change.
# The checks read HEAD^1..HEAD. That is the whole change only when HEAD is a merge whose first parent is the commit where it left main, the shape GitHub gives a pull request.
# Usage: check-started-head.sh, in the checkout, with GITHUB_REPOSITORY and GH_TOKEN. Exit 0 when it is so, 1 when not. Platform guard: POSIX bash 3.2+, git, gh.
set -uo pipefail

die() { echo "started checks: $*" >&2; exit 1; }
git rev-parse --verify --quiet 'HEAD^2^{commit}' > /dev/null || die "the head is no merge commit, so its last commit could hide the others"
base=$(git rev-parse --verify --quiet 'HEAD^1^{commit}') || die "the first parent of the head is missing"
head=$(git rev-parse HEAD) || die "no head"
answer=$(gh api "repos/$GITHUB_REPOSITORY/compare/$head...main" --jq '.merge_base_commit.sha, (.files | length), (.files[] | .filename, .previous_filename // empty)') || die "cannot ask where $head left main"
{ read -r left; read -r many; newer=$(cat); } <<< "$answer"
[ "$left" = "$base" ] || die "the head left main at $left, not at its first parent $base"
[ "$many" -lt 300 ] || die "main is too far ahead of $base to see what changed"
! grep -qxE '[.]github/workflows/pr[.]yml|scripts/ci/check-(phase-program|started-head)[.]sh|scripts/himmel/build-phase-program[.]sh' <<< "$newer" || die "main has a newer check of the checksums than $base; the robot has to propose again"
files=$(git diff --name-only --no-renames "$base" "$head") || die "cannot read the change"
case "$files" in
    scripts/himmel/phase-program.commit$'\n'scripts/hooks/lib/phase-pin.sh) echo "started checks: the robot's two files, read against $base of main" ;;
    *) die "only a change to the two files with the checksums may be checked by a started run" ;;
esac
