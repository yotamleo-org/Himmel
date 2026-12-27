#!/usr/bin/env bash
# evidence: A second T3 judge launch record for a route number that has one is refused before anything is written, and a second look with its own number is recorded.
# verify: fix
# mutate: scripts/handover/launch-record.sh::first="$(grep -E " role=judge session=[^ ]* session_id=t3:.* route_id=$route_id( |\$)" "$log")"
# not-shown: the signature's own refusal of two records under one number, which this change leaves as it is; the repository that holds it is https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
d="$(mktemp -d "${TMPDIR:?}/14152.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
sha="$(printf 'a%.0s' {1..40})"
rec() {
    HIMMELCTL_CACHE_DIR="$d/cache" bash scripts/handover/launch-record.sh "$1" bare claude-t3 judge "t3:$1" claude-opus-5-5 "$2" high \
        --provider claudeAgent --head "$sha" --branch feat/demo 2>&1
}

rec judge-a 1a2b3c4d5e6f >/dev/null || fail "the first record was not taken"
out="$(rec judge-b 1a2b3c4d5e6f)"; rc=$?
echo "a second judge under the same route number: exit $rc"
[ "$rc" -eq 2 ] || fail "the second record was taken"
[ ! -e "$d/cache/launch-logs/judge-b.log" ] || fail "the refused record was written"
{ grep -q -- '--bind --pr' <<< "$out" && grep -q -- '--phase re-judge' <<< "$out"; } || fail "the refusal does not name both ways on"
{ rec judge-c 0f1e2d3c4b5a >/dev/null && [ -s "$d/cache/launch-logs/judge-c.log" ]; } || fail "a second look with its own number was not recorded"
echo "a second look with its own number: recorded"
echo "EVIDENCE-CLAIM holds"
