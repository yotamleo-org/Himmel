#!/usr/bin/env node
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, setPriority } from 'node:os';
import { basename, dirname, join, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { chainLogPaths, eachRunLogLineSync } from './worker-digest/chain-incidents.mjs';
import { eachLine, findTranscripts } from './worker-digest/tool-health.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const DIFF = join(HERE, 'guard-corpus', 'diff');
const SCANNER = join(HERE, '..', 'evidence', 'secret-scan.mjs');
const GUARD = /^[A-Za-z0-9_][A-Za-z0-9_.-]*\.sh$/;
const FLAG_SECRET = /(?:^|\s)(?:-u|--user)[\s=]*\$?(?:"[^"]*"|'[^']*'|\\[\s\S]|[^\s"':\\])*(?:"[^"]*:|'[^']*:|:)|--(?:password|passwd|token|api-key)[\s=]+["']?[^\s"'-]/;
const SCAN_BATCH = 2000;
const USAGE = `usage:
  guard-replay.mjs build [--repo DIR] [--out DIR] [--days N] [--allowed N] [--claude-dir DIR] [--log FILE]... [--now ISO]
  guard-replay.mjs run   [--repo DIR] [--out DIR] [--base REF] [--head REF] [--guard NAME.sh]... [--limit N] [--jobs N]
  guard-replay.mjs shapes [--repo DIR] [--out DIR]
  guard-replay.mjs weekly [--repo DIR] [--log FILE]... [--now ISO] [--ceilings FILE]
exit: 0 clean, 1 a guard got looser, 2 setup or usage error, 3 nothing to read or an inconclusive replay`;

class Usage extends Error {}

function parseArgs(argv) {
  const [command, ...rest] = argv;
  const known = { build: ['repo', 'out', 'days', 'allowed', 'claude-dir', 'log', 'now'], run: ['repo', 'out', 'base', 'head', 'guard', 'limit', 'jobs'], shapes: ['repo', 'out'], weekly: ['repo', 'log', 'now', 'ceilings'] };
  if (!Object.hasOwn(known, command ?? '')) throw new Usage(USAGE);
  const opt = { command, log: [], guard: [] };
  for (let i = 0; i < rest.length; i += 2) {
    const name = rest[i].replace(/^--/, ''), value = rest[i + 1];
    if (!rest[i].startsWith('--') || !known[command].includes(name)) throw new Usage(`unknown argument: ${rest[i]}`);
    if (value === undefined) throw new Usage(`${rest[i]} needs a value`);
    if (Array.isArray(opt[name])) opt[name].push(value); else opt[name] = value;
  }
  for (const name of ['days', 'allowed', 'limit', 'jobs']) {
    if (opt[name] === undefined) continue;
    if (!/^[1-9][0-9]*$/.test(opt[name])) throw new Usage(`--${name} must be a positive integer`);
    opt[name] = Number(opt[name]);
  }
  return opt;
}

const git = (repo, ...args) => execFileSync('git', ['-C', repo, ...args], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });

const inside = (path, root) => path === root || path.startsWith(root + sep);

function realTarget(path) {
  let at = resolve(path);
  const tail = [];
  while (!existsSync(at)) { tail.unshift(at.slice(dirname(at).length + 1)); at = dirname(at); }
  return join(realpathSync(at), ...tail);
}

function repoRoots(repo) {
  return git(repo, 'worktree', 'list', '--porcelain').split('\n').filter((l) => l.startsWith('worktree ')).map((l) => l.slice(9));
}

const callHash = (id) => createHash('sha256').update(id).digest('hex');
const byHash = (a, b) => (a[1].hash < b[1].hash ? -1 : 1);

function readCalls(files, { firstDay, lastDay, allowedCap, expand = false }) {
  const denied = new Map(), allowed = new Map(), blocked = new Set();
  let readable = 0;
  const prune = (cap) => {
    const keep = [...allowed].sort(byHash).slice(0, cap);
    allowed.clear();
    for (const [id, call] of keep) allowed.set(id, call);
  };
  const take = (line) => {
    const day = /^\{"ts":"(\d{4}-\d\d-\d\d)/.exec(line)?.[1];
    if (!day || day < firstDay || day > lastDay) return;
    let row; try { row = JSON.parse(line); } catch { return; }
    if (row.origin !== 'production' || row.event !== 'PreToolUse' || typeof row.callId !== 'string' || typeof row.session !== 'string' || !Array.isArray(row.members)) return;
    const denials = row.members.filter((m) => m?.outcome === 'deny');
    const members = denials.filter((m) => GUARD.test(m.member ?? '')).map((m) => m.member);
    if (members.length) {
      const call = denied.get(row.callId) ?? { session: row.session, members: new Set() };
      for (const m of members) call.members.add(m);
      denied.set(row.callId, call);
      return;
    }
    if (denials.length) { blocked.add(row.callId); return; }
    if (!row.members.some((m) => m?.outcome === 'allow')) return;
    allowed.set(row.callId, { session: row.session, hash: callHash(row.callId) });
    if (allowed.size > allowedCap * 16) prune(allowedCap * 8);
  };
  if (expand) {
    readable = eachRunLogLineSync(files, { firstDay, lastDay }, take, { strict: true }).readable;
  } else {
    for (const file of files) {
      try { eachLine(file, take); readable++; } catch (e) { if (e?.code !== 'ENOENT') throw e; }
    }
  }
  for (const id of [...denied.keys(), ...blocked]) allowed.delete(id);
  prune(allowedCap * 2);
  return { denied, allowed, readable };
}

function readInputs(sessions, wanted, claudeDir) {
  const found = new Map();
  for (const files of findTranscripts([...sessions], claudeDir).values()) {
    for (const file of files) {
      eachLine(file, (line) => {
        if (!line.includes('"tool_use"')) return;
        let entry; try { entry = JSON.parse(line); } catch { return; }
        if (!Array.isArray(entry?.message?.content)) return;
        for (const block of entry.message.content) {
          if (block?.type !== 'tool_use' || !wanted.has(block.id) || !block.input || typeof block.input !== 'object') continue;
          found.set(block.id, { tool: block.name, input: block.input, cwd: typeof entry.cwd === 'string' ? entry.cwd : '' });
        }
      });
    }
  }
  return found;
}

function stringsOf(value, out = []) {
  if (typeof value === 'string') out.push(value);
  else if (value && typeof value === 'object') for (const v of Object.values(value)) stringsOf(v, out);
  return out;
}

const textsOf = (call) => [...stringsOf(call.input), call.cwd];

export function secretIds(calls) {
  const bad = new Set(), ids = [...calls.keys()];
  for (let at = 0; at < ids.length; at += SCAN_BATCH) {
    const owner = [], lines = [];
    for (const id of ids.slice(at, at + SCAN_BATCH)) {
      for (const text of textsOf(calls.get(id))) {
        if (FLAG_SECRET.test(text)) bad.add(id);
        for (const line of text.replaceAll('\0', ' ').split('\n')) { lines.push(line); owner.push(id); }
      }
    }
    const scan = spawnSync('sh', ['-c', 'cat | "$0" "$1" --no-entropy --only-view 1 /dev/stdin', process.execPath, SCANNER], { input: lines.join('\n'), encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 });
    if (scan.status !== 0 && scan.status !== 1) throw new Error(`the secret scan failed (exit ${scan.status}); no corpus written`);
    const hits = scan.stdout.split('\n').filter(Boolean);
    if (scan.status === 1 && !hits.length) throw new Error('the secret scan named no row; no corpus written');
    for (const hit of hits) {
      const id = owner[Number(/:(\d+)$/.exec(hit)?.[1]) - 1];
      if (id === undefined) throw new Error('the secret scan answered outside the rows; no corpus written');
      bad.add(id);
    }
  }
  return bad;
}

export function gitleaksIds(calls) {
  const texts = [...calls].flatMap(([, call]) => textsOf(call));
  const scan = spawnSync('gitleaks', ['stdin', '--no-banner', '--log-level', 'error', '--report-format', 'json', '--report-path', '-', '--exit-code', '7'],
    { cwd: sep, input: texts.join('\n'), encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 });
  if (scan.error?.code === 'ENOENT') return null;
  if (scan.status !== 0 && scan.status !== 7) throw new Error(`gitleaks failed (exit ${scan.status}); no corpus written`);
  const values = [...new Set(JSON.parse(scan.stdout || '[]').map((f) => f.Secret))];
  if (scan.status === 7 && !(values.length && values.every(Boolean))) throw new Error('gitleaks named no value; no corpus written');
  return new Set([...calls].filter(([, call]) => textsOf(call).some((s) => values.some((v) => s.includes(v)))).map(([id]) => id));
}

const escapeRe = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

function mapStrings(value, fn) {
  if (typeof value === 'string') return fn(value);
  if (Array.isArray(value)) return value.map((v) => mapStrings(v, fn));
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, mapStrings(v, fn)]));
  return value;
}

function checkoutOf(cwd, roots, home) {
  const [primary, ...others] = roots;
  const removed = [new RegExp(`^${escapeRe(primary)}/\\.claude/worktrees/[^/]+`), new RegExp(`^${escapeRe(home)}/\\.t3/worktrees/[^/]+/[^/]+`)];
  const worktree = others.filter((r) => inside(cwd, r)).sort((a, b) => b.length - a.length)[0]
    ?? removed.map((re) => re.exec(cwd)?.[0]).find(Boolean);
  const root = worktree ?? primary;
  return { primary, worktree, root, known: inside(cwd, root) };
}

export function toRow(call, roots, home, expect) {
  const { primary, worktree, root, known } = checkoutOf(call.cwd, roots, home);
  const swap = (text, root, token) => text.replace(new RegExp(`${escapeRe(root)}(?![A-Za-z0-9_.-])`, 'g'), token);
  const input = mapStrings(call.input, (s) => swap(worktree ? swap(s, worktree, '@WORKTREE@') : s, primary, '@PRIMARY@'));
  const subdir = known ? call.cwd.slice(root.length + 1) : '';
  return { tool_name: call.tool, tool_input: input, cwd: worktree ? 'worktree' : 'primary', ...(subdir && { subdir }), expect, family: expect === 'deny' ? 'refused' : 'allowed', transform: 'real' };
}

const writePrivate = (path, text) => writeFileSync(path, text, { mode: 0o600, flag: 'wx' });
const jsonl = (rows) => rows.map((r) => `${JSON.stringify(r)}\n`).join('');
const readJson = (path) => { try { return JSON.parse(readFileSync(path, 'utf8')); } catch (e) { if (e?.code === 'ENOENT') return null; throw e; } };

function holdsDotGit(path) {
  for (let at = path; ; at = dirname(at)) {
    if (lstatSync(join(at, '.git'), { throwIfNoEntry: false })) return true;
    if (at === dirname(at)) return false;
  }
}

function places(opt, env) {
  const home = env.HOME || homedir();
  const repo = opt.repo ?? env.HIMMEL_REPO ?? process.cwd();
  const roots = repoRoots(repo);
  const out = realTarget(opt.out ?? join(home, '.himmel', 'state', 'guard-replay'));
  let existing = out;
  while (!existsSync(existing)) existing = dirname(existing);
  const tracked = spawnSync('git', ['-C', existing, 'rev-parse', '--git-dir'], { stdio: 'ignore' }).status === 0;
  if (tracked || holdsDotGit(out) || roots.some((r) => inside(out, r))) throw new Usage('--out is inside a checkout; the corpus holds real commands and never enters a repository');
  return { home, repo, roots, out };
}

function build(opt, env) {
  const { home, roots, out } = places(opt, env);
  const now = opt.now ? Date.parse(opt.now) : Date.now();
  if (Number.isNaN(now)) throw new Usage('--now must be an ISO timestamp');
  const days = opt.days ?? 21, allowedCap = opt.allowed ?? 300;
  const window = { firstDay: new Date(now - (days - 1) * 86400000).toISOString().slice(0, 10), lastDay: new Date(now).toISOString().slice(0, 10) };
  const logs = opt.log.length ? opt.log : chainLogPaths(env, roots[0]).run;
  const { denied, allowed, readable } = readCalls(logs, { ...window, allowedCap, expand: !opt.log.length });
  if (!readable) { console.log('no hook run log was readable; no corpus written'); return 3; }

  const claudeDir = opt['claude-dir'] ?? env.CLAUDE_CONFIG_DIR ?? join(home, '.claude');
  const wanted = new Map([...denied, ...allowed]);
  const calls = readInputs(new Set([...wanted.values()].map((c) => c.session)), wanted, claudeDir);
  const secret = secretIds(calls), leaks = gitleaksIds(calls);
  for (const id of leaks ?? []) secret.add(id);

  const guards = new Map(), clean = [], seen = new Set();
  let outside = 0;
  const add = (list, key, row, cwd) => {
    const mark = `${key}\0${row.cwd}\0${row.subdir ?? ''}\0${row.tool_name}\0${JSON.stringify(row.tool_input)}`;
    if (seen.has(mark)) return;
    seen.add(mark);
    list.push(row);
    if (!checkoutOf(cwd, roots, home).known) outside++;
  };
  for (const [id, call] of denied) {
    if (!calls.has(id) || secret.has(id)) continue;
    const row = toRow(calls.get(id), roots, home, 'deny');
    for (const member of call.members) {
      if (!guards.has(member)) guards.set(member, []);
      add(guards.get(member), member, row, calls.get(id).cwd);
    }
  }
  for (const [id] of [...allowed].sort(byHash)) {
    if (clean.length >= allowedCap) break;
    if (calls.has(id) && !secret.has(id)) add(clean, 'allowed', toRow(calls.get(id), roots, home, 'allow'), calls.get(id).cwd);
  }

  mkdirSync(dirname(out), { recursive: true, mode: 0o700 });
  try { mkdirSync(out, { mode: 0o700 }); } catch (e) { if (e?.code !== 'EEXIST') throw e; throw new Usage(`${out} already exists; build writes only a new folder, so remove it or name another with --out`); }
  for (const [name, rows] of guards) writePrivate(join(out, `${name}.jsonl`), jsonl(rows));
  writePrivate(join(out, 'allowed.jsonl'), jsonl(clean));
  const count = (map, test) => [...map.keys()].filter(test).length;
  const summary = {
    ...window,
    secret_rules: leaks ? ['secret-scan', 'gitleaks'] : ['secret-scan'],
    refused_calls: denied.size,
    refused_without_transcript: count(denied, (id) => !calls.has(id)),
    refused_left_out_secret: count(denied, (id) => secret.has(id)),
    allowed_sample: clean.length,
    allowed_left_out_secret: count(allowed, (id) => secret.has(id)),
    rows_outside_checkouts: outside,
    guards: Object.fromEntries([...guards].map(([name, rows]) => [name, rows.length]).sort((a, b) => b[1] - a[1])),
  };
  writePrivate(join(out, 'summary.json'), `${JSON.stringify(summary, null, 2)}\n`);
  console.log(`guard-replay corpus ${window.firstDay} to ${window.lastDay} in ${out}`);
  console.log(`refused calls ${summary.refused_calls}: without transcript ${summary.refused_without_transcript}, left out for secrets ${summary.refused_left_out_secret}`);
  console.log(`allowed sample ${summary.allowed_sample}: left out for secrets ${summary.allowed_left_out_secret}`);
  console.log(`rows from outside the known checkouts (replayed from the primary root): ${outside}`);
  console.log(`secret rules: ${summary.secret_rules.join(', ')}`);
  for (const [name, n] of Object.entries(summary.guards)) console.log(`  ${name}\t${n}`);
  return 0;
}

const CEILINGS = join(HERE, 'guard-ceilings.tsv');

function weekly(opt, env) {
  const repo = opt.repo ?? env.HIMMEL_REPO ?? process.cwd();
  const now = opt.now ? Date.parse(opt.now) : Date.now();
  if (Number.isNaN(now)) throw new Usage('--now must be an ISO timestamp');
  const since = now - 7 * 86400000;
  const firstDay = new Date(since).toISOString().slice(0, 10), lastDay = new Date(now).toISOString().slice(0, 10);
  const ceilings = new Map(readFileSync(opt.ceilings ?? CEILINGS, 'utf8').split('\n').slice(1).filter(Boolean).map((line) => {
    const [guard, owner, ceiling] = line.split('\t');
    if (!owner || !ceiling?.trim() || !(Number(ceiling) >= 0)) throw new Usage('a ceiling row needs guard, owner and a number, split by tabs');
    return [guard, { owner, ceiling: Number(ceiling) }];
  }));
  if (!ceilings.has('*')) throw new Usage('the ceiling file needs a "*" row');

  const counts = new Map();
  let readable = 0;
  const take = (line) => {
    const at = Date.parse(/^\{"ts":"([^"]+)"/.exec(line)?.[1]);
    if (!(at > since && at <= now)) return;
    let row; try { row = JSON.parse(line); } catch { return; }
    if (row.origin !== 'production' || row.event !== 'PreToolUse' || !Array.isArray(row.members)) return;
    for (const m of row.members) {
      if (!GUARD.test(m?.member ?? '') || m.outcome === 'skip') continue;
      const c = counts.get(m.member) ?? { runs: 0, refusals: 0 };
      c.runs++;
      if (m.outcome === 'deny') c.refusals++;
      counts.set(m.member, c);
    }
  };
  if (opt.log.length) {
    for (const file of opt.log) {
      try { eachLine(file, take); readable++; } catch (e) { if (e?.code !== 'ENOENT') throw e; }
    }
  } else {
    readable = eachRunLogLineSync(chainLogPaths(env, repoRoots(repo)[0]).run, { firstDay, lastDay }, take, { strict: true }).readable;
  }
  if (!readable) { console.log('no hook run log was readable; nothing to report'); return 3; }

  console.log(`guard refusals ${firstDay} to ${lastDay}`);
  console.log('guard\trefusals\truns\tper 1000\tceiling\towner\t');
  let over = 0;
  for (const [guard, c] of [...counts].sort((a, b) => b[1].refusals - a[1].refusals)) {
    const { owner, ceiling } = ceilings.get(guard) ?? ceilings.get('*');
    const rate = (c.refusals * 1000) / c.runs;
    if (rate > ceiling) over++;
    console.log(`${guard}\t${c.refusals}\t${c.runs}\t${rate.toFixed(1)}\t${ceiling}\t${owner}\t${rate > ceiling ? 'OVER' : ''}`);
  }
  if (over) console.log(`warning: ${over} guards are over their ceiling`);
  return 0;
}

const VERDICT_LINES = [
  /^guard-corpus diff: \d+ rows$/,
  /^ {2}not replayable: \d+$/,
  /^ {2}(?:base-deny\/head-allow \(REGRESSION\)|newly-denied|rc not in \{0,2\}|TIMEOUT RISK \(>= [\d.]+s\)): \d+$/,
  /^ {2}(?:deny|allow)-expected rows: \d+ \([a-z :;\d]+\)$/,
  /^ {4}(?:REGRESSION|NEWLY-DENIED|DENY-MISSED|OVER-DENY|TIMEOUT-RISK|ODD-RC) idx=\d+(?: (?:family|transform|base|head|rb|rh|tb|th)=[A-Za-z0-9.]+)*/,
  /^VACUOUS: \d+ deny-expected row\(s\)/,
];

const readRows = (path) => (existsSync(path) ? readFileSync(path, 'utf8').split('\n').filter(Boolean) : []);

const TOOLS = ['Bash', 'Edit', 'Write', 'MultiEdit', 'NotebookEdit', 'Read'];
const SHAPES = {
  'multi-line': /\n/,
  heredoc: /<<-?\s*["']?[A-Za-z_]/,
  pipe: /(?<!\|)\|(?!\|)/,
  chain: /&&|\|\||;/,
  redirect: /(?<![<>=-])>|(?<!<)<(?![<(])/,
  variable: /\$\{?[A-Za-z_]/,
  substitution: /\$\(|`/,
  loop: /\b(?:for|while|until)\b[\s\S]*\bdo\b/,
  'cd-first': /^\s*cd\s/,
  glob: /[*?]|\[[^\]\s]+\]/,
  quoted: /["']/,
  'env-prefix': /^\s*[A-Za-z_][A-Za-z0-9_]*=\S*\s+\S/,
  'inline-code': /\b(?:bash|sh|zsh|python3?|node|perl|ruby)\s+-[a-z]*[ce]\b/,
  git: /\bgit\s/,
  'over-2000-chars': /[\s\S]{2001}/,
  'names-primary': /@PRIMARY@/,
  'names-worktree': /@WORKTREE@/,
};

export function shapesOf(row) {
  const bash = row.tool_name === 'Bash';
  const text = bash ? String(row.tool_input.command ?? '') : stringsOf(row.tool_input).join('\n');
  const names = bash ? Object.keys(SHAPES) : ['multi-line', 'over-2000-chars', 'names-primary', 'names-worktree'];
  return [`tool:${TOOLS.includes(row.tool_name) ? row.tool_name : 'other'}`, `cwd:${row.cwd === 'worktree' ? 'worktree' : 'primary'}`, ...(row.subdir ? ['cwd:subdirectory'] : []), ...names.filter((n) => SHAPES[n].test(text))];
}

function shapes(opt, env) {
  const { out } = places(opt, env);
  const summary = readJson(join(out, 'summary.json'));
  if (!summary) throw new Usage('no corpus here; run "guard-replay.mjs build" first');
  for (const name of ['allowed', ...Object.keys(summary.guards).filter((n) => GUARD.test(n))]) {
    const rows = readRows(join(out, `${name}.jsonl`)), counts = new Map();
    for (const line of rows) for (const shape of shapesOf(JSON.parse(line))) counts.set(shape, (counts.get(shape) ?? 0) + 1);
    console.log(`${name}: ${rows.length} rows`);
    for (const [shape, n] of [...counts].sort((a, b) => b[1] - a[1])) console.log(`  ${shape}\t${n}`);
  }
  return 0;
}

function run(opt, env) {
  const { repo, out } = places(opt, env);
  const summary = readJson(join(out, 'summary.json'));
  if (!summary) throw new Usage('no corpus here; run "guard-replay.mjs build" first');
  const commit = (ref) => git(repo, 'rev-parse', '--verify', `${ref}^{commit}`).trim();
  const head = commit(opt.head ?? 'HEAD');
  const base = git(repo, 'merge-base', commit(opt.base ?? 'origin/main'), head).trim();
  const changed = git(repo, 'diff', '--name-only', '--no-renames', base, head).split('\n').filter(Boolean);
  const isGuard = (name) => GUARD.test(name) && !name.startsWith('test-');
  let guards = opt.guard;
  if (!guards.length) {
    const isHook = (p) => dirname(p) === 'scripts/hooks' && isGuard(basename(p));
    const shared = (p) => (/^scripts\/(?:hooks|lib|guardrails)\//.test(p) || dirname(p) === 'scripts') && !isHook(p) && !/(?:^|\/)test-|\.test\./.test(p);
    guards = changed.filter(isHook).map((p) => basename(p));
    if (changed.some(shared)) guards = [...new Set([...guards, ...Object.keys(summary.guards)])];
  }
  if (!guards.every(isGuard)) throw new Usage('--guard takes a hook file name such as block-git-stash.sh');
  if (!guards.length) { console.log('no guard changed; nothing to replay'); return 0; }

  const lots = mkdtempSync(join(out, 'lots-'));
  process.on('exit', () => rmSync(lots, { recursive: true, force: true }));
  try { setPriority(19); } catch { console.log('could not lower the priority'); }
  const codes = new Set();
  for (const name of guards) {
    const path = `scripts/hooks/${name}`;
    if ([base, head].some((sha) => spawnSync('git', ['-C', repo, 'cat-file', '-e', `${sha}:${path}`]).status !== 0)) {
      console.log(`${name}: not present at both commits; not replayed`);
      codes.add(3);
      continue;
    }
    const refused = readRows(join(out, `${name}.jsonl`));
    if (!refused.length) {
      console.log(`${name}: no refused rows: a loosened guard would not show`);
      codes.add(3);
    }
    const rows = [...refused, ...readRows(join(out, 'allowed.jsonl'))].slice(0, opt.limit);
    if (!rows.length) { console.log(`${name}: no rows`); codes.add(3); continue; }
    const lot = join(lots, `${name}.jsonl`);
    writePrivate(lot, `${rows.join('\n')}\n`);
    console.log(`== ${name}: ${rows.length} rows`);
    const r = spawnSync('python3', [DIFF, '--base', `sha:${base}:${path}`, '--head', `sha:${head}:${path}`, '--corpus', lot, '--repo', repo, '--jobs', String(opt.jobs ?? 2), '--timeout-run', '60'],
      { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
    for (const line of (r.stdout ?? '').split('\n')) {
      const verdict = VERDICT_LINES.map((re) => re.exec(line)?.[0]).find(Boolean);
      if (verdict) console.log(verdict);
    }
    for (const line of (r.stderr ?? '').split('\n')) if (/^guard-corpus diff: (?:setup|run) error|^guard-corpus diff: cannot/.test(line)) console.log(line);
    console.log(`${name}: exit ${r.status}`);
    codes.add(r.status);
  }
  if (codes.has(1)) return 1;
  if ([...codes].some((c) => c !== 0 && c !== 3 && c !== 4)) return 2;
  return codes.has(3) || codes.has(4) ? 3 : 0;
}

export function main(argv, env = process.env) {
  try {
    const opt = parseArgs(argv);
    return { build, run, shapes, weekly }[opt.command](opt, env);
  } catch (e) {
    console.error(`guard-replay: ${e instanceof Usage ? e.message : e instanceof SyntaxError ? 'a file holds text that is not JSON' : String(e.message).split('\n')[0]}`);
    return 2;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) process.exitCode = main(process.argv.slice(2));
