#!/usr/bin/env bash
# evidence: with HIMMEL_UI_READ_MODEL=telemetry, the tool-health response reports the coverage of the snapshot its T3 rows came from even when an ingest lands after the caller read its rows, and the daily record of a day the ingest has not passed the end of is partial, then ok once the ingest has.
# not-shown: the HTTP route and the page (they need bun, absent in the sandbox) and the live T3 database, the live telemetry store and the station ledgers (synthetic fixtures only)
# not-shown: the Python writer that appends the daily row, the legacy raw-ledger path (unchanged by this PR) and macOS
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

scratch="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp/telemetry-tests}"
mkdir -p "$scratch" || fail "no scratch parent"
w="$(mktemp -d "$scratch/ev-12687.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
mkdir "$w/tmp" || fail "no SQLite scratch directory"
export TMPDIR="$w/tmp" SQLITE_TMPDIR="$w/tmp"

cat > "$w/check.mjs" <<'JS'
import fs from 'node:fs';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const load = file => import(pathToFileURL(resolve(file)).href);
const root = process.argv[2];
const bad = [];
const [home, books] = ['home', 'ledgers'].map(d => join(root, d));
for (const d of [home, books]) fs.mkdirSync(d);
const runs = join(books, 'eval-runs.jsonl');
const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, 'store'),
  HIMMEL_USAGE_STORE: books, HIMMEL_EVAL_RUNS_LEDGER: runs, T3CODE_HOME: join(home, '.t3'),
  TMPDIR: join(root, 'tmp'), SQLITE_TMPDIR: join(root, 'tmp'),
  HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(books, 'none.jsonl'), CLAUDE_CONFIG_DIR: join(root, 'cfg') };
const ui = Object.assign({ HIMMEL_UI_READ_MODEL: 'telemetry' }, env);

const { readToolHealth } = await load('scripts/eval/worker-digest/tool-health.mjs');
const { buildRecord } = await load('scripts/eval/worker-digest/tool-health-record.mjs');
const { readT3ToolTelemetry, readStoreCoverage } = await load('scripts/telemetry/read.mjs');
const { ingestJsonl } = await load('scripts/telemetry/ingest-jsonl.mjs');

const stamp = at => new Date(at).toISOString();
const source = join(env.T3CODE_HOME, 'userdata', 'statev2.sqlite');
fs.mkdirSync(join(env.T3CODE_HOME, 'userdata'), { recursive: true });
const t3 = new DatabaseSync(source);
t3.exec(`
  CREATE TABLE projection_projects(project_id TEXT PRIMARY KEY);
  CREATE TABLE orchestration_events(sequence INTEGER PRIMARY KEY AUTOINCREMENT, event_id TEXT UNIQUE,
      event_type TEXT, stream_id TEXT, aggregate_kind TEXT DEFAULT 'thread', stream_version INTEGER DEFAULT 1,
      application_event_version INTEGER DEFAULT 2, payload_json TEXT DEFAULT '{}', metadata_json TEXT DEFAULT '{}');
  CREATE TABLE orchestration_v2_projection_metadata(projection_name TEXT PRIMARY KEY, schema_version INTEGER, last_sequence INTEGER, updated_at TEXT);
  CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, project_id TEXT, updated_at TEXT, deleted_at TEXT, provider_instance_id TEXT, payload_json TEXT);
  CREATE INDEX orchestration_v2_projection_threads_project_updated_idx ON orchestration_v2_projection_threads(project_id,updated_at);
  CREATE TABLE orchestration_v2_projection_turn_items(turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, provider_thread_id TEXT, ordinal INTEGER, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
  CREATE INDEX orchestration_v2_projection_turn_items_thread_ordinal_idx ON orchestration_v2_projection_turn_items(thread_id,ordinal,turn_item_id);
  CREATE TABLE orchestration_v2_projection_runs(run_id TEXT PRIMARY KEY, thread_id TEXT, status TEXT);
  CREATE TABLE orchestration_v2_projection_provider_turns(provider_turn_id TEXT PRIMARY KEY, thread_id TEXT, status TEXT, payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_provider_threads(provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_thread_item_counts(thread_id TEXT PRIMARY KEY, item_count INTEGER);
  INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(1,'create-1','thread.created','t');
  INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',2,1,'${stamp(Date.now())}');
  INSERT INTO orchestration_v2_projection_threads VALUES('t','p','${stamp(Date.now())}',NULL,'codex','{"modelSelection":{"model":"m"}}');
  INSERT INTO orchestration_v2_projection_provider_threads VALUES('pt','t','{"nativeThreadRef":{"nativeId":"session"}}');
  INSERT INTO orchestration_v2_projection_turn_items VALUES('i','t',NULL,'pt',1,'command_execution','completed','${stamp(Date.now())}','{}');
  INSERT INTO orchestration_v2_projection_turn_items VALUES('j','t',NULL,'pt',2,'command_execution','completed','${stamp(Date.now())}','{}');
  INSERT INTO orchestration_v2_projection_thread_item_counts VALUES('t',2);
`);
const ingestT3 = () => {
  const r = spawnSync('node', ['--no-warnings', 'scripts/telemetry/ingest-t3.mjs'], { env, encoding: 'utf8' });
  if (r.status !== 0) { console.log('   T3 ingest failed'); process.exit(1); }
};

console.log('1. a caller reads the T3 rows, then another ingest lands, then tool-health is asked for');
fs.mkdirSync(join(root, 'store'), { mode: 0o700 });
ingestT3();
const firstIngest = readStoreCoverage(ui).t3.ingested_at;
const callerRows = readT3ToolTelemetry(ui).rows;
console.log(`   rows the caller read: ${callerRows.reduce((n, r) => n + r.n, 0)} calls`);
t3.exec(`INSERT INTO orchestration_v2_projection_turn_items VALUES('k','t',NULL,'pt',3,'command_execution','completed','${stamp(Date.now())}','{}');
  INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(2,'e2','turn-item.updated','t'); UPDATE orchestration_v2_projection_metadata SET last_sequence=2;
  UPDATE orchestration_v2_projection_thread_item_counts SET item_count=3`);
t3.close();
ingestT3();
const secondIngest = readStoreCoverage(ui).t3.ingested_at;
if (secondIngest === firstIngest) bad.push('ingest-did-not-advance');
const health = readToolHealth(ui, new URLSearchParams(), Date.now(), { rtk: () => ({ state: 'absent' }), t3: callerRows });
const used = health.coverage?.t3?.calls;
const banner = health.telemetry?.t3?.ingested_at === secondIngest ? 'the second ingest' : health.telemetry?.t3?.ingested_at === firstIngest ? 'the first ingest' : 'neither ingest';
console.log(`   response used ${used} T3 calls; its banner describes ${banner}`);
const usedSecond = used === 3, bannerSecond = banner === 'the second ingest';
if (usedSecond !== bannerSecond) bad.push('banner-describes-rows-the-response-never-used');
if (!usedSecond) bad.push('response-did-not-use-the-snapshot-its-banner-reports');

console.log('2. a day of fixture leg rows is recorded while the ingest is still inside that day');
const day = '2026-11-04';
const leg = { eval: 'leg-trajectory', run_id: 'fixture-leg-1', status: 'ok', ts: `${day}T10:00:00Z`, lane: 'native', model: 'fixture-model', config: {},
  meta: { leg: true, started_ts: Date.parse(`${day}T10:00:00Z`), profile: 'worker-impl',
    tool_health: [{ agent: { id: 'main' }, tool: 'Bash', calls: 10, failures: 0, errors: 0, denials: 0, day,
      outcomes: { ok: 10, ok_blocked: 0, error: 0, denied: 0, no_verdict: 0, interrupted: 0, unknown: 0 } }] } };
fs.writeFileSync(runs, JSON.stringify(leg) + '\n', { mode: 0o600 });
const registry = { ledgers: [{ id: 'eval-runs', default_path: runs, writer: 'scripts/eval/lib/eval_runs.py', format: 'jsonl', rotation: 'key-latest-plus-window-zst' }] };
const record = () => buildRecord(readToolHealth(ui, new URLSearchParams({ since: day }), Date.parse(`${day}T23:59:59.999Z`), { eligible: { 'read-clamp': ['Bash'] }, chain: { skip: { state: 'ok', rows: [] }, run: { state: 'ok', rows: [] } } }), { day });
ingestJsonl(env, { registry, cwd: root, ledgers: ['eval-runs'], now: new Date(`${day}T18:00:00.000Z`) });
const early = record();
console.log(`   ingested at ${day} 18:00 UTC: record status ${early?.status}`);
if (early?.status !== 'partial') bad.push('day-recorded-ok-before-the-ingest-passed-its-end');
ingestJsonl(env, { registry, cwd: root, ledgers: ['eval-runs'], now: new Date('2026-11-05T00:05:00.000Z') });
const late = record();
console.log(`   ingested at 2026-11-05 00:05 UTC: record status ${late?.status}`);
if (late?.status !== 'ok') bad.push('covered-day-not-recorded-ok');

console.log(bad.length ? `EVIDENCE-CLAIM fails: ${bad.join(' ')}` : 'EVIDENCE-CLAIM holds');
process.exit(bad.length ? 1 : 0);
JS

echo "== tool-health snapshot and daily record"
node --no-warnings "$w/check.mjs" "$w"
