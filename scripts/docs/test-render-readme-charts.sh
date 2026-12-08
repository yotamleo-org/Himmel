#!/usr/bin/env bash
# test-render-readme-charts.sh — verify deterministic README overview SVG charts.
# Promise: catches stale, non-deterministic, invalid-XML, missing-dark-mode, script-bearing, or unembedded README overview SVG charts.
# Platform guard: bash 3.2+, grep, cmp, python3.
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
README="$ROOT/README.md"
GEN="$ROOT/scripts/docs/render-readme-charts.py"
CHARTS="safety-layers.svg modular-tracks.svg measured-metrics.svg what-runs-where.svg"

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok - $*"; }
bad() { fail=$((fail + 1)); echo "not ok - $*"; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
TMP=$(himmel_tmp_mkdir render-readme-charts) || exit 1
trap 'rm -rf "$TMP"' EXIT

if [ ! -f "$GEN" ]; then
  bad "generator $GEN is missing"
elif ! python3 "$GEN" --out-dir "$TMP/run1"; then
  bad "render-readme-charts.py run 1 failed"
elif ! python3 "$GEN" --out-dir "$TMP/run2"; then
  bad "render-readme-charts.py run 2 failed"
else
  ok "render-readme-charts.py runs cleanly twice"
  for chart in $CHARTS; do
    committed="$ROOT/docs/assets/$chart"
    r1="$TMP/run1/$chart"
    r2="$TMP/run2/$chart"

    if [ ! -f "$r1" ]; then
      bad "generator did not produce $chart"
      continue
    fi
    if cmp -s "$r1" "$r2"; then
      ok "$chart output is deterministic"
    else
      bad "$chart output is non-deterministic across runs"
    fi

    if [ ! -f "$committed" ]; then
      bad "docs/assets/$chart is missing (run: python3 scripts/docs/render-readme-charts.py)"
    elif cmp -s "$r1" "$committed"; then
      ok "docs/assets/$chart matches generator"
    else
      bad "docs/assets/$chart is stale (run: python3 scripts/docs/render-readme-charts.py)"
    fi

    if grep -q -F '@media (prefers-color-scheme: dark)' "$r1"; then
      ok "$chart supports dark mode CSS"
    else
      bad "$chart is missing dark mode @media CSS"
    fi

    if xml_err=$(python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$r1" 2>&1); then
      ok "$chart is valid XML"
    else
      bad "$chart failed XML parsing: $xml_err"
    fi

    grep -qiE '<script|javascript:|on(load|click|error)[[:space:]]*=' "$r1"
    case $? in
      0) bad "$chart contains embedded JavaScript or event handler" ;;
      1) ok "$chart contains no embedded JavaScript" ;;
      *) bad "grep failed on $chart" ;;
    esac

    if grep -q -F "<img src=\"docs/assets/$chart\"" "$README"; then
      ok "README.md embeds docs/assets/$chart"
    else
      bad "README.md must embed docs/assets/$chart with an <img> tag"
    fi
  done
fi

echo "# pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
