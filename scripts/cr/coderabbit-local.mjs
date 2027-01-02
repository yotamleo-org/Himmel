#!/usr/bin/env node
// CLI: coderabbit-local.mjs [--base <ref>]; a busy lock is waited for; rows go to <git-common-dir>/cr-coderabbit-reviews.jsonl; exit 0 pass or judge-dispositioned, 2 critical/major finding, 3 incomplete, 4 unavailable, 64 usage.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFileSync, existsSync, linkSync, lstatSync, mkdirSync, readdirSync, readFileSync, readlinkSync, realpathSync, renameSync, rmdirSync, rmSync, unlinkSync, writeFileSync } from 'node:fs';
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
const LOCK_WAIT_MS = 9 * 60 * 1000;
const LOCK_POLL_MS = 1000;
const RATE_LIMIT_RE = /rate.?limit|limit reached|included review|free (cli )?review|too many requests/i;
const BLOCKING = new Set(['critical', 'major']);
const EXIT = { completed: 0, incomplete: 3, unavailable: 4 };
const HIMMEL_ORIGIN_RE = /^(https:\/\/([^/@]+@)?|ssh:\/\/git@|git@)github\.com[:/]yotamleo-org\/himmel(\.git)?\/?$/i;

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

export function isHimmelOrigin(url) {
  return HIMMEL_ORIGIN_RE.test(String(url ?? '').trim());
}

export function allHimmelOrigins(urls) {
  return urls.length > 0 && urls.every(isHimmelOrigin);
}

export function classifyCheckout(root) {
  const env = gitCleanEnv();
  delete env.GRAPHIFY_HIMMEL_ROOT;
  delete env.GRAPHIFY_TOOL_CWD;
  delete env.CLAUDE_GLM_CONFIG_DIR;
  const r = spawnSync('bash', [FENCE, '--classify-walkup', root], { env, encoding: 'utf8', timeout: PROBE_TIMEOUT_MS });
  if (r.status !== 0) return '';
  const corpus = r.stdout.trim();
  if (corpus !== '' && corpus !== 'himmel-code') return corpus;
  const own = gitCommonDir(HERE);
  if (own === null || own !== gitCommonDir(root)) return '';
  const urls = git(root, ['config', '--get-all', 'remote.origin.url'])?.trim().split('\n') ?? [];
  return allHimmelOrigins(urls) ? 'himmel-code' : '';
}

function salusBelow(root, files) {
  return files.some((file) => {
    for (let dir = dirname(file); dir !== '.' && dir !== '/'; dir = dirname(dir)) {
      if (existsSync(join(root, dir, '.salus'))) return true;
    }
    return false;
  });
}

function salusInTree(root, ref) {
  const out = git(root, ['ls-tree', '-r', '--name-only', '-z', ref]);
  return out === null || out.split('\0').some((file) => file.split('/').includes('.salus'));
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

const needsAuth = (events) => events.some((e) => (e.type === 'action_required' && (e.action === 'authenticate' || e.phase === 'auth')) || (e.type === 'error' && e.phase === 'auth'));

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
  if (needsAuth(events)) return result('unavailable', 'auth', extra);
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
  if (!(Number(complete.findings ?? 0) <= findings.length)) return result('incomplete', 'findings-missing', extra);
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
  if (!Number.isInteger(pid) || pid <= 0 || pid > 0x7fffffff) return true;
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code !== 'ESRCH';
  }
}

function createLock(file) {
  const tmp = `${file}.${process.pid}.tmp`;
  try {
    writeFileSync(tmp, String(process.pid), { mode: 0o600 });
    linkSync(tmp, file);
    return true;
  } catch (e) {
    if (e.code === 'EEXIST') return false;
    throw e;
  } finally {
    if (existsSync(tmp)) unlinkSync(tmp);
  }
}

function takeLock(file) {
  if (createLock(file)) return true;
  const reclaimMutex = `${file}.reclaim`;
  try { mkdirSync(reclaimMutex); } catch { return false; }
  try {
    const pid = Number(readFileSync(file, 'utf8'));
    if (!Number.isInteger(pid) || pid <= 0 || alive(pid)) return false;
    if (Number(readFileSync(file, 'utf8')) !== pid) return false;
    unlinkSync(file);
    return createLock(file);
  } catch {
    return false;
  } finally {
    rmdirSync(reclaimMutex);
  }
}

function waitForLock(file, waitMs) {
  const deadline = Date.now() + waitMs;
  while (!takeLock(file)) {
    const left = deadline - Date.now();
    if (left <= 0) return false;
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, Math.min(LOCK_POLL_MS, left));
  }
  return true;
}

function reviewSnapshot(cli, args, root, head, stateDir) {
  const tag = `${head.slice(0, 12)}-${process.pid}-${Date.now()}`;
  const branch = `coderabbit-local/${tag}`;
  const dir = join(stateDir, `snapshot-${tag}`);
  const added = git(root, ['-c', 'core.hooksPath=/dev/null', 'worktree', 'add', '-q', '-b', branch, dir, head]);
  if (added === null) return null;
  try {
    return spawnSync(cli, args, { env: gitCleanEnv(), cwd: dir, encoding: 'utf8', timeout: REVIEW_TIMEOUT_MS, maxBuffer: 64 * 1024 * 1024 });
  } finally {
    git(root, ['worktree', 'remove', '--force', dir]);
    git(root, ['branch', '-q', '-D', branch]);
  }
}

const SNAPSHOT_RE = /^snapshot-([0-9a-f]{12}-(\d+)-\d+)$/;

const LSOF_TIMEOUT_MS = 20 * 1000;

function lsofHolders(dir) {
  return spawnSync('lsof', ['-F', 'p', '+D', dir], { encoding: 'utf8', timeout: LSOF_TIMEOUT_MS, maxBuffer: 16 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] });
}

function heldDarwin(dir, lsof) {
  let real;
  try { real = realpathSync(dir); } catch { return true; }
  let out;
  try { out = lsof(real); } catch { return true; }
  if (!out || out.error || out.signal || typeof out.status !== 'number') return true;
  return !(out.status === 1 && String(out.stdout ?? '') === '' && String(out.stderr ?? '') === '');
}

export function held(dir, { platform = process.platform, lsof = lsofHolders } = {}) {
  if (platform === 'darwin') return heldDarwin(dir, lsof);
  if (platform !== 'linux') return false;
  const within = (link) => {
    try {
      const target = readlinkSync(link);
      return target === dir || target.startsWith(`${dir}/`);
    } catch {
      return false;
    }
  };
  let pids;
  try { pids = readdirSync('/proc').filter((p) => /^\d+$/.test(p)); } catch { return true; }
  return pids.some((pid) => {
    if (within(`/proc/${pid}/cwd`) || within(`/proc/${pid}/root`)) return true;
    try { return readdirSync(`/proc/${pid}/fd`).some((fd) => within(`/proc/${pid}/fd/${fd}`)); } catch { return false; }
  });
}

function reapSnapshot(root, dir, tag) {
  if (!lstatSync(dir).isDirectory() || held(dir)) return;
  let tracked = true;
  try { lstatSync(join(dir, '.git')); } catch (e) { if (e.code !== 'ENOENT') throw e; tracked = false; }
  let owner = null;
  if (tracked) {
    owner = gitCommonDir(dir);
    if (owner === null) throw new Error('cannot find the repository that owns it');
    const list = git(owner, ['worktree', 'list', '--porcelain', '-z']);
    if (list === null) throw new Error('cannot list worktrees');
    if (!list.split('\0').includes(`worktree ${dir}`)) owner = null;
  }
  if (owner === null) {
    rmSync(dir, { recursive: true, force: true });
    return;
  }
  if (git(owner, ['worktree', 'remove', '--force', dir]) === null) throw new Error('git worktree remove failed');
  const branch = `coderabbit-local/${tag}`;
  if (!branchExists(owner, branch)) return;
  if (git(owner, ['branch', '-q', '-D', branch]) === null) throw new Error(`cannot delete ${branch}`);
}

export function branchExists(repo, branch) {
  try {
    gitClean(['-C', repo, 'show-ref', '--verify', '--quiet', `refs/heads/${branch}`], { stdio: 'ignore' });
    return true;
  } catch (e) {
    if (e.status === 1) return false;
    throw new Error(`cannot look up ${branch}: ${e.message}`);
  }
}

const SNAPSHOT_BRANCH_RE = /^coderabbit-local\/[0-9a-f]{12}-(\d+)-\d+$/;

function reapOrphanBranches(root) {
  const refs = git(root, ['for-each-ref', '--format=%(refname:strip=2)', 'refs/heads/coderabbit-local/']);
  const list = git(root, ['worktree', 'list', '--porcelain', '-z']);
  if (refs === null || list === null) throw new Error('cannot list branches or worktrees');
  const used = new Set(list.split('\0').filter((l) => l.startsWith('branch refs/heads/')).map((l) => l.slice('branch refs/heads/'.length)));
  for (const branch of refs.split('\n')) {
    const match = SNAPSHOT_BRANCH_RE.exec(branch);
    if (!match || alive(Number(match[1])) || used.has(branch)) continue;
    if (git(root, ['branch', '-q', '-D', '--', branch]) === null) {
      process.stderr.write(`coderabbit-local: could not delete orphan branch ${branch}\n`);
    }
  }
}

function reapSnapshots(root, stateDir) {
  const warn = (name, e) => process.stderr.write(`coderabbit-local: could not reap ${name}: ${e?.message ?? e}\n`);
  try {
    if (!lstatSync(stateDir).isDirectory()) throw new Error('the state directory is not a real directory');
    const base = realpathSync(stateDir);
    for (const name of readdirSync(base)) {
      const match = SNAPSHOT_RE.exec(name);
      if (!match || alive(Number(match[2]))) continue;
      try { reapSnapshot(root, join(base, name), match[1]); } catch (e) { warn(name, e); }
    }
  } catch (e) {
    warn(stateDir, e);
  }
  try { reapOrphanBranches(root); } catch (e) { warn('orphan branches', e); }
}

function quotaRefusal(cli, root) {
  const r = spawnSync(cli, ['usage', '--agent'], { env: gitCleanEnv(), cwd: root, encoding: 'utf8', timeout: PROBE_TIMEOUT_MS });
  if (r.error?.code === 'ENOENT') return result('unavailable', 'cli-missing');
  const { events } = parseNdjson(r.stdout ?? '');
  if (needsAuth(events)) return result('unavailable', 'auth');
  if (r.status !== 0) return result('unavailable', 'quota-unknown');
  const included = events.find((e) => e.phase === 'usage')?.includedReviews;
  if (!included || typeof included.remaining !== 'number') return result('unavailable', 'quota-unknown');
  if (included.state !== 'available' || included.remaining <= 0) return result('unavailable', 'quota-exhausted');
  return null;
}

const DISPOSITION = String.raw`
anchor=$1 checkout=$2 head=$3 branch=$4 base=$5
refuse() { printf '%s\n' "$1" >&2; exit 1; }
. "$anchor/scripts/lib/handover-path.sh" && . "$anchor/scripts/lib/go-gate.sh" || refuse 'cannot load the verdict libraries'
root="$(go_resolve_root "$anchor")" && [ -n "$root" ] || refuse 'cannot resolve the handover root'
scope="$(go_verdict_scope "$anchor" "")" && [ -n "$scope" ] || refuse 'cannot resolve the verdict scope'
IFS=/ read -r user bucket <<< "$scope"
dir="$root"
for seg in "$user" "$bucket" verdicts; do
    dir="$dir/$seg"
    [ -d "$dir" ] && [ ! -L "$dir" ] || refuse 'no signed judge GO names this head (no verdict directory)'
done
files="$(grep -rlF --include='*.md' -e "$head" "$dir")" || [ $? -eq 1 ] || refuse 'cannot read the verdict directory'
hit='' why='no signed judge GO names this head'
while IFS= read -r f; do
    [ -n "$f" ] || continue
    rel="$(printf '%s' "$f" | sed "s|^$dir/||")"
    go_verdict_snapshot "$f" || refuse "cannot read $rel whole"
    snap=$GO_VERDICT_SNAP
    line="$(printf '%s' "$snap" | go_verdict_line /dev/stdin)"
    word=''
    for w in GO NO-GO; do
        want="**$w** for head "$'\x60'"$head"$'\x60'
        if [ "$line" = "$want" ] || [ "$line" = "$want." ]; then word=$w; fi
    done
    [ "$word" != NO-GO ] || refuse "$rel rules NO-GO for this head"
    [ "$word" = GO ] || continue
    IFS=/ read -r qid name extra <<< "$rel"
    name="$(basename "$name" .md)"
    [ -z "$extra" ] && [ -f "$f" ] && [ ! -L "$f" ] && [ ! -L "$dir/$qid" ] || continue
    case "$qid" in go-pr-*|lane-pr*|dsk[0-9]*) continue ;; esac
    go_verdict_mac_ok_text "$snap" "$scope" "$qid" "$name" || { why="$qid/$name carries no valid mac"; continue; }
    if grep -qE '^delta-(scope|from): ' <<< "$snap"; then continue; fi
    [ "$(printf '%s' "$snap" | go_header_lines /dev/stdin | sed -n 's/^branch: //p')" = "$branch" ] \
        || { why="$qid/$name is not bound to branch $branch"; continue; }
    route="$(go_check_verdict_route "$snap" "$anchor" "$head" "$qid" cross-family "$checkout" branch-disposition "$rel" "$base")" \
        || { why="$qid/$name: $route"; continue; }
    hit="$qid/$name"
done <<< "$files"
[ -n "$hit" ] || refuse "$why"
printf '%s\n' "$hit"
`;

export function judgeDisposition(root, head, anchor = join(HERE, '..', '..'), base = 'origin/main') {
  const branch = git(root, ['symbolic-ref', '-q', '--short', 'HEAD'])?.trim();
  if (!branch) return { refused: 'detached HEAD' };
  const r = spawnSync('bash', ['-c', DISPOSITION, 'disposition', anchor, root, head, branch, base.replace(/^origin\//, '')], { env: gitCleanEnv(), cwd: root, encoding: 'utf8', timeout: PROBE_TIMEOUT_MS });
  if (r.status !== 0) return { refused: r.stderr?.trim() || 'disposition check failed' };
  return { by: `judge:${r.stdout.trim()}`, head, branch };
}

function record(root, branch, head, status, out = {}) {
  try {
    const row = { ts: new Date().toISOString(), branch, head, status };
    if (status === 'not-run') row.reason = out.reason;
    if (status === 'reviewed') row.findings = out.findings.map((f) => ({ rank: f.severity, file: f.fileName, line: f.startLine }));
    appendFileSync(join(gitCommonDir(root), 'cr-coderabbit-reviews.jsonl'), `${JSON.stringify(row)}\n`);
  } catch (e) {
    process.stderr.write(`coderabbit-local: could not record the review: ${e?.message ?? e}\n`);
  }
}

export function run(options = {}) {
  const top = git(options.cwd ?? process.cwd(), ['rev-parse', '--show-toplevel'])?.trim();
  const at = top ? git(top, ['rev-parse', 'HEAD'])?.trim() : undefined;
  const branch = top ? git(top, ['symbolic-ref', '-q', '--short', 'HEAD'])?.trim() ?? null : null;
  if (at) record(top, branch, at, 'started');
  const out = review(options);
  if (at) record(top, branch, out.head ?? at, out.outcome === 'completed' ? 'reviewed' : 'not-run', out);
  if (!(out.outcome === 'completed' && out.blocking)) return out;
  const root = git(options.cwd ?? process.cwd(), ['rev-parse', '--show-toplevel']).trim();
  const found = judgeDisposition(root, out.head, undefined, options.base);
  return found.by ? { ...out, disposition: found } : { ...out, dispositionRefused: found.refused };
}

function prepareCheckout(cwd, base, classify) {
  const top = git(cwd, ['rev-parse', '--show-toplevel']);
  if (top === null) return result('unavailable', 'not-a-checkout');
  const root = top.trim();
  const clean = () => git(root, ['status', '--porcelain', '--untracked-files=normal']) === '';
  if (!clean()) return result('unavailable', 'dirty-checkout');
  const head = git(root, ['rev-parse', 'HEAD'])?.trim();
  const mergeBase = head && git(root, ['merge-base', base, head])?.trim();
  if (!head || !mergeBase) return result('unavailable', 'no-merge-base');

  const changed = git(root, ['diff', '--name-only', '--no-renames', '-z', mergeBase, head]);
  if (changed === null) return result('unavailable', 'no-diff');
  const marked = salusBelow(root, changed.split('\0').filter(Boolean)) || salusInTree(root, mergeBase) || salusInTree(root, head);
  const corpus = marked ? 'salus' : classify(root) || 'unclassified';
  const { verdict } = evaluate(loadMatrix(), corpus, 'coderabbit', 'inference');
  if (verdict !== 'allow') return result('unavailable', 'egress-refused', { corpus });
  return { root, head, mergeBase };
}

function cachedReview(cacheFile, inputHash) {
  const hit = readJson(cacheFile);
  return hit?.inputHash === inputHash && hit.outcome === 'completed' ? { ...hit, cached: true } : null;
}

function review({ cwd = process.cwd(), base = 'origin/main', cli = 'coderabbit', stateDir = join(homedir(), '.himmel', 'state', 'coderabbit-local'), classify = classifyCheckout, now = () => Date.now(), waitMs = LOCK_WAIT_MS } = {}) {
  const prepared = prepareCheckout(cwd, base, classify);
  if (prepared.outcome) return prepared;
  const { root, head, mergeBase } = prepared;

  const args = ['review', '--committed', '--base-commit', mergeBase, '--deep', '--agent', '--gate', 'major'];
  const inputHash = createHash('sha256').update(JSON.stringify([mergeBase, head, args])).digest('hex');
  const ids = { base: mergeBase, head, inputHash };

  mkdirSync(join(stateDir, 'cache'), { recursive: true, mode: 0o700 });
  const cacheFile = join(stateDir, 'cache', `${inputHash}.json`);
  const early = cachedReview(cacheFile, inputHash);
  if (early) return early;

  const lock = join(stateDir, 'review.lock');
  if (!waitForLock(lock, waitMs)) return result('unavailable', 'busy', ids);
  try {
    reapSnapshots(root, stateDir);
    const raced = cachedReview(cacheFile, inputHash);
    if (raced) return raced;
    const cooldownFile = join(stateDir, 'cooldown.json');
    const until = Number(readJson(cooldownFile)?.until ?? 0);
    if (until > now()) return result('unavailable', 'rate-limited', { ...ids, retryAfterMs: until - now() });
    const refused = quotaRefusal(cli, root);
    if (refused) return { ...refused, ...ids };

    const r = reviewSnapshot(cli, args, root, head, stateDir);
    if (!r) return result('unavailable', 'snapshot-failed', ids);
    const review = { ...normalizeReview({ stdout: r.stdout, status: r.status, now: now() }), ...ids };
    if (review.retryAfterMs) writeJson(cooldownFile, { until: now() + review.retryAfterMs });
    if (review.outcome === 'completed') writeJson(cacheFile, review);
    return review;
  } finally {
    unlinkSync(lock);
  }
}

export function summary(out) {
  if (out.outcome !== 'completed') return `coderabbit-local: NOT REVIEWED (${out.reason})`;
  const blocking = out.findings.filter((f) => BLOCKING.has(f.severity));
  if (!blocking.length) return `coderabbit-local: PASS (${out.findings.length} non-blocking finding(s))`;
  const verdict = out.disposition
    ? `coderabbit-local: DISPOSITIONED (${blocking.length} critical/major finding(s) waived by ${out.disposition.by} at ${out.disposition.head} on ${out.disposition.branch})`
    : `coderabbit-local: FAIL (${blocking.length} critical/major finding(s))`;
  const why = out.dispositionRefused ? [`  no disposition: ${out.dispositionRefused}`] : [];
  return [verdict, ...blocking.map((f) => `  ${f.severity} ${f.fileName}:${f.startLine ?? '?'} ${f.title ?? f.comment}`), ...why].join('\n');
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
  process.stderr.write(`${summary(out)}\n`);
  process.exitCode = out.outcome === 'completed' && out.blocking && !out.disposition ? 2 : EXIT[out.outcome];
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) main(process.argv.slice(2));
