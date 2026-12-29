import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { closeSync, openSync, readFileSync, writeSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const HERE = dirname(fileURLToPath(import.meta.url));
export const REPO = join(HERE, '..', '..');
export const SHA40 = /^[0-9a-f]{40}$/;
export const SHA256 = /^[0-9a-f]{64}$/;
export const LOG_LIMIT = 16 * 1024 * 1024;

export class QaError extends Error {}
export const fail = (message) => { throw new QaError(message); };
export const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
export const sha256 = (bytes) => createHash('sha256').update(bytes).digest('hex');

export function readJson(path) {
  let text;
  try { text = readFileSync(path, 'utf8'); } catch (e) { return fail(`cannot read ${path} (${e.code})`); }
  try { return JSON.parse(text); } catch { return fail(`${path} is not JSON`); }
}

export function parseFlags(argv, { value = [], list = [], bool = [] }) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    const key = flag.replace(/^--/, '');
    if (flag.startsWith('--') && bool.includes(key)) { out[key] = true; continue; }
    if (flag.startsWith('--') && list.includes(key)) {
      out[key] ??= [];
      while (i + 1 < argv.length && !argv[i + 1].startsWith('--')) out[key].push(argv[++i]);
      continue;
    }
    if (!flag.startsWith('--') || !value.includes(key)) fail(`unknown argument ${flag}`);
    if (i + 1 >= argv.length || argv[i + 1].startsWith('--')) fail(`${flag} needs a value`);
    if (key in out) fail(`${flag} is given twice`);
    out[key] = argv[++i];
  }
  return out;
}

export function cleanEnv(extra = {}) {
  const env = {};
  for (const k of ['PATH', 'LANG', 'LC_ALL', 'TMPDIR', 'HOME']) if (process.env[k]) env[k] = process.env[k];
  return { ...env, ...extra };
}

export function git(repo, args, { raw = false } = {}) {
  const env = cleanEnv({ GIT_CONFIG_NOSYSTEM: '1', GIT_OPTIONAL_LOCKS: '0' });
  const r = spawnSync('git', ['-C', repo, '--no-replace-objects', ...args], { env, maxBuffer: 64 * 1024 * 1024 });
  if (r.error || r.status !== 0) fail(`git ${args[0]} failed: ${r.error?.message ?? r.stderr.toString().trim()}`);
  return raw ? r.stdout.toString('utf8') : r.stdout.toString('utf8').trim();
}

export const commitOf = (repo, rev) => git(repo, ['rev-parse', '--verify', '--end-of-options', `${rev}^{commit}`]);

export function blobOf(repo, commit, path) {
  const row = git(repo, ['ls-tree', commit, '--', `:(literal)${path}`]);
  return row === '' ? null : row.split(/\s+/)[2];
}

export function diffPaths(repo, base, head) {
  const from = git(repo, ['merge-base', commitOf(repo, base), commitOf(repo, head)]);
  const fields = git(repo, ['diff', '--no-ext-diff', '--name-status', '-M', '-z', from, commitOf(repo, head)], { raw: true }).split('\0');
  const changes = [];
  for (let i = 0; i < fields.length && fields[i] !== '';) {
    const status = fields[i++];
    const paths = /^[RC]/.test(status) ? [fields[i++], fields[i++]] : [fields[i++]];
    if (paths.some((p) => !p)) fail('git diff printed a truncated record');
    changes.push({ status, paths });
  }
  return { base: from, head: commitOf(repo, head), changes };
}

/** What a stopped command still has to do, newest first: kill a group, remove a folder. */
export const atStop = new Set();

export async function runBounded(cmd, { cwd, env, timeoutS, log, logLimit = LOG_LIMIT }) {
  const started = Date.now();
  const sink = openSync(log, 'w', 0o600);
  const child = spawn('bash', ['-c', 'exec "$@" 2>&1', 'bash', ...cmd], { cwd, env, detached: true, stdio: ['ignore', 'pipe', 'ignore'] });
  let timedOut = false;
  let logLimitHit = false;
  let written = 0;
  let broken = null;
  const killGroup = () => { try { process.kill(-child.pid, 'SIGKILL'); } catch (e) { if (e.code !== 'ESRCH' && !(e.code === 'EPERM' && process.platform === 'darwin')) throw e; } };
  const drained = new Promise((ok) => (child.stdout ? child.stdout.once('close', ok) : ok()));
  child.stdout?.on('data', (chunk) => {
    const part = chunk.subarray(0, logLimit - written);
    try {
      for (let at = 0; at < part.length;) at += writeSync(sink, part, at);
    } catch (e) { broken = e; }
    written += part.length;
    if (part.length === chunk.length && !broken) return;
    logLimitHit = !broken;
    child.stdout.destroy();
    killGroup();
  });
  atStop.add(killGroup);
  const timer = setTimeout(() => { timedOut = true; killGroup(); }, timeoutS * 1000);
  const end = await new Promise((done) => {
    child.once('error', (e) => done({ exit: null, signal: null, error: e.code }));
    child.once('exit', (exit, signal) => done({ exit, signal, error: null }));
  });
  clearTimeout(timer);
  atStop.delete(killGroup);
  if (child.pid !== undefined) killGroup();
  const stuck = setTimeout(() => child.stdout?.destroy(), 2000);
  await drained;
  clearTimeout(stuck);
  closeSync(sink);
  if (broken) throw broken;
  return { ...end, ...(logLimitHit ? { exit: null } : {}), timedOut, logLimitHit, wallS: (Date.now() - started) / 1000, output: readFileSync(log, 'utf8') };
}

export async function mapLimit(items, limit, fn) {
  const out = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (next < items.length) { const i = next++; out[i] = await fn(items[i], i); }
  }));
  return out;
}

export async function cli(meta, main) {
  if (process.argv[1] === undefined || fileURLToPath(meta.url) !== process.argv[1]) return;
  for (const [signal, code] of [['SIGHUP', 129], ['SIGINT', 130], ['SIGTERM', 143]]) {
    process.once(signal, () => { try { for (const f of [...atStop].reverse()) f(); } finally { process.exit(code); } });
  }
  try {
    process.exitCode = await main(process.argv.slice(2));
  } catch (e) {
    process.stderr.write(`${process.argv[1].split('/').pop()}: ${e instanceof QaError ? e.message : e.stack}\n`);
    process.exitCode = 2;
  }
}
