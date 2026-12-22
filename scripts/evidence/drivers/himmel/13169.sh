#!/usr/bin/env bash
# evidence: on a GitHub Actions runner the shell-suite runner starts at most two suites at once, on 4 CPUs and on 16, one on 1 CPU, and an explicit SUITE_JOBS still wins.
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::[ "$suite_jobs" -le 2 ] || suite_jobs=2
# not-shown: a real run on a GitHub runner, its time to a green run and its retry count (the pull request's CI runs measure those; runner sizes: https://docs.github.com/en/actions/using-github-hosted-runners/using-github-hosted-runners/about-github-hosted-runners), the CPU count and the platform probe are stubbed.
# shellcheck disable=SC2016,SC2034,SC2154,SC2329
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
runner="$PWD/scripts/ci/run-shell-tests.sh"

block="$(sed -n '/^if \[ -n "\${SUITE_JOBS:-}" \]; then$/,/^_deny_unknown=0$/p' "$runner")"
[ -n "$block" ] || fail "no lane default in the runner"

lanes() {
  (
    getconf() { echo "$1"; }
    proc_tree_is_windows() { return 1; }
    _suite_num() { echo "$2"; }
    _ncpu=$1
    sandbox_active=0
    declare GITHUB_ACTIONS=true
    unset HIMMEL_TEST_FIXTURE
    if [ -n "${2:-}" ]; then SUITE_JOBS=$2; else unset SUITE_JOBS; fi
    eval "$(printf '%s\n' "$block" | sed 's/getconf _NPROCESSORS_ONLN/getconf '"$1"'/')"
    echo "$suite_jobs"
  )
}

bad=0
check() {
  echo "$1: $3"
  [ "$2" = "$3" ] || { echo "  want: $2"; bad=1; }
}

check "lanes on 4 CPUs" 2 "$(lanes 4)"
check "lanes on 16 CPUs" 2 "$(lanes 16)"
check "lanes on 1 CPU" 1 "$(lanes 1)"
check "lanes on 4 CPUs with SUITE_JOBS=3" 3 "$(lanes 4 3)"

if [ "$bad" = 0 ]; then
  echo "EVIDENCE-CLAIM holds"
else
  echo "EVIDENCE-CLAIM fails: the runner's lane count on a GitHub runner is not the expected one (two, or SUITE_JOBS when set)"
  exit 1
fi
