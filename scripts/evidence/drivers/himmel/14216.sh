#!/usr/bin/env bash
# evidence: with the setting PREPUBLISH_LEFT_OUT on boat, pr-check-prepublish.sh check --tests github sends only the test that GitHub leaves out to Boat, certifies the change when that test is green there, and verify accepts the certificate; a red, skipped or cut test, no answer and a busy Boat give no certificate, and nothing starts on this computer instead; without the setting the change is refused as before; the program on the machine runs a daily test of main's own tier list with main's own runner, green as green and red as red; Google is never asked for a machine.
# verify: feature
# mutate: scripts/cr/pr-check-prepublish.sh::order=$(bash "$anchor/cr/pr-check-offbox.sh" left-out)
# not-shown: a run on a real Boat sandbox and how long the left-out tests take there; the pull request names those runs (https://github.com/yotamleo-org/Himmel)
# not-shown: the hours and starts of Boat's plan, a start that costs money, the never-to-Boat list, a fenced path and a damaged answer, which scripts/cr/test-pr-check-offbox.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the operator's own setting on this computer (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14216.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

for name in left-out-setting left-out-boat-only daily-batch; do
    grep -q "^case_${name//-/_}() {" scripts/cr/test-pr-check-offbox.sh || fail "$name-not-there"
    suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh "$name" 2>&1)"
    rc=$?
    echo "$name: exit $rc"
    grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
    [ "$rc" = 0 ] || fail "$name-exit-$rc"
    grep -q "^PASS $name: " <<<"$suite" || fail "$name-not-shown"
done

suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-prepublish.sh --part b 2>&1)"
rc=$?
echo "the last check with the setting: exit $rc"
grep -E '^(ok|FAIL) - LP' <<<"$suite" | cut -c 1-240
[ "$rc" = 0 ] || fail "last-check-rows-exit-$rc"
for row in LP1 LP2 LP3 LP4 LP5 LP6; do
    grep -q "^ok - $row " <<<"$suite" || fail "$row-not-shown"
done

echo "EVIDENCE-CLAIM holds"
