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
parts() { printf '%s\n' "$@" > "$fx/picked"; got=$(cd "$repo" && bash "$here/pick-parts.sh" "$fx/picked" 2> "$fx/err" | tr '\n' ' '); }
parts scripts/ci/test-pick-tests.sh
is "one short test takes one runner" 'picked=["scripts/ci/test-pick-tests.sh"] parts=["1/1"] go= '
parts package:scripts/jira go:core
is "a package goes apart, Go to its own job" 'picked=["package:scripts/jira"] parts=["others 1/1"] go=core '
parts test-short.py
is "one short Python test takes one runner" 'picked=["test-short.py"] parts=["others 1/1"] go= '
nine=(bun:scripts/telegram scripts/lib/test-fleet-runtime.py scripts/telegram/chief-route.test.ts
    bun:scripts/config-ui package:scripts/jira scripts/handover/chief-kit/test-chief-wait-stream.py
    scripts/hooks/run-hook-with-bash.test.mjs package:marketplace/plugins/himmel-bus scripts/handover/chief-kit/test-owed-events.py)
parts "${nine[@]}"
labels='["others 1/6","others 2/6","others 3/6","others 4/6","others 5/6","others 6/6"]'
if [[ "$got" == *" parts=$labels "* ]]; then pass "six runners fit the nine entries"; else fail "wrong split: $got"; fi
: > "$fx/all"
for k in 1 2 3 4 5 6; do
    if bash "$here/pick-parts.sh" --others "$k/6" "$fx/picked" > "$fx/part" &&
        bash "$here/pick-parts.sh" --others "$k/6" "$fx/picked" > "$fx/again" &&
        [ -s "$fx/part" ] && cmp -s "$fx/part" "$fx/again"; then pass "part $k is stable"; else fail "missing or unstable part $k"; fi
    if awk -F '\t' 'NR == FNR { cost[$1] = $2; next } { total += cost[$0] } END { exit (total > 298) }' "$here/other-durations.tsv" "$fx/part"; then
        pass "part $k fits in 298 seconds"
    else fail "part $k exceeds the longest entry"; fi
    cat "$fx/part" >> "$fx/all"
done
if diff -u <(sort "$fx/picked") <(sort "$fx/all"); then pass "every entry runs exactly once"; else fail "lost or repeated entries"; fi
CI_MAX_SHARDS=2 parts "${nine[@]}"
if [[ "$got" == *' parts=["others 1/2","others 2/2"] '* ]]; then pass "the runner cap wins"; else fail "ignored cap: $got"; fi
parts test-{1..12}.py
if [[ "$got" == *' parts=["others 1/1"] '* ]]; then pass "twelve unlisted tests fit"; else fail "too many parts: $got"; fi
parts test-{1..13}.py
if [[ "$got" == *' parts=["others 1/2","others 2/2"] '* ]]; then pass "thirteen unlisted tests split"; else fail "wrong default duration: $got"; fi
parts go:core go:controlplane
is "Go alone needs no runner of the shell tests" 'picked=[] parts=[] go=core controlplane '
mkdir -p "$fx/ci" "$fx/lib"
cp "$here"/*.sh "$fx/ci/"; cp "$here/../lib/"*.sh "$fx/lib/"; cp "$here/suite-tiers.tsv" "$fx/ci/"
printf '#!/usr/bin/env bash\n' > "$fx/ci/run-shell-tests.sh"
echo scripts/ci/test-pick-tests.sh > "$fx/picked"
if got=$(cd "$repo" && bash "$fx/ci/pick-parts.sh" "$fx/picked" 2> "$fx/err"); then fail "without the table of skipped suites the pick is '$got'"; else pass "without the table of skipped suites the split is red"; fi
if grep -q 'the table of skipped suites cannot be read' "$fx/err"; then pass "and says why"; else fail "it is red for another reason: $(cat "$fx/err")"; fi
cp "$here"/{suite-reasons,other-durations}.tsv "$fx/ci/"
echo 'echo shard_total=1' > "$fx/ci/plan-shards.sh"
echo 'python3 test-x.py' > "$fx/test-x.sh"
printf 'test-x.py\ntest-x.sh\n' > "$fx/picked"
twins() { got=$(cd "$fx" && bash ci/pick-parts.sh picked 2> err | tr '\n' ' '); }
echo 'echo "[SKIP] test-x.sh — tier: daily only"' > "$fx/ci/run-shell-tests.sh"
twins
is "a skipped wrapper leaves Python to run" 'picked=["test-x.py"] parts=["others 1/1"] go= '
echo 'echo "[RUN ] test-x.sh"' > "$fx/ci/run-shell-tests.sh"
twins
is "a wrapper that runs covers its Python twin" 'picked=["test-x.sh"] parts=["1/1"] go= '
if [ "$(cat "$fx/err")" = 'covered by test-x.sh: test-x.py' ]; then pass "the log names both files once"; else fail "wrong log: $(cat "$fx/err")"; fi
echo 'python3 test-y.py' > "$fx/test-x.sh"
twins
is "a matching stem alone does not cover Python" 'picked=["test-x.sh","test-x.py"] parts=["1/1","others 1/1"] go= '
: > "$fx/picked"; got=$(cd "$repo" && bash "$here/pick-parts.sh" "$fx/picked" | tr '\n' ' ')
is "nothing picked, no runner" 'picked=[] parts=[] go= '
parts packaging/aur/test-pkgbuild.sh
is "a suite that never runs on GitHub, alone: nothing to run, and green" 'picked=[] parts=[] go= '
if grep -q '^not run here: packaging/aur/test-pkgbuild.sh (not run in CI' "$fx/err"; then pass "and the log names it with its reason"; else fail "the log does not name it: $(cat "$fx/err")"; fi
parts packaging/aur/test-pkgbuild.sh scripts/handover/chief-kit/test-chief-wait.sh scripts/ci/test-pick-tests.sh
is "beside another test it is left out, like a daily one" 'picked=["scripts/ci/test-pick-tests.sh"] parts=["1/1"] go= '
parts scripts/ci/test-that-is-nowhere.sh packaging/aur/test-pkgbuild.sh
is "a suite the runner does not know goes to a runner, which turns red" 'picked=["scripts/ci/test-that-is-nowhere.sh"] parts=["1/1"] go= '
parts scripts/hooks/test-check-cr-before-push-precommit.sh
is "a suite whose tool is missing where the pick is made still goes to a runner" 'picked=["scripts/hooks/test-check-cr-before-push-precommit.sh"] parts=["1/1"] go= '
printf '# no durations\n' > "$fx/empty.tsv"
CI_MAX_SHARDS=3 SUITE_DURATIONS="$fx/empty.tsv" parts scripts/ci/test-pick-tests.sh scripts/hooks/test-check-cr-before-push-precommit.sh
is "without durations every part starts, whatever the machine of the pick lacks" 'picked=["scripts/ci/test-pick-tests.sh","scripts/hooks/test-check-cr-before-push-precommit.sh"] parts=["1/3","2/3","3/3"] go= '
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
verdict() { PICK=$1 PART=$2 PARTS=$3 GO=${4:-skipped} MODULES=${5:-} bash -e -c "$gate"; }
if verdict success success '["1/1"]' && verdict success skipped '[]' && verdict success skipped '[]' success core; then pass "the job tests is green when all parts are, or nothing is picked"; else fail "the job tests is red without a reason"; fi
if verdict success failure "$labels"; then fail "tests accepted a failed numbered part"; else pass "a failed numbered part turns tests red"; fi
for bad in 'failure skipped []' 'cancelled skipped []' 'success failure ["1/1"]' 'success cancelled ["1/1"]' 'success skipped ["1/1"]' 'success skipped [] failure core' 'success skipped [] cancelled core' 'success skipped [] skipped core'; do
    read -r a b c d e <<< "$bad"
    if verdict "$a" "$b" "$c" "$d" "$e"; then fail "the job tests is green with: $bad"; else pass "the job tests is red with: $bad"; fi
done

[ "$failures" -eq 0 ] || { echo "FAIL: $failures case(s) failed"; exit 1; }
