#!/usr/bin/env bash
# landed-at.sh <repository folder> <commit on main> <limit> - prints when the commit reached main, for a caller that asks whether that was after the limit (both in seconds since 1970).
# GitHub's merge queue builds the commit before its tests, so its own time is too early by one run. That time is the answer where it lies past the limit or a whole day before it;
# between the two the pull request named in the title is asked. Without an answer from GitHub the commit's own time is printed.
# standalone-cli: internal — started by tick.sh, owe.sh, next-dispatchable.sh, proof-validate.py and the doctor
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=git-clean.sh
. "$HERE/git-clean.sh"
git_env_scrub
cd "$1" || exit 2
line="$(git log -1 --format='%ct %s' "$2" --)" && [ -n "$line" ] || exit 2
read -r at title <<< "$line"
if [ "$at" -le "$3" ] && [ "$at" -gt $(($3 - 86400)) ] && [[ $title =~ \(#([1-9][0-9]*)\)$ ]]; then
    merged="$(GH_READ_TIMEOUT=10 bash "${LANDED_AT_GH:-$HERE/gh-read.sh}" api --cache 720h "repos/{owner}/{repo}/pulls/${BASH_REMATCH[1]}" --jq '.merged_at|fromdate' 2>/dev/null)"
    [[ $merged =~ ^[1-9][0-9]*$ ]] && at="$merged"
fi
printf '%s\n' "$at"
