#!/usr/bin/env bash
# evidence: pr-check-prepublish.sh check fails fast on cheap checks before any suite or ShellCheck, never runs the local CodeRabbit or the advisory ready-check, queues 60 seconds by default for a suite slot and then defers explicitly, bounds git fetch with a timeout, and writes a v2 certificate while verify still accepts v1 and v2 only at the exact head
# verify: fix
# mutate: scripts/cr/pr-check-prepublish.sh:162
set -u
# not-shown: a real busy suite semaphore and a hung network fetch; the suite stubs the runner and moves the origin away (https://www.gnu.org/software/coreutils/manual/html_node/timeout-invocation.html)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool=scripts/cr/pr-check-prepublish.sh
[ -f "$tool" ] || fail "no prepublish loop at this ref"

echo "1. the loop no longer runs the local CodeRabbit or the advisory ready-check"
if grep -Eq 'coderabbit-local[.]mjs|ready-check' "$tool"; then fail "the loop still names coderabbit-local.mjs or ready-check"; fi

echo "2. the suite lock wait defaults to 60 seconds, not 1800"
grep -qF "SUITE_LOCK_WAIT=\"\${SUITE_LOCK_WAIT:-60}\"" "$tool" || fail "the suite lock wait default is not 60"

echo "3. git fetch is bounded"
grep -qF "timeout \"\$net_timeout\" git fetch" "$tool" || fail "git fetch has no timeout"

echo "4. bash scripts/cr/test-pr-check-prepublish.sh"
out="$(bash scripts/cr/test-pr-check-prepublish.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^FAIL' | head -5
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the prepublish suite failed"
echo "EVIDENCE-CLAIM holds"
