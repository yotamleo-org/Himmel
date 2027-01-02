// Gemini API launcher and batch runner fixtures: a local stub server, dummy keys and a temp roster.
import { test as nodeTest } from 'node:test';
import { shard } from './testlib-shard.mjs';
const test = shard(nodeTest);
import assert from 'node:assert/strict';
import { gitClean } from '../lanes/git-clean.mjs';
import { execFileSync, spawn } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { admitPrivate } from '../lib/google-private-egress.mjs';
import * as geminiApi from './gemini-api.mjs';
import * as budget from '../verify/llm-health-budget.mjs';
import { grantFixtureHome } from './testlib-gemini-station.mjs';
import { apiPriceFor, loadPrices } from '../lanes/model-price.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SUT = join(HERE, 'gemini-api.mjs');
const BATCH = join(HERE, 'gemini-batch.mjs');
const KEY = 'AIzaSyDUMMYDUMMYDUMMYDUMMYDUMMY0000000';
const MODEL = 'gemini-3.1-flash-lite';
const T = mkdtempSync(join(tmpdir(), 'gemini-api-'));
process.on('exit', () => rmSync(T, { recursive: true, force: true }));

async function fixture({ cap = '1.000000', enforceBudget = true, key = true, keyMode = 0o600, keyText, responder } = {}) {
  const dir = mkdtempSync(join(T, 'case-'));
  const defaultCwd = join(dir, 'work');
  mkdirSync(defaultCwd);
  mkdirSync(join(dir, '.claude', 'himmel'), { recursive: true });
  writeFileSync(join(dir, '.claude', 'himmel', '.env'), '');
  const ledger = join(dir, 'ledger.json');
  const config = join(dir, 'config.json');
  const cfg = { version: 1, ledger_path: ledger,
    accounts: { A: { organization_id: 'org-test', cycle_id: 'c1', cap_usd: cap } } };
  if (enforceBudget !== null) cfg.enforce_budget = enforceBudget;
  writeFileSync(config, JSON.stringify(cfg));
  if (key) {
    const keyFile = join(dir, 'key-A.env');
    writeFileSync(keyFile, keyText ?? `GEMINI_API_KEY=${KEY}\n`);
    chmodSync(keyFile, keyMode);
  }
  const requests = [];
  const server = createServer((req, res) => {
    let raw = '';
    req.on('data', (c) => { raw += c; });
    req.on('end', () => {
      requests.push({ method: req.method, url: req.url, headers: req.headers, body: raw ? JSON.parse(raw) : null });
      const [status, payload, extra] = responder ? responder(requests.at(-1), requests) : [200, answer()];
      res.writeHead(status, { 'Content-Type': 'application/json', ...extra });
      res.end(typeof payload === 'string' ? payload : JSON.stringify(payload));
    });
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}/v1beta`;
  const env = { PATH: process.env.PATH, HOME: dir, TMPDIR: dir, HIMMEL_API_LANE: 'on', HIMMEL_GEMINI_ACCOUNT: 'A',
    HIMMEL_GEMINI_CREDIT_CONFIG: config, HIMMEL_GEMINI_BASE_URL: base, HIMMEL_GEMINI_POLL_MS: '20' };
  const run = (script, args, { stdin = '', extraEnv = {}, dropEnv = [], timeout, cwd, preload } = {}) => new Promise((resolve) => {
    const e = { ...env, ...extraEnv };
    for (const k of dropEnv) delete e[k];
    const nodeArgs = preload ? ['--import', preload] : [];
    const child = spawn(process.execPath, [...nodeArgs, script, ...args], { env: e, stdio: ['pipe', 'pipe', 'pipe'], cwd: cwd ?? defaultCwd, ...(timeout ? { timeout } : {}) });
    let stdout = '', stderr = '';
    child.stdout.on('data', (c) => { stdout += c; });
    child.stderr.on('data', (c) => { stderr += c; });
    child.on('close', (code) => resolve({ code, stdout, stderr }));
    child.stdin.end(stdin);
  });
  const readLedger = () => JSON.parse(readFileSync(ledger, 'utf8'));
  return { dir, ledger, base, run: (a, o) => run(SUT, a, o), batch: (a, o) => run(BATCH, a, o), requests, readLedger, close: () => server.close() };
}

const USAGE = { promptTokenCount: 1000, cachedContentTokenCount: 200, candidatesTokenCount: 400, thoughtsTokenCount: 100, totalTokenCount: 1500 };
function answer(text = 'hello from the stub', { usage = USAGE, finishReason = 'STOP' } = {}) {
  return {
    candidates: [{ content: { role: 'model', parts: [{ text: 'thought', thought: true }, { text }] }, finishReason }],
    usageMetadata: usage, modelVersion: MODEL, responseId: 'resp_test_1',
  };
}
const PRICE_ROWS = loadPrices();
const PRICES = apiPriceFor('gemini', MODEL, PRICE_ROWS);
const NANO = { input: PRICES.input * 1000, cached: PRICES.cacheRead * 1000, output: PRICES.output * 1000,
  bInput: PRICES.api.batchInput * 1000, bOutput: PRICES.api.batchOutput * 1000 };
const micro = (nano) => `0.${String(Math.ceil(nano / 1000)).padStart(6, '0')}`;
const COST = micro(800 * NANO.input + 200 * NANO.cached + 500 * NANO.output);

const args = (extra = [], model = MODEL) => ['-p', 'say hello', '--model', model, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference', ...extra];

async function withFixture(opts, fn) {
  const f = await fixture(opts);
  try { await fn(f); } finally { f.close(); }
}
const onlyJob = (ledger) => Object.values(ledger.accounts.A.jobs).at(-1);

test('the price table batch rate is half the standard rate for every model', () => {
  const lane = PRICE_ROWS.filter((r) => r.api?.lane === 'gemini');
  assert.ok(lane.length > 0, 'no gemini lane row');
  for (const p of lane) {
    assert.equal(p.api.batchInput * 2, p.input, `${p.prefix} input`);
    assert.equal(p.api.batchOutput * 2, p.output, `${p.prefix} output`);
  }
});

test('lane off refuses and sends nothing', () => withFixture({}, async (f) => {
  const r = await f.run(args(), { dropEnv: ['HIMMEL_API_LANE'] });
  assert.equal(r.code, 2);
  assert.match(r.stderr, /^gemini-api: refused: api lane is OFF \(set HIMMEL_API_LANE=on\)/);
  assert.equal(f.requests.length, 0);
}));

test('a missing key file refuses', () => withFixture({ key: false }, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: no key file/);
  assert.equal(f.requests.length, 0);
}));

test('a key file with mode 644 refuses', () => withFixture({ keyMode: 0o644 }, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: .*mode 600/);
  assert.equal(f.requests.length, 0);
}));

test('a key file that is not one GEMINI_API_KEY line refuses', () => withFixture({ keyText: `OPENAI_API_KEY=${KEY}\n` }, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: .*not one GEMINI_API_KEY=<key> line/);
  assert.equal(f.requests.length, 0);
}));

test('an unpriced model refuses', () => withFixture({}, async (f) => {
  const r = await f.run(['-p', 'hi', '--model', 'gemini-nope', '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: no price for model gemini-nope/);
  assert.equal(f.requests.length, 0);
}));

test('a model id with a bad shape refuses', () => withFixture({}, async (f) => {
  const r = await f.run(['-p', 'hi', '--model', 'gemini 3/x', '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r.code, 2);
  assert.equal(f.requests.length, 0);
}));

test('a budget too small for the prompt refuses', () => withFixture({}, async (f) => {
  const r = await f.run(['-p', 'hi', '--model', MODEL, '--max-budget-usd', '0.00001', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: budget too small/);
  assert.equal(f.requests.length, 0);
}));

test('a budget over the account cap refuses and leaves nothing reserved', () => withFixture({ cap: '0.010000' }, async (f) => {
  const r = await f.run(['-p', 'hi', '--model', MODEL, '--max-budget-usd', '1', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r.code, 2);
  assert.match(r.stderr, /^gemini-api: refused: ledger: (over-cap|insufficient-headroom)/);
  assert.equal(f.requests.length, 0);
  if (existsSync(f.ledger)) {
    const job = onlyJob(f.readLedger());
    assert.equal(job.status, 'settled');
    assert.equal(job.actual_usd, '0.000000');
  }
}));

test('a stray flag refuses', () => withFixture({}, async (f) => {
  const r = await f.run(args(['--dangerously-skip-permissions']));
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: unsupported flag/);
  assert.equal(f.requests.length, 0);
}));

test('auto is refused', () => withFixture({}, async (f) => {
  const r = await f.run(args(), { extraEnv: { HIMMEL_GEMINI_ACCOUNT: 'auto' } });
  assert.equal(r.code, 2);
  assert.equal(f.requests.length, 0);
}));

test('success prints the text, bounds the request and settles the exact cost', () => withFixture({}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'hello from the stub');
  assert.equal(f.requests.length, 1);
  const q = f.requests[0];
  assert.equal('tools' in q.body, false);
  assert.equal(q.method, 'POST');
  assert.equal(q.url, `/v1beta/models/${MODEL}:generateContent`);
  assert.equal(q.headers['x-goog-api-key'], KEY);
  assert.ok(!q.url.includes('key=') && !q.url.includes(KEY));
  assert.equal(q.headers.authorization, undefined);
  assert.deepEqual(q.body.contents, [{ role: 'user', parts: [{ text: 'say hello' }] }]);
  assert.equal('systemInstruction' in q.body, false);
  const budgetNano = 0.01 * 1e9, inputBound = Buffer.byteLength('say hello') + 256;
  assert.equal(q.body.generationConfig.maxOutputTokens, Math.floor((budgetNano - inputBound * NANO.input) / NANO.output));
  const job = onlyJob(f.readLedger());
  assert.equal(job.status, 'settled');
  assert.equal(job.actual_usd, COST);
  assert.equal(job.maximum_usd, '0.010000');
  assert.ok(!r.stdout.includes(KEY) && !r.stderr.includes(KEY));
}));

test('the system prompt file is sent as systemInstruction and counted toward the bound', () => withFixture({}, async (f) => {
  const file = join(f.dir, 'sys.txt');
  writeFileSync(file, 'be brief');
  const r = await f.run(args(['--append-system-prompt-file', file]));
  assert.equal(r.code, 0, r.stderr);
  assert.deepEqual(f.requests[0].body.systemInstruction, { parts: [{ text: 'be brief' }] });
  assert.equal(f.requests[0].body.generationConfig.maxOutputTokens, Math.floor((10000000 - (8 + 9 + 256) * NANO.input) / NANO.output));
}));

test('effort maps to the thinking level', () => withFixture({}, async (f) => {
  const r = await f.run(args(['--effort', 'low']));
  assert.equal(r.code, 0, r.stderr);
  assert.deepEqual(f.requests[0].body.generationConfig.thinkingConfig, { thinkingLevel: 'low' });
}));

test('json output carries the result, the cost and the usage', () => withFixture({}, async (f) => {
  const r = await f.run(args(['--output-format', 'json']));
  assert.equal(r.code, 0, r.stderr);
  assert.deepEqual(JSON.parse(r.stdout), {
    type: 'result', subtype: 'success', is_error: false, result: 'hello from the stub', model: MODEL,
    total_cost_usd: Number(COST),
    usage: { input_tokens: 1000, cached_input_tokens: 200, output_tokens: 400, reasoning_tokens: 100 },
    response_id: 'resp_test_1', account: 'A',
  });
}));

test('a prompt on stdin is sent', () => withFixture({}, async (f) => {
  const r = await f.run(['-p', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference'], { stdin: 'from stdin' });
  assert.equal(r.code, 0, r.stderr);
  assert.equal(f.requests[0].body.contents[0].parts[0].text, 'from stdin');
}));

test('an ambient GEMINI_API_KEY or GOOGLE_API_KEY is not used', () => withFixture({}, async (f) => {
  const r = await f.run(args(), { extraEnv: { GEMINI_API_KEY: 'AIzaAmbient0000000000000000000000', GOOGLE_API_KEY: 'AIzaAmbient1111111111111111111111' } });
  assert.equal(r.code, 0, r.stderr);
  assert.equal(f.requests[0].headers['x-goog-api-key'], KEY);
}));

test('a rejected key (400 API_KEY_INVALID) is marked and exits 6', () => withFixture({
  responder: () => [400, { error: { code: 400, status: 'INVALID_ARGUMENT', message: 'API key not valid.', details: [{ reason: 'API_KEY_INVALID' }] } }],
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 6);
  assert.match(r.stderr, /gemini-api: account A rejected the key/);
  const ledger = f.readLedger();
  assert.ok(Number.isInteger(ledger.accounts.A.key_rejected_at));
  assert.equal(onlyJob(ledger).actual_usd, '0.000000');
}));

test('403 marks the key rejected and exits 6', () => withFixture({
  responder: () => [403, { error: { code: 403, status: 'PERMISSION_DENIED', message: 'denied' } }],
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 6);
  assert.ok(Number.isInteger(f.readLedger().accounts.A.key_rejected_at));
}));

test('a 500 that echoes the key is redacted, one line, and leaves the reservation unknown', () => withFixture({
  responder: () => [500, { error: { message: `server broke\nfor key ${KEY} and AIzaSyOTHERSECRET000000000000000000 and ya29.a0AfOtherToken_123 ${'x'.repeat(400)}` } }],
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 1);
  assert.match(r.stderr, /^gemini-api: call failed \(HTTP 500\): server broke for key \[redacted\] and \[redacted\] and \[redacted\] x+; its cost is unknown and the reservation is marked unknown\n$/);
  assert.ok(!r.stderr.includes(KEY) && !r.stderr.includes('AIzaSyOTHER') && !r.stderr.includes('ya29'));
  assert.ok(r.stderr.length < 400);
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

const GLUED = ['AIza', 'q'.repeat(24), 'ya29', '.', 'z'.repeat(20)].join('');
test('an OAuth token glued after an AIza run is redacted whole', () => withFixture({
  responder: () => [500, { error: { message: `boom ${GLUED} end` } }],
}, async (f) => {
  const r = await f.run(args());
  assert.match(r.stderr, /^gemini-api: call failed \(HTTP 500\): boom \[redacted\] end; /);
}));

test('a 429 is settled at zero and does not mark the account exhausted', () => withFixture({
  responder: () => [429, { error: { code: 429, status: 'RESOURCE_EXHAUSTED', message: 'slow down' } }],
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 1);
  assert.match(r.stderr, /^gemini-api: call failed \(HTTP 429\): slow down\n$/);
  const ledger = f.readLedger();
  assert.equal(onlyJob(ledger).actual_usd, '0.000000');
  assert.equal('exhausted_at' in ledger.accounts.A, false);
}));

test('a 400 is settled at zero', () => withFixture({
  responder: () => [400, { error: { message: 'bad request' } }],
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 1);
  assert.match(r.stderr, /^gemini-api: call failed \(HTTP 400\): bad request\n$/);
  assert.equal(onlyJob(f.readLedger()).actual_usd, '0.000000');
}));

test('a response cut at the token limit settles its cost, prints what exists and exits 1', () => withFixture({
  responder: () => [200, answer('partial', { finishReason: 'MAX_TOKENS' })],
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 1);
  assert.equal(r.stdout.trim(), 'partial');
  assert.match(r.stderr, /gemini-api: incomplete: MAX_TOKENS/);
  assert.equal(onlyJob(f.readLedger()).actual_usd, COST);
}));

const BIG = 'gemini-4-carbon';
const HOP = 32768;
const BIG_PRICES = apiPriceFor('gemini', BIG, PRICE_ROWS);
const thinkingHop = (token, { prompt = 1000, thoughts = HOP } = {}) => ({
  candidates: [{ finishReason: 'CONTINUATION', ...(token ? { continuationToken: token } : {}) }],
  usageMetadata: { promptTokenCount: prompt, thoughtsTokenCount: thoughts }, modelVersion: BIG, responseId: 'hop_1',
});
const bigArgs = (budget) => ['-p', 'say hello', '--model', BIG, '--max-budget-usd', budget, '--corpus', 'himmel-code', '--purpose', 'inference', '--effort', 'high', '--output-format', 'json'];
const usd = (input, output) => Number((input * BIG_PRICES.input + output * BIG_PRICES.output) / 1e6).toFixed(6);

test('a CONTINUATION response with no output is resumed with its token and every request is billed', () => withFixture({
  cap: '5.000000',
  responder: (_req, all) => [200, all.length === 1 ? thinkingHop('tok-1')
    : answer('the verdict', { usage: { promptTokenCount: 1200, candidatesTokenCount: 300, thoughtsTokenCount: 700 } })],
}, async (f) => {
  const r = await f.run(bigArgs('2.00'));
  assert.equal(r.code, 0, r.stderr);
  const out = JSON.parse(r.stdout);
  assert.equal(out.result, 'the verdict');
  assert.deepEqual(out.usage, { input_tokens: 2200, cached_input_tokens: 0, output_tokens: 300, reasoning_tokens: HOP + 700 });
  assert.equal(out.total_cost_usd, Number(usd(2200, HOP + 1000)));
  assert.equal(f.requests.length, 2);
  const [first, second] = f.requests.map((q) => q.body);
  assert.equal(first.generationConfig.maxOutputTokens, 65536);
  assert.deepEqual(second, { ...first, continuationToken: 'tok-1' });
  assert.equal(onlyJob(f.readLedger()).actual_usd, usd(2200, HOP + 1000));
}));

test('the output bound leaves room to pay the input again for the second request', () => withFixture({
  cap: '5.000000',
}, async (f) => {
  const r = await f.run(bigArgs('1.00'));
  assert.equal(r.code, 0, r.stderr);
  const inputs = 2 * (Buffer.byteLength('say hello') + 256) + HOP;
  assert.equal(f.requests[0].body.generationConfig.maxOutputTokens, Math.floor((1e6 - inputs * BIG_PRICES.input) / BIG_PRICES.output));
}));

test('a model that never continues keeps its whole output bound', () => withFixture({
  cap: '5.000000',
}, async (f) => {
  const r = await f.run(['-p', 'say hello', '--model', MODEL, '--max-budget-usd', '0.06', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r.code, 0, r.stderr);
  const inputs = Buffer.byteLength('say hello') + 256;
  assert.equal(f.requests[0].body.generationConfig.maxOutputTokens, Math.floor((6e7 - inputs * NANO.input) / NANO.output));
}));

test('a request the remaining budget cannot cover is not sent', () => withFixture({
  cap: '5.000000',
  responder: () => [200, thinkingHop('tok-1', { prompt: 60000 })],
}, async (f) => {
  const r = await f.run(bigArgs('1.00'));
  assert.equal(r.code, 1);
  assert.equal(f.requests.length, 1);
  assert.match(r.stderr, /^gemini-api: incomplete: CONTINUATION \(no visible output; 32768 thinking tokens; not resumed: the budget cannot cover another request\)\n$/);
  assert.equal(onlyJob(f.readLedger()).actual_usd, usd(60000, HOP));
}));

test('continuation stops after six requests', () => withFixture({
  cap: '5.000000',
  responder: (_req, all) => [200, thinkingHop(`tok-${all.length}`, { thoughts: 10 })],
}, async (f) => {
  const r = await f.run(bigArgs('2.00'));
  assert.equal(r.code, 1);
  assert.equal(f.requests.length, 6);
  assert.match(r.stderr, /incomplete: CONTINUATION \(.*not resumed: request limit reached\)/);
}));

test('a generation is not sent through fetch, which gives up after 300 s without response headers', () => withFixture({}, async (f) => {
  const preload = join(f.dir, 'no-long-fetch.mjs');
  writeFileSync(preload, `globalThis.fetch = async () => { throw new TypeError('fetch failed', { cause: { code: 'UND_ERR_HEADERS_TIMEOUT' } }); };\n`);
  const r = await f.run(args(), { preload });
  assert.equal(r.code, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'hello from the stub');
}));

test('a CONTINUATION without a token is reported, not resent', () => withFixture({
  cap: '5.000000',
  responder: () => [200, thinkingHop('')],
}, async (f) => {
  const r = await f.run(bigArgs('2.00'));
  assert.equal(r.code, 1);
  assert.equal(f.requests.length, 1);
  assert.match(r.stderr, /incomplete: CONTINUATION \(.*not resumed: no continuation token\)/);
}));

test('a resumed request that fails with a 500 leaves the reservation unknown', () => withFixture({
  cap: '5.000000',
  responder: (_req, all) => (all.length === 1 ? [200, thinkingHop('tok-1')] : [500, { error: { message: 'boom' } }]),
}, async (f) => {
  const r = await f.run(bigArgs('2.00'));
  assert.equal(r.code, 1);
  assert.match(r.stderr, /HTTP 500.*cost is unknown/);
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

test('a resumed request refused with a 429 settles what the earlier request cost', () => withFixture({
  cap: '5.000000',
  responder: (_req, all) => (all.length === 1 ? [200, thinkingHop('tok-1')] : [429, { error: { message: 'slow down' } }]),
}, async (f) => {
  const r = await f.run(bigArgs('2.00'));
  assert.equal(r.code, 1);
  assert.match(r.stderr, /HTTP 429/);
  assert.equal(onlyJob(f.readLedger()).actual_usd, usd(1000, HOP));
}));

test('a blocked prompt with usage settles its cost and exits 1', () => withFixture({
  responder: () => [200, { promptFeedback: { blockReason: 'SAFETY' }, usageMetadata: { promptTokenCount: 1000, totalTokenCount: 1000 } }],
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 1);
  assert.match(r.stderr, /gemini-api: blocked: SAFETY/);
  assert.equal(onlyJob(f.readLedger()).actual_usd, micro(1000 * NANO.input));
}));

test('a response with no usable usage leaves the reservation unknown', () => withFixture({
  responder: () => [200, { candidates: [{ content: { parts: [{ text: 'x' }] }, finishReason: 'STOP' }] }],
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 1);
  assert.match(r.stderr, /no usable usage/);
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

test('an unreachable server leaves the reservation unknown', () => withFixture({}, async (f) => {
  const r = await f.run(args(), { extraEnv: { HIMMEL_GEMINI_BASE_URL: 'http://127.0.0.1:1/v1beta' } });
  assert.equal(r.code, 1);
  assert.match(r.stderr, /cost is unknown/);
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

test('a timeout exits 124 and leaves the reservation unknown', () => withFixture({}, async (f) => {
  const hung = createServer(() => {});
  await new Promise((r) => hung.listen(0, '127.0.0.1', r));
  try {
    const r = await f.run(args(), { extraEnv: { HIMMEL_GEMINI_BASE_URL: `http://127.0.0.1:${hung.address().port}/v1beta`, HIMMEL_API_CALL_TIMEOUT_S: '1' } });
    assert.equal(r.code, 124);
    assert.equal(onlyJob(f.readLedger()).status, 'unknown');
  } finally { hung.closeAllConnections(); hung.close(); }
}));

const lines = (...prompts) => `${prompts.map((p, i) => JSON.stringify({ key: `k${i + 1}`, prompt: p })).join('\n')}\n`;
const inlined = (n, usage = USAGE) => ({
  name: 'batches/b1', done: true,
  metadata: { state: 'BATCH_STATE_SUCCEEDED' },
  response: { inlinedResponses: { inlinedResponses: Array.from({ length: n }, (_, i) => ({
    metadata: { key: `k${i + 1}` }, response: answer(`answer ${i + 1}`, { usage }) })) } },
});
function batchResponder(final) {
  let polls = 0;
  return (req) => {
    if (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')) return [200, { name: 'batches/b1', metadata: { state: 'BATCH_STATE_PENDING' } }];
    if (req.method === 'GET' && req.url === '/v1beta/batches/b1') {
      polls += 1;
      return polls < 2 ? [200, { name: 'batches/b1', done: false, metadata: { state: 'BATCH_STATE_RUNNING' } }] : [200, final];
    }
    return [404, { error: { message: 'not found' } }];
  };
}
const bargs = (file, extra = []) => ['--requests-file', file, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference', ...extra];
async function withBatch(opts, prompts, fn) {
  await withFixture(opts, async (f) => {
    const file = join(f.dir, 'in.jsonl');
    writeFileSync(file, typeof prompts === 'string' ? prompts : lines(...prompts));
    await fn(f, file);
  });
}
const BATCH_ONE = 1000 * NANO.bInput + 500 * NANO.bOutput;

test('batch: submits every request, polls to done, prints one result line per request and settles at the batch rate', () => withBatch({
  responder: batchResponder(inlined(2)),
}, ['first', 'second'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 0, r.stderr);
  assert.deepEqual(r.stdout.trim().split('\n').map((l) => JSON.parse(l)), [
    { key: 'k1', ok: true, result: 'answer 1' }, { key: 'k2', ok: true, result: 'answer 2' }]);
  const create = f.requests[0];
  assert.equal(create.method, 'POST');
  assert.equal(create.url, `/v1beta/models/${MODEL}:batchGenerateContent`);
  assert.equal(create.headers['x-goog-api-key'], KEY);
  assert.ok(!create.url.includes('key='));
  const reqs = create.body.batch.input_config.requests.requests;
  assert.equal(reqs.length, 2);
  assert.deepEqual(reqs[0].request.contents, [{ role: 'user', parts: [{ text: 'first' }] }]);
  assert.deepEqual(reqs[0].metadata, { key: 'k1' });
  const inputBound = Buffer.byteLength('first') + 256 + Buffer.byteLength('second') + 256;
  const each = Math.floor((10000000 - inputBound * NANO.bInput) / (2 * NANO.bOutput));
  assert.equal(reqs[0].request.generationConfig.maxOutputTokens, each);
  assert.ok(f.requests.slice(1).every((q) => q.method === 'GET' && q.headers['x-goog-api-key'] === KEY));
  assert.ok(f.requests.length >= 3);
  const job = onlyJob(f.readLedger());
  assert.equal(job.status, 'settled');
  assert.equal(job.actual_usd, micro(2 * BATCH_ONE));
  assert.equal(job.maximum_usd, '0.010000');
  assert.ok(!r.stdout.includes(KEY) && !r.stderr.includes(KEY));
}));

test('batch: the settled cost is half the standard price of the same usage without cached input', () => withBatch({
  responder: batchResponder(inlined(1, { promptTokenCount: 1000, candidatesTokenCount: 400, thoughtsTokenCount: 100 })),
}, ['one'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 0, r.stderr);
  assert.equal(onlyJob(f.readLedger()).actual_usd, micro((1000 * NANO.input + 500 * NANO.output) / 2));
}));

test('batch: an errored request prints ok false and costs nothing', () => withBatch({
  responder: batchResponder({ ...inlined(2), response: { inlinedResponses: { inlinedResponses: [
    { metadata: { key: 'k1' }, response: answer('answer 1') },
    { metadata: { key: 'k2' }, error: { code: 3, message: 'bad prompt' } }] } } }),
}, ['a', 'b'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 0, r.stderr);
  assert.deepEqual(r.stdout.trim().split('\n').map((l) => JSON.parse(l)), [
    { key: 'k1', ok: true, result: 'answer 1' }, { key: 'k2', ok: false, error: 'bad prompt' }]);
  assert.equal(onlyJob(f.readLedger()).actual_usd, micro(BATCH_ONE));
}));

test('batch: lane off, a missing key, a mode 644 key and an unpriced model refuse before any request', async () => {
  for (const [opts, run, want] of [
    [{}, { dropEnv: ['HIMMEL_API_LANE'] }, /api lane is OFF/],
    [{ key: false }, {}, /no key file/],
    [{ keyMode: 0o644 }, {}, /mode 600/],
  ]) {
    await withBatch(opts, ['x'], async (f, file) => {
      const r = await f.batch(bargs(file), run);
      assert.equal(r.code, 2);
      assert.match(r.stderr, want);
      assert.equal(f.requests.length, 0);
    });
  }
  await withBatch({}, ['x'], async (f, file) => {
    const r = await f.batch(['--requests-file', file, '--model', 'gemini-nope', '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
    assert.equal(r.code, 2);
    assert.match(r.stderr, /no price for model gemini-nope/);
    assert.equal(f.requests.length, 0);
  });
});

test('batch: an empty or malformed requests file and a stray flag refuse', async () => {
  for (const [text, want] of [['', /no requests/], ['not json\n', /line 1 is not/], [`${JSON.stringify({ key: 'a' })}\n`, /line 1 needs/],
    [lines('a').repeat(2), /duplicate key k1/]]) {
    await withBatch({}, text, async (f, file) => {
      const r = await f.batch(bargs(file));
      assert.equal(r.code, 2);
      assert.match(r.stderr, want);
      assert.equal(f.requests.length, 0);
    });
  }
  await withBatch({}, ['x'], async (f, file) => {
    const r = await f.batch(bargs(file, ['--dangerously-skip-permissions']));
    assert.equal(r.code, 2);
    assert.match(r.stderr, /unsupported flag/);
  });
});

test('batch: a budget over the account cap refuses and leaves nothing reserved', () => withBatch({ cap: '0.010000' }, ['x'], async (f, file) => {
  const r = await f.batch(['--requests-file', file, '--model', MODEL, '--max-budget-usd', '1', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r.code, 2);
  assert.match(r.stderr, /^gemini-batch: refused: ledger: (over-cap|insufficient-headroom)/);
  assert.equal(f.requests.length, 0);
  if (existsSync(f.ledger)) assert.equal(onlyJob(f.readLedger()).actual_usd, '0.000000');
}));

test('batch: a failed batch leaves the reservation unknown and exits 1', () => withBatch({
  responder: batchResponder({ name: 'batches/b1', done: true, metadata: { state: 'BATCH_STATE_FAILED' }, error: { code: 13, message: 'internal' } }),
}, ['x'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 1);
  assert.match(r.stderr, /gemini-batch: batch ended BATCH_STATE_FAILED/);
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

test('batch: a rejected key marks the account and exits 6', () => withBatch({
  responder: () => [403, { error: { code: 403, message: 'denied' } }],
}, ['x'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 6);
  assert.ok(Number.isInteger(f.readLedger().accounts.A.key_rejected_at));
  assert.equal(onlyJob(f.readLedger()).actual_usd, '0.000000');
}));

test('batch: a 500 on create is redacted and leaves the reservation unknown', () => withBatch({
  responder: () => [500, { error: { message: `boom ${KEY}` } }],
}, ['x'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 1);
  assert.match(r.stderr, /gemini-batch: create failed \(HTTP 500\): boom \[redacted\]; its cost is unknown/);
  assert.ok(!r.stderr.includes(KEY));
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

test('batch: a batch still running at the timeout is cancelled, exits 124 and stays unknown', () => withBatch({
  responder: (req) => (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')
    ? [200, { name: 'batches/b1' }]
    : [200, { name: 'batches/b1', done: false, metadata: { state: 'BATCH_STATE_RUNNING' } }]),
}, ['x'], async (f, file) => {
  const r = await f.batch(bargs(file), { extraEnv: { HIMMEL_API_CALL_TIMEOUT_S: '1' } });
  assert.equal(r.code, 124);
  assert.ok(f.requests.some((q) => q.method === 'POST' && q.url === '/v1beta/batches/b1:cancel'));
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

async function withRedirect(fn) {
  const hits = [];
  const other = createServer((req, res) => { hits.push(req.url); res.end('{}'); });
  await new Promise((r) => other.listen(0, '127.0.0.1', r));
  try { await fn(hits, [307, {}, { Location: `http://127.0.0.1:${other.address().port}/elsewhere` }]); } finally { other.close(); }
}

test('a redirect is never followed, so the key and the prompt go nowhere else', () => withRedirect((hits, redirect) => withFixture({
  responder: () => redirect,
}, async (f) => {
  const r = await f.run(args());
  assert.equal(r.code, 1);
  assert.equal(f.requests.length, 1);
  assert.deepEqual(hits, []);
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
})));

test('batch: a redirect is never followed', () => withRedirect((hits, redirect) => withBatch({
  responder: () => redirect,
}, ['x'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 1);
  assert.equal(f.requests.length, 1);
  assert.deepEqual(hits, []);
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
})));

test('an effort for a model that takes a thinking budget refuses before any request', () => withFixture({}, async (f) => {
  const r = await f.run(args(['--effort', 'low'], 'gemini-2.5-flash-lite'));
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: --effort is not supported for model gemini-2.5-flash-lite/);
  assert.equal(f.requests.length, 0);
}));

test('batch: a batch that answers fewer requests than were sent leaves the reservation unknown', () => withBatch({
  responder: batchResponder(inlined(1)),
}, ['a', 'b'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 1);
  assert.match(r.stderr, /gemini-batch: the batch answered 1 of 2 requests, not one per key; its cost is unknown/);
  assert.equal(r.stdout, '');
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

test('batch: an answer with neither a response nor an error leaves the reservation unknown', () => withBatch({
  responder: batchResponder({ ...inlined(1), response: { inlinedResponses: { inlinedResponses: [{ metadata: { key: 'k1' } }] } } }),
}, ['a'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 1);
  assert.match(r.stderr, /the answer for k1 carried neither a response nor an error; its cost is unknown/);
  assert.equal(onlyJob(f.readLedger()).status, 'unknown');
}));

test('batch: a cancel the API refuses is reported', () => withBatch({
  responder: (req) => (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')
    ? [200, { name: 'batches/b1' }]
    : req.url.endsWith(':cancel') ? [403, { error: { message: 'denied' } }]
      : [200, { name: 'batches/b1', done: false, metadata: { state: 'BATCH_STATE_RUNNING' } }]),
}, ['x'], async (f, file) => {
  const r = await f.batch(bargs(file), { extraEnv: { HIMMEL_API_CALL_TIMEOUT_S: '1' } });
  assert.equal(r.code, 124);
  assert.match(r.stderr, /the cancel request was refused \(HTTP 403\)/);
}));

test('batch: an inherited property name is not a flag', () => withBatch({}, ['x'], async (f, file) => {
  const r = await f.batch(['constructor', file]);
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: unsupported flag constructor/);
  assert.equal(f.requests.length, 0);
}));

test('price table note states only text rates are listed', () => {
  const note = readFileSync(join(HERE, '..', 'lanes', 'lib', 'model-prices.tsv'), 'utf8').split('\n').filter((l) => l.startsWith('#')).join(' ');
  assert.match(note, /only text rates\s+(#\s+)?are listed/i);
  assert.doesNotMatch(note, /billed per modality are left out/i);
});

test('missing --corpus or --purpose refuses before any reservation or request', () => withBatch({}, ['x'], async (f, file) => {
  for (const argv of [
    ['-p', 'hi', '--model', MODEL, '--max-budget-usd', '0.01', '--purpose', 'inference'],
    ['-p', 'hi', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code'],
  ]) {
    const r = await f.run(argv);
    assert.equal(r.code, 2);
    assert.match(r.stderr, /refused: --(corpus|purpose) is required/);
  }
  for (const argv of [
    ['--requests-file', file, '--model', MODEL, '--max-budget-usd', '0.01', '--purpose', 'inference'],
    ['--requests-file', file, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code'],
  ]) {
    const r = await f.batch(argv);
    assert.equal(r.code, 2);
    assert.match(r.stderr, /refused: --(corpus|purpose) is required/);
  }
  assert.equal(f.requests.length, 0);
  assert.equal(existsSync(f.ledger), false);
}));

test('denied corpus or purpose refuses before reservation with the station switch off', () => withBatch({}, ['x'], async (f, file) => {
  for (const [corpus, purpose] of [
    ['salus', 'inference'], ['luna-personal', 'inference'], ['voice-audio', 'inference'], ['gmail', 'inference'],
    ['himmel-code', 'extraction'], ['unknown-corpus', 'inference'], ['*', 'inference'], ['himmel-code', '*'],
  ]) {
    const r = await f.run(['-p', 'hi', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', corpus, '--purpose', purpose]);
    assert.equal(r.code, 2, `${corpus} x ${purpose}`);
    assert.match(r.stderr, /refused: egress/);
    const b = await f.batch(['--requests-file', file, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', corpus, '--purpose', purpose]);
    assert.equal(b.code, 2, `batch ${corpus} x ${purpose}`);
    assert.match(b.stderr, /refused: egress/);
  }
  assert.equal(f.requests.length, 0);
  assert.equal(existsSync(f.ledger), false);
}));

const PRIVATE_LEDGER = 'google-private-egress.jsonl';
const GOOGLE_BASE = 'https://generativelanguage.googleapis.com/v1beta';
const PROMPT_CANARY = 'invented_prompt_canary';
const SYSTEM_CANARY = 'invented_system_text_canary';
const PATH_CANARY = 'invented_system_path_canary';
const REQUEST_CANARY = 'invented_request_key_canary';
const privateLedger = (home) => join(home, '.himmel', PRIVATE_LEDGER);

for (const sender of ['api', 'batch']) {
  const isBatch = sender === 'batch';
  const provider = `google-gemini-${sender}`;
  for (const row of [
    { name: 'logs before the first request', corpora: ['salus'], code: 0 },
    { name: 'retains the line on provider failure', corpora: ['salus'], code: 1, fail: true },
    { name: 'allows two granted corpora', corpora: ['salus', 'gmail'], code: 0 },
    { name: 'logs a granted gmail corpus alone', corpora: ['gmail'], code: 0 },
    { name: 'refuses an existing ledger readable by others', corpora: ['salus'], code: 2, looseLedger: true },
    { name: 'refuses when the classifier stalls', corpora: ['himmel-code'], code: 2, stall: true },
    { name: 'logs granted and public corpora together', corpora: ['salus', 'himmel-code'], code: 0 },
    { name: 'refuses a denied corpus anywhere in the list', corpora: ['luna-personal', 'salus'], code: 2 },
    { name: 'refuses without a grant', corpora: ['salus'], code: 2, off: true },
    { name: 'refuses stt with a grant', corpora: ['salus'], purpose: 'stt', code: 2 },
    { name: 'refuses stt without a grant', corpora: ['salus'], purpose: 'stt', code: 2, off: true },
    { name: 'refuses voice-audio with a grant', corpora: ['voice-audio'], code: 2 },
    { name: 'refuses voice-audio without a grant', corpora: ['voice-audio'], code: 2, off: true },
    { name: 'refuses when the ledger cannot be appended', corpora: ['salus'], code: 2, unwritable: true },
    { name: 'refuses a symlink at the ledger path', corpora: ['salus'], code: 2, symlinkLedger: true },
    { name: 'refuses an undeclared marked file with a grant', corpora: ['himmel-code'], code: 2, markedFile: true },
    { name: 'refuses an undeclared marked file without a grant', corpora: ['himmel-code'], code: 2, markedFile: true, off: true },
    { name: 'refuses an undeclared marked cwd with a grant', corpora: ['himmel-code'], code: 2, markedCwd: true },
    { name: 'refuses an undeclared marked cwd without a grant', corpora: ['himmel-code'], code: 2, markedCwd: true, off: true },
    { name: 'allows a declared marked file and cwd with a grant', corpora: ['salus'], code: 0, markedFile: true, markedCwd: true },
    { name: 'refuses on classifier failure', corpora: ['himmel-code'], code: 2, crash: true },
    { name: 'allows public code without a private ledger line', corpora: ['himmel-code'], code: 0 },
  ]) {
    test(`${provider}: ${row.name}`, async () => {
      let ledgerPath;
      let atFirstRequest;
      const final = inlined(1);
      final.response.inlinedResponses.inlinedResponses[0].metadata.key = REQUEST_CANARY;
      const batch = batchResponder(final);
      await withFixture({ responder: (req, requests) => {
        if (requests.length === 1 && existsSync(ledgerPath)) atFirstRequest = readFileSync(ledgerPath, 'utf8');
        if (row.fail) return [500, { error: { message: 'invented provider failure' } }];
        return isBatch ? batch(req) : [200, answer()];
      } }, async (f) => {
        if (!row.off) grantFixtureHome(T, f.dir);
        ledgerPath = privateLedger(f.dir);
        if (row.unwritable) mkdirSync(ledgerPath);
        if (row.looseLedger) {
          mkdirSync(dirname(ledgerPath), { recursive: true });
          writeFileSync(ledgerPath, '', { mode: 0o644 });
          chmodSync(ledgerPath, 0o644);
        }
        const ledgerTarget = join(f.dir, 'invented-ledger-target');
        if (row.symlinkLedger) {
          writeFileSync(ledgerTarget, 'invented sentinel\n');
          symlinkSync(ledgerTarget, ledgerPath);
        }
        const marked = join(f.dir, 'invented-marked');
        mkdirSync(marked);
        writeFileSync(join(marked, '.salus'), '');
        const input = join(row.markedFile ? marked : f.dir, PATH_CANARY);
        writeFileSync(input, isBatch ? JSON.stringify({ key: REQUEST_CANARY, prompt: PROMPT_CANARY }) : SYSTEM_CANARY);
        const extraEnv = {};
        if (row.crash || row.stall) {
          const bin = join(f.dir, 'bin');
          mkdirSync(bin);
          const classifierStub = row.stall ? 'exec sleep 60' : 'exit 42';
          writeFileSync(join(bin, 'python3'), `#!/bin/sh\n[ "$1" = -I ] && ${classifierStub}\nexit 10\n`, { mode: 0o700 });
          extraEnv.PATH = `${bin}:${process.env.PATH}`;
        }
        const common = ['--model', MODEL, '--max-budget-usd', '0.01', '--purpose', row.purpose ?? 'inference',
          ...row.corpora.flatMap((corpus) => ['--corpus', corpus])];
        const opts = { cwd: row.markedCwd ? marked : f.dir, extraEnv, ...(row.stall ? { timeout: 30000 } : {}) };
        const result = isBatch ? await f.batch(['--requests-file', input, ...common], opts)
          : await f.run(['-p', PROMPT_CANARY, '--append-system-prompt-file', input, ...common], opts);
        assert.equal(result.code, row.code, result.stderr);
        if (row.code === 2) {
          assert.match(result.stderr, /refused: egress/);
          if (row.unwritable || row.symlinkLedger || row.looseLedger) assert.match(result.stderr, /ledger/);
          if (row.crash || row.stall) assert.match(result.stderr, /classifier/);
          assert.equal(f.requests.length, 0);
          assert.equal(existsSync(f.ledger), false);
          if (row.symlinkLedger) assert.equal(readFileSync(ledgerTarget, 'utf8'), 'invented sentinel\n');
          else if (row.looseLedger) assert.equal(readFileSync(ledgerPath, 'utf8'), '');
          else if (!row.unwritable) assert.equal(existsSync(ledgerPath), false);
          return;
        }
        assert.ok(f.requests.length > 0);
        if (!row.corpora.some((corpus) => ['salus', 'gmail'].includes(corpus))) {
          assert.equal(existsSync(ledgerPath), false);
          return;
        }
        assert.ok(atFirstRequest, 'the first request must follow the audit append');
        assert.equal(readFileSync(ledgerPath, 'utf8'), atFirstRequest);
        const line = JSON.parse(atFirstRequest);
        assert.deepEqual(Object.keys(line).sort(), ['account', 'bytes', 'corpora', 'host', 'items', 'job_id', 'kind', 'provider', 'purpose', 'source', 'ts', 'v']);
        assert.deepEqual(line.corpora, row.corpora);
        assert.equal(line.provider, provider);
        assert.equal(line.purpose, 'inference');
        assert.equal(line.account, 'A');
        assert.equal(line.bytes, Buffer.byteLength(PROMPT_CANARY) + (isBatch ? 0 : Buffer.byteLength(SYSTEM_CANARY)));
        assert.equal(line.items, 1);
        assert.deepEqual(Object.keys(f.readLedger().accounts.A.jobs), [line.job_id]);
        for (const canary of [PROMPT_CANARY, SYSTEM_CANARY, PATH_CANARY, REQUEST_CANARY, KEY]) {
          assert.ok(!atFirstRequest.includes(canary));
        }
      });
    });
  }

  for (const source of ['GLM override', 'caller HOME']) {
    for (const surface of ['input file', 'payload path']) {
      test(`${provider}: refuses a protected ${surface} listed only in ${source} with the switch off`, async () => {
        const final = inlined(1);
        final.response.inlinedResponses.inlinedResponses[0].metadata.key = REQUEST_CANARY;
        await withFixture({ responder: isBatch ? batchResponder(final) : undefined }, async (f) => {
          const protectedDir = join(f.dir, 'invented-protected');
          mkdirSync(protectedDir);
          const fromOverride = source === 'GLM override';
          const listDir = fromOverride ? join(f.dir, 'glm-override') : join(f.dir, '.config', 'claude-glm');
          mkdirSync(listDir, { recursive: true });
          writeFileSync(join(listDir, 'phi-roots'), `${protectedDir}\n`);

          const extraEnv = {};
          let preload;
          if (fromOverride) {
            extraEnv.CLAUDE_GLM_CONFIG_DIR = listDir;
          } else {
            const accountHome = mkdtempSync(join(T, 'account-'));
            mkdirSync(join(accountHome, '.claude', 'himmel'), { recursive: true });
            writeFileSync(join(accountHome, '.claude', 'himmel', '.env'), '');
            preload = join(f.dir, 'account-home.mjs');
            writeFileSync(preload, `import os from 'node:os'; os.userInfo = () => ({ homedir: ${JSON.stringify(accountHome)} });\n`);
            const loopbackOutsideStationSeam = f.base.replace('127.0.0.1', '127.1');
            extraEnv.HIMMEL_GEMINI_BASE_URL = loopbackOutsideStationSeam;
          }

          const file = join(surface === 'input file' ? protectedDir : f.dir, 'invented-input');
          const prompt = surface === 'payload path' ? `read ${join(protectedDir, 'invented-note')}` : PROMPT_CANARY;
          writeFileSync(file, isBatch ? JSON.stringify({ key: REQUEST_CANARY, prompt }) : SYSTEM_CANARY);
          const opts = { extraEnv, preload };
          const result = isBatch ? await f.batch(bargs(file), opts)
            : await f.run(['-p', prompt, ...args().slice(2), '--append-system-prompt-file', file], opts);

          assert.equal(result.code, 2, result.stderr);
          assert.match(result.stderr, /refused: egress denied/);
          assert.deepEqual(f.requests, []);
          assert.equal(existsSync(f.ledger), false);
          assert.equal(existsSync(privateLedger(f.dir)), false);
        });
      });
    }
  }
}

test('the pre-reservation path scan is exported under a name that says so, and checkEgress is gone', () => {
  assert.equal(typeof geminiApi.preReservationPathScan, 'function');
  assert.equal(geminiApi.checkEgress, undefined);
});

const admitOptions = (home, passwdHome, baseUrl = GOOGLE_BASE) => ({
  corpora: ['salus'], provider: 'google-gemini-api', purpose: 'inference',
  account: 'A', bytes: 42, items: 1, jobId: 'invented-job',
  baseUrl, inputDirs: [home], env: { HOME: home, PATH: process.env.PATH },
  passwdHome, refuse: (reason) => { throw new Error(reason); },
});

test('private admission ignores a planted HOME for the built-in Google endpoint', async () => {
  const home = mkdtempSync(join(T, 'planted-'));
  const passwdHome = mkdtempSync(join(T, 'account-'));
  grantFixtureHome(T, home);
  assert.throws(() => admitPrivate(admitOptions(home, passwdHome)), /station grant/);
  assert.equal(existsSync(privateLedger(home)), false);
  assert.equal(existsSync(privateLedger(passwdHome)), false);
});

for (const harness of ['claude-codex', 'claude-glm']) {
  test(`private admission checks the account's ${harness} roots despite caller overrides`, async () => {
    const home = mkdtempSync(join(T, 'planted-'));
    const passwdHome = mkdtempSync(join(T, 'account-'));
    const dir = join(passwdHome, '.config', harness);
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'phi-roots'), `${home}\n`);
    const opts = admitOptions(home, passwdHome);
    opts.corpora = ['himmel-code'];
    if (harness === 'claude-glm') opts.env.CLAUDE_GLM_CONFIG_DIR = home;
    assert.throws(() => admitPrivate(opts), /marked.*salus/);
  });
}

test('private admission restricts the endpoint even with a valid account grant', async () => {
  const home = mkdtempSync(join(T, 'planted-'));
  const passwdHome = mkdtempSync(join(T, 'account-'));
  grantFixtureHome(T, passwdHome);
  const ledger = privateLedger(passwdHome);
  for (const url of [
    'http://127.0.0.1.evil.example', 'http://127.0.0.1@evil.example',
    'http://localhost:1', 'http://[::1]:1', 'http://generativelanguage.googleapis.com/v1beta',
    'https://generativelanguage.googleapis.com.evil.example/v1beta',
    'https://user@generativelanguage.googleapis.com/v1beta',
  ]) {
    assert.throws(() => admitPrivate(admitOptions(home, passwdHome, url)), /base URL/, url);
    assert.equal(existsSync(ledger), false, url);
  }
  admitPrivate(admitOptions(home, passwdHome));
  assert.equal(JSON.parse(readFileSync(ledger, 'utf8')).job_id, 'invented-job');
});

test('a salus-corpus payload refuses even with --corpus himmel-code before any reservation', () => withFixture({}, async (f) => {
  const salusDir = join(f.dir, 'clinic');
  mkdirSync(salusDir, { recursive: true });
  writeFileSync(join(salusDir, '.salus'), '');
  const salusNote = join(salusDir, 'patient.md');
  writeFileSync(salusNote, 'private chart');
  const phiConf = join(f.dir, '.config', 'himmel', 'phi');
  mkdirSync(phiConf, { recursive: true });
  const phiRoot = join(f.dir, 'phi-vault');
  mkdirSync(phiRoot, { recursive: true });
  writeFileSync(join(phiConf, 'phi-roots'), `${phiRoot}\n`);

  const r1 = await f.run(['-p', `summarize ${salusNote}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r1.code, 2, r1.stderr);
  assert.match(r1.stderr, /refused: egress/);

  const r2 = await f.run(['-p', `read ${join(phiRoot, 'note.md')}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r2.code, 2, r2.stderr);
  assert.match(r2.stderr, /refused: egress/);

  const r3 = await f.run(['-p', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference'], { stdin: '---\nrepo: salus\n---\nbody' });
  assert.equal(r3.code, 2, r3.stderr);
  assert.match(r3.stderr, /refused: egress/);

  const r4 = await f.run(args(['--append-system-prompt-file', salusNote]));
  assert.equal(r4.code, 2, r4.stderr);
  assert.match(r4.stderr, /refused: egress/);

  const batchFile = join(f.dir, 'salus-batch.jsonl');
  writeFileSync(batchFile, lines(`see ${salusNote}`));
  const r5 = await f.batch(bargs(batchFile));
  assert.equal(r5.code, 2, r5.stderr);
  assert.match(r5.stderr, /refused: egress/);

  const spacedSalus = join(f.dir, 'my clinic');
  mkdirSync(spacedSalus, { recursive: true });
  writeFileSync(join(spacedSalus, '.salus'), '');
  const spacedNote = join(spacedSalus, 'chart 1.md');
  writeFileSync(spacedNote, 'private');
  const r6 = await f.run(['-p', `check "${spacedNote}" now`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r6.code, 2, r6.stderr);
  assert.match(r6.stderr, /refused: egress/);

  const salusSub = join(salusDir, 'nested');
  mkdirSync(salusSub, { recursive: true });
  const pubDir = join(f.dir, 'public');
  mkdirSync(pubDir, { recursive: true });
  symlinkSync(salusSub, join(pubDir, 'jump'));
  const r7 = await f.run(args(['--append-system-prompt-file', `${pubDir}/jump/../patient.md`]));
  assert.equal(r7.code, 2, r7.stderr);
  assert.match(r7.stderr, /refused: egress/);

  const aposSalus = join(f.dir, "O'Brien clinic");
  mkdirSync(aposSalus, { recursive: true });
  writeFileSync(join(aposSalus, '.salus'), '');
  const aposNote = join(aposSalus, 'chart.md');
  writeFileSync(aposNote, 'private');
  const r8 = await f.run(['-p', `check "${aposNote}" now`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r8.code, 2, r8.stderr);
  assert.match(r8.stderr, /refused: egress/);

  const r8b = await f.run(['-p', `say "don't" then '${spacedNote}'`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r8b.code, 2, r8b.stderr);
  assert.match(r8b.stderr, /refused: egress/);

  const r8c = await f.run(['-p', `don't read "${aposNote}"`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(r8c.code, 2, r8c.stderr);
  assert.match(r8c.stderr, /refused: egress/);

  const bsPhi = join(f.dir, 'phi\\vault');
  mkdirSync(bsPhi, { recursive: true });
  writeFileSync(join(phiConf, 'phi-roots'), `${phiRoot}\n${bsPhi}\n`);
  const bsNote = join(bsPhi, 'record.md');
  writeFileSync(bsNote, 'private');
  const r9 = await f.run(args(['--append-system-prompt-file', bsNote]));
  assert.equal(r9.code, 2, r9.stderr);
  assert.match(r9.stderr, /refused: egress/);

  assert.equal(f.requests.length, 0);
  assert.equal(existsSync(f.ledger), false);
}));

test('HIMMEL_GEMINI_BASE_URL refuses non-loopback hosts, userinfo, and query strings before any reservation', () => withBatch({}, ['x'], async (f, file) => {
  for (const bad of [
    'https://evil.example/v1beta',
    'http://127.0.0.1@evil.example/v1beta',
    'http://127.0.0.1:1234/v1beta?key=x',
    'ftp://127.0.0.1/v1beta',
    'not a url',
  ]) {
    const r = await f.run(args(), { extraEnv: { HIMMEL_GEMINI_BASE_URL: bad } });
    assert.equal(r.code, 2, bad);
    assert.match(r.stderr, /refused: HIMMEL_GEMINI_BASE_URL/);
    const b = await f.batch(bargs(file), { extraEnv: { HIMMEL_GEMINI_BASE_URL: bad } });
    assert.equal(b.code, 2, `batch ${bad}`);
    assert.match(b.stderr, /refused: HIMMEL_GEMINI_BASE_URL/);
  }
  assert.equal(f.requests.length, 0);
  assert.equal(existsSync(f.ledger), false);
}));

test('a symlinked key file is refused without following the symlink', () => withFixture({ key: false }, async (f) => {
  const realKey = join(f.dir, 'real-key.env');
  writeFileSync(realKey, `GEMINI_API_KEY=${KEY}\n`);
  chmodSync(realKey, 0o600);
  symlinkSync(realKey, join(f.dir, 'key-A.env'));
  const r = await f.run(args());
  assert.equal(r.code, 2);
  assert.match(r.stderr, /refused: key file for account A is a symlink|not a regular file/);
  assert.equal(f.requests.length, 0);
  assert.equal(existsSync(f.ledger), false);

  const dirPath = join(f.dir, 'not-a-file');
  mkdirSync(dirPath, { recursive: true });
  const rSys = await f.run([...args(), '--append-system-prompt-file', dirPath]);
  assert.equal(rSys.code, 2);
  assert.match(rSys.stderr, /refused: --append-system-prompt-file is not a regular file/);

  const rBatch = await f.batch(bargs(dirPath));
  assert.equal(rBatch.code, 2);
  assert.match(rBatch.stderr, /refused: --requests-file is not a regular file/);

  const badUtf8 = join(f.dir, 'bad-utf8.txt');
  writeFileSync(badUtf8, Buffer.from([0xff, 0xfe, 0xfd]));
  const rBadUtf8 = await f.run([...args(), '--append-system-prompt-file', badUtf8]);
  assert.equal(rBadUtf8.code, 2);
  assert.match(rBadUtf8.stderr, /refused: --append-system-prompt-file is not valid UTF-8/);
}));

test('Google roster requires top-level enforce_budget true', async () => {
  await withFixture({ enforceBudget: false }, async (f) => {
    const r = await f.run(args());
    assert.equal(r.code, 2);
    assert.match(r.stderr, /refused: roster: enforce_budget must be true/);
    assert.equal(f.requests.length, 0);
  });
  await withFixture({ enforceBudget: null }, async (f) => {
    const r = await f.run(args());
    assert.equal(r.code, 2);
    assert.match(r.stderr, /refused: roster: enforce_budget must be true/);
    assert.equal(f.requests.length, 0);
  });
  await withFixture({ enforceBudget: null }, async (f) => {
    const cfgPath = join(f.dir, 'config.json');
    const cfg = JSON.parse(readFileSync(cfgPath, 'utf8'));
    cfg.accounts.A.enforce_budget = true;
    writeFileSync(cfgPath, JSON.stringify(cfg));
    const r = await f.run(args());
    assert.equal(r.code, 2);
    assert.match(r.stderr, /refused: roster: enforce_budget must be true/);
    assert.equal(f.requests.length, 0);
  });
});

for (const cap of ['0', '0.000000', '-1', 'invalid']) {
  test(`Google roster refuses cap_usd ${cap} before sending a request`, () => withFixture({ cap, enforceBudget: true }, async (f) => {
    const r = await f.run(args());
    assert.equal(r.code, 2, r.stderr);
    assert.match(r.stderr, cap.startsWith('0') ? /refused: --max-budget-usd must be positive/ : /refused: roster: invalid-money/);
    assert.equal(f.requests.length, 0);
  }));
}

for (const cap of ['75.000000', '125.000000']) {
  test(`Google roster accepts cap_usd ${cap}`, () => withFixture({ cap, enforceBudget: true }, async (f) => {
    const r = await f.run(args());
    assert.equal(r.code, 0, r.stderr);
    assert.equal(f.requests.length, 1);
  }));
}

test('batch: reserves as batch kind with intent, persists provider batch name on create, and blocks duplicate unsettled intent', async () => {
  let midJob = null;
  let fRef;
  await withBatch({
    responder: (req) => {
      if (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')) {
        const pre = onlyJob(fRef.readLedger());
        assert.equal(pre.kind, 'batch');
        assert.ok(typeof pre.intent === 'string' && pre.intent.length > 0);
        assert.equal(pre.operation_id, undefined);
        return [200, { name: 'batches/b-persist-1', metadata: { state: 'BATCH_STATE_PENDING' } }];
      }
      if (req.method === 'GET' && req.url === '/v1beta/batches/b-persist-1') {
        midJob = onlyJob(fRef.readLedger());
        return [200, { ...inlined(1), name: 'batches/b-persist-1' }];
      }
      return [404, { error: { message: 'not found' } }];
    },
  }, ['one'], async (f, file) => {
    fRef = f;
    const r = await f.batch(bargs(file));
    assert.equal(r.code, 0, r.stderr);
    assert.equal(midJob.kind, 'batch');
    assert.equal(midJob.operation_id, 'batches/b-persist-1');
    assert.equal(onlyJob(f.readLedger()).operation_id, 'batches/b-persist-1');
  });

  await withBatch({
    responder: (req) => (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')
      ? [200, { name: 'batches/b-stuck' }]
      : [200, { name: 'batches/b-stuck', done: false, metadata: { state: 'BATCH_STATE_RUNNING' } }]),
  }, ['dup-prompt'], async (f, file) => {
    const first = await f.batch(bargs(file), { extraEnv: { HIMMEL_API_CALL_TIMEOUT_S: '1' } });
    assert.equal(first.code, 124);
    assert.equal(onlyJob(f.readLedger()).operation_id, 'batches/b-stuck');
    const beforeCount = f.requests.length;
    const second = await f.batch(['--requests-file', file, '--model', MODEL, '--max-budget-usd', '0.02', '--corpus', 'himmel-code', '--purpose', 'inference']);
    assert.equal(second.code, 2, second.stderr);
    assert.match(second.stderr, /refused: ledger: duplicate-intent/);
    assert.equal(f.requests.length, beforeCount);
  });
});

test('batch: a rejected key during polling marks key-rejected, keeps reservation unknown, and exits 6', () => withBatch({
  responder: (req) => {
    if (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')) return [200, { name: 'batches/b-poll-key' }];
    return [403, { error: { code: 403, message: 'denied on poll' } }];
  },
}, ['x'], async (f, file) => {
  const r = await f.batch(bargs(file));
  assert.equal(r.code, 6, r.stderr);
  assert.match(r.stderr, /gemini-batch: account A rejected the key/);
  const ledger = f.readLedger();
  assert.ok(Number.isInteger(ledger.accounts.A.key_rejected_at));
  assert.equal(onlyJob(ledger).status, 'unknown');
  assert.equal(onlyJob(ledger).operation_id, 'batches/b-poll-key');
}));

test('batch: deletes any files/ reference in a response in finally and reports a failed DELETE on stderr', async () => {
  await withBatch({
    responder: (req) => {
      if (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')) return [200, { name: 'batches/b-file-ok' }];
      if (req.method === 'GET' && req.url === '/v1beta/batches/b-file-ok') {
        const done = inlined(1);
        done.response.responsesFile = 'files/out-ok-1';
        return [200, done];
      }
      if (req.method === 'DELETE' && req.url === '/v1beta/files/out-ok-1') return [200, {}];
      return [404, { error: { message: 'not found' } }];
    },
  }, ['one'], async (f, file) => {
    const r = await f.batch(bargs(file));
    assert.equal(r.code, 0, r.stderr);
    assert.ok(f.requests.some((q) => q.method === 'DELETE' && q.url === '/v1beta/files/out-ok-1' && q.headers['x-goog-api-key'] === KEY));
    assert.doesNotMatch(r.stderr, /failed to delete Gemini file/);
  });

  await withBatch({
    responder: (req) => {
      if (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')) return [200, { name: 'batches/b-file-fail' }];
      if (req.method === 'GET' && req.url === '/v1beta/batches/b-file-fail') {
        const done = inlined(1);
        done.response.responsesFile = 'files/out-fail-1';
        done.metadata.inputConfig = { fileName: 'files/unowned-input-1' };
        return [200, done];
      }
      if (req.method === 'DELETE' && req.url === '/v1beta/files/out-fail-1') return [500, { error: { message: `cannot delete ${KEY}` } }];
      return [404, { error: { message: 'not found' } }];
    },
  }, ['one'], async (f, file) => {
    const r = await f.batch(bargs(file));
    assert.equal(r.code, 0, r.stderr);
    assert.ok(f.requests.some((q) => q.method === 'DELETE' && q.url === '/v1beta/files/out-fail-1'));
    assert.ok(!f.requests.some((q) => q.method === 'DELETE' && q.url === '/v1beta/files/unowned-input-1'));
    assert.match(r.stderr, /gemini-batch: warning: failed to delete Gemini file files\/out-fail-1 \(HTTP 500\)/);
    assert.ok(!r.stderr.includes(KEY));
  });

  await withBatch({
    responder: (req) => {
      if (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')) return [200, { name: 'batches/b-file-unsettled' }];
      if (req.method === 'GET' && req.url === '/v1beta/batches/b-file-unsettled') {
        return [200, { name: 'batches/b-file-unsettled', done: true, metadata: { state: 'BATCH_STATE_SUCCEEDED' },
          response: { responsesFile: 'files/keep-for-reconcile' } }];
      }
      return [404, { error: { message: 'not found' } }];
    },
  }, ['one'], async (f, file) => {
    const r = await f.batch(bargs(file));
    assert.equal(r.code, 1, r.stderr);
    assert.ok(!f.requests.some((q) => q.method === 'DELETE'));
    assert.match(r.stderr, /keeping Gemini file files\/keep-for-reconcile for reconciliation/);
    assert.equal(onlyJob(f.readLedger()).status, 'unknown');
  });

  await withBatch({
    responder: (req) => {
      if (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')) {
        return [400, { error: { code: 400, message: 'bad request' }, response: { responsesFile: 'files/not-ours-400' } }];
      }
      return [404, { error: { message: 'not found' } }];
    },
  }, ['one'], async (f, file) => {
    const r = await f.batch(bargs(file));
    assert.equal(r.code, 1, r.stderr);
    assert.ok(!f.requests.some((q) => q.method === 'DELETE'));
    assert.equal(onlyJob(f.readLedger()).status, 'settled');
  });
});

test('egress bounded path scan handles nested quotes, 8 MiB spaces, candidate cap, BOM preservation, and plain prompts', () => withFixture({}, async (f) => {
  const spacedDir = join(f.dir, 'my clinic');
  mkdirSync(spacedDir, { recursive: true });
  writeFileSync(join(spacedDir, '.salus'), '');
  const spacedNote = join(spacedDir, 'chart 1.md');
  writeFileSync(spacedNote, 'private');

  const aposDir = join(f.dir, "O'Brien clinic");
  mkdirSync(aposDir, { recursive: true });
  writeFileSync(join(aposDir, '.salus'), '');
  const aposNote = join(aposDir, 'chart.md');
  writeFileSync(aposNote, 'private');

  const rSpaced = await f.run(['-p', `check ${spacedNote} please`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rSpaced.code, 2, rSpaced.stderr);
  assert.match(rSpaced.stderr, /refused: egress/);

  const rNestedDouble = await f.run(['-p', `say 'outer "${aposNote}" suffix'`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rNestedDouble.code, 2, rNestedDouble.stderr);
  assert.match(rNestedDouble.stderr, /refused: egress/);

  const rOuterOpen = await f.run(['-p', `say 'outer "open' "${aposNote}"`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rOuterOpen.code, 2, rOuterOpen.stderr);
  assert.match(rOuterOpen.stderr, /refused: egress/);

  const rInsideSingle = await f.run(['-p', `say "don't" then '${aposNote}'`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rInsideSingle.code, 2, rInsideSingle.stderr);
  assert.match(rInsideSingle.stderr, /refused: egress/);

  const manyPaths = Array.from({ length: 20005 }, (_, i) => `/p/${i}`).join('\n');
  const rCap = await f.run(['-p', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference'], { stdin: manyPaths });
  assert.equal(rCap.code, 2, rCap.stderr);
  assert.match(rCap.stderr, /refused: egress: too many path candidates/);

  const t0 = Date.now();
  const spacesPrompt = `/opt/ok${' '.repeat(8 * 1024 * 1024 - 16)}`;
  const rSpaces = await f.run(['-p', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference'], { stdin: spacesPrompt, timeout: 5000 });
  const elapsedMs = Date.now() - t0;
  assert.equal(rSpaces.code, 2, rSpaces.stderr);
  assert.match(rSpaces.stderr, /budget too small/);
  assert.ok(elapsedMs < 5000, `8 MiB spaces took ${elapsedMs}ms`);

  assert.equal(f.requests.length, 0);
  assert.equal(existsSync(f.ledger), false);

  const bomFile = join(f.dir, 'bom-sys.txt');
  writeFileSync(bomFile, Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from('be brief')]));
  const rPlain = await f.run(['-p', 'hello plain prompt with no paths', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference', '--append-system-prompt-file', bomFile]);
  assert.equal(rPlain.code, 0, rPlain.stderr);
  assert.equal(rPlain.stdout, 'hello from the stub\n');
  assert.equal(f.requests[0].body.systemInstruction.parts[0].text, '\uFEFFbe brief');
}));

test('egress F1-F5: delimiters, home expansions, .salus-profile, dotenv/default roots, cwd, positive control, and 2 MiB linear timing', () => withFixture({}, async (f) => {
  const salusProf = join(f.dir, 'prof-vault');
  mkdirSync(salusProf, { recursive: true });
  writeFileSync(join(salusProf, '.salus-profile'), '');
  const profNote = join(salusProf, 'record.md');
  writeFileSync(profNote, 'private');

  for (const prompt of [
    `check ${profNote}`,
    `-I${profNote}`,
    `foo\\n${profNote}`,
    `foo\\t${profNote}`,
    `user@${profNote}`,
    `x+${profNote}`,
    `x-${profNote}`,
    `key:${profNote}`,
    `fn())${profNote}`,
    '$HOME/prof-vault/record.md',
    '${HOME}/prof-vault/record.md',
    '@~/prof-vault/record.md',
    `see ${f.dir}/.salus-profile`,
  ]) {
    const r = await f.run(['-p', prompt, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
    assert.equal(r.code, 2, `${prompt}: ${r.stderr}`);
    assert.match(r.stderr, /refused: egress/, prompt);
  }

  const phiConf = join(f.dir, '.config', 'himmel', 'phi');
  mkdirSync(phiConf, { recursive: true });
  const phiVault = join(f.dir, 'phi-root-f3');
  mkdirSync(phiVault, { recursive: true });
  writeFileSync(join(phiConf, 'phi-roots'), `${phiVault}\n`);

  const rPhiHit = await f.run(['-p', `read ${join(phiVault, 'x.md')}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rPhiHit.code, 2, rPhiHit.stderr);
  assert.match(rPhiHit.stderr, /refused: egress/);

  const rCodeCtrl = await f.run(['-p', 'a / b\n// comment\n*/\n~/', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rCodeCtrl.code, 0, rCodeCtrl.stderr);
  assert.equal(f.requests.length, 1);

  const rCwdHit = await f.run(args(), { cwd: salusProf });
  assert.equal(rCwdHit.code, 2, rCwdHit.stderr);
  assert.match(rCwdHit.stderr, /refused: egress/);
  const cleanCwd = join(f.dir, 'clean-cwd');
  mkdirSync(cleanCwd, { recursive: true });
  const rCwdCtrl = await f.run(args(), { cwd: cleanCwd });
  assert.equal(rCwdCtrl.code, 0, rCwdCtrl.stderr);

  const defaultLuna = join(f.dir, 'Documents', 'luna');
  mkdirSync(join(defaultLuna, '.obsidian'), { recursive: true });
  const rLunaDef = await f.run(['-p', `open ${join(defaultLuna, 'journal.md')}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rLunaDef.code, 2, rLunaDef.stderr);
  assert.match(rLunaDef.stderr, /refused: egress/);

  const envFile = join(f.dir, '.claude', 'himmel', '.env');
  const dotLuna = join(f.dir, 'dotenv-luna');
  const dotHand = join(f.dir, 'dotenv-handover');
  mkdirSync(dotLuna, { recursive: true });
  mkdirSync(dotHand, { recursive: true });
  writeFileSync(envFile, `LUNA_VAULT_PATH=${dotLuna}\nHANDOVER_DIR=${dotHand}\n`);

  const rDotLuna = await f.run(['-p', `open ${join(dotLuna, 'note.md')}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rDotLuna.code, 2, rDotLuna.stderr);
  assert.match(rDotLuna.stderr, /refused: egress/);

  const project = join(f.dir, 'project');
  mkdirSync(join(project, '.himmel'), { recursive: true });
  execFileSync('git', ['init', '-q', project]);
  writeFileSync(join(project, '.himmel', 'project.conf.local'), `LUNA_VAULT_PATH=${project}\n`);
  const rOwnFile = await f.run(['-p', `open ${join(dotLuna, 'note.md')}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference'], { extraEnv: { GIT_DIR: join(project, '.git') } });
  assert.equal(rOwnFile.code, 2, 'a project\'s own file moved the vault for the fence');
  assert.match(rOwnFile.stderr, /refused: egress/);

  const rDotHand = await f.run(['-p', `open ${join(dotHand, 'state.md')}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(rDotHand.code, 2, rDotHand.stderr);
  assert.match(rDotHand.stderr, /refused: egress/);

  const rRootsCtrl = await f.run(args());
  assert.equal(rRootsCtrl.code, 0, rRootsCtrl.stderr);

  const rBadLuna = await f.run(args(), { extraEnv: { LUNA_VAULT_PATH: join(f.dir, 'missing-luna') } });
  assert.equal(rBadLuna.code, 2, rBadLuna.stderr);
  assert.match(rBadLuna.stderr, /refused: egress: luna root/);

  const rBadHand = await f.run(args(), { extraEnv: { HANDOVER_DIR: join(f.dir, 'missing-handover') } });
  assert.equal(rBadHand.code, 2, rBadHand.stderr);
  assert.match(rBadHand.stderr, /refused: egress: handover root/);

  writeFileSync(envFile, '');
  const dupFlood = '/a '.repeat(20005);
  const rDupCap = await f.run(['-p', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference'], { stdin: dupFlood });
  assert.equal(rDupCap.code, 2, rDupCap.stderr);
  assert.match(rDupCap.stderr, /refused: egress: too many path candidates/);

  for (const [label, body] of [
    ['2MiB-tag', `repo${' '.repeat(2 * 1024 * 1024)}`],
    ['2MiB-seg', 'a/'.repeat(1024 * 1024)],
    ['2MiB-punct', `/opt/ok${'.'.repeat(2 * 1024 * 1024)}`],
  ]) {
    const t0 = Date.now();
    const r = await f.run(['-p', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference'], { stdin: body, timeout: 5000 });
    const ms = Date.now() - t0;
    assert.equal(r.code, 2, `${label}: ${r.stderr}`);
    assert.match(r.stderr, /budget too small/, label);
    assert.ok(ms < 5000, `${label} took ${ms}ms`);
  }
}));

test('gemini-api exits 1 and keeps reservation held when settle fails after printing paid result (text and json)', async () => {
  for (const fmt of ['text', 'json']) {
    let cfgPath;
    await withFixture({
      responder: () => {
        const cfg = JSON.parse(readFileSync(cfgPath, 'utf8'));
        cfg.accounts.A.cycle_id = 'mutated-mid-call';
        writeFileSync(cfgPath, JSON.stringify(cfg));
        return [200, answer('paid output')];
      },
    }, async (f) => {
      cfgPath = join(f.dir, 'config.json');
      const r = await f.run(args(['--output-format', fmt]));
      assert.equal(r.code, 1, `${fmt}: ${r.stderr}`);
      assert.match(r.stderr, /ledger settle returned|ledger settlement failed/);
      if (fmt === 'json') assert.equal(JSON.parse(r.stdout).result, 'paid output');
      else assert.equal(r.stdout, 'paid output\n');
      assert.equal(onlyJob(f.readLedger()).status, 'reserved');
    });
  }
});

test('batch: create HTTP 408 and 409 keep the reservation unknown instead of settling at zero', async () => {
  for (const code of [408, 409]) {
    await withBatch({
      responder: () => [code, { error: { code, message: `status ${code}` } }],
    }, ['one'], async (f, file) => {
      const r = await f.batch(bargs(file));
      assert.equal(r.code, 1, `${code}: ${r.stderr}`);
      assert.match(r.stderr, /unknown/);
      assert.equal(onlyJob(f.readLedger()).status, 'unknown');
    });
  }
});

test('F3: luna cwd refused (classify luna loop)', () => withFixture({}, async (f) => {
  const luna = join(f.dir, 'f3-luna-cwd');
  const clean = join(f.dir, 'f3-clean-cwd');
  mkdirSync(luna, { recursive: true });
  mkdirSync(clean, { recursive: true });
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), `LUNA_VAULT_PATH=${luna}\n`);

  const hit = await f.run(args(), { cwd: luna });
  assert.equal(hit.code, 2, hit.stderr);
  assert.match(hit.stderr, /refused: egress denied \(working directory\): luna-personal/);

  const ctrl = await f.run(args(), { cwd: clean });
  assert.equal(ctrl.code, 0, ctrl.stderr);
}));

test('F3: luna --append-system-prompt-file and --requests-file refused (classify luna loop)', () => withFixture({}, async (f) => {
  const luna = join(f.dir, 'f3-luna-files');
  const clean = join(f.dir, 'f3-clean-files');
  mkdirSync(luna, { recursive: true });
  mkdirSync(clean, { recursive: true });
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), `LUNA_VAULT_PATH=${luna}\n`);

  const lunaSys = join(luna, 'sys.txt');
  writeFileSync(lunaSys, 'be brief\n');
  const hitSys = await f.run(args(['--append-system-prompt-file', lunaSys]));
  assert.equal(hitSys.code, 2, hitSys.stderr);
  assert.match(hitSys.stderr, /refused: egress denied \(input file\): luna-personal/);

  const lunaReq = join(luna, 'req.jsonl');
  writeFileSync(lunaReq, lines('one'));
  const hitBatch = await f.batch(bargs(lunaReq));
  assert.equal(hitBatch.code, 2, hitBatch.stderr);
  assert.match(hitBatch.stderr, /refused: egress denied \(input file\): luna-personal/);

  const cleanSys = join(clean, 'sys.txt');
  writeFileSync(cleanSys, 'be brief\n');
  const ctrl = await f.run(args(['--append-system-prompt-file', cleanSys]));
  assert.equal(ctrl.code, 0, ctrl.stderr);
}));

test('F3: luna ~/ and symlink prompt spellings refused (classify luna loop)', () => withFixture({}, async (f) => {
  const luna = join(f.dir, 'f3-luna-alias');
  const link = join(f.dir, 'f3-pub-link');
  mkdirSync(luna, { recursive: true });
  symlinkSync(luna, link);
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), `LUNA_VAULT_PATH=${luna}\n`);

  const hitTilde = await f.run(['-p', 'open ~/f3-luna-alias/note.md', '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(hitTilde.code, 2, hitTilde.stderr);
  assert.match(hitTilde.stderr, /refused: egress denied \(payload path\): luna-personal/);

  const hitLink = await f.run(['-p', `open ${join(link, 'note.md')}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(hitLink.code, 2, hitLink.stderr);
  assert.match(hitLink.stderr, /refused: egress denied \(payload path\): luna-personal/);

  const ctrl = await f.run(args());
  assert.equal(ctrl.code, 0, ctrl.stderr);
}));

test('F3: handover cwd and input files refused (classify handover loop)', () => withFixture({}, async (f) => {
  const hand = join(f.dir, 'f3-handover');
  const clean = join(f.dir, 'f3-clean-hand');
  mkdirSync(hand, { recursive: true });
  mkdirSync(clean, { recursive: true });
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), `HANDOVER_DIR=${hand}\n`);

  const hitCwd = await f.run(args(), { cwd: hand });
  assert.equal(hitCwd.code, 2, hitCwd.stderr);
  assert.match(hitCwd.stderr, /refused: egress denied \(working directory\): handover-state/);

  const handSys = join(hand, 'sys.txt');
  writeFileSync(handSys, 'be brief\n');
  const hitSys = await f.run(args(['--append-system-prompt-file', handSys]));
  assert.equal(hitSys.code, 2, hitSys.stderr);
  assert.match(hitSys.stderr, /refused: egress denied \(input file\): handover-state/);

  const handReq = join(hand, 'req.jsonl');
  writeFileSync(handReq, lines('one'));
  const hitBatch = await f.batch(bargs(handReq));
  assert.equal(hitBatch.code, 2, hitBatch.stderr);
  assert.match(hitBatch.stderr, /refused: egress denied \(input file\): handover-state/);

  const ctrl = await f.run(args(), { cwd: clean });
  assert.equal(ctrl.code, 0, ctrl.stderr);
}));

test('F3: literal absolute luna and handover prompt roots refused (survives classify deletion)', () => withFixture({}, async (f) => {
  const luna = join(f.dir, 'f3-lit-luna');
  const hand = join(f.dir, 'f3-lit-hand');
  mkdirSync(luna, { recursive: true });
  mkdirSync(hand, { recursive: true });
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), `LUNA_VAULT_PATH=${luna}\nHANDOVER_DIR=${hand}\n`);

  const litLuna = await f.run(['-p', `open ${luna}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(litLuna.code, 2, litLuna.stderr);
  assert.match(litLuna.stderr, /refused: egress/);

  const litHand = await f.run(['-p', `open ${hand}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(litHand.code, 2, litHand.stderr);
  assert.match(litHand.stderr, /refused: egress/);

  const ctrl = await f.run(args());
  assert.equal(ctrl.code, 0, ctrl.stderr);
}));

test('F3: substring-only luna prompt root refused (substring check 503-509)', () => withFixture({}, async (f) => {
  const luna = join(f.dir, 'f3-sub-luna');
  mkdirSync(luna, { recursive: true });
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), `LUNA_VAULT_PATH=${luna}\n`);

  const subOnlyLuna = await f.run(['-p', `prefix${luna}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(subOnlyLuna.code, 2, subOnlyLuna.stderr);
  assert.match(subOnlyLuna.stderr, /refused: egress/);

  const ctrl = await f.run(args());
  assert.equal(ctrl.code, 0, ctrl.stderr);
}));

test('F3: substring-only handover prompt root refused (substring check 510-514)', () => withFixture({}, async (f) => {
  const hand = join(f.dir, 'f3-sub-hand');
  mkdirSync(hand, { recursive: true });
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), `HANDOVER_DIR=${hand}\n`);

  const subOnlyHand = await f.run(['-p', `prefix${hand}`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(subOnlyHand.code, 2, subOnlyHand.stderr);
  assert.match(subOnlyHand.stderr, /refused: egress/);

  const ctrl = await f.run(args());
  assert.equal(ctrl.code, 0, ctrl.stderr);
}));

test('F3: unreadable dotenv file refused with exit 13 reason', (t) => {
  if (typeof process.getuid === 'function' && process.getuid() === 0) {
    t.skip('chmod 000 is readable by root');
    return;
  }
  return withFixture({}, async (f) => {
    const envFile = join(f.dir, '.claude', 'himmel', '.env');
    chmodSync(envFile, 0o000);
    try {
      const hit = await f.run(args());
      assert.equal(hit.code, 2, hit.stderr);
      assert.match(hit.stderr, /refused: egress: dotenv is unreadable/);
    } finally {
      chmodSync(envFile, 0o600);
    }
    const ctrl = await f.run(args());
    assert.equal(ctrl.code, 0, ctrl.stderr);
  });
});

test('F3: marker root followed by backslash-n escape refused', () => withFixture({}, async (f) => {
  const salusRoot = join(f.dir, 'f3-salus-root');
  const profRoot = join(f.dir, 'f3-prof-root');
  mkdirSync(salusRoot, { recursive: true });
  mkdirSync(profRoot, { recursive: true });
  writeFileSync(join(salusRoot, '.salus'), '');
  writeFileSync(join(profRoot, '.salus-profile'), '');

  const hitSalus = await f.run(['-p', `see ${salusRoot}\\nfoo`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(hitSalus.code, 2, hitSalus.stderr);
  assert.match(hitSalus.stderr, /refused: egress denied \(payload path\): salus/);

  const hitProf = await f.run(['-p', `see ${profRoot}\\nfoo`, '--model', MODEL, '--max-budget-usd', '0.01', '--corpus', 'himmel-code', '--purpose', 'inference']);
  assert.equal(hitProf.code, 2, hitProf.stderr);
  assert.match(hitProf.stderr, /refused: egress denied \(payload path\): salus/);

  const ctrl = await f.run(args());
  assert.equal(ctrl.code, 0, ctrl.stderr);
}));

const keepArgs = (extra = []) => ['-p', 'say hello', '--model', MODEL, '--max-budget-usd', '1', '--corpus', 'himmel-code', '--purpose', 'inference', ...extra];
const jobsOf = (f) => (existsSync(f.ledger) ? Object.keys(f.readLedger().accounts.A?.jobs ?? {}).length : 0);

test('QR1 --keep-headroom-usd refuses ledger: reserve-floor before any HTTP call and reserves at 26.50', async () => {
  await withFixture({ cap: '25.500000' }, async (f) => {
    const r = await f.run(keepArgs(['--keep-headroom-usd', '25']));
    assert.equal(r.code, 2);
    assert.match(r.stderr, /^gemini-api: refused: ledger: reserve-floor/);
    assert.equal(f.requests.length, 0);
    assert.equal(jobsOf(f), 0);
  });
  await withFixture({ cap: '26.500000' }, async (f) => {
    const r = await f.run(keepArgs(['--keep-headroom-usd', '25']));
    assert.equal(r.code, 0, r.stderr);
    assert.equal(f.requests.length, 1);
    assert.equal(onlyJob(f.readLedger()).maximum_usd, '1.000000');
  });
});

test('QR1 a malformed --keep-headroom-usd refuses before any reservation', () => withFixture({ cap: '26.500000' }, async (f) => {
  for (const bad of ['1.1234567', 'abc']) {
    const r = await f.run(keepArgs(['--keep-headroom-usd', bad]));
    assert.equal(r.code, 2);
    assert.match(r.stderr, /refused: --keep-headroom-usd/);
  }
  assert.equal(f.requests.length, 0);
  assert.equal(jobsOf(f), 0);
}));

test('QR2 without --keep-headroom-usd the lane reserves into the reserve as before', () => withFixture({ cap: '25.500000' }, async (f) => {
  const r = await f.run(keepArgs());
  assert.equal(r.code, 0, r.stderr);
  assert.equal(f.requests.length, 1);
}));

const PROBE_HEAD = 'a'.repeat(40);
const PROBE_NOW = Date.parse('2026-12-13T12:00:00Z');
const PROBE_MODEL = 'gemini-2.5-flash-lite';

function probeEnv(f) {
  const dir = join(f.dir, 'budget');
  budget.init(dir, PROBE_NOW);
  budget.reserve(dir, { run: 'run-1', head: PROBE_HEAD, providers: ['gemini'] }, PROBE_NOW);
  return { HIMMEL_API_KIND: 'probe', HIMMEL_PROBE_RUN: 'run-1', HIMMEL_PROBE_HEAD: PROBE_HEAD, HIMMEL_PROBE_BUDGET_DIR: dir, HIMMEL_PROBE_NOW: String(PROBE_NOW) };
}
const probeArgs = (usd = '0.0025') => ['-p', 'reply NONCE', '--model', PROBE_MODEL, '--max-budget-usd', usd, '--corpus', 'himmel-code', '--purpose', 'inference', '--output-format', 'json'];
const probeClaim = (f) => Object.values(JSON.parse(readFileSync(join(f.dir, 'budget', 'ledger.json'), 'utf8')).runs['run-1'].lines.gemini.claims)[0];
const good = (over = {}) => ({ ...answer('NONCE', { usage: { promptTokenCount: 20, candidatesTokenCount: 5 } }), modelVersion: PROBE_MODEL, ...over });

test('probe: 64-token body cap, job id, returned model and a settled claim', () => withFixture({ responder: () => [200, good()] }, async (f) => {
  const r = await f.run(probeArgs(), { extraEnv: probeEnv(f) });
  assert.equal(r.code, 0, r.stderr);
  assert.equal(f.requests[0].body.generationConfig.maxOutputTokens, 64);
  assert.match(JSON.parse(r.stdout).job_id, /^gemini-/);
  assert.equal(probeClaim(f).status, 'settled');
}));

const continued = good({ candidates: [{ content: { parts: [{ text: 'N' }] }, finishReason: 'CONTINUATION', continuationToken: 't1' }] });
for (const [name, reply, code] of [
  ['401', [401, { error: { message: 'no' } }], 6],
  ['403', [403, { error: { message: 'forbidden' } }], 6],
  ['429', [429, { error: { message: 'quota' } }], 1],
  ['5xx', [503, 'busy'], 1],
  ['redirect', [307, '', { location: 'http://127.0.0.1:1/x' }], 1],
  ['continuation', [200, continued], 1],
  ['malformed success', [200, 'not json'], 1],
  ['missing usage', [200, good({ usageMetadata: undefined })], 1],
  ['wrong model', [200, good({ modelVersion: 'gemini-3.1-flash-lite' })], 1],
  ['no model', [200, good({ modelVersion: undefined })], 1],
  ['no response id', [200, good({ responseId: undefined })], 1],
]) {
  test(`probe: ${name} exits ${code} after one request, prints no result and retains both reservations`, () => withFixture({ responder: () => reply }, async (f) => {
    const r = await f.run(probeArgs(), { extraEnv: probeEnv(f) });
    assert.equal(r.code, code, r.stderr);
    assert.equal(r.stdout, '');
    assert.equal(f.requests.length, 1);
    assert.equal(onlyJob(f.readLedger()).status, 'unknown');
    assert.equal(probeClaim(f).status, 'unknown');
  }));
}

test('probe: over budget or with no reserved run sends nothing', () => withFixture({}, async (f) => {
  const env = probeEnv(f);
  for (const [usd, extra] of [['0.0026', env], ['0.0025', { ...env, HIMMEL_PROBE_RUN: 'other' }]]) {
    const r = await f.run(probeArgs(usd), { extraEnv: extra });
    assert.equal(r.code, 2, r.stderr);
  }
  assert.equal(f.requests.length, 0);
}));

function toolArgs(f, text = 'pinned') {
  const git = (...a) => gitClean(['-c', 'commit.gpgsign=false', ...a], { cwd: f.dir, encoding: 'utf8' }).trim();
  git('init', '-q');
  writeFileSync(join(f.dir, 'code'), text);
  git('add', 'code');
  git('-c', 'user.name=test', '-c', 'user.email=test@example.test', 'commit', '-qm', 'fixture');
  writeFileSync(join(f.dir, 'code'), 'uncommitted');
  return args(['--output-format', 'json', '--tools', 'Read,Glob,Grep', '--tool-root', f.dir, '--tool-ref', git('rev-parse', 'HEAD')]);
}

function readRequest() {
  const data = answer('intermediate');
  data.candidates[0].content.parts.push({ thoughtSignature: 'opaque', functionCall: { id: 'fc1', name: 'Read', args: { path: 'code' } } });
  return data;
}

test('tool rounds keep signatures, shrink the budget and settle one job', () => withFixture({
  responder: ({ body }) => [200, body.contents.length === 1 ? readRequest() : answer('final')],
}, async (f) => {
  const r = await f.run(toolArgs(f));
  assert.equal(r.code, 0, r.stderr);
  const [a, b] = f.requests.map(q => q.body);
  assert.deepEqual(a.tools[0].functionDeclarations.map(t => t.name), ['Read', 'Glob', 'Grep']);
  assert.deepEqual(b.contents[1], readRequest().candidates[0].content);
  assert.deepEqual(b.contents[2].parts[0].functionResponse, { id: 'fc1', name: 'Read', response: { output: 'pinned' } });
  assert.ok(b.generationConfig.maxOutputTokens < a.generationConfig.maxOutputTokens);
  assert.equal(JSON.parse(r.stdout).result, 'final');
  assert.deepEqual(JSON.parse(r.stdout).usage, { input_tokens: 2000, cached_input_tokens: 400, output_tokens: 800, reasoning_tokens: 200 });
  assert.equal(Object.keys(f.readLedger().accounts.A.jobs).length, 1);
  assert.equal(Number(onlyJob(f.readLedger()).actual_usd), 2 * Number(COST));
}));

test('tool flags require a complete pin and refuse probe and batch before spend', () => withFixture({}, async f => {
  const a = toolArgs(f);
  for (const kind of ['probe', 'batch']) {
    const r = await f.run(a, { extraEnv: { HIMMEL_API_KIND: kind } });
    assert.equal(r.code, 2);
    assert.match(r.stderr, /probe|batch/);
  }
  assert.equal((await f.run(a.slice(0, -2))).code, 2);
  assert.equal((await f.run(a.map(x => x === 'Read,Glob,Grep' ? 'Bash' : x))).code, 2);
  assert.equal(f.requests.length, 0);
  assert.equal(existsSync(f.ledger), false);
}));

test('tool output failing egress stops before replay, settling the first response', () => withFixture({
  responder: () => [200, readRequest()],
}, async f => {
  const r = await f.run(toolArgs(f, 'corpus: salus'));
  assert.match(r.stderr, /tool round.*egress denied.*salus/);
  assert.equal(r.code, 1, r.stderr);
  assert.equal(f.requests.length, 1);
  assert.equal(onlyJob(f.readLedger()).actual_usd, COST);
}));

test('tool replay that no longer fits stops before a second request', () => withFixture({
  responder: () => [200, readRequest()],
}, async f => {
  const a = toolArgs(f, 'x'.repeat(16000)).map(v => v === '0.01' ? '0.002' : v);
  const r = await f.run(a);
  assert.equal(r.code, 1, r.stderr);
  assert.match(r.stderr, /budget/);
  assert.equal(f.requests.length, 1);
  assert.equal(onlyJob(f.readLedger()).actual_usd, COST);
}));

test('Carbon can continue after two tool rounds and drops the spent token on a fresh round', () => withFixture({
  cap: '5.000000',
  responder: (_req, all) => [200, all.length === 3 ? thinkingHop('resume')
    : all.length === 5 ? answer('verdict') : readRequest()],
}, async f => {
  const r = await f.run([...bigArgs('2.00'), ...toolArgs(f).slice(-6)]);
  assert.equal(r.code, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).result, 'verdict');
  assert.equal(f.requests[3].body.continuationToken, 'resume');
  assert.equal(f.requests[4].body.continuationToken, undefined);
  assert.equal(JSON.parse(r.stdout).usage.reasoning_tokens, HOP + 400);
  assert.equal(Object.keys(f.readLedger().accounts.A.jobs).length, 1);
}));

test('completed tool turns spend money but leave the next generation its own output allowance', () => withFixture({
  cap: '5.000000',
  responder: (_req, all) => {
    if (all.length === 3) return [200, thinkingHop('later')];
    if (all.length === 4) return [200, answer('verdict')];
    return [200, { ...readRequest(), usageMetadata: { promptTokenCount: 1000, candidatesTokenCount: 17000 } }];
  },
}, async f => {
  const r = await f.run([...bigArgs('4.00'), ...toolArgs(f).slice(-6)]);
  assert.equal(r.code, 0, r.stderr);
  assert.equal(f.requests[3].body.continuationToken, 'later');
  assert.equal(JSON.parse(r.stdout).usage.output_tokens, 34400);
}));

test('a tool continuation rechecks admission before sending the token and settles on refusal', () => {
  let root;
  return withFixture({
    cap: '5.000000',
    responder: () => {
      writeFileSync(join(root, '.salus'), '');
      return [200, thinkingHop('blocked')];
    },
  }, async f => {
    root = f.dir;
    const r = await f.run([...bigArgs('2.00'), ...toolArgs(f).slice(-6)]);
    assert.equal(r.code, 1, r.stderr);
    assert.match(r.stderr, /marked input requires/);
    assert.equal(f.requests.length, 1);
    assert.equal(onlyJob(f.readLedger()).actual_usd, usd(1000, HOP));
  });
});
