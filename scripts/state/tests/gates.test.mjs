// Tests: scripts/state/gates.mjs
// Promise: each answer of a quality gate becomes one closed row that the Status page can count, and without a database nothing is written.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'gates.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
const HEAD = 'a'.repeat(40);

function sandbox(name) {
  const home = path.join(SCRATCH, name, 'home'), dir = path.join(SCRATCH, name, 'state');
  fs.mkdirSync(home, { recursive: true, mode: 0o700 });
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: dir };
  const run = (file, ...args) => spawnSync(process.execPath, ['--no-warnings', path.join(STATE, file), ...args], { env, encoding: 'utf8' });
  const rows = () => {
    const db = D.openReader(path.join(dir, 'himmel-state.db'));
    try { return db.prepare("SELECT state, body FROM rows WHERE type='gate' ORDER BY event_id").all().map((r) => ({ state: r.state, ...JSON.parse(r.body) })); } finally { db.close(); }
  };
  return { dir, run, rows };
}

test('each answer is one closed row with its gate, version, project and seconds', () => {
  const s = sandbox('kept');
  assert.equal(s.run('himmel-state.mjs', 'enable').status, 0);
  const r = s.run('gates.mjs', 'feat/x', HEAD, 'git@github.com:example/repo.git', 'small:no:12:lint', 'proof:none:300');
  assert.equal(r.status, 0, r.stderr);
  const same = { repo: 'example/repo', branch: 'feat/x', head: HEAD };
  assert.deepEqual(s.rows(), [{ state: 'no', gate: 'small', seconds: 12, cause: 'lint', ...same }, { state: 'none', gate: 'proof', seconds: 300, ...same }]);
  assert.equal(s.run('gates.mjs', 'feat/x', HEAD, 'https://github.com/example/repo', 'small:yes:9').status, 0);
  assert.deepEqual(s.rows().map((x) => [x.gate, x.state, x.repo]), [['small', 'no', 'example/repo'], ['proof', 'none', 'example/repo'], ['small', 'yes', 'example/repo']]);
  assert.equal(s.run('himmel-state.mjs', 'verify').status, 0);
});

test('without a database nothing is made, and an answer that is none of the three is refused', () => {
  const s = sandbox('empty');
  assert.equal(s.run('gates.mjs', 'feat/x', HEAD, '', 'small:yes:1').status, 0);
  assert.equal(fs.existsSync(path.join(s.dir, 'himmel-state.db')), false);
  assert.equal(s.run('gates.mjs', 'feat/x', HEAD, '', 'small:maybe:1').status, 2);
  assert.equal(s.run('gates.mjs', 'feat/x', HEAD, '', 'small:no:1:private words').status, 2);
});
