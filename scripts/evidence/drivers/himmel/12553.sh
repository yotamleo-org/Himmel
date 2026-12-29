#!/usr/bin/env bash
# evidence: shared-log T3 ingest and downgrade preserve facts, v2 archive snapshots and readers preserve output, and UI store reads survive source-ledger deletion, and JSONL resume reads only appended payload bytes, refuses an in-place rewrite and backfills a pre-004 store, and the scheduled ingest on the default registry ingests all three eligible ledgers while publication stays refused, and the legacy Tool health read spans archive generations and reports a corrupt one as incomplete, and the state-db lint refuses a gate that reaches telemetry through a sourced script and a node import.
# verify: feature
# mutate: scripts/lint/check-state-db-writes.sh::telemetry_closure "$closure" || rc=1
# not-shown: live databases, rotation, service activation, macOS, the Bun (https://bun.sh) Cost and Tool Health routes, the flow exporter and cost.ts readers, and running the legacy T3 ingester against a shared-only source; for archiving: usage-compute on a compacted store, the weekly rollup, symlinked or corrupt archives, and the station retention policy.
set -uo pipefail
umask 077

scratch="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp/telemetry-tests}"
mkdir -p "$scratch" || exit 2
w="$(mktemp -d "$scratch/ev-12553.XXXXXX")" || exit 2 # prim-ok: isolated evidence fixture
w="$(cd "$w" && pwd -P)" || exit 2
proof_root="$w"
trap 'rm -rf -- "$proof_root"' EXIT
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
mkdir "$w/home" "$w/tmp" "$w/t3" || exit 2
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_TELEMETRY_DB_DIR="$w/store" T3CODE_HOME="$w/t3"
export TMPDIR="$w/tmp" SQLITE_TMPDIR="$w/tmp" HIMMEL_USAGE_STORE="$w/usage" HIMMEL_EVAL_RUNS_LEDGER="$w/eval.jsonl"
export CR_LEDGER="$w/cr.jsonl" RUN_HOOK_CHAIN_RUN_LOG="$w/hooks.jsonl" HIMMEL_LEDGER_REGISTRY="$w/registry.json"

node --input-type=module <<'JS'

import assert from 'node:assert/strict';
import { mkdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { ingestT3 } from './scripts/telemetry/ingest-t3.mjs';

const { T3CODE_HOME, HIMMEL_TELEMETRY_DB_DIR } = process.env;
const path = join(T3CODE_HOME, 'userdata', 'statev2.sqlite');
mkdirSync(dirname(path));
const source = new DatabaseSync(path);
const now = new Date();
source.exec(`
  CREATE TABLE projection_projects(project_id TEXT PRIMARY KEY);
  CREATE TABLE orchestration_v2_events(sequence INTEGER PRIMARY KEY,event_id TEXT,event_type TEXT,thread_id TEXT);
  CREATE TABLE orchestration_events(sequence INTEGER PRIMARY KEY AUTOINCREMENT,event_id TEXT UNIQUE,
    event_type TEXT,stream_id TEXT,aggregate_kind TEXT,stream_version INTEGER,application_event_version INTEGER);
  CREATE TABLE orchestration_v2_projection_metadata(projection_name TEXT PRIMARY KEY,schema_version INTEGER,last_sequence INTEGER,updated_at TEXT);
  CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY,project_id TEXT,updated_at TEXT,deleted_at TEXT,provider_instance_id TEXT,payload_json TEXT);
  CREATE INDEX orchestration_v2_projection_threads_project_updated_idx ON orchestration_v2_projection_threads(project_id,updated_at);
  CREATE TABLE orchestration_v2_projection_turn_items(turn_item_id TEXT PRIMARY KEY,thread_id TEXT,run_id TEXT,provider_thread_id TEXT,ordinal INTEGER,type TEXT,status TEXT,updated_at TEXT,payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_runs(run_id TEXT PRIMARY KEY,thread_id TEXT,status TEXT);
  CREATE TABLE orchestration_v2_projection_provider_turns(provider_turn_id TEXT PRIMARY KEY,thread_id TEXT,status TEXT,payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_provider_threads(provider_thread_id TEXT PRIMARY KEY,thread_id TEXT,payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_thread_item_counts(thread_id TEXT PRIMARY KEY,item_count INTEGER);
  INSERT INTO orchestration_events VALUES(1,'shared-create','thread.created','t','thread',1,2);
  INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',2,1,'${now.toISOString()}');
  INSERT INTO orchestration_v2_projection_threads VALUES('t','p','${now.toISOString()}',NULL,'codex','{}');
  INSERT INTO orchestration_v2_projection_turn_items VALUES('item','t',NULL,NULL,1,'command_execution','completed','${now.toISOString()}','{}');
  INSERT INTO orchestration_v2_projection_thread_item_counts VALUES('t',1);
`);
source.close();

try {
  assert.equal(ingestT3(process.env, { now }).last_sequence, 1);
} catch (error) {
  if (error.message !== 'T3 snapshot anchor missing') throw error;
  console.log('EVIDENCE-CLAIM fails: projection sequence 1 exists in the shared log, but the ingester requires a legacy anchor');
  process.exit(1);
}

const store = join(HIMMEL_TELEMETRY_DB_DIR, 'himmel-telemetry.db');
const bytes = readFileSync(store);
assert.equal(ingestT3(process.env, { now, acquireLock() { assert.fail('skip took the lock'); } }).skipped, true);
assert.deepEqual(readFileSync(store), bytes);
const fact = () => {
  const db = new DatabaseSync(store, { readOnly: true });
  try {
    return [db.prepare('PRAGMA user_version').get().user_version,
      db.prepare('SELECT turn_item_id,status,digest FROM t3_turn_item_facts').get()];
  } finally { db.close(); }
};
const [beforeVersion, beforeFact] = fact();
if (beforeVersion !== 4) { console.log(`EVIDENCE-CLAIM fails: the store is at schema ${beforeVersion}, so there is no JSONL lineage resume`); process.exit(1); }
assert.equal(beforeFact.status, 'completed');
const { downgradeTelemetry } = await import('./scripts/telemetry/backup.mjs');
downgradeTelemetry(process.env, { to: 2, maintenance: true });
assert.deepEqual(fact(), [2, beforeFact]);
console.log('Shared-only watermark captured, unchanged source skipped, and schema 2 retained the fact.');

JS
status=$?
[ "$status" -eq 0 ] || exit "$status"

w="$proof_root/archive-readers"
mkdir "$w" || exit 2
jq '{ledgers: [.ledgers[]
      | if .id == "usage-records" then .rotation = "key-latest-plus-window-zst"
        elif .id == "eval-runs" then .rotation = "baseline-preserving-zst"
        else empty end | .rotation_active = true]}' scripts/observability/ledgers.json > "$w/registry.json" || fail "no registry copy"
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
const { compactLedger, snapshotLedger } = await import(pathToFileURL(process.cwd() + '/scripts/observability/ledger-archive.mjs'));
const [file] = process.argv.slice(2);
const registry = JSON.parse(readFileSync(file, 'utf8'));
for (const { id, writer } of registry.ledgers) {
  const options = { registry, id, writer };
  try {
    compactLedger({ ...options, policyOverride: r => (r.day ?? r.ts) >= '2026' });
  } catch (error) {
    if (error.message !== 'domain retention policy required') throw error;
    console.error('This engine requires a legacy keeper and cannot publish a v2 snapshot.');
    process.exit(1);
  }
  const snap = snapshotLedger(options);
  try {
    const rows = [...snap.entries()];
    if (snap.manifest.v !== 2 || rows.length !== (id === 'usage-records' ? 3 : 2)) process.exitCode = 1;
    console.log(id, 'snapshot version', snap.manifest.v, 'logical rows', rows.length);
  } finally { snap.close(); }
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
status=$?
[ "$status" -eq 0 ] || exit "$status"

cat > "$w/resume.mjs" <<'JS'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const load = file => import(pathToFileURL(resolve(file)).href);
const root = process.argv[2];
fs.mkdirSync(join(root, 'home'));
const env = { PATH: process.env.PATH, HOME: join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, 'store') };
const { ingestJsonl } = await load('scripts/telemetry/ingest-jsonl.mjs');
const { downgradeTelemetry } = await load('scripts/telemetry/backup.mjs');
const path = join(root, 'hook-runs.jsonl');
const registry = { ledgers: [{ id: 'hook-runs', default_path: path, writer: 'scripts/hooks/run-hook-with-bash.js', format: 'jsonl', rotation: 'incident-window-zst' }] };
const rows = (from, n) => Array.from({ length: n }, (_, i) => JSON.stringify({ ts: '2026-11-04T01:00:00Z', event: 'PreToolUse', exit: 0, elapsed: 100000 + from + i, members: [] }) + '\n').join('');
const ingest = () => ingestJsonl(env, { registry, cwd: root, ledgers: ['hook-runs'] }).ledgers['hook-runs'];
const facts = () => {
  const db = new DatabaseSync(join(root, 'store', 'himmel-telemetry.db'), { readOnly: true });
  try { return JSON.stringify([db.prepare('SELECT * FROM jsonl_occurrence_facts ORDER BY ordinal').all(), db.prepare('SELECT * FROM hook_daily_rollups').all()]); }
  finally { db.close(); }
};

fs.writeFileSync(path, rows(0, 200), { mode: 0o600 });
ingest();
const appended = rows(200, 3);
fs.writeFileSync(path, appended, { flag: 'a' });
const next = ingest();
assert.equal(next.added, 3);
assert.equal(next.read.payload, Buffer.byteLength(appended));
console.log(`resume read ${next.read.payload} appended bytes of ${fs.statSync(path).size}`);

const before = facts();
downgradeTelemetry(env, { to: 3, maintenance: true });
assert.equal(ingest().added, 0);
assert.equal(facts(), before);
console.log('a pre-004 store backfilled with identical History');

const fd = fs.openSync(path, 'r+');
fs.writeSync(fd, Buffer.from('900150'), 0, 6, fs.readFileSync(path).indexOf('100150'));
fs.closeSync(fd);
assert.throws(ingest, /consumed segment mismatch/);
assert.equal(facts(), before);
console.log('an in-place rewrite was refused and History is unchanged\nEVIDENCE-CLAIM holds');
JS

mkdir "$w/resume" || fail "no resume scratch directory"
echo "== jsonl lineage resume"
node --no-warnings "$w/resume.mjs" "$w/resume" || exit $?

w="$proof_root/gate-closure"
mkdir -p "$w/scripts/handover/chief-kit/lib" "$w/scripts/lib" "$w/scripts/telemetry" || fail "no gate fixture directory"
kit="$w/scripts/handover/chief-kit"
for gate in "$kit/ready-check.sh" "$w/scripts/lib/go-gate.sh" "$w/scripts/handover/merge-on-green.sh"; do
    echo 'echo gate' > "$gate" || fail "gate fixture not written"
done
# shellcheck disable=SC2016
printf '%s\n' 'HERE="$(cd "$(dirname "$0")" && pwd)"' '. "$HERE/lib/a.sh"' > "$kit/go.sh" || fail "gate fixture not written"
echo 'node lib/b.mjs' > "$kit/lib/a.sh" || fail "gate fixture not written"
echo 'import { readStoreCoverage } from "../../../telemetry/read.mjs";' > "$kit/lib/b.mjs" || fail "gate fixture not written"
echo 'export const readStoreCoverage = () => 1;' > "$w/scripts/telemetry/read.mjs" || fail "gate fixture not written"
echo "== gate closure lint"
if bash scripts/lint/check-state-db-writes.sh --root "$w" > "$w/lint.out" 2>&1; then
    fail "a gate that reaches telemetry through source and node passes the lint"
fi
cat "$w/lint.out"
grep -q '^TELEMETRY-GATE-ISOLATION scripts/telemetry/read.mjs resolves under scripts/telemetry/ (chain .*chief-kit/go.sh -> .*chief-kit/lib/a.sh -> .*chief-kit/lib/b.mjs -> scripts/telemetry/read.mjs)' "$w/lint.out" ||
    fail "the lint did not name the telemetry import reached from the gate"

w="$proof_root/registry"
mkdir "$w" "$w/home" "$w/tmp" "$w/t3" "$w/usage" || fail "no registry scratch directory"
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_TELEMETRY_DB_DIR="$w/store" T3CODE_HOME="$w/t3"
export TMPDIR="$w/tmp" SQLITE_TMPDIR="$w/tmp" HIMMEL_USAGE_STORE="$w/usage" HIMMEL_EVAL_RUNS_LEDGER="$w/eval-runs.jsonl"
export RUN_HOOK_CHAIN_RUN_LOG="$w/hook-runs.jsonl"
unset HIMMEL_LEDGER_REGISTRY
echo '{"v":1,"ticket":"DEMO-1","day":"2026-12-10","totals":{}}' > "$w/usage/records.jsonl"
echo '{"eval":"qmd-quality","run_id":"demo-1","status":"ok","ts":"2026-12-10T12:00:00Z","config":{}}' > "$w/eval-runs.jsonl"
echo '{"ts":"2026-12-10T12:00:00Z","event":"PreToolUse","exit":0,"elapsed":1,"members":[]}' > "$w/hook-runs.jsonl"

echo "== scheduled ingest on the default registry"
repo="$(pwd -P)" || exit 2
node --no-warnings scripts/telemetry/telemetry-cli.mjs ingest-all-once --repo "$repo" > "$w/tick.json" 2> "$w/tick.err"
jq -c .ledgers "$w/tick.json" || fail "no per-ledger result: $(cat "$w/tick.err")"
jq -e '.ledgers | [."usage-records", ."eval-runs", ."hook-runs"] | all(type == "object" and .added == 1)' "$w/tick.json" >/dev/null ||
    fail "the default registry leaves eligible ledgers out of the scheduled ingest"
if node --no-warnings scripts/observability/compact-ledgers.mjs --id eval-runs --apply > "$w/out" 2> "$w/err"; then
    fail "the default registry allows publication"
fi
cat "$w/err"
grep -q 'rotation_active required' "$w/err" || fail "publication refused for another reason"

w="$proof_root/parity"
mkdir "$w" "$w/home" || fail "no parity scratch directory"
cat > "$w/parity.mjs" <<'JS'
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const load = file => import(pathToFileURL(resolve(file)).href);
const root = process.argv[2];
const { readToolHealth } = await load('scripts/eval/worker-digest/tool-health.mjs');
const { compactLedger } = await load('scripts/observability/ledger-archive.mjs');
const path = join(root, 'eval-runs.jsonl');
const env = { PATH: process.env.PATH, HOME: join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_EVAL_RUNS_LEDGER: path,
  HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(root, 'none.jsonl'), CLAUDE_CONFIG_DIR: join(root, 'cfg') };
Object.assign(process.env, env);
const leg = (n, day, calls) => JSON.stringify({ kind: 'eval-run', eval: 'leg-trajectory', run_id: `leg-${n}`, status: 'ok', ts: `${day}T12:00:00Z`,
  lane: 'native', model: 'm', config: {}, meta: { leg: true, started_ts: Date.parse(`${day}T12:00:00Z`),
    tool_health: [{ agent: { id: 'main' }, tool: 'Bash', calls, failures: 1, errors: 1, denials: 0, day }] } });
writeFileSync(path, [leg(1, '2026-10-03', 10), leg(2, '2026-10-06', 20)].join('\n') + '\n', { mode: 0o600 });
const read = () => readToolHealth(env, new URLSearchParams(), Date.parse('2026-10-07T23:59:00Z'), { rtk: () => ({ state: 'absent' }) });
const calls = data => data.tools?.find(t => t.tool === 'Bash')?.calls ?? 0;
const bad = [];

const before = read();
console.log(`legacy tool-health before archiving: ${before.state}, Bash calls ${calls(before)}`);
const shipped = JSON.parse(readFileSync('scripts/observability/ledgers.json', 'utf8'));
const registry = { ledgers: shipped.ledgers.filter(r => r.id === 'eval-runs').map(r => ({ ...r, rotation: 'baseline-preserving-zst', rotation_active: true })) };
compactLedger({ registry, id: 'eval-runs', writer: registry.ledgers[0].writer, policyOverride: r => r.ts >= '2026-10-05' });
const after = read();
console.log(`after archiving: ${after.state}, Bash calls ${calls(after)}`);
if (calls(before) !== 30 || calls(after) !== 30) bad.push('archived-rows-lost');

const zst = join(root, readdirSync(root).find(n => n.endsWith('.jsonl.zst')));
writeFileSync(zst, Buffer.concat([readFileSync(zst), Buffer.from('x')]));
const broken = read();
console.log(`corrupt archive: ${broken.state}, Bash calls ${calls(broken)}`);
if (broken.state !== 'incomplete') bad.push('corrupt-archive-read-as-success');

console.log(bad.length ? `EVIDENCE-CLAIM fails: ${bad.join(' ')}` : 'EVIDENCE-CLAIM holds');
process.exit(bad.length ? 1 : 0);
JS
echo "== legacy eval reader over archives"
node --no-warnings "$w/parity.mjs" "$w" || exit $?
