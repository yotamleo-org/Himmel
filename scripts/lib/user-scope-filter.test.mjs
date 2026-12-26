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

test('the added step hides its rows in a hook command, and the next setting too', () => {
  const KEY = 'AK' + 'IA' + 'Z7Q2'.repeat(4);
  const LET = 'abcdefghij'.repeat(2);
  const MADE = 'zq9K' + 'f3mQ' + '2xW7' + 'hT4';
  const RUN = 'Q7x2'.repeat(8);
  const WORDS = ['Bear' + 'er', 'Ba' + 'sic', ('Bear' + 'er').toLowerCase(), ('Ba' + 'sic').toUpperCase()];
  const LONG = [MADE, LET, MADE + '==', MADE + '+' + MADE, MADE + '/' + MADE, RUN, RUN + '+' + MADE, RUN + '/' + MADE, RUN + '=' + MADE, KEY + '+' + MADE, 'ab.cd.ef.gh.ij+' + RUN + '+' + MADE];
  const SHORT = ['a7Kq', 'zq9K' + 'f3', 'aB' + 'cDeFgH', 'zq9+' + 'f3m'];
  const shows = (out, value) => Array.from({ length: value.length - 3 }, (_, i) => value.slice(i, i + 4)).find((piece) => out.includes(piece));
  const SPELLED = [];
  for (const word of WORDS) for (const before of ['', 'n_', '7', 'http_']) {
    for (const value of LONG) for (const lead of ['scheme=', 'AUTH_TOKEN=', 'API_PASSWORD: ', 'client_secret = ']) SPELLED.push([lead + before + word + ' ' + value + ' end', value]);
    for (const value of SHORT) for (const lead of ['AUTH_TOKEN=', 'API_PASSWORD: ']) SPELLED.push([lead + before + word + ' ' + value, value]);
  }
  const NEXT = [];
  for (const gap of [' ', '\n']) for (const sep of ['=', ': ', ' = ']) for (const name of ['CLIENT_SECRET', 'client_secret', 'OAUTH2_API_KEY']) NEXT.push(['AUTH_TOKEN_KIND=client_secret_basic' + gap + name + sep + MADE, name + sep]);
  const open = (first) => SPELLED.flatMap(([text, value], i) => (text.startsWith('scheme=') !== first && shows(filter.redact(text), value) ? [i] : [])).join(' ');
  assert.deepEqual({ first: open(true), second: open(false) }, { first: '', second: '' });
  for (const word of WORDS) assert.equal(shows(filter.redact('run --token n_' + word + ' ' + MADE), MADE), undefined, 'flag');
  for (const [i, [text, name]] of NEXT.entries()) {
    const out = filter.redact(text);
    assert.equal(shows(out, MADE), undefined, 'next ' + i);
    assert.ok(out.includes(name), 'next ' + i + ' keeps its name');
  }
  for (const plain of ['curl --with http_basic authentication page', 'the standardbearer communications team']) assert.equal(filter.redact(plain), plain);
});
