#!/usr/bin/env bash
# scripts/ci/test-check-started-head.sh - started checks count only for a head that shows its whole change, and the robot starts them.
# Promise: checks started by hand would turn a branch green although they read its last commit only, or the robot's proposal would wait for somebody to press.
# Platform guard: Linux/macOS bash 3.2+, git. The project and GitHub's answer are made up.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
tmp="$(tmpdir)" || { echo "FAIL: no scratch directory" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); fi; }

mkdir -p "$tmp/bin" "$tmp/p"
cat > "$tmp/bin/gh" <<'GH'
#!/bin/sh
head=${2#*compare/}
head=${head%...main}
[ -n "$ANSWERS" ] || exit 1
git merge-base "$head" main
git diff --name-only "$head...main" > "$0.files"
echo "${MANY:-$(grep -c . "$0.files")}"
cat "$0.files"
GH
chmod +x "$tmp/bin/gh"
g() { git -C "$tmp/p" -c user.name=t -c user.email=t@invalid "$@"; }
add() { echo "$1" > "$tmp/p/$1" && g add -A && g commit -q -m "$1"; }
ask() { (cd "$tmp/p" && PATH="$tmp/bin:$PATH" GITHUB_REPOSITORY=o/r ANSWERS="${1-yes}" bash "$HERE/check-started-head.sh") > "$tmp/said" 2>&1; echo $?; }
join() { g reset -q --hard "$(g commit-tree 'HEAD^{tree}' -p "$1" -p HEAD -m joined)"; }

g init -q -b main
add one
g switch -q -c robot
add pin
join main
check "one change joined onto main: the checks may run" "$(ask)" "0"
check "GitHub does not answer: refused" "$(ask '')" "1"
g switch -q main
add two
g switch -q robot
check "main went on meanwhile: the checks may run" "$(ask)" "0"
check "main went on so far that the list of files is cut off: refused" "$(MANY=300 ask)" "1"
g switch -q main
mkdir -p "$tmp/p/scripts/ci"
add scripts/ci/scan
g switch -q robot
old=$(git -C "$tmp/p" rev-parse 'HEAD^1')
check "main has newer checks than the branch: refused" "$(ask)" "1"
check "main has newer checks than the branch: the reason names the file" "$(grep -c 'scripts/ci/scan$' "$tmp/said")" "1"

g switch -q -c undo main
g rm -q two
g commit -q -m undo
join "$old"
check "it holds a newer main than its first parent, and could take that back unread: refused" "$(ask)" "1"
check "it holds a newer main than its first parent: the reason says where it left main" "$(grep -c "left main at $(g rev-parse main)" "$tmp/said")" "1"

g switch -q -c plain main
add hidden
add harmless
check "plain commits: refused, the last one could hide the others" "$(ask)" "1"
join 'HEAD^'
check "joined onto a commit that is not on main: refused" "$(ask)" "1"

reads=$(awk '/^  [a-z-]+:$/ { job = $1 } /HEAD\^1|scan-scope\.sh/ { print job }' "$ROOT/.github/workflows/pr.yml" | sort -u)
asks=$(awk '/^  [a-z-]+:$/ { job = $1 } /check-started-head\.sh/ { print job }' "$ROOT/.github/workflows/pr.yml" | sort -u)
check "every job that reads the change asks first" "$asks" "$reads"
for started in pr.yml lockfile-release-age.yml; do
    check "$started can be started" "$(grep -c '^  workflow_dispatch:$' "$ROOT/.github/workflows/$started")" "1"
    check "the robot starts $started" "$(grep -c "gh workflow run $started --ref \"[$]BRANCH\"" "$ROOT/.github/workflows/phase-program.yml")" "1"
done
check "the robot proposes on the newest main" "$(grep -A1 'git fetch -q origin main$' "$ROOT/.github/workflows/phase-program.yml" | grep -c 'git switch -q -C "[$]BRANCH" FETCH_HEAD$')" "1"
names=$(sed -n "s/^newer=.*-E '\([^']*\)'.*/\1/p" "$HERE/check-started-head.sh")
renews=$(sed -n 's/.*git diff --quiet "[$]tip^1" HEAD -- \(.*\) || rc=0$/\1/p' "$ROOT/.github/workflows/phase-program.yml")
check "the robot renews an open proposal for the same newer checks that refuse a start" "$(for p in $renews; do case "$p" in *.toml|*-ignore) echo "$p" ;; *) echo "$p/x" ;; esac; done | grep -cE "$names")" "7"
check "the robot may start workflows" "$(grep -c '^      actions: write$' "$ROOT/.github/workflows/phase-program.yml")" "1"

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
