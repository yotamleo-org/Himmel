#!/usr/bin/env bash
# test-readme-hygiene.sh — the public README reads cleanly for a new visitor.
# Platform guard: bash 3.2+, grep, cmp, python3.
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
README="$ROOT/README.md"
SVG="$ROOT/docs/assets/flows.svg"
GEN="$ROOT/scripts/docs/render-flows.py"
CHARTS_GEN="$ROOT/scripts/docs/render-readme-charts.py"
CHART_SVGS="safety-layers.svg modular-tracks.svg measured-metrics.svg what-runs-where.svg"

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok - $*"; }
bad() { fail=$((fail + 1)); echo "not ok - $*"; }

forbid() {
  if ! printf '%s\n' "$2" | grep -q -E "$1"; then
    bad "pattern '$1' does not match its own sample"
    return
  fi
  grep -n -E "$1" "$README"
  case $? in
    0) bad "$4 (listed above)" ;;
    1) ok "$3" ;;
    *) bad "grep failed on $README" ;;
  esac
}

prefix=HIMMEL
forbid 'HIMMEL-[0-9]+' "see ${prefix}-123" \
  "README.md carries no internal ticket IDs" \
  "README.md carries internal ticket IDs"
forbid 'in v1\.0\.0|until v1\.0\.1' 'not supported in v1.0.0' \
  "README.md support claims carry no version numbers" \
  "README.md pins a support claim to a version"
forbid 'github\.com/[^ )]*/actions/runs/[0-9]+' 'https://github.com/o/r/actions/runs/42' \
  "README.md evidence links are filtered run lists, not single runs" \
  "README.md links a single Actions run as evidence"

if grep -q -F 'docs/assets/flows.svg' "$README"; then
  ok "README.md shows the flow graph"
else
  bad "README.md must embed docs/assets/flows.svg"
fi

deeper=$(awk '/^## /{ on = ($0 == "## Go deeper") } on' "$README" | grep -oE '\]\([^)#]+' | cut -c3-)
for page in docs/getting-started.md docs/configuration.md docs/evals/README.md; do
  if grep -qxF "$page" <<< "$deeper"; then
    ok "Go deeper links $page"
  else
    bad "Go deeper must link $page"
  fi
done
for page in $deeper; do
  [ -f "$ROOT/$page" ] || bad "Go deeper links $page, which does not exist"
done

TMP=$(mktemp -d "${TMPDIR:-/tmp}/readme-hygiene.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
if [ ! -f "$GEN" ]; then
  bad "generator $GEN is missing"
elif ! python3 "$GEN" --out "$TMP/flows.svg"; then
  bad "render-flows.py failed"
elif [ ! -f "$SVG" ]; then
  bad "docs/assets/flows.svg is missing (run: python3 scripts/docs/render-flows.py)"
elif cmp -s "$TMP/flows.svg" "$SVG"; then
  ok "docs/assets/flows.svg matches its generator"
else
  bad "docs/assets/flows.svg is stale (run: python3 scripts/docs/render-flows.py)"
fi

if [ ! -f "$CHARTS_GEN" ]; then
  bad "generator $CHARTS_GEN is missing"
elif ! python3 "$CHARTS_GEN" --out-dir "$TMP/charts"; then
  bad "render-readme-charts.py failed"
else
  for chart in $CHART_SVGS; do
    if grep -q -F "<img src=\"docs/assets/$chart\"" "$README"; then
      ok "README.md embeds docs/assets/$chart"
    else
      bad "README.md must embed docs/assets/$chart with an <img> tag"
    fi
    if [ ! -f "$ROOT/docs/assets/$chart" ]; then
      bad "docs/assets/$chart is missing (run: python3 scripts/docs/render-readme-charts.py)"
    elif cmp -s "$TMP/charts/$chart" "$ROOT/docs/assets/$chart"; then
      ok "docs/assets/$chart matches its generator"
    else
      bad "docs/assets/$chart is stale (run: python3 scripts/docs/render-readme-charts.py)"
    fi
  done
fi

echo "# pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
