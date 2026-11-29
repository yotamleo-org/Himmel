#!/usr/bin/env bash
# make-repo.sh <dir>: build the git repo the HIMMEL-9722 rows read changed files and tracked paths from.
# One squash commit per PR of files.tsv (subject `x (#<pr>)`), the tracked files the remainder basenames
# resolve to, the synthetic plan PRs, and the squash-lookup cases SQ1-SQ3; origin/main points at the head.
set -uo pipefail
dir="$1"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
while IFS= read -r v; do unset "$v"; done < <(env | sed -n 's/^\(GIT_[A-Za-z_]*\)=.*/\1/p')
g() { git -C "$dir" -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false "$@"; }
mkdir -p "$dir"
git init -q -b main "$dir"
put() { mkdir -p "$dir/$(dirname "$1")"; printf '%s\n' "$2" >>"$dir/$1"; }
for p in scripts/himmel-doctor.sh scripts/himmelctl/test/fixtures/bundle-lint/base/scripts/himmel-doctor.sh \
    scripts/handover/chief-kit/go.sh docs/internals/enforcement.md scripts/handover/chief-kit/test-quota-no-hang.sh \
    scripts/handover/chief-kit/chief-wait.sh scripts/handover/chief-kit/worker-event.sh scripts/a/dup.sh scripts/b/dup.sh; do
    put "$p" base
done
g add -A
g commit -q -m 'fixture base'
commit_pr() {
    local pr="$1"; shift
    local f
    for f in "$@"; do put "$f" "pr $pr"; done
    g add -A
    g commit -q --allow-empty -m "x (#$pr)"
}
last=''
while IFS="$(printf '\t')" read -r pr path; do
    if [ -n "$last" ] && [ "$pr" != "$last" ]; then
        g add -A
        g commit -q --allow-empty -m "x (#$last)"
    fi
    put "$path" "pr $pr"
    last="$pr"
done <"$here/files.tsv"
g add -A
g commit -q --allow-empty -m "x (#$last)"
commit_pr 9101 scripts/config-ui/alpha.ts
commit_pr 9102 scripts/config-ui/a.py scripts/config-ui/t.sh
put scripts/sq/one.txt y
g add -A
g commit -q -m 'y (#9001)' -m 'This body quotes (#5019), a PR merged earlier.'
for n in 1 2; do
    put "scripts/sq/two-$n.txt" z
    g add -A
    g commit -q -m "z$n (#9002)"
done
g update-ref refs/remotes/origin/main HEAD
