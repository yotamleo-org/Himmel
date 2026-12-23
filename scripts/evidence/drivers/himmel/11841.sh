#!/usr/bin/env bash
# evidence: The weekly dependency reader prints a count line with the ended wait and its hours and a fail line naming the link whose blocker closed unbuilt, from a mirror, a chain registry and an event ledger, and changes none of them.
# verify: feature
# mutate: scripts/eval/deps/deps.py::false_blocks.setdefault((key, on), blocker["resolution"])
# not-shown: the station's own mirror and ledger, and the out-of-order and found-late items, which the dependency suite covers (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
deps="$root/scripts/eval/deps/deps.py"
[ -f "$deps" ] || fail "no recorder at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-11841.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/h"
mkdir -p "$w/h" "$w/mirror" "$w/ledger" "$w/state"
printf '{"schema":"himmel.chain-registry/1","chains":[]}\n' > "$w/registry.json"
printf -- '---\nkey: "ACME-2"\nstatusCategory: "Done"\nresolution: "Duplicate"\nresolved: "2026-03-09T12:00:00Z"\n---\n' > "$w/mirror/ACME-2.md"
printf -- '---\nkey: "ACME-1"\nstatusCategory: "To Do"\nlinks:\n  blocked_by: ["ACME-2"]\n  link_seen: {"ACME-2":"2026-03-09T00:00:00Z"}\n---\n' > "$w/mirror/ACME-1.md"

sums() { find "$w/mirror" "$w/ledger" "$w/state" "$w/registry.json" -type f -exec cksum {} + | sort; }
before="$(sums)"
out="$(TICKET_STATUS_STATE_DIR="$w/state" python3 -I "$deps" week --days 7 --now 2026-03-10T00:00:00Z \
    --mirror "$w/mirror" --registry "$w/registry.json" --ledger-dir "$w/ledger" 2>&1)"
rc=$?
echo "$out"
[ "$rc" -eq 0 ] || fail "exit $rc"
case "$out" in *"waits ended 1 (median 12 h;"*) ;; *) fail "no ended wait with its hours" ;; esac
case "$out" in *"fail: ACME-1 false-block on ACME-2 (Duplicate)"*) ;; *) fail "the unbuilt blocker is not on the fail line" ;; esac
[ "$(sums)" = "$before" ] || fail "a source file changed"
echo "EVIDENCE-CLAIM holds"
