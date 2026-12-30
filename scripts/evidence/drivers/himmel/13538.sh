#!/usr/bin/env bash
# evidence: with the setting PREPUBLISH_OFFBOX on google, pr-check-prepublish.sh check sends one suite of each kind (shell, JavaScript, fast, documented commands) to the test machine in one run, starts none of them on this computer, judges the logs that come back here, and writes a v 3 certificate that names the place of every suite and that verify accepts; a red log makes the check red; when no machine gives a result the check is red and still starts nothing here; the client takes a log that is missing, cut off, from another head or from another run for a red, never for a pass; all over stand-ins for the machine pools.
# verify: feature
# mutate: scripts/cr/pr-check-prepublish.sh::run --mode all --order
# not-shown: a run on a real Google machine or Boat sandbox, and that a real change gets the same answer there as here; the pull request names those runs (https://github.com/yotamleo-org/Himmel)
# not-shown: that the user who runs the tests cannot write a log and leaves nothing behind, which needs a real machine with a second user (https://github.com/yotamleo-org/Himmel)
# not-shown: the change of place, busy machines, the never-to-Boat list, the host key and the receipts, which test-pr-check-offbox.sh, test-google-pool.sh and test-pr-check-prepublish.sh cover (https://github.com/yotamleo-org/Himmel)
# not-shown: the operator's own setting on this computer, which only the operator turns on (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/vm/google/google-pool.sh ] || fail no-google-pool
[ -x scripts/cr/pr-check-offbox.sh ] || fail no-offbox-client

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13538.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

suite="$(bash scripts/cr/test-pr-check-prepublish.sh google-green google-red both-down 2>&1)"
rc=$?
echo "the last check with the setting google: exit $rc"
grep -E '^(PASS|FAIL|SKIP) (google-green|google-red|both-down|the off-box)' <<<"$suite" | cut -c 1-160
[ "$rc" = 0 ] || fail "last-check-cases-exit-$rc"
for name in google-green google-red both-down; do
    grep -Fxq "PASS $name" <<<"$suite" || fail "$name-not-shown"
done

suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh broken-logs 2>&1)"
rc=$?
echo "the client with broken logs: exit $rc"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
[ "$rc" = 0 ] || fail "broken-logs-exit-$rc"
grep -q '^PASS broken-logs: ' <<<"$suite" || fail broken-logs-not-shown

echo "EVIDENCE-CLAIM holds"
