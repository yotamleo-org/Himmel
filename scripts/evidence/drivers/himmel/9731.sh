#!/usr/bin/env bash
# evidence: An operator go code makes the bypass daemon copy one named key from the repo env file into the OS secret store: a stale stored copy then matches the rotated value, output names only the key, no value reaches stdout, stderr, the log, a message or the secret store tool's argv; no go code or a bad or missing key name stores nothing.
# not-shown: the real macOS login Keychain and a real Telegram go reply, which need the operator's station
# mutate: scripts/station-ops/bypass-launchd.sh::"$SS_LIB/himmel-secrets" put --stdin
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/station-ops/test-bypass-secret-sync.sh ] || fail "no secret-sync suite at this ref"

echo "1. bash scripts/station-ops/test-bypass-secret-sync.sh"
out="$(bash scripts/station-ops/test-bypass-secret-sync.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(==|  FAIL|bypass secret-sync:)'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the secret-sync suite failed"
printf '%s\n' "$out" | grep -q ' passed, 0 failed$' || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
