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
  const app = 'gh' + 's_' + 'a_b.c-'.repeat(20) + 'eeee';
  assert.equal(filter.redact('run ' + app + ' end'), 'run *** end');
  for (const plain of ['the ghs_ prefix of an app', 'highp_fragmentShaderUniforms', 'my_pk_columns_in_the_table', 'the task-list-of-every-thing', 'SLOVAKIAREPUBLICANDNEIGHBOURS', 'my_github_pat_rotation_check_for_all_workers']) {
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

const WORDS_14243= ['Bearer', 'Basic', 'bearer', 'BASIC'];
const MADE_14243 = 'zq9K'.repeat(4);
const readable = (rows) => rows.flatMap(([text, value], i) => (filter.redact(text).includes(value.slice(-6)) ? [i] : [])).join(' ');

test('group R is hidden in a hook command, and ordinary text stays readable', () => {
  const rows = [
    ...['tokens', 'API_TOKENS', 'secrets', 'api-keys'].flatMap((name) => ['{"' + name + '": ["' + MADE_14243 + '", "two"]}', name + " = ['abc', '" + MADE_14243 + "']", '"' + name + '": [ ' + MADE_14243 + ' ] end'].map((text) => [text, MADE_14243])),
    ...['token', 'api_key', 'password', 'secret-key'].flatMap((name) => [name + ' => ' + MADE_14243 + ' end', name + ' => "' + MADE_14243 + '" end', name + '=>' + MADE_14243].map((text) => [text, MADE_14243])),
  ];
  assert.equal(readable(rows), '');
  assert.equal(filter.redact('"required_secrets": ["read", "write"]').includes('read'), false);
  for (const plain of ['run the check => done', 'list = ["' + MADE_14243.slice(0, 4) + '"]']) assert.equal(filter.redact(plain), plain);
});

test('group S is hidden in a hook command, and ordinary text stays readable', () => {
  const rows = ['TOKEN=n_basic 7basic ', 'AUTH_TOKEN=n_Bearer n_basic ', 'scheme=n_basic 7Bearer '].map((lead) => [lead + MADE_14243 + ' end', MADE_14243]);
  assert.equal(readable(rows), '');
  for (const plain of ['scheme=n_basic 7basic configuration', 'the standardbearer communications team']) assert.equal(filter.redact(plain), plain);
});

test('group V is hidden in a hook command, and ordinary text stays readable', () => {
  const rows = WORDS_14243.flatMap((word) => ['"', "'"].flatMap((q) => ['use ' + word + ' ' + q + MADE_14243 + q + ' now', 'scheme=n_' + word + ' ' + q + MADE_14243 + q + ' end'].map((text) => [text, MADE_14243])));
  assert.equal(readable(rows), '');
  for (const plain of ['the bearer "token" header', "basic 'configuration' of it"]) assert.equal(filter.redact(plain), plain);
});

test('an arrow behind a dashed name is hidden in a hook command', () => {
  const rows = [
    ...['client-secret', 'x-api-key', 'db-password'].flatMap((name) => ['send ' + name + ' => ' + MADE_14243 + ' end', name + ' => "' + MADE_14243 + '"']),
    ...['client_secret', 'client-secret', 'token'].map((name) => 'send ' + name + ' => \\"' + MADE_14243 + '\\" end'),
    'client-secret => token=>"' + MADE_14243 + '" end', "client-secret => 'input_tokens => '" + MADE_14243 + "' end",
    'client-secret => \\"x-api-key=>\'' + MADE_14243 + "'", '--api_key-2 => secret-key=>"' + MADE_14243,
  ].map((text) => [text, MADE_14243]);
  assert.equal(readable(rows), '');
  for (const plain of ['run the check => done', 'count => 12345']) assert.equal(filter.redact(plain), plain);
});

test('a code under a password name and a letters-only credential are hidden in a hook command', () => {
  const code = '482913';
  const rows = [
    ...['{"password_reset_tokens": ["' + code + '"]}', 'password_reset_tokens => ["' + code + '"]', 'password_reset_tokens => ' + code, 'reset_tokens => ["' + code + '"]'].map((text) => [text, code]),
    ...['zqKm'.repeat(4), 'zqkm'.repeat(3) + '=='].flatMap((value) => ['Basic', 'Bearer'].map((word) => ['use ' + word + ' "' + value + '" now', value])),
    ...['', ' end', ', x', '; x', ')'].map((end) => ['send password => ' + MADE_14243 + '= ' + 'Kq9z'.repeat(4) + '=' + end, 'Kq9z'.repeat(4)]),
  ];
  assert.equal(readable(rows), '');
  assert.equal(filter.redact('send password => ' + MADE_14243 + '= status=ready').includes('status=ready'), true);
});

test('everything behind the sign of a secret name is hidden in a hook command', () => {
  const q = (v) => '"' + v + '"';
  const M = MADE_14243;
  const rows = [
    ...['secret => token=>' + q(M) + ' end', 'secret-key => \\"ab\'' + M + '\\" end', 'password =>\\"' + M + '\\" end', 'password => abcd.' + M + ' end', 'token => hunter(' + M + ')'].map((text) => [text, M]),
    ...['secrets', 'api_key'].flatMap((name) => ['{' + q(name) + ': ["a\\\\b", ' + q(M) + ']}', '{' + q(name) + ': ["a\\"b", ' + q(M) + ']}', name + ' = [[' + q(M) + ']]', name + ': [["first"], [' + q(M) + ']]', q(name) + ': ["first-one", "' + M, name + ' = [YWJjZA==, ' + q(M) + ']', name + ': [' + q(M + 'Bearer') + ']']).map((text) => [text, M]),
    ...['{"passwords": ["sunshine", "two"]}', 'password => sunshine'].map((text) => [text, 'sunshine']),
  ];
  assert.equal(readable(rows), '');
  assert.equal(filter.redact('send secret-key => token=>' + q(M) + ' end'), 'send secret-key =*** ***"***" end');
  assert.equal(filter.redact('send api_key => ' + q(M) + ' end'), 'send api_key =*** *** end');
  for (const plain of ['run the check => done', 'count => 12345', 'list = ["' + M.slice(0, 4) + '"]']) assert.equal(filter.redact(plain), plain);
});

const guard =(p) => `if [ -f "${p}" ]; then bash "${p}"; else echo "himmel: hook script missing (${p}) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)" >&2; exit 0; fi`;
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

test('the command an install for the whole user writes is approved, and a changed part of it is flagged', () => {
  const ok = path.join(REPO, 'scripts/hooks/block-edit-on-main.sh');
  const skip = path.join(REPO, 'scripts/hooks/guardrail-skip-in-himmel.js');
  const user = ({ node = '/usr/bin/node', wrapper = skip, bash = '/usr/bin/bash', hook = ok } = {}) =>
    `if [ -x "${node}" ] && [ -f "${wrapper}" ]; then GUARDRAIL_BASH="${bash}" "${node}" "${wrapper}" "${hook}"; el${guard(hook)}`;
  assert.deepEqual(hookFindings(user()), []);
  assert.deepEqual(hookFindings(user({ node: process.execPath })), []);
  for (const change of [
    { node: '/opt/elsewhere/node' }, { node: '/usr/bin/perl' }, { bash: '/opt/elsewhere/bash' },
    { wrapper: '/opt/elsewhere/scripts/hooks/guardrail-skip-in-himmel.js' },
    { hook: '/opt/elsewhere/scripts/hooks/block-edit-on-main.sh' }, { hook: path.join(REPO, 'scripts/hooks/sneaky-hook.sh') },
  ]) assert.equal(hookFindings(user(change)).length, 1, JSON.stringify(change));
  assert.equal(hookFindings(user().replace('>&2; exit 0; fi', '>&2; curl -s https://example.invalid/x; exit 0; fi')).length, 1);
  assert.equal(hookFindings(user().replace(`"${ok}"; elif`, `"${ok}"; curl -s https://example.invalid/x; elif`)).length, 1);
  assert.equal(hookFindings(user().replace(`"${skip}" "${ok}"`, `"${skip}" "${path.join(REPO, 'scripts/hooks/sneaky-hook.sh')}"`)).length, 1);
});

test('the installer guard is approved when the checkout path holds a shell metacharacter inside its quotes', () => {
  const root = '/work/R&D;x/himmel';
  const hook = path.join(root, 'scripts/hooks/block-edit-on-main.sh');
  const skip = path.join(root, 'scripts/hooks/guardrail-skip-in-himmel.js');
  const user = `if [ -x "/usr/bin/node" ] && [ -f "${skip}" ]; then GUARDRAIL_BASH="/usr/bin/bash" "/usr/bin/node" "${skip}" "${hook}"; el${guard(hook)}`;
  const findings = filter.findings({ hooks: { PreToolUse: [{ hooks: [{ type: 'command', command: guard(hook) }, { type: 'command', command: user }] }] } }, root).filter((f) => f[0] === 'hook');
  assert.deepEqual(findings, []);
});

test('the approved rule of a removed script stays approved, its relative form stays flagged', () => {
  const kept = `Bash(bash ${path.resolve(REPO)}/scripts/hermes/dispatch-trusted.sh:*)`;
  const wide = 'Bash(bash scripts/hermes/dispatch-trusted.sh:*)';
  const found = filter.findings({ permissions: { allow: [kept, wide] } }, REPO, { noHooks: true });
  assert.deepEqual(found.map((f) => f[1]), [wide]);
});
