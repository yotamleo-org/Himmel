#!/usr/bin/env bash
# scripts/handover/chief-kit/cut-next-pre.sh - from a green full run of main to the next pre-release, without a hand on it.
# standalone-cli: operator — the chief or a timer on a station starts it; usage: <mac-run program> <report file> [--dry-run]
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "${1:-}" != /* || "${2:-}" != /* || ! "${3:-}" =~ ^(--dry-run)?$ ]] || [ ! -x "$1" ]; then
    cat >&2 <<'USAGE'
usage: cut-next-pre.sh <mac-run program> <report file> [--dry-run]
  <mac-run program> is called with <case> <commit> <trial tag>, installs that commit on a throwaway Mac; 0 good, 3 no machine, anything else bad.
  <report file> gets one tab-separated line for a tag, or for a reason why there is none; "nothing to do" is only printed.
  --dry-run names the tag and shows its notes: no Mac, no tag, no line.
  The notes come from the merges since the last tag, unless docs/release/<tag>-notes.md is in the commit.
  Run it on a station: a tag made with a GitHub job's own token does not start release.yml.
  Both paths are full paths. exit: 0 tag cut, or nothing to do; 1 no tag, a failed release or one that is not the Latest, the line says why; 2 usage
USAGE
    exit 2
fi
mac_run=$1 report=$2 dry=${3:-} tag=- sha=-
cd "$here/../../.." || exit 2
gh="${GH_BIN:-$PWD/scripts/lib/gh-read.sh}"
# shellcheck source=scripts/lib/git-clean.sh
. scripts/lib/git-clean.sh && git_env_scrub || exit 2

nothing() { echo "cut-next-pre: nothing to do: $*"; exit 0; }
line() {
    echo "cut-next-pre: $tag: $*"
    [ -n "$dry" ] || printf 'news\t%s\t%s\tcut-next-pre: %s\n' "$tag" "$sha" "$*" >>"$report"
}
stop() { line "no pre-release: $*"; exit 1; }

git fetch origin main --tags --quiet || stop "cannot fetch main"
workflow=ci.yml
[ -z "$(git ls-tree --name-only origin/main .github/workflows/main-full.yml)" ] || workflow=main-full.yml
sha=$("$gh" run list --workflow "$workflow" --branch main --status success --limit 30 --json headSha,event \
    --jq 'map(select(.event != "pull_request"))[0].headSha // "-"') || stop "cannot read the runs of $workflow"
[ "$sha" != - ] || nothing "no green run of $workflow on main"

last=$(git -c versionsort.suffix=- tag --list 'v*' --sort=-version:refname | head -n 1)
[ -n "$last" ] || stop "there is no version tag to count from"
! git merge-base --is-ancestor "$sha" "$last" || nothing "the newest green run of main ($sha) is already in $last"
version=$(git show "$sha:VERSION") || stop "cannot read VERSION"
[ -z "$(git tag --list "v$version")" ] || stop "v$version is out, VERSION on main has to go up first"
number=$(git tag --list "v$version-pre.*" | sed 's/.*-pre\.//' | sort -n | tail -n 1)
tag="v$version-pre.$((${number:-0} + 1))"

if [ -z "$(git ls-tree --name-only "$sha" "docs/release/$tag-notes.md")" ]; then
    notes=$(bash scripts/release/gen-release-notes.sh --range "$last" "$sha") || stop "the notes cannot be made"
    grep -q '^- ' <<<"$notes" || nothing "no change since $last that a user notices"
    printf '%s\n' "$notes"
fi
why=$(bash "$here/cut-tag.sh" "$tag" "$sha" --dry-run 2>&1) || stop "$(tail -n 1 <<<"$why")"
[ -z "$dry" ] || { line "would be cut at $sha"; exit 0; }

"$mac_run" bare "$sha" "$tag" & bare_pid=$!
"$mac_run" channel "$sha" "$tag"; channel=$?
wait "$bare_pid"; bare=$?
[ "$bare$channel" = 00 ] || stop "throwaway Macs: clean install ended with $bare, update from the last full release with $channel (3 = no machine)"

why=$(bash "$here/cut-tag.sh" "$tag" "$sha" 2>&1) || stop "$(tail -n 1 <<<"$why")"
state=""
for _ in $(seq 60); do
    state=$("$gh" run list --workflow release.yml --branch "$tag" --limit 1 --json conclusion --jq '.[0].conclusion // ""')
    [ -z "$state" ] || break
    sleep 15
done
[ "$state" = success ] || { line "the tag is set, but its release job ended with '${state:-no answer in 15 minutes}'"; exit 1; }
latest=$("$gh" release view --json tagName --jq .tagName)
[ "$latest" = "$tag" ] || { line "is out, but a new user gets '${latest:-no answer}', the Latest release"; exit 1; }
line "is out and the Latest release: $("$gh" release view "$tag" --json url --jq .url). The Arch package can name it now."
