#!/usr/bin/env bash
# evidence: Enabling the Telegram bridge on a Mac lints the rendered launchd plist with plutil before it is written or bootstrapped, and a plist that fails the lint is never installed or loaded; the Linux systemd path is untouched.
# not-shown: a real launchctl bootstrap into the operator's login session and a real plutil, which need the Mac station
# mutate: scripts/himmelctl/lib/bridge-persistence.js::const lint = lintPlist(tmp);
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
t=scripts/himmelctl/test/bridge-persistence.test.js
[ -f "$t" ] || fail "no bridge-persistence suite at this ref"
grep -q 'plutil_lint' "$t" || fail "the suite has no plutil lint case at this ref"

echo "1. node --test $t (launchctl, plutil and systemctl are PATH stubs in a temp HOME)"
out="$(node --test "$t" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(not ok|# (pass|fail)|ℹ (pass|fail))'
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the bridge-persistence suite failed"
echo "EVIDENCE-CLAIM holds"
