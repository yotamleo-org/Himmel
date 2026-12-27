#!/usr/bin/env bash
# test-redact.sh: redact.js keeps hyphen-separated session names readable while every token shape, secret assignment and random run still masks.
set -uo pipefail

root="$(git rev-parse --show-toplevel)"
node_bin="${NODE:-node}"

RD_ROOT="$root" "$node_bin" - <<'NODE'
'use strict';
const path = require('path');
const { redact, redactDeep, REDACTED } = require(path.join(process.env.RD_ROOT, 'scripts/himmelctl/lib/redact.js'));

let fails = 0;
function row(n, fn) { try { fn(); console.log('PASS - ' + n); } catch (e) { fails++; console.log('FAIL - ' + n + ': ' + (e && e.message)); } }
function eq(a, b, m) { if (a !== b) throw new Error((m || 'eq') + ': got ' + JSON.stringify(a) + ' want ' + JSON.stringify(b)); }

const NAMES = [
  'HIMMEL-nextleg-2026-11-04RD-roadmap-chief',
  'ACME-9152-N4748-hud-no-economics-lines-2026-11-04',
  'ACME-9176-N4750-redactor-keeps-session-names-2026-11-05',
];
const RAND40 = 'aB3dE5fG7hI9jK1lM3nO5pQ7rS9tU1vW3xY5zA7c';

for (const name of NAMES) {
  row('session name stays readable: ' + name, () => eq(redact(name), name));
  row('session name stays readable inside prose: ' + name, () => eq(redact('chief ' + name + ' running'), 'chief ' + name + ' running'));
}
row('redactDeep keeps a session name in a nested value', () => eq(redactDeep({ chief: { name: NAMES[0] } }).chief.name, NAMES[0]));
row('a short id stays', () => eq(redact('N4748'), 'N4748'));

// controls: these masked before the change and still must
row('control: a 40-char random run masks', () => eq(redact(RAND40), REDACTED));
row('control: a 40-char random run masks inside prose', () => eq(redact('key ' + RAND40 + ' end'), 'key ' + REDACTED + ' end'));
row('control: a hyphenated base64url-like run (mixed segments) masks', () => eq(redact('aB3dE5fG7hI9-jK1lM3nO5pQ7-rS9tU1vW3xY5zA7'), REDACTED));
row('control: a UUID-like run with a mixed 12-char tail masks', () => eq(redact('0a1b2c3d-4e5f-6a7b-8c9d-0e1f2a3b4c5d'), REDACTED));
row('control: a UUID whose segments are each only letters or only digits masks', () => eq(redact('abcdefab-1234-4123-8123-123456789012'), REDACTED));
row('control: a UUID inside a longer name masks (prefix)', () => eq(redact('x-abcdefab-1234-4123-8123-123456789012'), REDACTED));
row('control: a UUID inside a longer name masks (suffix)', () => eq(redact('abcdefab-1234-4123-8123-123456789012-chief'), REDACTED));
row('control: a UUID-shaped run of non-hex words inside a longer name masks (only the UUID rule catches it)', () => {
  eq(redact('x-abcdefgh-1234-4123-8123-abcdefghijkl'), REDACTED);
  eq(redact('abcdefgh-1234-4123-8123-abcdefghijkl-chief'), REDACTED);
});
row('control: mixed-case junk segments mask (the word rule is lower, Capitalised or ALL-CAPS only)', () => eq(redact('aBcDeFgHiJ-kLmNoPqRsT-2026-11-05'), REDACTED));
row('control: three short letter+digit ids mask (cap is two)', () => eq(redact('HIMMEL-a1B2c-D3e4F-g5H6i-roadmap-chief'), REDACTED));
row('control: a 6-char letter+digit id masks (id limit is 5)', () => eq(redact('ACME-9176-aB3dE5-roadmap-chief-2026'), REDACTED));
row('control: an 8-hex worker nonce inside a name masks (digits only)', () => eq(redact('ACME-9176-V-N255-93727264-roadmap-chief'), REDACTED));
row('control: an 8-hex worker nonce inside a name masks (letters and digits)', () => eq(redact('ACME-9176-V-N255-93f72f64-roadmap-chief'), REDACTED));
row('control: a run with an underscore masks', () => eq(redact('aB3dE5fG7hI9_jK1lM3nO5pQ7_rS9tU1vW3xY5zA7'), REDACTED));
row('control: a hyphenated run of many short mixed chunks masks', () => eq(redact('a1B2c-D3e4F-g5H6i-J7k8L-m9N0o-P1q2R-s3T4u'), REDACTED));
row('control: a two-segment hyphenated random run masks', () => eq(redact('aB3dE5fG7hI9jK1lM3nO5pQ7-rS9tU1vW3xY5zA7'), REDACTED));
row('control: a pure-hex digest stays', () => eq(redact('828e3341329be53caec9326a35c968781ccf4145'), '828e3341329be53caec9326a35c968781ccf4145'));

row('control: an .env literal inside a session-name-shaped string masks', () => {
  const lit = 'hunter9zebraquartz';
  const out = redact('ACME-9152-N4748-' + lit + '-hud-no-economics-2026-11-04', { literals: [lit] });
  eq(out, 'ACME-9152-N4748-' + REDACTED + '-hud-no-economics-2026-11-04');
  eq(out.includes(lit), false, 'literal gone');
});
row('control: a token shape inside a session-name-shaped string masks', () => {
  const tok = 'ghp_' + 'aB3dE5fG7hI9jK1lM3nO5pQ7';
  const out = redact('ACME-9152-N4748-' + tok + '-hud-2026-11-04');
  eq(out.includes(tok), false, 'token gone');
  eq(out.includes(REDACTED), true, 'marker present');
});
row('control: an sk- token inside a session-name-shaped string masks', () => {
  const tok = 'sk-' + 'aB3dE5fG7hI9jK1lM3nO5pQ7';
  const out = redact('worker-' + tok + '-hud-2026-11-04');
  eq(out.includes('aB3dE5fG7hI9'), false, 'token gone');
});
row('control: a secret assignment with a session-name-shaped value masks', () => {
  eq(redact('API_TOKEN=ACME-9152-N4748-hud-no-economics-lines-2026-11-04'), 'API_TOKEN=' + REDACTED);
});

const MCP_NAMES = ['mcp__t3-code__t3_thread_organize', 'mcp__t3-code__watch_pull_request', 'mcp__t3-code__pull_request_checks', 'mcp__t3-code__t3_background_wait', 'mcp__t3-code__t3_environment_preferences_update'];
for (const name of MCP_NAMES) {
  row('an MCP tool name stays readable: ' + name, () => eq(redact(name), name));
  row('an MCP tool name stays readable inside prose: ' + name, () => eq(redact('denied ' + name + ' twice'), 'denied ' + name + ' twice'));
}
row('redactDeep keeps an MCP tool name in a nested value', () => eq(redactDeep({ tool: { name: MCP_NAMES[0] } }).tool.name, MCP_NAMES[0]));
row('an MCP tool name stays readable beside a masked secret', () => eq(redact(MCP_NAMES[1] + ' ' + RAND40), MCP_NAMES[1] + ' ' + REDACTED));
row('near miss: an mcp__ prefix on a random run with no server/tool split masks', () => eq(redact('mcp__' + RAND40), REDACTED));
row('near miss: an mcp__ name with a random 40-char tool segment masks', () => eq(redact('mcp__srv__' + RAND40), REDACTED));
const MIXED40 = 'aB3dE5fG7hI9jK1lM3nO5pQ7rS9tU1vW3xY5zA7c';
const LONG_NEAR_MISSES = {
  'a 40-char mixed part behind a word': 'mcp__srv__get_' + MIXED40,
  'a long base64 part': 'mcp__srv__get_' + Buffer.from('Aladdin:open sesame12345678').toString('base64'),
  'a long hex part': 'mcp__srv__get_828e3341329be53caec9326a35c968781ccf4145',
  'a random key with one underscore': 'mcp__srv__' + MIXED40.slice(0, 20) + '_' + MIXED40.slice(20),
  'words with digits mixed in': 'mcp__srv__list_all_abc123def456_environment_values',
  'three short letter+digit ids (cap is two)': 'mcp__srv__list_all_environment_values_a1B2c_D3e4F_g5H6i',
  'a random key cut into short chunks': 'mcp__srv__a1B2c_D3e4F_g5H6i_J7k8L_m9N0o_P1q2R',
  'a 16-letter lowercase part (word limit is 15)': 'mcp__t3-code__get_environment_values_qzjxkvbnmwrtplkh',
  'two 16-digit parts (word limit is 15)': 'mcp__t3-code__get_value_1234567890123456_6543210987654321',
  'a 24-char part behind a key prefix': 'mcp__srv__sk_live_' + MIXED40.slice(0, 24),
  'an empty part (trailing underscore)': 'mcp__t3-code__list_all_environment_preference_values_',
  'plain words behind a random server part': 'mcp__' + MIXED40.slice(0, 20) + '__list_environment_preference_vals',
  'plain words behind a random part after the server': 'mcp__t3-code__' + MIXED40.slice(0, 16) + '__list_environment_preference_vals',
  'a 65-char name of plain words (name limit is 64)': 'mcp__t3-code__list_all_environment_preference_values_for_the_user',
  'groups of digits': 'mcp__srv__get_values_123456789012_210987654321_555555',
  'runs of capitals': 'mcp__srv__get_v2_ABCDEFGHIJKL_MNOPQRSTUVWX_ZYXWVU',
};
for (const [what, run] of Object.entries(LONG_NEAR_MISSES)) {
  row('near miss: a long MCP tool segment with ' + what + ' masks', () => eq(redact(run), REDACTED));
}
const NAME64 = 'mcp__t3-code__list_all_environment_preference_values_for_the_org';
row('a 64-char MCP name of plain words stays readable', () => { eq(NAME64.length, 64); eq(redact(NAME64), NAME64); });
const WORD15 = 'mcp__t3-code__list_environment_authentications';
row('a long MCP name with a 15-letter word stays readable', () => eq(redact(WORD15), WORD15));
row('near miss: an mcp__ name with a random 40-char server segment masks',() => eq(redact('mcp__' + RAND40 + '__tool'), REDACTED));
row('near miss: an MCP name with a trailing random suffix masks', () => eq(redact('mcp__t3-code__t3_thread_organize-' + RAND40), REDACTED));
row('control: an .env literal inside an MCP tool name still masks', () => eq(redact('mcp__t3-code__watch_pull_request', { literals: ['watch_pull'] }), 'mcp__t3-code__' + REDACTED + '_request'));

const KEY = 'AK' + 'IA' + 'Z7Q2'.repeat(4);
const LET = 'abcdefghij'.repeat(2);
const SHAPES = {
  'the cloud key': KEY,
  'a code-host token': 'gh' + 'p_' + LET.repeat(2).slice(0, 36),
  'a fine-grained code-host token': 'github' + '_pat_' + LET,
  'a chat token': 'xo' + 'xb-' + LET,
  'a model key': 's' + 'k-' + LET,
  'a signed token': 'ey' + 'J' + LET + '.' + LET + '.' + LET,
  'a bearer header': 'Bear' + 'er ' + LET,
};
const hides = (out, value) => eq(out.includes(value.slice(-12)), false, 'still readable');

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
const open = (rule, first) => SPELLED.flatMap(([text, value], i) => (text.startsWith('scheme=') !== first && shows(rule(text), value) ? [i] : [])).join(' ');

row('added step, first part: every row is hidden', () => eq(open(redact, true), ''));
row('added step, second part: every row is hidden', () => eq(open(redact, false), ''));
row('added step: the next setting stays hidden and keeps its name', () => {
  for (const [i, [text, name]] of NEXT.entries()) {
    const out = redact(text);
    if (shows(out, MADE)) throw new Error('row ' + i + ' still readable');
    if (!out.includes(name)) throw new Error('row ' + i + ' lost its name');
  }
});
row('added step: a second secret on the line is hidden too', () => {
  for (const word of WORDS) eq(shows(redact('AUTH_TOKEN=n_' + word + ' ' + LET + ' CLIENT_SECRET=' + MADE), LET + ' ' + MADE), undefined);
});
row('added step: an ordinary next line stays readable', () => {
  eq(redact('AUTH_TOKEN_KIND=client_secret_basic\nHOSTNAME=station7\nready'), 'AUTH_TOKEN_KIND=' + REDACTED + '\nHOSTNAME=station7\nready');
  eq(redact('auth_token: bearer token is missing'), 'auth_token: ' + REDACTED + ' token is missing');
});

row('keys row 1', () => hides(redact('mcp__x__' + KEY), KEY));
row('keys row 2', () => eq(redact(KEY + '0123'), REDACTED));
row('keys row 3', () => hides(redact('gh' + 'p_' + LET), LET));
row('keys row 4', () => hides(redact('n_gh' + 'p_' + '7' + LET), LET));
row('a value ending in _basic keeps the next setting hidden', () => hides(redact('method: client_secret_basic\nCLIENT_SECRET: ' + LET), LET));
for (const [what, value] of Object.entries(SHAPES)) {
  row('group A: ' + what, () => hides(redact('n_' + value), value));
  row('group B: ' + what, () => hides(redact('7' + value), value));
}
for (const what of ['the cloud key', 'a code-host token', 'a fine-grained code-host token', 'a chat token']) {
  row('group C: ' + what, () => hides(redact('n' + SHAPES[what]), SHAPES[what]));
}
for (const what of ['the cloud key', 'a code-host token', 'a chat token']) {
  row('group D: ' + what, () => hides(redact(SHAPES[what] + '_n'), SHAPES[what]));
}

const PLAIN = [
  'highp_fragmentShaderUniforms',
  'read_task-list-of-every-open-thing',
  'the risk-assessment-for-next-month page',
  'SLOVAKIAREPUBLICANDNEIGHBOURS',
  'a_monkeyJsonParserThing.configuration.value',
  'the standardbearer communications team',
  'snake_case_name_of_a_setting',
  'my_github_pat_rotation_check_for_all_workers',
  'mcp__t3-code__watch_pull_request',
  '828e3341329be53caec9326a35c968781ccf4145',
];
for (const text of PLAIN) row('control: stays readable: ' + text, () => eq(redact(text), text));
row('control: a UUID id stays readable', () => eq(redact('0a1b2c3d-4e5f-6a7b-8c9d-0e1f2a3b4c5d', { idKey: true }), '0a1b2c3d-4e5f-6a7b-8c9d-0e1f2a3b4c5d'));

(async () => {
  const { pathToFileURL } = require('url');
  const page = await import(pathToFileURL(path.join(process.env.RD_ROOT, 'scripts/handover/chief-kit/redact.mjs')));
  row('page redactor: keys row 1', () => hides(page.redact('mcp__x__' + KEY), KEY));
  for (const what of ['the cloud key', 'a code-host token', 'a fine-grained code-host token', 'a chat token', 'a model key']) {
    row('page redactor, group A: ' + what, () => hides(page.redact('n_' + SHAPES[what]), SHAPES[what]));
    row('page redactor, group B: ' + what, () => hides(page.redact('7' + SHAPES[what]), SHAPES[what]));
  }
  for (const what of ['the cloud key', 'a code-host token', 'a fine-grained code-host token', 'a chat token']) {
    row('page redactor, group C: ' + what, () => hides(page.redact('n' + SHAPES[what]), SHAPES[what]));
  }
  row('page redactor, added step, first part: every row is hidden', () => eq(open(page.redact, true), ''));
  row('page redactor, added step, second part: every row is hidden', () => eq(open(page.redact, false), ''));
  row('page redactor, added step: ordinary text stays readable', () => {
    for (const [i, [text, name]] of NEXT.entries()) if (!page.redact(text).includes(name)) throw new Error('row ' + i + ' lost its name');
    for (const text of ['basic authentication of the page', 'http_basic authentication, step 2 of 12', 'the bearer of this configuration', 'auth_token: bearer token is missing']) eq(page.redact(text), text);
  });
  for (const text of PLAIN) row('page redactor control: stays readable: ' + text, () => eq(page.redact(text), text));

  console.log(fails ? fails + ' failure(s)' : 'all rows passed');
  process.exit(fails ? 1 : 0);
})().catch((e) => { console.log('FAIL - page redactor: ' + e.message); process.exit(1); });
NODE
