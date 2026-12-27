import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const OPTIONS = { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 32 * 1024 * 1024, timeout: 30000 };
const HEX = /^[0-9a-f]{40}$/;

function pullRequests(cache, origin) {
  const [header, scope, ...rows] = fs.readFileSync(cache, 'utf8').trimEnd().split('\n');
  const repo = header.slice(6), trailer = rows.pop();
  const remote = origin.trim().replace(/^(?:https?:\/\/github\.com\/|(?:ssh:\/\/)?git@github\.com[:/])/, '').replace(/\.git$/, '');
  if (!header.startsWith('# nwo=') || repo.toLowerCase() !== remote.toLowerCase() ||
      scope !== '# scope=all' || trailer !== '# complete rows=' + rows.length) throw new Error('incomplete or foreign PR cache');
  const open = new Set(), known = new Set();
  for (const row of rows) {
    const [name, branch, state, head, extra] = row.split('\t');
    if (name !== repo || !branch || !['open', 'merged', 'closed'].includes(state) || !HEX.test(head) || extra !== undefined) throw new Error('bad PR row');
    if (state === 'open') open.add(branch);
    if (state !== 'closed') known.add(head);
  }
  return { open, known };
}

function heldPaths() {
  const lib = fileURLToPath(new URL('../lib/worktree-inuse.sh', import.meta.url));
  const result = execFileSync('bash', ['-c', 'source "$1" || exit 1; _worktree_load_owners; echo "$WORKTREE_OWNERS_STATE"; echo "$WORKTREE_OWNERS"', '_', lib], OPTIONS);
  const [state, ...rows] = result.split('\n');
  if (state !== 'read' && state !== 'absent') throw new Error('T3 ownership unavailable');
  const held = new Set();
  function add(dir) {
    while (dir && dir !== path.dirname(dir)) { held.add(dir); dir = path.dirname(dir); }
  }
  for (const line of rows) if (line.includes('\t')) add(line.slice(line.indexOf('\t') + 1));
  for (const pid of fs.readdirSync('/proc').filter((p) => /^\d+$/.test(p))) {
    try { add(fs.readlinkSync('/proc/' + pid + '/cwd')); } catch (e) {
      if (!['ENOENT', 'EACCES', 'EPERM'].includes(e.code)) throw e;
    }
  }
  return held;
}

function idleTips(listing, main, prs, held) {
  const found = new Map(), cutoff = Date.now() - 86400000;
  for (const entry of listing.split('\0\0').slice(1)) {
    if (!entry) continue;
    const fields = entry.split('\0'), dir = fields[0].slice(9);
    const head = fields.find((s) => s.startsWith('HEAD '))?.slice(5);
    const branch = fields.find((s) => s.startsWith('branch refs/heads/'))?.slice(18);
    if (!HEX.test(head) || main.has(head) || prs.known.has(head) || prs.open.has(branch)) continue;
    if (fields.some((s) => /^(locked|prunable)( |$)/.test(s))) continue;
    try {
      if (held.has(fs.realpathSync(dir))) continue;
      if (Math.max(fs.statSync(dir).mtimeMs, fs.lstatSync(path.join(dir, '.git')).mtimeMs) >= cutoff) continue;
    } catch (e) {
      if (e.code === 'ENOENT') continue;
      throw e;
    }
    found.set(head, branch?.slice(0, 220) || 'detached checkout');
  }
  return found;
}

export function worktreeRows(repo, cache, have) {
  const git = (...args) => execFileSync('git', ['--no-optional-locks', '-C', repo, ...args], OPTIONS);
  const prs = pullRequests(cache, git('remote', 'get-url', 'origin'));
  const main = new Set(git('rev-list', 'refs/remotes/origin/main').trim().split('\n'));
  const tips = idleTips(git('worktree', 'list', '--porcelain', '-z'), main, prs, heldPaths());
  if (tips.size) {
    const times = git('rev-list', '--timestamp', '--no-walk', ...tips.keys());
    for (const line of times.trim().split('\n')) {
      const [seconds, head] = line.split(' ');
      if (Number(seconds) * 1000 >= Date.now() - 86400000) tips.delete(head);
    }
  }
  const rows = [], prior = have.filter((r) => r.body.audit === 'worktrees');
  const keys = new Set(prior.map((r) => r.body.key));
  for (const [key, branch] of tips) {
    if (keys.has(key)) continue;
    keys.add(key);
    rows.push({ src: 'piece:worktrees#' + key, type: 'piece', state: 'open',
      data: { audit: 'worktrees', key, text: 'Check unmerged work on ' + branch, worth: '' } });
  }
  for (const key of keys) {
    if (!main.has(key)) continue;
    rows.push({ src: 'landed:worktrees#' + key, type: 'work', state: 'done',
      data: { text: 'Worktree tip reached main', pieces: ['worktrees#' + key], end: 'done', proof: 'commit ' + key } });
  }
  if (keys.size) rows.push({ src: 'list:audit:worktrees', type: 'list', state: 'open',
    data: { text: 'audit:worktrees', count: String(keys.size), written: fs.statSync(cache).mtime.toISOString() } });
  return rows;
}
