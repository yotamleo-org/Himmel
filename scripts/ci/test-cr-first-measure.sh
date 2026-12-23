#!/usr/bin/env bash
# Test for scripts/ci/cr-first-measure.sh.
# The bundle fixture is two real merged PRs (#3222, #3215) as the script's own
# --dump wrote them from the live API; the expected counts below were read off
# the raw API by hand, not from the script.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/ci/cr-first-measure.sh"
FIXTURE="$ROOT/scripts/ci/fixtures/cr-first-measure-bundle.jsonl"

fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }
has() { if printf '%s\n' "$3" | grep -qF -- "$2"; then ok "$1"; else bad "$1: want '$2' in: $3"; fi; }

if bash -n "$SCRIPT"; then ok "syntax (bash -n)"; else bad "syntax"; fi

out="$(bash "$SCRIPT" --bundle "$FIXTURE" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then ok "rc 0 on the real bundle"; else bad "rc $rc: $out"; fi

has "3222 rows" "pr=3222 runs=3 superseded=2 cr_superseded=1" "$out"
has "3215 rows" "pr=3215 runs=6 superseded=5 cr_superseded=2" "$out"
has "totals" "cr-first: prs=2 runs=9 superseded=7 cr_superseded=3" "$out"
has "head states" "cr-first: heads=9 flagged=3 clean=1 skipped=1 rate_limited=3 absent=1" "$out"
has "latency" "cr-first: review_latency_min n=4 median=13.9 p90=32.0" "$out"
has "latency p70 sits between the median and p90 (nearest rank, third of four)" "median=13.9 p90=32.0 p70=14.3" "$out"
has "3222 burn" "pr=3222 runs=3 superseded=2 cr_superseded=1 cr_superseded_jobs=0 cr_superseded_min=0.0" "$out"
has "burn" "cr-first: cr_superseded_jobs=110 cr_superseded_min=871.8 superseded_jobs=179 superseded_min=1591.5 total_jobs=261 total_min=2483.2 jobs_per_pr=130.5" "$out"

out="$(bash "$SCRIPT" --bogus 2>&1)"; rc=$?
if [ "$rc" -eq 2 ]; then ok "unknown flag is a usage error"; else bad "unknown flag rc $rc: $out"; fi

[ "$fails" -eq 0 ] && { echo "PASS: test-cr-first-measure"; exit 0; }
echo "FAIL: test-cr-first-measure ($fails)" >&2
exit 1
