#!/usr/bin/env node
// billed-opt-in: --billed
import { execFileSync, spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { existsSync, lstatSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { homedir, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { configuredAccount } from '../lib/api-credit-state.mjs';
import * as B from './llm-health-budget.mjs';

const SELF = fileURLToPath(import.meta.url);
const REPO = join(dirname(SELF), '..', '..');
const USAGE = `usage: llm-health.mjs [--plan] [--configured] [--max-run-usd USD]
       llm-health.mjs --live --billed --configured --max-run-usd USD
USD is at most 0.05. Without --live nothing is sent. The budget ledger must exist
(node scripts/verify/llm-health-budget.mjs init). Exit: 0 passed or planned, 1 a
check failed, 2 refused before any spend.`;

const LEG_TIMEOUT_S = 30;
const CALL_TIMEOUT_S = 20;
const RUN_TIMEOUT_S = 150;
const KILL_GRACE_MS = 5000;
const MAX_CHILD_OUTPUT = 4_000_000;
const MAX_REQUEST_BYTES = 200_000;
const MAX_RESPONSE_BYTES = 1_000_000;
const MISSING_FILE = 'File does not exist.';
const PROXY_ENV = ['HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy'];
const LIVE_REFUSED_ENV = ['NODE_OPTIONS', 'NODE_EXTRA_CA_CERTS', 'NODE_TLS_REJECT_UNAUTHORIZED', 'NODE_USE_ENV_PROXY', ...PROXY_ENV,
  'HIMMEL_PROBE_NOW', 'HIMMEL_PROBE_UPSTREAM', 'HIMMEL_PROBE_OPENROUTER_UPSTREAM', 'HIMMEL_OPENAI_BASE_URL', 'HIMMEL_GEMINI_BASE_URL',
  'OPENROUTER_ANTHROPIC_BASE_URL', 'OPENROUTER_API_BASE', 'CLAUDE_OPENROUTER_EGRESS_MATRIX', 'CLAUDE_OPENROUTER_CWD',
  'HIMMEL_API_CLAUDE_BIN', 'HIMMEL_HEALTH_LEG_TIMEOUT_S'];

const ROUTES = [
  { provider: 'openrouter', model: 'anthropic/claude-haiku-5.5', budget: '0.025', seams: ['HIMMEL_PROBE_OPENROUTER_UPSTREAM', 'OPENROUTER_API_BASE'] },
  { provider: 'anthropic', model: 'claude-haiku-5-5', budget: '0.020', account: 'HIMMEL_API_ACCOUNT',
    roster: 'HIMMEL_API_CREDIT_CONFIG', state: 'api-credit', keyEnv: () => 'ANTHROPIC_API_KEY', seams: ['HIMMEL_PROBE_UPSTREAM'],
    argv: ['bash', 'scripts/api-lane/claude-api.sh', '-p', '--model', 'haiku', '--permission-mode', 'dontAsk'] },
  { provider: 'openai', model: 'gpt-5.4-nano', budget: '0.0025', account: 'HIMMEL_OPENAI_ACCOUNT',
    roster: 'HIMMEL_OPENAI_CREDIT_CONFIG', state: 'api-credit-openai', keyEnv: (l) => `OPEN_AI_API_ACCOUNT_${l}`, seams: ['HIMMEL_OPENAI_BASE_URL'],
    argv: [process.execPath, 'scripts/api-lane/openai-api.mjs', '-p', '--model', 'gpt-5.4-nano'] },
  { provider: 'gemini', model: 'gemini-2.5-flash-lite', budget: '0.0025', account: 'HIMMEL_GEMINI_ACCOUNT',
    roster: 'HIMMEL_GEMINI_CREDIT_CONFIG', state: 'api-credit-gemini', seams: ['HIMMEL_GEMINI_BASE_URL'],
    argv: [process.execPath, 'scripts/api-lane/gemini-api.mjs', '-p', '--model', 'gemini-2.5-flash-lite', '--corpus', 'himmel-code', '--purpose', 'inference'] },
];

class Refusal extends Error {}
const refuse = (reason) => { throw new Refusal(reason); };
const write = (stream, text) => new Promise((done) => stream.write(text, () => done()));

export function parseArgs(argv) {
  const o = { plan: false, live: false, billed: false, configured: false, maxMicro: B.CEILING_MICRO, maxGiven: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (['--plan', '--live', '--billed', '--configured'].includes(a)) o[a.slice(2)] = true;
    else if (a === '--max-run-usd') {
      const m = /^0(?:\.([0-9]{1,6}))?$/.exec(argv[++i] ?? '');
      const micro = m ? Number((m[1] ?? '').padEnd(6, '0')) : 0;
      if (o.maxGiven || micro < 1 || micro > B.CEILING_MICRO) refuse(`--max-run-usd takes one decimal above 0 and at most ${B.CEILING_MICRO / 1e6}`);
      o.maxMicro = micro;
      o.maxGiven = true;
    } else refuse(`unsupported argument ${a.slice(0, 40)}`);
  }
  if (o.live && o.plan) refuse('--plan and --live exclude each other');
  if (o.billed && !o.live) refuse('--billed needs --live');
  if (o.live && !(o.billed && o.configured && o.maxGiven)) refuse('a live run needs --live --billed --configured --max-run-usd');
  return o;
}

function isolated() {
  try {
    execFileSync('unshare', ['--user', '--map-current-user', '--keep-caps', '--net', '--', 'ip', 'link', 'set', 'lo', 'up'], { stdio: 'ignore', timeout: 10_000 });
    return true;
  } catch { return false; }
}

function eligibility(route, env, now) {
  const verdict = (status, reason = null) => ({ status, reason });
  const priced = () => {
    try { B.priceFor(route.provider, route.model, now); return verdict('ELIGIBLE'); } catch (e) { return verdict('BLOCKED', e.message); }
  };
  if (route.provider === 'openrouter') return env.OPENROUTER_API_KEY ? priced() : verdict('UNCONFIGURED', 'OPENROUTER_API_KEY is not exported');
  const config = env[route.roster] || join(env.HOME || homedir(), '.himmel', 'state', route.state, 'config.json');
  if (!existsSync(config)) return verdict('UNCONFIGURED', 'no account roster');
  if (env.HIMMEL_API_LANE !== 'on') return verdict('BLOCKED', 'HIMMEL_API_LANE is not on');
  const letter = env[route.account];
  if (!/^[A-D]$/.test(letter ?? '')) return verdict('BLOCKED', `${route.account} must name one account`);
  const roster = configuredAccount({ ...env, HIMMEL_API_ACCOUNT: letter, HIMMEL_API_CREDIT_CONFIG: config });
  if (roster.verdict) return verdict('BLOCKED', `roster: ${roster.reason}`);
  if (!existsSync(join(dirname(roster.ledger_path), `key-${letter}.env`)) && !(route.keyEnv && env[route.keyEnv(letter)])) return verdict('BLOCKED', `no key for account ${letter}`);
  if (route.provider === 'anthropic' && !isolated()) return verdict('BLOCKED', 'no private network namespace');
  return priced();
}

const clockOf = (env) => {
  const fixed = env.HIMMEL_PROBE_BUDGET_DIR ? Number(env.HIMMEL_PROBE_NOW) : 0;
  return () => (Number.isSafeInteger(fixed) && fixed > 0 ? fixed : Date.now());
};

export function plan(env, now = clockOf(env)()) {
  return ROUTES.map((r) => ({ provider: r.provider, model: r.model, worst_case_micro: B.LINES[r.provider].alloc,
    sends: B.LINES[r.provider].sends, ...eligibility(r, env, now) }));
}

const loopback = (url) => {
  try { const u = new URL(url); return u.protocol === 'http:' && ['127.0.0.1', 'localhost', '[::1]'].includes(u.hostname); } catch { return false; }
};

function headOf(env) {
  const clean = Object.fromEntries(Object.entries(env).filter(([k]) => !k.startsWith('GIT_')));
  try { return execFileSync('git', ['-C', REPO, 'rev-parse', 'HEAD'], { env: clean, encoding: 'utf8' }).trim(); } catch { return refuse('the checkout head cannot be read'); }
}

function launch(state, argv, env, { stdin = '', timeoutMs }) {
  return new Promise((done) => {
    const child = spawn(argv[0], argv.slice(1), { cwd: REPO, env, detached: true, stdio: ['pipe', 'pipe', 'pipe'] });
    let stdout = '', stderr = '', timedOut = false, killer;
    const signal = (sig) => { try { process.kill(-child.pid, sig); } catch { } };
    const stop = () => { signal('SIGTERM'); killer ??= setTimeout(() => signal('SIGKILL'), KILL_GRACE_MS); };
    state.stop = stop;
    const timer = setTimeout(() => { timedOut = true; stop(); }, timeoutMs);
    child.stdout.on('data', (c) => { if (stdout.length < MAX_CHILD_OUTPUT) stdout += c; });
    child.stderr.on('data', (c) => { if (stderr.length < MAX_CHILD_OUTPUT) stderr += c; });
    const end = (code) => {
      clearTimeout(timer);
      clearTimeout(killer);
      signal('SIGKILL');
      state.stop = null;
      done({ code, stdout, stderr, timedOut });
    };
    child.on('error', () => end(127));
    child.on('close', (code) => end(code ?? 1));
    child.stdin.on('error', () => { });
    child.stdin.end(stdin);
  });
}

const without = (env, test) => Object.fromEntries(Object.entries(env).filter(([k]) => !test(k)));

async function directLeg(route, ctx) {
  const nonce = `health-${randomBytes(6).toString('hex')}`;
  const env = { ...without(ctx.env, (k) => k === 'OPENROUTER_API_KEY' || k === 'HIMMEL_API_TOOLS' || (route.provider !== 'anthropic' && k === 'ANTHROPIC_API_KEY')),
    HIMMEL_API_KIND: 'probe', HIMMEL_API_CALL_TIMEOUT_S: String(CALL_TIMEOUT_S), HIMMEL_PROBE_RUN: ctx.run, HIMMEL_PROBE_HEAD: ctx.head,
    HIMMEL_API_JOB_ID: `${ctx.run}.${route.provider}` };
  const out = await launch(ctx.state, [...route.argv, '--max-budget-usd', route.budget, '--output-format', 'json'], env,
    { stdin: `Reply with exactly this token and nothing else: ${nonce}`, timeoutMs: ctx.legMs() });
  if (out.timedOut) return { out, fault: 'timeout' };
  if (out.code !== 0) return { out, fault: `exit ${out.code}` };
  let answer;
  try { answer = String(JSON.parse(out.stdout).result).trim(); } catch { return { out, fault: 'unreadable result' }; }
  return { out, fault: answer === nonce ? null : 'wrong answer' };
}

export function toolFault(stdout, canary, id) {
  const events = [];
  for (const line of stdout.split('\n')) {
    try { events.push(JSON.parse(line)); } catch { }
  }
  const blocks = (type) => events.filter((e) => e?.type === type).flatMap((e) => (Array.isArray(e.message?.content) ? e.message.content : []));
  const calls = blocks('assistant').filter((b) => b.type === 'tool_use');
  if (calls.length !== 1 || calls[0].name !== 'Read' || calls[0].input?.file_path !== canary) return 'no Read of the canary';
  if (calls[0].id !== id) return 'the child Read is not the one the provider requested';
  const result = blocks('user').find((b) => b.type === 'tool_result' && b.tool_use_id === calls[0].id);
  if (!result?.is_error || !/does not exist/i.test(JSON.stringify(result.content))) return 'no missing-file tool result';
  const final = events.find((e) => e?.type === 'result');
  if (!(final && final.is_error === false && final.subtype === 'success')) return 'no completed response';
  return OK.test(String(final.result ?? '').trim()) ? null : 'final answer is not ok';
}

const OK = /^ok\.?$/i;

export function readTurn(text) {
  const blocks = new Map();
  try {
    if (/^\s*\{/.test(text)) {
      const j = JSON.parse(text);
      const list = Array.isArray(j.content) ? j.content : [];
      return { tools: list.filter((b) => b?.type === 'tool_use').map((b) => ({ id: b.id, name: b.name, input: b.input })),
        text: list.filter((b) => b?.type === 'text').map((b) => String(b.text ?? '')).join('') };
    }
    for (const line of text.split('\n')) {
      if (!line.startsWith('data:')) continue;
      const e = JSON.parse(line.slice(5));
      if (e.type === 'content_block_start') blocks.set(e.index, { type: e.content_block?.type, id: e.content_block?.id, name: e.content_block?.name, json: '', text: '' });
      else if (e.type === 'content_block_delta' && blocks.has(e.index)) {
        const b = blocks.get(e.index);
        if (e.delta?.type === 'input_json_delta') b.json += e.delta.partial_json ?? '';
        else if (e.delta?.type === 'text_delta') b.text += e.delta.text ?? '';
      }
    }
  } catch { return { tools: [{ id: null, name: null, input: null }], text: '' }; }
  const all = [...blocks.values()];
  const input = (b) => { try { return JSON.parse(b.json || '{}'); } catch { return null; } };
  return { tools: all.filter((b) => b.type === 'tool_use').map((b) => ({ id: b.id, name: b.name, input: input(b) })),
    text: all.filter((b) => b.type === 'text').map((b) => b.text).join('') };
}

export function relayFault(seen, canary) {
  if (seen.badResult) return seen.badResult;
  const calls = seen.turns.flatMap((t) => t.tools);
  const [call] = calls;
  if (calls.length !== 1 || call.name !== 'Read' || call.input?.file_path !== canary || typeof call.id !== 'string' || !call.id) return 'the provider never requested the canary Read through the relay';
  const last = seen.turns.at(-1);
  if (last.tools.length !== 0 || !last.answers.includes(call.id)) return 'the final turn did not answer a canary Read result that went through the relay';
  return OK.test(last.text.trim()) ? null : 'final answer is not ok';
}

export function readGuard(input, canary) {
  let call;
  try { call = JSON.parse(input); } catch { return 'unreadable hook input'; }
  if (call?.tool_name !== 'Read' || call.tool_input?.file_path !== canary) return 'a Read outside the canary';
  let real;
  try { real = realpathSync(dirname(canary)); } catch { return 'the canary directory cannot be resolved'; }
  if (real !== dirname(canary)) return 'the canary directory is a link';
  try { lstatSync(canary); } catch (e) { return e?.code === 'ENOENT' ? null : 'the canary path cannot be resolved'; }
  return 'the canary exists';
}

const shell = (s) => `'${s.replaceAll("'", `'\\''`)}'`;

export function canarySettings(canary) {
  const code = `let s="";process.stdin.on("data",c=>{s+=c}).on("end",()=>{import(${JSON.stringify(pathToFileURL(SELF).href)}).then((m)=>{const r=m.readGuard(s,process.argv[1]);if(r)process.stderr.write("llm-health: "+r+"\\n");process.exit(r?2:0)}).catch(()=>process.exit(2))})`;
  const command = `${shell(process.execPath)} --input-type=module -e ${shell(code)} ${shell(canary)}`;
  return { hooks: { PreToolUse: [{ matcher: 'Read', hooks: [{ type: 'command', command }] }] } };
}

export function onlyCanary(body, canary) {
  const blocks = (Array.isArray(body?.messages) ? body.messages : []).flatMap((m) => (Array.isArray(m?.content) ? m.content : []));
  const calls = blocks.filter((b) => b?.type === 'tool_use');
  return calls.every((b) => b.name === 'Read' && b.input?.file_path === canary)
    && blocks.every((b) => b?.type !== 'tool_result' || calls.some((c) => c.id === b.tool_use_id));
}

function withFixedResults(body) {
  for (const m of Array.isArray(body?.messages) ? body.messages : []) {
    if (!Array.isArray(m?.content)) continue;
    m.content = m.content.map((b) => (b?.type === 'tool_result' ? { type: 'tool_result', tool_use_id: b.tool_use_id, content: MISSING_FILE, is_error: true } : b));
  }
  return body;
}

function validResults(body, seen) {
  const asked = new Set(seen.turns.flatMap((t) => t.tools.map((c) => c.id)));
  const ids = [];
  for (const m of Array.isArray(body?.messages) ? body.messages : []) {
    for (const b of Array.isArray(m?.content) ? m.content : []) {
      if (b?.type !== 'tool_result') continue;
      if (!asked.has(b.tool_use_id)) seen.badResult ||= 'a tool result for a Read the provider never requested';
      else if (b.is_error === true && /does not exist/i.test(JSON.stringify(b.content ?? ''))) ids.push(b.tool_use_id);
      else seen.badResult ||= 'the canary Read returned a file instead of failing';
    }
  }
  return ids;
}

export function canaryGate(relayPort, canary, seen) {
  return createServer((req, res) => {
    const chunks = [];
    let size = 0;
    req.on('data', (c) => { size += c.length; if (size <= MAX_REQUEST_BYTES) chunks.push(c); });
    req.on('end', () => {
      let payload = null;
      let answers = [];
      try {
        const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        if (size <= MAX_REQUEST_BYTES && onlyCanary(body, canary)) {
          answers = validResults(body, seen);
          payload = Buffer.from(JSON.stringify(withFixedResults(body)));
        }
      } catch { }
      if (!payload) {
        seen.foreign = true;
        res.writeHead(400, { 'content-type': 'application/json', 'x-should-retry': 'false' });
        return res.end('{"type":"error","error":{"type":"invalid_request_error","message":"health: a tool call outside the canary"}}');
      }
      const headers = { ...req.headers, 'content-length': payload.length };
      delete headers['transfer-encoding'];
      const up = request({ host: '127.0.0.1', port: relayPort, method: req.method, path: req.url, headers, agent: false }, (r) => {
        const got = [];
        let kept = 0;
        r.on('data', (c) => { kept += c.length; if (kept <= MAX_RESPONSE_BYTES) got.push(c); });
        r.on('end', () => { if (r.statusCode === 200 && kept <= MAX_RESPONSE_BYTES) seen.turns.push({ ...readTurn(Buffer.concat(got).toString('utf8')), answers }); });
        res.writeHead(r.statusCode, r.headers);
        r.pipe(res);
      });
      up.on('error', () => res.destroy());
      up.end(payload);
    });
  });
}

const listen = (server) => new Promise((done, fail) => { server.on('error', fail); server.listen(0, '127.0.0.1', () => done(server.address().port)); });

async function openrouterLeg(route, ctx) {
  const key = ctx.env.OPENROUTER_API_KEY;
  const upstream = ctx.env.HIMMEL_PROBE_OPENROUTER_UPSTREAM;
  const probe = B.openProbe({ ...ctx.env, HIMMEL_PROBE_RUN: ctx.run, HIMMEL_PROBE_HEAD: ctx.head }, { provider: 'openrouter', model: route.model, upstream, key });
  const abort = new AbortController();
  const relay = B.createRelay({ probe, key, capability: key, job: `${ctx.run}.openrouter`, upstream, signal: abort.signal });
  const canary = join(realpathSync(REPO), `llm-health-canary-${randomBytes(6).toString('hex')}`);
  const seen = { foreign: false, turns: [], badResult: false };
  const gate = canaryGate(await listen(relay.server), canary, seen);
  const gatePort = await listen(gate);
  const env = {
    ...without(ctx.env, (k) => /^(ANTHROPIC_|HIMMEL_PROBE_|CLAUDE_(?!OPENROUTER_)|CLAUDECODE$|AI_AGENT$)/.test(k)),
    WORKER_SESSION_LANE: 'openrouter', OPENROUTER_ANTHROPIC_BASE_URL: `http://127.0.0.1:${gatePort}`,
    OPENROUTER_MODEL: route.model, OPENROUTER_HAIKU: route.model, OPENROUTER_SONNET: route.model, OPENROUTER_OPUS: route.model,
    CLAUDE_CODE_EXTRA_BODY: '{"thinking":{"type":"disabled"}}', CLAUDE_CODE_DISABLE_THINKING: '1', MAX_THINKING_TOKENS: '0',
    CLAUDE_CODE_MAX_OUTPUT_TOKENS: String(B.LINES.openrouter.maxOutput), CLAUDE_CODE_MAX_RETRIES: '0', DISABLE_PROMPT_CACHING: '1',
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1', CLAUDE_CODE_DISABLE_AUTO_MEMORY: '1', CLAUDE_CODE_DISABLE_CLAUDE_MDS: '1',
  };
  const scratch = mkdtempSync(join(tmpdir(), 'llm-health-'));
  const guard = join(scratch, 'guard.json');
  writeFileSync(guard, JSON.stringify(canarySettings(canary)), { mode: 0o600 });
  try {
    const out = await launch(ctx.state, ['bash', 'scripts/claude-openrouter', '-p', '--output-format', 'stream-json', '--verbose',
      '--permission-mode', 'dontAsk', '--tools', 'Read', '--allowedTools', `Read(/${canary})`, '--settings', guard, '--setting-sources', '',
      '--strict-mcp-config', '--max-turns', '2', '--max-budget-usd', route.budget], env,
    { stdin: `Call the Read tool once on ${canary} and then reply with exactly ok.`, timeoutMs: ctx.legMs() });
    if (seen.foreign) return { out, fault: 'a tool call outside the canary' };
    if (out.timedOut) return { out, fault: 'timeout' };
    if (out.code !== 0) return { out, fault: `exit ${out.code}` };
    if (relay.state.results.length !== B.LINES.openrouter.sends || !relay.state.results.every((r) => r.ok)) return { out, fault: 'unverified send' };
    return { out, fault: relayFault(seen, canary) ?? toolFault(out.stdout, canary, seen.turns.flatMap((t) => t.tools)[0].id) };
  } finally {
    rmSync(scratch, { recursive: true, force: true });
    abort.abort();
    for (const server of [gate, relay.server]) {
      server.closeAllConnections();
      server.close();
    }
  }
}

function receipts(dir, run, provider) {
  let text = '';
  try { text = readFileSync(join(dir, 'receipts.jsonl'), 'utf8'); } catch { }
  return text.split('\n').flatMap((l) => { try { return [JSON.parse(l)]; } catch { return []; } }).filter((r) => r?.run === run && r.provider === provider);
}

const claimsOf = (dir, run, provider) => Object.values(JSON.parse(readFileSync(join(dir, 'ledger.json'), 'utf8')).runs[run].lines[provider].claims);

async function runLeg(route, ctx) {
  let leg;
  try {
    leg = await (route.provider === 'openrouter' ? openrouterLeg(route, ctx) : directLeg(route, ctx));
  } catch (e) {
    leg = { out: { stderr: '' }, fault: e instanceof B.BudgetRefusal ? e.message : 'internal error' };
  }
  const rows = receipts(ctx.dir, ctx.run, route.provider);
  const claims = claimsOf(ctx.dir, ctx.run, route.provider);
  const sends = B.LINES[route.provider].sends;
  const open = claims.some((c) => c.status !== 'settled');
  let fault = leg.fault;
  if (open) fault = rows.find((r) => r.status !== 'settled')?.error ?? fault ?? 'unknown settlement';
  else if (!fault && (claims.length !== sends || rows.length !== sends || !rows.every((r) => r.cost_micro > 0))) fault = 'no settled receipt';
  if (fault && !claims.length) fault = /refused: ([^\n]{1,160})/.exec(leg.out.stderr)?.[1] ?? fault;
  return { status: fault ? 'FAIL' : 'PASS', reason: fault, requests: claims.length,
    cost_micro: open ? null : claims.reduce((s, c) => s + c.actual, 0),
    returned_model: rows.at(-1)?.returned_model ?? null };
}

async function live(o, env) {
  const test = Boolean(env.HIMMEL_PROBE_BUDGET_DIR);
  if (!test) {
    const set = LIVE_REFUSED_ENV.find((n) => env[n]);
    if (set) refuse(`ambient override ${set} is not allowed in a live run`);
  }
  const dir = test ? env.HIMMEL_PROBE_BUDGET_DIR : B.defaultDir();
  const now = clockOf(env);
  const routes = plan(env, now());
  const blocked = routes.find((r) => r.status === 'BLOCKED');
  if (blocked) refuse(`${blocked.provider} is blocked: ${blocked.reason}`);
  const eligible = routes.filter((r) => r.status === 'ELIGIBLE').map((r) => r.provider);
  if (!eligible.includes('openrouter') || eligible.length < 2) refuse('a live run needs openrouter and at least one direct route');
  const seams = ROUTES.filter((r) => eligible.includes(r.provider)).flatMap((r) => r.seams);
  const outside = test && seams.find((n) => !loopback(env[n]));
  if (outside) refuse(`a test run needs ${outside} on loopback`);

  const run = `health-${now()}-${randomBytes(3).toString('hex')}`;
  const head = headOf(env);
  B.reserve(dir, { run, head, providers: eligible, limit: o.maxMicro }, now());
  const state = { stop: null, stopped: false };
  const onSignal = () => { state.stopped = true; state.stop?.(); };
  for (const sig of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(sig, onSignal);
  const override = test ? Number(env.HIMMEL_HEALTH_LEG_TIMEOUT_S) : 0;
  const legS = override > 0 ? override : LEG_TIMEOUT_S;
  const deadline = Date.now() + RUN_TIMEOUT_S * 1000;
  const ctx = { env, dir, run, head, state, legMs: () => Math.max(1, Math.min(legS * 1000, deadline - Date.now())) };
  let halted = false;
  let closeFault = null;
  try {
    for (const route of routes) {
      if (route.status !== 'ELIGIBLE') continue;
      if (halted || state.stopped || Date.now() >= deadline) { Object.assign(route, { status: 'NOT_RUN', reason: 'an earlier fault or deadline stopped the run' }); continue; }
      Object.assign(route, await runLeg(ROUTES.find((r) => r.provider === route.provider), ctx));
      halted = route.status !== 'PASS';
    }
  } finally {
    try { B.close(dir, { run }, now()); } catch (e) { closeFault = `run left open: ${e instanceof B.BudgetRefusal ? e.message : 'internal error'}`; }
  }
  const pass = !closeFault && !state.stopped && routes.every((r) => r.status === 'PASS' || r.status === 'UNCONFIGURED');
  return { mode: test ? 'live-loopback' : 'live', verdict: pass ? 'PASS' : 'FAIL', run, head, limit_micro: o.maxMicro, routes, ...(closeFault && { close_fault: closeFault }) };
}

function summary(report) {
  const lines = report.routes.map((r) => `${r.provider.padEnd(10)} ${r.status.padEnd(12)} ${r.model}`
    + `${r.requests === undefined ? ` worst ${r.worst_case_micro} micro-USD` : ` requests ${r.requests} cost ${r.cost_micro ?? 'unknown'} micro-USD`}`
    + `${r.reason ? ` - ${r.reason}` : ''}`);
  return `llm-health ${report.mode}: ${report.verdict}\n${lines.join('\n')}\n${report.close_fault ? `${report.close_fault}\n` : ''}`;
}

async function main(argv) {
  const o = parseArgs(argv);
  const report = o.live ? await live(o, process.env)
    : { mode: 'plan', verdict: 'PLANNED', limit_micro: o.maxMicro, routes: plan(process.env) };
  await write(process.stderr, summary(report));
  await write(process.stdout, `${JSON.stringify(report)}\n`);
  return report.verdict === 'FAIL' ? 1 : 0;
}

const isEntry = () => { try { return realpathSync(SELF) === realpathSync(process.argv[1]); } catch { return false; } };
if (process.argv[1] && isEntry()) {
  main(process.argv.slice(2)).then((code) => process.exit(code), async (e) => {
    const expected = e instanceof Refusal || e instanceof B.BudgetRefusal;
    await write(process.stderr, expected ? `llm-health: refused: ${e.message}\n${USAGE}\n` : `llm-health: internal error: ${String(e?.message ?? e).slice(0, 200)}\n`);
    process.exit(expected ? 2 : 1);
  });
}
