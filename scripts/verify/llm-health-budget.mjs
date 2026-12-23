#!/usr/bin/env node
import { execFileSync, spawn } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { chmodSync, closeSync, existsSync, fsyncSync, lstatSync, mkdirSync, mkdtempSync, openSync, readFileSync, realpathSync, renameSync, rmSync, writeSync } from 'node:fs';
import { createServer as createHttpServer, request as httpRequest } from 'node:http';
import { request as httpsRequest } from 'node:https';
import { connect, createServer as createTcpServer } from 'node:net';
import { tmpdir, userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { acquireDirLock, releaseDirLock } from '../lib/dir-lock.mjs';
import { apiPriceFor, loadPrices } from '../lanes/model-price.mjs';

const SELF = fileURLToPath(import.meta.url);
const USAGE = `usage: llm-health-budget.mjs <command>
  init
  reserve --run ID --head SHA --providers openrouter,anthropic,openai,gemini [--limit-micro N]
  close --run ID
  status
  preflight --provider anthropic
  claude-probe --job ID -- <claude> [args]
A probe reads HIMMEL_PROBE_RUN and HIMMEL_PROBE_HEAD. Accounting lives under the passwd home.
Offline test mode needs a loopback http upstream and a dummy key; only then are
HIMMEL_PROBE_BUDGET_DIR and HIMMEL_PROBE_NOW honoured by a launcher.`;

export const CEILING_MICRO = 50000;
export const DAY_CEILING_MICRO = 100000;
export const LINES = Object.freeze({
  openrouter: { alloc: 25000, sends: 2, maxOutput: 192 },
  anthropic: { alloc: 20000, sends: 1, maxOutput: 64 },
  openai: { alloc: 2500, sends: 1, maxOutput: 64 },
  gemini: { alloc: 2500, sends: 1, maxOutput: 64 },
});

const PRICE_MAX_AGE_DAYS = 30;
const INPUT_OVERHEAD_TOKENS = 1024;
const PINNED_USD_PER_MTOK = {
  anthropic: { as_of: '2026-12-13', models: { 'claude-haiku-5-5': { input: 0.10, output: 0.50 } } },
  openrouter: { as_of: '2026-12-13', models: { 'anthropic/claude-haiku-5.5': { input: 0.10, output: 0.50 } } },
};
const PLATFORM_FEE_PERMILLE = { openrouter: 1055n };

export const DESTINATIONS = Object.freeze({
  anthropic: { host: 'api.anthropic.com', path: '/v1/messages', tools: [] },
  openrouter: { host: 'openrouter.ai', path: '/api/v1/messages', tools: ['Read'] },
});
const SAFE_BETAS = new Set(['claude-code-20250219', 'interleaved-thinking-2025-05-14', 'context-management-2025-06-27',
  'per-turn-control-2026-07-01', 'mid-conversation-tool-changes-2026-07-01', 'thinking-token-count-2026-05-13', 'effort-2025-11-24']);
const BODY_KEYS = new Set(['model', 'messages', 'system', 'tools', 'metadata', 'max_tokens', 'output_config', 'stream', 'thinking', 'temperature', 'stop_sequences']);
const BLOCK_TYPES = new Set(['text', 'tool_use', 'tool_result', 'thinking']);
const MAX_REQUEST_BYTES = 200_000;
const MAX_RESPONSE_BYTES = 1_000_000;
const RELAY_TIMEOUT_S = 30;
const KILL_GRACE_MS = 5000;
const DUMMY_KEY = /^(sk-ant-dummy|sk-test-dummy|AIzaSyDUMMY)/;
const HOSTILE_ENV = ['NODE_OPTIONS', 'NODE_EXTRA_CA_CERTS', 'NODE_TLS_REJECT_UNAUTHORIZED', 'NODE_USE_ENV_PROXY'];
const UNSHARE = ['--user', '--map-current-user', '--keep-caps', '--net', '--'];

export class BudgetRefusal extends Error {}
const refuse = (reason) => { throw new BudgetRefusal(`budget: ${reason}`); };

export function priceFor(provider, model, now = Date.now()) {
  let table = PINNED_USD_PER_MTOK[provider];
  if (provider === 'openai' || provider === 'gemini') {
    let row;
    try { row = apiPriceFor(provider, model, loadPrices()); } catch { refuse('price table is unreadable'); }
    if (!row) refuse(`unknown price for model ${model}`);
    table = { as_of: row.api.asOf, models: { [model]: row } };
  }
  if (!table) refuse(`unknown provider ${provider}`);
  const age = (now - Date.parse(`${table.as_of}T00:00:00Z`)) / 86_400_000;
  if (!(age >= -1 && age <= PRICE_MAX_AGE_DAYS)) refuse(`stale price table for ${provider} (as of ${table.as_of})`);
  if (!table.models || !Object.hasOwn(table.models, model)) refuse(`unknown price for model ${model}`);
  const p = table.models[model];
  const nanoPerToken = (v) => {
    const n = Math.round(v * 1000);
    if (!Number.isFinite(v) || v <= 0 || Math.abs(n - v * 1000) > 1e-6) refuse('price table entry is malformed');
    return BigInt(n);
  };
  return { input: nanoPerToken(p.input), output: nanoPerToken(p.output) };
}

const microUp = (nano, provider) => Number((nano * (PLATFORM_FEE_PERMILLE[provider] ?? 1000n) + 999_999n) / 1_000_000n);

export function boundMicro({ provider, model, bytes, maxOutput, now }) {
  if (!Number.isSafeInteger(bytes) || bytes < 0 || !Number.isSafeInteger(maxOutput) || maxOutput < 1) refuse('unsupported limit');
  const p = priceFor(provider, model, now);
  const oneHourCacheWrite = p.input * 2n;
  return microUp(BigInt(bytes + INPUT_OVERHEAD_TOKENS) * oneHourCacheWrite + BigInt(maxOutput) * p.output, provider);
}

export function usageMicro({ provider, model, input, cacheWrite = 0, output, now }) {
  const p = priceFor(provider, model, now);
  return microUp(BigInt(input) * p.input + BigInt(cacheWrite) * p.input * 2n + BigInt(output) * p.output, provider);
}

export const defaultDir = () => join(userInfo().homedir, '.himmel', 'state', 'llm-health-budget');

function checkPrivate(path, isDir) {
  let st;
  try { st = lstatSync(path); } catch { refuse(`accounting is missing: ${path}`); }
  if (isDir ? !st.isDirectory() : !(st.isFile() && st.nlink === 1)) refuse(`accounting is linked or not a plain ${isDir ? 'directory' : 'file'}: ${path}`);
  if (st.uid !== process.getuid() || (st.mode & 0o077)) refuse(`accounting is not private to the caller: ${path}`);
}

function writeDurable(path, text) {
  const tmp = `${path}.${process.pid}.tmp`;
  const fd = openSync(tmp, 'wx', 0o600);
  try {
    try {
      const buf = Buffer.from(text);
      for (let off = 0; off < buf.length;) {
        const n = writeSync(fd, buf, off);
        if (!(n > 0)) throw new Error('short write');
        off += n;
      }
      fsyncSync(fd);
    } finally { closeSync(fd); }
    renameSync(tmp, path);
  } catch (e) { rmSync(tmp, { force: true }); throw e; }
  const dfd = openSync(dirname(path), 'r');
  try { fsyncSync(dfd); } finally { closeSync(dfd); }
}

const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const isAmount = (v) => Number.isSafeInteger(v) && v >= 0;

const commitRecord = (seq, text) => `${seq} ${createHash('sha256').update(text).digest('hex')}\n`;

function load(dir, now) {
  checkPrivate(dir, true);
  const file = join(dir, 'ledger.json');
  const mark = join(dir, 'initialized');
  checkPrivate(file, false);
  checkPrivate(mark, false);
  let l, text;
  try { text = readFileSync(file, 'utf8'); l = JSON.parse(text); } catch { refuse('accounting is corrupt'); }
  if (!isObject(l) || l.version !== 1 || !isAmount(l.seq) || !isAmount(l.updated_at) || typeof l.discrepancy !== 'boolean' || !isObject(l.runs)) refuse('accounting is corrupt');
  for (const run of Object.values(l.runs)) {
    if (!isObject(run) || typeof run.head !== 'string' || !isAmount(run.at) || !(run.closed_at === null || isAmount(run.closed_at)) || !isObject(run.lines)) refuse('accounting is corrupt');
    for (const [name, line] of Object.entries(run.lines)) {
      if (!Object.hasOwn(LINES, name) || !isObject(line) || line.alloc !== LINES[name].alloc || !isObject(line.claims)) refuse('accounting is corrupt');
      for (const c of Object.values(line.claims)) {
        if (!isObject(c) || !isAmount(c.max) || !['sent', 'settled', 'unknown'].includes(c.status) || (c.status === 'settled' && !isAmount(c.actual))) refuse('accounting is corrupt');
      }
    }
  }
  const marked = readFileSync(mark, 'utf8');
  if (marked !== `${l.seq}\n`) {
    const pending = join(dir, 'commit.pending');
    let interrupted = false;
    if (marked === `${l.seq - 1}\n` && existsSync(pending)) {
      checkPrivate(pending, false);
      interrupted = readFileSync(pending, 'utf8') === commitRecord(l.seq, text);
    }
    if (!interrupted) refuse('accounting is stale: the ledger and its sequence mark disagree');
    writeDurable(mark, `${l.seq}\n`);
    rmSync(pending, { force: true });
  }
  if (l.updated_at > now + 60_000) refuse('accounting is stale: it was written after the current time');
  return l;
}

function save(dir, l, now) {
  l.seq += 1;
  l.updated_at = now;
  const text = `${JSON.stringify(l)}\n`;
  const pending = join(dir, 'commit.pending');
  writeDurable(pending, commitRecord(l.seq, text));
  writeDurable(join(dir, 'ledger.json'), text);
  writeDurable(join(dir, 'initialized'), `${l.seq}\n`);
  rmSync(pending, { force: true });
}

function exclusive(dir, fn) {
  checkPrivate(dir, true);
  const lock = join(dir, 'lock');
  try { acquireDirLock(lock, { waitMs: 5000, crashAfterS: 60 }); } catch { refuse('accounting is locked'); }
  try { return fn(); } finally { releaseDirLock(lock); }
}

const locked = (dir, now, fn) => exclusive(dir, () => {
  const l = load(dir, now);
  const result = fn(l);
  save(dir, l, now);
  return result;
});

export function init(dir, now = Date.now()) {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  exclusive(dir, () => {
    if (existsSync(join(dir, 'ledger.json')) || existsSync(join(dir, 'initialized'))) refuse('accounting already exists');
    writeDurable(join(dir, 'ledger.json'), `${JSON.stringify({ version: 1, seq: 0, updated_at: now, discrepancy: false, runs: {} })}\n`);
    writeDurable(join(dir, 'initialized'), '0\n');
  });
}

const unsettled = (line) => Object.values(line.claims).some((c) => c.status !== 'settled');
const committed = (line) => Object.values(line.claims).reduce((s, c) => s + (c.status === 'settled' ? c.actual : c.max), 0);
const lineCharge = (run, line) => (run.closed_at === null || unsettled(line) ? Math.max(line.alloc, committed(line)) : committed(line));

export function rollingMicro(l, now) {
  let total = 0;
  for (const run of Object.values(l.runs)) {
    for (const line of Object.values(run.lines)) {
      if (run.closed_at === null || unsettled(line) || now - run.closed_at < 86_400_000) total += lineCharge(run, line);
    }
  }
  return total;
}

const ID = /^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$/;
const checkId = (v, what) => { if (typeof v !== 'string' || !ID.test(v)) refuse(`${what} is missing or malformed`); return v; };
const checkHead = (v) => { if (typeof v !== 'string' || !/^[0-9a-f]{40}$/.test(v)) refuse('head must be a full 40-hex commit'); return v; };

export function reserve(dir, { run, head, providers, limit = CEILING_MICRO }, now = Date.now()) {
  checkId(run, 'run');
  checkHead(head);
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > CEILING_MICRO) refuse(`limit must be 1..${CEILING_MICRO} micro-USD`);
  if (!Array.isArray(providers) || !providers.length || new Set(providers).size !== providers.length
    || !providers.every((p) => Object.hasOwn(LINES, p))) refuse('providers must be a distinct list of openrouter, anthropic, openai, gemini');
  const total = providers.reduce((s, p) => s + LINES[p].alloc, 0);
  if (total > limit) refuse(`planned maxima ${total} exceed the limit ${limit}`);
  return locked(dir, now, (l) => {
    if (l.discrepancy) refuse('a recorded cost exceeded its claim; reconcile before another run');
    if (Object.hasOwn(l.runs, run)) refuse(`run ${run} was already used; one run per grant`);
    const open = Object.keys(l.runs).find((k) => l.runs[k].closed_at === null);
    if (open) refuse(`run ${open} is still open (concurrent or interrupted)`);
    const rolling = rollingMicro(l, now);
    if (rolling + total > DAY_CEILING_MICRO) refuse(`rolling 24-hour ceiling: ${rolling} + ${total} exceeds ${DAY_CEILING_MICRO}`);
    l.runs[run] = { head, at: now, closed_at: null, lines: Object.fromEntries(providers.map((p) => [p, { alloc: LINES[p].alloc, claims: {} }])) };
    return { run, head, reserved_micro: total };
  });
}

function findLine(l, { run, head, provider }) {
  const r = Object.hasOwn(l.runs, run) ? l.runs[run] : null;
  if (!r) refuse(`run ${run} has no reservation`);
  if (r.head !== head) refuse('head does not match the reserved run');
  if (r.closed_at !== null) refuse(`run ${run} is closed`);
  if (!Object.hasOwn(r.lines, provider)) refuse(`run ${run} reserved nothing for ${provider}`);
  const line = r.lines[provider];
  if (Object.keys(line.claims).length >= LINES[provider].sends) refuse(`${provider} has no send left in this run`);
  return line;
}

export function claim(dir, { run, head, provider, job, micro, maxOutput }, now = Date.now()) {
  checkId(job, 'job');
  if (!Object.hasOwn(LINES, provider)) refuse(`unknown provider ${provider}`);
  if (!Number.isSafeInteger(micro) || micro < 1) refuse('unsupported limit');
  if (!Number.isSafeInteger(maxOutput) || maxOutput < 1 || maxOutput > LINES[provider].maxOutput) refuse(`${provider} output is capped at ${LINES[provider].maxOutput} tokens`);
  return locked(dir, now, (l) => {
    if (l.discrepancy) refuse('a recorded cost exceeded its claim');
    const line = findLine(l, { run, head, provider });
    if (Object.hasOwn(line.claims, job)) refuse('duplicate job');
    if (committed(line) + micro > line.alloc) refuse(`over budget: ${provider} has ${line.alloc - committed(line)} micro-USD left, the request can cost ${micro}`);
    line.claims[job] = { max: micro, status: 'sent', at: now };
  });
}

export function settle(dir, { run, provider, job, actual }, now = Date.now()) {
  return locked(dir, now, (l) => {
    const c = l.runs[run]?.lines[provider]?.claims[job];
    if (!c || c.status !== 'sent') refuse('no open claim to settle');
    if (actual === null) { c.status = 'unknown'; return; }
    if (!isAmount(actual)) refuse('unsupported settlement amount');
    c.status = 'settled';
    c.actual = actual;
    if (actual > c.max) l.discrepancy = true;
  });
}

export function close(dir, { run }, now = Date.now()) {
  return locked(dir, now, (l) => {
    const r = Object.hasOwn(l.runs, run) ? l.runs[run] : null;
    if (!r || r.closed_at !== null) refuse(`no open run ${run}`);
    for (const line of Object.values(r.lines)) for (const c of Object.values(line.claims)) if (c.status === 'sent') c.status = 'unknown';
    r.closed_at = now;
  });
}

const loopbackHttp = (url) => {
  try {
    const u = new URL(url);
    return u.protocol === 'http:' && !u.username && !u.password && ['127.0.0.1', 'localhost', '[::1]'].includes(u.hostname);
  } catch { return false; }
};

export function probeMode(env, upstream, key) {
  const test = upstream !== undefined && upstream !== '';
  if (test && !(loopbackHttp(upstream) && DUMMY_KEY.test(key ?? ''))) {
    refuse('an upstream override is allowed only as a loopback test with a dummy key');
  }
  if (!test) {
    for (const name of ['HIMMEL_PROBE_BUDGET_DIR', 'HIMMEL_PROBE_NOW', ...HOSTILE_ENV]) {
      if (env[name]) refuse(`ambient override ${name} is not allowed in probe mode`);
    }
  }
  const dir = (test && env.HIMMEL_PROBE_BUDGET_DIR) || defaultDir();
  const fixed = test ? Number(env.HIMMEL_PROBE_NOW) : 0;
  return { test, dir, now: () => (Number.isSafeInteger(fixed) && fixed > 0 ? fixed : Date.now()) };
}

function appendReceipt(dir, receipt) {
  const fd = openSync(join(dir, 'receipts.jsonl'), 'a', 0o600);
  try { writeSync(fd, `${JSON.stringify(receipt)}\n`); fsyncSync(fd); } finally { closeSync(fd); }
}

export function openProbe(env, { provider, model, upstream, key }) {
  const mode = probeMode(env, upstream, key);
  const run = checkId(env.HIMMEL_PROBE_RUN, 'HIMMEL_PROBE_RUN');
  const head = checkHead(env.HIMMEL_PROBE_HEAD);
  priceFor(provider, model, mode.now());
  locked(mode.dir, mode.now(), (l) => { findLine(l, { run, head, provider }); });
  const bounds = new Map();
  return {
    ...mode, run, head, provider, model,
    claim(job, bytes, maxOutput) {
      const micro = boundMicro({ provider, model, bytes, maxOutput, now: mode.now() });
      claim(mode.dir, { run, head, provider, job, micro, maxOutput }, mode.now());
      bounds.set(job, micro);
      return micro;
    },
    settle(job, actual, meta = {}) {
      const receipt = { job_id: job, run, head, provider, model, status: actual === null ? 'unknown' : 'settled',
        cost_micro: actual, bound_micro: bounds.get(job) ?? null, at: new Date(mode.now()).toISOString(), ...meta };
      let ok = true;
      let recorded = false;
      try {
        settle(mode.dir, { run, provider, job, actual }, mode.now());
        recorded = true;
        if (actual !== null && actual > receipt.bound_micro) ok = false;
        appendReceipt(mode.dir, receipt);
      } catch { ok = false; if (!recorded) receipt.status = 'unknown'; }
      process.stderr.write(`llm-health-receipt: ${JSON.stringify(receipt)}\n`);
      return ok;
    },
  };
}

function checkRequest(body, { provider, model }) {
  if (!isObject(body)) refuse('request is not a JSON object');
  const extra = Object.keys(body).find((k) => !BODY_KEYS.has(k));
  if (extra !== undefined) refuse(`unsupported request field ${extra.slice(0, 40)}`);
  if (body.model !== model) refuse('request model is not the pinned model');
  const cap = LINES[provider].maxOutput;
  if (!Number.isInteger(body.max_tokens) || body.max_tokens < 1 || body.max_tokens > cap) refuse(`max_tokens must be 1..${cap}`);
  if (body.thinking !== undefined && body.thinking?.type !== 'disabled') refuse('thinking is incompatible with the token cap');
  if (body.output_config !== undefined && !(isObject(body.output_config) && Object.keys(body.output_config).every((k) => k === 'effort'))) refuse('unsupported output_config');
  const allowed = DESTINATIONS[provider].tools;
  if (body.tools !== undefined && !(Array.isArray(body.tools) && body.tools.every((t) => isObject(t) && (t.type === undefined || t.type === 'custom') && allowed.includes(t.name)))) refuse('unsupported tool');
  const textOnly = (content, depth) => typeof content === 'string' || (Array.isArray(content) && content.every((b) => isObject(b)
    && BLOCK_TYPES.has(b.type) && (b.type !== 'tool_result' || (depth === 0 && (b.content === undefined || textOnly(b.content, 1))))));
  if (!Array.isArray(body.messages) || !body.messages.length || !body.messages.every((m) => isObject(m) && textOnly(m.content, 0))) refuse('unsupported message content');
  if (body.system !== undefined && !textOnly(body.system, 0)) refuse('unsupported system content');
}

function readResponse(text) {
  if (!text.startsWith('event:') && !text.startsWith('data:')) {
    const j = JSON.parse(text);
    return { id: j.id, model: j.model, usage: j.usage, done: typeof j.stop_reason === 'string' };
  }
  const r = { usage: {}, done: false };
  for (const line of text.split('\n')) {
    if (!line.startsWith('data:')) continue;
    const e = JSON.parse(line.slice(5));
    if (e.type === 'message_start') { r.id = e.message?.id; r.model = e.message?.model; Object.assign(r.usage, e.message?.usage); }
    else if (e.type === 'message_delta') Object.assign(r.usage, e.usage);
    else if (e.type === 'message_stop') r.done = true;
    else if (e.type === 'error') throw new Error('error event');
  }
  return r;
}

const modelMatches = (got, want) => got === want || (typeof got === 'string' && got.startsWith(`${want}-`) && /^\d{8}$/.test(got.slice(want.length + 1)));

function forward(probe, upstream, headers, payload, signal) {
  const dest = DESTINATIONS[probe.provider];
  let target = { host: dest.host, servername: dest.host, port: 443, path: dest.path, rejectUnauthorized: true };
  let send = httpsRequest;
  if (probe.test) {
    const u = new URL(upstream);
    target = { host: u.hostname.replace(/^\[|\]$/g, ''), port: u.port, path: dest.path };
    send = httpRequest;
  }
  return new Promise((done, fail) => {
    const req = send({ ...target, method: 'POST', headers, signal, agent: false }, (res) => {
      const chunks = [];
      let size = 0;
      res.on('data', (c) => {
        size += c.length;
        if (size > MAX_RESPONSE_BYTES) { req.destroy(new Error('response too large')); return; }
        chunks.push(c);
      });
      res.on('error', fail);
      res.on('aborted', () => fail(new Error('connection lost')));
      res.on('end', () => done({ status: res.statusCode, headers: res.headers, text: Buffer.concat(chunks).toString('utf8') }));
    });
    req.on('error', fail);
    req.end(payload);
  });
}

export function createRelay({ probe, key, capability, job, upstream, signal }) {
  const state = { results: [], refusals: [] };
  const limits = LINES[probe.provider];
  const answer = (res, status, message) => {
    res.writeHead(status, { 'content-type': 'application/json', 'x-should-retry': 'false' });
    res.end(JSON.stringify({ type: 'error', error: { type: 'invalid_request_error', message } }));
  };

  async function handle(req, res, raw, size) {
    const given = req.headers['x-api-key'] ?? req.headers.authorization?.replace(/^Bearer /, '');
    if (given !== capability) return answer(res, 401, 'relay: bad capability');
    if (req.method !== 'POST' || req.url.split('?')[0] !== '/v1/messages') return answer(res, 404, 'relay: only POST /v1/messages');
    let id, payload;
    try {
      if (size > MAX_REQUEST_BYTES) refuse('request is too large');
      let body;
      try { body = JSON.parse(raw.toString('utf8')); } catch { refuse('request is not JSON'); }
      checkRequest(body, probe);
      body.thinking ??= { type: 'disabled' };
      if (probe.provider === 'openrouter') body.provider = { order: ['Anthropic'], allow_fallbacks: false };
      payload = Buffer.from(JSON.stringify(body));
      id = limits.sends > 1 ? `${job}.s${state.results.length + 1}` : job;
      probe.claim(id, payload.length, body.max_tokens);
    } catch (e) {
      state.refusals.push(e.message);
      process.stderr.write(`llm-health-relay: refused before forwarding: ${e.message.slice(0, 200)}\n`);
      return answer(res, 400, `relay: ${e.message}`);
    }
    const result = { job: id, ok: false, done: false };
    state.results.push(result);
    const headers = { 'content-type': 'application/json', 'content-length': payload.length, 'accept-encoding': 'identity',
      'anthropic-version': req.headers['anthropic-version'] ?? '2023-06-01' };
    const betas = String(req.headers['anthropic-beta'] ?? '').split(',').map((b) => b.trim()).filter((b) => SAFE_BETAS.has(b));
    if (betas.length) headers['anthropic-beta'] = betas.join(',');
    if (probe.provider === 'openrouter') headers.authorization = `Bearer ${key}`;
    else headers['x-api-key'] = key;
    const unknown = (error, status) => {
      probe.settle(id, null, { error, http_status: status });
      result.done = true;
    };
    let up;
    try { up = await forward(probe, upstream, headers, payload, signal); } catch (e) {
      unknown(signal?.aborted ? 'timeout' : 'connection', null);
      return answer(res, 400, `relay: no response (${e.code ?? 'connection lost'})`);
    }
    const text = up.text.split(key).join('[key]');
    if (up.status >= 300 && up.status < 400) { unknown('redirect', up.status); return answer(res, 400, 'relay: redirect refused'); }
    if (up.status !== 200) {
      unknown('http', up.status);
      res.writeHead(up.status, { 'content-type': 'application/json', 'x-should-retry': 'false' });
      return res.end(text);
    }
    let meta, actual;
    try {
      const r = readResponse(text);
      const u = r.usage ?? {};
      const write = u.cache_creation_input_tokens ?? 0;
      const read = u.cache_read_input_tokens ?? 0;
      const requestId = up.headers['request-id'] ?? (probe.provider === 'openrouter' ? r.id : undefined);
      meta = { http_status: 200, response_id: r.id, request_id: requestId, returned_model: r.model,
        input_tokens: u.input_tokens, output_tokens: u.output_tokens };
      if (!r.done || typeof r.id !== 'string' || !r.id || !requestId) refuse('malformed success');
      if (![u.input_tokens, u.output_tokens, write, read].every(isAmount) || u.input_tokens + write + read === 0 || u.output_tokens === 0) refuse('missing usage');
      if (!modelMatches(r.model, probe.model)) refuse('wrong model');
      if (u.output_tokens > limits.maxOutput) refuse('output over the cap');
      if (Object.values(u.server_tool_use ?? {}).some((n) => n !== 0) || (u.service_tier && u.service_tier !== 'standard')) refuse('unexpected billed feature');
      actual = usageMicro({ provider: probe.provider, model: probe.model, input: u.input_tokens + read, cacheWrite: write, output: u.output_tokens, now: probe.now() });
    } catch (e) {
      unknown(e instanceof BudgetRefusal ? e.message : 'malformed success', 200);
      return answer(res, 400, 'relay: unverifiable response');
    }
    result.ok = probe.settle(id, actual, meta);
    result.done = true;
    if (!result.ok) return answer(res, 400, 'relay: settlement failed');
    res.writeHead(200, { 'content-type': up.headers['content-type'] ?? 'application/json', 'request-id': meta.request_id });
    res.end(text);
  }

  const server = createHttpServer((req, res) => {
    const chunks = [];
    let size = 0;
    req.on('data', (c) => { size += c.length; if (size <= MAX_REQUEST_BYTES) chunks.push(c); });
    req.on('end', () => { handle(req, res, Buffer.concat(chunks), size).catch(() => res.destroy()); });
  });
  return { server, state };
}

function checkIsolation() {
  try { execFileSync('unshare', [...UNSHARE, 'ip', 'link', 'set', 'lo', 'up'], { stdio: 'ignore', timeout: 10_000 }); } catch {
    refuse('a private network namespace is not available; the live leg is refused');
  }
}

function claudeContext(env) {
  const key = env.ANTHROPIC_API_KEY;
  if (!key) refuse('no account key');
  const upstream = env.HIMMEL_PROBE_UPSTREAM;
  const probe = openProbe(env, { provider: 'anthropic', model: 'claude-haiku-5-5', upstream, key });
  if (!probe.test && env.HIMMEL_API_CLAUDE_BIN) refuse('a replacement claude binary is not allowed in probe mode');
  checkIsolation();
  return { probe, key, upstream };
}

async function claudeProbe(job, argv, env) {
  checkId(job, 'job');
  const { probe, key, upstream } = claudeContext(env);
  const timeoutRaw = env.HIMMEL_API_CALL_TIMEOUT_S;
  const timeoutS = /^[1-9][0-9]?$/.test(timeoutRaw ?? '') ? Math.min(Number(timeoutRaw), RELAY_TIMEOUT_S) : RELAY_TIMEOUT_S;
  // https://man7.org/linux/man-pages/man7/unix.7.html limits sun_path to 108 bytes, so the socket cannot live under a long TMPDIR
  const sockDir = mkdtempSync(join(env.XDG_RUNTIME_DIR || tmpdir(), 'llmh-'));
  const scratch = mkdtempSync(join(tmpdir(), 'llmh-home-'));
  const sock = join(sockDir, 's');
  const abort = new AbortController();
  const capability = `sk-ant-probe-${randomBytes(24).toString('hex')}`;
  const { server, state } = createRelay({ probe, key, capability, job, upstream, signal: abort.signal });
  let child, killer, timedOut = false, stopped = false;
  const killGroup = (sig) => { try { process.kill(-child.pid, sig); } catch { } };
  const stop = () => {
    abort.abort();
    killGroup('SIGTERM');
    killer ??= setTimeout(() => killGroup('SIGKILL'), KILL_GRACE_MS);
  };
  try {
    await new Promise((done, fail) => { server.on('error', fail); server.listen(sock, done); });
    chmodSync(sock, 0o600);
    const childEnv = {
      PATH: env.PATH, HOME: scratch, TMPDIR: scratch, CLAUDE_CONFIG_DIR: join(scratch, 'config'), LANG: env.LANG ?? 'C.UTF-8',
      ANTHROPIC_API_KEY: capability, CLAUDE_CODE_MAX_OUTPUT_TOKENS: String(LINES.anthropic.maxOutput), MAX_THINKING_TOKENS: '0',
      CLAUDE_CODE_DISABLE_THINKING: '1', CLAUDE_CODE_MAX_RETRIES: '0', CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
      CLAUDE_CODE_DISABLE_AUTO_MEMORY: '1', DISABLE_PROMPT_CACHING: '1', CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1',
    };
    for (const sig of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(sig, () => { stopped = true; stop(); });
    child = spawn('unshare', [...UNSHARE, process.execPath, SELF, 'inner', sock, '--', ...argv, '--setting-sources', '', '--no-session-persistence'],
      { env: childEnv, cwd: scratch, detached: true, stdio: ['inherit', 'pipe', 'inherit'] });
    const chunks = [];
    child.stdout.on('data', (c) => chunks.push(c));
    const timer = setTimeout(() => { timedOut = true; stop(); }, timeoutS * 1000);
    const code = await new Promise((done) => { child.on('error', () => done(1)); child.on('close', (c) => done(c ?? 1)); });
    clearTimeout(timer);
    clearTimeout(killer);
    killGroup('SIGKILL');
    abort.abort();
    for (let i = 0; i < 50 && !state.results.every((r) => r.done); i++) await new Promise((r) => setTimeout(r, 20));
    const verified = state.results.length === 1 && state.results[0].ok;
    const rc = stopped ? 143 : timedOut ? 124 : code !== 0 ? code : verified ? 0 : 1;
    if (timedOut) process.stderr.write(`llm-health-relay: call timed out after ${timeoutS}s; the reservation is retained\n`);
    if (code === 0 && !verified) process.stderr.write('llm-health-relay: no verified send; refusing the result\n');
    else await new Promise((done) => process.stdout.write(Buffer.concat(chunks), done));
    return rc;
  } finally {
    server.closeAllConnections();
    server.close();
    rmSync(sockDir, { recursive: true, force: true });
    rmSync(scratch, { recursive: true, force: true });
  }
}

function inner(sock, argv) {
  execFileSync('ip', ['link', 'set', 'lo', 'up'], { stdio: 'ignore' });
  const bridge = createTcpServer((c) => {
    const u = connect(sock);
    c.pipe(u).pipe(c);
    c.on('error', () => u.destroy());
    u.on('error', () => c.destroy());
  });
  return new Promise((done) => {
    bridge.listen(0, '127.0.0.1', () => {
      const child = spawn(argv[0], argv.slice(1), { stdio: 'inherit', env: { ...process.env, ANTHROPIC_BASE_URL: `http://127.0.0.1:${bridge.address().port}` } });
      child.on('error', () => done(127));
      child.on('close', (c) => done(c ?? 1));
    });
  });
}

function flags(argv, names) {
  const o = {};
  for (let i = 0; i < argv.length; i += 2) {
    const name = argv[i].replace(/^--/, '');
    if (!argv[i].startsWith('--') || !names.includes(name) || argv[i + 1] === undefined) refuse(`unsupported flag ${argv[i].slice(0, 40)}`);
    o[name] = argv[i + 1];
  }
  return o;
}

async function main(argv) {
  const env = process.env;
  const [command, ...rest] = argv;
  if (command === 'inner') return inner(rest[0], rest.slice(2));
  if (command === 'claude-probe') {
    const split = rest.indexOf('--');
    if (split < 0) refuse('claude-probe needs -- <claude>');
    return claudeProbe(flags(rest.slice(0, split), ['job']).job, rest.slice(split + 1), env);
  }
  if (command === 'preflight') {
    if (flags(rest, ['provider']).provider !== 'anthropic') refuse('preflight covers the anthropic relay only');
    claudeContext(env);
    return 0;
  }
  const dir = env.HIMMEL_PROBE_BUDGET_DIR || defaultDir();
  const fixed = env.HIMMEL_PROBE_BUDGET_DIR ? Number(env.HIMMEL_PROBE_NOW) : 0;
  const now = Number.isSafeInteger(fixed) && fixed > 0 ? fixed : Date.now();
  let result = { ok: true };
  if (command === 'init') { flags(rest, []); init(dir, now); }
  else if (command === 'reserve') {
    const o = flags(rest, ['run', 'head', 'providers', 'limit-micro']);
    const limit = o['limit-micro'] === undefined ? CEILING_MICRO : /^[0-9]{1,9}$/.test(o['limit-micro']) ? Number(o['limit-micro']) : NaN;
    result = reserve(dir, { run: o.run, head: o.head, providers: String(o.providers ?? '').split(','), limit }, now);
  } else if (command === 'close') close(dir, flags(rest, ['run']), now);
  else if (command === 'status') {
    const l = exclusive(dir, () => load(dir, now));
    result = { discrepancy: l.discrepancy, rolling_micro: rollingMicro(l, now), runs: l.runs };
  } else refuse(USAGE);
  await new Promise((done) => process.stdout.write(`${JSON.stringify(result)}\n`, done));
  return 0;
}

const isEntry = () => { try { return realpathSync(SELF) === realpathSync(process.argv[1]); } catch { return false; } };
if (process.argv[1] && isEntry()) {
  main(process.argv.slice(2)).then((code) => process.exit(code), (e) => {
    process.stderr.write(e instanceof BudgetRefusal ? `llm-health: refused: ${e.message}\n` : `llm-health: internal error: ${String(e?.message ?? e).slice(0, 200)}\n`);
    process.exit(e instanceof BudgetRefusal ? 2 : 1);
  });
}
