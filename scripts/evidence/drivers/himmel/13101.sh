#!/usr/bin/env bash
# evidence: After enable, proof set and list work without an ingest lease on schema v1, default to sandbox and distinguish container proofs that need a live model.
# verify: fix
# mutate: scripts/state/reducers.mjs:103
# not-shown: dispatcher and status page integration or actual model and VM execution (https://nodejs.org/api/sqlite.html)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import * as D from './scripts/state/db.mjs';
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'proof-'));
const state = path.join(root, 'state');
const env = { HOME: path.join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_STATE_DB_DIR: state, HIMMEL_STATE_NOW: '2026-12-01T10:00:00.000Z' };
fs.mkdirSync(env.HOME, { mode: 0o700 });
function cli(...args) {
  const r = spawnSync(process.execPath, ['scripts/state/himmel-state.mjs', ...args], { env, encoding: 'utf8' });
  if (r.error) throw r.error;
  assert.equal(r.status, 0, r.stderr);
  console.log(args.join(' '), r.stdout.trim());
  return r.stdout;
}
try {
  cli('enable');
  cli('proof', 'set', 'T-1', 'false');
  cli('proof', 'set', 'T-2', 'true', 'container');
  const rows = JSON.parse(cli('proof', 'list'));
  assert.deepEqual(rows.map(r => [r.ticket, r.needs_model_call, r.proof_target]), [['T-1', 0, 'sandbox'], ['T-2', 1, 'container']]);
  const db = D.openReader(path.join(state, 'himmel-state.db'));
  assert.equal(db.prepare("SELECT value FROM meta WHERE key='schema_version'").get().value, '1');
  assert.deepEqual(D.ticketProofMeta(db, { needs_model_call: true, proof_target: 'container' }).map(r => r.ticket), ['T-2']);
  db.close();
  console.log('EVIDENCE-CLAIM holds');
} catch (e) {
  console.log(e.message);
  console.log('EVIDENCE-CLAIM fails: the v1 proof CLI or its recorded requirements did not match');
  process.exitCode = 1;
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
JS
