#!/usr/bin/env bash
# evidence: The shell test runner reports a suite that left something out in the test sandbox as no verdict and never counts it as passed.
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::no_verdict=$((no_verdict + 1))
# not-shown: the single suites that leave rows out, which only the closed test sandbox can show (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
# shellcheck source=../../../lib/prim.sh
. "$root/scripts/lib/prim.sh" || { echo "setup: no shared library"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/test-pass.sh" || { echo "setup: write failed"; exit 2; }
printf '#!/usr/bin/env bash\necho "SKIP: NO VERDICT: the parser"\n' > "$w/test-left-out.sh" || { echo "setup: write failed"; exit 2; }
chmod +x "$w/test-pass.sh" "$w/test-left-out.sh" || { echo "setup: chmod failed"; exit 2; }

out="$(cd "$root" && HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp" SUITE_LOCK=0 bash scripts/ci/run-shell-tests.sh "$w" 2>&1)"; rc=$?
echo "runner exit $rc"
printf '%s\n' "$out" | grep -q '^ PASS: ' || { printf '%s\n' "$out" | tail -n 5; echo "setup: the runner ran no suite"; exit 2; }
printf '%s\n' "$out" | grep -E '^ NO VERDICT:|^ PASS:|^OK:'
printf '%s\n' "$out" | grep -q '^ NO VERDICT: 1 ' || fail "the suite that left something out is not listed as no verdict"
printf '%s\n' "$out" | grep -q '^ PASS: 1$' || fail "the suite that left something out is counted as passed"
[ "$rc" -eq 0 ] || fail "no verdict turned the run red"
echo "EVIDENCE-CLAIM holds"
