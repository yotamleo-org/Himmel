#!/usr/bin/env bash
# selector: tree-scan
# Promise: every picked test of a pull request reaches a runner, and a long pick is split over several.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
repo=$(cd "$here/../.." && pwd) || exit 1
fx=$(mktemp -d -t pick-parts.XXXXXX) || exit 1
trap 'rm -rf "$fx"' EXIT
failures=0
unset CI_MAX_SHARDS SUITE_DURATIONS
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
is() { if [ "$got" = "$2" ]; then pass "$1"; else fail "$1: want '$2' got '$got'"; fi; }
parts() { printf '%s\n' "$@" > "$fx/picked"; got=$(cd "$repo" && bash "$here/pick-parts.sh" "$fx/picked" "${count:-5}" 2> "$fx/err" | tr '\n' ' '); }
parts scripts/ci/test-pick-tests.sh
is "one short test takes one runner" 'picked=["scripts/ci/test-pick-tests.sh"] parts=["1/1"] go= go_here= '
parts package:scripts/jira go:core
is "a package goes apart, Go to its own workflow" 'picked=["package:scripts/jira"] parts=["others"] go=core go_here= '
count=3001 parts go:core
is "in a change GitHub's path filter may not read to its end, Go runs here" 'picked=[] parts=[] go=core go_here=core '
parts go:nowhere
is "a module without a workflow is refused" ""
: > "$fx/picked"; got=$(cd "$repo" && bash "$here/pick-parts.sh" "$fx/picked" 1 | tr '\n' ' ')
is "nothing picked, no runner" 'picked=[] parts=[] go= go_here= '
parts packaging/aur/test-pkgbuild.sh
is "a suite that never runs on GitHub, alone: nothing to run, and green" 'picked=[] parts=[] go= go_here= '
if grep -q '^not run here: packaging/aur/test-pkgbuild.sh (not run in CI' "$fx/err"; then pass "and the log names it with its reason"; else fail "the log does not name it: $(cat "$fx/err")"; fi
parts packaging/aur/test-pkgbuild.sh scripts/handover/chief-kit/test-chief-wait.sh scripts/ci/test-pick-tests.sh
is "beside another test it is left out, like a daily one" 'picked=["scripts/ci/test-pick-tests.sh"] parts=["1/1"] go= go_here= '
parts scripts/ci/test-that-is-nowhere.sh packaging/aur/test-pkgbuild.sh
is "a suite the runner does not know goes to a runner, which turns red" 'picked=["scripts/ci/test-that-is-nowhere.sh"] parts=["1/1"] go= go_here= '
parts scripts/hooks/test-check-cr-before-push-precommit.sh
is "a suite whose tool is missing where the pick is made still goes to a runner" 'picked=["scripts/hooks/test-check-cr-before-push-precommit.sh"] parts=["1/1"] go= go_here= '
printf '# no durations\n' > "$fx/empty.tsv"
CI_MAX_SHARDS=3 SUITE_DURATIONS="$fx/empty.tsv" parts scripts/ci/test-pick-tests.sh scripts/hooks/test-check-cr-before-push-precommit.sh
is "without durations every part starts, whatever the machine of the pick lacks" 'picked=["scripts/ci/test-pick-tests.sh","scripts/hooks/test-check-cr-before-push-precommit.sh"] parts=["1/3","2/3","3/3"] go= go_here= '
here_all() { printf '%s\n' "$@" > "$fx/shell"; ( cd "$repo" && bash "$here/pick-parts.sh" --all-run-here "$fx/shell" ) > /dev/null 2> "$fx/err"; }
if here_all scripts/ci/test-pick-tests.sh scripts/ci/test-plan-shards.sh; then pass "a part starts when the runner runs every picked test"; else fail "a part refused tests that run: $(cat "$fx/err")"; fi
if here_all scripts/ci/test-pick-tests.sh packaging/aur/test-pkgbuild.sh; then fail "a part hides a picked test the runner leaves out"; else pass "a part is red when the runner leaves out one of several"; fi
if grep -q 'packaging/aur/test-pkgbuild.sh$' "$fx/err" && ! grep -q 'test-pick-tests' "$fx/err"; then pass "and names that one"; else fail "the wrong test is named: $(cat "$fx/err")"; fi
long=()
while IFS=$'\t' read -r suite seconds; do
    case "$suite" in '#'* | '') continue ;; esac
    if [ "$seconds" -ge 100 ] && [ -f "$repo/$suite" ]; then long+=("$suite"); fi
    [ "${#long[@]}" -lt 12 ] || break
done < "$here/suite-durations.tsv"
parts "${long[@]}"
runners=$(sed -n 's/.* parts=\(\[.*\]\) go=.*/\1/p' <<< "$got" | jq 'length')
if [ "${runners:-0}" -gt 3 ]; then pass "twelve long tests are split ($runners runners)"; else fail "twelve long tests took ${runners:-no} runners"; fi

wf=$repo/.github/workflows/pr.yml
job() { awk -v j="  $1:" '$0 == j { on = 1; print; next } on && /^  [a-z]/ { exit } on' "$wf"; }
part=$(job part)
cat > "$fx/wanted" << 'TEXT'
--only-list "$RUNNER_TEMP/shell" --shard "$PART"
--all-run-here "$RUNNER_TEMP/shell"
fromJSON(needs.pick.outputs.parts)
TEXT
absent=""
while IFS= read -r text; do case "$part" in *"$text"*) ;; *) absent="$absent [$text]" ;; esac; done < "$fx/wanted"
if [ -z "$absent" ]; then pass "pr.yml runs every part"; else fail "pr.yml does not run the parts, it lacks:$absent"; fi
if [ "$(job tests | sed -n 's/^    if: //p')" = "\${{ always() }}" ]; then pass "the job tests always runs: GitHub takes a skipped check for a passed one"; else fail "the job tests can be skipped, and GitHub takes that for passed"; fi
gate=$(job tests | sed -n 's/^          \(\[ .*\)$/\1/p')
verdict() { PICK=$1 PART=$2 PARTS=$3 bash -e -c "$gate"; }
if verdict success success '["1/1"]' && verdict success skipped '[]'; then pass "the job tests is green when all parts are, or nothing is picked"; else fail "the job tests is red without a reason"; fi
for bad in 'failure skipped []' 'cancelled skipped []' 'success failure ["1/1"]' 'success cancelled ["1/1"]' 'success skipped ["1/1"]'; do
    read -r a b c <<< "$bad"
    if verdict "$a" "$b" "$c"; then fail "the job tests is green with: $bad"; else pass "the job tests is red with: $bad"; fi
done

[ "$failures" -eq 0 ] || { echo "FAIL: $failures case(s) failed"; exit 1; }
