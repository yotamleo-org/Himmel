#!/usr/bin/env node
// one-shot Gemini API launcher.
// Sends one prompt (tool-free by default) to the Gemini Developer API (generateContent), billed to the Google account named by
// HIMMEL_GEMINI_ACCOUNT, under the same cap / reserve / settle ledger as the Anthropic and OpenAI API lanes
// (scripts/lib/api-credit-state.mjs), kept on its own roster so the three never share an account.
//
// Usage: node gemini-api.mjs -p [prompt] --model M --max-budget-usd N --corpus C --purpose P
//                            [--output-format text|json] [--effort minimal|low|medium|high]
//                            [--append-system-prompt-file F] [--tools Read,Glob,Grep --tool-root DIR --tool-ref SHA]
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
// Exit:  0 the response completed; 1 the call failed, the response was incomplete, or ledger settlement failed after
//        printing the result (cost settled where known); 2 a refusal before any request; 6 the account's key was
//        rejected; 124 the call timed out (cost unknown, the reservation is marked unknown).
import { execFileSync } from 'node:child_process';
import { closeSync, constants as fsConstants, existsSync, fstatSync, lstatSync, openSync, readFileSync, readSync, readlinkSync, realpathSync } from 'node:fs';
import { request as httpRequest } from 'node:http';
import { request as httpsRequest } from 'node:https';
import { createRequire } from 'node:module';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readonlyTools, toolBudget, ToolRefusal } from './readonly-tools.mjs';
import { evaluate, loadMatrix } from '../guardrails/egress-matrix-eval.mjs';
import { configuredAccount, creditState } from '../lib/api-credit-state.mjs';
import { admitPrivate, DEFAULT_BASE_URL, stationEgressEnv } from '../lib/google-private-egress.mjs';
import { BudgetRefusal, LINES, openProbe } from '../verify/llm-health-budget.mjs';

const require = createRequire(import.meta.url);
const { phiListPaths } = require('../guardrails/phi-list-paths.cjs');

const HERE = dirname(fileURLToPath(import.meta.url));
export const MAX_PROMPT = 8 * 1024 * 1024;
const MAX_GOOGLE_CAP = 75000000n;
const MAX_OUT_CAP = 65536;
const MIN_OUT = 16;
// A non-streaming gemini-4 request stops here with CONTINUATION: https://docs.cloud.google.com/gemini-enterprise-agent-platform/reference/models/inference
const REQUEST_OUT_CAP = 32768n;
const MAX_REQUESTS = 6;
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
  const o = { prompt: undefined, model: '', budget: '', corpora: [], purpose: '', format: 'text', effort: '', sysFile: '', p: false };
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
    else if (a === '--keep-headroom-usd') o.keep = value(i++, a);
    else if (a === '--corpus') o.corpora.push(value(i++, a));
    else if (a === '--purpose') o.purpose = value(i++, a);
    else if (a === '--output-format') o.format = value(i++, a);
    else if (a === '--effort') o.effort = value(i++, a);
    else if (a === '--append-system-prompt-file') o.sysFile = value(i++, a);
    else if (a === '--tools') o.tools = value(i++, a);
    else if (a === '--tool-root') o.toolRoot = value(i++, a);
    else if (a === '--tool-ref') o.toolRef = value(i++, a);
    else refuse(`unsupported flag ${a.slice(0, 40)}`);
  }
  if (!o.p) refuse('-p is required');
  if (!o.corpora.length) refuse('--corpus is required');
  o.corpora = [...new Set(o.corpora)];
  if (!o.purpose) refuse('--purpose is required');
  if (!['text', 'json'].includes(o.format)) refuse('--output-format must be text or json');
  if (o.effort && !EFFORTS.includes(o.effort)) refuse(`--effort must be one of ${EFFORTS.join(', ')}`);
  checkModel(o.model);
  o.budgetMicro = parseBudget(o.budget);
  if (o.keep !== undefined && !/^(0|[1-9][0-9]{0,6})(\.[0-9]{1,6})?$/.test(o.keep)) refuse('--keep-headroom-usd must be a non-negative decimal with at most 6 places');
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
  const s = String(raw);
  if (!s) return '/';
  let end = s.length;
  while (end > 1 && s.charCodeAt(end - 1) === 47) end -= 1;
  return end === s.length ? s : s.slice(0, end);
}
function normListEntry(raw) {
  return stripTrailingSlash(String(raw).trim().replace(/\\/g, '/'));
}
function expandHome(raw, env) {
  const home = env.HOME ? stripTrailingSlash(env.HOME) : '';
  if (!home) return raw;
  if (raw.startsWith('@~/')) return `${home}/${raw.slice(3)}`;
  if (raw.startsWith('~/')) return `${home}/${raw.slice(2)}`;
  if (raw.startsWith('$HOME/')) return `${home}/${raw.slice(6)}`;
  if (raw.startsWith('${HOME}/')) return `${home}/${raw.slice(8)}`;
  return raw;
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
    if (existsSync(join(d, '.salus')) || existsSync(join(d, '.salus-profile'))) return true;
    const up = dirname(d);
    if (up === d) return false;
    d = up;
  }
}

function hasSalusTag(text) {
  const len = text.length;
  let i = 0;
  while (i < len) {
    while (i < len) {
      const c = text.charCodeAt(i);
      if (c === 32 || c === 9 || c === 13 || c === 11 || c === 12) i += 1;
      else break;
    }
    const rem = len - i;
    let keyLen = 0;
    if (rem >= 4 && text.slice(i, i + 4).toLowerCase() === 'repo') keyLen = 4;
    else if (rem >= 6 && text.slice(i, i + 6).toLowerCase() === 'corpus') keyLen = 6;
    if (keyLen > 0) {
      let k = i + keyLen;
      while (k < len && (text.charCodeAt(k) === 32 || text.charCodeAt(k) === 9)) k += 1;
      if (k < len && text.charCodeAt(k) === 58) {
        k += 1;
        while (k < len && (text.charCodeAt(k) === 32 || text.charCodeAt(k) === 9)) k += 1;
        if (k < len && (text.charCodeAt(k) === 34 || text.charCodeAt(k) === 39)) k += 1;
        if (len - k >= 5 && text.slice(k, k + 5).toLowerCase() === 'salus') {
          k += 5;
          if (k < len && (text.charCodeAt(k) === 34 || text.charCodeAt(k) === 39)) k += 1;
          if (k === len) return true;
          const nc = text.charCodeAt(k);
          if (nc === 10 || nc === 13 || nc === 32 || nc === 9 || nc === 11 || nc === 12) return true;
        }
      }
    }
    const nl = text.indexOf('\n', i);
    if (nl < 0) break;
    i = nl + 1;
  }
  return false;
}

function hasSalusSegment(text) {
  let pos = 0;
  for (;;) {
    const idx = text.indexOf('/.salus', pos);
    if (idx < 0) return false;
    const end = text.startsWith('-profile', idx + 7) ? idx + 15 : idx + 7;
    if (end === text.length) return true;
    const c = text.charCodeAt(end);
    if (c === 47 || c === 32 || c === 9 || c === 10 || c === 13 || c === 34 || c === 39 || c === 96
      || c === 41 || c === 44 || c === 58 || c === 59 || c === 93 || c === 125
      || (c === 92 && end + 1 < text.length && (text.charCodeAt(end + 1) === 110 || text.charCodeAt(end + 1) === 116 || text.charCodeAt(end + 1) === 114))) {
      return true;
    }
    pos = idx + 7;
  }
}

function trimTrailingPunct(s) {
  let end = s.length;
  while (end > 0) {
    const c = s.charCodeAt(end - 1);
    if (c === 46 || c === 58 || c === 59 || c === 41) end -= 1;
    else break;
  }
  return end === s.length ? s : s.slice(0, end);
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
        const expanded = expandHome(line, env);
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

function resolveGuardRoots(env) {
  const libDir = resolve(HERE, '../lib');
  const script = [
    'set -u',
    'cd "$1" || exit 11',
    '. ./load-dotenv.sh || exit 12',
    'dotenv_file="$(_load_dotenv_envfile)"',
    'if [ -n "$dotenv_file" ] && [ -e "$dotenv_file" ] && [ ! -r "$dotenv_file" ]; then echo "dotenv is unreadable" >&2; exit 13; fi',
    'load_dotenv LUNA_VAULT LUNA_VAULT_PATH HANDOVER_DIR >/dev/null 2>&1 || exit 14',
    '. ./handover-path.sh || exit 15',
    '. ./vault-resolve.sh || exit 16',
    'hd=""',
    'if [ -n "${HANDOVER_DIR:-}" ]; then hd="$(handover_root 2>/dev/null)" || { echo "handover root cannot be resolved" >&2; exit 21; }; else hd="$(handover_root 2>/dev/null || true)"; fi',
    'if [ -n "$hd" ]; then hreal="$(cd -P "$hd" 2>/dev/null && pwd -P)" || { echo "handover root cannot be resolved" >&2; exit 21; }; printf "H\\t%s\\t%s\\n" "$hd" "$hreal"; fi',
    'for v in "${LUNA_VAULT:-}" "${LUNA_VAULT_PATH:-}"; do',
    '  [ -n "$v" ] || continue',
    '  case "$v" in "~/"*) [ -n "${HOME:-}" ] && v="${HOME%/}/${v#~/}" ;; esac',
    '  lreal="$(cd -P "$v" 2>/dev/null && pwd -P)" || { echo "luna root cannot be resolved" >&2; exit 22; }',
    '  printf "L\\t%s\\t%s\\n" "$v" "$lreal"',
    'done',
    'vdef="$(LUNA_VAULT_PATH="" resolve_vault_root "" "${HOME:-}/.claude/luna-vaults.json" 2>/dev/null)" || { echo "luna root cannot be resolved" >&2; exit 22; }',
    'if [ -n "$vdef" ]; then',
    '  case "$vdef" in "~/"*) [ -n "${HOME:-}" ] && vdef="${HOME%/}/${vdef#~/}" ;; esac',
    '  vreal="$(cd -P "$vdef" 2>/dev/null && pwd -P)" || { echo "luna root cannot be resolved" >&2; exit 22; }',
    '  printf "L\\t%s\\t%s\\n" "$vdef" "$vreal"',
    'fi',
  ].join('\n');
  let outText;
  try {
    outText = execFileSync('bash', ['-c', script, 'gemini-roots', libDir], {
      env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (e) {
    const msg = String(e?.stderr ?? '').trim().split('\n')[0] || 'cannot resolve luna/handover roots';
    refuse(`egress: ${msg}`);
  }
  const seen = new Set();
  const lunaRoots = [];
  const handoverRoots = [];
  for (const line of outText.split('\n')) {
    if (!line) continue;
    const [kind, raw, real] = line.split('\t');
    if (!raw || !real) continue;
    const pair = { raw: stripTrailingSlash(raw), real: stripTrailingSlash(real) };
    const key = `${kind}\0${pair.raw}\0${pair.real}`;
    if (seen.has(key)) continue;
    seen.add(key);
    if (kind === 'L') lunaRoots.push(pair);
    else if (kind === 'H') handoverRoots.push(pair);
  }
  return { lunaRoots, handoverRoots };
}

export function preReservationPathScan({ corpora, purpose, provider, texts, files = [], env, stationEnv, pinnedBlob = false }) {
  let matrix;
  try { matrix = loadMatrix(); } catch { refuse('egress: matrix is unreadable'); }
  if (!Array.isArray(matrix.purposes) || !matrix.purposes.includes(purpose)) refuse(`egress: unknown purpose ${purpose}`);
  const checkCell = (c, why = '') => {
    const { verdict, note } = evaluate(matrix, c, provider, purpose);
    if (verdict === 'allow' || (verdict === 'conditional' && corpora.includes(c))) return;
    refuse(`egress denied${why ? ` (${why})` : ''}: ${c} x ${provider} x ${purpose} is ${verdict}${note ? ` (${note.slice(0, 120)})` : ''}`);
  };
  for (const corpus of corpora) {
    if (!matrix?.corpora || !Object.hasOwn(matrix.corpora, corpus)) refuse(`egress: unknown corpus ${corpus}`);
    checkCell(corpus);
  }

  const code = pinnedBlob && files.length > 0 && corpora.length === 1 && corpora[0] === 'himmel-code' && purpose === 'inference';
  checkEgressPaths({ texts, files, env, code }, checkCell);
  if (stationEnv.HOME !== env.HOME) {
    checkEgressPaths({ texts, files, env: stationEnv, code }, checkCell);
  }
}

function checkEgressPaths({ texts, files, env, code }, checkCell) {
  const phiRoots = collectPhiRoots(env);
  const { lunaRoots, handoverRoots } = resolveGuardRoots(env);
  const homeRaw = env.HOME ? stripTrailingSlash(env.HOME) : '';
  const homeReal = homeRaw ? canonPath(homeRaw) : '';
  const classify = (raw, preCanon) => {
    const expanded = expandHome(raw, env);
    const n = stripTrailingSlash(expanded);
    const c = preCanon ?? canonPath(expanded);
    const nf = stripTrailingSlash(expanded.replace(/\\/g, '/'));
    const cf = stripTrailingSlash(c.replace(/\\/g, '/'));
    if (hasSalusMarker(c) || (n !== c && hasSalusMarker(n))) return 'salus';
    for (const r of phiRoots) {
      if (pathUnder(n, r) || pathUnder(c, r) || pathUnder(r, n) || pathUnder(r, c)
        || pathUnder(nf, r) || pathUnder(cf, r)) return 'salus';
    }
    for (const luna of lunaRoots) {
      if (pathUnder(n, luna.raw) || pathUnder(c, luna.real)) {
        return (pathUnder(n, `${luna.raw}/Clippings`) || pathUnder(c, `${luna.real}/Clippings`)) ? 'luna-clippings' : 'luna-personal';
      }
    }
    for (const handover of handoverRoots) {
      if (pathUnder(n, handover.raw) || pathUnder(c, handover.real)) return 'handover-state';
    }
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

  const checkLiteral = (corpus, why) => {
    if (code && ['luna-personal', 'luna-clippings', 'handover-state'].includes(corpus)) return;
    checkCell(corpus, why);
  };
  const MAX_EGRESS_CANDIDATES = 20000;
  const MAX_PATH_SCAN_LEN = 4096;
  const MAX_PATH_PREFIXES = 32;
  const isAlphaNum = (c) => (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
  const isPathWordChar = (c) => isAlphaNum(c) || c === 46 || c === 95 || c === 47;
  const isHorizSpace = (c) => c === 32 || c === 9 || c === 11 || c === 12;
  const isPrefixBreak = (c) => isHorizSpace(c) || c === 34 || c === 39 || c === 96
    || c === 60 || c === 62 || c === 124 || c === 41 || c === 44 || c === 59 || c === 93 || c === 125;
  let candidateAttempts = 0;
  const seenRaw = new Set();
  const seenTrimmed = new Set();
  const checkCandidate = (rawCand) => {
    candidateAttempts += 1;
    if (candidateAttempts > MAX_EGRESS_CANDIDATES) {
      refuse(`egress: too many path candidates in payload (>${MAX_EGRESS_CANDIDATES})`);
    }
    if (!rawCand || seenRaw.has(rawCand)) return;
    seenRaw.add(rawCand);
    const cand = trimTrailingPunct(rawCand);
    if (!cand || seenTrimmed.has(cand)) return;
    seenTrimmed.add(cand);
    const expanded = expandHome(cand, env);
    const n = stripTrailingSlash(expanded);
    if (n === '/' || (homeRaw && n === homeRaw)) return;
    const real = canonPath(expanded);
    if (real === '/' || (homeReal && real === homeReal)) return;
    const pc = classify(expanded, real);
    if (pc) checkLiteral(pc, 'payload path');
  };
  for (const text of texts) {
    if (!text) continue;
    if (hasSalusTag(text)) checkCell('salus', 'payload marker');
    if (hasSalusSegment(text)) checkCell('salus', 'payload .salus path');
    for (const r of phiRoots) {
      if (r !== '/' && text.includes(r)) checkCell('salus', 'payload PHI root');
    }
    for (const luna of lunaRoots) {
      if (luna.raw !== '/' && (text.includes(luna.raw) || text.includes(luna.real))) {
        const onlyClippings = !text.replaceAll(`${luna.raw}/Clippings`, '').includes(luna.raw)
          && !text.replaceAll(`${luna.real}/Clippings`, '').includes(luna.real);
        checkLiteral(onlyClippings ? 'luna-clippings' : 'luna-personal', 'payload luna root');
      }
    }
    for (const handover of handoverRoots) {
      if (handover.raw !== '/' && (text.includes(handover.raw) || text.includes(handover.real))) {
        checkLiteral('handover-state', 'payload handover root');
      }
    }
    const hasSepBefore = (idx) => idx === 0
      || !isPathWordChar(text.charCodeAt(idx - 1))
      || (idx >= 2 && text.charCodeAt(idx - 2) === 92 && (text.charCodeAt(idx - 1) === 110 || text.charCodeAt(idx - 1) === 116 || text.charCodeAt(idx - 1) === 114));
    const hasFlagOrSepBefore = (idx) => hasSepBefore(idx)
      || (idx >= 2 && text.charCodeAt(idx - 2) === 45 && isAlphaNum(text.charCodeAt(idx - 1)) && hasSepBefore(idx - 2));
    for (let i = 0; i < text.length; i += 1) {
      const ch = text.charCodeAt(i);
      let startLen = 0;
      if (ch === 47) {
        if (hasFlagOrSepBefore(i)) startLen = 1;
      } else if (ch === 126 && text.charCodeAt(i + 1) === 47) {
        if (hasFlagOrSepBefore(i)) startLen = 2;
      } else if (ch === 36) {
        if (text.startsWith('$HOME/', i) && hasFlagOrSepBefore(i)) startLen = 6;
        else if (text.startsWith('${HOME}/', i) && hasFlagOrSepBefore(i)) startLen = 8;
      }
      if (!startLen) continue;
      const cap = Math.min(text.length, i + MAX_PATH_SCAN_LEN);
      let lineEnd = i;
      while (lineEnd < cap && text.charCodeAt(lineEnd) !== 10 && text.charCodeAt(lineEnd) !== 13) lineEnd += 1;
      let prefixes = 0;
      for (let j = i + startLen; j < lineEnd && prefixes < MAX_PATH_PREFIXES; j += 1) {
        const c = text.charCodeAt(j);
        if (c === 92 && j + 1 < lineEnd) {
          const nc = text.charCodeAt(j + 1);
          if (nc === 110 || nc === 116 || nc === 114) {
            checkCandidate(text.slice(i, j));
            prefixes += 1;
            j += 1;
            continue;
          }
        }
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
    warnSettle('gemini-api', creditState('settle', { id: jobId, usd: '0', completion: 'verified' }, ledgerEnv));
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

// Not fetch: it gives up after 300 s without response headers, https://github.com/nodejs/undici/blob/main/docs/docs/api/Client.md
function post(url, headers, body, signal) {
  return new Promise((done, fail) => {
    const send = url.startsWith('https:') ? httpsRequest : httpRequest;
    const req = send(url, { method: 'POST', headers, signal }, (res) => {
      if (res.statusCode >= 300 && res.statusCode < 400) {
        res.resume();
        fail(Object.assign(new Error('redirect refused'), { code: 'REDIRECT' }));
        return;
      }
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('error', fail);
      res.on('end', () => done({ status: res.statusCode, text: Buffer.concat(chunks).toString('utf8') }));
    });
    req.on('error', fail);
    req.end(body);
  });
}

async function main() {
  const o = parseArgs(process.argv.slice(2));
  const env = process.env;
  const ctx = launchContext(env, o.model);
  const { letter, timeoutS, apiBase } = ctx;
  const stationBase = env.HIMMEL_GEMINI_BASE_URL || DEFAULT_BASE_URL;
  const egress = { corpora: o.corpora, purpose: o.purpose, provider: 'google-gemini-api', env };
  const guard = { ...egress, stationEnv: stationEgressEnv(env, stationBase, refuse) };

  const prompt = o.prompt ?? await readStdin();
  if (Buffer.byteLength(prompt) > MAX_PROMPT) refuse('prompt over 8 MiB');
  if (!prompt.trim()) refuse('the prompt is empty');
  let system = '';
  let sysReal = '';
  if (o.sysFile) {
    const read = readInputFile(o.sysFile, '--append-system-prompt-file', (real) => {
      preReservationPathScan({ ...guard, texts: [], files: [o.sysFile, real] });
    });
    sysReal = read.real;
    system = read.text;
  }

  const files = o.sysFile ? [o.sysFile, sysReal] : [];
  preReservationPathScan({ ...guard, texts: [system, prompt], files });

  if (o.tools && (o.corpora.length !== 1 || o.corpora[0] !== 'himmel-code' || o.purpose !== 'inference')) {
    refuse('tools require --corpus himmel-code --purpose inference');
  }
  const tools = readonlyTools(o, input => preReservationPathScan({ ...guard, ...input }));
  const bytes = Buffer.byteLength(system) + Buffer.byteLength(prompt);
  const jobId = `gemini-${Date.now()}-${process.pid}`;
  const admit = (size) => admitPrivate({ ...egress, account: letter, bytes: size, items: 1, jobId, baseUrl: stationBase,
    inputDirs: [process.cwd(), ...files.map((file) => dirname(resolve(file))), ...(tools ? [resolve(o.toolRoot)] : [])], refuse });
  if (!tools) admit(bytes);

  const { ledgerEnv, key, price } = ctx.load();
  if (o.effort && !price.effort) refuse(`--effort is not supported for model ${o.model}`);
  const probing = env.HIMMEL_API_KIND === 'probe';
  if (probing && (o.effort || o.sysFile || o.format !== 'json')) refuse('a probe takes --output-format json and no --effort or --append-system-prompt-file');
  if (probing && o.budgetMicro > BigInt(LINES.gemini.alloc)) refuse(`a probe budget is at most ${microText(BigInt(LINES.gemini.alloc))}`);
  const probe = probing ? openProbe(env, { provider: 'gemini', model: o.model, upstream: env.HIMMEL_GEMINI_BASE_URL, key }) : null;
  const inputUpper = BigInt(bytes + 256);
  const budgetNano = o.budgetMicro * 1000n;
  const outputFor = (inputTokens) => {
    const room = budgetNano - inputTokens * price.input;
    return room > 0n && price.output > 0n ? room / price.output : 0n;
  };
  let maxOut = outputFor(inputUpper);
  if (o.model.startsWith('gemini-4-') && maxOut > REQUEST_OUT_CAP) {
    const resumable = outputFor(2n * inputUpper + REQUEST_OUT_CAP);
    maxOut = resumable > REQUEST_OUT_CAP ? resumable : REQUEST_OUT_CAP;
  }
  const outCap = BigInt(probe ? LINES.gemini.maxOutput : MAX_OUT_CAP);
  if (maxOut > outCap) maxOut = outCap;
  if (maxOut < BigInt(MIN_OUT)) refuse('budget too small for this prompt and model');

  const body = { contents: [{ role: 'user', parts: [{ text: prompt }] }], generationConfig: { maxOutputTokens: Number(maxOut) } };
  if (system) body.systemInstruction = { parts: [{ text: system }] };
  if (o.effort) body.generationConfig.thinkingConfig = { thinkingLevel: o.effort };

  const toolCap = o.model.startsWith('gemini-4-') ? REQUEST_OUT_CAP : MAX_OUT_CAP;
  if (tools) {
    body.tools = [{ functionDeclarations: tools.declarations }];
    body.generationConfig.maxOutputTokens = toolBudget(body, budgetNano, price, toolCap);
    if (body.generationConfig.maxOutputTokens < MIN_OUT) refuse('budget too small for this prompt and model');
    admit(Buffer.byteLength(JSON.stringify(body)));
  }

  reserve(ledgerEnv, jobId, o.budgetMicro, o.keep === undefined ? {} : { keep_usd: o.keep });

  if (probe) {
    try { probe.claim(jobId, Buffer.byteLength(JSON.stringify(body)), body.generationConfig.maxOutputTokens); } catch (e) {
      warnSettle('gemini-api', creditState('settle', { id: jobId, usd: '0', completion: 'verified' }, ledgerEnv));
      throw e;
    }
  }
  const unknown = (error, status = null) => {
    const note = unknownNote('gemini-api', jobId, ledgerEnv);
    probe?.settle(jobId, null, { error, http_status: status });
    return note;
  };
  const callS = probe ? Math.min(timeoutS, 30) : timeoutS;

  const total = { prompt: 0, cached: 0, answer: 0, thinking: 0 };
  let nanoCost = 0n;
  const costMicro = () => (nanoCost + 999n) / 1000n;
  const settleSpent = () => warnSettle('gemini-api', creditState('settle', { id: jobId, usd: microText(costMicro()), completion: 'verified' }, ledgerEnv));
  function refusedRound(e) {
    settleSpent();
    process.stderr.write(`gemini-api: tool round refused: ${oneLine(e?.message || 'unknown', key)}\n`);
    return 1;
  }
  let data, reason;
  let result = '';
  let notResumed = '';

  const ctl = new AbortController();
  let timedOut = false;
  const timer = setTimeout(() => { timedOut = true; ctl.abort(); }, callS * 1000);
  try {
    let continuations = 0;
    let generated = 0n;
    for (;;) {
      let status, text;
      try {
        ({ status, text } = await post(`${apiBase}/models/${o.model}:generateContent`,
          { 'x-goog-api-key': key, 'Content-Type': 'application/json' }, JSON.stringify(body), ctl.signal));
      } catch (e) {
        const note = unknown(timedOut ? 'timeout' : e?.code === 'REDIRECT' ? 'redirect' : 'connection');
        if (timedOut) {
          process.stderr.write(`gemini-api: call timed out after ${callS}s; ${note}\n`);
          return 124;
        }
        process.stderr.write(`gemini-api: call failed before a response (${oneLine(e?.code || e?.name || 'network error', key)}); ${note}\n`);
        return 1;
      }

      data = null;
      try { data = JSON.parse(text); } catch { data = null; }

      if (status < 200 || status >= 300) {
        if (status >= 500) {
          const note = unknown('http', status);
          process.stderr.write(`gemini-api: call failed (HTTP ${status}): ${oneLine(data?.error?.message ?? text, key)}; ${note}\n`);
          return 1;
        }
        const settled = probe ? (unknown('http', status), true) : settleSpent();
        if (keyRejected(status, data)) {
          const rejOk = warnLedger('gemini-api', 'key-rejected', creditState('key-rejected', {}, ledgerEnv));
          process.stderr.write(`gemini-api: account ${letter} rejected the key${rejOk ? '' : ' (failed to mark key rejected)'}${settled ? '' : ` (warning: ledger settlement failed for reservation ${jobId})`}\n`);
          return 6;
        }
        process.stderr.write(`gemini-api: call failed (HTTP ${status}): ${oneLine(data?.error?.message ?? text, key)}${settled ? '' : ` (warning: ledger settlement failed for reservation ${jobId})`}\n`);
        return 1;
      }

      const t = data && typeof data === 'object' ? usageOf(data.usageMetadata) : null;
      if (!t) {
        const note = unknown('missing usage', status);
        process.stderr.write(`gemini-api: the response carried no usable usage; ${note}\n`);
        return 1;
      }
      for (const k of Object.keys(total)) total[k] += t[k];
      nanoCost += BigInt(t.prompt - t.cached) * price.input + BigInt(t.cached) * price.cached + BigInt(t.answer + t.thinking) * price.output;
      const candidate = data.candidates?.[0];
      reason = candidate?.finishReason;
      if (tools && reason !== 'CONTINUATION') {
        const content = candidate?.content;
        const calls = (Array.isArray(content?.parts) ? content.parts : []).filter(p => p?.functionCall).map(p => p.functionCall);
        if (reason !== 'STOP') break;
        if (calls.length) {
          try {
            const outputs = tools.run(calls);
            const parts = calls.map(({ name, id }, i) => ({
              functionResponse: { name, id, response: { output: outputs[i] } },
            }));
            delete body.continuationToken;
            generated = 0n;
            body.contents.push(content, { role: 'user', parts });
            body.generationConfig.maxOutputTokens = toolBudget(body, budgetNano - nanoCost, price, toolCap);
            if (body.generationConfig.maxOutputTokens < MIN_OUT) throw new ToolRefusal('budget exhausted');
            admit(Buffer.byteLength(JSON.stringify(body)));
          } catch (e) { return refusedRound(e); }
          continue;
        }
      }
      result += textOf(data);
      if (probe) {
        const fault = reason !== 'STOP' ? `finish reason ${oneLine(reason ?? 'unknown', key)}`
          : data.modelVersion !== o.model ? 'wrong model' : typeof data.responseId !== 'string' || !data.responseId ? 'no response id'
            : t.prompt < 1 || t.answer < 1 ? 'missing usage' : t.answer + t.thinking > LINES.gemini.maxOutput ? 'output over the cap' : '';
        if (fault) {
          const note = unknown(fault, status);
          process.stderr.write(`gemini-api: probe refused the response (${fault}); ${note}\n`);
          return 1;
        }
      }
      if (reason !== 'CONTINUATION') break;

      const token = data.candidates[0].continuationToken;
      generated += BigInt(t.answer + t.thinking);
      const nextInput = (BigInt(t.prompt) > inputUpper ? BigInt(t.prompt) : inputUpper) + generated;
      if (typeof token !== 'string' || !token || token === body.continuationToken) notResumed = 'no continuation token';
      else if (++continuations >= MAX_REQUESTS) notResumed = 'request limit reached';
      else if (generated >= maxOut) notResumed = 'output limit reached';
      else if (tools) {
        const replay = { ...body, continuationToken: token };
        const remaining = budgetNano - nanoCost - generated * price.input;
        const cap = Math.min(body.generationConfig.maxOutputTokens, Number(maxOut - generated));
        body.generationConfig.maxOutputTokens = Math.min(toolBudget(replay, remaining, price, cap),
          Number((budgetNano - nanoCost - nextInput * price.input) / price.output));
        if (body.generationConfig.maxOutputTokens < MIN_OUT) notResumed = 'the budget cannot cover another request';
      } else if (nanoCost + nextInput * price.input + (maxOut - generated) * price.output > budgetNano) notResumed = 'the budget cannot cover another request';
      if (notResumed) break;
      body.continuationToken = token;
      if (tools) {
        try { admit(Buffer.byteLength(JSON.stringify(body))); } catch (e) { return refusedRound(e); }
      }
    }
  } finally { clearTimeout(timer); }

  const settled = settleSpent();
  creditState('key-ok', {}, ledgerEnv);
  if (probe) {
    const recorded = probe.settle(jobId, settled ? Number(costMicro()) : null, { http_status: 200, response_id: data.responseId,
      request_id: data.responseId, returned_model: data.modelVersion, input_tokens: total.prompt, output_tokens: total.answer + total.thinking });
    if (!recorded || !settled) {
      process.stderr.write('gemini-api: probe settlement failed; the result is refused\n');
      return 1;
    }
  }

  const ok = reason === 'STOP';
  if (o.format === 'json') {
    await out(process.stdout, `${JSON.stringify({
      type: 'result', subtype: ok ? 'success' : 'error_incomplete', is_error: !ok, result, model: data.modelVersion ?? o.model,
      total_cost_usd: Number(microText(costMicro())),
      usage: { input_tokens: total.prompt, cached_input_tokens: total.cached, output_tokens: total.answer, reasoning_tokens: total.thinking },
      response_id: data.responseId ?? null, account: letter, ...(probe ? { job_id: jobId } : {}),
    })}\n`);
  } else if (result) await out(process.stdout, result.endsWith('\n') ? result : `${result}\n`);
  if (!settled) {
    process.stderr.write(`gemini-api: warning: ledger settlement failed for reservation ${jobId}\n`);
    return 1;
  }
  if (ok) return 0;
  const detail = [result ? '' : `no visible output; ${total.thinking} thinking tokens`, notResumed && `not resumed: ${notResumed}`].filter(Boolean).join('; ');
  process.stderr.write(data.promptFeedback?.blockReason
    ? `gemini-api: blocked: ${oneLine(data.promptFeedback.blockReason, key)}\n`
    : `gemini-api: incomplete: ${oneLine(reason ?? 'unknown', key)}${detail ? ` (${detail})` : ''}\n`);
  return 1;
}

const isEntry = () => { try { return realpathSync(fileURLToPath(import.meta.url)) === realpathSync(process.argv[1]); } catch { return false; } };
if (process.argv[1] && isEntry()) {
  main().then(finish, async (e) => {
    if (e instanceof ToolRefusal || e instanceof Refusal || e instanceof BudgetRefusal) {
      process.stderr.write(`gemini-api: refused: ${e.message}\n`);
      return finish(2);
    }
    process.stderr.write(`gemini-api: internal error: ${oneLine(e?.message ?? e, '')}\n`);
    return finish(1);
  });
}
