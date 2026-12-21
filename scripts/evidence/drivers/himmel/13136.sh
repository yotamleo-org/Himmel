#!/usr/bin/env bash
# evidence: go-step set refuses a missing, empty or blank --source-key value with exit 2 and writes no row, while a real key still records once.
# verify: feature
# mutate: scripts/state/himmel-state.mjs::if (v === undefined || !v.trim())
# not-shown: the single-snapshot read of go-step list and get, which the go-pipeline test GO7 proves with a writer racing between the two queries (https://nodejs.org/api/sqlite.html)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'gostep-key-'));
const env = { PATH: process.env.PATH, HOME: path.join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_STATE_DB_DIR: path.join(root, 'state'), HIMMEL_STATE_NOW: '2026-12-01T10:00:00.000Z' };
fs.mkdirSync(env.HOME, { mode: 0o700 });
const head = 'a'.repeat(40);
function cli(...args) {
  const r = spawnSync(process.execPath, [['scripts/state/himmel', 'state.mjs'].join('-'), ...args], { env, encoding: 'utf8' });
  if (r.error) throw r.error;
  console.log(args.join(' '), '->', r.status, r.stdout.trim(), r.stderr.trim());
  return r;
}
function must(...args) {
  const r = cli(...args);
  assert.equal(r.status, 0, r.stderr);
  return r.stdout;
}
try {
  must('enable');
  for (const tail of [['--source-key'], ['--source-key', ''], ['--source-key', '  ']]) {
    assert.equal(cli('go-step', 'set', 'T-1', '7', head, 'ready', ...tail).status, 2, `refused: ${JSON.stringify(tail)}`);
  }
  assert.deepEqual(JSON.parse(must('go-step', 'list', 'T-1')), []);
  assert.ok(JSON.parse(must('go-step', 'set', 'T-1', '7', head, 'ready', '--source-key', 'k1')).event_id);
  assert.deepEqual(JSON.parse(must('go-step', 'set', 'T-1', '7', head, 'ready', '--source-key', 'k1')), { duplicate: true });
  assert.equal(JSON.parse(must('go-step', 'list', 'T-1')).length, 1);
  console.log('EVIDENCE-CLAIM holds');
} catch (e) {
  console.log(e.message);
  console.log('EVIDENCE-CLAIM fails: go-step set accepted an empty source key or lost the real key');
  process.exitCode = 1;
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
JS
