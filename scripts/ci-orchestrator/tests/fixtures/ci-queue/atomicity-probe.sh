#!/usr/bin/env bash
# tests/fixtures/ci-queue/atomicity-probe.sh
# O_APPEND atomicity probe: W concurrent writers each append R ~150-byte JSON lines to ONE file, then every line must land whole.
# Guards the inherited single-line O_APPEND property the ledger rests on (not the P3.3 claim-race test).
# Output: "PASS" (rc 0) or "FAIL: <reason>" (rc 1). Interleave is probabilistic. bash 3.2-safe (no associative arrays, no mapfile).
set -euo pipefail

W=8 R=500
f=$(mktemp)
trap 'rm -f "$f"' EXIT
w() { local id=$1 i=0; while [ "$i" -lt "$R" ]; do
  printf '{"v":1,"jobId":"job-%d","pad":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}\n' "$id" >> "$f"
  i=$((i+1)); done; }
i=0; while [ "$i" -lt "$W" ]; do w "$i" & i=$((i+1)); done; wait
total=$(wc -l < "$f" | tr -d ' ')
[ "$total" -eq $((W*R)) ] || { echo "FAIL: line count $total != $((W*R))"; exit 1; }
bad=$(grep -c -v -E '^\{"v":1,"jobId":"job-[0-9]+","pad":"a+"\}$' "$f" || true)
[ "$bad" -eq 0 ] || { echo "FAIL: $bad malformed/interleaved lines"; exit 1; }
echo PASS
