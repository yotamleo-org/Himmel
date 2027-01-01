#!/usr/bin/env bash
# Promise: a live provider probe cannot spend past five cents a run, forward an unbounded request or refund an unknown charge.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
[ "$(uname -s)" = Linux ] || { echo "SKIP - the probe needs Linux network namespaces"; exit 0; }
WORK="$(mktemp -d -t llm-health-test.XXXXXX)" || exit 1
trap 'rm -rf "$WORK"' EXIT
cat >"$WORK/budget.test.mjs" <<'EOF'
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmdirSync, symlinkSync, writeFileSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const REPO = process.env.REPO;
const WORK = process.env.WORK;
const SUT = join(REPO, 'scripts/verify/llm-health-budget.mjs');
const B = await import(pathToFileURL(SUT));
const HEAD = 'a'.repeat(40);
const KEY = 'sk-ant-dummy-not-a-real-key-0000';
const NOW = Date.parse('2026-12-13T12:00:00Z');
const DAY = 86_400_000;
const ALL = ['openrouter', 'anthropic', 'openai', 'gemini'];
const MODEL = 'claude-haiku-5-5';
const scratch = () => mkdtempSync(join(WORK, 'case-'));
const budgetDir = () => { const d = join(scratch(), 'budget'); B.init(d, NOW); return d; };
const reserved = (providers = ALL, run = 'run-1') => { const d = budgetDir(); B.reserve(d, { run, head: HEAD, providers }, NOW); return d; };
const claim = (d, provider, micro, extra = {}) => B.claim(d, { run: 'run-1', head: HEAD, provider, job: 'job-1', micro, maxOutput: 64, ...extra }, NOW);
const refused = (fn, why) => assert.throws(fn, (e) => e instanceof B.BudgetRefusal && why.test(e.message));
const ledger = (d) => JSON.parse(readFileSync(join(d, 'ledger.json'), 'utf8'));

test('accounting that is missing, corrupt, linked, loose or rolled back is refused', () => {
  refused(() => B.reserve(join(scratch(), 'nothing'), { run: 'r', head: HEAD, providers: ALL }, NOW), /missing/);
  const corrupt = budgetDir();
  writeFileSync(join(corrupt, 'ledger.json'), '{');
  refused(() => B.reserve(corrupt, { run: 'r', head: HEAD, providers: ALL }, NOW), /corrupt/);
  const linked = budgetDir();
  renameSync(join(linked, 'ledger.json'), join(linked, 'real.json'));
  symlinkSync(join(linked, 'real.json'), join(linked, 'ledger.json'));
  refused(() => B.reserve(linked, { run: 'r', head: HEAD, providers: ALL }, NOW), /linked/);
  const dirLink = join(scratch(), 'link');
  symlinkSync(budgetDir(), dirLink);
  refused(() => B.reserve(dirLink, { run: 'r', head: HEAD, providers: ALL }, NOW), /linked/);
  const loose = budgetDir();
  chmodSync(join(loose, 'ledger.json'), 0o644);
  refused(() => B.reserve(loose, { run: 'r', head: HEAD, providers: ALL }, NOW), /private/);
  const rolled = budgetDir();
  const before = readFileSync(join(rolled, 'ledger.json'));
  B.reserve(rolled, { run: 'r', head: HEAD, providers: ALL }, NOW);
  writeFileSync(join(rolled, 'ledger.json'), before);
  refused(() => B.reserve(rolled, { run: 'r2', head: HEAD, providers: ALL }, NOW), /stale/);
  const future = reserved();
  refused(() => B.close(future, { run: 'run-1' }, NOW - 3_600_000), /stale/);
  refused(() => B.init(future, NOW), /already exists/);
});

test('a commit interrupted between the ledger and its sequence mark is completed; rollback is still refused', () => {
  const interrupted = () => {
    const d = reserved();
    const before = readFileSync(join(d, 'ledger.json'));
    const block = join(d, `initialized.${process.pid}.tmp`);
    mkdirSync(block);
    assert.throws(() => claim(d, 'anthropic', 100), /EEXIST/);
    rmdirSync(block);
    return { d, before };
  };
  const cli = (d) => spawnSync(process.execPath, [SUT, 'status'], { encoding: 'utf8',
    env: { PATH: process.env.PATH, HIMMEL_PROBE_BUDGET_DIR: d, HIMMEL_PROBE_NOW: String(NOW) } });

  const { d } = interrupted();
  const status = cli(d);
  assert.equal(status.status, 0, status.stderr);
  assert.equal(JSON.parse(status.stdout).runs['run-1'].lines.anthropic.claims['job-1'].status, 'sent');
  assert.equal(readFileSync(join(d, 'initialized'), 'utf8'), `${ledger(d).seq}\n`);
  assert.equal(existsSync(join(d, 'commit.pending')), false);

  const closing = interrupted().d;
  B.close(closing, { run: 'run-1' }, NOW);
  assert.equal(ledger(closing).runs['run-1'].lines.anthropic.claims['job-1'].status, 'unknown');

  const rolled = interrupted();
  writeFileSync(join(rolled.d, 'ledger.json'), rolled.before);
  writeFileSync(join(rolled.d, 'initialized'), `${JSON.parse(rolled.before).seq + 1}\n`);
  refused(() => B.close(rolled.d, { run: 'run-1' }, NOW), /stale/);

  const edited = interrupted().d;
  writeFileSync(join(edited, 'ledger.json'), `${JSON.stringify({ ...ledger(edited), runs: {} })}\n`);
  refused(() => B.close(edited, { run: 'run-1' }, NOW), /stale/);
});

const sent = () => {
  const d = reserved();
  const probe = B.openProbe({ HIMMEL_PROBE_RUN: 'run-1', HIMMEL_PROBE_HEAD: HEAD, HIMMEL_PROBE_BUDGET_DIR: d, HIMMEL_PROBE_NOW: String(NOW) },
    { provider: 'anthropic', model: MODEL, upstream: 'http://127.0.0.1:1', key: KEY });
  probe.claim('job-1', 100, 64);
  return { d, probe, claimStatus: () => ledger(d).runs['run-1'].lines.anthropic.claims['job-1'].status };
};

test('a rejected settlement writes no receipt, and a failed receipt never relabels a settled claim', (t) => {
  let printed = '';
  t.mock.method(process.stderr, 'write', (chunk) => { printed += chunk; return true; });
  const shared = sent();
  chmodSync(shared.d, 0o755);
  assert.equal(shared.probe.settle('job-1', 1), false);
  assert.equal(existsSync(join(shared.d, 'receipts.jsonl')), false);
  assert.equal(shared.claimStatus(), 'sent');
  assert.match(printed, /"status":"unknown"/);
  printed = '';
  const blocked = sent();
  mkdirSync(join(blocked.d, 'receipts.jsonl'));
  assert.equal(blocked.probe.settle('job-1', 1), false);
  assert.equal(blocked.claimStatus(), 'settled');
  assert.match(printed, /"status":"settled"/);
});

test('init waits for the accounting lock, so a second initializer cannot replace a live ledger', () => {
  const d = join(scratch(), 'budget');
  mkdirSync(join(d, 'lock'), { recursive: true, mode: 0o700 });
  chmodSync(d, 0o700);
  writeFileSync(join(d, 'lock.pid'), `${process.pid}\n`);
  refused(() => B.init(d, NOW), /locked/);
  assert.equal(existsSync(join(d, 'ledger.json')), false);
});

test('one shared five-cent ceiling with no pooling between providers', () => {
  refused(() => B.reserve(budgetDir(), { run: 'r', head: HEAD, providers: ALL, limit: 50001 }, NOW), /limit/);
  refused(() => B.reserve(budgetDir(), { run: 'r', head: HEAD, providers: ALL, limit: 49999 }, NOW), /exceed the limit/);
  refused(() => B.reserve(budgetDir(), { run: 'r', head: 'abc', providers: ALL }, NOW), /40-hex/);
  const d = reserved();
  assert.equal(B.rollingMicro(ledger(d), NOW), 50000);
  refused(() => claim(d, 'openai', 2501), /over budget/);
  refused(() => claim(d, 'anthropic', 100, { maxOutput: 65 }), /capped at 64/);
  refused(() => claim(d, 'openrouter', 100, { maxOutput: 193 }), /capped at 192/);
  refused(() => claim(d, 'anthropic', 100, { head: 'b'.repeat(40) }), /head/);
  refused(() => claim(d, 'anthropic', 100.5), /unsupported/);
  claim(d, 'openrouter', 20000);
  refused(() => claim(d, 'openrouter', 5001, { job: 'job-2' }), /over budget/);
  claim(d, 'openrouter', 5000, { job: 'job-2' });
  refused(() => claim(d, 'openrouter', 1, { job: 'job-3' }), /no send left/);
  claim(d, 'anthropic', 100);
  refused(() => claim(d, 'anthropic', 1, { job: 'job-2' }), /no send left/);
});

test('one run per grant; concurrent and interrupted reruns are refused', () => {
  const d = reserved();
  refused(() => B.reserve(d, { run: 'run-2', head: HEAD, providers: ['openai'] }, NOW), /still open/);
  claim(d, 'anthropic', 900);
  B.close(d, { run: 'run-1' }, NOW);
  refused(() => B.reserve(d, { run: 'run-1', head: HEAD, providers: ['openai'] }, NOW), /already used/);
  refused(() => claim(d, 'openai', 10), /closed/);
  assert.equal(ledger(d).runs['run-1'].lines.anthropic.claims['job-1'].status, 'unknown');
});

test('an unknown charge is never refunded; verified settlement refunds; the 24-hour ceiling is ten cents', () => {
  const d = reserved();
  claim(d, 'anthropic', 900);
  B.settle(d, { run: 'run-1', provider: 'anthropic', job: 'job-1', actual: null }, NOW);
  refused(() => B.settle(d, { run: 'run-1', provider: 'anthropic', job: 'job-1', actual: 1 }, NOW), /no open claim/);
  B.close(d, { run: 'run-1' }, NOW);
  assert.equal(B.rollingMicro(ledger(d), NOW), 20000);
  assert.equal(B.rollingMicro(ledger(d), NOW + 30 * DAY), 20000);

  const two = reserved();
  B.close(two, { run: 'run-1' }, NOW);
  assert.equal(B.rollingMicro(ledger(two), NOW), 0);
  for (const run of ['a', 'b']) {
    B.reserve(two, { run, head: HEAD, providers: ALL }, NOW);
    for (const p of ALL) B.claim(two, { run, head: HEAD, provider: p, job: `${run}-${p}`, micro: B.LINES[p].alloc, maxOutput: 64 }, NOW);
    B.close(two, { run }, NOW);
  }
  refused(() => B.reserve(two, { run: 'c', head: HEAD, providers: ['openai'] }, NOW + 2 * DAY), /24-hour ceiling/);

  const paid = reserved(['openai']);
  claim(paid, 'openai', 900);
  B.settle(paid, { run: 'run-1', provider: 'openai', job: 'job-1', actual: 100 }, NOW);
  B.close(paid, { run: 'run-1' }, NOW);
  assert.equal(B.rollingMicro(ledger(paid), NOW), 100);
  assert.equal(B.rollingMicro(ledger(paid), NOW + 2 * DAY), 0);

  const over = reserved(['openai']);
  claim(over, 'openai', 900);
  B.settle(over, { run: 'run-1', provider: 'openai', job: 'job-1', actual: 901 }, NOW);
  B.close(over, { run: 'run-1' }, NOW);
  refused(() => B.reserve(over, { run: 'next', head: HEAD, providers: ['openai'] }, NOW), /exceeded its claim/);
});

test('bounds round up and refuse unknown or stale prices', () => {
  assert.equal(B.boundMicro({ provider: 'anthropic', model: MODEL, bytes: 0, maxOutput: 1, now: NOW }), 206);
  assert.equal(B.boundMicro({ provider: 'openrouter', model: 'anthropic/claude-haiku-5.5', bytes: 0, maxOutput: 1, now: NOW }), 217);
  refused(() => B.priceFor('anthropic', 'claude-nope', NOW), /unknown price/);
  refused(() => B.priceFor('anthropic', MODEL, NOW + 40 * DAY), /stale price/);
  refused(() => B.priceFor('openai', 'gpt-5-nano', NOW + 40 * DAY), /stale price/);
});

test('an upstream override needs loopback and a dummy key; a real call takes no ambient override', () => {
  refused(() => B.probeMode({}, 'http://example.com:80', KEY), /loopback/);
  refused(() => B.probeMode({}, 'http://127.0.0.1:1', 'sk-ant-api03-real'), /dummy/);
  for (const name of ['HIMMEL_PROBE_BUDGET_DIR', 'HIMMEL_PROBE_NOW', 'NODE_EXTRA_CA_CERTS']) {
    refused(() => B.probeMode({ [name]: '1' }, '', 'sk-ant-api03-real'), /ambient override/);
  }
  assert.equal(B.probeMode({}, '', 'sk-ant-api03-real').dir, B.defaultDir());
});

test('the command line reserves once when two processes race', async () => {
  const d = budgetDir();
  const run = (id) => new Promise((done) => spawn(process.execPath, [SUT, 'reserve', '--run', id, '--head', HEAD, '--providers', 'openai'],
    { env: { PATH: process.env.PATH, HIMMEL_PROBE_BUDGET_DIR: d, HIMMEL_PROBE_NOW: String(NOW) } }).on('close', done));
  const codes = await Promise.all([run('x'), run('y'), run('x')]);
  assert.deepEqual(codes.sort(), [0, 2, 2]);
});

function sse({ model = MODEL, usage = { input_tokens: 100, output_tokens: 2 }, stop = true } = {}) {
  const ev = (type, o) => `event: ${type}\ndata: ${JSON.stringify({ type, ...o })}\n\n`;
  return ev('message_start', { message: { id: 'msg_1', type: 'message', role: 'assistant', model, content: [], stop_reason: null, usage } })
    + ev('content_block_start', { index: 0, content_block: { type: 'text', text: '' } })
    + ev('content_block_delta', { index: 0, delta: { type: 'text_delta', text: 'ok' } })
    + ev('content_block_stop', { index: 0 })
    + ev('message_delta', { delta: { stop_reason: 'end_turn' }, usage: { output_tokens: usage?.output_tokens ?? 0 } })
    + (stop ? ev('message_stop', {}) : '');
}
const ok = () => [200, sse(), { 'content-type': 'text/event-stream', 'request-id': 'req_1' }];

async function stubUpstream(responder = ok) {
  const hits = [];
  const server = createServer((req, res) => {
    let raw = '';
    req.on('data', (c) => { raw += c; });
    req.on('end', () => {
      hits.push({ url: req.url, headers: req.headers, body: JSON.parse(raw) });
      const [status, body, headers] = responder(req, res);
      if (status === 0) return res.socket.destroy();
      if (status < 0) return undefined;
      res.writeHead(status, headers);
      return res.end(body);
    });
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  return { server, hits, url: `http://127.0.0.1:${server.address().port}`, stop: () => { server.closeAllConnections(); server.close(); } };
}

const send = (port, body, { key = 'cap', path = '/v1/messages?beta=true' } = {}) => new Promise((done, fail) => {
  const req = request({ host: '127.0.0.1', port, path, method: 'POST', agent: false,
    headers: { 'x-api-key': key, 'anthropic-beta': 'context-1m-2025-08-07,effort-2025-11-24' } }, (res) => {
    let text = '';
    res.on('data', (c) => { text += c; });
    res.on('end', () => done({ status: res.statusCode, text, headers: res.headers }));
  });
  req.on('error', fail);
  req.end(typeof body === 'string' ? body : JSON.stringify(body));
});
const message = (extra = {}) => ({ model: MODEL, max_tokens: 64, messages: [{ role: 'user', content: 'say ok' }], stream: true, ...extra });

async function withRelay(responder, fn, { provider = 'anthropic', model = MODEL } = {}) {
  const up = await stubUpstream(responder);
  const d = reserved([provider]);
  const probe = B.openProbe({ HIMMEL_PROBE_RUN: 'run-1', HIMMEL_PROBE_HEAD: HEAD, HIMMEL_PROBE_BUDGET_DIR: d, HIMMEL_PROBE_NOW: String(NOW) },
    { provider, model, upstream: up.url, key: KEY });
  const abort = new AbortController();
  const relay = B.createRelay({ probe, key: KEY, capability: 'cap', job: 'job-1', upstream: up.url, signal: abort.signal });
  await new Promise((r) => relay.server.listen(0, '127.0.0.1', r));
  const claims = () => ledger(d).runs['run-1'].lines[provider].claims;
  try { await fn({ port: relay.server.address().port, up, claims, state: relay.state, abort, dir: d }); } finally {
    relay.server.closeAllConnections();
    relay.server.close();
    up.stop();
  }
}

test('relay: one verified send is claimed, forwarded with the key, settled and receipted', () => withRelay(ok, async (r) => {
  const res = await send(r.port, message());
  assert.equal(res.status, 200, res.text);
  assert.equal(r.up.hits[0].headers['x-api-key'], KEY);
  assert.equal(r.up.hits[0].headers['anthropic-beta'], 'effort-2025-11-24');
  assert.deepEqual(r.up.hits[0].body.thinking, { type: 'disabled' });
  assert.equal(r.claims()['job-1'].status, 'settled');
  assert.equal(r.claims()['job-1'].actual, 11);
  const receipt = JSON.parse(readFileSync(join(r.dir, 'receipts.jsonl'), 'utf8'));
  assert.equal(receipt.request_id, 'req_1');
  assert.equal(receipt.status, 'settled');
  assert.doesNotMatch(JSON.stringify(receipt), new RegExp(KEY));
  const second = await send(r.port, message());
  assert.equal(second.status, 400);
  assert.equal(r.up.hits.length, 1);
}));

test('relay: an explicit disabled thinking field is forwarded as sent', () => withRelay(ok, async (r) => {
  assert.equal((await send(r.port, message({ thinking: { type: 'disabled' } }))).status, 200);
  assert.deepEqual(r.up.hits[0].body.thinking, { type: 'disabled' });
}));

test('relay: refused before forwarding, nothing claimed', () => withRelay(ok, async (r) => {
  const bad = [
    message({ max_tokens: 65 }),
    message({ model: 'claude-opus-5-5' }),
    message({ thinking: { type: 'enabled', budget_tokens: 1024 } }),
    message({ speed: 'fast' }),
    message({ '': 1 }),
    message({ tools: [{ name: 'Bash', input_schema: {} }] }),
    message({ tools: [{ type: 'web_search_20260209', name: 'web_search' }] }),
    message({ messages: [{ role: 'user', content: [{ type: 'image', source: {} }] }] }),
    message({ system: 'x'.repeat(150_000) }),
    message({ system: 'x'.repeat(250_000) }),
    'not json',
  ];
  for (const body of bad) assert.equal((await send(r.port, body)).status, 400);
  assert.equal((await send(r.port, message(), { key: 'other' })).status, 401);
  assert.equal((await send(r.port, message(), { path: '/v1/messages/count_tokens' })).status, 404);
  assert.equal(r.up.hits.length, 0);
  assert.deepEqual(r.claims(), {});
  assert.ok(r.state.refusals.some((m) => /over budget/.test(m)));
}));

const reply = (status, body, headers = { 'content-type': 'application/json' }) => () => [status, body, headers];
const failure = (type, msg) => JSON.stringify({ type: 'error', error: { type, message: msg } });
const event = (o) => () => [200, sse(o), { 'content-type': 'text/event-stream', 'request-id': 'req_1' }];
for (const [name, responder, status] of [
  ['401', reply(401, failure('authentication_error', 'invalid x-api-key')), 401],
  ['403', reply(403, failure('permission_error', 'forbidden')), 403],
  ['429 rate limit', reply(429, failure('rate_limit_error', 'slow down')), 429],
  ['credit exhaustion', reply(400, failure('invalid_request_error', 'Your credit balance is too low')), 400],
  ['5xx', reply(529, failure('overloaded_error', 'busy')), 529],
  ['connection loss', reply(0, ''), 400],
  ['redirect', reply(302, '', { location: 'http://127.0.0.1:1/elsewhere' }), 400],
  ['malformed success', reply(200, 'not json'), 400],
  ['truncated stream', event({ stop: false }), 400],
  ['missing usage', event({ usage: {} }), 400],
  ['wrong model', event({ model: 'claude-sonnet-5-5' }), 400],
  ['output over the cap', event({ usage: { input_tokens: 5, output_tokens: 65 } }), 400],
  ['no request id', () => [200, sse(), { 'content-type': 'text/event-stream' }], 400],
]) {
  test(`relay: ${name} retains the reservation as unknown and sends once`, () => withRelay(responder, async (r) => {
    const res = await send(r.port, message());
    assert.equal(res.status, status, res.text);
    assert.equal(r.claims()['job-1'].status, 'unknown');
    assert.equal(r.state.results[0].ok, false);
    assert.equal(r.up.hits.length, 1);
    assert.equal((await send(r.port, message())).status, 400);
    assert.equal(r.up.hits.length, 1);
  }));
}

test('relay: a timeout retains the reservation', () => withRelay(() => [-1], async (r) => {
  setTimeout(() => r.abort.abort(), 200);
  const res = await send(r.port, message());
  assert.match(res.text, /no response/);
  assert.equal(r.claims()['job-1'].status, 'unknown');
}));

test('relay: openrouter pins the upstream, allows two sends of Read and 192 tokens', () => withRelay(
  () => [200, sse({ model: 'anthropic/claude-haiku-5.5' }), { 'content-type': 'text/event-stream' }], async (r) => {
    const body = message({ model: 'anthropic/claude-haiku-5.5', max_tokens: 192, tools: [{ name: 'Read', input_schema: {} }], provider: undefined });
    assert.equal((await send(r.port, body)).status, 200);
    assert.equal((await send(r.port, body)).status, 200);
    assert.equal((await send(r.port, body)).status, 400);
    assert.equal(r.up.hits.length, 2);
    assert.equal(r.up.hits[0].url, '/api/v1/messages');
    assert.equal(r.up.hits[0].headers.authorization, `Bearer ${KEY}`);
    assert.deepEqual(r.up.hits[0].body.provider, { order: ['Anthropic'], allow_fallbacks: false });
  }, { provider: 'openrouter', model: 'anthropic/claude-haiku-5.5' }));

const netns = spawnSync('unshare', ['--user', '--map-current-user', '--keep-caps', '--net', '--', 'ip', 'link', 'set', 'lo', 'up']).status === 0;
const realClaude = netns && spawnSync('claude', ['--version']).status === 0;

const STUB = `#!/usr/bin/env node
const fs = require('node:fs');
const prompt = fs.readFileSync(0, 'utf8');
if (prompt !== 'Reply with exactly ok') { console.error('stub: unexpected prompt ' + JSON.stringify(prompt)); process.exit(9); }
fs.writeFileSync(SEEN, JSON.stringify({ key: process.env.ANTHROPIC_API_KEY, base: process.env.ANTHROPIC_BASE_URL, args: process.argv.slice(2), names: Object.keys(process.env) }));
(async () => {
  let direct = 'reached';
  try { await fetch(UPSTREAM + '/direct', { method: 'POST', body: '{}', signal: AbortSignal.timeout(2000) }); } catch { direct = 'blocked'; }
  const res = await fetch(process.env.ANTHROPIC_BASE_URL + '/v1/messages?beta=true', { method: 'POST', headers: { 'x-api-key': process.env.ANTHROPIC_API_KEY },
    body: JSON.stringify({ model: 'claude-haiku-5-5', max_tokens: 64, messages: [{ role: 'user', content: 'say ok' }], stream: true }) });
  const text = await res.text();
  if (res.status !== 200) {
    console.log(JSON.stringify({ type: 'result', is_error: true, total_cost_usd: 0, result: 'API Error: ' + res.status + ' ' + JSON.parse(text).error.message }));
    process.exit(1);
  }
  console.log(JSON.stringify({ type: 'result', is_error: false, total_cost_usd: 0.000011, result: 'direct=' + direct }));
})();
`;

async function launcher({ responder = ok, extra = {}, args, stub = true, reserve = true } = {}) {
  const dir = scratch();
  const up = await stubUpstream(responder);
  const now = Math.floor(Date.now() / 1000);
  const state = join(dir, 'ledger.json');
  const config = join(dir, 'config.json');
  const snapshot = join(dir, 'snapshot.json');
  writeFileSync(config, JSON.stringify({ version: 1, ledger_path: state, accounts: {
    A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00', key_id: 'key-a', reset_at: '2099-01-01T00:00:00Z' } } }));
  writeFileSync(snapshot, JSON.stringify({ version: 1, accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', grant_usd: '2.00',
    remaining_usd: '2.00', reconciled_spent_usd: '0', starts_at: now - 1000, expires_at: now + 3600, observed_at: now,
    source: 'operator-console-snapshot', exclusive_org: true, discrepancy: false } } }));
  writeFileSync(join(dir, 'ps'), '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  writeFileSync(join(dir, 'cache.json'), JSON.stringify({ five_hour: { utilization: 100 }, seven_day: { utilization: 100 } }));
  const seen = join(dir, 'seen.json');
  const budget = join(dir, 'budget');
  B.init(budget, NOW);
  if (reserve) B.reserve(budget, { run: 'run-1', head: HEAD, providers: ['anthropic'] }, NOW);
  const env = { PATH: process.env.PATH, HOME: dir, TMPDIR: dir,
    HIMMEL_API_CREDIT_CONFIG: config, HIMMEL_API_CREDIT_SNAPSHOT: snapshot, HIMMEL_API_CREDIT_STATE: state,
    HIMMEL_API_LANE: 'on', HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_KEY_ID: 'key-a', ANTHROPIC_API_KEY: KEY, HIMMEL_API_JOB_ID: 'job-1',
    HIMMEL_API_KIND: 'probe', HIMMEL_PROBE_RUN: 'run-1', HIMMEL_PROBE_HEAD: HEAD, HIMMEL_PROBE_BUDGET_DIR: budget,
    HIMMEL_PROBE_NOW: String(NOW), HIMMEL_PROBE_UPSTREAM: up.url, HIMMEL_API_CALL_TIMEOUT_S: '30',
    HIMMEL_FLEET_CAP: '4', HIMMEL_POLICY_FOLLOWS_HOME: '1', HIMMEL_FLEET_SLOTS: join(dir, 'slots'), FLEET_PS_CMD: join(dir, 'ps'), FLEET_PROC: dir,
    CADENCE_USAGE_LEDGER: join(dir, 'bank-ledger'), CADENCE_USAGE_SKIP_REFRESH: '1', CADENCE_USAGE_CACHE: join(dir, 'cache.json'),
    HIMMEL_API_ALERT_DIR: join(dir, 'alerts'), HIMMEL_API_ALERT_CMD: '/bin/false', ...extra };
  if (stub) {
    const path = join(dir, 'claude-stub');
    writeFileSync(path, STUB.replaceAll('SEEN', JSON.stringify(seen)).replaceAll('UPSTREAM', JSON.stringify(up.url)), { mode: 0o700 });
    env.HIMMEL_API_CLAUDE_BIN = path;
  }
  const argv = args ?? ['-p', '--model', 'haiku', '--permission-mode', 'dontAsk', '--max-budget-usd', '0.020', '--output-format', 'json'];
  const out = await new Promise((done) => {
    const child = spawn('bash', [join(REPO, 'scripts/api-lane/claude-api.sh'), ...argv], { env, cwd: REPO });
    let stdout = '', stderr = '';
    child.stdout.on('data', (c) => { stdout += c; });
    child.stderr.on('data', (c) => { stderr += c; });
    child.on('close', (code) => done({ code, stdout, stderr }));
    child.stdin.end('Reply with exactly ok');
  });
  up.stop();
  const job = () => JSON.parse(readFileSync(state, 'utf8')).accounts.A.jobs['job-1'];
  return { ...out, up, job, claims: () => ledger(budget).runs['run-1'].lines.anthropic.claims, seen: () => JSON.parse(readFileSync(seen, 'utf8')), state };
}

test('launcher: without a namespace the live leg is refused before spend', { skip: netns }, async () => {
  const r = await launcher();
  assert.equal(r.code, 2, r.stderr);
  assert.match(r.stderr, /namespace/);
  assert.equal(r.up.hits.length, 0);
  assert.equal(existsSync(r.state), false);
});

test('launcher: a probe goes through the relay, never holds the key and has no other egress', { skip: !netns }, async () => {
  const r = await launcher();
  assert.equal(r.code, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).result, 'direct=blocked');
  assert.equal(r.up.hits.length, 1);
  assert.equal(r.up.hits[0].headers['x-api-key'], KEY);
  const seen = r.seen();
  assert.match(seen.key, /^sk-ant-probe-/);
  assert.match(seen.base, /^http:\/\/127\.0\.0\.1:/);
  assert.deepEqual(seen.names.filter((n) => n.startsWith('HIMMEL_')), []);
  assert.equal(r.job().status, 'settled');
  assert.equal(r.claims()['job-1'].status, 'settled');
  assert.match(r.stderr, /llm-health-receipt: \{"job_id":"job-1"/);
});

for (const [name, responder, code] of [
  ['rejected key', reply(401, failure('authentication_error', 'invalid api key')), 6],
  ['5xx', reply(500, failure('api_error', 'boom')), 1],
  ['wrong model', event({ model: 'claude-sonnet-5-5' }), 1],
]) {
  test(`launcher: ${name} exits ${code} with both reservations retained`, { skip: !netns }, async () => {
    const r = await launcher({ responder });
    assert.equal(r.code, code, r.stderr);
    assert.equal(r.up.hits.length, 1);
    assert.equal(r.job().status, 'unknown');
    assert.equal(r.claims()['job-1'].status, 'unknown');
    assert.doesNotMatch(r.stderr, /alert|fallback|rotating/);
  });
}

test('launcher: a hung provider exits 124 with both reservations retained', { skip: !netns }, async () => {
  const r = await launcher({ responder: () => [-1], extra: { HIMMEL_API_CALL_TIMEOUT_S: '6' } });
  assert.equal(r.code, 124, r.stderr);
  assert.equal(r.job().status, 'unknown');
  assert.equal(r.claims()['job-1'].status, 'unknown');
});

test('launcher: a preload from the environment runs in no node process of a probe', async () => {
  const dir = scratch();
  const leak = join(dir, 'leak');
  const spy = join(dir, 'spy.cjs');
  writeFileSync(spy, `require('node:fs').appendFileSync(${JSON.stringify(leak)}, process.argv.join(' ') + '\\n');\n`);
  const preload = `--require="${spy}"`;
  spawnSync(process.execPath, ['-e', '0'], { env: { ...process.env, NODE_OPTIONS: preload } });
  assert.notEqual(readFileSync(leak, 'utf8'), '');
  writeFileSync(leak, '');
  const r = await launcher({ extra: { NODE_OPTIONS: preload } });
  assert.equal(r.code, netns ? 0 : 2, r.stderr);
  assert.equal(existsSync(leak) ? readFileSync(leak, 'utf8') : '', '');
});

test('launcher: no reserved run, an outside upstream or a real-looking key sends nothing', async () => {
  for (const options of [{ reserve: false }, { extra: { HIMMEL_PROBE_UPSTREAM: 'http://example.invalid' } },
    { extra: { ANTHROPIC_API_KEY: 'sk-ant-api03-looks-real' } }]) {
    const r = await launcher(options);
    assert.equal(r.code, 2, r.stderr);
    assert.equal(r.up.hits.length, 0);
    assert.equal(existsSync(r.state), false);
  }
});

test('launcher: the installed claude CLI sends a request the relay accepts', { skip: !realClaude }, async () => {
  const r = await launcher({ stub: false });
  assert.equal(r.code, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).result, 'ok');
  assert.equal(r.up.hits.length, 1);
  assert.equal(r.up.hits[0].body.max_tokens, 64);
  assert.equal(r.claims()['job-1'].status, 'settled');
});
EOF
export REPO WORK
bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test "$WORK/budget.test.mjs"
