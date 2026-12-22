#!/usr/bin/env bash
# Promise: a nightly red in a local-tier suite is counted as a catch a PR-tier run would have skipped, and an unreadable input is never read as zero catches.
# selector: tree-scan
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"

SRC_ROOT="$(cd "$RST_FIXTURE_DIR/../.." && pwd)"
NC="$SRC_ROOT/scripts/ci/nightly-catch.sh"
W="$SUITE_LOCK_SANDBOX/nc"
mkdir -p "$W"

printf 'scripts/a/test-pr.sh\tpr\tcatch:1\nscripts/a/test-loc.sh\tlocal\tx\nscripts/a/test-loc2.sh\tlocal\tx\n' > "$W/tiers.tsv"

printf 'scripts/a/test-loc.sh\nscripts/a/test-pr.sh\nscripts/a/test-loc.sh\nscripts/a/test-untiered.sh\n' > "$W/red-mixed"
out=$(bash "$NC" --red-file "$W/red-mixed" --tiers "$W/tiers.tsv"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'nightly_catch_count 1' && grepq "$out" -x 'nightly_red_count 3' \
   && grepq "$out" -x 'catch scripts/a/test-loc.sh' && ! grepq "$out" -x 'catch scripts/a/test-pr.sh'; then
  pass "NC1: a failing local-tier suite on the nightly is a catch; pr-tier and untiered reds are not"
else fail "NC1: rc=$rc out: $out"; fi

printf 'scripts/a/test-pr.sh\n' > "$W/red-pr"
out=$(bash "$NC" --red-file "$W/red-pr" --tiers "$W/tiers.tsv"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'nightly_catch_count 0' && ! grepq "$out" '^catch '; then
  pass "NC2: only pr-tier reds -> catch count 0"
else fail "NC2: rc=$rc out: $out"; fi

: > "$W/red-none"
out=$(bash "$NC" --red-file "$W/red-none" --tiers "$W/tiers.tsv"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'nightly_catch_count 0' && grepq "$out" -x 'nightly_red_count 0'; then
  pass "NC3: a green sweep -> 0 and 0"
else fail "NC3: rc=$rc out: $out"; fi

out=$(bash "$NC" --red-file "$W/missing" --tiers "$W/tiers.tsv" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && ! grepq "$out" '^nightly_catch_count'; then pass "NC4: an unreadable red file is rc 2, never a zero"
else fail "NC4: rc=$rc out: $out"; fi
out=$(bash "$NC" --red-file "$W/red-mixed" --tiers "$W/missing" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && ! grepq "$out" '^nightly_catch_count'; then pass "NC5: an unreadable tier file is rc 2, never a zero"
else fail "NC5: rc=$rc out: $out"; fi
out=$(bash "$NC" --bogus 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then pass "NC6: an unknown option is a usage error"; else fail "NC6: rc=$rc"; fi

out=$(bash "$NC" --red-file "$W/red-mixed" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '^nightly_red_count 3$'; then pass "NC7: the repo's own suite-tiers.tsv is the default"
else fail "NC7: rc=$rc out: $out"; fi

if grepq "$(cat "$SRC_ROOT/.github/workflows/ci.yml")" 'bash scripts/ci/nightly-catch.sh --red-file'; then
  pass "NC8: ci.yml runs the nightly-catch helper on the full sweep"
else fail "NC8: ci.yml does not call nightly-catch.sh"; fi

rst_tally
