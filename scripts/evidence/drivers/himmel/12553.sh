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
    printf '{"v":1,"ticket":"%s","day":"%s","totals":{"console":{"input":%s},"leg":{},"judge":{}}}\n' "$ticket" "$day" "$input"
done > "$w/store/records.jsonl"

run_row() {
    python3 scripts/eval/lib/eval_runs.py append --eval qmd-quality --run-id "$1" --source demo \
        --config-json '{"mode":"hybrid"}' --metrics-json "{\"hybrid.mrr\":$2}" >/dev/null 2>&1 || fail "eval row $1 not written"
}
run_row base-run 0.90
run_row new-run 0.60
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

snapshot() {
    echo "\$ usage-read.sh"
    bash scripts/usage/usage-read.sh > "$w/out" 2>&1
    rc=$?
    jq -rR '. as $line | (fromjson? | "\(.ticket) day=\(.day) input=\(.totals.console.input)") // $line' "$w/out" | sed 's/^/  /'
    echo "  exit $rc"
    echo "\$ eval-compare qmd-quality --baseline base-run"
    python3 scripts/eval/eval-compare qmd-quality --baseline base-run > "$w/out" 2>&1
    rc=$?
    sed 's/^/  /' "$w/out"
    echo "  exit $rc"
}

echo "== before archiving"
snapshot > "$w/before"
cat "$w/before"

node "$w/archive.mjs" "$w/registry.json" || fail "archiving did not run"
echo "== archived rows dated before 2026; hot files now hold $(grep -c . "$w/store/records.jsonl") usage row(s), $(grep -c . "$w/eval-runs.jsonl") eval row(s)"

echo "== after archiving"
snapshot > "$w/after"
cat "$w/after"

cmp -s "$w/before" "$w/after" || fail "the readers' output changed after archiving"
echo "EVIDENCE-CLAIM holds"
