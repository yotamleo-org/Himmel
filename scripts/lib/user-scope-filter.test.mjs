import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const filter = require('./user-scope-filter.cjs');
const REPO = path.join(path.dirname(new URL(import.meta.url).pathname), '..', '..');

test('dot-prefixed skill entries are ignored, a non-dot unapproved one is still flagged', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'usf-'));
  try {
    for (const n of ['.trash', '.DS_Store', 'rogue-skill']) fs.mkdirSync(path.join(dir, n));
    const found = filter.findings({}, REPO, { skillsDir: dir, noHooks: true }).filter((f) => f[0] === 'skill').map((f) => f[1]);
    assert.deepEqual(found, ['rogue-skill']);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('a dot-prefixed entry that holds a SKILL.md, or links to one, is still flagged', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'usf-'));
  try {
    fs.mkdirSync(path.join(dir, '.trash'));
    fs.mkdirSync(path.join(dir, '.hidden-probe'));
    fs.writeFileSync(path.join(dir, '.hidden-probe', 'SKILL.md'), 'x');
    fs.mkdirSync(path.join(dir, 'elsewhere'));
    fs.writeFileSync(path.join(dir, 'elsewhere', 'SKILL.md'), 'x');
    fs.symlinkSync(path.join(dir, 'elsewhere'), path.join(dir, '.linked-probe'));
    const found = filter.findings({}, REPO, { skillsDir: dir, noHooks: true }).filter((f) => f[0] === 'skill').map((f) => f[1]);
    assert.deepEqual(found, ['.hidden-probe', '.linked-probe', 'elsewhere']);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('keys are hidden in a hook command', () => {
  const key = 'AK' + 'IA' + 'Z7Q2'.repeat(4);
  const token = 'gh' + 'p_' + 'abcdefghij'.repeat(4).slice(0, 36);
  const other = 'gh' + 'p_7' + 'abcdefghij'.repeat(2);
  for (const value of ['mcp__x__' + key, 'n_' + key, '7' + key, 'n' + key, 'n_' + token, '7' + token, 'n_' + other, '7' + other]) {
    assert.equal(filter.redact('run ' + value).includes(value.slice(-12)), false, value.slice(0, 3));
  }
  for (const plain of ['highp_fragmentShaderUniforms', 'my_pk_columns_in_the_table', 'the task-list-of-every-thing', 'SLOVAKIAREPUBLICANDNEIGHBOURS', 'my_github_pat_rotation_check_for_all_workers']) {
    assert.equal(filter.redact(plain), plain);
  }
});
