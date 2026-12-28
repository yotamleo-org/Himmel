#!/usr/bin/env bash
# evidence: with the operator's setting PREPUBLISH_TESTS_HERE on off, pr-check-prepublish.sh check without --tests github, --tests boat or --trial stops with exit code 2 and starts no suite, proof script, documented command or model replay and asks no test machine, also with a fenced path; it names check --tests github as the open way, writes no certificate and leaves an older one alone; settings that cannot be read stop it too; without the setting, and with on, the tests run as before; pr-check-offbox.sh tests-here reads both settings files and says off when one of them does; all over stand-ins that write down what is started.
# verify: feature
# mutate: scripts/cr/pr-check-prepublish.sh::0:off) die "no test may start on this computer
# not-shown: the advice that check --tests github gives with the setting, which the rows LP8 of test-pr-check-prepublish-b.sh cover (https://github.com/yotamleo-org/Himmel)
# not-shown: the operator's own setting on this computer and a run on a real test machine (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

show() {
    local label=$1 suite=$2 wanted=$3 out rc
    out="$(bash "$suite" tests-here 2>&1)"
    rc=$?
    echo "$label: exit $rc"
    grep -E '^(PASS|FAIL|SKIP) ' <<<"$out" | cut -c 1-160
    [ "$rc" = 0 ] || fail "$label-exit-$rc"
    grep -Fxq -- "$wanted" <<<"$out" || fail "$label-not-shown"
}

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14314.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
export HIMMEL_TMP_ROOT="$case_dir"

show last-check scripts/cr/test-pr-check-prepublish.sh 'PASS tests-here'
show settings scripts/cr/test-pr-check-offbox.sh 'PASS tests-here: no file in either home: nothing'

echo "EVIDENCE-CLAIM holds"
