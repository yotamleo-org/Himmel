#!/usr/bin/env bash
# evidence: go-step set records the GO pipeline steps ready, judge, go-signed, manual-merge and merged per PR head, go-step list reads the latest step back, verify passes, and an unknown step is refused.
# verify: feature
# mutate: scripts/state/reducers.mjs::if (!GO_STEPS.includes(body.step))
# not-shown: the merge-on-green, auto-go and owe callers and the Jira close guard, which land in a later slice (https://nodejs.org/api/sqlite.html)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'gostep-'));
const env = { PATH: process.env.PATH, HOME: path.join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_STATE_DB_DIR: path.join(root, 'state'), HIMMEL_STATE_NOW: '2026-12-01T10:00:00.000Z' };
fs.mkdirSync(env.HOME, { mode: 0o700 });
const head = 'a'.repeat(40);
function cli(...args) {
  const r = spawnSync(process.execPath, [['scripts/state/himmel', 'state.mjs'].join('-'), ...args], { env, encoding: 'utf8' });
  if (r.error) throw r.error;
  console.log(args.join(' '), '->', r.status, r.stdout.trim());
  return r;
}
function must(...args) {
  const r = cli(...args);
  assert.equal(r.status, 0, r.stderr);
  return r.stdout;
}
try {
  must('enable');
  for (const step of ['ready', 'judge', 'go-signed', 'manual-merge', 'merged']) must('go-step', 'set', 'T-1', '7', head, step);
  const [row] = JSON.parse(must('go-step', 'list', 'T-1'));
  assert.deepEqual([row.pr, row.head_sha, row.step, row.steps], [7, head, 'merged', ['ready', 'judge', 'go-signed', 'manual-merge', 'merged']]);
  assert.equal(JSON.parse(must('verify', '--json')).ok, true);
  assert.equal(cli('go-step', 'set', 'T-1', '7', head, 'approved').status, 1);
  assert.equal(JSON.parse(must('go-step', 'list', 'T-1'))[0].step, 'merged');
  console.log('EVIDENCE-CLAIM holds');
} catch (e) {
  console.log(e.message);
  console.log('EVIDENCE-CLAIM fails: the GO step CLI did not record or refuse steps as claimed');
  process.exitCode = 1;
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
JS
