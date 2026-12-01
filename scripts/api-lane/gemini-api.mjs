#!/usr/bin/env node
// one-shot Gemini API launcher.
// Sends ONE tool-free prompt to the Gemini Developer API (generateContent), billed to the Google account named by
// HIMMEL_GEMINI_ACCOUNT, under the same cap / reserve / settle ledger as the Anthropic and OpenAI API lanes
// (scripts/lib/api-credit-state.mjs), kept on its own roster so the three never share an account.
//
// Usage: node gemini-api.mjs -p [prompt] --model M --max-budget-usd N [--output-format text|json]
//                            [--effort minimal|low|medium|high] [--append-system-prompt-file F]  (no other flags)
//        With no prompt after -p the prompt is read from stdin (a TTY and a prompt over 8 MiB are refused).
// Env:   HIMMEL_API_LANE=on  HIMMEL_GEMINI_ACCOUNT=<A|B|C|D>   (auto is not supported)
//        [HIMMEL_GEMINI_CREDIT_CONFIG=<roster>] default ~/.himmel/state/api-credit-gemini/config.json
//        [HIMMEL_GEMINI_BASE_URL=<url>] test seam, default https://generativelanguage.googleapis.com/v1beta
//        [HIMMEL_API_CALL_TIMEOUT_S=<seconds>] the call is aborted at this age (default 3600)
//        The key is read only from key-<account>.env beside the roster's ledger (one line, GEMINI_API_KEY=<key>,
//        a regular file, mode 600, owned by the caller). GEMINI_API_KEY and GOOGLE_API_KEY in the environment are
//        never used. The key travels only in the x-goog-api-key header: never in a URL, a log, a command line or a file.
//        The roster should set enforce_budget true and a cap_usd under the AI Studio project spend cap.
// The spend is bounded before the request: maxOutputTokens (thinking tokens count toward it) is derived from the
//        budget, the model's output price and an upper bound of the input size, so a call cannot cost more than
//        --max-budget-usd. Cached input (implicit caching) is billed at the cached rate, thinking tokens as output.
// Exit:  0 the response completed; 1 the call failed or the response was incomplete (cost settled where known);
//        2 a refusal before any request; 6 the account's key was rejected;
//        124 the call timed out (cost unknown, the reservation is marked unknown).
import { lstatSync, readFileSync, realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { configuredAccount, creditState } from '../lib/api-credit-state.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
export const MAX_PROMPT = 8 * 1024 * 1024;
const MAX_OUT_CAP = 65536;
const MIN_OUT = 16;
const EFFORTS = ['minimal', 'low', 'medium', 'high'];

export class Refusal extends Error {}
export const refuse = (reason) => { throw new Refusal(reason); };

export function out(stream, text) {
  return new Promise((done) => stream.write(text, () => done()));
}
export async function finish(code) {
  await Promise.all([out(process.stdout, ''), out(process.stderr, '')]);
  process.exit(code);
}

export function parseBudget(text) {
  if (!/^(0|[1-9][0-9]{0,6})(\.[0-9]{1,6})?$/.test(text)) refuse('--max-budget-usd must be a decimal with at most 6 places');
  const [whole, frac = ''] = text.split('.');
  const micro = BigInt(whole) * 1000000n + BigInt(frac.padEnd(6, '0'));
  if (micro <= 0n) refuse('--max-budget-usd must be positive');
  return micro;
}
export function checkModel(model) {
  if (!/^[A-Za-z0-9._-]{1,64}$/.test(model)) refuse('--model is missing or not a valid model id');
}

function parseArgs(argv) {
  const o = { prompt: undefined, model: '', budget: '', format: 'text', effort: '', sysFile: '', p: false };
  const value = (i, flag) => {
    const v = argv[i + 1];
    if (v === undefined || v.startsWith('--')) refuse(`${flag} needs a value`);
    return v;
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '-p') {
      o.p = true;
      if (argv[i + 1] !== undefined && !argv[i + 1].startsWith('--')) o.prompt = argv[++i];
    } else if (a === '--model') o.model = value(i++, a);
    else if (a === '--max-budget-usd') o.budget = value(i++, a);
    else if (a === '--output-format') o.format = value(i++, a);
    else if (a === '--effort') o.effort = value(i++, a);
    else if (a === '--append-system-prompt-file') o.sysFile = value(i++, a);
    else refuse(`unsupported flag ${a.slice(0, 40)}`);
  }
  if (!o.p) refuse('-p is required');
  if (!['text', 'json'].includes(o.format)) refuse('--output-format must be text or json');
  if (o.effort && !EFFORTS.includes(o.effort)) refuse(`--effort must be one of ${EFFORTS.join(', ')}`);
  checkModel(o.model);
  o.budgetMicro = parseBudget(o.budget);
  return o;
}

async function readStdin() {
  if (process.stdin.isTTY) refuse('no prompt given and stdin is a terminal');
  const chunks = [];
  let size = 0;
  for await (const c of process.stdin) {
    size += c.length;
    if (size > MAX_PROMPT) refuse('prompt over 8 MiB');
    chunks.push(c);
  }
  return Buffer.concat(chunks).toString('utf8');
}

function readKey(dir, letter) {
  const path = join(dir, `key-${letter}.env`);
  let st;
  try { st = lstatSync(path); } catch { refuse(`no key file for account ${letter}`); }
  if (!st.isFile()) refuse(`key file for account ${letter} is not a regular file`);
  if ((st.mode & 0o777) !== 0o600) refuse(`key file for account ${letter} must be mode 600`);
  if (st.uid !== process.getuid()) refuse(`key file for account ${letter} is not owned by the caller`);
  let text;
  try { text = readFileSync(path, 'utf8'); } catch { refuse(`key file for account ${letter} is unreadable`); }
  const m = /^GEMINI_API_KEY=([\x21-\x7e]+)\n?$/.exec(text);
  if (!m) refuse(`key file for account ${letter} is not one GEMINI_API_KEY=<key> line`);
  return m[1];
}

function nanoPerToken(price) {
  const n = Math.round(price * 1000);
  if (!Number.isFinite(price) || price < 0 || Math.abs(n - price * 1000) > 1e-6) refuse('price table entry is malformed');
  return BigInt(n);
}
function priceOf(model) {
  let table;
  try { table = JSON.parse(readFileSync(join(HERE, 'gemini-prices.json'), 'utf8')); } catch { refuse('price table is unreadable'); }
  if (!table?.models || !Object.hasOwn(table.models, model)) refuse(`no price for model ${model}`);
  const p = table.models[model];
  return { input: nanoPerToken(p.input), cached: nanoPerToken(p.cached_input), output: nanoPerToken(p.output),
    batchInput: nanoPerToken(p.batch_input), batchOutput: nanoPerToken(p.batch_output), effort: p.effort !== false };
}

export const microText = (m) => `${m / 1000000n}.${String(m % 1000000n).padStart(6, '0')}`;

export function redact(text, key) {
  let t = String(text);
  if (key) t = t.split(key).join('[redacted]');
  return t.replace(/AIza[0-9A-Za-z_-]{20,}/g, '[redacted]').replace(/ya29\.[0-9A-Za-z_.-]{8,}/g, '[redacted]');
}
export const oneLine = (text, key) => redact(text, key).replace(/\s+/g, ' ').trim().slice(0, 200);

export function launchContext(env, model) {
  if (env.HIMMEL_API_LANE !== 'on') refuse('api lane is OFF (set HIMMEL_API_LANE=on)');
  const letter = env.HIMMEL_GEMINI_ACCOUNT;
  if (letter === 'auto') refuse('HIMMEL_GEMINI_ACCOUNT=auto is not supported; name one account');
  if (!['A', 'B', 'C', 'D'].includes(letter)) refuse('HIMMEL_GEMINI_ACCOUNT must be A, B, C or D');
  const timeoutRaw = env.HIMMEL_API_CALL_TIMEOUT_S;
  const timeoutS = /^[1-9][0-9]{0,5}$/.test(timeoutRaw ?? '') ? Number(timeoutRaw) : 3600;
  return { letter, timeoutS, load() {
    const configPath = env.HIMMEL_GEMINI_CREDIT_CONFIG || join(homedir(), '.himmel/state/api-credit-gemini/config.json');
    const base = { ...env, HIMMEL_API_ACCOUNT: letter, HIMMEL_API_CREDIT_CONFIG: configPath, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' };
    delete base.HIMMEL_API_CREDIT_STATE;
    const roster = configuredAccount(base);
    if (roster.verdict) refuse(`roster: ${roster.reason}`);
    const stateDir = dirname(roster.ledger_path);
    const ledgerEnv = { ...base, HIMMEL_API_CREDIT_SNAPSHOT: join(stateDir, 'snapshot.json') };
    return { ledgerEnv, key: readKey(stateDir, letter), price: priceOf(model) };
  } };
}
export const baseUrl = (env) => (env.HIMMEL_GEMINI_BASE_URL || 'https://generativelanguage.googleapis.com/v1beta').replace(/\/+$/, '');

export function reserve(ledgerEnv, jobId, budgetMicro) {
  const reserved = creditState('reserve', { id: jobId, usd: microText(budgetMicro) }, ledgerEnv);
  if (reserved.verdict !== 'PROCEED') refuse(`ledger: ${reserved.reason ?? reserved.verdict}`);
  if (reserved.over_estimate) {
    creditState('settle', { id: jobId, usd: '0', completion: 'verified' }, ledgerEnv);
    refuse('ledger: insufficient-headroom');
  }
}
export function warnSettle(tool, r) {
  if (r.verdict !== 'PROCEED') process.stderr.write(`${tool}: warning: ledger settle returned ${r.verdict} (${r.reason ?? 'no reason'})\n`);
}
export const keyRejected = (status, data) => status === 401 || status === 403
  || (status === 400 && JSON.stringify(data?.error?.details ?? '').includes('API_KEY_INVALID'));

export function usageOf(u) {
  const n = (v) => (v === undefined ? 0 : v);
  const t = { prompt: u?.promptTokenCount, cached: n(u?.cachedContentTokenCount), answer: n(u?.candidatesTokenCount), thinking: n(u?.thoughtsTokenCount) };
  return Object.values(t).every((v) => Number.isSafeInteger(v) && v >= 0) && t.cached <= t.prompt ? t : null;
}
export const textOf = (response) => (Array.isArray(response?.candidates?.[0]?.content?.parts) ? response.candidates[0].content.parts : [])
  .filter((p) => typeof p?.text === 'string' && p.thought !== true).map((p) => p.text).join('');

async function main() {
  const o = parseArgs(process.argv.slice(2));
  const env = process.env;
  const ctx = launchContext(env, o.model);
  const { letter, timeoutS } = ctx;

  const prompt = o.prompt ?? await readStdin();
  if (Buffer.byteLength(prompt) > MAX_PROMPT) refuse('prompt over 8 MiB');
  if (!prompt.trim()) refuse('the prompt is empty');
  let system = '';
  if (o.sysFile) {
    try { system = readFileSync(o.sysFile, 'utf8'); } catch { refuse('--append-system-prompt-file is unreadable'); }
  }

  const { ledgerEnv, key, price } = ctx.load();
  if (o.effort && !price.effort) refuse(`--effort is not supported for model ${o.model}`);
  const inputUpper = BigInt(Buffer.byteLength(system) + Buffer.byteLength(prompt) + 256);
  const room = o.budgetMicro * 1000n - inputUpper * price.input;
  let maxOut = room > 0n && price.output > 0n ? room / price.output : 0n;
  if (maxOut > BigInt(MAX_OUT_CAP)) maxOut = BigInt(MAX_OUT_CAP);
  if (maxOut < BigInt(MIN_OUT)) refuse('budget too small for this prompt and model');

  const jobId = `gemini-${Date.now()}-${process.pid}`;
  reserve(ledgerEnv, jobId, o.budgetMicro);

  const body = { contents: [{ role: 'user', parts: [{ text: prompt }] }], generationConfig: { maxOutputTokens: Number(maxOut) } };
  if (system) body.systemInstruction = { parts: [{ text: system }] };
  if (o.effort) body.generationConfig.thinkingConfig = { thinkingLevel: o.effort };

  const ctl = new AbortController();
  let timedOut = false;
  const timer = setTimeout(() => { timedOut = true; ctl.abort(); }, timeoutS * 1000);
  let status, text;
  try {
    const res = await fetch(`${baseUrl(env)}/models/${o.model}:generateContent`, {
      method: 'POST',
      headers: { 'x-goog-api-key': key, 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
      redirect: 'error',
      signal: ctl.signal,
    });
    status = res.status;
    text = await res.text();
  } catch (e) {
    creditState('unknown', { id: jobId }, ledgerEnv);
    if (timedOut) {
      process.stderr.write(`gemini-api: call timed out after ${timeoutS}s; its cost is unknown and the reservation is marked unknown\n`);
      return 124;
    }
    process.stderr.write(`gemini-api: call failed before a response (${oneLine(e?.cause?.code || e?.name || 'network error', key)}); its cost is unknown and the reservation is marked unknown\n`);
    return 1;
  } finally { clearTimeout(timer); }

  let data = null;
  try { data = JSON.parse(text); } catch { data = null; }

  if (status < 200 || status >= 300) {
    if (status >= 500) {
      creditState('unknown', { id: jobId }, ledgerEnv);
      process.stderr.write(`gemini-api: call failed (HTTP ${status}): ${oneLine(data?.error?.message ?? text, key)}; its cost is unknown and the reservation is marked unknown\n`);
      return 1;
    }
    warnSettle('gemini-api', creditState('settle', { id: jobId, usd: '0', completion: 'verified' }, ledgerEnv));
    if (keyRejected(status, data)) {
      creditState('key-rejected', {}, ledgerEnv);
      process.stderr.write(`gemini-api: account ${letter} rejected the key\n`);
      return 6;
    }
    process.stderr.write(`gemini-api: call failed (HTTP ${status}): ${oneLine(data?.error?.message ?? text, key)}\n`);
    return 1;
  }

  const t = data && typeof data === 'object' ? usageOf(data.usageMetadata) : null;
  if (!t) {
    creditState('unknown', { id: jobId }, ledgerEnv);
    process.stderr.write('gemini-api: the response carried no usable usage; its cost is unknown and the reservation is marked unknown\n');
    return 1;
  }
  const nanoCost = BigInt(t.prompt - t.cached) * price.input + BigInt(t.cached) * price.cached + BigInt(t.answer + t.thinking) * price.output;
  const costMicro = (nanoCost + 999n) / 1000n;
  warnSettle('gemini-api', creditState('settle', { id: jobId, usd: microText(costMicro), completion: 'verified' }, ledgerEnv));
  creditState('key-ok', {}, ledgerEnv);

  const result = textOf(data);
  const reason = data.candidates?.[0]?.finishReason;
  const ok = reason === 'STOP';
  if (o.format === 'json') {
    await out(process.stdout, `${JSON.stringify({
      type: 'result', subtype: ok ? 'success' : 'error_incomplete', is_error: !ok, result, model: data.modelVersion ?? o.model,
      total_cost_usd: Number(microText(costMicro)),
      usage: { input_tokens: t.prompt, cached_input_tokens: t.cached, output_tokens: t.answer, reasoning_tokens: t.thinking },
      response_id: data.responseId ?? null, account: letter,
    })}\n`);
  } else if (result) await out(process.stdout, result.endsWith('\n') ? result : `${result}\n`);
  if (ok) return 0;
  process.stderr.write(data.promptFeedback?.blockReason
    ? `gemini-api: blocked: ${oneLine(data.promptFeedback.blockReason, key)}\n`
    : `gemini-api: incomplete: ${oneLine(reason ?? 'unknown', key)}\n`);
  return 1;
}

const isEntry = () => { try { return realpathSync(fileURLToPath(import.meta.url)) === realpathSync(process.argv[1]); } catch { return false; } };
if (process.argv[1] && isEntry()) {
  main().then(finish, async (e) => {
    if (e instanceof Refusal) {
      process.stderr.write(`gemini-api: refused: ${e.message}\n`);
      return finish(2);
    }
    process.stderr.write(`gemini-api: internal error: ${oneLine(e?.message ?? e, '')}\n`);
    return finish(1);
  });
}
