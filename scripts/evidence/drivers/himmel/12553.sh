#!/usr/bin/env bash
# evidence: after older rows are archived, usage-read and eval-compare return the same output and exit codes as before archiving.
# not-shown: usage-compute on a compacted store, the weekly rollup, symlinked or corrupt archives, and macOS
# not-shown: the retention policy of compact-ledgers.mjs and rotation of any live ledger: the driver archives synthetic rows with its own keep rule and registry copy
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-12553.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

jq '{ledgers: [.ledgers[]
      | if .id == "usage-records" then .rotation = "key-latest-plus-window-zst"
        elif .id == "eval-runs" then .rotation = "baseline-preserving-zst"
        else empty end]}' scripts/observability/ledgers.json > "$w/registry.json" || fail "no registry copy"
export HIMMEL_LEDGER_REGISTRY="$w/registry.json"
export HIMMEL_USAGE_STORE="$w/store"
export HIMMEL_EVAL_RUNS_LEDGER="$w/eval-runs.jsonl"

mkdir "$w/store" || fail "no store directory"
for row in "DEMO-1 2025-01-10 11" "DEMO-2 2025-01-11 22" "DEMO-3 2026-11-01 33"; do
    read -r ticket day input <<< "$row"
    printf '{"v":1,"ticket":"%s","day":"%s","totals":{"console":{"input":%s},"leg":{"input":%s},"judge":{"input":%s}}}\n' "$ticket" "$day" "$input" "$((input + 1))" "$((input + 2))"
done > "$w/store/records.jsonl"

run_row() {
    python3 scripts/eval/lib/eval_runs.py append --eval qmd-quality --run-id "$1" --source demo \
        --config-json '{"mode":"hybrid"}' --metrics-json "{\"hybrid.mrr\":$2}" >/dev/null 2>&1 || fail "eval row $1 not written"
}
run_row base-run 0.90
run_row new-run 0.95
jq -c '.ts = (if .run_id == "base-run" then "2025-01-10T00:00:00Z" else "2026-11-01T00:00:00Z" end)' \
    "$w/eval-runs.jsonl" > "$w/dated" || fail "eval rows not dated"
mv "$w/dated" "$w/eval-runs.jsonl" || fail "eval rows not dated"

cat > "$w/archive.mjs" <<'JS'
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
const { compactLedger } = await import(pathToFileURL(process.cwd() + '/scripts/observability/ledger-archive.mjs'));
const [file] = process.argv.slice(2);
const registry = JSON.parse(readFileSync(file, 'utf8'));
for (const { id, writer } of registry.ledgers) {
  compactLedger({ registry, id, writer, keep: r => (r.day ?? r.ts) >= '2026' });
}
JS

note() { [ -s "$w/problem" ] || echo "$1" > "$w/problem"; }

snapshot() {
    echo "\$ usage-read.sh"
    bash scripts/usage/usage-read.sh > "$w/out" 2> "$w/err"
    rc=$?
    [ "$rc" -eq 0 ] || note "usage-read exited $rc $1 archiving"
    [ -s "$w/out" ] || note "usage-read printed nothing $1 archiving"
    jq -S -c . "$w/out" > "$w/rows" 2>> "$w/err" || note "usage-read printed no JSON $1 archiving"
    cat "$w/rows" "$w/err" | sed 's/^/  /'
    echo "  exit $rc"
    echo "\$ eval-compare qmd-quality --baseline base-run"
    python3 scripts/eval/eval-compare qmd-quality --baseline base-run > "$w/out" 2> "$w/err"
    rc=$?
    [ "$rc" -eq 0 ] || note "eval-compare exited $rc $1 archiving"
    [ -s "$w/out" ] || note "eval-compare printed nothing $1 archiving"
    cat "$w/out" "$w/err" | sed 's/^/  /'
    echo "  exit $rc"
}

echo "== before archiving"
snapshot before > "$w/before"
cat "$w/before"
[ ! -s "$w/problem" ] || fail "$(cat "$w/problem")"

node "$w/archive.mjs" "$w/registry.json" || fail "archiving did not run"
usage_hot="$(grep -c . "$w/store/records.jsonl")"
eval_hot="$(grep -c . "$w/eval-runs.jsonl")"
echo "== archived rows dated before 2026; hot files now hold $usage_hot usage row(s), $eval_hot eval row(s)"
[ "$usage_hot" -eq 1 ] || fail "expected 1 hot usage row after archiving, found $usage_hot"
[ "$eval_hot" -eq 1 ] || fail "expected 1 hot eval row after archiving, found $eval_hot"

echo "== after archiving"
snapshot after > "$w/after"
cat "$w/after"
[ ! -s "$w/problem" ] || fail "$(cat "$w/problem")"

cmp -s "$w/before" "$w/after" || fail "the readers' output changed after archiving"
echo "EVIDENCE-CLAIM holds"
