#!/usr/bin/env bash
# evidence: a final check reports seconds for its suite run and total and gives its batch final-check priority.
# verify: fix
# not-shown: scheduling under contention and the hosted check run (https://github.com/yotamleo-org/Himmel)
# mutate: scripts/cr/pr-check-prepublish.sh::start_phase shell-suites
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/cr/test-pr-check-prepublish.sh
part=scripts/cr/ev-13143-part.sh
trap 'rm -f "$part"' EXIT

{
    sed '/^if \[ "\$part" = a \]; then$/,$d' "$suite"
    cat <<'ROWS'
git checkout -q -B topic
echo work > scripts/sample/code
commit work
check 0
printf '%s\n' "$out" | grep '^TIMES '
grep -Eq '^TIMES +[0-9]+s shell-suites$' <<< "$out" || fail "no shell suite timing"
grep -Eq '^TIMES +[0-9]+s total$' <<< "$out" || fail "no total"
grep -qx 'final=1' "$LOG" || fail "missing final-check priority"
echo ROW-HELD
ROWS
} > "$part" || fail "cannot build the fixture run"

out="$(bash "$part" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|ROW-HELD|TIMES)'
echo "   exit $rc"
if [ "$rc" != 0 ] || ! grep -qx ROW-HELD <<<"$out"; then fail "the final check did not report time and mark its batch"; fi
echo "EVIDENCE-CLAIM holds"
