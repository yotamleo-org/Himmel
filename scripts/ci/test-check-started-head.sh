#!/usr/bin/env bash
# scripts/ci/test-check-started-head.sh - started checks count only for a head that shows its whole change, and the robot starts them.
# Promise: checks started by hand would turn a branch green although they read its last commit only, the robot's proposal would wait for somebody to press, or a red check would be written as green.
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
head=$(git rev-parse HEAD)
[ -n "$ANSWERS" ] && [ "$*" = "api repos/o/r/compare/$head...main --jq .merge_base_commit.sha, (.files | length), (.files[] | .filename, .previous_filename // empty)" ] || exit 1
git merge-base "$head" main
git diff --name-only --no-renames "$head...main" > "$0.files"
echo "${MANY:-$(grep -c . "$0.files")}"
cat "$0.files"
GH
chmod +x "$tmp/bin/gh"
g() { git -C "$tmp/p" -c user.name=t -c user.email=t@invalid "$@"; }
add() { for f in "$@"; do mkdir -p "$tmp/p/$(dirname "$f")"; echo "$RANDOM" >> "$tmp/p/$f"; done; g add -A && g commit -q -m "$1"; }
ask() { (cd "$tmp/p" && PATH="$tmp/bin:$PATH" GITHUB_REPOSITORY=o/r ANSWERS="${1-yes}" bash "$HERE/check-started-head.sh") > "$tmp/said" 2>&1; echo $?; }
join() { g reset -q --hard "$(g commit-tree 'HEAD^{tree}' -p "$1" -p HEAD -m joined)"; }
two=(scripts/himmel/phase-program.commit scripts/hooks/lib/phase-pin.sh)

g init -q -b main
add "${two[@]}"
old=$(g rev-parse HEAD)
g switch -q -c robot
add "${two[@]}"
join main
check "the robot's two files, joined onto main: the checks may run" "$(ask)" "0"
check "GitHub does not answer: refused" "$(ask '')" "1"
g switch -q main
add other
g switch -q robot
check "main went on meanwhile: the checks may run" "$(ask)" "0"
check "main went on so far that the list of files is cut off: refused" "$(MANY=300 ask)" "1"
for f in .github/workflows/pr.yml scripts/ci/check-phase-program.sh scripts/ci/check-started-head.sh scripts/himmel/build-phase-program.sh; do
    g switch -q main
    add "$f"
    g switch -q robot
    check "main has a newer $f: refused" "$(ask)" "1"
    g update-ref refs/heads/main main~1
done

g switch -q main
add scripts/ci/check-phase-program.sh
g switch -q -c late
add "${two[@]}"
join main
g switch -q main
g mv scripts/ci/check-phase-program.sh scripts/ci/elsewhere.sh
g commit -q -m moved
g switch -q late
check "main has moved the check elsewhere: refused" "$(ask)" "1"

g switch -q -c more main
add "${two[@]}" third
join main
check "a third file beside the two: refused" "$(ask)" "1"
g switch -q -c else main
add third
join main
check "another file alone: refused" "$(ask)" "1"

g switch -q -c undo main
g rm -q other
add "${two[@]}"
join "$old"
check "the head holds a newer main than its first parent, and takes that back unread: refused" "$(ask)" "1"

g switch -q -c plain main
add hidden
add "${two[@]}"
check "plain commits: refused, the last one could hide the others" "$(ask)" "1"
join 'HEAD^'
check "joined onto a commit that is not on main: refused" "$(ask)" "1"

reads=$(awk '/^  [a-z-]+:$/ { job = $1 } /HEAD\^1|scan-scope\.sh/ { print job }' "$ROOT/.github/workflows/pr.yml" | sort -u)
asks=$(awk '/^  [a-z-]+:$/ { job = $1; asked = 0 } /^        if: [$][{][{] github\.event_name == .workflow_dispatch. [}][}]$/ { at = NR } /check-started-head\.sh$/ { asked = (NR - at == 3) } /HEAD\^1|scan-scope\.sh/ && !seen[job]++ && asked { print job }' "$ROOT/.github/workflows/pr.yml" | sort -u)
check "every job that reads the change asks first" "$asks" "$reads"
for started in pr.yml lockfile-release-age.yml; do
    check "$started can be started" "$(grep -c '^  workflow_dispatch:$' "$ROOT/.github/workflows/$started")" "1"
    check "the robot starts $started" "$(grep -c "gh workflow run $started --ref \"[$]BRANCH\"" "$ROOT/.github/workflows/phase-program.yml")" "1"
done
check "the robot proposes on the newest main" "$(grep -A1 'git fetch -q origin main$' "$ROOT/.github/workflows/phase-program.yml" | grep -c 'git switch -q -C "[$]BRANCH" FETCH_HEAD$')" "1"
check "the robot proposes again after a newer check" "$(grep -c 'git diff --quiet "[$]tip^1" HEAD -- .github/workflows/pr.yml scripts/ci/check-phase-program.sh scripts/ci/check-started-head.sh scripts/himmel/build-phase-program.sh || rc=0' "$ROOT/.github/workflows/phase-program.yml")" "1"
check "the robot may start workflows" "$(grep -c '^      actions: write$' "$ROOT/.github/workflows/phase-program.yml")" "1"

cat > "$tmp/bin/gh" <<'GH'
#!/bin/sh
case "$*" in *context=lint*) [ -z "${DOWN:-}" ] || exit 1 ;; esac
echo "$*" >> "$0.written"
GH
tell() { : > "$tmp/bin/gh.written"; PATH="$tmp/bin:$PATH" GITHUB_REPOSITORY=o/r GITHUB_SHA=abc GITHUB_RUN_ID=7 RESULTS="$1" bash "$HERE/report-started-checks.sh" > "$tmp/said" 2>&1; echo $?; }
wrote() { sed -nE 's|^api repos/o/r/statuses/abc -f context=([a-z-]+) -f state=([a-z]+) .*|\1 \2|p' "$tmp/bin/gh.written" | tr '\n' ','; }
four='{"lint":{"result":"success"},"tests":{"result":"failure"},"secret-scan":{"result":"cancelled"},"leak-classes":{"result":"skipped"}}'
check "a started run writes its results" "$(tell "$four")" "0"
check "only a green check is written as a success" "$(wrote)" "lint success,tests failure,secret-scan failure,leak-classes failure,"
check "GitHub does not take a result: the run turns red" "$(DOWN=yes tell "$four")" "1"
check "the other results are written all the same" "$(wrote)" "tests failure,secret-scan failure,leak-classes failure,"
check "no results: the run turns red" "$(tell '{}')" "1"
check "no answer about the jobs: the run turns red" "$(tell '')" "1"
only="    if: \${{ always() && github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/chore/phase-program' }}"
for row in 'pr.yml|secret-scan, leak-classes, security-scan, lint, tests' 'lockfile-release-age.yml|lockfile-release-age'; do
    file=$ROOT/.github/workflows/${row%%|*}
    awk '/^  [a-z-]+:$/ { on = ($1 == "started-results:") } on' "$file" > "$tmp/job"
    check "${row%%|*} writes the results of its required checks" "$(grep -cxF "    needs: [${row#*|}]" "$tmp/job")" "1"
    check "${row%%|*} writes them for the robot's branch alone" "$(grep '^    if:' "$tmp/job")" "$only"
    check "${row%%|*} gives the right to write them to that job alone" "$(grep -c 'statuses: write' "$file") $(grep -c '^      statuses: write$' "$tmp/job")" "1 1"
done

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
