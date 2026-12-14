#!/usr/bin/env node
// Local CodeRabbit CLI review of the committed merge_base..HEAD diff. Advisory and best effort, never
// trust-judge evidence. Prints one JSON result; exit 0 completed, 2 completed with a major+ finding,
// 3 incomplete, 4 unavailable, 64 usage. Run: node scripts/cr/coderabbit-local.mjs [--base <ref>]
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, realpathSync, renameSync, rmdirSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { evaluate, loadMatrix } from '../guardrails/egress-matrix-eval.mjs';
import { gitClean, gitCleanEnv } from '../lanes/git-clean.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const FENCE = join(HERE, '..', 'guardrails', 'graphify-fence.sh');
const REVIEW_TIMEOUT_MS = 30 * 60 * 1000;
const PROBE_TIMEOUT_MS = 60 * 1000;
const DEFAULT_RETRY_MS = 15 * 60 * 1000;
const RATE_LIMIT_RE = /rate.?limit|limit reached|included review|free (cli )?review|too many requests/i;
const BLOCKING = new Set(['critical', 'major']);
const EXIT = { completed: 0, incomplete: 3, unavailable: 4 };

const result = (outcome, reason, extra = {}) => ({ outcome, reason, findings: [], ...extra });

function git(root, args) {
  try {
    return gitClean(['-C', root, ...args], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] });
  } catch {
    return null;
  }
}

function gitCommonDir(dir) {
  const out = git(dir, ['rev-parse', '--git-common-dir']);
  return out === null ? null : realpathSync(resolve(dir, out.trim()));
}

export function classifyCheckout(root) {
  const env = gitCleanEnv();
  delete env.GRAPHIFY_HIMMEL_ROOT;
  delete env.GRAPHIFY_TOOL_CWD;
  delete env.CLAUDE_GLM_CONFIG_DIR;
  const r = spawnSync('bash', [FENCE, '--classify-walkup', root], { env, encoding: 'utf8', timeout: PROBE_TIMEOUT_MS });
  if (r.status !== 0) return '';
  const corpus = r.stdout.trim();
  if (corpus !== 'himmel-code') return corpus;
  const own = gitCommonDir(HERE);
  return own !== null && own === gitCommonDir(root) ? corpus : '';
}

function salusBelow(root, files) {
  return files.some((file) => {
    for (let dir = dirname(file); dir !== '.' && dir !== '/'; dir = dirname(dir)) {
      if (existsSync(join(root, dir, '.salus'))) return true;
    }
    return false;
  });
}

function parseNdjson(text) {
  const events = [];
  let malformed = 0;
  for (const line of text.split('\n')) {
    if (!line.trim()) continue;
    try {
      const event = JSON.parse(line);
      if (event && typeof event.type === 'string') events.push(event);
      else malformed += 1;
    } catch {
      malformed += 1;
    }
  }
  return { events, malformed };
}

function retryAfterMs(event, now) {
  for (const key of ['retryAfterMs', 'waitTimeMs', 'retryInMs']) {
    const value = Number(event[key] ?? event.metadata?.[key]);
    if (value > 0) return value;
  }
  const at = event.resetAt ?? event.metadata?.resetAt;
  const atMs = typeof at === 'number' ? at : Date.parse(at ?? '');
  if (atMs > now) return atMs - now;
  const text = `${event.message ?? ''} ${event.metadata?.waitTime ?? ''}`;
  const match = /(\d+)\s*(second|minute|hour)/i.exec(text);
  if (match) return Number(match[1]) * { second: 1000, minute: 60000, hour: 3600000 }[match[2].toLowerCase()];
  return null;
}

export function normalizeReview({ stdout, status, now = Date.now() }) {
  const { events, malformed } = parseNdjson(stdout ?? '');
  const findings = events.filter((e) => e.type === 'finding').map((e) => ({
    severity: String(e.severity ?? 'none').toLowerCase(),
    fileName: e.fileName ?? null,
    startLine: e.startLine ?? null,
    endLine: e.endLine ?? null,
    title: e.title ?? null,
    comment: e.codegenInstructions || e.comment || null,
    suggestions: e.suggestions ?? [],
  }));
  const complete = events.filter((e) => e.type === 'complete').at(-1);
  const errors = events.filter((e) => e.type === 'error');
  const unreviewedFileCount = Number(complete?.unreviewedFileCount ?? 0);
  const extra = { findings, unreviewedFileCount };

  const limited = errors.find((e) => RATE_LIMIT_RE.test(`${e.errorType ?? ''} ${e.message ?? ''}`));
  if (limited) {
    return result('unavailable', 'rate-limited', { ...extra, retryAfterMs: retryAfterMs(limited, now) ?? DEFAULT_RETRY_MS });
  }
  if (events.some((e) => e.status === 'awaiting_confirmation')) return result('unavailable', 'needs-paid-credits', extra);
  if (errors.some((e) => e.phase === 'auth')) return result('unavailable', 'auth', extra);
  if (errors.length) return result('incomplete', 'error-event', extra);
  if (malformed) return result('incomplete', 'malformed-output', extra);
  if (!complete) return result('incomplete', 'no-complete-event', extra);
  if (complete.status !== 'review_completed') return result('incomplete', String(complete.status ?? 'unknown-status'), extra);
  if (complete.outcome === 'failed') return result('incomplete', 'outcome-failed', extra);
  if (unreviewedFileCount !== 0) return result('incomplete', 'unreviewed-files', extra);
  if (complete.reused === true) return result('incomplete', 'stale-checkpoint', extra);
  if (complete.persistence?.status === 'failed') return result('incomplete', 'persistence-failed', extra);
  if (complete.gate?.status === 'incomplete') return result('incomplete', 'gate-incomplete', extra);
  if (status !== 0 && status !== 2) return result('incomplete', `exit-${status}`, extra);
  if (Number(complete.findings ?? 0) > findings.length) return result('incomplete', 'findings-missing', extra);
  const blocking = findings.some((f) => BLOCKING.has(f.severity));
  if ((status === 2 || complete.gate?.status === 'blocked') && !blocking) return result('incomplete', 'gate-without-finding', extra);
  return result('completed', 'reviewed', { ...extra, blocking });
}

function readJson(file) {
  try {
    return JSON.parse(readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

function writeJson(file, value) {
  const tmp = `${file}.${process.pid}.tmp`;
  writeFileSync(tmp, `${JSON.stringify(value)}\n`, { mode: 0o600 });
  renameSync(tmp, file);
}

function alive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code === 'EPERM';
  }
}

function createLock(file) {
  try {
    const fd = openSync(file, 'wx', 0o600);
    writeFileSync(fd, String(process.pid));
    closeSync(fd);
    return true;
  } catch (e) {
    if (e.code === 'EEXIST') return false;
    throw e;
  }
}

function takeLock(file) {
  if (createLock(file)) return true;
  const reclaimMutex = `${file}.reclaim`;
  try { mkdirSync(reclaimMutex); } catch { return false; }
  try {
    const pid = Number(readFileSync(file, 'utf8'));
    if (!Number.isInteger(pid) || pid <= 0 || alive(pid)) return false;
    unlinkSync(file);
    return createLock(file);
  } catch {
    return false;
  } finally {
    rmdirSync(reclaimMutex);
  }
}

function quotaRefusal(cli, root) {
  const r = spawnSync(cli, ['usage', '--agent'], { env: gitCleanEnv(), cwd: root, encoding: 'utf8', timeout: PROBE_TIMEOUT_MS });
  if (r.error?.code === 'ENOENT') return result('unavailable', 'cli-missing');
  if (r.status !== 0) return result('unavailable', 'quota-unknown');
  const included = parseNdjson(r.stdout).events.find((e) => e.phase === 'usage')?.includedReviews;
  if (!included || typeof included.remaining !== 'number') return result('unavailable', 'quota-unknown');
  if (included.state !== 'available' || included.remaining <= 0) return result('unavailable', 'quota-exhausted');
  return null;
}

export function run({ cwd = process.cwd(), base = 'origin/main', cli = 'coderabbit', stateDir = join(homedir(), '.himmel', 'state', 'coderabbit-local'), classify = classifyCheckout, now = () => Date.now() } = {}) {
  const top = git(cwd, ['rev-parse', '--show-toplevel']);
  if (top === null) return result('unavailable', 'not-a-checkout');
  const root = top.trim();
  const clean = () => git(root, ['status', '--porcelain', '--untracked-files=normal']) === '';
  if (!clean()) return result('unavailable', 'dirty-checkout');
  const head = git(root, ['rev-parse', 'HEAD'])?.trim();
  const mergeBase = git(root, ['merge-base', base, 'HEAD'])?.trim();
  if (!head || !mergeBase) return result('unavailable', 'no-merge-base');

  const changed = git(root, ['diff', '--name-only', '--no-renames', '-z', mergeBase, head]);
  if (changed === null) return result('unavailable', 'no-diff');
  const corpus = salusBelow(root, changed.split('\0').filter(Boolean)) ? 'salus' : classify(root) || 'unclassified';
  const { verdict } = evaluate(loadMatrix(), corpus, 'coderabbit', 'inference');
  if (verdict !== 'allow') return result('unavailable', 'egress-refused', { corpus });

  const args = ['review', '--committed', '--base-commit', mergeBase, '--deep', '--agent', '--gate', 'major'];
  const inputHash = createHash('sha256').update(JSON.stringify([mergeBase, head, args])).digest('hex');
  const ids = { base: mergeBase, head, inputHash };

  mkdirSync(join(stateDir, 'cache'), { recursive: true, mode: 0o700 });
  const cacheFile = join(stateDir, 'cache', `${inputHash}.json`);
  const cached = () => {
    const hit = readJson(cacheFile);
    return hit?.inputHash === inputHash && hit.outcome === 'completed' ? { ...hit, cached: true } : null;
  };
  const early = cached();
  if (early) return early;

  const lock = join(stateDir, 'review.lock');
  if (!takeLock(lock)) return result('unavailable', 'busy', ids);
  try {
    const raced = cached();
    if (raced) return raced;
    const cooldownFile = join(stateDir, 'cooldown.json');
    const until = Number(readJson(cooldownFile)?.until ?? 0);
    if (until > now()) return result('unavailable', 'rate-limited', { ...ids, retryAfterMs: until - now() });
    const refused = quotaRefusal(cli, root);
    if (refused) return { ...refused, ...ids };

    const r = spawnSync(cli, args, { env: gitCleanEnv(), cwd: root, encoding: 'utf8', timeout: REVIEW_TIMEOUT_MS, maxBuffer: 64 * 1024 * 1024 });
    const review = { ...normalizeReview({ stdout: r.stdout, status: r.status, now: now() }), ...ids };
    if (review.retryAfterMs) writeJson(cooldownFile, { until: now() + review.retryAfterMs });
    if (review.outcome === 'completed') {
      if (git(root, ['rev-parse', 'HEAD'])?.trim() !== head || !clean()) {
        return { ...review, outcome: 'incomplete', reason: 'checkout-moved' };
      }
      writeJson(cacheFile, review);
    }
    return review;
  } finally {
    unlinkSync(lock);
  }
}

function main(argv) {
  if (argv.length && !(argv.length === 2 && argv[0] === '--base' && !argv[1].startsWith('-'))) {
    process.stderr.write('usage: coderabbit-local.mjs [--base <ref>]\n');
    process.exit(64);
  }
  let out;
  try {
    out = run(argv.length ? { base: argv[1] } : {});
  } catch (e) {
    out = result('unavailable', 'adapter-error', { detail: String(e?.message ?? e) });
  }
  process.stdout.write(`${JSON.stringify(out)}\n`);
  process.exitCode = out.outcome === 'completed' && out.blocking ? 2 : EXIT[out.outcome];
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) main(process.argv.slice(2));
