#!/usr/bin/env node
// cloud-liveness.mjs — Is each claude.ai cloud session still alive?
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const MIN = 60e3;
const num = (v, d) => { const n = Number(v); return Number.isFinite(n) && n > 0 ? n : d; };
export const defaults = (env = process.env) => ({
  branchMin: num(env.CLOUD_LIVENESS_BRANCH_MIN, 30),
  prMin: num(env.CLOUD_LIVENESS_PR_MIN, 60),
  doneMin: num(env.CLOUD_LIVENESS_DONE_MIN, 15),
  windowH: num(env.CLOUD_LIVENESS_WINDOW_H, 48),
});

export function parseSessions(text) {
  const byTicket = new Map();
  for (const line of text.split('\n')) {
    const [time, ticket, session] = line.split('\t');
    const at = Date.parse(time ?? '');
    if (!/^[A-Z][A-Z0-9]*-\d+$/.test(ticket ?? '') || Number.isNaN(at)) continue;
    byTicket.set(ticket, { ticket, session: session ?? '', launched: at });
  }
  return [...byTicket.values()];
}

const LIMIT = 100;
const keyRe = (key) => new RegExp(`(?<![\\w-])${literal(key)}(?!\\d)`);
const slugOf = (key) => key.toLowerCase();
const literal = (s) => String(s).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const DONE = /^\s*CLOUD-(DONE|BLOCKED)\b/;

function attributed(pr, s) {
  const made = Date.parse(pr.createdAt ?? '');
  if (!Number.isNaN(made) && made < s.launched) return false;
  const body = pr.body ?? '';
  if (new RegExp(`^\\s*cloud-pilot:\\s*${literal(s.ticket)}(?!\\d)`, 'm').test(body)) return true;
  if ((pr.comments ?? []).some((c) => DONE.test(c.body ?? '') && s.session && (c.body ?? '').includes(s.session))) return true;
  return /^claude\//.test(pr.headRefName ?? '') && new RegExp(`${literal(slugOf(s.ticket))}(?!\\d)`, 'i').test(pr.headRefName);
}

export function evaluate({ sessions, prs, heads, legDocs = [], now, cfg = defaults() }) {
  const out = [];
  for (const s of sessions) {
    const age = (now - s.launched) / MIN;
    const row = (state, stall, extra = {}) => out.push({ ticket: s.ticket, session: s.session, launched: s.launched, state, stall, ...extra });
    if (age > cfg.windowH * 60) continue;
    const mine = prs.filter((p) => attributed(p, s));
    const merged = mine.find((p) => p.state === 'MERGED' || p.mergedAt);
    if (merged) { row('merged', false, { pr: merged.number }); continue; }
    const open = mine.filter((p) => p.state === 'OPEN').sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt))[0];
    if (!open) {
      const closed = mine.find((p) => p.state === 'CLOSED');
      if (closed) { row('closed', false, { pr: closed.number }); continue; }
      const hasBranch = (heads ?? []).some((h) => new RegExp(`${literal(slugOf(s.ticket))}(?!\\d)`, 'i').test(h));
      if (hasBranch) row('branch', false, { detail: 'a branch exists, no PR yet' });
      else if (heads === null) row('pending', false, { detail: 'branches unreadable' });
      else if (age >= cfg.branchMin) row('no-branch', true, { detail: `no branch or PR ${Math.round(age)} min after launch` });
      else row('pending', false, { detail: `launched ${Math.round(age)} min ago` });
      continue;
    }
    const done = (open.comments ?? []).filter((c) => DONE.test(c.body ?? '')).map((c) => Date.parse(c.createdAt)).filter((t) => !Number.isNaN(t)).sort((a, b) => b - a)[0];
    if (done !== undefined) {
      const named = legDocs.some((d) => !d.wrapped && new RegExp(`(?:#|PR\\s*#?|pull/)${literal(open.number)}(?!\\d)`, 'i').test(d.text));
      if (named) row('shepherded', false, { pr: open.number });
      else if ((now - done) / MIN >= cfg.doneMin) row('unshepherded', true, { pr: open.number, detail: `CLOUD-DONE ${Math.round((now - done) / MIN)} min ago, no live worker doc names PR ${open.number}` });
      else row('done-pending', false, { pr: open.number });
      continue;
    }
    const commits = (open.commits ?? []).map((c) => Date.parse(c.committedDate)).filter((t) => !Number.isNaN(t));
    const last = Math.max(Date.parse(open.createdAt) || 0, ...commits);
    const quiet = (now - last) / MIN;
    if (quiet >= cfg.prMin) row('pr-silent', true, { pr: open.number, detail: `PR ${open.number} open, no CLOUD-DONE, no commit for ${Math.round(quiet)} min` });
    else row('working', false, { pr: open.number });
  }
  return out;
}

export const summarize = (states) => {
  const stalled = [...new Set(states.filter((r) => r.stall).map((r) => r.ticket))];
  return stalled.length ? `STALL:${stalled.join(',')}` : 'ok';
};

function readLegDocs(bucket, sinceMs) {
  const out = [];
  for (const name of readdirSync(bucket)) {
    if (!/^[A-Z][A-Z0-9]*-\d+-.+\.md$/.test(name)) continue;
    const file = join(bucket, name);
    try {
      if (statSync(file).mtimeMs < sinceMs) continue;
      const text = readFileSync(file, 'utf8');
      const last = text.split('\n').filter((l) => l.startsWith('- ')).pop() ?? '';
      out.push({ wrapped: /^-\s+(?:\d{2}:\d{2}\s+)?WRAPPED\b/.test(last), text });
    } catch { }
  }
  return out;
}

const readHelper = fileURLToPath(new URL('../../lib/gh-read.sh', import.meta.url));
const GH_READ = existsSync(readHelper) ? readHelper : 'gh';

export function collect({ bucket, repo, env = process.env, now = Date.now() }) {
  const tsv = join(bucket, 'cloud-sessions.tsv');
  if (!existsSync(tsv)) return { skip: true };
  const cfg = defaults(env);
  let sessions;
  try { sessions = parseSessions(readFileSync(tsv, 'utf8')).filter((s) => now - s.launched <= cfg.windowH * 3600e3); } catch { return { skip: true }; }
  if (!sessions.length) return { states: [], cfg };
  let prs;
  try {
    prs = JSON.parse(execFileSync(env.CLOUD_LIVENESS_GH_CMD || GH_READ, ['pr', 'list', '--state', 'all', '--limit', String(LIMIT), '--json', 'number,title,body,state,headRefName,createdAt,mergedAt,closedAt,comments,commits'], { cwd: repo, encoding: 'utf8', timeout: 40000, stdio: ['ignore', 'pipe', 'ignore'], env: { ...env, GH_READ_QUIET: '1', GH_READ_NO_MAIN_FALLBACK: '1' } }));
    if (!Array.isArray(prs)) return { skip: true };
    if (prs.length >= LIMIT) {
      const oldest = Math.min(...prs.map((p) => Date.parse(p.createdAt)).filter((x) => !Number.isNaN(x)));
      if (oldest > Math.min(...sessions.map((s) => s.launched))) return { skip: true };
    }
  } catch { return { skip: true }; }
  let heads = null;
  try {
    heads = execFileSync(env.CLOUD_LIVENESS_GIT_CMD || 'git', ['-C', repo, 'ls-remote', '--heads', 'origin'], { encoding: 'utf8', timeout: 20000, stdio: ['ignore', 'pipe', 'ignore'] })
      .split('\n').map((l) => l.split('\trefs/heads/')[1]).filter(Boolean);
  } catch { }
  return { states: evaluate({ sessions, prs, heads, legDocs: readLegDocs(bucket, now - cfg.windowH * 3600e3), now, cfg }), cfg };
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (['-h', '--help'].includes(process.argv[2])) {
    process.stdout.write(`cloud-liveness.mjs - is each Claude cloud session of a bucket still working?

usage: cloud-liveness.mjs --bucket <dir> [--repo <dir>] [--json]

Prints ok, STALL:<ticket>[,<ticket>...] or skip (no sessions file, or GitHub cannot be read).
--json gives the state of each session. These three are a stall:
  no-branch      no branch and no pull request for the ticket
  pr-silent      an open pull request without a new commit or a dated CLOUD-DONE or CLOUD-BLOCKED comment
  unshepherded   it said CLOUD-DONE or CLOUD-BLOCKED, and no live worker doc names its pull request

env:  CLOUD_LIVENESS_BRANCH_MIN  minutes until no-branch (default 30)
      CLOUD_LIVENESS_PR_MIN      minutes until pr-silent (default 60)
      CLOUD_LIVENESS_DONE_MIN    minutes until unshepherded (default 15)
      CLOUD_LIVENESS_WINDOW_H    hours a session is watched (default 48)
exit: 0 for every answer; 2 usage
`);
    process.exit(0);
  }
  const a = process.argv.slice(2);
  const val = (f) => { const i = a.indexOf(f); return i >= 0 ? a[i + 1] : undefined; };
  const bucket = val('--bucket');
  if (!bucket) { process.stderr.write('usage: cloud-liveness.mjs --bucket <dir> [--repo <dir>] [--json]\n'); process.exit(2); }
  const now = process.env.CLOUD_LIVENESS_NOW ? Date.parse(process.env.CLOUD_LIVENESS_NOW) : Date.now();
  const r = collect({ bucket: resolve(bucket), repo: resolve(val('--repo') || '.'), now });
  if (a.includes('--json')) process.stdout.write(`${JSON.stringify(r.skip ? { skip: true } : { states: r.states })}\n`);
  else process.stdout.write(`${r.skip ? 'skip' : summarize(r.states)}\n`);
}
