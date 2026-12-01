#!/usr/bin/env node
// one-shot Gemini API launcher.
// Sends ONE tool-free prompt to the Gemini Developer API (generateContent), billed to the Google account named by
// HIMMEL_GEMINI_ACCOUNT, under the same cap / reserve / settle ledger as the Anthropic and OpenAI API lanes
// (scripts/lib/api-credit-state.mjs), kept on its own roster so the three never share an account.
//
// Usage: node gemini-api.mjs -p [prompt] --model M --max-budget-usd N --corpus C --purpose P
//                            [--output-format text|json] [--effort minimal|low|medium|high]
//                            [--append-system-prompt-file F]  (no other flags)
//        With no prompt after -p the prompt is read from stdin (a TTY and a prompt over 8 MiB are refused).
// Env:   HIMMEL_API_LANE=on  HIMMEL_GEMINI_ACCOUNT=<A|B|C|D>   (auto is not supported)
//        [HIMMEL_GEMINI_CREDIT_CONFIG=<roster>] default ~/.himmel/state/api-credit-gemini/config.json
//        [HIMMEL_GEMINI_BASE_URL=<url>] loopback-only test seam, default https://generativelanguage.googleapis.com/v1beta
//        [HIMMEL_API_CALL_TIMEOUT_S=<seconds>] the call is aborted at this age (default 3600)
//        The key is read only from key-<account>.env beside the roster's ledger (one line, GEMINI_API_KEY=<key>,
//        a regular file opened without following symlinks, mode 600, owned by the caller). GEMINI_API_KEY and
//        GOOGLE_API_KEY in the environment are never used. The key travels only in the x-goog-api-key header: never
//        in a URL, a log, a command line or a file.
//        The roster must set enforce_budget true and cap_usd at or under 75.000000 (the AI Studio spend cap).
//        Both launchers check --corpus and --purpose and the full outbound payload against scripts/guardrails/egress-matrix.json
//        before reading the key or reserving credit.
// The spend is bounded before the request: maxOutputTokens (thinking tokens count toward it) is derived from the
//        budget, the model's output price and an upper bound of the input size, so a call cannot cost more than
//        --max-budget-usd. Cached input (implicit caching) is billed at the cached rate, thinking tokens as output.
// Exit:  0 the response completed; 1 the call failed or the response was incomplete (cost settled where known);
//        2 a refusal before any request; 6 the account's key was rejected;
//        124 the call timed out (cost unknown, the reservation is marked unknown).
import { closeSync, constants as fsConstants, existsSync, fstatSync, lstatSync, openSync, readFileSync, readSync, readlinkSync, realpathSync } from 'node:fs';
import { createRequire } from 'node:module';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { evaluate, loadMatrix } from '../guardrails/egress-matrix-eval.mjs';
import { configuredAccount, creditState } from '../lib/api-credit-state.mjs';

const require = createRequire(import.meta.url);
const { phiListPaths } = require('../guardrails/phi-list-paths.cjs');

const HERE = dirname(fileURLToPath(import.meta.url));
export const MAX_PROMPT = 8 * 1024 * 1024;
const MAX_GOOGLE_CAP = 75000000n;
const DEFAULT_BASE_URL = 'https://generativelanguage.googleapis.com/v1beta';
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
  const o = { prompt: undefined, model: '', budget: '', corpus: '', purpose: '', format: 'text', effort: '', sysFile: '', p: false };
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
    else if (a === '--corpus') o.corpus = value(i++, a);
    else if (a === '--purpose') o.purpose = value(i++, a);
    else if (a === '--output-format') o.format = value(i++, a);
    else if (a === '--effort') o.effort = value(i++, a);
    else if (a === '--append-system-prompt-file') o.sysFile = value(i++, a);
    else refuse(`unsupported flag ${a.slice(0, 40)}`);
  }
  if (!o.p) refuse('-p is required');
  if (!o.corpus) refuse('--corpus is required');
  if (!o.purpose) refuse('--purpose is required');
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

function readFdBounded(fd, maxBytes, overMsg) {
  const chunks = [];
  let total = 0;
  const scratch = Buffer.allocUnsafe(Math.min(65536, maxBytes + 1));
  for (;;) {
    const n = readSync(fd, scratch, 0, Math.min(scratch.length, maxBytes + 1 - total), null);
    if (n === 0) break;
    total += n;
    if (total > maxBytes) refuse(overMsg);
    chunks.push(Buffer.from(scratch.subarray(0, n)));
  }
  return Buffer.concat(chunks, total);
}

function readKey(dir, letter) {
  const path = join(dir, `key-${letter}.env`);
  if (typeof fsConstants.O_NOFOLLOW !== 'number' || fsConstants.O_NOFOLLOW === 0) {
    refuse('O_NOFOLLOW is required to open key files without following symlinks');
  }
  const flags = fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW | (fsConstants.O_NONBLOCK ?? 0);
  let fd;
  try { fd = openSync(path, flags); } catch (e) {
    if (e?.code === 'ELOOP') refuse(`key file for account ${letter} is a symlink`);
    if (e?.code === 'ENOENT') refuse(`no key file for account ${letter}`);
    refuse(`key file for account ${letter} is unreadable`);
  }
  let text;
  try {
    const st = fstatSync(fd);
    if (!st.isFile()) refuse(`key file for account ${letter} is not a regular file`);
    if ((st.mode & 0o777) !== 0o600) refuse(`key file for account ${letter} must be mode 600`);
    if (st.uid !== process.getuid()) refuse(`key file for account ${letter} is not owned by the caller`);
    text = readFdBounded(fd, 4096, `key file for account ${letter} is over 4 KiB`).toString('utf8');
  } catch (e) {
    if (e instanceof Refusal) throw e;
    refuse(`key file for account ${letter} is unreadable`);
  } finally {
    try { closeSync(fd); } catch { }
  }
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
  return t.replace(/(?:AIza[0-9A-Za-z_-]*)?ya29\.[0-9A-Za-z_.-]{8,}|AIza[0-9A-Za-z_-]{20,}/g, '[redacted]');
}
export const oneLine = (text, key) => redact(text, key).replace(/\s+/g, ' ').trim().slice(0, 200);

function stripTrailingSlash(raw) {
  const s = String(raw).replace(/\/+$/, '');
  return s || '/';
}
function normListEntry(raw) {
  const folded = String(raw).trim().replace(/\\/g, '/').replace(/\/+$/, '');
  return folded || '/';
}
function expandTilde(raw, env) {
  return raw.startsWith('~/') && env.HOME ? `${stripTrailingSlash(env.HOME)}/${raw.slice(2)}` : raw;
}
const nativeRealpath = (p) => (realpathSync.native ? realpathSync.native(p) : realpathSync(p));
function canonPath(p) {
  try { return stripTrailingSlash(nativeRealpath(p)); } catch { }
  let cur = stripTrailingSlash(p);
  const rest = [];
  while (cur) {
    try {
      const real = nativeRealpath(cur);
      return rest.length ? stripTrailingSlash(join(real, ...rest)) : stripTrailingSlash(real);
    } catch { }
    const up = dirname(cur);
    if (up === cur) break;
    rest.unshift(cur.slice(up.length).replace(/^\/+/, ''));
    cur = up;
  }
  return stripTrailingSlash(p);
}
export function readInputFile(file, flagName, beforeOpen) {
  let real;
  try { real = nativeRealpath(file); } catch { refuse(`${flagName} is unreadable`); }
  if (beforeOpen) beforeOpen(real);
  if (typeof fsConstants.O_NOFOLLOW !== 'number' || fsConstants.O_NOFOLLOW === 0) {
    refuse('O_NOFOLLOW is required to open input files safely');
  }
  let fd;
  try { fd = openSync(real, fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW | (fsConstants.O_NONBLOCK ?? 0)); } catch {
    refuse(`${flagName} is unreadable`);
  }
  let text;
  try {
    const st = fstatSync(fd);
    if (!st.isFile()) refuse(`${flagName} is not a regular file`);
    if (st.size > MAX_PROMPT) refuse(`${flagName} over 8 MiB`);
    if (process.platform === 'linux') {
      let fdPath;
      try { fdPath = readlinkSync(`/proc/self/fd/${fd}`); } catch { refuse(`${flagName} could not verify opened descriptor`); }
      if (fdPath !== real) refuse(`${flagName} changed during open`);
      if (beforeOpen) beforeOpen(fdPath);
    }
    const buf = readFdBounded(fd, MAX_PROMPT, `${flagName} over 8 MiB`);
    if (process.platform === 'linux') {
      let afterFdPath;
      try { afterFdPath = readlinkSync(`/proc/self/fd/${fd}`); } catch { refuse(`${flagName} changed during read`); }
      if (afterFdPath !== real) refuse(`${flagName} changed during read`);
    } else {
      let afterReal, afterStat;
      try { afterReal = nativeRealpath(file); afterStat = lstatSync(real); } catch { refuse(`${flagName} changed during read`); }
      if (afterReal !== real || afterStat.dev !== st.dev || afterStat.ino !== st.ino) {
        refuse(`${flagName} changed during read`);
      }
    }
    try { text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(buf); } catch { refuse(`${flagName} is not valid UTF-8`); }
    if (Buffer.byteLength(text, 'utf8') > MAX_PROMPT) refuse(`${flagName} over 8 MiB`);
  } catch (e) {
    if (e instanceof Refusal) throw e;
    refuse(`${flagName} is unreadable`);
  } finally {
    try { closeSync(fd); } catch { }
  }
  return { real, text };
}
const pathUnder = (p, root) => root === '/' || p === root || p.startsWith(`${root}/`);

function hasSalusMarker(p) {
  let d = p;
  for (;;) {
    if (existsSync(join(d, '.salus'))) return true;
    const up = dirname(d);
    if (up === d) return false;
    d = up;
  }
}

function collectPhiRoots(env) {
  const roots = new Set();
  for (const name of ['phi-roots', 'egress-denylist']) {
    const { rc, paths, unprovable } = phiListPaths(name, env);
    if (rc === 2) refuse(`egress: PHI list directory is unprovable (${unprovable || name})`);
    if (rc !== 0) continue;
    for (const file of paths) {
      let content;
      try { content = readFileSync(file, 'utf8'); } catch { refuse(`egress: PHI list ${name} is unreadable`); }
      for (const rawLine of content.split('\n')) {
        const line = rawLine.trim();
        if (!line || line.startsWith('#')) continue;
        const expanded = expandTilde(line, env);
        const rawEntry = stripTrailingSlash(expanded);
        const foldedEntry = normListEntry(expanded);
        roots.add(rawEntry);
        roots.add(canonPath(rawEntry));
        roots.add(foldedEntry);
        roots.add(canonPath(foldedEntry));
      }
    }
  }
  return [...roots];
}

function rootPair(raw) {
  if (!raw) return null;
  const n = stripTrailingSlash(raw);
  return { raw: n, real: canonPath(n) };
}

export function checkEgress({ corpus, purpose, provider, texts, files = [], env = process.env }) {
  if (!corpus) refuse('--corpus is required');
  if (!purpose) refuse('--purpose is required');
  let matrix;
  try { matrix = loadMatrix(); } catch { refuse('egress: matrix is unreadable'); }
  if (!matrix?.corpora || !Object.hasOwn(matrix.corpora, corpus)) refuse(`egress: unknown corpus ${corpus}`);
  if (!Array.isArray(matrix.purposes) || !matrix.purposes.includes(purpose)) refuse(`egress: unknown purpose ${purpose}`);
  const checkCell = (c, why = '') => {
    const { verdict, note } = evaluate(matrix, c, provider, purpose);
    if (verdict !== 'allow') {
      refuse(`egress denied${why ? ` (${why})` : ''}: ${c} x ${provider} x ${purpose} is ${verdict}${note ? ` (${note.slice(0, 120)})` : ''}`);
    }
  };
  checkCell(corpus);

  const phiRoots = collectPhiRoots(env);
  const luna = rootPair(env.LUNA_VAULT || env.LUNA_VAULT_PATH);
  const handover = rootPair(env.HANDOVER_DIR);
  const classify = (raw) => {
    const expanded = expandTilde(raw, env);
    const n = stripTrailingSlash(expanded);
    const c = canonPath(expanded);
    const nf = stripTrailingSlash(expanded.replace(/\\/g, '/'));
    const cf = stripTrailingSlash(c.replace(/\\/g, '/'));
    if (hasSalusMarker(c) || (n !== c && hasSalusMarker(n))) return 'salus';
    for (const r of phiRoots) {
      if (pathUnder(n, r) || pathUnder(c, r) || pathUnder(r, n) || pathUnder(r, c)
        || pathUnder(nf, r) || pathUnder(cf, r)) return 'salus';
    }
    if (luna && (pathUnder(n, luna.raw) || pathUnder(c, luna.real))) {
      return (pathUnder(n, `${luna.raw}/Clippings`) || pathUnder(c, `${luna.real}/Clippings`)) ? 'luna-clippings' : 'luna-personal';
    }
    if (handover && (pathUnder(n, handover.raw) || pathUnder(c, handover.real))) return 'handover-state';
    return null;
  };

  const cwdCorpus = classify(process.cwd());
  if (cwdCorpus) checkCell(cwdCorpus, 'working directory');
  for (const f of files) {
    if (!f) continue;
    const fc = classify(f);
    if (fc) checkCell(fc, 'input file');
    const lex = resolve(f);
    if (lex !== f) {
      const lc = classify(lex);
      if (lc) checkCell(lc, 'input file');
    }
  }

  const MAX_EGRESS_CANDIDATES = 20000;
  const MAX_PATH_SCAN_LEN = 4096;
  const MAX_PATH_PREFIXES = 32;
  const isPathIdentChar = (c) => (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
    || c === 46 || c === 95 || c === 64 || c === 43 || c === 47 || c === 45;
  const isHorizSpace = (c) => c === 32 || c === 9 || c === 11 || c === 12;
  const isPrefixBreak = (c) => isHorizSpace(c) || c === 34 || c === 39 || c === 96
    || c === 60 || c === 62 || c === 124 || c === 41 || c === 44 || c === 59 || c === 93 || c === 125;
  const seenPaths = new Set();
  const salusTagRe = /(?:^|\n)\s*(?:repo|corpus)\s*:\s*["']?salus["']?(?:\s|$)/i;
  const salusSegRe = /(?:^|[\s"'`(,=])[^\s"'`<>|]*\/\.salus(?:\/|$|[\s"'`),:;])/m;
  const checkCandidate = (rawCand) => {
    const cand = rawCand.replace(/[.:;)]+$/, '');
    if (!cand || seenPaths.has(cand)) return;
    if (seenPaths.size >= MAX_EGRESS_CANDIDATES) {
      refuse(`egress: too many path candidates in payload (>${MAX_EGRESS_CANDIDATES})`);
    }
    seenPaths.add(cand);
    const pc = classify(cand);
    if (pc) checkCell(pc, 'payload path');
  };
  for (const text of texts) {
    if (!text) continue;
    if (salusTagRe.test(text)) checkCell('salus', 'payload marker');
    if (salusSegRe.test(text)) checkCell('salus', 'payload .salus path');
    for (const r of phiRoots) {
      if (r !== '/' && text.includes(r)) checkCell('salus', 'payload PHI root');
    }
    if (luna && luna.raw !== '/' && (text.includes(luna.raw) || text.includes(luna.real))) {
      const onlyClippings = !text.replaceAll(`${luna.raw}/Clippings`, '').includes(luna.raw)
        && !text.replaceAll(`${luna.real}/Clippings`, '').includes(luna.real);
      checkCell(onlyClippings ? 'luna-clippings' : 'luna-personal', 'payload luna root');
    }
    if (handover && handover.raw !== '/' && (text.includes(handover.raw) || text.includes(handover.real))) {
      checkCell('handover-state', 'payload handover root');
    }
    for (let i = 0; i < text.length; i += 1) {
      const ch = text.charCodeAt(i);
      const isStart = (ch === 47 || (ch === 126 && text.charCodeAt(i + 1) === 47))
        && (i === 0 || !isPathIdentChar(text.charCodeAt(i - 1)));
      if (!isStart) continue;
      const cap = Math.min(text.length, i + MAX_PATH_SCAN_LEN);
      let lineEnd = i;
      while (lineEnd < cap && text.charCodeAt(lineEnd) !== 10 && text.charCodeAt(lineEnd) !== 13) lineEnd += 1;
      let prefixes = 0;
      for (let j = i + (ch === 126 ? 2 : 1); j < lineEnd && prefixes < MAX_PATH_PREFIXES; j += 1) {
        const c = text.charCodeAt(j);
        if (!isPrefixBreak(c)) continue;
        checkCandidate(text.slice(i, j));
        prefixes += 1;
        if (isHorizSpace(c)) {
          while (j + 1 < lineEnd && isHorizSpace(text.charCodeAt(j + 1))) j += 1;
        }
      }
      if (prefixes < MAX_PATH_PREFIXES) {
        let end = lineEnd;
        while (end > i && isHorizSpace(text.charCodeAt(end - 1))) end -= 1;
        if (end > i) checkCandidate(text.slice(i, end));
      }
    }
  }
}

export function baseUrl(env) {
  const raw = env.HIMMEL_GEMINI_BASE_URL;
  if (!raw) return DEFAULT_BASE_URL;
  let u;
  try { u = new URL(raw); } catch { refuse('HIMMEL_GEMINI_BASE_URL does not parse'); }
  if (u.username || u.password) refuse('HIMMEL_GEMINI_BASE_URL must not carry credentials');
  if (u.search || u.hash) refuse('HIMMEL_GEMINI_BASE_URL must not carry a query or fragment');
  if (!['http:', 'https:'].includes(u.protocol) || !['127.0.0.1', 'localhost', '[::1]'].includes(u.hostname)) {
    refuse('HIMMEL_GEMINI_BASE_URL must be a loopback URL; the key is never sent anywhere else');
  }
  return `${u.origin}${u.pathname}`.replace(/\/+$/, '');
}

export function launchContext(env, model) {
  if (env.HIMMEL_API_LANE !== 'on') refuse('api lane is OFF (set HIMMEL_API_LANE=on)');
  const letter = env.HIMMEL_GEMINI_ACCOUNT;
  if (letter === 'auto') refuse('HIMMEL_GEMINI_ACCOUNT=auto is not supported; name one account');
  if (!['A', 'B', 'C', 'D'].includes(letter)) refuse('HIMMEL_GEMINI_ACCOUNT must be A, B, C or D');
  const apiBase = baseUrl(env);
  const timeoutRaw = env.HIMMEL_API_CALL_TIMEOUT_S;
  const timeoutS = /^[1-9][0-9]{0,5}$/.test(timeoutRaw ?? '') ? Number(timeoutRaw) : 3600;
  return { letter, timeoutS, apiBase, load() {
    const configPath = env.HIMMEL_GEMINI_CREDIT_CONFIG || join(homedir(), '.himmel/state/api-credit-gemini/config.json');
    const base = { ...env, HIMMEL_API_ACCOUNT: letter, HIMMEL_API_CREDIT_CONFIG: configPath, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' };
    delete base.HIMMEL_API_CREDIT_STATE;
    const roster = configuredAccount(base);
    if (roster.verdict) refuse(`roster: ${roster.reason}`);
    if (roster.enforce_budget !== true) refuse('roster: enforce_budget must be true for the Google lane');
    const capMicro = parseBudget(roster.cap_usd);
    if (capMicro > MAX_GOOGLE_CAP) refuse('roster: cap_usd must be at most 75.000000 for the Google lane');
    const stateDir = dirname(roster.ledger_path);
    const ledgerEnv = { ...base, HIMMEL_API_CREDIT_SNAPSHOT: join(stateDir, 'snapshot.json') };
    return { ledgerEnv, key: readKey(stateDir, letter), price: priceOf(model) };
  } };
}

export function reserve(ledgerEnv, jobId, budgetMicro, extra = {}) {
  const reserved = creditState('reserve', { id: jobId, usd: microText(budgetMicro), ...extra }, ledgerEnv);
  if (reserved.verdict !== 'PROCEED') refuse(`ledger: ${reserved.reason ?? reserved.verdict}${reserved.detail ? ` (${reserved.detail})` : ''}`);
  if (reserved.over_estimate) {
    creditState('settle', { id: jobId, usd: '0', completion: 'verified' }, ledgerEnv);
    refuse('ledger: insufficient-headroom');
  }
}
export function warnLedger(tool, op, r) {
  if (r.verdict !== 'PROCEED') process.stderr.write(`${tool}: warning: ledger ${op} returned ${r.verdict} (${r.reason ?? 'no reason'})\n`);
  return r.verdict === 'PROCEED';
}
export function unknownNote(tool, jobId, ledgerEnv) {
  const ok = warnLedger(tool, 'unknown', creditState('unknown', { id: jobId }, ledgerEnv));
  return ok ? 'its cost is unknown and the reservation is marked unknown' : 'its cost is unknown (failed to mark reservation unknown)';
}
export function warnSettle(tool, r) {
  return warnLedger(tool, 'settle', r);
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
  const { letter, timeoutS, apiBase } = ctx;

  const prompt = o.prompt ?? await readStdin();
  if (Buffer.byteLength(prompt) > MAX_PROMPT) refuse('prompt over 8 MiB');
  if (!prompt.trim()) refuse('the prompt is empty');
  let system = '';
  let sysReal = '';
  if (o.sysFile) {
    const read = readInputFile(o.sysFile, '--append-system-prompt-file', (real) => {
      checkEgress({ corpus: o.corpus, purpose: o.purpose, provider: 'google-gemini-api', texts: [], files: [o.sysFile, real], env });
    });
    sysReal = read.real;
    system = read.text;
  }

  checkEgress({
    corpus: o.corpus, purpose: o.purpose, provider: 'google-gemini-api',
    texts: [system, prompt], files: o.sysFile ? [o.sysFile, sysReal] : [], env,
  });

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
    const res = await fetch(`${apiBase}/models/${o.model}:generateContent`, {
      method: 'POST',
      headers: { 'x-goog-api-key': key, 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
      redirect: 'error',
      signal: ctl.signal,
    });
    status = res.status;
    text = await res.text();
  } catch (e) {
    const note = unknownNote('gemini-api', jobId, ledgerEnv);
    if (timedOut) {
      process.stderr.write(`gemini-api: call timed out after ${timeoutS}s; ${note}\n`);
      return 124;
    }
    process.stderr.write(`gemini-api: call failed before a response (${oneLine(e?.cause?.code || e?.name || 'network error', key)}); ${note}\n`);
    return 1;
  } finally { clearTimeout(timer); }

  let data = null;
  try { data = JSON.parse(text); } catch { data = null; }

  if (status < 200 || status >= 300) {
    if (status >= 500) {
      const note = unknownNote('gemini-api', jobId, ledgerEnv);
      process.stderr.write(`gemini-api: call failed (HTTP ${status}): ${oneLine(data?.error?.message ?? text, key)}; ${note}\n`);
      return 1;
    }
    warnSettle('gemini-api', creditState('settle', { id: jobId, usd: '0', completion: 'verified' }, ledgerEnv));
    if (keyRejected(status, data)) {
      const rejOk = warnLedger('gemini-api', 'key-rejected', creditState('key-rejected', {}, ledgerEnv));
      process.stderr.write(`gemini-api: account ${letter} rejected the key${rejOk ? '' : ' (failed to mark key rejected)'}\n`);
      return 6;
    }
    process.stderr.write(`gemini-api: call failed (HTTP ${status}): ${oneLine(data?.error?.message ?? text, key)}\n`);
    return 1;
  }

  const t = data && typeof data === 'object' ? usageOf(data.usageMetadata) : null;
  if (!t) {
    const note = unknownNote('gemini-api', jobId, ledgerEnv);
    process.stderr.write(`gemini-api: the response carried no usable usage; ${note}\n`);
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
