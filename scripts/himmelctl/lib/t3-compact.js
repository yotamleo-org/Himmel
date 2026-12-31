'use strict';

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const readline = require('readline');
const { spawnSync } = require('child_process');
const { pathToFileURL } = require('url');
const { shellQuote } = require('./helpers.js');
const { resolveBash } = require('../../hooks/run-hook-with-bash.js');

const UNITS = ['himmel-ui.service', 'himmel-mcp-measurements.service', 'himmel-telemetry-ingest.timer', 'himmel-telemetry-ingest.service'];
const SIDECARS = ['-wal', '-shm'];
const U4 = 'needs t3 thread list --include-subagents --all-projects and t3 thread delete';
const REPO = path.resolve(__dirname, '..', '..', '..');
const FIELDS = ['threadId', 'parentThreadId', 'relationshipToParent', 'settled', 'settledAt', 'updatedAt', 'openPullRequestCount', 'pendingBackgroundTasks', 'status'];
const KEEP_MS = 180 * 24 * 3600 * 1000;
const PLAN_MS = 3600 * 1000;
const APPLY_CAP = 50;
const PR_LIMIT = 1000;
const RESIDUAL = 'a side chat that is not a listed thread is not visible to the CLI; merged or closed PR bodies, vault documents and Jira comments are not searched; an open PR in a repository that is not a remote of the thread worktree is seen only if it involves you (GitHub search can lag) or T3 links it to the thread; a delete cannot be undone, and a change between the last re-read and the delete is not fenced';

function fileId(file) {
  const s = fs.statSync(file, { bigint: true, throwIfNoEntry: false });
  return s && `${s.dev}:${s.ino}`;
}

function probeProblems(procRoot, uid, db) {
  const files = [db, ...SIDECARS.map((s) => db + s)];
  const dir = fs.realpathSync(path.dirname(db));
  const names = new Set(files.map((f) => path.join(dir, path.basename(f))));
  const ids = new Set(files.map(fileId).filter(Boolean));
  const named = (p) => names.has(p.replace(/ \(deleted\)$/, ''));
  const blind = new Map();
  const comms = new Map();
  const procRead = (what, fn, pid) => {
    try {
      return fn();
    } catch (e) {
      if (e.code !== 'ENOENT' && e.code !== 'ESRCH' && !blind.has(pid)) blind.set(pid, `cannot read ${what} (${e.code || e.message}${comms.has(pid) ? `, ${comms.get(pid)}` : ''})`);
      return null;
    }
  };
  let pids;
  try {
    pids = fs.readdirSync(procRoot).filter((n) => /^\d+$/.test(n));
  } catch (e) {
    return [`cannot read ${procRoot} (${e.code || e.message})`];
  }
  const open = pids.filter((pid) => {
    const at = path.join(procRoot, pid);
    const status = procRead(`${at}/status`, () => fs.readFileSync(`${at}/status`, 'utf8'), pid);
    if (status === null) return false;
    const uids = /^Uid:(.*)$/m.exec(status);
    if (!uids) {
      blind.set(pid, `cannot read the uid in ${at}/status`);
      return false;
    }
    if (!uids[1].trim().split(/\s+/).map(Number).includes(uid)) return false;
    const comm = /^Name:\s*(.*)$/m.exec(status);
    if (comm) comms.set(pid, comm[1]);
    const fds = procRead(`${at}/fd`, () => fs.readdirSync(`${at}/fd`), pid) || [];
    const held = fds.some((n) => procRead(`${at}/fd/${n}`, () => named(fs.readlinkSync(`${at}/fd/${n}`)) || ids.has(fileId(`${at}/fd/${n}`)), pid));
    const maps = procRead(`${at}/maps`, () => fs.readFileSync(`${at}/maps`, 'utf8'), pid) || '';
    return held || maps.split('\n').some((line) => line.includes('/') && named(line.slice(line.indexOf('/'))));
  });
  return [...(open.length ? [`the database is open in pid ${open.join(', ')}`] : []), ...blind.values()];
}

function confirmFix() {
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
    let answered = false;
    rl.on('close', () => { if (!answered) resolve(false); });
    rl.question('Apply these repairs with --fix? [y/N] ', (answer) => {
      answered = true;
      rl.close();
      resolve(/^y(es)?$/i.test(answer.trim()));
    });
  });
}

function restoreCommands(backup, db, hadWal) {
  const copy = (suffix) => `  cp -p ${shellQuote(path.join(backup, path.basename(db) + suffix))} ${shellQuote(db + suffix)}`;
  return [
    'RESTORE (quit T3 first; Himmel restored nothing and restarted nothing):',
    copy(''),
    hadWal ? copy('-wal') : `  rm -f ${shellQuote(`${db}-wal`)}`,
    `  rm -f ${shellQuote(`${db}-shm`)}`,
    `  sqlite3 -readonly ${shellQuote(db)} 'PRAGMA quick_check;'`,
  ].reduce((text, line, i) => `${text}${i > 1 ? ' &&' : ''}\n${line}`);
}

function fingerprint(db) {
  return ['', '-wal'].map((suffix) => {
    const s = fs.statSync(db + suffix, { bigint: true, throwIfNoEntry: false });
    return s && !(suffix === '-wal' && s.size === 0n) ? `${s.size}:${s.mtimeNs}` : 'none';
  }).join();
}

async function vacuum(deps) {
  const env = deps.env || process.env;
  const say = deps.out || console.log;
  const procRoot = deps.procRoot || '/proc';
  const statfs = deps.statfs || fs.statfsSync;
  if ((deps.platform || process.platform) !== 'linux') {
    say('t3-compact: Linux only; the holder probe reads /proc');
    return 1;
  }
  const home = env.HOME || os.homedir();
  const base = path.resolve(env.T3CODE_HOME || path.join(home, '.t3'));
  const db = path.join(base, 'userdata', 'statev2.sqlite');
  const t3 = path.join(base, 'bin', 't3');
  for (const need of [db, t3]) {
    if (!fs.existsSync(need)) {
      say(`t3-compact: ${need} not found; nothing was stopped or changed`);
      return 1;
    }
  }

  const exec = (cmd, args) => {
    const r = spawnSync(cmd, args, { env, encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 });
    const output = `${r.stdout || ''}${r.stderr || ''}`.trimEnd();
    return { ok: !r.error && r.status === 0, output: r.error ? r.error.message : output };
  };
  const must = (cmd, args) => {
    const r = exec(cmd, args);
    if (!r.ok) throw new Error(`${cmd} ${args.join(' ')} failed: ${r.output}`);
    return r.output;
  };
  const quickCheck = (file) => {
    const r = exec('sqlite3', ['-readonly', file, 'PRAGMA quick_check;']);
    if (!r.ok || r.output.split('\n').pop() !== 'ok') throw new Error(`quick_check of ${file} did not print ok: ${r.output}`);
    say(`quick_check ${file}: ok`);
  };
  const probe = () => {
    const problems = probeProblems(procRoot, process.getuid(), db);
    if (problems.length) throw new Error(`holder probe: ${problems.join('; ')}`);
  };
  const doctor = (mode) => {
    const r = exec(t3, ['doctor', '--base-dir', base, mode]);
    say(r.output);
    if (!r.ok) throw new Error(`t3 doctor ${mode} failed`);
    return r.output;
  };
  const size = (file) => fs.statSync(file, { throwIfNoEntry: false })?.size ?? 0;

  const stopped = [];
  let advice = 'no verified backup was taken and --fix did not run; there is nothing to restore';
  let verified = null;
  let fixing = false;
  try {
    say('Quit every T3 Code window now. Himmel never stops T3.');
    for (const unit of UNITS) {
      if (!/^(active|activating|reloading)$/.test(must('systemctl', ['--user', 'show', '-p', 'ActiveState', '--value', unit]))) continue;
      must('systemctl', ['--user', 'stop', unit]);
      stopped.push(unit);
      say(`stopped ${unit}`);
    }
    probe();

    const root = path.join(home, '.himmel', 'state', 't3-compact', 'backups');
    fs.mkdirSync(root, { recursive: true, mode: 0o700 });
    const need = size(db) + size(`${db}-wal`);
    const fsinfo = statfs(root);
    const free = fsinfo.bavail * fsinfo.bsize;
    if (free < need) throw new Error(`not enough space on the backup filesystem of ${root}: ${free} bytes free, ${need} needed`);
    const backup = path.join(root, `statev2-${new Date().toISOString().replace(/[:.]/g, '-')}`);
    fs.mkdirSync(backup, { mode: 0o700 });
    const atBackup = fingerprint(db);
    const present = ['', ...SIDECARS].filter((s) => fs.existsSync(db + s));
    for (const suffix of present) {
      const copy = path.join(backup, path.basename(db) + suffix);
      fs.copyFileSync(db + suffix, copy, fs.constants.COPYFILE_EXCL);
      fs.chmodSync(copy, 0o600);
    }
    quickCheck(path.join(backup, path.basename(db)));
    advice = restoreCommands(backup, db, present.includes('-wal'));
    verified = { backup, atBackup };
    say(`backup: ${backup}`);
    probe();

    const before = size(db) + size(`${db}-wal`);
    const untouched = /nothing to repair\.|no recommended repairs; nothing changed/i;
    let result;
    if (untouched.test(doctor('--dry-run'))) {
      result = 'result: no-op, T3 doctor found nothing to repair';
    } else if (!(await (deps.confirm || confirmFix)())) {
      result = 'result: declined after the dry run; --fix did not run';
    } else {
      probe();
      const now = fingerprint(db);
      if (now !== verified.atBackup) throw new Error(`the database changed after the backup (db,wal size:mtime ${verified.atBackup} -> ${now})`);
      fixing = true;
      result = untouched.test(doctor('--fix'))
        ? 'result: no-op, T3 doctor changed nothing'
        : `result: doctor --fix ran; reclaimed ${before - size(db) - size(`${db}-wal`)} bytes (${before} before)`;
    }
    probe();
    quickCheck(db);
    advice = `quick_check passed, so there is nothing to restore; the backup stays in ${backup}`;
    if (stopped.length) must('systemctl', ['--user', 'start', ...stopped]);
    say(result);
    say(`${stopped.length ? `restarted ${stopped.join(' ')}; ` : ''}start T3 now`);
    return 0;
  } catch (e) {
    say(`t3-compact FAILED: ${e.message}`);
    if (stopped.length) say(`stopped and not restarted: ${stopped.join(' ')} (check them, then: systemctl --user start ${stopped.join(' ')})`);
    if (verified && !fixing && fingerprint(db) !== verified.atBackup) {
      advice = `the backup in ${verified.backup} is stale: do not restore it; --fix did not run, run vacuum again`;
    }
    say(advice);
    return 1;
  }
}

const sha256 = (text) => crypto.createHash('sha256').update(text).digest('hex');

function t3Cli(deps) {
  const env = deps.env || process.env;
  const base = path.resolve(env.T3CODE_HOME || path.join(env.HOME || os.homedir(), '.t3'));
  const childEnv = Object.fromEntries(Object.entries(env).filter(([k]) => k !== 'GH_REPO' && !k.startsWith('GIT_')));
  const call = (cmd, args, cwd) => {
    const r = spawnSync(cmd, args, { env: childEnv, cwd, encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 });
    if (r.error || r.status !== 0) throw new Error(`${path.basename(cmd)} ${args.join(' ')} failed: ${r.error ? r.error.message : `${r.stderr}`.trim()}`);
    return r.stdout;
  };
  const t3 = (...args) => call(path.join(base, 'bin', 't3'), args);
  const thread = (verb, ...args) => t3('thread', verb, '--base-dir', base, ...args);
  return {
    env,
    base,
    call,
    hasU4() {
      try {
        const list = t3('thread', 'list', '--help');
        return list.includes('--all-projects') && list.includes('--include-subagents') && /\bdelete\b/.test(t3('thread', '--help'));
      } catch {
        return false;
      }
    },
    list() {
      const items = JSON.parse(thread('list', '--all-projects', '--include-subagents', '--json'));
      if (!Array.isArray(items)) throw new Error('thread list did not print an array');
      for (const item of items) {
        const missing = FIELDS.filter((f) => !item || !(f in item));
        if (missing.length) throw new Error(`thread list item ${item && item.threadId} is missing ${missing.join(', ')}`);
      }
      return items;
    },
    show(id) {
      const out = thread('show', id, '--json');
      return { sha: sha256(out), worktreePath: JSON.parse(out).thread?.worktreePath };
    },
    remove: (id) => thread('delete', id),
  };
}

function isLeaf(item, items, now) {
  return Boolean(item.parentThreadId)
    && items.some((t) => t.threadId === item.parentThreadId)
    && !items.some((t) => t.parentThreadId === item.threadId)
    && item.settled === true
    && now - Date.parse(item.settledAt) >= KEEP_MS
    && now - Date.parse(item.updatedAt) >= KEEP_MS
    && item.openPullRequestCount === 0
    && Array.isArray(item.pendingBackgroundTasks) && item.pendingBackgroundTasks.length === 0;
}

function handoverFiles(root) {
  const found = { fleet: [], locks: [], verdicts: [] };
  const walk = (dir, above) => {
    const real = fs.realpathSync(dir);
    if (above.includes(real)) throw new Error(`symlink cycle in the handover root at ${dir} -> ${real}`);
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const at = path.join(dir, entry.name);
      const kind = entry.isSymbolicLink() ? fs.statSync(at, { throwIfNoEntry: false }) : entry;
      if (!kind || (entry.name === '.git' && !entry.isSymbolicLink())) continue;
      if (kind.isDirectory()) walk(at, [...above, real]);
      else if (entry.name.endsWith('.fleet.json')) found.fleet.push(at);
      else if (at.includes(`${path.sep}.locks${path.sep}go${path.sep}`)) found.locks.push(at);
      else if (path.relative(root, at).split(path.sep).includes('verdicts')) found.verdicts.push(at);
    }
  };
  walk(root, []);
  return found;
}

function openPrs(cli, query) {
  const found = JSON.parse(cli.call('gh', [...query, '--state', 'open', '--limit', String(PR_LIMIT), '--json', 'number,body'], REPO));
  if (!Array.isArray(found) || found.length >= PR_LIMIT) throw new Error(`gh ${query.join(' ')} did not return all open pull requests (limit ${PR_LIMIT})`);
  if (found.some((pr) => typeof pr?.body !== 'string')) throw new Error(`gh ${query.join(' ')} returned a pull request without a body`);
  return found;
}

function namesHost(url) {
  if (/\s/.test(url)) return false;
  const full = url.replace(/^([^/:@]+@[^/:@]+):(.+)$/, 'ssh://$1/$2');
  if (!/^(https?|ssh|git):\/\/[^/\\]/.test(full)) return false;
  const parsed = new URL(full);
  return /^[A-Za-z0-9._:[\]-]+$/.test(parsed.hostname) && parsed.pathname.length > 1;
}

function repoPrReason(cli, worktree, id, seen = new Map()) {
  if (typeof worktree !== 'string' || !worktree.trim()) return 'unverified-repo-prs';
  try {
    const top = cli.call('git', ['-C', worktree, 'rev-parse', '--show-toplevel']).trim();
    if (fs.realpathSync(top) !== fs.realpathSync(worktree)) return 'unverified-repo-prs';
    const git = (...args) => cli.call('git', ['-C', worktree, ...args]);
    const configured = git('config', '--null', '--get-regexp', '^remote\\..*\\.(push)?url$').split('\0').filter(Boolean);
    if (!configured.every((entry) => /^[^\n]+\n\S+$/.test(entry))) return 'unverified-repo-prs';
    const urls = new Set(git('remote').split('\n').filter(Boolean)
      .flatMap((name) => [git('remote', 'get-url', '--all', name), git('remote', 'get-url', '--push', '--all', name)])
      .flatMap((out) => out.replace(/\n$/, '').split('\n')));
    if (!urls.size || ![...urls].every(namesHost)) return 'unverified-repo-prs';
    for (const url of urls) {
      if (!seen.has(url)) seen.set(url, openPrs(cli, ['pr', 'list', '--repo', url]));
      if (seen.get(url).some((p) => (p.body || '').includes(id))) return 'named by an open PR body in its repository';
    }
    return null;
  } catch {
    return 'unverified-repo-prs';
  }
}

function references(deps, cli) {
  const read = (files) => files.map((f) => `${path.basename(f)}\n${fs.readFileSync(f, 'utf8')}`).join('\n');
  const cp = cli.env.CP_STATE_DIR || path.join(cli.env.HOME || os.homedir(), '.himmel', 'state', 'cp');
  const prs = [['pr', 'list'], ['search', 'prs', '--involves=@me']].flatMap((query) => openPrs(cli, query));
  const root = deps.handoverRoot || cli.call(resolveBash(), ['-c', '. "$1/scripts/lib/handover-path.sh" && . "$1/scripts/lib/go-gate.sh" && go_resolve_root "$1"', '_', REPO]).trim();
  if (!root) throw new Error('the handover root did not resolve');
  const found = handoverFiles(root);
  return [
    { source: `chief-target.json in ${cp}`, text: read([path.join(cp, 'chief-target.json')]) },
    { source: `open PR bodies (${prs.length})`, text: prs.map((p) => p.body || '').join('\n') },
    { source: `*.fleet.json manifests under ${root} (${found.fleet.length})`, text: read(found.fleet) },
    { source: `GO locks (${found.locks.length})`, text: read(found.locks) },
    { source: `verdict files (${found.verdicts.length})`, text: read(found.verdicts) },
  ];
}

async function readIngest(env) {
  const reader = await import(pathToFileURL(path.join(REPO, 'scripts', 'telemetry', 'read.mjs')).href);
  const coverage = reader.readStoreCoverage(env, undefined, { sources: ['t3'] });
  if (coverage.state !== 'ok') return { live: false, reason: coverage.t3?.reason || coverage.reason || coverage.state, covered: new Set() };
  const db = reader.openTelemetryReader(env);
  try {
    return { live: true, covered: new Set(db.prepare('SELECT thread_id FROM t3_thread_attrs').all().map((r) => r.thread_id)) };
  } finally {
    db.close();
  }
}

const planSha = ({ sha256: _, ...body }) => sha256(JSON.stringify(body));

async function plan(deps) {
  const say = deps.out || console.log;
  const cli = t3Cli(deps);
  if (!cli.hasU4()) {
    say(`himmelctl t3-compact plan: ${U4}`);
    return 1;
  }
  try {
    const now = deps.now ? deps.now() : Date.now();
    const items = cli.list();
    const refs = references(deps, cli);
    const ingest = await (deps.ingest || readIngest)(cli.env);
    const sources = [...refs.map((r) => r.source), `telemetry ingest coverage (${ingest.live ? `${ingest.covered.size} threads` : `not live: ${ingest.reason}`})`];
    const seen = new Map();
    const threads = [];
    const leftOut = [];
    for (const t of items) {
      if (!isLeaf(t, items, now) || refs.some((r) => r.text.includes(t.threadId)) || (ingest.live && !ingest.covered.has(t.threadId))) continue;
      const shown = cli.show(t.threadId);
      const reason = repoPrReason(cli, shown.worktreePath, t.threadId, seen);
      if (reason) leftOut.push(`left out: ${t.threadId} (${reason})`);
      else threads.push({ threadId: t.threadId, settledAt: t.settledAt, showSha256: shown.sha });
    }
    const body = { v: 1, created: new Date(now).toISOString(), base: cli.base, applicable: ingest.live, residual: RESIDUAL, sources, threads };
    body.sha256 = planSha(body);
    const dir = path.join(cli.env.HOME || os.homedir(), '.himmel', 'state', 't3-compact');
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const file = path.join(dir, `plan-${body.created.replace(/[:.]/g, '-')}.json`);
    fs.writeFileSync(file, `${JSON.stringify(body, null, 2)}\n`, { mode: 0o600, flag: 'wx' });
    say(`${threads.length} of ${items.length} threads are deletable leaves`);
    say(`sources checked:\n${sources.map((s) => `  ${s}`).join('\n')}`);
    for (const line of leftOut) say(line);
    say(`not covered: ${RESIDUAL}`);
    if (!ingest.live) say('NOT APPLICABLE: the telemetry ingest is not live; apply refuses this plan');
    say(`plan: ${file}\nsha256: ${body.sha256}`);
    return 0;
  } catch (e) {
    say(`t3-compact plan FAILED, no plan written: ${e.message}`);
    return 1;
  }
}

async function apply(argv, deps) {
  const say = deps.out || console.log;
  const flags = {};
  for (let i = 0; i < argv.length; i += 2) flags[argv[i]] = argv[i + 1];
  const file = flags['--plan'];
  const confirm = flags['--confirm'];
  if (argv.length !== 4 || !file || !confirm) {
    console.error('usage: himmelctl t3-compact apply --plan <file> --confirm <sha>');
    return 2;
  }
  const cli = t3Cli(deps);
  if (!cli.hasU4()) {
    say(`himmelctl t3-compact apply: ${U4}`);
    return 1;
  }
  const clock = deps.now || Date.now;
  let body;
  try {
    body = JSON.parse(fs.readFileSync(file, 'utf8'));
    if (planSha(body) !== confirm || body.sha256 !== confirm) throw new Error('--confirm does not match the sha256 of the plan');
    const age = clock() - Date.parse(body.created);
    if (!(age >= 0 && age <= PLAN_MS)) throw new Error('the plan is older than 1 h; run plan again');
    if (body.applicable !== true) throw new Error('the plan is marked not applicable');
    if (body.base !== cli.base) throw new Error(`the plan is for ${body.base}, not ${cli.base}`);
  } catch (e) {
    say(`t3-compact apply refused, nothing deleted: ${e.message}`);
    return 1;
  }

  const report = { deleted: [], skipped: [], pending: [], halted_reason: null };
  let id = null;
  try {
    for (const entry of body.threads) {
      if (report.deleted.length + report.pending.length >= APPLY_CAP) break;
      id = entry.threadId;
      const named = references(deps, cli).find((r) => r.text.includes(id));
      const ingest = await (deps.ingest || readIngest)(cli.env);
      if (!ingest.live) throw new Error(`the telemetry ingest is not live: ${ingest.reason}`);
      const items = cli.list();
      const item = items.find((t) => t.threadId === id);
      let reason = null;
      if (!item) reason = 'not listed any more';
      else if (named) reason = `named by ${named.source}`;
      else if (!ingest.covered.has(id)) reason = 'not covered by the telemetry ingest';
      else if (!isLeaf(item, items, clock())) reason = 'no longer passes the leaf rule';
      else {
        const shown = cli.show(id);
        reason = repoPrReason(cli, shown.worktreePath, id) || (shown.sha !== entry.showSha256 ? 'show output changed since the plan' : null);
      }
      if (reason) {
        report.skipped.push({ threadId: id, reason });
        continue;
      }
      cli.remove(id);
      report.pending.push(id);
      const until = Date.now() + (deps.pendingMs ?? 60000);
      let listed = cli.list().some((t) => t.threadId === id);
      while (listed && Date.now() < until) {
        await new Promise((resolve) => setTimeout(resolve, 1000));
        listed = cli.list().some((t) => t.threadId === id);
      }
      if (!listed) report.deleted.push(report.pending.pop());
    }
  } catch (e) {
    report.halted_reason = `at ${id}: ${e.message}`;
  }
  say(JSON.stringify(report));
  return report.halted_reason ? 1 : 0;
}

async function run(argv, deps = {}) {
  if (argv[0] === 'vacuum' && argv.length === 1) return vacuum(deps);
  if (argv[0] === 'plan' && argv.length === 1) return plan(deps);
  if (argv[0] === 'apply') return apply(argv.slice(1), deps);
  console.error('usage: himmelctl t3-compact <vacuum|plan|apply>');
  return 2;
}

module.exports = { run };
