#!/usr/bin/env bash
# evidence: when the secret scan refuses a file, the vault autosync leaves exactly that file unstaged, commits and pushes the rest and alarms on every run; a scan that cannot run or whose report cannot be read commits nothing; a bare Himmel ticket number passes the scan and the same number with a tail does not.
# verify: fix
# not-shown: a real vault, its cron run and its alarm sink, which need the operator's station
# mutate: templates/luna-second-brain/scripts/vault-autosync.sh::_send_alert "vault-autosync STALL: the secret scan refused
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=templates/luna-second-brain/scripts/test-vault-autosync-stall.sh
[ -f "$suite" ] || fail "no autosync suite at this ref"

echo "1. the autosync suite"
out="$(bash "$suite" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|SKIP|(PASS|FAIL) S(2[7-9]|3[0-4]))' | sed 's/ — expected.*//; s/ — got.*//'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the autosync suite failed"
for row in S27 S28 S31b S33b S34b; do
  printf '%s\n' "$out" | grep -q "^PASS $row " || fail "row $row did not run"
done
echo "EVIDENCE-CLAIM holds"
