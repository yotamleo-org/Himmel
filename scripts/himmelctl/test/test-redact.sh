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
const APP = 'gh' + 's_HIMMELFIXTURE_1234567_' + ['Qz7x', 'Kd-9', 'Vb_3', 'Wm5t'].map((part) => part.repeat(32)).join('.');
const OLD_APP = 'gh' + 's_' + LET.repeat(2).slice(0, 36);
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
row('added step: a row joined to a hidden one stays hidden', () => {
  for (const text of [RUN + 'http_basic' + REDACTED + MADE, 'scheme=n_' + WORDS[1] + ' ' + RUN + 'http_basic+' + MADE]) eq(shows(redact(text), MADE), undefined);
});
row('added step: an ordinary next line stays readable', () => {
  eq(redact('AUTH_TOKEN_KIND=client_secret_basic\nHOSTNAME=station7\nready'), 'AUTH_TOKEN_KIND=' + REDACTED + '\nHOSTNAME=station7\nready');
  eq(redact('auth_token: bearer token is missing'), 'auth_token: ' + REDACTED + ' token is missing');
});

const QUOTES = ['"', "'"];
const NAMED = ['DB_PASSWORD=', 'API_TOKEN: ', 'client_secret = '];
const unquoted = (values, end) => values.flatMap((value) => QUOTES.flatMap((q) => NAMED.filter((lead) => shows(redact('set ' + lead + q + value + (end ? q + ' and more' : '')), value)).map((lead) => lead + q + value.length))).join(' ');
const PHRASES = ['correct horse battery', MADE + ' ' + LET, 'zq9K, f3mQ2x', 'zq9K;f3mQ', 'zq9K(f3mQ)2xW7'];
row('group E: every row is hidden', () => eq(unquoted(PHRASES, true), ''));
row('group E: every row is hidden at the end of a text', () => eq(unquoted(PHRASES, false), ''));
row('group F: every row is hidden', () => eq(unquoted(WORDS.flatMap((word) => ['a7Kq', 'abcdefgh', 'ABCD=='].map((value) => 'n_' + word + ' ' + value)), true), ''));
row('group F, second part: every row is hidden', () => eq(unquoted(WORDS.flatMap((word) => ['a7Kq', 'abcdefgh', 'ABCD=='].map((value) => word + ' ' + value)), true), ''));
row('group E: a row behind another setting is hidden', () => {
  for (const name of ['PASSWORD2', 'PASSWORD', 'clientSecret', 'DB_PASSWORD', 'STATION7_' + 'OF_THE_WHOLE_FLEET_'.repeat(2) + 'TOKEN']) for (const sep of ['=', ': ']) eq(shows(redact('AUTH_TOKEN_KIND=client_secret_basic ' + name + sep + '"' + PHRASES[0] + '"'), PHRASES[0]), undefined);
});
row('group E: the text around a row stays readable', () => {
  eq(redact('set DB_PASSWORD="' + PHRASES[0] + '" and HOSTNAME="box seven, left"\nnext line'), 'set DB_PASSWORD="' + REDACTED + '" and HOSTNAME="box seven, left"\nnext line');
  for (const text of ['API_TOKEN="" is empty', 'note: "two plain words"', 'api_token="set"', "the token isn't there, it's missing", 'auth_token: bearer token is missing']) if (!redact(text).endsWith(text.slice(-10))) throw new Error('changed: ' + text);
});
row('group E: an id is left as it was', () => eq(redact('token: "two plain words"', { idKey: true }), 'token: "two plain words"'));

const SMALL = ['abcdefgh', 'ABCDEFGH', 'abcd==', 'Abcdefgh', 'abcd-efgh', 'abcdefghijk'];
const LETTERS = ['abcdefghijklm', 'ABCDEFGHIJKL==', 'Abcdefghijklmno'];
const MIXED = ['bEaReR', 'bAsIc'];
const GROUPS = {
  G: WORDS.flatMap((word) => ['', 'n_', '7', 'http_'].flatMap((before) => ['AUTH_TOKEN=', 'API_PASSWORD: '].flatMap((lead) => SMALL.flatMap((value) => ['', '; run', ' -H x'].map((end) => [lead + before + word + ' ' + value + end, value]))))),
  H: WORDS.flatMap((word) => ['n_', '7', 'http_'].flatMap((before) => LETTERS.map((value) => ['scheme=' + before + word + ' ' + value + ' end', value]))),
  I: MIXED.flatMap((word) => ['', 'n_', '7'].flatMap((before) => [MADE, RUN + '+' + MADE].map((value) => ['scheme=' + before + word + ' ' + value + ' end', value]))),
};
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
const left = (rule, group) => GROUPS[group].flatMap(([text, value], i) => (shows(rule(text), value) ? [i] : [])).join(' ');
const changed = (rule) => ORDINARY.flatMap(([lead, rest]) => (rule(lead + rest).endsWith(rest) ? [] : [rest])).join(' |');
row('group G: every row is hidden', () => eq(left(redact, 'G'), ''));
row('group G: ordinary text and the name of a next setting stay readable', () => {
  eq(changed(redact), '');
  eq(redact('AUTH_TOKEN_KIND=client_secret_basic\nready'), 'AUTH_TOKEN_KIND=' + REDACTED + '\nready');
});

const FIELDS = ['API_TOKEN', 'dbPassword', 'client_secret'];
const fields = (names, values, wrap) => names.flatMap((name) => QUOTES.flatMap((q) => [':', ': ', ' : ', '='].flatMap((sep) => values.map((value) => ['{' + q + name + q + sep + (wrap ? q + value + q : value) + ', ' + q + 'model' + q + ': 7}', value]))));
const nested = (value, times) => { let text = value; for (let i = 0; i < times; i++) text = JSON.stringify(text); return text; };
const JOBS = {
  J: [...fields(FIELDS, [...PHRASES, ...SMALL, MADE], true), ...fields(FIELDS, [...SMALL, MADE, WORDS[0] + ' ' + SMALL[0], MADE + ',' + SMALL[0]], false), ...fields(FIELDS.slice(1), ['73918264'], false)],
  J2: fields(FIELDS, WORDS.flatMap((word) => ['', 'n_'].flatMap((before) => SMALL.map((value) => before + word + ' ' + value))), true).map(([text, value]) => [text, value.split(' ')[1]]),
  K: ['zq9K,f3mQ2xW7', 'zq9K;f3mQ2x', 'zq9K(f3mQ)2xW7hT4', 'ab,cdefgh', '7;' + MADE, MADE + ',' + SMALL[0] + ';' + SMALL[1]].flatMap((value) => NAMED.map((lead) => ['set ' + lead + value + ' and more', value])),
  K2: ['Cookie: ', 'Set-Cookie: '].flatMap((lead) => ['a=7', 'sid=' + SMALL[0]].map((first) => [lead + first + '; HttpOnly; sid=' + MADE + '; theme=' + SMALL[0], MADE + ' ' + SMALL[0]])),
  L: ['\n', '\r\n'].flatMap((end) => QUOTES.flatMap((q) => NAMED.flatMap((lead) => [MADE + end + LET, 'ab' + end + PHRASES[0], PHRASES[0] + end + '  ' + LET + end + MADE + '==', MADE + end + MADE + '='].map((value) => ['set ' + lead + q + value + q + ' and more', value])))),
  M: [PHRASES[0], PHRASES[2], SMALL[0], MADE, 'zq9K" f3mQ2x'].flatMap((value) => FIELDS.flatMap((name) => [2, 3].map((times) => [nested({ [name]: value, model: 'seven' }, times), value]))),
  M2: WORDS.flatMap((word) => SMALL.flatMap((value) => [2, 3].map((times) => [nested({ API_TOKEN: word + ' ' + value, model: 'seven' }, times), value]))),
  N: WORDS.flatMap((word) => ['', 'n_'].flatMap((before) => ['AUTH_TOKEN=', 'API_PASSWORD: '].flatMap((lead) => ['abc=', 'user_name='].map((name) => [lead + before + word + ' ' + name + 'mnoprstu' + ' end', 'mnoprstu', name])))),
};
const DASH = ['x-api-key', 'X-Goog-Api-Key', 'API-KEY'];
const SCHEMED = WORDS.flatMap((word) => ['', 'n_'].flatMap((before) => SMALL.map((value) => [before + word + ' ' + value, value])));
JOBS.O = DASH.flatMap((name) => [
  ...[MADE, SMALL[1], SMALL[2], SMALL[4], MADE + ',' + SMALL[0]].flatMap((value) => ['set ' + name + ': ', 'run --' + name + '=', name + ' = ', '"' + name + '": ', "'" + name + "':"].map((lead) => [lead + value + ' and more', value])),
  ...[...PHRASES, ...SMALL].flatMap((value) => [...QUOTES.flatMap((q) => ['set ' + name + '=' + q + value + q + ' and more', '{' + q + name + q + ': ' + q + value + q + '}']), nested({ [name]: value }, 2), nested({ [name]: value }, 3)].map((text) => [text, value])),
  ...[MADE, SMALL[1]].map((value) => ['curl -H "' + name + ': ' + value + '" https://example.invalid', value]),
  ['run --' + name + '=' + SMALL[0] + ' and more', SMALL[0]],
]);
JOBS.O2 = DASH.flatMap((name) => SCHEMED.flatMap(([text, value]) => [name + ': ' + text, '{"' + name + '": "' + text + '"}'].map((whole) => [whole, value])));
const DASH_PLAIN = [
  'rotate the api-key first, then go on', 'the api-key is missing', 'api-key: required', 'API-Key: missing, see the page', '"x-api-key": none', 'api-key: bearer token is missing',
  'run coderabbit-api-key-check now', 'mcp__t3-code__api-key-check', "{'x-api-key': key, 'model': 'box seven'}", '{"x-api-key": "", "model": "box seven"}',
];
const WRAPS = ['"', "'", '\\"'];
JOBS.P = WORDS.flatMap((word) => ['', 'n_'].flatMap((before) => ['AUTH_TOKEN=', 'API_PASSWORD: '].flatMap((lead) => WRAPS.flatMap((q) => [MADE, SMALL[0]].map((value) => ['run ' + lead + before + word + ' ' + q + value + q + ' end', value])))));
const AFTER = [' "ready to go"', ' "--quiet-mode"', " 'mode=fast'", ' "ok"', ' "wasn\'t it"'].map((rest) => ['AUTH_TOKEN_KIND=client_secret_basic', rest]);
const seen = (rule, group) => JOBS[group].flatMap(([text, value], i) => (shows(rule(text), value) ? [i] : [])).join(' ');
row('group P: every row is hidden', () => eq(seen(redact, 'P'), ''));
row('group P: ordinary quoted text behind a row stays readable', () => { for (const [lead, rest] of AFTER) eq(redact(lead + rest), lead.split('=')[0] + '=' + REDACTED + rest); });
const NAMED_NEXT = 'AUTH_TOKEN=n_' + WORDS[0] + '\n"DB_PASSWORD": ';
row('group P: a quoted name on the next line stays, and its value is hidden', () => eq(redact(NAMED_NEXT + MADE), 'AUTH_TOKEN=' + REDACTED + '\n"DB_PASSWORD": ' + REDACTED));
row('group J: every row is hidden', () => eq(seen(redact, 'J') + seen(redact, 'J2'), ''));
row('group J: the text around a row stays readable', () => {
  eq(redact('{"API_TOKEN": "' + PHRASES[0] + '", "model": "box seven, left"}'), '{"API_TOKEN": "' + REDACTED + '", "model": "box seven, left"}');
  for (const text of ['{"input_tokens": 12345, "model": "box seven"}', '{"auth_token": null, "model": "box seven"}', '{"auth_token": "", "model": "box seven"}', 'the "token" is missing', '{"tokens": [12345, 23456], "model": 7}']) eq(redact(text), text);
});
row('group J: an id is left as it was', () => { for (const text of ['"token": two plain words', '"token": "two plain words"']) eq(redact(text, { idKey: true }), text); });

for (const group of ['K', 'K2', 'L', 'M', 'M2', 'N']) row('group ' + group + ': every row is hidden', () => eq(seen(redact, group), ''));
const named = (rule) => JOBS.N.flatMap(([text, , name], i) => (!/[ =]n_/.test(text) || rule(text).includes(' ' + name) ? [] : [i])).join(' ');
const mark = (text) => text.split(REDACTED).join('*');
row('group K: the text around a row stays readable', () => {
  for (const [text, want] of [
    ['set API_TOKEN=' + MADE + ', then run it', 'set API_TOKEN=*, then run it'],
    ['(API_TOKEN=' + MADE + ') and more', '(API_TOKEN=*) and more'],
    ['see API_TOKEN=' + MADE + '); the end', 'see API_TOKEN=*); the end'],
    ['API_TOKEN=' + MADE + ';HOSTNAME=seven', 'API_TOKEN=*;HOSTNAME=seven'],
    ['API_TOKEN=' + MADE + ',model:seven', 'API_TOKEN=*,model:seven'],
    ['{token:' + MADE + ',model:"seven"}', '{token:*,model:"seven"}'],
    ['Tokens: 12,345 of 20,000', 'Tokens: 12,345 of 20,000'],
    ['cookie: on; then go', 'cookie: on; then go'],
  ]) eq(mark(redact(text)), want);
});
row('group L: the text around a row stays readable', () => {
  eq(mark(redact('DB_PASSWORD="' + PHRASES[0] + '\n' + LET + '"\nHOSTNAME=seven')), 'DB_PASSWORD="*"\nHOSTNAME=seven');
  for (const rest of ['\nDIR="$HOME"', '\n\nthe next part reads "$HOME" too', '\nplease read "the page" now']) eq(mark(redact('DB_PASSWORD="' + PHRASES[0] + rest)), 'DB_PASSWORD="*' + rest);
});
row('group L and M: a row that opens inside another one is hidden', () => {
  for (const [text, value] of [
    ['API_TOKEN=\'' + PHRASES[0] + '\nthen run DB_PASSWORD="' + PHRASES[1] + '\' ' + PHRASES[2] + '"', PHRASES[2]],
    ['API_TOKEN=\\"' + PHRASES[0] + ' DB_PASSWORD=\'' + PHRASES[1] + '\\" ' + PHRASES[2] + '\'', PHRASES[2]],
    ['"API_TOKEN": \'' + SMALL[0] + ' DB_PASSWORD="' + PHRASES[1] + '\' ' + PHRASES[2] + '"', PHRASES[2]],
    ['API_TOKEN=\'' + SMALL[0] + ' DB_PASSWORD="' + PHRASES[1] + '" ' + PHRASES[2] + '\'', PHRASES[2]],
  ]) eq(shows(redact(text), value), undefined);
});
row('group M: the text around a row stays readable', () => {
  for (const times of [2, 3]) {
    eq(mark(redact(nested({ API_TOKEN: PHRASES[0], model: 'box seven, left' }, times))), nested({ API_TOKEN: '*', model: 'box seven, left' }, times));
    const plain = nested({ input_tokens: 12345, auth_token: '', model: 'box seven, left' }, times);
    eq(redact(plain), plain);
  }
});
row('group N: the name of a next setting stays readable', () => eq(named(redact), ''));
for (const group of ['O', 'O2']) row('group ' + group + ': every row is hidden', () => eq(seen(redact, group), ''));
row('group O: ordinary words and tool names stay readable', () => { for (const text of DASH_PLAIN) eq(redact(text), text); });
row('group O: the text around a row stays readable', () => {
  eq(mark(redact('{"x-api-key": "' + PHRASES[0] + '", "model": "box seven, left"}')), '{"x-api-key": "*", "model": "box seven, left"}');
  eq(mark(redact('curl -H "x-api-key: ' + MADE + '" https://example.invalid/page')), 'curl -H "x-api-key: *" https://example.invalid/page');
  eq(mark(redact('x-api-key=' + MADE + ',model:seven')), 'x-api-key=*,model:seven');
});

const TAILS = ['secret-key', 'token-value', 'Client-Secret-Key', 'DB_PASSWORD-2', 'api-key-2', 'APIKEY-old', 'cookie-value', 'credential-value', 'secret-access-key'];
const KEPT_ENDS = ['secret-id', 'token-name', 'api-key-id'];
const PHONY = ['0a1b2c3d-4e5f-6a7b', MADE];
JOBS.Q = [...TAILS.flatMap((name) => [
  ...[MADE, SMALL[1], SMALL[2], SMALL[4], MADE + ',' + SMALL[0]].flatMap((value) => ['set ' + name + ': ', 'run --' + name + '=', name + ' = ', '"' + name + '": ', name + ' => '].map((lead) => [lead + value + ' and more', value])),
  ...PHRASES.flatMap((value) => QUOTES.flatMap((q) => ['set ' + name + '=' + q + value + q + ' and more', '{' + q + name + q + ': ' + q + value + q + '}']).map((text) => [text, value])),
]), ...KEPT_ENDS.flatMap((name) => PHONY.flatMap((value) => [name + ': ' + value + ' end', name + '="' + value + '" end', name + ': ' + value + '.'].map((text) => [text, value])))];
JOBS.Q2 = TAILS.flatMap((name) => SCHEMED.flatMap(([text, value]) => [name + ': ' + text, '{"' + name + '": "' + text + '"}'].map((whole) => [whole, value])));
const TAIL_PLAIN = [
  'secret-sync: done', 'secret-scan: clean', 'run secret-scan=strict', 'gen-secrets-doc: updated the page',
  'secret-launch: started', 'block-token-shaped-web-query: denied the call', 'detect-token-in-output: nothing found', 'token-in-output: passed',
  'secret-output: passed', 'secrets-stub: ready', 'gh-two-token-stub: ready', 'succ-token-f1: passed',
  'token-nonempty: passed', 'token-count: 12345', 'token-budget: 50000', 'max-token-limit=8000', 'cookie-policy: strict',
  'token-type: bearer', '"token-type": "bearer"',
  'api-key-id: missing', 'secret-key: missing, see the page', 'tokens-per-second: 1200', 'the secret-key is missing',
];
const WIDE = ['tokens', 'API_TOKENS', 'secrets', 'api-keys'];
JOBS.R = [
  ...WIDE.flatMap((name) => [MADE, SMALL[1], SMALL[4]].flatMap((value) => ['{"' + name + '": ["' + value + '", "two"]}', name + " = ['abc', '" + value + "']", '{"' + name + '": [12, "' + value + '"]}', '"' + name + '": [ ' + value + ' ] end', nested({ [name]: [value] }, 2)].map((text) => [text, value]))),
  ...WIDE.map((name) => ['{"' + name + '": ["ab", "' + PHRASES[0] + '"]}', PHRASES[0]]),
  ...['token', 'api_key', 'password', "'client_secret'", '"API_TOKEN"'].flatMap((name) => [MADE, SMALL[1], SMALL[2]].flatMap((value) => [name + ' => ' + value + ' end', name + ' => "' + value + '" end', name + '=>' + value].map((text) => [text, value]))),
];
const WIDE_PLAIN = [
  '{"tokens": [12345, 23456], "model": 7}', '"tokens": []',
  'the step token => none', '"total_tokens" => 12345',
];
const TWICE = ['TOKEN=n_basic 7basic ', 'AUTH_TOKEN=n_Bearer n_basic ', 'scheme=n_basic 7Bearer '];
JOBS.S = TWICE.flatMap((lead) => [MADE, RUN].map((value) => [lead + value + ' end', value]));
const TWICE_PLAIN = ['the standardbearer communications team', 'scheme=n_basic 7basic setup'];
JOBS.T = ['x-api-key', 'API-KEY', 'secret-key'].flatMap((name) => ['AUTH_TOKEN=', 'API_PASSWORD: '].flatMap((lead) => QUOTES.flatMap((q) => ['zq9Kf3', SMALL[0]].map((value) => [lead + 'n_basic ' + name + '=' + q + value + q + ' end', value]))));
JOBS.U = WORDS.flatMap((word) => [': done', ' = 7', ':7'].map((rest) => ['AUTH_TOKEN=n_' + word + ' "' + MADE + '"' + rest, MADE]));
JOBS.V = WORDS.flatMap((word) => QUOTES.flatMap((q) => [['use ' + word + ' ' + q + MADE + q + ' now', MADE], ['scheme=n_' + word + ' ' + q + MADE + q + ' end', MADE], [nested({ h: word + ' ' + q + MADE + q }, 1), MADE]]));
const VOICED_PLAIN = ['the bearer "token" header', 'use basic "authentication" here', "basic 'configuration' of it", 'AUTH_TOKEN_KIND=client_secret_basic "OAUTH2_API_KEY_OF_THE_STATION": x'];
JOBS.W = ['token', 'API_TOKEN', 'authToken', 'reset_token'].flatMap((name) => ['{"' + name + '": 73918264}', '{"' + name + '": 73918264, "model": 7}'].map((text) => [text, '73918264']));
const COUNT_PLAIN = ['input_tokens', 'cache_read_input_tokens', 'max_tokens', 'usedTokens', 'tokens_mean', 'token_count'].map((name) => '{"' + name + '": 73918264, "model": 7}');
JOBS.X = ['x-api-key="AUTH_TOKEN": ', 'x-api-key="AUTH_TOKEN"=', "x-api-key='AUTH_TOKEN': ", 'secret-key: "DB_PASSWORD": ', 'token => "AUTH_TOKEN": ', 'secret-key="x-api-key": '].map((lead) => [lead + MADE + ' end', MADE]);
const DIGITS_FIRST = '73' + 'zq9K'.repeat(3);
JOBS.AA = ['API_TOKENS-old: ', 'api_tokens => ', 'usedTokens-2: '].flatMap((lead) => [lead + DIGITS_FIRST + ' end', lead + '"' + DIGITS_FIRST + '" end', lead + DIGITS_FIRST].map((text) => [text, DIGITS_FIRST]));
JOBS.AB = ['password => "abcd.' + MADE + '"', "password => 'abcd(" + MADE + "'", 'api_token => "abcd.' + MADE + '" end'].map((text) => [text, MADE]);
JOBS.AC = ['secret-key="' + MADE + '": unauthorized', "token-value: '" + MADE + "'=0", 'x-api-key="' + MADE + '": no', 'secret-key="' + PHRASES[0] + '": no'].map((text) => [text, text.includes(MADE) ? MADE : PHRASES[0]]);
for (const group of ['Q', 'Q2', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'AA', 'AB', 'AC']) row('group ' + group + ': every row is hidden', () => eq(seen(redact, group), ''));
row('group Y: the later lines of a quoted value stay hidden', () => { for (const tail of [' end', ', more', ']']) hides(redact('PASSWORD="abcd first\nzq9Ksecond words\nx-api-key="' + tail), 'zq9Ksecond'); });
TAIL_PLAIN.push('some-api-key-check: 3 findings');
const NOW_HIDDEN = [
  'api-key-rotation: weekly', 'secret-tool: lookup failed', 'run --succeed-token-file=/srv/station7/next.token', 'a cookie-backed: session',
  'password-manager: bitwarden-cli', 'token-expiry: 2026-12-31', 'secret-name: prod/db/main',
  '"required_secrets": ["token", "cookie"]', '"credentials": ["read", "write"]', 'tokens => tokens.length', 'readToken => readFile(path)',
];
row('a value that is no number and no listed word is hidden, whatever it looks like', () => { for (const text of NOW_HIDDEN) eq(redact(text).includes(REDACTED), true, text); });
const q = (v) => '"' + v + '"';
JOBS.Z = [
  ...['secret-key=' + q(MADE + 'Token') + ': no', 'token-value: ' + q(MADE + 'Secret') + '=0', 'token-value=' + q('API_TOKENS') + ': [' + q(MADE) + ']'].map((text) => [text, MADE]),
  ...['secret-key => token=>' + q(MADE) + ' end', 'api_key => token=>' + q(MADE), 'secret-key => \\"ab\'' + MADE + '\\" end', 'password =>\\"' + MADE + '\\" end', 'password => abcd.' + MADE + ' end', 'token => hunter(' + MADE + ')', 'secret-key => { a: ' + q(MADE) + ' }'].map((text) => [text, MADE]),
  ...['secrets', 'api_key'].flatMap((name) => ['{' + q(name) + ': ["a\\\\b", ' + q(MADE) + ']}', '{' + q(name) + ': ["a\\"b", ' + q(MADE) + ']}', name + ' = [[' + q(MADE) + ']]', name + ': [["first"], [' + q(MADE) + ']]', q(name) + ': ["first-one", "' + MADE, name + ' = [YWJjZA==, ' + q(MADE) + ']', name + ': [' + q(MADE + 'Bearer') + ']']).map((text) => [text, MADE]),
  ...['{"passwords": ["sunshine", "two"]}', 'password => sunshine', 'db_password => "sunshine" end'].map((text) => [text, 'sunshine']),
];
const DIGIT_CODE = '482913';
JOBS.AD = [
  ...['{"password_reset_tokens": ["' + DIGIT_CODE + '"]}', 'password_reset_tokens => ["' + DIGIT_CODE + '"]', 'password_reset_tokens => ' + DIGIT_CODE, 'reset_tokens => ["' + DIGIT_CODE + '"]'].map((text) => [text, DIGIT_CODE]),
  ...['zqKm'.repeat(4), 'zqkm'.repeat(3) + '=='].flatMap((value) => ['Basic', 'Bearer'].map((word) => ['use ' + word + ' "' + value + '" now', value])),
  ...['secret-key=', 'password => '].flatMap((lead) => ['', ' end', ', x', '; x', ')'].map((end) => [lead + MADE + '= ' + 'Kq9z'.repeat(4) + '=' + end, 'Kq9z'.repeat(4)])),
];
row('group AD: a code under a password name and a letters-only credential are hidden', () => eq(seen(redact, 'AD'), ''));
row('group AD: the field behind a padded password stays', () => {
  for (const lead of ['secret-key=', 'password => ', 'db-password: "x" secret-key => ']) {
    const out = redact(lead + MADE + '= status=ready');
    hides(out, MADE);
    eq(out.includes('status=ready'), true, out);
  }
});
row('group Z: everything behind the sign is hidden', () => eq(seen(redact, 'Z'), ''));
row('group Z: the whole text is as expected', () => {
  for (const [text, want] of [
    ['send secret-key => token=>' + q(MADE) + ' end', 'send secret-key => *"*" end'],
    ['{"passwords": ["sunshine", ' + q(MADE) + '], "model": 7}', '{"passwords": ["*", "*"], "model": 7}'],
    ['{"secret-key": ' + q(MADE) + ', "model": "box seven"}', '{"secret-key": "*", "model": "box seven"}'],
    ['api_key => ' + q(MADE) + ' end', 'api_key => "*" end'],
    ['tokens => [12345, ' + q(MADE) + ']', 'tokens => [12345, "*"]'],
    ['secret-key => Bearer ' + MADE + ' end', 'secret-key => * end'],
  ]) eq(mark(redact(text)), want);
});
row('group Q: ordinary text stays readable',() => { for (const text of TAIL_PLAIN) eq(redact(text), text); });
row('group R: ordinary text stays readable', () => { for (const text of WIDE_PLAIN) eq(redact(text), text); });
row('group S: ordinary text stays readable', () => { for (const text of TWICE_PLAIN) eq(redact(text), text); });
row('group V: ordinary text stays readable', () => { for (const text of VOICED_PLAIN.slice(0, 3)) eq(redact(text), text); });
row('group V, second part: a quoted name stays', () => { if (!redact(VOICED_PLAIN[3]).endsWith('"OAUTH2_API_KEY_OF_THE_STATION": x')) throw new Error(redact(VOICED_PLAIN[3])); });
row('group AA: ordinary text stays readable', () => { for (const text of ['API_TOKENS-old: 12345 end', 'max_tokens => 4096', 'usedTokens-2: 12345, then more', '{"tokens": 12345}']) eq(redact(text), text); });
row('group W: ordinary text stays readable', () => { for (const text of COUNT_PLAIN) eq(redact(text), text); });

row('keys row 1', () => hides(redact('mcp__x__' + KEY), KEY));
row('a long app token is hidden whole', () => { for (const lead of ['sent ', 'n_', '7']) eq(redact(lead + APP + ' end'), lead + REDACTED + ' end'); });
row('control: an old app token is hidden', () => eq(redact('sent ' + OLD_APP + ' end'), 'sent ' + REDACTED + ' end'));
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
  'the ghs_ prefix of an app in a sentence',
  'ghs_installation_notes.for-every-worker',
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
  row('page redactor: a long app token is hidden whole', () => { for (const lead of ['sent ', 'n_', '7']) eq(page.redact(lead + APP + ' end'), lead + '[key] end'); });
  for (const kind of ['p', 'o', 'u', 's', 'r']) row('page redactor: a gh' + kind + '_ token is hidden', () => eq(page.redact('sent gh' + kind + OLD_APP.slice(3) + ' end'), 'sent [key] end'));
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
  for (const group of ['G', 'H', 'I']) row('page redactor, group ' + group + ': every row is hidden', () => eq(left(page.redact, group), ''));
  row('page redactor, groups G to I: ordinary text and the name of a next setting stay readable', () => {
    eq(changed(page.redact), '');
    for (const text of [...WORDY, 'AUTH_TOKEN_KIND=client_secret_basic\nready']) eq(page.redact(text), text);
  });
  row('page redactor, group P: every row is hidden', () => eq(seen(page.redact, 'P'), ''));
  row('page redactor, group P: ordinary quoted text behind a row stays readable', () => { for (const [lead, rest] of AFTER) if (!page.redact(lead + rest).endsWith(rest)) throw new Error('changed: ' + rest); });
  row('page redactor, group P: a quoted name on the next line stays', () => eq(page.redact(NAMED_NEXT + MADE), NAMED_NEXT + MADE));
  row('page redactor, group J: every row is hidden', () => eq(seen(page.redact, 'J2'), ''));
  for (const group of ['M2', 'N', 'O2']) row('page redactor, group ' + group + ': every row is hidden', () => eq(seen(page.redact, group), ''));
  row('page redactor, group N: the name of a next setting stays readable', () => eq(named(page.redact), ''));
  row('page redactor, group J and N: a row behind another one stays hidden', () => {
    for (const text of ['{"API_TOKEN": "n_' + WORDS[0] + ' 7' + WORDS[1] + ' ' + MADE + '"}', 'AUTH_TOKEN=n_' + WORDS[1] + ' user_name=n_' + MIXED[0] + ' ' + MADE]) eq(shows(page.redact(text), MADE), undefined);
  });
  row('page redactor, group J: ordinary text stays readable', () => { for (const text of ['{"auth_token": "bearer token is missing", "model": 7}', '{"input_tokens": 12345, "model": "box seven"}']) eq(page.redact(text), text); });
  row('page redactor, group O: ordinary words and tool names stay readable', () => { for (const text of DASH_PLAIN) eq(page.redact(text), text); });
  for (const group of ['Q2', 'S', 'U', 'V']) row('page redactor, group ' + group + ': every row is hidden', () => eq(seen(page.redact, group), ''));
  row('page redactor, group Q: ordinary text stays readable', () => { for (const text of TAIL_PLAIN) eq(page.redact(text), text); });
  row('page redactor, group R: ordinary text stays readable', () => { for (const text of WIDE_PLAIN) eq(page.redact(text), text); });
  row('page redactor, group S: ordinary text stays readable', () => { for (const text of TWICE_PLAIN) eq(page.redact(text), text); });
  row('page redactor, group V: ordinary text stays readable', () => { for (const text of VOICED_PLAIN.slice(0, 3)) eq(page.redact(text), text); });
  for (const text of PLAIN) row('page redactor control: stays readable: ' + text, () => eq(page.redact(text), text));

  console.log(fails ? fails + ' failure(s)' : 'all rows passed');
  process.exit(fails ? 1 : 0);
})().catch((e) => { console.log('FAIL - page redactor: ' + e.message); process.exit(1); });
NODE
