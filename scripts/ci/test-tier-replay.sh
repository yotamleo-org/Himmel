#!/usr/bin/env bash
# selector: tree-scan
# scripts/ci/test-tier-replay.sh — suite for scripts/ci/tier-replay.sh.
set -uo pipefail

PART=a
if [ "${1:-}" = --part ]; then
  case "${2:-}" in
    a|b|c) PART="$2" ;;
    *) echo "test-tier-replay.sh: --part takes a, b or c" >&2; exit 1 ;;
  esac
fi
_part() { [ "$PART" = "$1" ]; }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REPLAY="$REPO_ROOT/scripts/ci/tier-replay.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-tier-replay.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

demote() { awk -F'\t' -v OFS='\t' -v s="$1" '$1 == s { $2 = "local"; $3 = "demoted" } { print }' \
  "$REPO_ROOT/scripts/ci/suite-tiers.tsv" > "$2"; }

row() {
  local label="$1" want_rc="$2" want_text="$3" rc
  shift 3
  bash "$REPLAY" "$@" > "$tmp/out" 2>&1
  rc=$?
  if [ "$rc" -eq "$want_rc" ] && grep -qF -- "$want_text" "$tmp/out"; then
    pass "$label"
  else
    fail "$label (rc=$rc, want $want_rc and '$want_text')"
    tail -n 15 "$tmp/out"
  fi
}

floor() { sed -n 's/.*tier floor \([0-9]*\) of.*/\1/p' "$1"; }

echo "== tier-replay.sh"
if _part a; then
row "TR1: the repo tier file selects every catch and trust-owned suite" 0 "tier-replay: PASS"

demote scripts/parity/test-ws5-invariants.sh "$tmp/catch.tsv"
row "TR2: a demoted catch suite is a miss" 1 \
  "catch suite not selected: scripts/parity/test-ws5-invariants.sh" --tiers "$tmp/catch.tsv"

row "TR4: an unknown argument is a usage error" 2 "usage:" --bogus
fi

if _part b; then
awk -F'\t' -v OFS='\t' '$1 == "scripts/testing/test-mock-hook-smoke.sh" { $2 = "pr"; $3 = "guard" } { print }' \
  "$REPO_ROOT/scripts/ci/suite-tiers.tsv" > "$tmp/promoted.tsv"
bash "$REPLAY" --tiers "$tmp/promoted.tsv" > "$tmp/out" 2>&1
floor1=$(floor "$tmp/out")
demote scripts/testing/test-mock-hook-smoke.sh "$tmp/skipped.tsv"
row "TR5a: a demoted standing-skip suite still replays clean" 0 "tier-replay: PASS" --tiers "$tmp/skipped.tsv"
floor5=$(floor "$tmp/out")
if [ -n "$floor1" ] && [ "$floor5" = "$((floor1 - 1))" ]; then
  pass "TR5b: the demoted standing-skip suite left the tier floor ($floor1 to $floor5)"
else
  fail "TR5b: tier floor $floor1 to '$floor5', want one fewer"
fi

demote scripts/ci/test-run-shell-tests.sh "$tmp/trust.tsv"
(cd "$tmp" && bash "$REPLAY" --tiers trust.tsv) > "$tmp/out" 2>&1
rc=$?
if [ "$rc" -eq 1 ] && grep -qF "trust-owned suite not selected: scripts/ci/test-run-shell-tests.sh" "$tmp/out"; then
  pass "TR6: a relative --tiers path is read from the caller's directory"
else
  fail "TR6: relative --tiers gave rc=$rc, want 1 naming the demoted suite"
  tail -n 15 "$tmp/out"
fi
fi

if _part c; then
row "TR7: historical shard catches are all selected under impacted + tree-invariant-suites.txt" 0 \
  "tier-replay --impacted-catches: PASS" --impacted-catches
fi

echo
if [ "$failures" -gt 0 ]; then
  echo "test-tier-replay: $failures failure(s)"
  exit 1
fi
echo "test-tier-replay: all cases passed"
