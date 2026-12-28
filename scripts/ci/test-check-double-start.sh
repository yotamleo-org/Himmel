#!/usr/bin/env bash
# Promise: a CI run that would start a test file twice goes red and names both starters, and the shards leave out the listed repeats only where the JS jobs run.
# shellcheck disable=SC2016
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
CHECK="$REPO/scripts/ci/check-double-start.py"
# shellcheck source=../lib/fixture-tempdir.sh
. "$REPO/scripts/lib/fixture-tempdir.sh"
T=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0

tree() {
    local d="$T/$1"
    mkdir -p "$d/.github/workflows" "$d/scripts/ci" "$d/fx" "$d/scripts/hooks" "$d/pk/one/src" "$d/bn" &&
        git -C "$d" init -q || return 1
    printf '%s\n' 'jobs:' '  one:' '    steps:' \
        '      - run: ls fx/*.test.mjs && node --test --test-reporter=spec fx/[!j]*.test.mjs' >"$d/.github/workflows/ci.yml"
    : >"$d/fx/a.test.mjs"
    printf '%s\n' "$d"
}
job() { printf '%s\n' "  $2:" '    steps:' "${@:3}" >>"$1/.github/workflows/ci.yml"; }
shell_test() { printf '%s\n' "${@:2}" >"$1"; }

expect() {
    local name="$1" want="$2" dir="$3" out rc part
    shift 3
    out=$(python3 "$CHECK" "$dir" 2>&1)
    rc=$?
    if [ "$rc" != "$want" ]; then
        FAIL=$((FAIL + 1))
        echo "FAIL: $name -> rc $rc, want $want: $out"
        return
    fi
    for part in "$@"; do
        case "$out" in
            *"$part"*) ;;
            *) FAIL=$((FAIL + 1)); echo "FAIL: $name -> no '$part' in: $out"; return ;;
        esac
    done
    PASS=$((PASS + 1))
    echo "  PASS: $name"
}

d=$(tree clean) || exit 1
expect "one job, one start" 0 "$d" "1 test files"

d=$(tree twosteps) || exit 1
printf '%s\n' '      - run: node --test fx/a.test.mjs' >>"$d/.github/workflows/ci.yml"
expect "two steps of one job are two starts" 1 "$d" "one and one"

d=$(tree branches) || exit 1
job "$d" two "      - if: matrix.os == 'a'" '        run: node --test fx/b.test.mjs' "      - if: matrix.os == 'b'" '        run: node --test fx/b.test.mjs'
: >"$d/fx/b.test.mjs"
printf 'fx/b.test.mjs\tone\tthe glob of the first job takes it too\n' >"$d/scripts/ci/double-start-allow.txt"
expect "two steps with different if lines are one start" 0 "$d"

d=$(tree events) || exit 1
: >"$d/fx/j.test.mjs"
shell_test "$d/fx/test-j.sh" 'node --test j.test.mjs'
printf 'fx/test-j.sh\n' >"$d/scripts/ci/run-by-js-job.txt"
job "$d" two "      - if: github.event_name == 'schedule'" '        run: node --test fx/j.test.mjs'
expect "a step of some events only does not cover a listed test" 1 "$d" "no job runs fx/j.test.mjs"
sed "s/github.event_name == 'schedule'/github.event.schedule == '0 0 * * *'/" "$d/.github/workflows/ci.yml" >"$d/ci.new" &&
    mv "$d/ci.new" "$d/.github/workflows/ci.yml"
expect "a step of one schedule does not cover a listed test" 1 "$d" "no job runs fx/j.test.mjs"

d=$(tree guarded) || exit 1
: >"$d/fx/j.test.mjs"
shell_test "$d/fx/test-a.sh" '[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || node --test "$(dirname "$0")/j.test.mjs"'
expect "a start left out on GitHub needs a job that runs the file" 1 "$d" "fx/test-a.sh leaves fx/j.test.mjs out"

d=$(tree spaced) || exit 1
shell_test "$d/fx/test-a.sh" 'node --test a.test.mjs'
printf 'fx/test-a.sh \n' >"$d/scripts/ci/run-by-js-job.txt"
expect "a listed path with a space behind it is refused" 1 "$d" "no space around it"

d=$(tree neverrun) || exit 1
shell_test "$d/fx/test-a.sh" 'node --test a.test.mjs'
printf 'SKIP_LIST="\nfx/test-a.sh\n"\n' >"$d/scripts/ci/run-shell-tests.sh"
expect "a shell test the runner always skips starts no file" 0 "$d"

d=$(tree spec) || exit 1
: >"$d/bn/d.spec.ts"
job "$d" bun '      - run: bun test bn/d.spec.ts'
job "$d" two '      - run: bun test bn/d.spec.ts'
expect "a spec file counts like a test file" 1 "$d" "bun and two"

d=$(tree bare) || exit 1
job "$d" two '      - working-directory: fx' '        run: node --test --test-reporter=spec'
expect "a runner with no file starts what it finds below its folder" 1 "$d" "one and two"

d=$(tree subset) || exit 1
: >"$d/pk/one/src/p.test.ts" && : >"$d/pk/one/src/q.test.ts"
printf '{"scripts":{"test":"bun test src/p.test.ts"}}\n' >"$d/pk/one/package.json"
job "$d" packages '    strategy:' '      matrix:' '        include:' '          - pkg: x' '            dir: pk/one' '    steps:' '      - run: npm test'
shell_test "$d/pk/one/test-q.sh" 'bun test src/q.test.ts'
printf 'pk/one/test-q.sh\n' >"$d/scripts/ci/run-by-js-job.txt"
expect "a package's npm test covers only the files it names" 1 "$d" "no job runs pk/one/src/q.test.ts"

d=$(tree twojobs) || exit 1
job "$d" two '      - run: node --test fx/a.test.mjs'
expect "a second job is named beside the first" 1 "$d" "fx/a.test.mjs is started twice" "one and two"

d=$(tree cwd) || exit 1
job "$d" two '      - working-directory: fx' '        run: node --test a.test.mjs'
expect "a start from a working directory counts" 1 "$d" "one and two"

d=$(tree shell) || exit 1
shell_test "$d/fx/test-a.sh" 'exec node --test "$REPO/fx/a.test.mjs"'
expect "a shell test that repeats a job is named" 1 "$d" "fx/test-a.sh and one"

printf 'fx/test-a.sh\n' >"$d/scripts/ci/run-by-js-job.txt"
expect "a listed shell test is not a second start" 0 "$d"

shell_test "$d/fx/test-a.sh" '[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || node --test "$(dirname "$0")/a.test.mjs"'
: >"$d/scripts/ci/run-by-js-job.txt"
expect "a start left out on GitHub is not a second start" 0 "$d"

d=$(tree array) || exit 1
shell_test "$d/fx/test-a.sh" 'SPECS=("a|1/1|a.test.mjs")' 'node --test "${paths[@]}"'
expect "a file named in a list counts when the test runs a runner" 1 "$d" "fx/test-a.sh and one"

d=$(tree names) || exit 1
shell_test "$d/fx/test-a.sh" 'grep -q case fx/a.test.mjs'
expect "naming a file without a runner starts nothing" 0 "$d"

d=$(tree quoted) || exit 1
shell_test "$d/fx/test-a.sh" 'check "runs" "node --test fx/a.test.mjs"' 'echo "node --test"'
expect "a runner inside a quoted string starts nothing" 0 "$d"

d=$(tree yaml) || exit 1
shell_test "$d/fx/test-a.sh" 'cat <<E' '  - run: bash quiet.sh -- node --test a.test.mjs' 'E'
expect "a workflow line written by a shell test starts nothing" 0 "$d"

d=$(tree through) || exit 1
shell_test "$d/fx/test-a.sh" 'out=$(bash quiet.sh suite -- node --test a.test.mjs 2>&1)'
expect "a runner handed to another command counts" 1 "$d" "fx/test-a.sh and one"

d=$(tree byname) || exit 1
: >"$d/fx/test-s.sh"
job "$d" two '      - run: bash "$GITHUB_WORKSPACE/live.sh" run -- bash fx/test-s.sh'
expect "a shell test a job starts by name also runs in the shards" 1 "$d" "fx/test-s.sh is started twice" "the shell shards and two"
printf 'SKIP_LIST="\nfx/test-s.sh\n"\n' >"$d/scripts/ci/run-shell-tests.sh"
expect "a shell test the runner always skips is started once" 0 "$d"

d=$(tree checker) || exit 1
: >"$d/fx/check-test-x.sh"
job "$d" two '      - run: bash fx/check-test-x.sh'
expect "a lint whose name holds test- is not a shell test" 0 "$d"

d=$(tree inpackage) || exit 1
: >"$d/pk/one/test-p.sh"
printf '{"scripts":{"test":"node --test && bash test-p.sh"}}\n' >"$d/pk/one/package.json"
job "$d" packages '    strategy:' '      matrix:' '        include:' '          - pkg: x' '            dir: pk/one' '    steps:' '      - run: npm test'
expect "a shell test inside a package's npm test counts" 1 "$d" "packages and the shell shards"

d=$(tree lost) || exit 1
: >"$d/fx/j.test.mjs"
shell_test "$d/fx/test-j.sh" 'node --test j.test.mjs'
printf 'fx/test-j.sh\n' >"$d/scripts/ci/run-by-js-job.txt"
expect "a listed test whose file no job runs is refused" 1 "$d" "no job runs fx/j.test.mjs"

d=$(tree allow) || exit 1
shell_test "$d/fx/test-a.sh" 'node --test a.test.mjs'
printf 'fx/a.test.mjs\tfx/test-a.sh\twanted\n' >"$d/scripts/ci/double-start-allow.txt"
expect "an allow row with a reason is honoured" 0 "$d"
printf 'fx/a.test.mjs\tfx/test-a.sh\n' >"$d/scripts/ci/double-start-allow.txt"
expect "an allow row without a reason is refused" 1 "$d" "tab-separated"

d=$(tree hooklib) || exit 1
: >"$d/scripts/hooks/h.test.mjs"
printf '%s\n' "for glob in 'scripts/hooks/*.test.mjs'; do :; done" >"$d/scripts/hooks/check-hook-lib-suites.sh"
job "$d" hooks '      - run: bash scripts/hooks/check-hook-lib-suites.sh'
job "$d" two '      - run: node --test scripts/hooks/h.test.mjs'
expect "the hook and lib runner counts as a job" 1 "$d" "hooks and two"

d=$(tree bun) || exit 1
: >"$d/bn/b.test.ts"
job "$d" bun '      - run: bash scripts/ci/run-bun-tests.sh bn --dots'
job "$d" two '      - run: bun test bn/b.test.ts'
expect "a folder given to the bun runner counts" 1 "$d" "bun and two"
mkdir -p "$d/bn/deep" && : >"$d/bn/deep/c.test.mjs"
job "$d" three '      - run: node --test bn/deep/c.test.mjs'
job "$d" four "      - run: bash scripts/ci/run-bun-tests.sh bn --path-ignore-patterns='bn/*.test.mjs'"
: >"$d/bn/b.test.ts"
printf '%s\t%s\twanted\n' bn/b.test.ts two bn/b.test.ts four bn/deep/c.test.mjs bun >"$d/scripts/ci/double-start-allow.txt"
expect "an ignore pattern of the bun runner reaches into folders" 0 "$d"

d=$(tree npm) || exit 1
: >"$d/pk/one/src/p.test.ts"
job "$d" packages '    strategy:' '      matrix:' '        pkg: [one]' '        include:' \
    '          - pkg: x' '            dir: pk/one' '    steps:' '      - run: npm test'
job "$d" two '      - run: bun test pk/one/src/p.test.ts'
expect "a package's own npm test counts" 1 "$d" "packages and two"

expect "this repository starts each test file once" 0 "$REPO"

listed() { "$@" bash "$REPO/scripts/ci/run-shell-tests.sh" --list "$REPO/scripts/state" 2>&1 || echo "LIST-FAILED rc $?"; }
row() {
    if grep -q -- "$2" <<<"$3" && ! grep -q '^LIST-FAILED' <<<"$3"; then
        PASS=$((PASS + 1)); echo "  PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 -> $(grep -m3 -- state-core <<<"$3")"
    fi
}
row "where the JS jobs run, the shards skip a listed test" '^\[SKIP\] .*test-state-core\.sh .*a JS job' "$(listed env HIMMEL_JS_JOBS_RUN=1)"
row "elsewhere the same test runs" '^\[RUN \] .*test-state-core\.sh' "$(listed env -u HIMMEL_JS_JOBS_RUN)"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
