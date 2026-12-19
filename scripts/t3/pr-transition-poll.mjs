#!/usr/bin/env node
// scripts/t3/pr-transition-poll.mjs - the station PR-transition poller (himmel-pr-poll).
//
//   pr-transition-poll.mjs              one poll run (the timer's call)
//   pr-transition-poll.mjs --enable     go live: needs an active chief in chief-target.json; enables the timers, then
//                                       creates <state dir>/enabled
//   pr-transition-poll.mjs --disable    disables the timers, then removes <state dir>/enabled
//
// One GraphQL request per run covers every repo of an active registered chief: its open PRs, plus an aliased lookup
// for each PR of the previous snapshot (so a PR that left the open set reads as MERGED or CLOSED). Only a connection with
// hasNextPage costs a follow-up request. A PR whose page cannot be fetched is TRUNCATED: nothing is emitted for it.
// The poller is the only writer of state.json (snapshot + pending[] + inflight_digest, tmp + fsync + rename) and of
// heartbeat.json; --enable/--disable are the only writers of `enabled`. It has no effect: it never runs go.sh, a merge or
// Jira. Every line it sends is a hint made of enums, repo names, PR numbers and SHAs, never text from GitHub.
// Without `enabled` a run is a shadow run: it polls and logs what it would deliver to shadow.log, and delivers nothing.
//
// Delivery per chief (chief-target.json, state=active only): mode=t3 -> t3-send.sh --idempotency-key, a frozen digest
// resent byte-equal under one key until rc 0; mode=native-waiter -> immutable event files in <inbox>.wait.cp-events/.
// A transition leaves pending[] only after delivery.
//
// Env seams: PR_POLL_STATE_DIR (~/.himmel/state/pr-poll), CP_STATE_DIR (~/.himmel/state/cp), PR_POLL_GH (command that takes
// the gh arguments; default scripts/lib/gh-read.sh), PR_POLL_T3_SEND, PR_POLL_THREAD_LIST, PR_POLL_T3_FAIL_ROWS,
// PR_POLL_SYSTEMCTL, PR_POLL_VERDICT_DIRS (colon list), PR_POLL_GO_ROOT, PR_POLL_MERGE_DIR, PR_POLL_NOW (epoch s),
// PR_POLL_DIGEST_SECS (120), HOUSEKEEPING_DIGEST_SECS (900), PR_POLL_BUDGET_SECS (150: the GitHub phase of one run; a page
// past it is TRUNCATED), PR_POLL_RUN_BUDGET_MS (240000: t3 sends stop 10 s before it and wait for the next poll, and an
// urgent digest keeps 30 s of it; the GitHub phase keeps its own budget), PR_POLL_OPERATOR_LOGIN, PR_POLL_SHADOW_REPOS (comma list, shadow runs only).
// PR_POLL_VERDICT_DIRS entries are `<dir>` (any repo) or `<owner/name>=<dir>` (that repo only).
import { createHash } from 'node:crypto';
import {
  closeSync, existsSync, fsyncSync, mkdirSync, openSync, readFileSync, readdirSync, renameSync, statSync, unlinkSync,
  writeSync, writeFileSync, linkSync, appendFileSync,
} from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = resolve(HERE, '../..');
const NWO_RE = /^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/;
const NODE_ID_RE = /^[A-Za-z0-9_=-]{1,200}$/;
const TICKET_RE = /[A-Z][A-Z0-9]+-\d+/;
const attempt = (fn) => { try { fn(); } catch { return false; } return true; };
const AUTO_MARKER = '<!-- himmel:auto -->';
const CODERABBIT = new Set(['coderabbitai', 'coderabbitai[bot]']);
const MAX_PAGES = 20;
const RUN_RESERVE_MS = 10_000;
const MIN_CALL_MS = 1_000;
const URGENT_HOLD_MS = 30_000;
const SEEN_CAP = 200;

const sha = (s) => createHash('sha256').update(s).digest('hex');

export function config(env = process.env) {
  const home = env.HOME || homedir();
  const num = (v, d) => (/^\d+$/.test(v || '') && Number(v) > 0 ? Number(v) : d);
  const dir = env.PR_POLL_STATE_DIR || join(home, '.himmel/state/pr-poll');
  const cp = env.CP_STATE_DIR || join(home, '.himmel/state/cp');
  return {
    dir, cp, env,
    sendCapSec: Math.max(6, Number(env.PR_POLL_SEND_CAP_SEC) || 50),
    state: join(dir, 'state.json'), heartbeat: join(dir, 'heartbeat.json'), enabled: join(dir, 'enabled'),
    ledger: join(dir, 'own-comments.tsv'), shadowLog: join(dir, 'shadow.log'), runLock: join(dir, 'run.lock'),
    t3failSeen: join(dir, 't3fail.seen'), outbox: join(dir, 'outbox'),
    targets: join(cp, 'chief-target.json'), mergeDir: env.PR_POLL_MERGE_DIR || join(cp, 'merge'),
    gh: (env.PR_POLL_GH || `bash ${join(REPO, 'scripts/lib/gh-read.sh')}`).split(' ').filter(Boolean),
    t3send: (env.PR_POLL_T3_SEND || `bash ${join(REPO, 'scripts/t3/t3-send.sh')}`).split(' ').filter(Boolean),
    threadList: (env.PR_POLL_THREAD_LIST || `bash ${join(REPO, 'scripts/t3/thread-list.sh')}`).split(' ').filter(Boolean),
    t3fail: (env.PR_POLL_T3_FAIL_ROWS || `bash ${join(REPO, 'scripts/t3/t3-fail-rows.sh')}`).split(' ').filter(Boolean),
    systemctl: (env.PR_POLL_SYSTEMCTL || 'systemctl').split(' ').filter(Boolean),
    rulesFile: join(HERE, 'pr-transition-rules.tsv'),
    budgetSecs: num(env.PR_POLL_BUDGET_SECS, 150), runBudgetMs: num(env.PR_POLL_RUN_BUDGET_MS, 240_000),
    digestSecs: num(env.PR_POLL_DIGEST_SECS, 120), houseSecs: num(env.HOUSEKEEPING_DIGEST_SECS, 900),
    operator: env.PR_POLL_OPERATOR_LOGIN || 'yotamleo',
    now: () => (env.PR_POLL_NOW ? Number(env.PR_POLL_NOW) : Math.floor(Date.now() / 1000)),
  };
}

function readJson(path, fallback) {
  try { return JSON.parse(readFileSync(path, 'utf8')); } catch { return fallback; }
}

function fsyncDir(dir) {
  const fd = openSync(dir, 'r');
  try { fsyncSync(fd); } finally { closeSync(fd); }
}

export function writeAtomic(path, text) {
  const dir = dirname(path);
  mkdirSync(dir, { recursive: true });
  const tmp = join(dir, `.${basename(path)}.${process.pid}.tmp`);
  const fd = openSync(tmp, 'w', 0o600);
  try { writeSync(fd, text); fsyncSync(fd); } finally { closeSync(fd); }
  renameSync(tmp, path);
  fsyncDir(dir);
}

export function run(cmd, args, opts = {}) {
  const r = spawnSync(cmd[0], [...cmd.slice(1), ...args], { encoding: 'utf8', timeout: Math.max(1, Math.round((opts.timeout || 60) * 1000)), input: opts.input, cwd: opts.cwd, env: opts.env ? { ...process.env, ...opts.env } : undefined, maxBuffer: 64 * 1024 * 1024 });
  return { rc: r.status === null ? 124 : r.status, out: r.stdout || '', err: r.stderr || '' };
}

export function loadRules(file) {
  const rules = new Map();
  for (const line of readFileSync(file, 'utf8').split('\n')) {
    if (!line || line.startsWith('#')) continue;
    const [kind, cls] = line.split('\t');
    if (kind && ['p0', 'p1', 'ride'].includes(cls)) rules.set(kind, cls);
  }
  return rules;
}

export const classOf = (rules, kind, hasGo) => (kind === 'CI_RED' && hasGo ? rules.get('CI_RED:go') : null) || rules.get(kind) || 'p0';

const authorClass = (a, cfg) => {
  const login = a?.login || '';
  if (CODERABBIT.has(login)) return 'coderabbit';
  if (login.endsWith('[bot]') || a?.__typename === 'Bot') return 'bot';
  return login === cfg.operator ? 'operator' : 'human';
};

const PAGE = 'pageInfo{hasNextPage endCursor}';
const CONTEXTS = `contexts(first:100%AFTER%){${PAGE} nodes{__typename ... on CheckRun{databaseId name status conclusion} ... on StatusContext{context state}}}`;
const THREADS = `reviewThreads(first:100%AFTER%){${PAGE} nodes{id isResolved comments(first:1){nodes{author{login}}}}}`;
const PR_FIELDS = `id number title headRefName headRefOid mergeable autoMergeRequest{enabledAt} statusCheckRollup{state ${CONTEXTS.replace('%AFTER%', '')}} ${THREADS.replace('%AFTER%', '')} comments(last:20){totalCount nodes{id databaseId author{login __typename} body}} reviews(last:20){totalCount nodes{id databaseId author{login __typename} body}}`;
const repoSel = (nwo) => { const [o, n] = nwo.split('/'); return `repository(owner:${JSON.stringify(o)},name:${JSON.stringify(n)})`; };

export function buildQuery(repos, prior) {
  const parts = ['rateLimit{cost remaining resetAt}'];
  repos.forEach((nwo, i) => {
    parts.push(`r${i}: ${repoSel(nwo)}{pullRequests(states:OPEN,first:50,orderBy:{field:UPDATED_AT,direction:DESC}){${PAGE} nodes{${PR_FIELDS}}}}`);
    for (const pr of Object.keys(prior[nwo] || {})) parts.push(`l${i}_${pr}: ${repoSel(nwo)}{pullRequest(number:${Number(pr)}){state mergedAt mergeCommit{oid} closedAt}}`);
  });
  return `query{${parts.join(' ')}}`;
}

function gql(cfg, query) {
  const left = cfg.acct ? cfg.acct.deadline - Date.now() : 90000;
  if (left <= 0) throw new Error('poll time budget spent');
  const r = run(cfg.gh, ['api', 'graphql', '-f', `query=${query}`], { timeout: Math.min(90, left / 1000) });
  if (r.rc !== 0) throw new Error(`gh rc=${r.rc} ${r.err.slice(0, 200)}`);
  let j;
  try { j = JSON.parse(r.out); } catch { throw new Error('gh printed no JSON'); }
  if (j.errors?.length || !j.data) throw new Error(`graphql errors ${JSON.stringify(j.errors || []).slice(0, 200)}`);
  if (cfg.acct) {
    cfg.acct.cost += Number(j.data.rateLimit?.cost) || 0;
    if (j.data.rateLimit?.remaining !== undefined) cfg.acct.remaining = Number(j.data.rateLimit.remaining) || 0;
  }
  return j.data;
}

function moreNodes(cfg, prId, field, conn) {
  const nodes = [...conn.nodes];
  let cur = conn;
  for (let page = 0; cur.pageInfo?.hasNextPage; page++) {
    if (page >= MAX_PAGES || !NODE_ID_RE.test(prId) || !NODE_ID_RE.test(cur.pageInfo.endCursor || '')) return null;
    const after = `,after:${JSON.stringify(cur.pageInfo.endCursor)}`;
    const body = field === 'reviewThreads'
      ? THREADS.replace('%AFTER%', after)
      : `statusCheckRollup{${CONTEXTS.replace('%AFTER%', after)}}`;
    let d;
    try { d = gql(cfg, `query{rateLimit{cost} node(id:${JSON.stringify(prId)}){... on PullRequest{${body}}}}`); } catch { return null; }
    cur = field === 'reviewThreads' ? d.node?.reviewThreads : d.node?.statusCheckRollup?.contexts;
    if (!cur?.nodes) return null;
    nodes.push(...cur.nodes);
  }
  return nodes;
}

export function snapshotOf(pr, cfg, ledger) {
  const ctxNodes = pr.statusCheckRollup ? moreNodes(cfg, pr.id, 'contexts', pr.statusCheckRollup.contexts || { nodes: [] }) : [];
  const threadNodes = moreNodes(cfg, pr.id, 'reviewThreads', pr.reviewThreads || { nodes: [] });
  if (ctxNodes === null || threadNodes === null) return { truncated: true };
  const ctx = ctxNodes.map((c) => (c.__typename === 'CheckRun' ? `${c.name}:${c.databaseId}:${c.conclusion || c.status}` : `${c.context}:sc:${c.state}`)).sort();
  const failing = ctxNodes.filter((c) => (c.__typename === 'CheckRun' ? ['FAILURE', 'TIMED_OUT', 'CANCELLED', 'STARTUP_FAILURE'].includes(c.conclusion) : ['FAILURE', 'ERROR'].includes(c.state)))
    .map((c) => (c.__typename === 'CheckRun' ? `${c.name}:${c.databaseId}:${c.conclusion}` : `${c.context}:sc:${c.state}`)).sort();
  const rollup = pr.statusCheckRollup?.state;
  const ci = !pr.statusCheckRollup ? 'none' : ['FAILURE', 'ERROR'].includes(rollup) ? 'red' : rollup === 'SUCCESS' ? 'green' : 'pending';
  const open = threadNodes.filter((t) => !t.isResolved);
  const comments = [];
  for (const c of [...(pr.comments?.nodes || []), ...(pr.reviews?.nodes || [])]) {
    comments.push({ id: c.id, cls: authorClass(c.author, cfg), auto: (c.body || '').includes(AUTO_MARKER), empty: !(c.body || '').trim(), ledgered: ledger.has(c.id) || ledger.has(String(c.databaseId)) });
  }
  return {
    head: pr.headRefOid, ticket: (`${pr.headRefName} ${pr.title}`.match(TICKET_RE) || [''])[0], ci,
    ci_fact: sha(ctx.join('\n')), fail_fact: sha(failing.join('\n')),
    threads: open.map((t) => t.id).sort(),
    cr_threads: open.filter((t) => CODERABBIT.has(t.comments?.nodes?.[0]?.author?.login || '')).map((t) => t.id).sort(),
    mergeable: pr.mergeable, auto: Boolean(pr.autoMergeRequest), comments,
    comment_totals: [pr.comments?.totalCount || 0, pr.reviews?.totalCount || 0], comment_fetched: [pr.comments?.nodes?.length || 0, pr.reviews?.nodes?.length || 0],
  };
}

export function evaluate(prev, cur, firstRun) {
  const emitted = { ...(prev?.emitted || {}) };
  const out = [];
  const edge = (kind, holds, fact, arg = '') => {
    if (!holds) { delete emitted[kind]; return; }
    const v = `${cur.head}|${fact}`;
    if (emitted[kind] === v) return;
    emitted[kind] = v;
    if (!firstRun) out.push({ kind, fact, arg });
  };
  edge('CI_RED', cur.ci === 'red', cur.fail_fact);
  edge('GREEN_CLEAR', cur.ci === 'green' && cur.threads.length === 0, cur.ci_fact);
  edge('CONFLICT', cur.mergeable === 'CONFLICTING', cur.head);
  edge('AUTO_ARMED', cur.auto, cur.head);
  const seenThreads = new Set(prev?.thread_set || []);
  const fresh = cur.threads.filter((t) => !seenThreads.has(t));
  if (fresh.length && !firstRun) {
    const allCr = fresh.every((t) => cur.cr_threads.includes(t));
    out.push({ kind: allCr ? 'CR_FINDINGS' : 'THREADS_OPEN', fact: sha(cur.threads.join('\n')), arg: `n=${cur.threads.length}` });
  }
  const seen = new Set(prev?.seen_comments || []);
  const baseline = firstRun || !prev;
  for (const c of cur.comments) {
    if (seen.has(c.id)) continue;
    if (baseline) continue;
    if (c.cls === 'bot' || c.cls === 'coderabbit' || c.ledgered) continue;
    if (c.auto) out.push({ kind: 'AUTO_COMMENT_UNLEDGERED', fact: c.id, arg: '' });
    else if (!c.empty) out.push({ kind: 'NEW_HUMAN_COMMENT', fact: c.id, arg: '' });
  }
  if (!baseline && Array.isArray(prev?.comment_totals) && cur.comment_totals.some((t, i) => t - (Number(prev.comment_totals[i]) || 0) > cur.comment_fetched[i])) {
    out.push({ kind: 'NEW_HUMAN_COMMENT', fact: `overflow|${cur.comment_totals.join(",")}`, arg: 'overflow' });
  }
  const seenOut = [...new Set([...(prev?.seen_comments || []), ...cur.comments.map((c) => c.id)])].slice(-SEEN_CAP);
  return { out, emitted, thread_set: cur.threads, seen_comments: seenOut, comment_totals: cur.comment_totals };
}

function loadLedger(file) {
  const ids = new Set();
  attempt(() => { for (const l of readFileSync(file, 'utf8').split('\n')) if (l) ids.add(l.split('\t')[0]); });
  return ids;
}

export function resolveRoots(cfg, nwos) {
  if (cfg.env.PR_POLL_VERDICT_DIRS || cfg.env.PR_POLL_GO_ROOT) {
    const verdictDirs = (cfg.env.PR_POLL_VERDICT_DIRS || '').split(':').filter(Boolean).map((e) => {
      const m = e.match(/^([^=/]+\/[^=/]+)=(.+)$/);
      return m ? { nwo: m[1].toLowerCase(), dir: m[2] } : { nwo: '', dir: e };
    });
    return { goRoot: cfg.env.PR_POLL_GO_ROOT || '', verdictDirs };
  }
  const script = '. "$1/scripts/lib/go-gate.sh" || exit 1; root=$(go_resolve_root "$1") || exit 1; printf "%s\\n" "$root"; shift; for n in "" "$@"; do s=$(go_verdict_scope "$PWD" $n 2>/dev/null) && printf "%s %s/%s/verdicts\\n" "${n:--}" "$root" "$s"; done';
  const r = run(['bash', '-c', script, '_'], [REPO, ...nwos], { timeout: 30, cwd: REPO });
  if (r.rc !== 0) return { goRoot: '', verdictDirs: [] };
  const lines = r.out.split('\n').filter(Boolean);
  const verdictDirs = [...new Set(lines.slice(1))].map((l) => {
    const at = l.indexOf(' ');
    return { nwo: l.slice(0, at) === '-' ? '' : l.slice(0, at).toLowerCase(), dir: l.slice(at + 1) };
  });
  return { goRoot: lines[0], verdictDirs };
}

export function scanVerdicts(entries, sinceEpoch) {
  const found = [];
  for (const { dir: d, nwo: scope } of entries) {
    let qids;
    try { qids = readdirSync(d); } catch { continue; }
    for (const q of qids) {
      let files;
      try { files = readdirSync(join(d, q)).filter((f) => f.endsWith('.md')); } catch { continue; }
      for (const f of files) {
        const p = join(d, q, f);
        let st;
        try { st = statSync(p); } catch { continue; }
        if (Math.floor(st.mtimeMs / 1000) < sinceEpoch) continue;
        const text = readFileSync(p, 'utf8');
        const prM = text.match(/^pr: (\d+)\s*$/m);
        const headM = text.match(/for head `([0-9a-f]{40})`/);
        const verM = text.match(/^## Verdict\s*\n+\s*\*\*(GO|NO-GO)\*\*/m);
        const repoM = text.match(/^repo: (\S+)\s*$/m);
        if (scope && repoM && repoM[1].toLowerCase() !== scope) continue;
        if (prM && headM && verM) found.push({ pr: Number(prM[1]), head: headM[1], verdict: verM[1], fact: sha(`${p}:${st.mtimeMs}`), repo: (repoM ? repoM[1] : scope).toLowerCase() });
      }
    }
  }
  return found;
}

function mergeRows(cfg, pr, head) {
  let lines;
  try { lines = readFileSync(join(cfg.mergeDir, `${pr}.${head}.state`), 'utf8').split('\n'); } catch { return []; }
  const rows = [];
  for (const l of lines) {
    let m = l.match(/^refused (\d+|crashed)$/);
    if (m) rows.push({ kind: 'REFUSED', fact: l, arg: `exit=${m[1]}` });
    m = l.match(/^skipped auto-merge-armed$/);
    if (m) rows.push({ kind: 'SKIPPED', fact: l, arg: 'auto-merge-armed' });
  }
  return rows;
}

function targetsOf(cfg) {
  const j = readJson(cfg.targets, null);
  return j && j.v === 1 && j.chiefs && typeof j.chiefs === 'object' ? j.chiefs : null;
}

export function route(chiefs, nwo, pr, ticket) {
  const cands = Object.entries(chiefs).filter(([, e]) => String(e.nwo).toLowerCase() === String(nwo).toLowerCase() && (e.state === 'active' || e.state === 'pending'));
  const rank = (c) => (c[1].state === 'active' ? 0 : 1);
  cands.sort((a, b) => rank(a) - rank(b));
  for (const [id, e] of cands) {
    if (!e.manifest) continue;
    const m = readJson(e.manifest, null);
    if (!m) continue;
    const hasWatch = (m.watch || []).some((w) => Number(w.pr) === pr && (!w.repo || String(w.repo).toLowerCase() === String(nwo).toLowerCase() || w.repo === '{owner}/{repo}'));
    const hasRow = ticket && (m.workers || []).some((w) => (`${w.label || ''} ${w.doc || ''}`.toUpperCase().match(/[A-Z][A-Z0-9]+-\d+/g) || []).includes(ticket));
    if (hasWatch || hasRow) return id;
  }
  const prim = cands.find(([, e]) => e.primary === true);
  return prim ? prim[0] : null;
}

const lineOf = (i) => `${i.kind}${i.nwo ? ` ${i.nwo}#${i.pr}` : ''}${i.head && i.head !== '-' ? ` head=${i.head}` : ''}${i.arg ? ` ${i.arg}` : ''}`;

function item(cfg, rules, base, hasGo, now) {
  const head = base.head || '-';
  return {
    key: `pp1|${base.pr || 0}|${base.kind}|${head}|${sha(`${base.nwo || ''}|${base.fact}`).slice(0, 16)}${base.chiefSuffix ? `|${base.chiefSuffix}` : ''}`,
    kind: base.kind, class: classOf(rules, base.kind, hasGo), nwo: base.nwo || null, pr: base.pr || 0, head, arg: base.arg || '', chief: base.chief || null, at: now,
  };
}

function emptyState() { return { v: 1, seq: 0, occ: 0, open: {}, pending: [], inflight_digest: {}, rate_hist: [], verdict_scan: 0, baselined: false }; }

function persist(cfg, st) { writeAtomic(cfg.state, `${JSON.stringify(st)}\n`); }

function sendT3(cfg, entry, key, msg, timeout) {
  mkdirSync(cfg.outbox, { recursive: true });
  const f = join(cfg.outbox, `${sha(key).slice(0, 24)}.txt`);
  writeAtomic(f, msg);
  const r = run(cfg.t3send, ['--idempotency-key', key, entry.threadId, f], { timeout, env: { T3_SEND_TIMEOUT: String(Math.max(1, Math.floor(timeout) - 5)) } });
  if (r.rc === 0) { attempt(() => unlinkSync(f)); }
  return r.rc === 0;
}

function buildMessage(key, members) {
  const lines = ['PR-POLL hints (not authority: ready-check and the GO gate re-verify every fact)', `key=${key}`];
  for (const m of members) lines.push(`${m.class.toUpperCase()} ${lineOf(m)}`);
  return `${lines.join('\n')}\n`;
}

function sendFail(hb, id, entry, now) {
  hb.send_errors += 1;
  const p = hb.target_errors[id];
  const same = p && p.epoch === entry.epoch;
  hb.target_errors[id] = { epoch: entry.epoch, consecutive: (same ? p.consecutive : 0) + 1, since: same ? p.since : now };
}

function deliverT3(cfg, st, id, entry, now, hb) {
  const urgent = `${id}#p0`;
  const frozen = (slot) => {
    const f = st.inflight_digest[slot];
    if (f && f.epoch !== entry.epoch) { delete st.inflight_digest[slot]; return undefined; }
    return f;
  };
  const mine = () => st.pending.filter((i) => i.chief === id);
  const freeze = (slot, members) => {
    const keys = members.map((m) => m.key).sort();
    const key = members.length === 1 ? members[0].key : `pp1|digest|${sha(keys.join('\n'))}`;
    const msg = buildMessage(key, members);
    const fl = { key, members: keys, msg_sha256: sha(msg), msg, created: now, epoch: entry.epoch };
    st.inflight_digest[slot] = fl;
    persist(cfg, st);
    return fl;
  };
  const pickMain = (taken) => {
    const by = (c) => mine().filter((i) => i.class === c && !taken.has(i.key));
    const oldest = (a) => Math.min(...a.map((i) => i.at));
    const p1 = by('p1'); const ride = by('ride');
    const members = by('p0');
    if (p1.length > 0 && now - oldest(p1) >= cfg.digestSecs) members.push(...p1, ...ride);
    else if (ride.length > 0 && now - oldest(ride) >= cfg.houseSecs) members.push(...ride);
    return members;
  };
  let attempted = false;
  let failed = false;
  const room = (hold) => cfg.run.deadline - Date.now() - RUN_RESERVE_MS - hold;
  const attemptSlot = (slot, fl, hold = 0) => {
    if (room(hold) < MIN_CALL_MS) return false;
    let ok = sha(fl.msg) === fl.msg_sha256;
    if (ok) {
      const tl = run(cfg.threadList, ['--no-procs'], { timeout: Math.min(60, room(hold) / 1000) });
      let state = 'unreadable';
      if (tl.rc === 0) { try { state = (JSON.parse(tl.out).threads || []).find((t) => t.threadId === entry.threadId)?.state || 'missing'; } catch { state = 'unreadable'; } }
      if (tl.rc === 124 && room(hold) < MIN_CALL_MS) return false;
      ok = !(state === 'missing' || state === 'settled' || state === 'unreadable');
      if (ok && room(hold) < MIN_CALL_MS) return false;
      if (ok) ok = sendT3(cfg, entry, fl.key, fl.msg, Math.min(cfg.sendCapSec, room(hold) / 1000));
    }
    attempted = true;
    if (!ok) { failed = true; return false; }
    const gone = new Set(fl.members);
    st.pending = st.pending.filter((i) => !gone.has(i.key));
    delete st.inflight_digest[slot];
    persist(cfg, st);
    return true;
  };
  for (let pass = 0; pass < 2; pass++) {
    let main = frozen(id);
    if (!main) {
      const picked = pickMain(new Set(frozen(urgent)?.members || []));
      if (picked.length) main = freeze(id, picked);
    }
    const owes = main && (Boolean(frozen(urgent)) || mine().some((i) => i.class === 'p0' && !main.members.includes(i.key)));
    if (main && !attemptSlot(id, main, owes ? URGENT_HOLD_MS : 0)) {
      let urg = frozen(urgent);
      if (!urg) {
        const taken = new Set(main.members);
        const fresh = mine().filter((i) => i.class === 'p0' && !taken.has(i.key));
        if (fresh.length) urg = freeze(urgent, fresh);
      }
      if (urg) attemptSlot(urgent, urg);
      break;
    }
    const urg = frozen(urgent);
    if (urg) attemptSlot(urgent, urg);
    if (failed || !mine().some((i) => i.class === 'p0')) break;
  }
  if (!attempted) return;
  if (failed) sendFail(hb, id, entry, now); else delete hb.target_errors[id];
}

function listEvents(dir) {
  try { return readdirSync(dir).filter((f) => /^\d{12}-[0-9a-f]{16}\.evt$/.test(f)); } catch { return []; }
}

function deliverNative(cfg, st, id, entry, now, hb) {
  const mine = st.pending.filter((i) => i.chief === id);
  const dir = `${entry.inbox}.wait.cp-events`;
  let cursor = 0;
  try {
    const raw = readFileSync(`${entry.inbox}.wait.cp-cursor`, 'utf8').trim();
    if (/^[0-9]{1,12}$/.test(raw)) cursor = Number(raw);
  } catch { cursor = 0; }
  st.seq = Math.max(st.seq || 0, cursor, ...listEvents(dir).map((f) => Number(f.slice(0, 12))));
  let failed = false;
  let sent = false;
  for (const cls of ['p0', 'p1', 'ride']) {
    const members = mine.filter((i) => i.class === cls);
    if (!members.length) continue;
    const keys = members.map((m) => m.key).sort();
    const kh = sha(keys.join('\n')).slice(0, 16);
    try {
      mkdirSync(dir, { recursive: true });
      if (!listEvents(dir).some((f) => f.endsWith(`-${kh}.evt`))) {
        const cur = targetsOf(cfg)?.[id];
        if (!cur || cur.state !== 'active' || cur.inbox !== entry.inbox || cur.token_sha256 !== entry.token_sha256 || cur.epoch !== entry.epoch) return;
        if (st.seq >= 999999999999) throw new Error('event sequence exhausted');
        st.seq += 1;
        persist(cfg, st);
        const body = [`cp-event v1`, `class: ${cls}`, `created: ${now}`, `digest_secs: ${cfg.digestSecs}`, `kinds: ${[...new Set(members.map((m) => m.kind))].join(',')}`, '---', ...members.map((m) => lineOf(m))].join('\n');
        writeAtomic(join(dir, `${String(st.seq).padStart(12, '0')}-${kh}.evt`), `${body}\n`);
      }
    } catch { failed = true; continue; }
    const gone = new Set(keys);
    st.pending = st.pending.filter((i) => !gone.has(i.key));
    persist(cfg, st);
    sent = true;
  }
  if (failed) sendFail(hb, id, entry, now); else if (sent) delete hb.target_errors[id];
  for (const f of listEvents(dir)) {
    const p = join(dir, f);
    attempt(() => { if (Number(f.slice(0, 12)) <= cursor && now - Math.floor(statSync(p).mtimeMs / 1000) > 86400) unlinkSync(p); });
  }
}

function t3FailItems(cfg, rules, chiefs, now, hb) {
  const out = [];
  if (!existsSync(cfg.t3fail[cfg.t3fail.length - 1])) return out;
  const seen = new Set();
  attempt(() => { for (const l of readFileSync(cfg.t3failSeen, 'utf8').split('\n')) if (l) seen.add(l); });
  let added = false;
  for (const [id, e] of Object.entries(chiefs)) {
    if (e.mode !== 't3' || e.state !== 'active' || !e.doc) continue;
    const r = run(cfg.t3fail, ['--doc', e.doc], { timeout: 60 });
    if (r.rc !== 0) { hb.t3fail_errors += 1; continue; }
    for (const l of r.out.split('\n')) {
      const [ticket, thread, runId, cls, code] = l.trim().split(/\s+/);
      const k = `${thread}|${runId}`;
      if (!thread || !runId || seen.has(k)) continue;
      seen.add(k); added = true;
      const tok = (v) => (/^[A-Za-z0-9_.:-]{1,40}$/.test(v || '') ? v : '-');
      out.push(item(cfg, rules, { kind: 'T3_FAIL', fact: k, chief: id, chiefSuffix: id, arg: `ticket=${tok(ticket)} thread=${tok(thread)} run=${tok(runId)} class=${tok(cls)} code=${tok(code)}` }, false, now));
    }
  }
  if (added) out.seenText = `${[...seen].join('\n')}\n`;
  return out;
}

function acquireRunLock(cfg) {
  mkdirSync(cfg.dir, { recursive: true });
  const mine = `${cfg.runLock}.${process.pid}`;
  writeFileSync(mine, `${process.pid}\n`);
  try {
    for (let tries = 0; tries < 2; tries++) {
      try {
        linkSync(mine, cfg.runLock);
        return true;
      } catch {
        const readPid = () => Number((() => { try { return readFileSync(cfg.runLock, 'utf8'); } catch { return ''; } })().trim());
        const pid = readPid();
        let live = false;
        if (pid > 0) { try { process.kill(pid, 0); live = true; } catch { live = false; } }
        if (live) return false;
        if (readPid() === pid) attempt(() => unlinkSync(cfg.runLock));
      }
    }
    return false;
  } finally {
    attempt(() => unlinkSync(mine));
  }
}

export function pollOnce(cfg) {
  const rules = loadRules(cfg.rulesFile);
  const now = cfg.now();
  const live = existsSync(cfg.enabled);
  const prevHb = readJson(cfg.heartbeat, {});
  const hb = { ts: prevHb.ts || 0, last_ok: prevHb.last_ok || 0, last_run: now, cadence_s: prevHb.cadence_s || 60, repos: [], consecutive_errors: prevHb.consecutive_errors || 0, pending: 0, rate_cost: 0, rate_remaining: 0, truncated: 0, send_errors: 0, target_errors: prevHb.target_errors || {}, t3fail_errors: 0, shadow: !live };
  cfg.acct = { cost: 0, deadline: Date.now() + cfg.budgetSecs * 1000 };
  cfg.run = { deadline: Date.now() + cfg.runBudgetMs };
  let st = existsSync(cfg.state) ? readJson(cfg.state, null) : emptyState();
  const finish = (code, err) => {
    if (err) { hb.consecutive_errors += 1; hb.last_error = String(err).slice(0, 200); } else { hb.ts = now; hb.last_ok = now; hb.consecutive_errors = 0; delete hb.last_error; }
    hb.pending = Array.isArray(st?.pending) ? st.pending.length : 0;
    writeAtomic(cfg.heartbeat, `${JSON.stringify(hb)}\n`);
    return code;
  };
  if (!st || st.v !== 1 || !Array.isArray(st.pending)) return finish(1, 'state.json unreadable');
  if (hb.cadence_s > 60 && prevHb.last_run && now - prevHb.last_run < hb.cadence_s - 10) return 0;
  const chiefs = targetsOf(cfg);
  if (chiefs === null && existsSync(cfg.targets)) return finish(1, 'chief-target.json unreadable');
  const active = Object.entries(chiefs || {}).filter(([, e]) => e.state === 'active');
  hb.target_errors = Object.fromEntries(Object.entries(hb.target_errors).filter(([id, v]) => active.some(([i, e]) => i === id && e.epoch === v.epoch)));
  const repos = [...new Set([...active.map(([, e]) => e.nwo), ...(live ? [] : (cfg.env.PR_POLL_SHADOW_REPOS || '').split(',').filter(Boolean))])].filter((n) => NWO_RE.test(n)).sort();
  hb.repos = repos;
  const firstRun = !st.baselined;
  const items = [];
  const nextOpen = {};
  const roots = repos.length ? resolveRoots(cfg, repos) : { goRoot: '', verdictDirs: [] };
  const ledger = loadLedger(cfg.ledger);
  const goExists = (pr, head) => Boolean(roots.goRoot) && existsSync(join(roots.goRoot, '.locks/go', `${pr}.${head}`));
  const push = (nwo, pr, head, ticket, base) => {
    const it = item(cfg, rules, { ...base, nwo, pr, head }, goExists(pr, head), now);
    it.ticket = ticket || '';
    it.chief = chiefs ? route(chiefs, nwo, pr, ticket) : null;
    items.push(it);
  };

  if (repos.length) {
    let data;
    try { data = gql(cfg, buildQuery(repos, st.open)); } catch (e) { return finish(1, e.message); }
    hb.rate_remaining = data.rateLimit?.remaining || 0;
    for (let i = 0; i < repos.length; i++) {
      const nwo = repos[i];
      const conn = data[`r${i}`]?.pullRequests;
      if (!conn) return finish(1, `no open-PR page for ${nwo}`);
      let prs = conn.nodes;
      let more = conn;
      for (let page = 0; more.pageInfo?.hasNextPage; page++) {
        if (page >= MAX_PAGES) { hb.truncated += 1; break; }
        let next;
        try {
          next = gql(cfg, `query{rateLimit{cost remaining} r:${repoSel(nwo)}{pullRequests(states:OPEN,first:50,after:${JSON.stringify(more.pageInfo.endCursor)},orderBy:{field:UPDATED_AT,direction:DESC}){${PAGE} nodes{${PR_FIELDS}}}}}`).r.pullRequests;
          if (!Array.isArray(next.nodes)) throw new Error('no page');
        } catch { hb.truncated += 1; break; }
        more = next;
        prs = prs.concat(more.nodes);
      }
      const prior = st.open[nwo] || {};
      nextOpen[nwo] = {};
      const openNums = new Set();
      for (const pr of prs) {
        openNums.add(String(pr.number));
        const old = prior[pr.number];
        const snap = snapshotOf(pr, cfg, ledger);
        if (snap.truncated) { hb.truncated += 1; nextOpen[nwo][pr.number] = { ...(old || { head: pr.headRefOid, emitted: {}, seen_comments: [], thread_set: [] }), truncated: true }; continue; }
        const r = evaluate(old, snap, firstRun);
        for (const t of r.out) push(nwo, pr.number, snap.head, snap.ticket, t);
        const rowsSeen = new Set(old?.head === snap.head ? old.rows_seen || [] : []);
        for (const row of mergeRows(cfg, pr.number, snap.head)) {
          if (!firstRun && !rowsSeen.has(row.fact)) push(nwo, pr.number, snap.head, snap.ticket, row);
          rowsSeen.add(row.fact);
        }
        const routed = chiefs ? route(chiefs, nwo, pr.number, snap.ticket) : null;
        nextOpen[nwo][pr.number] = { head: snap.head, ticket: snap.ticket, routed, routed_epoch: routed ? chiefs[routed].epoch : null, emitted: r.emitted, thread_set: r.thread_set, seen_comments: r.seen_comments, comment_totals: r.comment_totals, ci: snap.ci, rows_seen: [...rowsSeen] };
      }
      for (const [num, old] of Object.entries(prior)) {
        if (openNums.has(num)) continue;
        const l = data[`l${i}_${num}`]?.pullRequest;
        if (!l) { nextOpen[nwo][num] = { ...old, truncated: true }; hb.truncated += 1; continue; }
        if (l.state === 'OPEN') { nextOpen[nwo][num] = { ...old, truncated: true }; continue; }
        if (l.state === 'MERGED' && l.mergeCommit?.oid) push(nwo, Number(num), old.head, old.ticket, { kind: 'MERGED', fact: l.mergeCommit.oid, arg: `oid=${l.mergeCommit.oid}` });
        else push(nwo, Number(num), old.head, old.ticket, { kind: 'CLOSED', fact: String(l.closedAt || 'closed'), arg: '' });
      }
    }
    const since = st.verdict_scan ? st.verdict_scan - 5 : now;
    for (const v of scanVerdicts(roots.verdictDirs, since)) {
      for (const nwo of repos) {
        if (v.repo && v.repo !== nwo.toLowerCase()) continue;
        const cur = nextOpen[nwo]?.[v.pr];
        if (cur && cur.head === v.head && !firstRun) push(nwo, v.pr, v.head, cur.ticket, { kind: 'JUDGE_VERDICT', fact: v.fact, arg: v.verdict });
      }
    }
    st.verdict_scan = now;
  }

  hb.rate_cost = cfg.acct.cost;
  if (cfg.acct.remaining !== undefined) hb.rate_remaining = cfg.acct.remaining;
  const recovered = prevHb.consecutive_errors > 0;
  const hist = [...(st.rate_hist || []), [now, hb.rate_cost]].filter(([t]) => now - t < 3600);
  const avg = hist.length >= 10 ? hist.reduce((a, [, c]) => a + c, 0) / hist.length : 0;
  const nextCadence = avg > 4 ? 120 : 60;
  const throttled = nextCadence === 120 && hb.cadence_s === 60;
  hb.cadence_s = nextCadence;
  st.rate_hist = hist;
  const broadcasts = [];
  if (recovered) broadcasts.push(['POLLER_UP', `up|${prevHb.last_ok || 0}`]);
  if (throttled) broadcasts.push(['POLL_THROTTLED', `throttle|${now}`]);
  for (const [kind, fact] of broadcasts) {
    for (const [id] of active) items.push(item(cfg, rules, { kind, fact, chief: id, chiefSuffix: id }, false, now));
  }
  const t3Seen = chiefs ? t3FailItems(cfg, rules, chiefs, now, hb) : [];
  const t3Items = firstRun ? [] : t3Seen;
  items.push(...t3Items);

  st.open = { ...st.open, ...nextOpen };
  const known = new Set(st.pending.map((i) => i.base || i.key));
  if (live) {
    for (const it of items) {
      if (known.has(it.key)) continue;
      known.add(it.key);
      if (it.kind === 'JUDGE_VERDICT') { st.pending.push(it); continue; }
      st.occ = (st.occ || 0) + 1;
      st.pending.push({ ...it, base: it.key, key: `${it.key}|o${st.occ}` });
    }
  } else {
    for (const it of items) appendFileSync(cfg.shadowLog, `${now} ${it.chief || 'none'} ${it.class} ${lineOf(it)}\n`);
  }
  st.baselined = true;
  persist(cfg, st);
  if (t3Seen.seenText) writeAtomic(cfg.t3failSeen, t3Seen.seenText);

  if (live && chiefs) {
    for (const it of st.pending) if (!it.chief || !chiefs[it.chief]) it.chief = it.nwo ? route(chiefs, it.nwo, it.pr, it.ticket || '') : null;
    for (const [id, e] of active) {
      if (e.mode === 't3') deliverT3(cfg, st, id, e, now, hb);
      else if (e.mode === 'native-waiter') deliverNative(cfg, st, id, e, now, hb);
    }
  }
  return finish(0, null);
}

function systemctl(cfg, verb) {
  return run(cfg.systemctl, ['--user', verb, '--now', 'himmel-pr-poll.timer', 'himmel-pr-poll-watchdog.timer'], { timeout: 60 });
}

export function main(argv, env = process.env) {
  const cfg = config(env);
  const flags = argv.filter((a) => a.startsWith('-'));
  if (flags.length > 1 || argv.length > flags.length || flags.some((f) => !['--enable', '--disable'].includes(f))) {
    process.stderr.write('usage: pr-transition-poll.mjs [--enable|--disable]\n');
    return 2;
  }
  if (flags[0] === '--enable') {
    const chiefs = targetsOf(cfg);
    if (!chiefs || !Object.values(chiefs).some((e) => e.state === 'active')) {
      process.stderr.write('pr-transition-poll: no active chief in chief-target.json; not going live\n');
      return 1;
    }
    const r = systemctl(cfg, 'enable');
    if (r.rc !== 0) { process.stderr.write(`pr-transition-poll: enabling the timers failed: ${r.err.slice(0, 200)}\n`); return 1; }
    writeAtomic(cfg.enabled, `${new Date(cfg.now() * 1000).toISOString()}\n`);
    process.stdout.write('pr-poll enabled\n');
    return 0;
  }
  if (flags[0] === '--disable') {
    const r = systemctl(cfg, 'disable');
    const removed = attempt(() => unlinkSync(cfg.enabled)) || !existsSync(cfg.enabled);
    if (!removed) { process.stderr.write('pr-transition-poll: cannot remove the enabled flag\n'); return 1; }
    if (r.rc !== 0) { process.stderr.write(`pr-transition-poll: disabling the timers failed: ${r.err.slice(0, 200)}\n`); return 1; }
    process.stdout.write('pr-poll disabled\n');
    return 0;
  }
  if (!acquireRunLock(cfg)) return 0;
  try { return pollOnce(cfg); } finally { attempt(() => unlinkSync(cfg.runLock)); }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2));
}
