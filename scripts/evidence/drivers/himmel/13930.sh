#!/usr/bin/env bash
# evidence: a fast-local run whose suite selector runs over its time limit or fails ends with exit 2 and names the step on stderr, for the time limit also the limit and the merge base.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::printf "FAST-LOCAL UNAVAILABLE (classifier: %s)\n" "$why"
# not-shown: a selector that really runs for the whole limit (the stub ends with 124, the status GNU timeout reports: https://www.gnu.org/software/coreutils/manual/html_node/timeout-invocation.html), and a signal before the lock, which still ends the run without a line
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD/scripts"
work=$(mktemp -d "${TMPDIR:?}/ev-13930.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
r="$work/repo"
n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c user.name=t -c user.email=t@t -C "$r" "$@"; }

mkdir -p "$r/scripts/ci" "$r/scripts/handover" "$r/scripts/lib" "$work/anchor" "$work/home" || fail "no fixture folders"
cp -R "$src" "$work/anchor/scripts" || fail "cannot copy the program"
cp "$src/lib/timeout-bin.sh" "$r/scripts/lib/" || fail "cannot copy the timeout helper"
printf 'exit "$STUB_RC"\n' > "$r/scripts/ci/impacted-selection.sh" || fail "no selector stub"
printf 'exit 0\n' > "$r/scripts/ci/run-shell-tests.sh" || fail "no runner stub"
printf 'exit 0\n' > "$r/scripts/handover/suite-coverage.sh" || fail "no coverage stub"
printf 'scripts/test-row.sh\t3\n' > "$r/scripts/ci/suite-durations.tsv" || fail "no durations table"
: > "$r/scripts/ci/suite-tiers.tsv" || fail "no tiers table"
{ g init -q && g add -A && g commit -q -m seed; } || fail "cannot seed the fixture"
base=$(g rev-parse HEAD) || fail "no base"
g update-ref refs/remotes/origin/main "$base" || fail "no main ref"
printf 'change\n' > "$r/changed.txt" || fail "no change"
{ g add -A && g commit -q -m change; } || fail "no head commit"

bad=""
check() {
    local rc=0 out
    out=$(cd "$r" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR HOME="$work/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 STUB_RC="$1" \
        bash "$work/anchor/scripts/cr/impacted-suites.sh" --fast-local "$base..HEAD" --state-dir "$work/state" --lock-dir "$work/mutex" 2>&1) || rc=$?
    echo "-- selector exit $1: fast-local exit $rc"
    printf '%s\n' "${out:-(no output)}" | sed 's/^/   /'
    [ "$rc" -eq 2 ] || bad="$bad selector-$1-exit-$rc"
    grep -qF 'FAST-LOCAL UNAVAILABLE (classifier: suite selection, impacted-selection.sh' <<< "$out" || bad="$bad selector-$1-unnamed"
    grep -qF 'at step: choosing the fast suites' <<< "$out" || bad="$bad selector-$1-no-step"
    [ "$1" != 124 ] || grep -qF "over the time limit of 180s at merge base $base" <<< "$out" || bad="$bad selector-124-no-limit"
}
check 124
check 1

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
