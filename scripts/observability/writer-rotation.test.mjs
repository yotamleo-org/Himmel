// Promise: the session and flow run rows of ledgers.json match what their
// writers do across two rollovers. test-ledgers-registry.sh runs this file.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFileSync, readdirSync, truncateSync } from 'node:fs';
import { join } from 'node:path';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import { appendSessionRun, SESSION_RUN_ROTATE_BYTES, SESSION_RUN_SCHEMA_VERSION } from './session-run-ledger.ts';
import { appendFlowRun, FLOW_RUN_ROTATE_BYTES } from '../telegram/flow-run-ledger.ts';

const { ledgers } = JSON.parse(readFileSync(new URL('./ledgers.json', import.meta.url), 'utf8'));
const session = { v: SESSION_RUN_SCHEMA_VERSION, kind: 'session', ev: 'start', session_id: 'first', started_at: '2026-01-01T00:00:00Z' };
const flow = { v: 1, ev: 'start', flow: 'fixture', run_id: 'first', fired_at: '2026-01-01T00:00:00Z', host: null, lane: null, model: null, task_name: null, log_path: null, pid: null };
for (const [id, append, bytes, row, key] of [
  ['session-runs', appendSessionRun, SESSION_RUN_ROTATE_BYTES, session, 'session_id'],
  ['flow-runs', appendFlowRun, FLOW_RUN_ROTATE_BYTES, flow, 'run_id'],
]) test(id + ' registry matches the writer across two rollovers', () => {
  const entry = ledgers.find(l => l.id === id);
  const dir = makeTmpDir(id + '-');
  const path = join(dir, 'runs');
  const read = file => JSON.parse(readFileSync(file, 'utf8').split('\n', 1)[0]);
  append({ ...row, v: 1 }, path);
  append(row, path);
  const versions = readFileSync(path, 'utf8').trim().split('\n').map(line => JSON.parse(line).v);
  assert.deepEqual(versions, [1, row.v]);
  for (const next of ['second', 'third']) {
    const previous = read(path)[key];
    truncateSync(path, bytes);
    append({ ...row, [key]: next }, path);
    assert.equal(read(path + '.1')[key], previous);
    assert.equal(read(path)[key], next);
  }
  assert.deepEqual(readdirSync(dir).sort(), ['runs', 'runs.1']);
  assert.deepEqual({
    schema_version: entry.schema_version,
    bound: entry.bound,
    writer_rotation: entry.writer_rotation,
    retention: entry.retention,
  }, {
    schema_version: versions[1],
    bound: 'max_bytes:' + bytes,
    writer_rotation: { threshold_bytes: bytes, backups: 1 },
    retention: 'current file and one backup',
  });
});
