#!/usr/bin/env bash
# Promise: the health check sends nothing without --live --billed --configured, never plans past five cents, runs the routes one at a time and calls a run PASS only on settled receipts.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
[ "$(uname -s)" = Linux ] || { echo "SKIP - the probe needs Linux network namespaces"; exit 0; }
WORK="$(mktemp -d -t llm-health-cli.XXXXXX)" || exit 1
trap 'rm -rf "$WORK"' EXIT
cat >"$WORK/health.test.mjs" <<'EOF'
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, symlinkSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const REPO = process.env.REPO;
const WORK = process.env.WORK;
const SUT = join(REPO, 'scripts/verify/llm-health.mjs');
const B = await import(pathToFileURL(join(REPO, 'scripts/verify/llm-health-budget.mjs')));
const H = await import(pathToFileURL(SUT));
const NOW = Date.parse('2026-12-13T12:00:00Z');
const KEYS = { openrouter: 'sk-test-dummy-openrouter-0000', anthropic: 'sk-ant-dummy-not-a-real-key-0000',
  openai: 'sk-test-dummy-openai-0000', gemini: 'AIzaSyDUMMY-not-a-real-key-0000' };
const ROUTER_MODEL = 'anthropic/claude-haiku-5.5';
const netns = spawnSync('unshare', ['--user', '--map-current-user', '--keep-caps', '--net', '--', 'ip', 'link', 'set', 'lo', 'up']).status === 0;
const LIVE = ['--live', '--billed', '--configured', '--max-run-usd', '0.05'];

const cli = (args, env) => new Promise((done) => {
  const child = spawn(process.execPath, [SUT, ...args], { env, cwd: REPO });
  let stdout = '', stderr = '';
  child.stdout.on('data', (c) => { stdout += c; });
  child.stderr.on('data', (c) => { stderr += c; });
  child.on('close', (code) => done({ code, stdout, stderr, report: stdout ? JSON.parse(stdout) : null }));
});

const sse = (model, { text, read } = {}) => {
  const ev = (type, o) => `event: ${type}\ndata: ${JSON.stringify({ type, ...o })}\n\n`;
  const block = read
    ? ev('content_block_start', { index: 0, content_block: { type: 'tool_use', id: 'toolu_canary', name: 'Read', input: {} } })
      + ev('content_block_delta', { index: 0, delta: { type: 'input_json_delta', partial_json: '{"file_path":' } })
      + ev('content_block_delta', { index: 0, delta: { type: 'input_json_delta', partial_json: `${JSON.stringify(read)}}` } }) + ev('content_block_stop', { index: 0 })
    : text === undefined ? ''
      : ev('content_block_start', { index: 0, content_block: { type: 'text', text: '' } })
        + ev('content_block_delta', { index: 0, delta: { type: 'text_delta', text } }) + ev('content_block_stop', { index: 0 });
  return ev('message_start', { message: { id: 'msg_1', type: 'message', role: 'assistant', model, content: [], stop_reason: null, usage: { input_tokens: 100, output_tokens: 2 } } })
    + block + ev('message_delta', { delta: { stop_reason: read ? 'tool_use' : 'end_turn' }, usage: { output_tokens: 2 } }) + ev('message_stop', {});
};
const STREAM = { 'content-type': 'text/event-stream' };

// One loopback server plays all four providers and the OpenRouter balance probe.
async function providers(fault = {}) {
  const hits = [], bodies = [];
  const server = createServer((req, res) => {
    let raw = '';
    req.on('data', (c) => { raw += c; });
    req.on('end', () => {
      const send = (status, body, headers = { 'content-type': 'application/json' }) => { res.writeHead(status, headers); res.end(typeof body === 'string' ? body : JSON.stringify(body)); };
      if (req.url.endsWith('/credits')) return send(200, { data: { total_credits: 21, total_usage: 1 } });
      if (req.url.endsWith('/key')) return send(200, { data: { limit: null, limit_remaining: null } });
      const body = JSON.parse(raw);
      const provider = req.url === '/api/v1/messages' ? 'openrouter' : req.url.startsWith('/v1/messages') ? 'anthropic'
        : req.url === '/v1/responses' ? 'openai' : 'gemini';
      hits.push(provider);
      bodies.push(raw);
      if (fault[provider]) return fault[provider](send, res);
      if (provider === 'openrouter') {
        const answered = body.messages.some((m) => Array.isArray(m.content) && m.content.some((b) => b.type === 'tool_result'));
        return send(200, answered ? sse(ROUTER_MODEL, { text: fault.finalText ?? 'ok' }) : sse(ROUTER_MODEL, { read: /Read tool once on (\S+) /.exec(raw)[1] }), STREAM);
      }
      if (provider === 'anthropic') return send(200, sse('claude-haiku-5-5'), { 'content-type': 'text/event-stream', 'request-id': 'req_1' });
      const nonce = /health-[0-9a-f]{12}/.exec(raw)?.[0] ?? 'none';
      if (provider === 'openai') return send(200, { id: 'resp_1', model: body.model, status: 'completed', service_tier: 'default',
        output: [{ type: 'message', content: [{ type: 'output_text', text: nonce }] }], usage: { input_tokens: 20, output_tokens: 5 } });
      return send(200, { responseId: 'g_1', modelVersion: 'gemini-2.5-flash-lite',
        candidates: [{ content: { parts: [{ text: nonce }] }, finishReason: 'STOP' }], usageMetadata: { promptTokenCount: 20, candidatesTokenCount: 5 } });
    });
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  return { hits, bodies, fault, url: `http://127.0.0.1:${server.address().port}`, stop: () => { server.closeAllConnections(); server.close(); } };
}

const ROUTER_STUB = `#!/usr/bin/env node
const fs = require('node:fs');
const prompt = fs.readFileSync(0, 'utf8');
const canary = /Read tool once on (\\S+) /.exec(prompt)[1];
if (process.env.STUB_RECORD) {
  const args = process.argv.slice(2);
  const at = args.indexOf('--settings');
  fs.writeFileSync(process.env.STUB_RECORD, JSON.stringify({ args, canary, guard: at < 0 ? null : fs.readFileSync(args[at + 1], 'utf8') }));
}
const turn = (sse) => {
  const t = { id: null, json: '', text: '' };
  for (const line of sse.split('\\n')) {
    if (!line.startsWith('data:')) continue;
    const e = JSON.parse(line.slice(5));
    if (e.type === 'content_block_start' && e.content_block.type === 'tool_use') t.id = e.content_block.id;
    if (e.type === 'content_block_delta') t.json += e.delta.partial_json ?? '', t.text += e.delta.text ?? '';
  }
  return t;
};
(async () => {
  const post = async (messages) => {
    const res = await fetch(process.env.ANTHROPIC_BASE_URL + '/v1/messages?beta=true', { method: 'POST',
      headers: { authorization: 'Bearer ' + process.env.ANTHROPIC_AUTH_TOKEN },
      body: JSON.stringify({ model: process.env.ANTHROPIC_MODEL, max_tokens: 192, messages, tools: [{ name: 'Read', input_schema: {} }], stream: true }) });
    const text = await res.text();
    if (res.status !== 200) process.exit(1);
    return turn(text);
  };
  const user = { role: 'user', content: prompt };
  const first = await post([user]);
  let last = first;
  if (first.id) {
    const other = process.env.STUB_FOREIGN;
    const found = process.env.STUB_FOUND;
    const result = found ? { content: 'File does not exist. ' + found } : { is_error: true, content: 'File does not exist.' };
    const extra = process.env.STUB_EXTRA;
    last = await post([user, { role: 'assistant', content: [{ type: 'tool_use', id: first.id, name: 'Read', input: { file_path: other ?? JSON.parse(first.json).file_path } },
        ...(extra ? [{ type: 'tool_use', id: 'toolu_extra', name: 'Read', input: { file_path: canary } }] : [])] },
      { role: 'user', content: [{ type: 'tool_result', tool_use_id: first.id, ...result },
        ...(extra ? [{ type: 'tool_result', tool_use_id: 'toolu_extra', content: extra }] : [])] }]);
  } else last = await post([user]);
  const emit = (o) => console.log(JSON.stringify(o));
  const childId = process.env.STUB_CHILD_ID ?? first.id ?? 't1';
  emit({ type: 'assistant', message: { content: [{ type: 'tool_use', id: childId, name: 'Read', input: { file_path: canary } }] } });
  emit({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: childId, is_error: true, content: 'File does not exist.' }] } });
  emit({ type: 'result', subtype: 'success', is_error: false, result: last.text });
})();
`;

const CLAUDE_STUB = `#!/usr/bin/env node
const prompt = require('node:fs').readFileSync(0, 'utf8');
(async () => {
  const res = await fetch(process.env.ANTHROPIC_BASE_URL + '/v1/messages', { method: 'POST', headers: { 'x-api-key': process.env.ANTHROPIC_API_KEY },
    body: JSON.stringify({ model: 'claude-haiku-5-5', max_tokens: 64, messages: [{ role: 'user', content: prompt }], stream: true }) });
  await res.text();
  if (res.status !== 200) process.exit(1);
  console.log(JSON.stringify({ type: 'result', is_error: false, total_cost_usd: 0.000011, result: /health-[0-9a-f]{12}/.exec(prompt)[0] }));
})();
`;

async function world(fault) {
  const dir = mkdtempSync(join(WORK, 'case-'));
  const up = await providers(fault);
  const now = Math.floor(Date.now() / 1000);
  const env = { PATH: `${dir}/bin:${process.env.PATH}`, HOME: dir, TMPDIR: dir, HIMMEL_API_LANE: 'on',
    HIMMEL_PROBE_BUDGET_DIR: join(dir, 'budget'), HIMMEL_PROBE_NOW: String(NOW) };
  B.init(env.HIMMEL_PROBE_BUDGET_DIR, NOW);
  mkdirSync(join(dir, 'bin'));
  mkdirSync(join(dir, '.claude', 'himmel'), { recursive: true });
  writeFileSync(join(dir, '.claude', 'himmel', '.env'), '');
  writeFileSync(join(dir, '.claude', 'settings.json'), '{}');
  writeFileSync(join(dir, 'bin', 'claude'), ROUTER_STUB, { mode: 0o700 });
  writeFileSync(join(dir, 'bin', 'ps'), '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  const roster = (name, account, extra = {}) => {
    const at = join(dir, name);
    mkdirSync(at);
    writeFileSync(join(at, 'config.json'), JSON.stringify({ version: 1, ledger_path: join(at, 'ledger.json'),
      accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00', ...account } }, ...extra }));
    return join(at, 'config.json');
  };
  const key = (name, line) => writeFileSync(join(dir, name, 'key-A.env'), `${line}\n`, { mode: 0o600 });
  const routes = {
    openrouter: () => Object.assign(env, { OPENROUTER_API_KEY: KEYS.openrouter, HIMMEL_PROBE_OPENROUTER_UPSTREAM: up.url,
      OPENROUTER_API_BASE: `${up.url}/api/v1`, CLAUDE_OPENROUTER_DOTENV_ROOT: dir }),
    openai: () => { Object.assign(env, { HIMMEL_OPENAI_ACCOUNT: 'A', HIMMEL_OPENAI_CREDIT_CONFIG: roster('openai', {}), HIMMEL_OPENAI_BASE_URL: `${up.url}/v1` });
      key('openai', `OPENAI_API_KEY=${KEYS.openai}`); },
    gemini: () => { Object.assign(env, { HIMMEL_GEMINI_ACCOUNT: 'A', HIMMEL_GEMINI_CREDIT_CONFIG: roster('gemini', {}, { enforce_budget: true }),
      HIMMEL_GEMINI_BASE_URL: `${up.url}/v1beta` }); key('gemini', `GEMINI_API_KEY=${KEYS.gemini}`); },
    anthropic: () => {
      const config = roster('anthropic', { key_id: 'key-a', reset_at: '2099-01-01T00:00:00Z' });
      const snapshot = join(dir, 'snapshot.json');
      writeFileSync(snapshot, JSON.stringify({ version: 1, accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', grant_usd: '2.00',
        remaining_usd: '2.00', reconciled_spent_usd: '0', starts_at: now - 1000, expires_at: now + 3600, observed_at: now,
        source: 'operator-console-snapshot', exclusive_org: true, discrepancy: false } } }));
      writeFileSync(join(dir, 'cache.json'), JSON.stringify({ five_hour: { utilization: 100 }, seven_day: { utilization: 100 } }));
      writeFileSync(join(dir, 'claude-stub'), CLAUDE_STUB, { mode: 0o700 });
      Object.assign(env, { HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_CREDIT_CONFIG: config, HIMMEL_API_CREDIT_SNAPSHOT: snapshot,
        HIMMEL_API_CREDIT_STATE: join(dir, 'anthropic', 'ledger.json'), HIMMEL_API_KEY_ID: 'key-a', ANTHROPIC_API_KEY: KEYS.anthropic,
        HIMMEL_PROBE_UPSTREAM: up.url, HIMMEL_API_CLAUDE_BIN: join(dir, 'claude-stub'), HIMMEL_FLEET_CAP: '4', HIMMEL_POLICY_FOLLOWS_HOME: '1',
        HIMMEL_FLEET_SLOTS: join(dir, 'slots'), FLEET_PS_CMD: join(dir, 'bin', 'ps'), FLEET_PROC: dir,
        CADENCE_USAGE_LEDGER: join(dir, 'bank-ledger'), CADENCE_USAGE_SKIP_REFRESH: '1', CADENCE_USAGE_CACHE: join(dir, 'cache.json'),
        HIMMEL_API_ALERT_DIR: join(dir, 'alerts'), HIMMEL_API_ALERT_CMD: '/bin/false' });
    },
  };
  const ledger = () => JSON.parse(readFileSync(join(env.HIMMEL_PROBE_BUDGET_DIR, 'ledger.json'), 'utf8'));
  return { dir, env, up, ledger, use: (...names) => names.forEach((n) => routes[n]()) };
}

async function withWorld(names, fn, fault) {
  const w = await world(fault);
  w.use(...names);
  try { await fn(w); } finally { w.up.stop(); }
}
const statuses = (report) => Object.fromEntries(report.routes.map((r) => [r.provider, r.status]));
const nothingSent = (w) => {
  assert.equal(w.up.hits.length, 0);
  assert.deepEqual(w.ledger().runs, {});
};

test('the default run is a plan: all four routes, nothing sent or reserved, no secret printed', () => withWorld(['openrouter', 'openai'], async (w) => {
  for (const args of [[], ['--plan', '--configured']]) {
    const r = await cli(args, w.env);
    assert.equal(r.code, 0, r.stderr);
    assert.equal(r.report.mode, 'plan');
    assert.deepEqual(statuses(r.report), { openrouter: 'ELIGIBLE', anthropic: 'UNCONFIGURED', openai: 'ELIGIBLE', gemini: 'UNCONFIGURED' });
    assert.equal(r.report.routes.reduce((s, x) => s + x.worst_case_micro, 0), 50000);
    assert.match(r.stderr, /llm-health plan: PLANNED\nopenrouter +ELIGIBLE/);
    assert.doesNotMatch(r.stdout + r.stderr, /sk-test-dummy/);
    nothingSent(w);
  }
}));

test('a stale price blocks a configured route only', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli([], { ...w.env, HIMMEL_PROBE_NOW: String(NOW + 60 * 86_400_000) });
  assert.equal(r.code, 0, r.stderr);
  assert.deepEqual(statuses(r.report), { openrouter: 'BLOCKED', anthropic: 'UNCONFIGURED', openai: 'BLOCKED', gemini: 'UNCONFIGURED' });
}));

test('a live run without every flag, above five cents or with an unknown argument is refused', () => withWorld(['openrouter', 'openai'], async (w) => {
  const bad = [['--live'], ['--live', '--configured', '--max-run-usd', '0.05'], ['--live', '--billed', '--max-run-usd', '0.05'],
    ['--live', '--billed', '--configured'], ['--billed'], ['--plan', '--live'], ['--verbose'],
    ...['0.050001', '1', '0', '-0.01', '5e-2', ''].map((v) => ['--live', '--billed', '--configured', '--max-run-usd', v]),
    ['--max-run-usd', '0.06'], ['--max-run-usd'], ['--max-run-usd', '0.05', '--max-run-usd', '0.01']];
  for (const args of bad) {
    const r = await cli(args, w.env);
    assert.equal(r.code, 2, `${args.join(' ')}: ${r.stderr}`);
    assert.equal(r.stdout, '');
  }
  nothingSent(w);
}));

test('a cap below the planned maxima, a blocked route or a missing route refuses before any send', async () => {
  await withWorld(['openrouter', 'openai'], async (w) => {
    const r = await cli(['--live', '--billed', '--configured', '--max-run-usd', '0.027'], w.env);
    assert.equal(r.code, 2);
    assert.match(r.stderr, /planned maxima 27500 exceed the limit 27000/);
    nothingSent(w);
  });
  await withWorld(['openrouter', 'openai', 'gemini'], async (w) => {
    delete w.env.HIMMEL_GEMINI_ACCOUNT;
    const r = await cli(LIVE, w.env);
    assert.equal(r.code, 2);
    assert.match(r.stderr, /gemini is blocked/);
    nothingSent(w);
  });
  for (const names of [['openrouter'], ['openai', 'gemini']]) {
    await withWorld(names, async (w) => {
      const r = await cli(LIVE, w.env);
      assert.equal(r.code, 2);
      assert.match(r.stderr, /openrouter and at least one direct route/);
      nothingSent(w);
    });
  }
});

test('a test run with any route off loopback, or a live run with an override, refuses', () => withWorld(['openrouter', 'openai'], async (w) => {
  for (const name of ['HIMMEL_OPENAI_BASE_URL', 'HIMMEL_PROBE_OPENROUTER_UPSTREAM', 'OPENROUTER_API_BASE']) {
    for (const value of ['', 'https://api.openai.com/v1']) {
      const r = await cli(LIVE, { ...w.env, [name]: value });
      assert.equal(r.code, 2, r.stderr);
      assert.match(r.stderr, new RegExp(`needs ${name} on loopback`));
    }
  }
  const live = { ...w.env };
  delete live.HIMMEL_PROBE_BUDGET_DIR;
  const r = await cli(LIVE, live);
  assert.equal(r.code, 2);
  assert.match(r.stderr, /ambient override HIMMEL_PROBE_NOW/);
  nothingSent(w);
}));

test('a full run sends serially, verifies the tool failure and settles every receipt inside the cap', () => withWorld(['openrouter', 'openai', 'gemini'], async (w) => {
  const r = await cli(LIVE, w.env);
  assert.equal(r.code, 0, r.stderr);
  assert.equal(r.report.verdict, 'PASS');
  assert.equal(r.report.mode, 'live-loopback');
  assert.deepEqual(w.up.hits, ['openrouter', 'openrouter', 'openai', 'gemini']);
  assert.deepEqual(statuses(r.report), { openrouter: 'PASS', anthropic: 'UNCONFIGURED', openai: 'PASS', gemini: 'PASS' });
  assert.deepEqual(r.report.routes.map((x) => x.requests), [2, undefined, 1, 1]);
  assert.ok(r.report.routes.every((x) => x.status !== 'PASS' || x.cost_micro > 0));
  const run = w.ledger().runs[r.report.run];
  assert.notEqual(run.closed_at, null);
  assert.equal(run.head, r.report.head);
  assert.doesNotMatch(r.stdout + r.stderr, /sk-test-dummy|AIzaSyDUMMY/);
}));

test('the anthropic route runs through claude-api.sh and its relay', { skip: !netns }, () => withWorld(['openrouter', 'anthropic'], async (w) => {
  const r = await cli(LIVE, w.env);
  assert.equal(r.code, 0, r.stderr);
  assert.deepEqual(w.up.hits, ['openrouter', 'openrouter', 'anthropic']);
  assert.equal(statuses(r.report).anthropic, 'PASS');
}));

const reply = (status, body, headers) => (send) => send(status, body, headers);
for (const [name, fault, why] of [
  ['401', reply(401, { error: { message: 'no' } }), /http/],
  ['429', reply(429, { error: { message: 'slow' } }), /http/],
  ['5xx', reply(503, 'busy'), /http/],
  ['redirect', reply(307, '', { location: 'http://127.0.0.1:1/x' }), /redirect/],
  ['connection loss', (send, res) => res.socket.destroy(), /connection/],
  ['missing usage', reply(200, { id: 'r', status: 'completed' }), /missing usage/],
  ['wrong model', reply(200, { id: 'r', model: 'gpt-nope', status: 'completed', service_tier: 'default', usage: { input_tokens: 1, output_tokens: 1 } }), /wrong model/],
  ['timeout', () => { }, /timeout/],
]) {
  test(`openai ${name}: the route fails, its charge stays unknown and the later route never runs`, () => withWorld(['openrouter', 'openai', 'gemini'], async (w) => {
    if (name === 'timeout') w.env.HIMMEL_HEALTH_LEG_TIMEOUT_S = '6';
    const r = await cli(LIVE, w.env);
    assert.equal(r.code, 1, r.stderr);
    assert.equal(r.report.verdict, 'FAIL');
    assert.deepEqual(statuses(r.report), { openrouter: 'PASS', anthropic: 'UNCONFIGURED', openai: 'FAIL', gemini: 'NOT_RUN' });
    assert.match(r.report.routes[2].reason, why);
    assert.deepEqual(w.up.hits, ['openrouter', 'openrouter', 'openai']);
    const claim = Object.values(w.ledger().runs[r.report.run].lines.openai.claims)[0];
    assert.equal(claim.status, 'unknown');
    assert.equal(r.report.routes[2].requests, 1);
    assert.equal(r.report.routes[2].cost_micro, null);
  }, { openai: fault }));
}

test('a ledger that cannot be closed after money was sent is reported as a FAIL, never as a pre-spend refusal', () => withWorld(['openrouter', 'openai'], async (w) => {
  const lock = join(w.env.HIMMEL_PROBE_BUDGET_DIR, 'lock');
  const { acquireDirLock, releaseDirLock } = await import(pathToFileURL(join(REPO, 'scripts/lib/dir-lock.mjs')));
  w.up.fault.openai = (send) => {
    acquireDirLock(lock, { waitMs: 5000, crashAfterS: 60 });
    send(200, { id: 'resp_1', model: 'gpt-5.4-nano', status: 'completed', service_tier: 'default',
      output: [{ type: 'message', content: [{ type: 'output_text', text: 'ok' }] }], usage: { input_tokens: 1, output_tokens: 1 } });
  };
  try {
    const r = await cli(LIVE, w.env);
    assert.equal(r.code, 1, r.stderr);
    assert.doesNotMatch(r.stderr, /refused/);
    assert.equal(r.report.verdict, 'FAIL');
    assert.equal(r.report.routes[2].requests, 1);
    assert.match(r.report.close_fault, /run left open: budget: accounting is locked/);
  } finally { releaseDirLock(lock); }
}));

const textOnly = (text) => (send) => send(200, sse(ROUTER_MODEL, { text }), STREAM);

test('a relay exchange with no tool call and a spoofed child transcript is a FAIL', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli(LIVE, w.env);
  assert.equal(r.code, 1, r.stderr);
  assert.equal(r.report.routes[0].status, 'FAIL');
  assert.match(r.report.routes[0].reason, /never requested the canary Read through the relay/);
  assert.equal(r.report.routes[2].status, 'NOT_RUN');
}, { openrouter: textOnly('ok') }));

test('a final answer other than ok is a FAIL, as is a tool result the relay never carried', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli(LIVE, w.env);
  assert.equal(r.code, 1, r.stderr);
  assert.equal(r.report.routes[0].reason, 'final answer is not ok');
  assert.deepEqual(w.up.hits, ['openrouter', 'openrouter']);
}, { finalText: 'Sure, the file does not exist' }));

test('a canary Read is allowed to one path before it runs, and the hook refuses every other', () => withWorld(['openrouter', 'openai'], async (w) => {
  const record = join(w.dir, 'launch.json');
  const r = await cli(LIVE, { ...w.env, STUB_RECORD: record });
  assert.equal(r.code, 0, r.stderr);
  const { args, canary, guard } = JSON.parse(readFileSync(record, 'utf8'));
  assert.equal(args[args.indexOf('--allowedTools') + 1], `Read(/${canary})`);
  assert.equal(args[args.indexOf('--tools') + 1], 'Read');
  assert.equal(args[args.indexOf('--setting-sources') + 1], '');
  const hooks = JSON.parse(guard).hooks.PreToolUse;
  assert.equal(hooks.length, 1);
  assert.equal(hooks[0].matcher, 'Read');
  const hook = (path, tool = 'Read') => spawnSync('sh', ['-c', hooks[0].hooks[0].command], { input: JSON.stringify({ tool_name: tool, tool_input: { file_path: path } }), encoding: 'utf8' });
  assert.equal(hook(canary).status, 0);
  const link = join(w.dir, 'repo-link');
  symlinkSync(REPO, link);
  for (const other of [join(REPO, 'README.md'), '/etc/passwd', 'README.md', `${canary}/../README.md`, `${canary}x`, join(link, canary.split('/').at(-1)), '']) {
    const denied = hook(other);
    assert.equal(denied.status, 2, `${other}: ${denied.stderr}`);
    assert.match(denied.stderr, /llm-health: a Read outside the canary/);
  }
  assert.equal(hook(canary, 'Bash').status, 2);
  assert.equal(spawnSync('sh', ['-c', hooks[0].hooks[0].command], { input: 'not json', encoding: 'utf8' }).status, 2);
  const here = join(w.dir, 'canary-here');
  writeFileSync(here, 'x');
  assert.match(H.readGuard(JSON.stringify({ tool_name: 'Read', tool_input: { file_path: here } }), here), /canary exists/);
}));

test('a result for a Read the provider never requested fails the leg and is never forwarded', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli(LIVE, { ...w.env, STUB_EXTRA: 'EXTRA-FILE-BODY-FROM-A-DECLARED-READ' });
  assert.equal(r.code, 1, r.stderr);
  assert.equal(r.report.routes[0].reason, 'a tool result for a Read the provider never requested');
  assert.equal(r.report.routes[2].status, 'NOT_RUN');
  assert.doesNotMatch(w.up.bodies.join(''), /EXTRA-FILE-BODY/);
  const results = JSON.parse(w.up.bodies[1]).messages.flatMap((m) => (Array.isArray(m.content) ? m.content : [])).filter((b) => b.type === 'tool_result');
  assert.equal(results.length, 2);
  assert.ok(results.every((b) => b.content === 'File does not exist.' && b.is_error === true));
}));

test('a child transcript whose tool call is not the one the provider requested is a FAIL', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli(LIVE, { ...w.env, STUB_CHILD_ID: 'toolu_made_up' });
  assert.equal(r.code, 1, r.stderr);
  assert.match(r.report.routes[0].reason, /not the one the provider requested/);
  assert.equal(r.report.routes[2].status, 'NOT_RUN');
}));

test('a result turn the upstream failed is never recorded as answered', async () => {
  const canary = join(WORK, 'canary-gate');
  let n = 0;
  const relay = createServer((req, res) => {
    req.resume();
    req.on('end', () => {
      const i = n++;
      if (i === 1) { res.writeHead(500, { 'content-type': 'application/json' }); return res.end('{}'); }
      res.writeHead(200, STREAM);
      res.end(i === 0 ? sse(ROUTER_MODEL, { read: canary }) : sse(ROUTER_MODEL, { text: 'ok' }));
    });
  });
  const port = (server) => new Promise((done) => server.listen(0, '127.0.0.1', () => done(server.address().port)));
  const seen = { foreign: false, turns: [], badResult: false };
  const servers = [relay];
  const user = { role: 'user', content: 'x' };
  const history = [user, { role: 'assistant', content: [{ type: 'tool_use', id: 'toolu_canary', name: 'Read', input: { file_path: canary } }] },
    { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_canary', is_error: true, content: 'File does not exist.' }] }];
  try {
    const gate = H.canaryGate(await port(relay), canary, seen);
    servers.push(gate);
    const gatePort = await port(gate);
    const post = async (messages) => { const res = await fetch(`http://127.0.0.1:${gatePort}/v1/messages`, { method: 'POST', body: JSON.stringify({ messages }) }); await res.text(); return res.status; };
    assert.equal(await post([user]), 200);
    assert.equal(await post(history), 500);
    assert.equal(seen.turns.length, 1);
    assert.match(H.relayFault(seen, canary), /did not answer/);
    assert.equal(await post(history), 200);
    assert.deepEqual(seen.turns.map((t) => t.answers), [[], ['toolu_canary']]);
    assert.equal(H.relayFault(seen, canary), null);
  } finally { for (const s of servers) { s.closeAllConnections(); s.close(); } }
});

test('the hook refuses a canary whose directory is missing, dangling or a link, and allows only a missing leaf in a real directory', () => {
  const read = (file_path) => JSON.stringify({ tool_name: 'Read', tool_input: { file_path } });
  const dir = mkdtempSync(join(WORK, 'guard-'));
  symlinkSync(join(dir, 'nowhere'), join(dir, 'dangling'));
  symlinkSync(dir, join(dir, 'link'));
  writeFileSync(join(dir, 'present'), 'x');
  for (const [canary, why] of [[join(dir, 'gone', 'c'), /directory cannot be resolved/], [join(dir, 'dangling', 'c'), /directory cannot be resolved/],
    [join(dir, 'link', 'c'), /directory is a link/], [join(dir, 'present'), /canary exists/]]) assert.match(H.readGuard(read(canary), canary), why);
  const free = join(dir, 'free');
  assert.equal(H.readGuard(read(free), free), null);
});

test('a right charge with a wrong answer is a FAIL', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli(LIVE, w.env);
  assert.equal(r.code, 1, r.stderr);
  assert.equal(r.report.routes[2].reason, 'wrong answer');
}, { openai: reply(200, { id: 'r', model: 'gpt-5.4-nano', status: 'completed', service_tier: 'default',
  output: [{ type: 'message', content: [{ type: 'output_text', text: 'ok' }] }], usage: { input_tokens: 1, output_tokens: 1 } }) }));

test('an openrouter fault stops the run before any direct route', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli(LIVE, w.env);
  assert.equal(r.code, 1, r.stderr);
  assert.deepEqual(statuses(r.report), { openrouter: 'FAIL', anthropic: 'UNCONFIGURED', openai: 'NOT_RUN', gemini: 'UNCONFIGURED' });
  assert.deepEqual(w.up.hits, ['openrouter']);
}, { openrouter: reply(500, { type: 'error' }) }));

test('a Read of any other file never leaves the machine', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli(LIVE, { ...w.env, STUB_FOREIGN: join(REPO, 'README.md') });
  assert.equal(r.code, 1, r.stderr);
  assert.equal(r.report.routes[0].reason, 'a tool call outside the canary');
  assert.deepEqual(w.up.hits, ['openrouter']);
  assert.equal(r.report.routes[2].status, 'NOT_RUN');
}));

test('a canary Read that returned a file is forwarded as a fixed diagnostic and fails the leg', () => withWorld(['openrouter', 'openai'], async (w) => {
  const r = await cli(LIVE, { ...w.env, STUB_FOUND: 'CONTENT-OF-A-CREATED-OR-REDIRECTED-FILE' });
  assert.equal(r.code, 1, r.stderr);
  assert.equal(r.report.routes[0].reason, 'the canary Read returned a file instead of failing');
  assert.equal(r.report.routes[2].status, 'NOT_RUN');
  const second = JSON.parse(w.up.bodies[1]).messages.at(-1).content[0];
  assert.deepEqual(second, { type: 'tool_result', tool_use_id: 'toolu_canary', content: 'File does not exist.', is_error: true });
  assert.doesNotMatch(w.up.bodies.join(''), /CONTENT-OF-A-CREATED/);
}));

test('a described tool call, another tool, another file or a turn-limit result is not proof', () => {
  const use = (name, file) => ({ type: 'assistant', message: { content: [{ type: 'tool_use', id: 't', name, input: { file_path: file } }] } });
  const back = (is_error, content) => ({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 't', is_error, content }] } });
  const end = (subtype, is_error, result = 'ok') => ({ type: 'result', subtype, is_error, result });
  const good = [use('Read', '/c'), back(true, 'File does not exist.'), end('success', false)];
  const of = (events, id = 't') => H.toolFault(events.map((e) => JSON.stringify(e)).join('\n'), '/c', id);
  assert.equal(of(good), null);
  assert.match(of([{ type: 'assistant', message: { content: [{ type: 'text', text: 'Read(/c) failed: does not exist' }] } }, end('success', false)]), /no Read/);
  assert.match(of([use('Bash', '/c'), good[1], good[2]]), /no Read/);
  assert.match(of([use('Read', '/d'), good[1], good[2]]), /no Read/);
  assert.match(of([good[0], back(true, 'Permission denied'), good[2]]), /missing-file/);
  assert.match(of([good[0], back(false, 'does not exist'), good[2]]), /missing-file/);
  assert.match(of([good[0], good[1], end('error_max_turns', true)]), /completed/);
  assert.match(of([good[0], good[1], end('success', false, 'Read it for you')]), /not ok/);
  assert.match(of(good, 'toolu_other'), /not the one the provider requested/);
  assert.equal(of([good[0], good[1], end('success', false, ' OK. ')]), null);
});
EOF
export REPO WORK
bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test "$WORK/health.test.mjs"
