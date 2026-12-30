// Promise: himmelctl t3-update-compare reaches the comparison and passes its exit code on
'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const BIN = path.join(__dirname, '..', 'bin.js');
const compare = (...args) => spawnSync(process.execPath, [BIN, 't3-update-compare', ...args], { encoding: 'utf8' });

function clone(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 't3-compare-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const git = (...args) => {
    const r = spawnSync('git', ['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'core.hooksPath=/dev/null', ...args], { encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
  };
  git('init', '-q');
  git('commit', '-q', '--allow-empty', '-m', 'one');
  git('tag', 'old');
  git('tag', 'new');
  return dir;
}

test('the compare script answers through himmelctl with its own exit codes', (t) => {
  const dir = clone(t);
  const usage = compare();
  assert.equal(usage.status, 2);
  assert.match(usage.stderr, /usage: t3-update-compare\.sh/);
  const gone = compare('--clone', dir, 'old', 'new');
  assert.equal(gone.status, 1, gone.stderr);
  assert.match(gone.stdout, /^GONE file: /m);
  const unknown = compare('--clone', dir, 'old', 'absent');
  assert.equal(unknown.status, 2);
  assert.match(unknown.stderr, /no tag absent/);
});
