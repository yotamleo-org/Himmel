#!/usr/bin/env bash
# evidence: An open proof step from a PR fires immediately without storing due, even when a legacy caller supplies a future date.
# verify: fix
# mutate: scripts/handover/chief-kit/proof_wake.py::return row.get('source_pr') is not None
# not-shown: live worker launch and delivery (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
kit=scripts/handover/chief-kit
bucket="${TMPDIR:?}/proof-13095-$$"
mkdir "$bucket" || fail "no scratch bucket"
trap 'rm -rf "$bucket"' EXIT
id="$(bash "$kit/owe.sh" add --bucket "$bucket" --chief c --kind step --key ACME-1 --text 'check the merge' \
    --metadata '{"action":"next-step","actor":"proof","source_pr":42,"due":"2099-12-31"}')" || fail "cannot record proof"
jq -e 'has("due") | not' "$bucket/owed.jsonl" >/dev/null || fail "stored a due date"
python3 -I "$kit/proof_wake.py" fired --bucket "$bucket" | jq -e --arg id "$id" '[.[].rows[].id] == [$id]' >/dev/null || fail "open proof did not fire"
if ! python3 -I "$kit/test-owed-service.py" > "$bucket/service.log" 2>&1; then
    cat "$bucket/service.log" >&2
    fail "stream proof notifications regressed"
fi
echo "EVIDENCE-CLAIM holds"
