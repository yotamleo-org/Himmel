#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-repo-facts.sh - given scopes, slice S2b-2: repo-facts.js names the default branch ref
# after a fetch and lists a repo's worktrees. Sandboxes only, a bare repo as origin.
set -uo pipefail

W=$(cd "$(dirname "$0")/../../.." && pwd) || exit 1
RF="$W/scripts/himmelctl/lib/repo-facts.js"
fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails+1)); }
die() { echo "FAIL: $1" >&2; exit 1; }
command -v node >/dev/null 2>&1 || die "node required"

work=$(mktemp -d "${TMPDIR:-/tmp}/repo-facts.XXXXXX") || die "mktemp"
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
git config --global user.name t
git config --global user.email t@example.invalid
git config --global init.defaultBranch main

git init -q --bare "$work/origin.git" || die "origin"
git init -q "$work/repo" || die "repo"
git -C "$work/repo" commit -q --allow-empty -m init || die "commit"
git -C "$work/repo" remote add origin "$work/origin.git" || die "remote"
git -C "$work/repo" push -q origin main || die "push"

out=$(node "$RF" defaultBranchRef "$work/repo" 2>"$work/err"); rc=$?
[ "$rc" = 0 ] && [ "$out" = origin/main ] && pass "defaultBranchRef returns origin/main after a fetch" || fail "defaultBranchRef returns origin/main" "rc=$rc out=$out $(cat "$work/err")"
git -C "$work/repo" remote set-url origin "$work/gone.git"
out=$(node "$RF" defaultBranchRef "$work/repo" 2>"$work/err"); rc=$?
[ "$rc" = 1 ] && grep -qxF "cannot read origin/main for $work/repo: fetch and re-run" "$work/err" \
  && pass "defaultBranchRef exits 1 with the named message when the fetch fails" || fail "defaultBranchRef on a failed fetch" "rc=$rc $(cat "$work/err")"

git -C "$work/repo" worktree add -q "$work/wt two" -b two >/dev/null 2>&1 || die "worktree"
out=$(node "$RF" worktrees "$work/repo"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$(printf '%s\n%s' "$work/repo" "$work/wt two")" ] \
  && pass "worktrees lists the sandbox's two worktrees, a path with a space whole" || fail "worktrees lists two" "rc=$rc $out"
node "$RF" worktrees "$work/home" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && pass "worktrees exits 1 outside a repo" || fail "worktrees outside a repo" "rc=$rc"

echo "fails=$fails"
[ "$fails" = 0 ]
