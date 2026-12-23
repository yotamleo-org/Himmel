#!/usr/bin/env bash
# scripts/ci/nightly-catch.sh — which red suites on a full sweep a PR-tier run would have skipped.
#
# Usage: nightly-catch.sh --red-file <file> [--tiers <suite-tiers.tsv>]
set -uo pipefail

red="" tiers=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --red-file) [ "$#" -ge 2 ] || { echo "nightly-catch.sh: --red-file needs a value" >&2; exit 2; }; red="$2"; shift 2 ;;
    --tiers) [ "$#" -ge 2 ] || { echo "nightly-catch.sh: --tiers needs a value" >&2; exit 2; }; tiers="$2"; shift 2 ;;
    *) echo "usage: nightly-catch.sh --red-file <file> [--tiers <suite-tiers.tsv>]" >&2; exit 2 ;;
  esac
done
here="$(cd "$(dirname "$0")" && pwd)"
[ -n "$tiers" ] || tiers="$here/suite-tiers.tsv"
if [ -z "$red" ] || [ ! -r "$red" ] || [ ! -r "$tiers" ]; then
  echo "usage: nightly-catch.sh --red-file <file> [--tiers <suite-tiers.tsv>] (both files must be readable)" >&2
  exit 2
fi

LC_ALL=C awk -F'\t' '
  phase == 1 { if ($0 !~ /^[ \t]*(#|$)/ && $2 == "local") local_tier[$1] = 1; next }
  $0 == "" { next }
  !($0 in seen) {
    seen[$0] = 1; red_n++
    if ($0 in local_tier) { catch_n++; catches[catch_n] = $0 }
  }
  END {
    printf "nightly_catch_count %d\nnightly_red_count %d\n", catch_n, red_n
    for (i = 1; i <= catch_n; i++) print "catch " catches[i]
  }
' phase=1 "$tiers" phase=2 "$red"
