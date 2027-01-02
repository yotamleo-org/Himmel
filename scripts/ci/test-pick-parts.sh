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
eight=(bun:scripts/telegram scripts/lib/test-fleet-runtime.py scripts/telegram/chief-route.test.ts
    bun:scripts/config-ui package:scripts/jira scripts/handover/chief-kit/test-chief-wait-stream.py
    scripts/hooks/run-hook-with-bash.test.mjs scripts/handover/chief-kit/test-owed-events.py)
parts "${eight[@]}"
labels='["others 1/6","others 2/6","others 3/6","others 4/6","others 5/6","others 6/6"]'
if [[ "$got" == *" parts=$labels "* ]]; then pass "six runners fit the eight entries"; else fail "wrong split: $got"; fi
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
CI_MAX_SHARDS=2 parts "${eight[@]}"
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
printf '# test-x.py\npython3 test-y.py\n' > "$fx/test-x.sh"
twins
is "a shell test that names its Python twin only in a comment does not cover it" 'picked=["test-x.sh","test-x.py"] parts=["1/1","others 1/1"] go= '
: > "$fx/picked"; got=$(cd "$repo" && bash "$here/pick-parts.sh" "$fx/picked" | tr '\n' ' ')
is "nothing picked, no runner" 'picked=[] parts=[] go= '
parts packaging/aur/test-pkgbuild.sh
is "a suite that never runs on GitHub, alone: nothing to run, and green" 'picked=[] parts=[] go= '
if grep -q '^not run here: packaging/aur/test-pkgbuild.sh (needs docker' "$fx/err"; then pass "and the log names it with its reason"; else fail "the log does not name it: $(cat "$fx/err")"; fi
parts scripts/test-luna-upgrade-skill-vm.py scripts/lib/test-luna-upgrade-skill-vm.py
is "a Python test that needs a real VM is left out, the one of its helpers runs" 'picked=["scripts/lib/test-luna-upgrade-skill-vm.py"] parts=["others 1/1"] go= '
if grep -q '^not run here: scripts/test-luna-upgrade-skill-vm.py (drives a real VM' "$fx/err"; then pass "and the log names it with its reason too"; else fail "the log does not name it: $(cat "$fx/err")"; fi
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
run_step=$(awk '/^      - / { on = ($0 == "      - name: Run them") } on' <<< "$part")
floor=$repo/scripts/lanes/test-keep-floor.sh
if grep -qxF '          KEEP_FLOOR_GROUP2: names' <<< "$run_step" && grep -qF 'export KEEP_FLOOR_MANIFEST=' <<< "$run_step"; then pass "the step that runs the tests tells keep-floor which suites run beside it"; else fail "the step that runs the tests lets keep-floor run its suites a second time"; fi
grep -E '^ *(export KEEP_FLOOR_MANIFEST=|\{ echo .mode impacted.;)' <<< "$run_step" > "$fx/manifest.sh"
left_to_floor() { RUNNER_TEMP=$fx bash -c '. "$1" && . "$2" && kf_matrix_uncovered_group2 "$KEEP_FLOOR_MANIFEST"' _ "$fx/manifest.sh" "$floor" 2> /dev/null | tr '\n' ' '; }
bash -c '. "$1" && printf "%s\n" "${KF_G2_SUITES[@]}"' _ "$floor" > "$fx/shell"
got=$(left_to_floor)
is "keep-floor starts none of its suites when all are picked" ''
grep -vxF scripts/hooks/test-hook-rewrite-integrity.sh "$fx/shell" > "$fx/fewer"; mv "$fx/fewer" "$fx/shell"
got=$(left_to_floor)
is "and starts the one itself that no part runs" 'scripts/hooks/test-hook-rewrite-integrity.sh '
if [ "$(job tests | sed -n 's/^    if: //p')" = "\${{ always() }}" ]; then pass "the job tests always runs: GitHub takes a skipped check for a passed one"; else fail "the job tests can be skipped, and GitHub takes that for passed"; fi
gate=$(job tests | sed -n 's/^          \(\[ .*\)$/\1/p')
verdict() { PICK=$1 PART=$2 PARTS=$3 GO=${4:-skipped} MODULES=${5:-} ARCH=${6:-skipped} PACKAGE=${7:-} PROGRAM=${8:-skipped} DIGESTS=${9:-} LINT=${10:-skipped} LINT_TOOLS=${11:-} QUEUE=skipped GITHUB_EVENT_NAME=pull_request bash -e -c "$gate"; }
if verdict success success '["1/1"]' && verdict success skipped '[]' && verdict success skipped '[]' success core; then pass "the job tests is green when all parts are, or nothing is picked"; else fail "the job tests is red without a reason"; fi
for bad in 'failure skipped []' 'cancelled skipped []' 'success failure ["1/1"]' 'success cancelled ["1/1"]' 'success skipped ["1/1"]' 'success skipped [] failure core' 'success skipped [] cancelled core' 'success skipped [] skipped core'; do
    read -r a b c d e <<< "$bad"
    if verdict "$a" "$b" "$c" "$d" "$e"; then fail "the job tests is green with: $bad"; else pass "the job tests is red with: $bad"; fi
done
if verdict success skipped '[]' skipped '' success true; then pass "the job tests is green when the Arch package job is"; else fail "the job tests is red with a green Arch package job"; fi
for arch in failure cancelled skipped; do
    if verdict success skipped '[]' skipped '' "$arch" true; then fail "the job tests is green with a $arch Arch package job"; else pass "the job tests is red with a $arch Arch package job"; fi
done
if verdict success skipped '[]' skipped '' skipped '' success true; then pass "the job tests is green when the program job is"; else fail "the job tests is red with a green program job"; fi
for program in failure cancelled skipped; do
    if verdict success skipped '[]' skipped '' skipped '' "$program" true; then fail "the job tests is green with a $program program job"; else pass "the job tests is red with a $program program job"; fi
done
if verdict success skipped '[]' skipped '' skipped '' skipped '' success true; then pass "the job tests is green when the whole lint is"; else fail "the job tests is red with a green whole lint"; fi
for lint in failure cancelled skipped; do
    if verdict success skipped '[]' skipped '' skipped '' skipped '' "$lint" true; then fail "the job tests is green with a $lint whole lint"; else pass "the job tests is red with a $lint whole lint"; fi
done
# shellcheck disable=SC2016
case "$(job tests)" in *'LINT: ${{ needs.whole-lint.result }}'*'LINT_TOOLS: ${{ needs.pick.outputs.lint-tools }}'*) pass "the job tests reads the whole lint" ;; *) fail "the job tests does not read the whole lint" ;; esac
case "$(job whole-lint)" in *"if: \${{ needs.pick.outputs.lint-tools == 'true' }}"*'uses: ./.github/workflows/lint-results.yml'*) pass "a raised lint program starts the whole lint" ;; *) fail "a raised lint program does not start the whole lint" ;; esac
# shellcheck disable=SC2016
case "$(job tests)" in *'PROGRAM: ${{ needs.program.result }}'*'DIGESTS: ${{ needs.pick.outputs.program }}'*) pass "the job tests reads the program job" ;; *) fail "the job tests does not read the program job" ;; esac
case "$(job program)" in *'os: [ubuntu-24.04, macos-latest]'*'bash scripts/ci/check-phase-program.sh build origin/main'*) pass "the program is built on two kinds of machine" ;; *) fail "the program is not built on two kinds of machine" ;; esac
case "$(job arch-package)" in *'bash packaging/aur/test-pkgbuild.sh --runtime docker'*) pass "pr.yml has a job that runs the Arch package test" ;; *) fail "pr.yml has no job that runs the Arch package test" ;; esac
if [ "$(job arch-package | sed -n 's/^    if: //p')" = "\${{ needs.pick.outputs.arch == 'true' }}" ]; then pass "the Arch package job runs only when the pick asks for it"; else fail "the Arch package job does not wait for the pick to ask for it"; fi
mkdir -p "$fx/step/scripts/ci"
awk '/^      - name: Choose the tests of the changed files$/ { on = 1; next } on && /^(      - |  [a-z])/ { exit } on && body { print } on && /^        run: \|$/ { body = 1 }' "$wf" | sed 's/^          //' > "$fx/pick-step"
echo cat > "$fx/step/scripts/ci/pick-tests.sh"
echo : > "$fx/step/scripts/ci/pick-parts.sh"
cp "$here/touched.sh" "$fx/step/scripts/ci/"
cat > "$fx/step/scripts/ci/check-phase-program.sh" <<'STUB'
[ "$1" = same ]
STUB
commit() { git -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null commit -q "$@"; }
arch() {
    (
        cd "$fx/step" && rm -rf .git && git init -q . && commit --allow-empty -m base &&
            mkdir -p "$(dirname "$1")" && echo "$1" > "$1" && git add "$1" && commit -m change &&
            : > "$fx/output" && GITHUB_BASE_REF=${2:-main} RUNNER_TEMP=$fx GITHUB_OUTPUT=$fx/output bash -eo pipefail "$fx/pick-step" > /dev/null 2>&1
    ) || { echo error; return; }
    cat "$fx/output"
}
for path in packaging/aur/PKGBUILD 'packaging/aur/a "quoted" name' scripts/release/build-tarball.sh .github/workflows/pr.yml; do
    got=$(arch "$path"); is "a change to $path starts the Arch package job" 'arch=true'
done
for path in docs/packaging/aur/note.md scripts/release/build-tarball.sh.md; do
    got=$(arch "$path"); is "a change to $path does not" ''
done
got=$(arch .pre-commit-config.yaml); is "a raised ShellCheck asks for the whole lint" 'lint-tools=true'
got=$(arch docs/a.md staging); is "a pull request to another branch than main starts the program job" 'program=true'
echo 'exit 1' > "$fx/step/scripts/ci/check-phase-program.sh"
got=$(arch docs/a.md); is "a pull request to main is not asked whether its branch names the same program" ''
got=$(arch docs/a.md staging); is "another branch that names another program than the pull request stops the pick" error
echo 'exit 0' > "$fx/step/scripts/ci/check-phase-program.sh"
got=$(arch docs/a.md); is "a change to the program's digests starts the program job" 'program=true'
echo 'exit 2' > "$fx/step/scripts/ci/check-phase-program.sh"
got=$(arch docs/a.md); is "digests that cannot be compared stop the pick" error

[ "$failures" -eq 0 ] || { echo "FAIL: $failures case(s) failed"; exit 1; }
