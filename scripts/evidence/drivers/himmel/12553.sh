#!/usr/bin/env bash
# evidence: telemetry ingests a shared-log-only T3 watermark, skips an unchanged source without changing the store, and downgrades with the captured facts intact.
# not-shown: live databases, rotation, service activation, macOS, and running the legacy T3 ingester against a shared-only source.
set -uo pipefail
umask 077

scratch="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp/telemetry-tests}"
mkdir -p "$scratch" || exit 2
w="$(mktemp -d "$scratch/ev-12553.XXXXXX")" || exit 2 # prim-ok: isolated evidence fixture
w="$(cd "$w" && pwd -P)" || exit 2
trap 'rm -rf -- "$w"' EXIT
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
assert.equal(beforeVersion, 3);
assert.equal(beforeFact.status, 'completed');
const { downgradeTelemetry } = await import('./scripts/telemetry/backup.mjs');
downgradeTelemetry(process.env, { to: 2, maintenance: true });
assert.deepEqual(fact(), [2, beforeFact]);
console.log('Shared-only watermark captured, unchanged source skipped, and schema 2 retained the fact.');
console.log('The previous T3 ingester still requires a legacy anchor after downgrade.');
console.log('EVIDENCE-CLAIM holds');
JS
