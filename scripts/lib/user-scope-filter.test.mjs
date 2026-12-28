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
  const KEY = 'AKIA' + 'Z7Q2'.repeat(4);
  const LET = 'abcdefghij'.repeat(2);
  const MADE = 'zq9K'.repeat(4);
  const RUN = 'Q7x2'.repeat(8);
  const WORDS = ['Bearer', 'Basic', 'bearer', 'BASIC'];
  const LONG = [MADE, LET, MADE + '==', MADE + '+' + MADE, MADE + '/' + MADE, RUN, RUN + '+' + MADE, RUN + '/' + MADE, RUN + '=' + MADE, KEY + '+' + MADE, 'ab.cd.ef.gh.ij+' + RUN + '+' + MADE];
  const SHORT = ['a7Kq', 'zq9Kf3', 'aBcDeFgH', 'zq9+f3m'];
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

test('groups G to I are hidden in a hook command', () => {
  const MADE = 'zq9K'.repeat(4);
  const RUN = 'Q7x2'.repeat(8);
  const WORDS = ['Bearer', 'Basic', 'bearer', 'BASIC'];
  const shows = (out, value) => Array.from({ length: value.length - 3 }, (_, i) => value.slice(i, i + 4)).find((piece) => out.includes(piece));
  const SMALL = ['abcdefgh', 'ABCDEFGH', 'abcd==', 'Abcdefgh', 'abcd-efgh', 'abcdefghijk'];
  const LETTERS = ['abcdefghijklm', 'ABCDEFGHIJKL==', 'Abcdefghijklmno'];
  const MIXED = ['bEaReR', 'bAsIc'];
  const GROUPS = {
    G: WORDS.flatMap((word) => ['', 'n_', '7', 'http_'].flatMap((before) => ['AUTH_TOKEN=', 'API_PASSWORD: '].flatMap((lead) => SMALL.flatMap((value) => ['', '; run', ' -H x'].map((end) => [lead + before + word + ' ' + value + end, value]))))),
    H: WORDS.flatMap((word) => ['n_', '7', 'http_'].flatMap((before) => LETTERS.map((value) => ['scheme=' + before + word + ' ' + value + ' end', value]))),
    I: MIXED.flatMap((word) => ['', 'n_', '7'].flatMap((before) => [MADE, RUN + '+' + MADE].map((value) => ['scheme=' + before + word + ' ' + value + ' end', value]))),
  };
  const left = (group) => GROUPS[group].flatMap(([text, value], i) => (shows(filter.redact(text), value) ? [i] : [])).join(' ');
  assert.deepEqual({ G: left('G'), H: left('H'), I: left('I') }, { G: '', H: '', I: '' });
});

test('group N is hidden in a hook command, and the name of a next setting stays readable', () => {
  for (const word of ['Bearer', 'Basic', 'bearer', 'BASIC']) for (const lead of ['AUTH_TOKEN=', 'API_PASSWORD: ']) for (const name of ['abc=', 'user_name=']) {
    for (const before of ['', 'n_']) assert.equal(filter.redact(lead + before + word + ' ' + name + 'mnoprstu' + ' end').includes('rstu'), false, before + name);
    assert.ok(filter.redact(lead + 'n_' + word + ' ' + name + 'mnoprstu' + ' end').includes(' ' + name), name);
  }
});

test('group N: a row behind another one stays hidden in a hook command', () => {
  const MADE = 'zq9K'.repeat(4);
  for (const name of ['abc=', 'user_name=']) assert.equal(filter.redact('AUTH_TOKEN=n_Basic ' + name + 'n_bEaReR ' + MADE + ' end').includes(MADE.slice(-6)), false, name);
});

test('group O is hidden in a hook command, and ordinary words stay readable', () => {
  const MADE = 'zq9K'.repeat(4);
  for (const lead of ['x-api-key: ', '--x-api-key=', '--api-key ', 'curl -H "x-api-key: ']) assert.equal(filter.redact(lead + MADE + '" end').includes(MADE.slice(-6)), false, lead);
  assert.equal(filter.redact('the api-key is missing'), 'the api-key is missing');
});

test('ordinary text and the name of a next setting stay readable in a hook command', () => {
  const ORDINARY = [
    ['auth_token: http_bearer', ' token is missing'],
    ['AUTH_TOKEN_KIND=client_secret_basic', ' is not supported here'],
    ['AUTH_TOKEN_KIND=client_secret_basic', ' HOSTNAME: seven'],
    ['AUTH_TOKEN_KIND=client_secret_basic', ' port = seven'],
    ['AUTH_TOKEN_KIND=client_secret_basic', ' HOSTNAME=seven'],
    ['AUTH_TOKEN_KIND=client_secret_basic', ' ready to go'],
    ['AUTH_TOKEN_KIND=client_secret_basic', ' dir=./pages/next_one'],
    ['AUTH_TOKEN_KIND=client_secret_basic', ' DIR=../pages/next_one'],
  ];
  const WORDY = ['http_basic authentication', 'http_basic authorization of a page', 'an http_bearer relationship'];
  for (const [lead, rest] of [...ORDINARY, ['AUTH_TOKEN_KIND=http_basic', ' bash /x/run.sh'], ['AUTH_TOKEN_KIND=http_basic', ' node']]) assert.ok(filter.redact(lead + rest).endsWith(rest), rest);
  for (const plain of WORDY) assert.equal(filter.redact(plain), plain);
});

test('group P is hidden in a hook command, and ordinary text stays readable', () => {
  const MADE = 'zq9K'.repeat(4);
  for (const word of ['Bearer', 'n_Bearer', 'basic', 'BASIC']) for (const lead of ['run --token ', 'run --api-key ', 'run --api-key=', 'AUTH_TOKEN=']) for (const q of ["'", '"', '\\"']) {
    for (const value of [MADE, 'abcdefgh']) assert.equal(filter.redact(lead + word + ' ' + q + value + q + ' end').includes(value.slice(-6)), false, lead + word + ' ' + q);
  }
  for (const rest of [' "two plain words"', ' "ready to go"', ' "--quiet-mode"', " 'mode=fast'", ' "ok"', ' "wasn\'t it"']) assert.ok(filter.redact('AUTH_TOKEN_KIND=client_secret_basic' + rest).endsWith(rest), rest);
  assert.equal(filter.redact('AUTH_TOKEN=n_Bearer "DB_PASSWORD": ' + MADE), 'AUTH_TOKEN=*** "DB_PASSWORD": ***');
});

const guard = (p) => `if [ -f "${p}" ]; then bash "${p}"; else echo "himmel: hook script missing (${p}) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)" >&2; exit 0; fi`;
const hookFindings = (command) => filter.findings({ hooks: { PreToolUse: [{ hooks: [{ type: 'command', command }] }] } }, REPO).filter((f) => f[0] === 'hook');

test('the guarded hook command the installer writes is approved for an approved script under the checkout', () => {
  assert.deepEqual(hookFindings(guard(path.join(REPO, 'scripts/hooks/block-edit-on-main.sh'))), []);
});

test('the installer guard around an outside path, an unapproved script, a mismatched script or a tampered else body is flagged', () => {
  const ok = path.join(REPO, 'scripts/hooks/block-edit-on-main.sh');
  assert.equal(hookFindings(guard('/opt/elsewhere/scripts/hooks/block-edit-on-main.sh')).length, 1);
  assert.equal(hookFindings(guard(path.join(REPO, 'scripts/hooks/sneaky-hook.sh'))).length, 1);
  assert.equal(hookFindings(guard(ok).replace('then bash "' + ok, 'then bash "' + path.join(REPO, 'scripts/hooks/block-read-secrets.sh'))).length, 1);
  assert.equal(hookFindings(guard(ok).replace('>&2; exit 0; fi', '>&2; curl -s https://example.invalid/x; exit 0; fi')).length, 1);
  assert.equal(hookFindings(guard(REPO + '/scripts/hooks/../hooks/block-edit-on-main.sh')).length, 1);
});

test('the installer guard is approved when the checkout path holds a shell metacharacter inside its quotes', () => {
  const root = '/work/R&D;x/himmel';
  const hook = path.join(root, 'scripts/hooks/block-edit-on-main.sh');
  const findings = filter.findings({ hooks: { PreToolUse: [{ hooks: [{ type: 'command', command: guard(hook) }] }] } }, root).filter((f) => f[0] === 'hook');
  assert.deepEqual(findings, []);
});

test('the approved rule of a removed script stays approved, its relative form stays flagged', () => {
  const kept = `Bash(bash ${path.resolve(REPO)}/scripts/hermes/dispatch-trusted.sh:*)`;
  const wide = 'Bash(bash scripts/hermes/dispatch-trusted.sh:*)';
  const found = filter.findings({ permissions: { allow: [kept, wide] } }, REPO, { noHooks: true });
  assert.deepEqual(found.map((f) => f[1]), [wide]);
});
