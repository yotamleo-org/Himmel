#!/usr/bin/env bash
# evidence: One `owe.sh replace` hands an owed row to another owner: the new row keeps the ticket key, the old row is closed and names it, and no other row stays open.
# verify: fix
# mutate: scripts/handover/chief-kit/owe.sh::KEY="$(printf '%s' "$old" | jq -r '.key // ""')" || exit 4
# not-shown: the lock under two writers at once and a write cut by a full disk (https://man7.org/linux/man-pages/man2/flock.2.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
owe=scripts/handover/chief-kit/owe.sh
[ -f "$owe" ] || fail "no owed-ledger script at this ref"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT

bash "$owe" add --bucket "$w" --chief demo --kind step --key ACME-1 --text "check the report" \
    --metadata '{"actor":"operator"}' >/dev/null || fail "cannot file the first row"
bash "$owe" replace --bucket "$w" --id o1 --chief demo --text "check the report" \
    --metadata '{"actor":"chief"}' >/dev/null 2>&1
rc=$?
echo "owe.sh replace: exit $rc"

open="$(jq -rs '[.[] | select(.op == "close") | .ref] as $c
    | [.[] | select(.op == "add" and (.id as $i | $c | index($i) | not)) | "\(.id) owner=\(.actor) key=\(.key)"] | join(", ")' "$w/owed.jsonl")" ||
    fail "cannot read the ledger"
closed="$(jq -rs '[.[] | select(.op == "close") | "\(.ref) replaced by \(.superseded_by)"] | join(", ")' "$w/owed.jsonl")" ||
    fail "cannot read the ledger"
echo "open: $open"
echo "closed: ${closed:-none}"

[ "$rc" -eq 0 ] || fail "replace was refused"
[ "$open" = "o2 owner=chief key=ACME-1" ] || fail "the open row is not the corrected one"
[ "$closed" = "o1 replaced by o2" ] || fail "the old row does not name its successor"
echo "EVIDENCE-CLAIM holds"
