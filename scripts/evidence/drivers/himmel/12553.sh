#!/usr/bin/env bash
# evidence: with HIMMEL_UI_READ_MODEL=telemetry the tool-health reader and the phase-cost store read return the fixture rows from the telemetry store after the source ledgers are deleted.
# not-shown: the Cost page module cost.ts and the two server routes, which need bun and the sandbox has none; cost.test.ts, cost-route.test.ts and the tool-health suites cover them
# not-shown: T3 tool rows, stale and incomplete indicators, station activation and macOS
set -u
umask 077

w="$(mktemp -d "${TMPDIR:?}/ev-readmodel.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; }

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

node --no-warnings "$w/check.mjs" "$w"
