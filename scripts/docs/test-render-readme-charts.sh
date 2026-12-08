#!/usr/bin/env bash
# test-render-readme-charts.sh — verify deterministic README overview SVG charts.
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

TMP=$(mktemp -d "${TMPDIR:-/tmp}/render-readme-charts.XXXXXX") || exit 1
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

    if grep -qiE '<script|javascript:|on(load|click|error)[[:space:]]*=' "$r1"; then
      bad "$chart contains embedded JavaScript or event handler"
    else
      ok "$chart contains no embedded JavaScript"
    fi

    if grep -q -F "<img src=\"docs/assets/$chart\"" "$README"; then
      ok "README.md embeds docs/assets/$chart"
    else
      bad "README.md must embed docs/assets/$chart with an <img> tag"
    fi
  done
fi

echo "# pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
