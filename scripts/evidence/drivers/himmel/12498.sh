#!/usr/bin/env bash
# evidence: the station's periodic run drains owe-spool rows into owed.jsonl and syncs the station to a newly merged main with no kit console waiter running, runs heal and usage only when no waiter is live, and a re-run changes nothing
# verify: fix
# mutate: scripts/handover/chief-kit/owed-events.py::parser.add_argument('--' + name.replace('_', '-'), required=name != 'chief')::+1
set -u
# not-shown: a real launchd timer firing the run and the station's installed_plugins.json moving (https://en.wikipedia.org/wiki/Launchd); the sync, heal and usage steps are stubs

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/station-ops/test-periodic-state.sh ] || fail "no periodic-state suite at this ref"

echo "1. bash scripts/station-ops/test-periodic-state.sh"
out="$(bash scripts/station-ops/test-periodic-state.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|SKIP|all passed|[0-9]+ failed)'
echo "   exit $rc"

grep -q '^SKIP' <<<"$out" && fail "a suite case skipped, so the drain claim is unproven"
[ "$rc" -eq 0 ] || fail "the periodic-state suite failed"
grep -q '^all passed' <<<"$out" || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
