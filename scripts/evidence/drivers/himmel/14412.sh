#!/usr/bin/env bash
# evidence: The shell runner refuses a zero-case tally, records its failure and keeps a whole-suite skip separate from a pass.
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::if [ "$cases" = none ]; then::+1
# not-shown: remote upload and parallel scheduling
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || exit 2
root="${TMPDIR:?}/counts-$$"
mkdir "$root" || exit 2
printf '%s\n' 'echo "Results: 0 passed, 0 failed"' > "$root/test-empty.sh" || exit 2
printf '%s\n' 'echo "SKIP all — tool missing"' > "$root/test-away.sh" || exit 2
printf '%s\n' 'echo "Results: 1 passed, 0 failed"' > "$root/test-one.sh" || exit 2
echo "Running three suites that all exit zero"
HIMMEL_TMP_ROOT="$root/scratch" SUITE_LOCK_DIR="$root/lock" SUITE_HOST_LOCK="$root/host" HIMMEL_SUITE_LEDGER="$root/runs" \
  SUITE_MANIFEST="$root/manifest" bash scripts/ci/run-shell-tests.sh "$root" > "$root/log" 2>&1
rc=$?
sed -En -e "s|$root/||g" -e '/^\[(FAIL|SKIP|PASS)\] /p' -e '/ran no case$/p' "$root/log"
echo "Runner exit $rc"
[ "$rc" = 1 ] || fail "wrong exit"
grep -Fq "[FAIL] $root/test-empty.sh (rc=1," "$root/log" || fail "missing failure"
grep -Fq "[SKIP] $root/test-away.sh — ran no case: tool missing" "$root/log" || fail "missing skip"
grep -Fq "[PASS] $root/test-one.sh " "$root/log" || fail "missing pass"
grep -q '^none .*test-away\.sh$' "$root/manifest" || fail "missing whole-suite skip in manifest"
echo "Manifest distinguishes a suite that started and ran no case"
grep -q 'test-empty\.sh.*"rc":1,' "$root/runs" || fail "missing failure in ledger"
grep -q 'test-one\.sh.*"rc":0,' "$root/runs" || fail "missing pass in ledger"
skip_rc=0
grep 'test-away\.sh' "$root/runs" || skip_rc=$?
[ "$skip_rc" = 1 ] || fail "could not confirm the skip is absent from the ledger"
echo "Ledger records the failure and the pass"
echo "EVIDENCE-CLAIM holds"
