#!/usr/bin/env bash
# evidence: With a dotenv file the lane resolver is not allowed to read, the lane list still prints with exit 0 and one stderr line names the skipped file; with a config file it cannot read, it still fails (rows of the resolver's dotenv suite).
# verify: fix
# mutate: scripts/lanes/resolve.mjs::if (!optional || !
# not-shown: a real permission error from the suite sandbox's /dev/null cover; the read error is injected because root reads a mode-000 file (https://man7.org/linux/man-pages/man7/capabilities.7.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/lanes/tests/resolve-dotenv.test.mjs
[ -f "$suite" ] || fail "the dotenv suite is absent at this ref"

echo "the resolver's dotenv suite"
out="$(node --test --test-reporter=tap "$suite" 2>&1)"
rc=$?
printf '%s\n' "$out" | sed -n 's/^# \(pass\|fail\) \([0-9]*\)$/   \1 \2/p; s/^ *not ok/   not ok/p'
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the suite failed"
printf '%s\n' "$out" | grep -qE '^# pass [1-9]' || fail "no row ran"
echo "EVIDENCE-CLAIM holds"
