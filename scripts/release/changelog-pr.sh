#!/usr/bin/env bash
# Open or refresh the pull request that brings CHANGELOG.md up to the merged release notes. Usage: changelog-pr.sh
set -uo pipefail

BRANCH=chore/changelog-unreleased
ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)" || exit 1
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/prim.sh" || exit 1

command -v gh >/dev/null 2>&1 || exit 0
if ! mine="$(cd "$ROOT" && gh repo view --json isFork,viewerPermission --jq '"\(.isFork) \(.viewerPermission)"')"; then
    echo "changelog pull request: the repository could not be read with gh" >&2
    exit 1
fi
case "$mine" in
    "false ADMIN" | "false MAINTAIN") ;;
    *) exit 0 ;;
esac

old="$(git -C "$ROOT" ls-remote origin "refs/heads/$BRANCH")" || exit 1
old="${old%%[[:space:]]*}"
git -C "$ROOT" fetch --quiet --tags origin main || exit 1
if [ -n "$old" ]; then
    git -C "$ROOT" fetch --quiet origin "refs/heads/$BRANCH" || exit 1
    subjects="$(git -C "$ROOT" log --no-merges --format=%s "origin/main..$old")" || exit 1
    if [ -n "$subjects" ] && grep -qvE '^chore\(release\): .*list the new release notes under Unreleased$' <<<"$subjects"; then
        echo "changelog pull request: left alone, $BRANCH holds a commit this program did not make"
        exit 0
    fi
fi
tmp="$(tmpdir)" || exit 1
made=""
cleanup() {
    git -C "$ROOT" worktree remove --force "$tmp/w" >/dev/null 2>&1 || true
    [ -z "$made" ] || git -C "$ROOT" branch --quiet -D "$BRANCH" >/dev/null 2>&1 || true
    rm -rf -- "$tmp"
}
trap cleanup EXIT
git -C "$ROOT" worktree add --quiet --no-track -b "$BRANCH" "$tmp/w" origin/main || exit 1
made=1
cd "$tmp/w" || exit 1

state="$(bash scripts/gen-changelog.sh --check || true)"
case "$state" in
    *"entr(ies) behind"*) ;;
    "OK "* | *"structure changed"*) exit 0 ;;
    *) exit 1 ;;
esac
bash scripts/gen-changelog.sh || exit 1
ticket="$(git log --diff-filter=A --format=%s -- scripts/release/changelog-pr.sh | tail -n 1 | grep -oE '\[[A-Z]+-[0-9]+\]' | head -n 1)"
title="chore(release): ${ticket:+$ticket }list the new release notes under Unreleased"
git commit --quiet -m "$title" -- CHANGELOG.md || exit 1

if [ -z "$old" ] || ! git diff --quiet "$old" HEAD -- CHANGELOG.md; then
    git push --quiet --force-with-lease="$BRANCH:$old" origin "$BRANCH" || exit 1
fi

open="$(gh pr list --head "$BRANCH" --state open --json url --jq '.[].url')" || exit 1
if [ -z "$open" ]; then
    body="## User summary
The changelog now lists what recently merged changes do for you.

## Release note
none, internal: this only refreshes the changelog file

## Ticket coverage
Remaining: the next refresh, once more changes are merged."
    open="$(gh pr create --base main --head "$BRANCH" --title "$title" --body "$body")" || exit 1
fi
echo "changelog pull request: $open"
