#!/usr/bin/env bash
# evidence: archiving older rows leaves usage-read and eval-compare output unchanged, and with HIMMEL_UI_READ_MODEL=telemetry the tool-health reader and the phase-cost store read return the fixture rows from the telemetry store after the source ledgers are deleted.
# not-shown: for archiving: usage-compute on a compacted store, the weekly rollup, symlinked or corrupt archives, the retention policy of compact-ledgers.mjs and rotation of a live ledger (synthetic rows, own keep rule and registry copy)
# not-shown: for the telemetry model: cost.ts and the two server routes (they need bun, absent in the sandbox), T3 tool rows, stale and incomplete indicators, station activation; and macOS for both
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-12553.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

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

cat > "$w/check.mjs" <<'JS'
import fs from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const load = file => import(pathToFileURL(resolve(file)).href);
const root = process.argv[2];
const now = new Date('2026-11-04T12:00:00.000Z');
const bad = [];
const [home, books] = ['home', 'ledgers'].map(d => join(root, d));
for (const d of [home, books]) fs.mkdirSync(d);
const store = join(root, 'store');
const runs = join(books, 'eval-runs.jsonl');
const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: store,
  HIMMEL_USAGE_STORE: books, HIMMEL_EVAL_RUNS_LEDGER: runs,
  HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(books, 'none.jsonl'), CLAUDE_CONFIG_DIR: join(root, 'cfg') };

const phase = (session, name, usd) => ({ kind: 'phase-cost', day: '2026-11-04', session, parent: null, lane: 'impl', class: 'worker',
  model: 'fixture-model', phase: name, phase_rule: 'v1', calls: 2, in: 100, out: 10, cache_read: 5, cc_5m: 0, cc_1h: 0, usd, mark: 'counted' });
const leg = { eval: 'leg-trajectory', run_id: 'fixture-leg-1', status: 'ok', ts: '2026-11-04T10:00:00Z', lane: 'native', model: 'fixture-model', config: {},
  meta: { leg: true, started_ts: Date.parse('2026-11-04T10:00:00Z'), profile: 'worker-impl',
    tool_health: [{ agent: { id: 'main' }, tool: 'Bash', calls: 10, failures: 2, errors: 0, denials: 2, day: '2026-11-04' }] } };
const ledgers = [
  ['usage-records', join(books, 'records.jsonl'), 'scripts/usage/usage-compute.sh', [phase('s1', 'build', 10), phase('s2', 'review', 20)]],
  ['eval-runs', runs, 'scripts/eval/lib/eval_runs.py', [leg]],
];
for (const [, path, , rows] of ledgers) fs.writeFileSync(path, rows.map(r => JSON.stringify(r) + '\n').join(''), { mode: 0o600 });

const telemetry = await load('scripts/telemetry/read.mjs');
const { readToolHealth } = await load('scripts/eval/worker-digest/tool-health.mjs');
const { ingestJsonl } = await load('scripts/telemetry/ingest-jsonl.mjs');
const ui = Object.assign({ HIMMEL_UI_READ_MODEL: 'telemetry' }, env);
const health = () => readToolHealth(ui, new URLSearchParams(), now.getTime(), { rtk: () => ({ state: 'absent' }) });

console.log('1. telemetry mode, source ledgers present, no telemetry store yet');
const before = health();
console.log(`   tool-health: ${before.state}, calls ${before.totalCalls ?? 0}, store ${before.telemetry?.state ?? 'not consulted'}`);
if (before.telemetry?.state !== 'missing' || fs.existsSync(store)) bad.push('missing-store');

console.log('2. fixture ledgers ingested into the telemetry store, then deleted');
ingestJsonl(env, { registry: { ledgers: ledgers.map(([id, path, writer]) => ({ id, default_path: path, writer, format: 'jsonl', rotation: 'key-latest-plus-window-zst' })) },
  cwd: root, ledgers: ledgers.map(l => l[0]), now });
for (const [, path] of ledgers) fs.rmSync(path);

const after = health();
const bash = (after.tools ?? []).find(t => t.tool === 'Bash');
const evalState = after.telemetry?.ledgers?.['eval-runs']?.state;
console.log(`   tool-health: ${after.state}, Bash calls ${bash?.calls ?? 'none'}, failures ${bash?.failures ?? 'none'}, eval-runs ${evalState ?? 'not consulted'}`);
if (bash?.calls !== 10 || bash?.failures !== 2 || evalState !== 'ok') bad.push('tool-health-from-store');

if (typeof telemetry.readPhaseCostTelemetry !== 'function') {
  console.log('   phase cost: no store read exists at this commit');
  bad.push('phase-cost-from-store');
} else {
  const cost = telemetry.readPhaseCostTelemetry(ui, undefined, { now: now.getTime() });
  const usd = cost.rows.reduce((n, r) => n + r.usd, 0);
  console.log(`   phase cost: ${cost.state}, rows ${cost.rows.length}, usd ${usd}`);
  if (cost.state !== 'ok' || cost.rows.length !== 2 || usd !== 30) bad.push('phase-cost-from-store');
}

console.log(bad.length ? `EVIDENCE-CLAIM fails: ${bad.join(' ')}` : 'EVIDENCE-CLAIM holds');
process.exit(bad.length ? 1 : 0);
JS

mkdir "$w/telemetry" || fail "no telemetry scratch directory"
echo "== telemetry read model"
node --no-warnings "$w/check.mjs" "$w/telemetry"
