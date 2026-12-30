#!/usr/bin/env node
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from './db.mjs';
import { parseRepo } from './reducers.mjs';
import * as L from './ledger.mjs';
import { AGENT, JUDGE, furthest, wordsOf } from './way-steps.mjs';

const { StateDbError } = D;
const TYPES = ['branch', 'worktree'];
const SEED_STATES = ['underway', 'built', 'approved', 'pr', 'merged', 'aside'];
const HELD = ['aside', 'letgo'];
const REST_MS = 3600000;

const READ_GIT = `set -euo pipefail
export LC_ALL=C
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_NAMESPACE
cd "$1"
printf '%s' "$2"
common=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
base=$(git rev-parse -q --verify refs/remotes/origin/main || git rev-parse -q --verify refs/heads/main)
printf '%s\\n%s\\n%s\\n' "$(uname -n)" "$common" "$(git config remote.origin.url || true)"
printf '%s' "$2"
git for-each-ref refs/heads --format='%(objectname)%09%(committerdate:iso-strict)%09%(refname:lstrip=2)'
printf '%s' "$2"
git rev-list "$base"
printf '%s' "$2"
git worktree list --porcelain -z
printf '%s' "$2"
for admin in "$common/worktrees/"*; do
  [ -f "$admin/himmel-owner" ] && [ -f "$admin/gitdir" ] || continue
  IFS= read -r tree <"$admin/gitdir" || [ -n "$tree" ] || continue
  printf 'tree %s\\n' "$tree"
  while IFS= read -r line || [ -n "$line" ]; do printf '%s\\n' "$line"; done <"$admin/himmel-owner"
done
printf '%send' "$2"
`;

const quote = (s) => `'${s.replaceAll("'", "'\\''")}'`;

export function readGit(repo, ssh = null) {
  const mark = `--tree-rows-${crypto.randomUUID()}--`;
  const [bin, args] = ssh ? ['ssh', ['-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', ssh, `bash -s -- ${quote(repo)} ${mark}`]] : ['bash', ['-s', '--', repo, mark]];
  const r = spawnSync(bin, args, { input: READ_GIT, encoding: 'utf8', maxBuffer: 1 << 28, timeout: 120000 });
  const parts = (r.stdout ?? '').split(mark);
  const broken = /ignoring (broken )?ref/.test(r.stderr);
  if (r.status !== 0 || parts.length !== 7 || parts[6] !== 'end' || broken) {
    throw new StateDbError('read-failed', `git on ${ssh ?? 'this computer'} was not read whole (rc ${r.status}${broken ? ', a broken ref' : ''})`);
  }
  const [, meta, refs, merged, trees, records] = parts;
  const [machine, common, origin] = meta.split('\n');
  const branches = new Map(refs.split('\n').filter(Boolean).map((line) => {
    const [head, at, name] = line.split('\t');
    return [name, { head, at }];
  }));
  const owners = new Map();
  let rec;
  for (const line of records.split('\n')) {
    const at = line.indexOf(' ');
    const [key, value] = [line.slice(0, at), line.slice(at + 1)];
    if (key === 'tree') owners.set(value.replace(/\/\.git$/, ''), rec = {});
    else if (rec && at > 0 && value !== 'unknown') rec[key] = value;
  }
  const worktrees = new Map();
  for (const block of trees.split('\0\0').filter(Boolean)) {
    const f = Object.fromEntries(block.split('\0').filter(Boolean).map((l) => {
      const at = l.indexOf(' ');
      return at < 0 ? [l, ''] : [l.slice(0, at), l.slice(at + 1)];
    }));
    if (f.worktree === undefined || f.bare !== undefined) continue;
    const owner = owners.get(f.worktree);
    worktrees.set(f.worktree, {
      branch: (f.branch ?? '').replace(/^refs\/heads\//, ''), head: f.branch === undefined ? f.HEAD : '',
      locked: f.locked, prunable: f.prunable === undefined ? '' : 'yes', made_by: owner?.thread ?? owner?.session ?? '', made: owner?.made ?? '',
    });
  }
  return { machine, common, slug: parseRepo(origin), branches, worktrees, merged: new Set(merged.split('\n')) };
}

const GIT_REDIRECTS = ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY', 'GIT_NAMESPACE'];

// A squash merge leaves no ancestry: the head of pull request N counts as merged when a subject on main ends with (#N).
// Both sets hold each head and `#N`. `wait` holds the ones that cannot be told yet (the database still says open, or main here is behind origin): their rows are not closed.
export function readSquashed(repo, open = new Set()) {
  const env = Object.assign({ GIT_SSH_COMMAND: 'ssh -o BatchMode=yes -o ConnectTimeout=10' }, process.env, { GIT_TERMINAL_PROMPT: '0' });
  for (const k of GIT_REDIRECTS) delete env[k];
  const git = (...args) => spawnSync('git', ['-C', repo, ...args], { env, encoding: 'utf8', maxBuffer: 1 << 28, timeout: 60000 });
  const tip = git('rev-parse', '-q', '--verify', 'refs/remotes/origin/main');
  const base = tip.status === 0 ? tip.stdout.trim() : 'refs/heads/main';
  const log = git('log', '--format=%s', base);
  const remote = git('ls-remote', 'origin', 'refs/heads/main', 'refs/pull/*/head');
  if (log.status !== 0 || remote.status !== 0) return null;
  const numbers = new Set(log.stdout.split('\n').map((l) => l.match(/ \(#([0-9]+)\)$/)?.[1]).filter(Boolean));
  const theirs = remote.stdout.match(/^([0-9a-f]+)\trefs\/heads\/main$/m)?.[1];
  const behind = theirs !== undefined && git('merge-base', '--is-ancestor', theirs, base).status !== 0;
  const landed = new Set(), wait = new Set();
  for (const l of remote.stdout.split('\n')) {
    const m = l.match(/^([0-9a-f]+)\trefs\/pull\/([0-9]+)\/head$/);
    if (!m) continue;
    const into = numbers.has(m[2]) && !open.has(m[2]) ? landed : numbers.has(m[2]) || behind ? wait : null;
    into?.add(m[1]).add(`#${m[2]}`);
  }
  return { landed, wait };
}

const ticketOf = (name, key) => {
  const m = name.match(new RegExp(`(?:^|[^a-z0-9])${key}-([0-9]+)`, 'i'));
  return m ? `${key}-${m[1]}` : '';
};

const filled = (o) => Object.fromEntries(Object.entries(o).filter(([, v]) => v !== '' && v !== undefined));
const differing = (old, want) => Object.fromEntries(Object.entries(want).filter(([k, v]) => (old[k] ?? '') !== v));

export function readSeed(file) {
  return new Map(fs.readFileSync(file, 'utf8').split(/\r?\n/).filter((l) => l && !l.startsWith('#')).map((line, i) => {
    const [name, head, state, why = '', proof = '', waits = '', pr = ''] = line.split('\t');
    if (!SEED_STATES.includes(state) || !/^[0-9a-f]{10,40}$/.test(head ?? '')) throw new StateDbError('bad-call', `seed line ${i + 1}: needs a head of 10 to 40 characters and a state of ${SEED_STATES.join(', ')}`);
    return [name, { head, state, why, proof, waits, pr }];
  }));
}

export function diff({ host, git, rows, main, prs, seed, key, blind = false, wait = new Set() }) {
  const changes = [];
  const repo = git.common;
  const ofRepo = (list) => (list ?? []).filter((p) => p.repo.toLowerCase() === git.slug);
  const onIt = (head) => main.has(head) || git.merged.has(head);
  const { machine } = git;
  const live = (type, field) => new Map(rows.filter((r) => r.type === type && r.body.host === host && r.state !== 'gone').map((r) => [r.body[field], r]));
  const holders = new Map([...git.worktrees.values()].filter((t) => t.branch && t.made_by && !t.prunable).map((t) => [t.branch, t.made_by]));
  const open = (type, state, data) => changes.push({ kind: 'row.open', type, state, data: filled(data) });
  const set = (cur, state, data) => {
    if (state !== cur.state || Object.keys(data).length) changes.push({ kind: 'row.set', type: cur.type, id: cur.id, prev: cur.event_id, state, data });
  };
  const close = (cur, data) => changes.push({ kind: 'row.close', type: cur.type, id: cur.id, prev: cur.event_id, state: 'gone', data });

  // What the merge step closed stays closed while git still shows it at that head, or at the merged one.
  const isShutAt = (r, head) => r.body.head === head || r.body.merged === head;
  const shut = rows.filter((r) => r.state === 'gone' && r.body.by === 'merge' && r.body.host === host && r.body.repo === repo);
  const branchRows = live('branch', 'name');
  for (const [name, { head, at }] of git.branches) {
    const cur = branchRows.get(name);
    const open_ = ofRepo(prs.open.get(name));
    const pr = String(open_.find((p) => p.head === head)?.number ?? '');
    const landed = onIt(head) || ofRepo(prs.merged.get(name)).some((p) => p.head === head);
    const fresh = landed ? 'merged' : pr ? 'pr' : null;
    if (!cur) {
      if (shut.some((r) => r.type === 'branch' && r.body.name === name && isShutAt(r, head))) continue;
      const s = seed?.get(name);
      const sorted = s && head.startsWith(s.head) ? s : {};
      open('branch', fresh ?? sorted.state ?? 'underway', {
        host, machine, repo, name, head, ticket: ticketOf(name, key), holder: holders.get(name), pr: pr || sorted.pr, waits: sorted.waits, why: sorted.why, proof: sorted.proof, at,
      });
      continue;
    }
    let state = cur.state;
    const want = { head, at };
    if (pr || cur.body.head !== head) want.pr = pr;
    if (cur.body.head !== head) {
      if (HELD.includes(state)) want.moved = 'yes';
      else state = fresh ?? 'underway';
    } else if (landed && !HELD.includes(state)) state = 'merged';
    else if (pr && (state === 'underway' || state === 'built')) state = 'pr';
    else if (!pr && state === 'pr' && cur.body.pr && (prs.ended.has(`${git.slug}#${cur.body.pr}`) || open_.some((p) => String(p.number) === cur.body.pr))) {
      state = 'underway';
      want.pr = '';
    }
    want.holder = holders.get(name) ?? '';
    if (cur.body.head !== head && cur.body.proof) want.proof = '';
    const busy = cur.body.head !== head && state === cur.state && Date.parse(D.now()) - Date.parse(at) < REST_MS;
    if (busy) for (const k of ['head', 'at', 'proof']) delete want[k];
    set(cur, state, differing(cur.body, want));
  }
  for (const [name, cur] of branchRows) {
    if (git.branches.has(name)) continue;
    const seen = [cur.body.head, `#${cur.body.pr}`]; // the head moves after the last pass; the number stays
    const landed = seen.some(onIt) || cur.state === 'merged' || ofRepo(prs.merged.get(name)).some((p) => p.head === cur.body.head || String(p.number) === cur.body.pr);
    if (!landed && (blind || seen.some((x) => wait.has(x)))) continue; // closed as lost is for good, so an untold squash merge stays open
    close(cur, { end: landed ? 'merged' : cur.state === 'letgo' ? 'letgo' : 'lost' });
  }

  const treeRows = live('worktree', 'path');
  for (const [dir, t] of git.worktrees) {
    const cur = treeRows.get(dir);
    const state = t.locked === undefined ? 'present' : 'locked';
    const want = { branch: t.branch, head: t.head, locked: t.locked ?? '', prunable: t.prunable };
    if (t.made_by) Object.assign(want, { made_by: t.made_by, made: t.made });
    const done = !cur && shut.some((r) => r.type === 'worktree' && r.body.path === dir && r.body.branch === t.branch
      && isShutAt(r, git.branches.get(t.branch)?.head) && (r.body.made ?? '') === (t.made_by ? t.made : ''));
    if (done) continue;
    if (!cur) open('worktree', state, { host, machine, repo, path: dir, ...want });
    else set(cur, state, differing(cur.body, want));
  }
  for (const [dir, cur] of treeRows) if (!git.worktrees.has(dir)) close(cur, { end: 'gone' });
  return changes;
}

function leftOut(R, changes, scan) {
  if (!changes.length) return [];
  try {
    scan(R, changes.map((c) => `${JSON.stringify({ data: c.data })}\n`).join(''));
    return [];
  } catch (e) {
    if (e.code !== 'secret-found') throw e;
    if (changes.length === 1) return changes;
    const half = changes.length >> 1;
    return [...leftOut(R, changes.slice(0, half), scan), ...leftOut(R, changes.slice(half), scan)];
  }
}

const readRows = (get) => get("SELECT type, id, state, body, event_id FROM rows WHERE type IN ('branch','worktree')").map((r) => ({ ...r, body: JSON.parse(r.body) }));
const newest = (rows) => rows.reduce((n, r) => Math.max(n, r.event_id), 0);

function readState(R, withPrs = true) {
  const db = D.openReader(R.dbPath);
  try {
    db.exec('BEGIN');
    const meta = Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((r) => [r.key, r.value]));
    if (meta.enabled !== '1' || Number(meta.schema_version) < 2) throw new StateDbError('rows-not-ready', 'rows are not ready here (disabled, or schema 2 pending); nothing was written');
    const open = new Map(), merged = new Map(), ended = new Set();
    const add = (map, p) => map.set(p.branch, [...(map.get(p.branch) ?? []), p]);
    const landed = Number(meta.schema_version) < 3 ? new Set() : new Set(db.prepare('SELECT repo, number FROM merges').all().map((m) => `${m.repo}#${m.number}`));
    for (const p of withPrs ? db.prepare('SELECT repo, number, branch, head, gh_state FROM prs').all() : []) {
      if (p.gh_state === 'open') add(open, p);
      else ended.add(`${p.repo.toLowerCase()}#${p.number}`);
      if (landed.has(`${p.repo}#${p.number}`)) add(merged, p);
    }
    return { rows: readRows((sql) => db.prepare(sql).all()), prs: { open, merged, ended } };
  } finally { db.close(); }
}

function write(R, changes, seen, scan) {
  if (!changes.length) return 0;
  const db = D.openWriter(R.dbPath);
  try {
    const ts = D.now(), host = os.hostname();
    const { ids } = D.transact(db, (tx) => {
      if (newest(readRows((sql) => tx.all(sql))) !== seen) throw new StateDbError('row-conflict', 'another pass wrote meanwhile; nothing was written');
      L.appendScannedRows(R, tx, changes, (c, n) => {
        const id = c.id ?? `${c.type === 'branch' ? 'b' : 'w'}-${n}`;
        const body = c.kind === 'row.open' ? { id, type: c.type, state: c.state, data: c.data } : { id, prev: c.prev, state: c.state, data: c.data };
        const source_key = D.rowKey(c.kind === 'row.open' ? { id, prev: 0, state: 'open' } : body);
        return [{ ts, kind: c.kind, subject: id, actor: 'tree-rows', actor_role: 'cron', trust: 'exec', source: 'row', source_key, pid: process.pid, host, body }];
      }, scan);
    }, { rows: true });
    return ids.length;
  } finally { db.close(); }
}

export function sync({ repo, ssh, sshRepo, seed = null, kept = false, key = process.env.JIRA_PROJECT_KEY || 'HIMMEL', scan = L.leakCheck }) {
  if (ssh === os.hostname()) throw new StateDbError('bad-call', '--ssh names this computer; its rows would be written twice');
  const R = D.resolveRoot();
  const state = readState(R);
  if (kept && !state.rows.some((r) => r.type === 'branch')) return { events: 0, failed: [], leftOut: [] };
  if (seed && state.rows.some((r) => r.type === 'branch')) throw new StateDbError('row-conflict', 'there are branch rows already; fill runs once');
  const sources = [{ host: os.hostname(), repo, seed }];
  if (ssh) sources.push({ host: ssh, repo: sshRepo ?? path.relative(os.homedir(), path.resolve(repo)), ssh, seed: null });
  const changes = [], failed = [];
  let main = new Set(), blind = true, wait = new Set();
  // Every checkout is read before origin is asked, so a branch seen as deleted was merged before the answer.
  const reads = sources.flatMap((s) => {
    try { return [{ s, git: readGit(s.repo, s.ssh) }]; } catch (e) { failed.push(e.message); return []; }
  });
  for (const { s, git } of reads) {
    if (s.ssh && git.machine === os.hostname()) { failed.push(`${s.host} is this computer; its rows would be written twice`); continue; }
    if (state.rows.some((r) => r.body.host === s.host && r.state !== 'gone' && r.body.repo !== git.common)) { failed.push(`the rows of ${s.host} are of another checkout than the one read`); continue; }
    if (state.rows.some((r) => r.state !== 'gone' && r.body.host !== s.host && r.body.machine === git.machine && r.body.repo === git.common)) {
      failed.push(`the checkout read as ${s.host} has its rows under another name`); continue;
    }
    if (!s.ssh) {
      const open = new Set([...state.prs.open.values()].flat().filter((p) => p.repo.toLowerCase() === git.slug).map((p) => String(p.number)));
      const squashed = git.slug ? readSquashed(s.repo, open) : { landed: [], wait: new Set() };
      blind = !squashed;
      if (!squashed) process.stderr.write('tree-rows: the pull request heads were not read; a squash merge without a record stays open this pass\n');
      else wait = squashed.wait;
      for (const head of squashed?.landed ?? []) git.merged.add(head);
      main = git.merged;
    }
    changes.push(...diff({ host: s.host, git, rows: state.rows, main, prs: state.prs, seed: s.seed, key, blind, wait }));
  }
  const skipped = leftOut(R, changes, scan);
  const events = write(R, changes.filter((c) => !skipped.includes(c)), newest(state.rows), scan);
  return { events, failed, leftOut: skipped.map((c) => `${c.type} at ${(c.data.head ?? '').slice(0, 12) || c.id || 'no head'}`) };
}

// The merge step's own close, right after branch `branch` was merged at `head`. A local branch with work beyond that head
// stays open; on another computer only a row at exactly that head is closed. Nothing on disk is touched.
export function closeMerged({ repo, branch, head, pr = '', scan = L.leakCheck }) {
  if (!branch || !/^[0-9a-f]{40}$/.test(head ?? '')) throw new StateDbError('bad-call', 'merged needs --branch and --head (40 characters)');
  const R = D.resolveRoot();
  if (!fs.existsSync(R.dbPath)) return 0;
  const env = { ...process.env };
  for (const k of GIT_REDIRECTS) delete env[k];
  const git = (...args) => spawnSync('git', ['-C', repo, ...args], { env, encoding: 'utf8', timeout: 30000 });
  const dir = git('rev-parse', '--git-common-dir');
  if (dir.status !== 0) throw new StateDbError('read-failed', `${repo} is not a git checkout`);
  const common = fs.realpathSync(path.resolve(repo, dir.stdout.trim()));
  const ref = git('rev-parse', '-q', '--verify', `refs/heads/${branch}`);
  if (ref.status !== 0 && ref.status !== 1) throw new StateDbError('read-failed', 'the branch was not read');
  const tip = ref.status === 0 ? ref.stdout.trim() : head;
  const inside = tip === head || git('merge-base', '--is-ancestor', tip, head).status === 0;
  // Which branch each checkout here holds now: the row may be a pass behind.
  const list = git('worktree', 'list', '--porcelain', '-z');
  if (list.status !== 0) throw new StateDbError('read-failed', 'the work trees were not read');
  const holds = new Map(list.stdout.split('\0\0').filter(Boolean).map((block) => {
    const lines = block.split('\0').filter(Boolean);
    const at = (k) => lines.find((l) => l.startsWith(`${k} `))?.slice(k.length + 1) ?? '';
    return [at('worktree'), at('branch').replace(/^refs\/heads\//, '')];
  }));
  const once = () => {
    const { rows } = readState(R, false);
    const mine = (r) => r.body.host === os.hostname();
    // The other computer's rows are of the checkout the rows are kept for, not of any other repository here.
    const ours = rows.some((r) => mine(r) && r.body.repo === common);
    const shut = rows.filter((r) => r.type === 'branch' && r.state !== 'gone' && r.body.name === branch
      && (mine(r) ? r.body.repo === common && inside : ours && r.body.head === head));
    const changes = rows.filter((r) => r.state !== 'gone' && shut.some((b) => r === b
      || (r.type === 'worktree' && r.body.host === b.body.host && r.body.repo === b.body.repo
        && ((mine(r) ? holds.get(r.body.path) : undefined) ?? r.body.branch) === branch)))
      .map((r) => ({
        kind: 'row.close', type: r.type, id: r.id, prev: r.event_id, state: 'gone',
        data: filled({ end: 'merged', by: 'merge', head: mine(r) ? tip : head, merged: head, ...(r.type === 'branch' ? { pr } : { branch }) }),
      }));
    return write(R, changes, newest(rows), scan);
  };
  try { return once(); } catch (e) {
    if (e.code !== 'row-conflict') throw e;
    return once(); // the regular pass wrote in between
  }
}

export function list({ type = null, states = null, host = null, ownerless = false } = {}) {
  const R = D.resolveRoot();
  return readState(R, false).rows.filter((r) => (type === null || r.type === type) && (states ? states.includes(r.state) : r.state !== 'gone')
    && (host === null || r.body.host === host) && (!ownerless || (r.type === 'branch' && ['underway', 'built'].includes(r.state) && !r.body.holder)));
}

const UNRECORDED = { built: [JUDGE, 'Review it'], approved: [AGENT, 'Upload it'] };

export function waiting() {
  const R = D.resolveRoot();
  const rows = readState(R, false).rows.filter((r) => r.type === 'branch' && ['underway', 'built', 'approved', 'pr'].includes(r.state));
  const steps = new Map();
  const db = D.openReader(R.dbPath);
  try {
    for (const e of db.prepare("SELECT id, subject, ts, body FROM events WHERE kind='pr.go_step' ORDER BY id").all()) {
      const b = JSON.parse(e.body);
      steps.set(b.number, [...(steps.get(b.number) ?? []), { id: e.id, ticket: e.subject, step: b.step, head: b.head_sha, at: e.ts }]);
    }
  } finally { db.close(); }
  const due = (r) => {
    const pr = Number(r.body.pr || 0), open = r.state === 'pr' || pr > 0;
    const mine = (s) => !r.body.ticket || s.ticket === r.body.ticket;
    const own = pr ? steps.get(pr) ?? [] : [];
    const landed = !pr && [...steps].some(([n, list]) => n && list.some((s) => mine(s) && s.head === r.body.head && !wordsOf(s.step).next));
    const early = (steps.get(0) ?? []).filter(mine);
    const here = [...early, ...own].filter((s) => s.head === r.body.head).sort((a, b) => a.id - b.id);
    if (landed || here.some((s) => !wordsOf(s.step).next)) return null;
    const last = furthest(here);
    if (last) return [...wordsOf(last.step).next, last.at];
    const older = own.filter((s) => wordsOf(s.step).next).at(-1);
    if (older) return [...wordsOf(furthest(own.filter((s) => s.head === older.head && wordsOf(s.step).next)).step).again, Date.parse(older.at) > Date.parse(r.body.at) ? older.at : r.body.at];
    return [...((!open && UNRECORDED[r.state]) || [AGENT, 'not known']), r.body.at];
  };
  return rows.flatMap((r) => {
    const next = due(r);
    if (!next) return [];
    const [desk, wait, since] = next;
    return [{ wait, who: desk === AGENT ? r.body.holder ?? '' : desk, since: since ?? '', name: r.body.name, ticket: r.body.ticket ?? '', head: r.body.head, host: r.body.host }];
  }).sort((a, b) => Number(a.who !== '') - Number(b.who !== '') || Date.parse(a.since) - Date.parse(b.since));
}

const USAGE = [
  'tree-rows sync [--repo DIR] [--ssh HOST [--ssh-repo DIR]] [--kept]   one pass, writes only differences; --kept does nothing before the first fill',
  'tree-rows merged --branch NAME --head SHA [--pr N] [--repo DIR]   for the merge step: close the rows of a branch just merged at SHA',
  'tree-rows waits [--json]   every unmerged branch: what it waits for, who, since when; ownerless first, then oldest',
  'tree-rows fill SEED [same options]   the first pass; SEED lines: name, head, state, why, proof, waits, pr (tab separated)',
  'tree-rows list [--type branch|worktree] [--state a,b] [--host H] [--ownerless] [--json]',
  '--ssh-repo is relative to the home folder there; the default is the place of --repo under the home folder here',
].join('\n');

export function main(argv) {
  const [verb, ...rest] = argv;
  const flags = {}, pos = [];
  const valued = verb === 'list' ? ['type', 'state', 'host'] : verb === 'waits' ? [] : verb === 'merged' ? ['repo', 'branch', 'head', 'pr'] : ['repo', 'ssh', 'ssh-repo'];
  const bare = verb === 'list' ? ['ownerless', 'json'] : verb === 'waits' ? ['json'] : verb === 'sync' ? ['kept'] : [];
  for (let i = 0; i < rest.length; i++) {
    const name = rest[i].startsWith('--') ? rest[i].slice(2) : null;
    if (name === null) pos.push(rest[i]);
    else if (bare.includes(name)) flags[name] = true;
    else if (valued.includes(name) && rest[i + 1] !== undefined) flags[name] = rest[++i];
    else throw new StateDbError('usage', USAGE);
  }
  if (!['sync', 'fill', 'list', 'waits', 'merged'].includes(verb) || pos.length !== (verb === 'fill' ? 1 : 0) || (flags.type && !TYPES.includes(flags.type))) throw new StateDbError('usage', USAGE);
  if (verb === 'merged') {
    const n = closeMerged({ repo: path.resolve(flags.repo ?? '.'), branch: flags.branch, head: flags.head, pr: flags.pr });
    process.stdout.write(`tree-rows: ${n} rows closed\n`);
    return 0;
  }
  if (verb === 'waits') {
    const due = waiting();
    if (flags.json) process.stdout.write(`${JSON.stringify(due)}\n`);
    else for (const w of due) process.stdout.write(`${[w.wait, w.who || 'NOBODY', w.since, w.name, w.ticket, w.head.slice(0, 12), w.host].map((v) => v.replace(/[\t\r\n]/g, ' ')).join('\t')}\n`);
    return 0;
  }
  if (verb === 'list') {
    const rows = list({ type: flags.type ?? (flags.ownerless ? 'branch' : null), states: flags.state?.split(','), host: flags.host, ownerless: flags.ownerless });
    if (flags.json) process.stdout.write(`${JSON.stringify(rows)}\n`);
    else for (const r of rows) process.stdout.write(`${[r.body.host, r.type, r.body.name ?? r.body.path, r.state, r.body.head ?? '', r.body.ticket ?? '', r.body.holder ?? r.body.made_by ?? '', r.body.at ?? '', r.body.why ?? ''].map((v) => v.replace(/[\t\r\n]/g, ' ')).join('\t')}\n`);
    return 0;
  }
  const t0 = performance.now();
  const r = sync({ repo: path.resolve(flags.repo ?? '.'), ssh: flags.ssh, sshRepo: flags['ssh-repo'], seed: verb === 'fill' ? readSeed(pos[0]) : null, kept: flags.kept === true });
  for (const line of r.failed) process.stderr.write(`tree-rows: ${line}; its rows stay\n`);
  for (const line of r.leftOut) process.stderr.write(`tree-rows: left out, the secret scan flags it: ${line}\n`);
  process.stdout.write(`tree-rows: ${r.events} events in ${Math.round(performance.now() - t0)} ms\n`);
  return r.failed.length ? 1 : 0;
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try { process.exitCode = main(process.argv.slice(2)); } catch (e) {
    if (!(e instanceof StateDbError)) throw e;
    process.stderr.write(`tree-rows: ${e.message}\n`);
    process.exitCode = e.exitCode;
  }
}
