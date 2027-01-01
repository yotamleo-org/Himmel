'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const MODULE = path.join(__dirname, '..', 'lib', 't3-compact.js');
const BIN = path.join(__dirname, '..', 'bin.js');
const lib = require(MODULE);
const { resolveBash } = require('../../hooks/run-hook-with-bash.js');

const sh = (file, body) => {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `#!/bin/sh\n${body}\n`);
  fs.chmodSync(file, 0o755);
};
const sql = (db, q) => spawnSync('sqlite3', [db, q], { encoding: 'utf8' });
const rows = (db) => sql(db, 'SELECT count(*) FROM t;').stdout.trim();

function fixture(t, { doctor = 'echo "Repaired."', dryRun = 'echo "Would compact the database."' } = {}) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 't3-compact-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const home = path.join(dir, 'home');
  const base = path.join(home, '.t3');
  const db = path.join(base, 'userdata', 'statev2.sqlite');
  const proc = path.join(dir, 'proc');
  const bin = path.join(dir, 'bin');
  const log = path.join(dir, 'calls.log');
  fs.mkdirSync(path.dirname(db), { recursive: true });
  fs.mkdirSync(proc);
  sql(db, 'PRAGMA journal_mode=WAL; CREATE TABLE t(x); INSERT INTO t VALUES (1),(2),(3);');
  sh(path.join(base, 'bin', 't3'), [
    `echo "t3 $*" >>"${log}"`,
    `case "$*" in *--dry-run*) ${dryRun} ;; *) ${doctor} ;; esac`,
  ].join('\n'));
  sh(path.join(bin, 'systemctl'), [
    `echo "systemctl $*" >>"${log}"`,
    'case "$*" in',
    '  *show*himmel-mcp-measurements*) echo inactive ;;',
    '  *show*) echo active ;;',
    'esac',
    'exit 0',
  ].join('\n'));
  const out = [];
  const deps = {
    env: { HOME: home, PATH: `${bin}:${process.env.PATH}` },
    procRoot: proc,
    platform: 'linux',
    out: (s) => out.push(s),
    confirm: async () => true,
  };
  return {
    dir, home, base, db, proc, log, deps,
    text: () => out.join('\n'),
    calls: () => (fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n') : []),
    backups: () => {
      const root = path.join(home, '.himmel', 'state', 't3-compact', 'backups');
      return fs.existsSync(root) ? fs.readdirSync(root).map((n) => path.join(root, n)) : [];
    },
    run: (argv = ['vacuum']) => lib.run(argv, deps),
  };
}

function fakeProc(f, pid, { uid = process.getuid(), fd = [], maps = '' } = {}) {
  const p = path.join(f.proc, String(pid));
  fs.mkdirSync(path.join(p, 'fd'), { recursive: true });
  fs.writeFileSync(path.join(p, 'status'), `Name:\tholder\nUid:\t${uid}\t${uid}\t${uid}\t${uid}\n`);
  fs.writeFileSync(path.join(p, 'maps'), maps);
  fd.forEach((target, i) => fs.symlinkSync(target, path.join(p, 'fd', String(i))));
  return p;
}

const restarted = (f) => f.calls().filter((c) => /systemctl --user (start|restart) /.test(c));

test('the only database command is sqlite3 -readonly <db> "PRAGMA quick_check;" and no sqlite binding is imported', () => {
  const src = fs.readFileSync(MODULE, 'utf8');
  assert.doesNotMatch(src, /require\(\s*['"](bun:sqlite|better-sqlite3|node:sqlite|sqlite3?)['"]\s*\)|import\s.*sqlite/);
  assert.doesNotMatch(src, /\b(VACUUM|DELETE|UPDATE|INSERT|ATTACH|DROP)\b/);
  const uses = src.match(/(spawnSync|spawn|exec\w*|run\w*)\(\s*'sqlite3'[^\n]*/g) || [];
  assert.equal(uses.length, 1, 'one place spawns sqlite3');
  assert.match(uses[0], /'sqlite3', \['-readonly', \w+, 'PRAGMA quick_check;'\]/);
});

test('a vacuum runs no sqlite3 argv but the read-only quick_check', async (t) => {
  const f = fixture(t);
  const real = spawnSync('sh', ['-c', 'command -v sqlite3'], { encoding: 'utf8' }).stdout.trim();
  const argvLog = path.join(f.dir, 'sqlite.log');
  sh(path.join(f.dir, 'bin', 'sqlite3'), `printf '%s|' "$@" >>"${argvLog}"; echo >>"${argvLog}"; exec "${real}" "$@"`);
  assert.equal(await f.run(), 0, f.text());
  const seen = fs.readFileSync(argvLog, 'utf8').trim().split('\n');
  assert.equal(seen.length, 2, 'the backup copy and the live database');
  for (const line of seen) assert.match(line, /^-readonly\|[^|]+statev2\.sqlite\|PRAGMA quick_check;\|$/);
});

test('plan and apply exit 1 with the U4 message on a CLI without U4', async (t) => {
  const f = u4Fixture(t, { u4: false });
  for (const argv of [['plan'], ['apply', '--plan', 'x.json', '--confirm', 'abc']]) {
    assert.equal(await f.run(argv), 1, f.text());
    assert.match(f.text(), /needs t3 thread list --include-subagents --all-projects and t3 thread delete/);
  }
  assert.equal(f.threadCalls().every((c) => c.endsWith('--help')), true);
});

test('an unknown verb is a usage error', async (t) => {
  const f = fixture(t);
  assert.equal(await f.run(['purge']), 2);
  assert.equal(await f.run([]), 2);
  assert.deepEqual(f.calls(), []);
});

for (const file of ['statev2.sqlite', 'statev2.sqlite-wal', 'statev2.sqlite-shm']) {
  test(`a process holding ${file} open refuses before any backup`, async (t) => {
    const f = fixture(t);
    const target = path.join(f.base, 'userdata', file);
    if (!fs.existsSync(target)) fs.writeFileSync(target, '');
    fakeProc(f, 4242, { fd: [target] });
    assert.equal(await f.run(), 1);
    assert.match(f.text(), /4242/);
    assert.deepEqual(f.backups(), []);
    assert.equal(f.calls().some((c) => c.startsWith('t3 ')), false);
    assert.deepEqual(restarted(f), []);
  });
}

test('a process mapping the database refuses', async (t) => {
  const f = fixture(t);
  fakeProc(f, 77, { maps: `7f00-7f10 r--s 00000000 00:2f 12 ${f.db}-shm (deleted)\n` });
  assert.equal(await f.run(), 1);
  assert.match(f.text(), /77/);
});

test('a holder under another path to the same file refuses', async (t) => {
  const f = fixture(t);
  const alias = path.join(f.dir, 'alias');
  fs.linkSync(f.db, alias);
  fakeProc(f, 88, { fd: [alias] });
  assert.equal(await f.run(), 1);
  assert.match(f.text(), /88/);
});

for (const entry of ['fd', 'maps', 'status']) {
  test(`an unreadable /proc/<pid>/${entry} refuses`, { skip: process.getuid() === 0 }, async (t) => {
    const f = fixture(t);
    const p = fakeProc(f, 99);
    fs.chmodSync(path.join(p, entry), 0);
    const code = await f.run();
    fs.chmodSync(path.join(p, entry), 0o700);
    assert.equal(code, 1);
    assert.match(f.text(), new RegExp(`cannot read .*99/${entry}`));
    assert.deepEqual(f.backups(), []);
    assert.deepEqual(restarted(f), []);
  });
}

test('an unreadable /proc refuses', async (t) => {
  const f = fixture(t);
  f.deps.procRoot = path.join(f.dir, 'no-proc');
  assert.equal(await f.run(), 1);
  assert.match(f.text(), /cannot read/);
});

test("another user's process is not read", { skip: process.getuid() === 0 }, async (t) => {
  const f = fixture(t);
  const p = fakeProc(f, 1, { uid: process.getuid() + 1 });
  fs.chmodSync(path.join(p, 'fd'), 0);
  const code = await f.run();
  fs.chmodSync(path.join(p, 'fd'), 0o700);
  assert.equal(code, 0, f.text());
});

test('a holder that appears during doctor fails the run', async (t) => {
  const f = fixture(t);
  const p = path.join(f.proc, '555');
  sh(path.join(f.base, 'bin', 't3'), [
    'case "$*" in *--dry-run*) echo plan ;; *)',
    `mkdir -p "${p}/fd"; : >"${p}/maps"; printf 'Uid:\\t${process.getuid()}\\t0\\n' >"${p}/status"; ln -s "${f.db}" "${p}/fd/3" ;;`,
    'esac',
  ].join('\n'));
  assert.equal(await f.run(), 1);
  assert.match(f.text(), /555/);
  assert.match(f.text(), /RESTORE/);
  assert.deepEqual(restarted(f), []);
});

test('a clean run backs up, dry-runs, fixes, checks and restarts only the units it stopped', async (t) => {
  const f = fixture(t);
  assert.equal(await f.run(), 0, f.text());
  const [backup] = f.backups();
  assert.equal(rows(path.join(backup, 'statev2.sqlite')), '3');
  const calls = f.calls();
  const at = (re) => calls.findIndex((c) => re.test(c));
  const stop = at(/systemctl --user stop /);
  const dry = at(/^t3 doctor --base-dir .* --dry-run$/);
  const fix = at(/^t3 doctor --base-dir .* --fix$/);
  const start = at(/systemctl --user start /);
  assert.ok(stop >= 0 && stop < dry && dry < fix && fix < start, calls.join('\n'));
  assert.match(calls[start], /himmel-ui\.service/);
  assert.doesNotMatch(calls[start], /himmel-mcp-measurements/);
  assert.match(f.text(), /Quit every T3 Code window/);
  assert.match(f.text(), /Would compact the database\./);
  assert.match(f.text(), /Repaired\./);
  assert.match(f.text(), /reclaimed/);
  assert.match(f.text(), /start T3 now/);
});

test('declining after the dry run changes nothing and restarts what was stopped', async (t) => {
  const f = fixture(t);
  f.deps.confirm = async () => false;
  assert.equal(await f.run(), 0);
  assert.equal(f.calls().some((c) => c.endsWith('--fix')), false);
  assert.equal(restarted(f).length, 1);
  assert.match(f.text(), /declined/);
});

test('a --fix that T3 says changed nothing is reported as a no-op', async (t) => {
  const f = fixture(t, { doctor: 'echo "No recommended repairs; nothing changed."' });
  assert.equal(await f.run(), 0);
  assert.match(f.text(), /result: no-op/);
  assert.doesNotMatch(f.text(), /reclaimed \d/);
});

test('the probe reports every holder and every unreadable entry at once', { skip: process.getuid() === 0 }, async (t) => {
  const f = fixture(t);
  fakeProc(f, 11, { fd: [f.db] });
  const p = fakeProc(f, 22);
  fs.chmodSync(path.join(p, 'fd'), 0);
  const code = await f.run();
  fs.chmodSync(path.join(p, 'fd'), 0o700);
  assert.equal(code, 1);
  assert.match(f.text(), /open in pid 11\b/);
  assert.match(f.text(), /cannot read .*22\/fd/);
});

test('"Nothing to repair" is reported as a no-op and no fix runs', async (t) => {
  const f = fixture(t, { dryRun: 'echo "Nothing to repair."' });
  assert.equal(await f.run(), 0);
  assert.equal(f.calls().some((c) => c.endsWith('--fix')), false);
  assert.match(f.text(), /no-op/);
  assert.doesNotMatch(f.text(), /reclaimed/);
});

test('low space on the backup filesystem refuses before the backup', async (t) => {
  const f = fixture(t);
  f.deps.statfs = () => ({ bavail: 1, bsize: 1 });
  assert.equal(await f.run(), 1);
  assert.match(f.text(), /space/);
  assert.deepEqual(f.backups(), []);
  assert.deepEqual(restarted(f), []);
});

for (const [name, opts] of [
  ['a failed dry run', { dryRun: 'echo boom; exit 1' }],
  ['a failed fix', { doctor: 'echo boom; exit 1' }],
  ['a fix that leaves a corrupt database', { doctor: 'printf garbage >"$3/userdata/statev2.sqlite"' }],
]) {
  test(`${name} prints the restore commands, restores nothing and restarts nothing`, async (t) => {
    const f = fixture(t, opts);
    assert.equal(await f.run(), 1);
    assert.match(f.text(), /RESTORE/);
    assert.match(f.text(), /cp -p \S+statev2\.sqlite'? \S+userdata\/statev2\.sqlite'?( &&)?$/m);
    assert.match(f.text(), /rm -f \S+statev2\.sqlite-shm/);
    assert.deepEqual(restarted(f), []);
  });
}

test('restore drill: the printed commands bring the backup back and quick_check prints ok', async (t) => {
  const f = fixture(t, { doctor: 'printf garbage >"$3/userdata/statev2.sqlite"; echo stale >"$3/userdata/statev2.sqlite-wal"' });
  assert.equal(await f.run(), 1);
  const commands = f.text().split('\n').filter((l) => /^ {2}(cp|rm|sqlite3) /.test(l)).map((l) => l.trim());
  assert.ok(commands.length >= 3, f.text());
  const r = spawnSync('sh', ['-ec', commands.join('\n')], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'ok');
  assert.equal(rows(f.db), '3');
  assert.equal(fs.existsSync(`${f.db}-wal`), false, 'a WAL the backup never had is removed');
});

test('rows that are only in the WAL are backed up and restored', async (t) => {
  const f = fixture(t, { doctor: 'printf garbage >"$3/userdata/statev2.sqlite"; rm -f "$3/userdata/statev2.sqlite-wal"' });
  const w = spawnSync('python3', ['-I', '-c', 'import os,sqlite3,sys\nc=sqlite3.connect(sys.argv[1])\nc.execute("INSERT INTO t VALUES (4)")\nc.commit()\nos._exit(0)', f.db], { encoding: 'utf8' });
  assert.equal(w.status, 0, w.stderr);
  assert.ok(fs.statSync(`${f.db}-wal`).size > 0, 'the fixture left a WAL');
  assert.equal(await f.run(), 1);
  assert.match(f.text(), /cp -p \S+statev2\.sqlite-wal'? \S+userdata\/statev2\.sqlite-wal/);
  const commands = f.text().split('\n').filter((l) => /^ {2}(cp|rm|sqlite3) /.test(l)).map((l) => l.trim());
  const r = spawnSync('sh', ['-ec', commands.join('\n')], { encoding: 'utf8' });
  assert.equal(r.stdout.trim(), 'ok', r.stderr);
  assert.equal(rows(f.db), '4');
});

test('a backup that fails its own quick_check never reaches doctor', async (t) => {
  const f = fixture(t);
  fs.writeFileSync(f.db, 'not a database at all, and long enough to be read as one');
  assert.equal(await f.run(), 1);
  assert.equal(f.calls().some((c) => c.startsWith('t3 ')), false);
  assert.deepEqual(restarted(f), []);
  assert.doesNotMatch(f.text(), /^ {2}cp /m, 'a bad backup is never offered for restore');
});

test('a unit that cannot be stopped fails the run', async (t) => {
  const f = fixture(t);
  sh(path.join(f.dir, 'bin', 'systemctl'), 'case "$*" in *show*) echo active ;; *" stop "*) exit 1 ;; esac\nexit 0');
  assert.equal(await f.run(), 1);
  assert.equal(f.calls().some((c) => c.startsWith('t3 ')), false);
});

test('the VM harness selftest parses its guest scripts without a VM', () => {
  const r = spawnSync(resolveBash(), [path.join(__dirname, '..', '..', 'verify', 't3code-on-vm.sh'), '--selftest'], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /selftest ok/);
});

test('a database written while the operator was deciding is not fixed, and the stale backup is not offered', async (t) => {
  const f = fixture(t);
  f.deps.confirm = async () => { sql(f.db, 'INSERT INTO t VALUES (9);'); return true; };
  assert.equal(await f.run(), 1);
  assert.equal(f.calls().some((c) => c.endsWith('--fix')), false);
  assert.match(f.text(), /changed after the backup/);
  assert.doesNotMatch(f.text(), /^ {2}cp /m);
  assert.deepEqual(restarted(f), []);
});

test('a T3 that reopened, wrote and stayed open during the question gets no restore commands', async (t) => {
  const f = fixture(t);
  f.deps.confirm = async () => {
    assert.equal(sql(f.db, 'INSERT INTO t VALUES (9);').status, 0);
    fakeProc(f, 4243, { fd: [f.db] });
    return true;
  };
  assert.equal(await f.run(), 1);
  assert.equal(f.calls().some((c) => c.endsWith('--fix')), false);
  assert.match(f.text(), /4243/);
  assert.match(f.text(), /stale: do not restore it/);
  assert.doesNotMatch(f.text(), /^ {2}cp /m);
});

test('a WAL that vanishes between an existence check and its stat does not fail the run', async (t) => {
  const f = fixture(t);
  const real = fs.existsSync;
  t.after(() => { fs.existsSync = real; });
  f.deps.confirm = async () => {
    fs.existsSync = (p) => p === `${f.db}-wal` || real(p);
    return true;
  };
  assert.equal(await f.run(), 0, f.text());
});

test('a dry run that leaves an empty WAL behind, as T3 does, is not a change', async (t) => {
  const f = fixture(t, { dryRun: ': >"$3/userdata/statev2.sqlite-wal"; echo "Would compact the database."' });
  assert.equal(fs.existsSync(`${f.db}-wal`), false, 'the fixture starts without a WAL');
  assert.equal(await f.run(), 0, f.text());
  assert.equal(f.calls().some((c) => c.endsWith('--fix')), true);
});

test('a unit that fails to restart after a good check prints no restore commands', async (t) => {
  const f = fixture(t);
  sh(path.join(f.dir, 'bin', 'systemctl'), 'case "$*" in *show*) echo active ;; *" start "*) exit 1 ;; esac\nexit 0');
  assert.equal(await f.run(), 1);
  assert.match(f.text(), /nothing to restore/);
  assert.doesNotMatch(f.text(), /RESTORE|^ {2}cp /m);
});

test('a restore that cannot copy the backup removes no sidecar', async (t) => {
  const f = fixture(t, { doctor: 'exit 1' });
  assert.equal(await f.run(), 1);
  const commands = f.text().split('\n').filter((l) => /^ {2}(cp|rm|sqlite3) /.test(l)).join('\n');
  fs.rmSync(f.backups()[0], { recursive: true });
  fs.writeFileSync(`${f.db}-wal`, 'live');
  const r = spawnSync('sh', ['-c', commands], { encoding: 'utf8' });
  assert.notEqual(r.status, 0);
  assert.equal(fs.readFileSync(`${f.db}-wal`, 'utf8'), 'live');
});

test('a sqliterc that turns headers on does not fail a healthy quick_check', async (t) => {
  const f = fixture(t);
  const real = spawnSync('sh', ['-c', 'command -v sqlite3'], { encoding: 'utf8' }).stdout.trim();
  sh(path.join(f.dir, 'bin', 'sqlite3'), `echo quick_check; exec "${real}" "$@"`);
  assert.equal(await f.run(), 0, f.text());
});

test('macOS refuses', async (t) => {
  const f = fixture(t);
  f.deps.platform = 'darwin';
  assert.equal(await f.run(), 1);
  assert.match(f.text(), /Linux only/);
  assert.deepEqual(f.calls(), []);
});

const NOW = Date.parse('2026-12-16T00:00:00Z');
const OLD = '2026-05-01T00:00:00Z';
const daysAgo = (n) => new Date(NOW - n * 86400000).toISOString();
const thread = (id, over = {}) => ({
  threadId: id, parentThreadId: 'parent', relationshipToParent: 'subagent', settled: true, settledAt: OLD, updatedAt: OLD,
  openPullRequestCount: 0, pendingBackgroundTasks: [], status: 'completed', ...over,
});
const root = () => thread('parent', { parentThreadId: null, relationshipToParent: null });
const U4_T3 = `#!/usr/bin/env node
const fs = require('fs');
const path = require('path');
const dir = __dirname;
const argv = process.argv.slice(2);
fs.appendFileSync(path.join(dir, 'calls.log'), 't3 ' + argv.join(' ') + '\\n');
const read = (n) => JSON.parse(fs.readFileSync(path.join(dir, n), 'utf8'));
const cfg = read('config.json');
const threads = read('threads.json');
if (argv.includes('--help')) {
  if (argv[1] === 'list') console.log(cfg.u4 ? '--all-projects --include-subagents --json' : '--project --json');
  else console.log(cfg.u4 ? 'list show delete' : 'list show');
} else if (argv[1] === 'list') {
  if (cfg.failListAfterDelete && fs.existsSync(path.join(dir, 'deleted'))) process.exit(1);
  console.log(JSON.stringify(threads));
}
else if (argv[1] === 'show') {
  const id = argv[argv.length - 2];
  console.log(JSON.stringify({ thread: { worktreePath: read('worktree.json'), ...threads.find((t) => t.threadId === id) }, messages: cfg.messages[id] || [] }));
} else if (argv[1] === 'delete') {
  const id = argv[argv.length - 1];
  if (cfg.failDelete === id) { console.error('boom'); process.exit(1); }
  if (cfg.keep !== id) fs.writeFileSync(path.join(dir, 'threads.json'), JSON.stringify(threads.filter((t) => t.threadId !== id)));
  fs.writeFileSync(path.join(dir, 'deleted'), id);
  if (cfg.lockOnDelete) fs.writeFileSync(cfg.lockOnDelete, cfg.lockText);
}
`;

function u4Fixture(t, { u4 = true, threads = [root(), thread('leaf')] } = {}) {
  const f = fixture(t);
  const bin = path.join(f.base, 'bin');
  fs.writeFileSync(path.join(bin, 't3'), U4_T3, { mode: 0o755 });
  const put = (n, v) => fs.writeFileSync(path.join(bin, n), JSON.stringify(v));
  const get = (n) => JSON.parse(fs.readFileSync(path.join(bin, n), 'utf8'));
  put('config.json', { u4, messages: {} });
  put('threads.json', threads);
  const worktree = path.join(f.dir, 'worktree');
  assert.equal(spawnSync('git', ['init', '-q', worktree]).status, 0);
  assert.equal(spawnSync('git', ['-C', worktree, 'remote', 'add', 'origin', 'https://github.com/other/proj.git']).status, 0);
  put('worktree.json', worktree);
  const cp = path.join(f.home, '.himmel', 'state', 'cp');
  const handover = path.join(f.dir, 'handover');
  fs.mkdirSync(cp, { recursive: true });
  fs.mkdirSync(path.join(handover, 'u', 'repo', 'verdicts', 'q'), { recursive: true });
  fs.mkdirSync(path.join(handover, '.locks', 'go'), { recursive: true });
  fs.writeFileSync(path.join(cp, 'chief-target.json'), '{"chiefs":{}}');
  sh(path.join(f.dir, 'bin', 'gh'), `case "$*" in *--repo*github.com/other/proj*) cat "${path.join(f.dir, 'repo.json')}" ;; search*) cat "${path.join(f.dir, 'search.json')}" ;; *) cat "${path.join(f.dir, 'prs.json')}" ;; esac`);
  const setRepoPrs = (v) => fs.writeFileSync(path.join(f.dir, 'repo.json'), JSON.stringify(v));
  setRepoPrs([]);
  const setPrs = (v) => fs.writeFileSync(path.join(f.dir, 'prs.json'), JSON.stringify(v));
  const setSearch = (v) => fs.writeFileSync(path.join(f.dir, 'search.json'), JSON.stringify(v));
  setPrs([]);
  setSearch([]);
  let covered = null;
  Object.assign(f.deps, {
    now: () => NOW,
    handoverRoot: handover,
    ingest: async () => ({ live: true, covered: new Set(covered || get('threads.json').map((x) => x.threadId)) }),
    pendingMs: 0,
  });
  const planDir = path.join(f.home, '.himmel', 'state', 't3-compact');
  const planFile = () => path.join(planDir, fs.readdirSync(planDir).find((n) => n.startsWith('plan-')));
  const plan = () => JSON.parse(fs.readFileSync(planFile(), 'utf8'));
  const threadCalls = () => {
    const log = path.join(bin, 'calls.log');
    return fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n') : [];
  };
  return Object.assign(f, {
    put, get, cp, handover, setPrs, setRepoPrs, setSearch, worktree, planFile, plan, threadCalls,
    cover: (ids) => { covered = ids; },
    ids: () => plan().threads.map((x) => x.threadId),
    apply: (over = {}) => f.run(['apply', '--plan', over.plan || planFile(), '--confirm', over.sha || plan().sha256]),
    deletes: () => threadCalls().filter((c) => c.startsWith('t3 thread delete ')).map((c) => c.split(' ').pop()),
    report: () => JSON.parse(f.text().split('\n').filter((l) => l.startsWith('{"deleted"')).pop()),
  });
}

test('plan keeps only long-settled childless leaves and reads both U4 list flags', async (t) => {
  const f = u4Fixture(t, { threads: [
    root(),
    thread('top', { parentThreadId: null, relationshipToParent: null }),
    thread('leaf'),
    thread('has-fork'), thread('fork-child', { parentThreadId: 'has-fork', relationshipToParent: 'fork', settled: false, settledAt: null }),
    thread('has-sub'), thread('sub-child', { parentThreadId: 'has-sub', settled: false, settledAt: null }),
    thread('orphan', { parentThreadId: 'gone' }),
    thread('unsettled', { settled: false, settledAt: null }),
    thread('settled-179', { settledAt: daysAgo(179) }),
    thread('active-179', { updatedAt: daysAgo(179) }),
    thread('idle-181', { settledAt: daysAgo(181), updatedAt: daysAgo(181) }),
    thread('open-pr', { openPullRequestCount: 1 }),
    thread('background', { pendingBackgroundTasks: [{}] }),
  ] });
  assert.equal(await f.run(['plan']), 0, f.text());
  assert.deepEqual(f.ids(), ['leaf', 'idle-181']);
  assert.equal(f.threadCalls().some((c) => /thread list .*--all-projects --include-subagents --json/.test(c)), true);
  assert.equal(f.plan().applicable, true);
  assert.match(f.text(), new RegExp(f.plan().sha256));
  for (const source of ['chief-target.json', 'open PR bodies', 'fleet.json', 'GO locks', 'verdict files', 'ingest']) assert.match(f.text(), new RegExp(source));
  assert.deepEqual(f.deletes(), []);
});

for (const [name, seed] of [
  ['chief-target.json', (f) => fs.writeFileSync(path.join(f.cp, 'chief-target.json'), '{"threadId":"leaf"}')],
  ['an open PR body', (f) => f.setPrs([{ number: 1, body: 'thread leaf' }])],
  ['an open PR body in another repository', (f) => f.setSearch([{ number: 9, body: 'thread leaf' }])],
  ['a verdict file also reachable through an earlier symlink', (f) => {
    fs.writeFileSync(path.join(f.handover, 'u', 'repo', 'verdicts', 'q', 'v.md'), 'leaf');
    fs.symlinkSync(path.join(f.handover, 'u', 'repo', 'verdicts', 'q'), path.join(f.handover, 'a-link'));
  }],
  ['a GO lock also reachable through a symlink under .locks', (f) => {
    fs.writeFileSync(path.join(f.handover, '.locks', 'go', '1.abc'), 'leaf');
    fs.symlinkSync('go', path.join(f.handover, '.locks', 'a-link'));
  }],
  ['a GO lock under a .locks that an earlier symlink also points to', (f) => {
    fs.writeFileSync(path.join(f.handover, '.locks', 'go', '1.abc'), 'leaf');
    fs.symlinkSync('.locks', path.join(f.handover, '.a-link'));
  }],
  ['a verdict file reachable only through a symlink to a directory outside the root', (f) => {
    const out = path.join(f.dir, 'outside', 'verdicts');
    fs.mkdirSync(out, { recursive: true });
    fs.writeFileSync(path.join(out, 'v.md'), 'leaf');
    fs.symlinkSync(path.dirname(out), path.join(f.handover, 'u', 'linked'));
  }],
  ['a fleet manifest that is a symlink to a file', (f) => {
    fs.writeFileSync(path.join(f.dir, 'manifest'), '{"t":"leaf"}');
    fs.symlinkSync(path.join(f.dir, 'manifest'), path.join(f.handover, 'u', 'x.fleet.json'));
  }],
  ['an open PR body while GIT_COMMON_DIR and other GIT_* overrides are inherited', (f) => {
    Object.assign(f.deps.env, { GIT_COMMON_DIR: '/some/other/repo/.git', GIT_WORK_TREE: '/some/other/repo', GIT_CONFIG_COUNT: '1', GIT_CONFIG_GLOBAL: '/some/other/config' });
    sh(path.join(f.dir, 'bin', 'gh'), `if [ -z "$GIT_COMMON_DIR$GIT_WORK_TREE$GIT_CONFIG_COUNT$GIT_CONFIG_GLOBAL" ] && [ "$1" = pr ]; then echo '[{"number":1,"body":"leaf"}]'; else echo '[]'; fi`);
  }],
  ['an open PR body while GH_REPO names another repository', (f) => {
    f.deps.env.GH_REPO = 'other/repo';
    sh(path.join(f.dir, 'bin', 'gh'), `if [ -z "$GH_REPO" ] && [ "$1" = pr ]; then echo '[{"number":1,"body":"leaf"}]'; else echo '[]'; fi`);
  }],
  ['an open PR body while GIT_DIR points elsewhere', (f) => {
    f.deps.env.GIT_DIR = path.join(f.dir, 'other.git');
    sh(path.join(f.dir, 'bin', 'gh'), `if [ -z "$GIT_DIR" ] && [ "$1" = pr ]; then echo '[{"number":1,"body":"leaf"}]'; else echo '[]'; fi`);
  }],
  ['a fleet manifest', (f) => fs.writeFileSync(path.join(f.handover, 'u', 'repo', 'x.fleet.json'), '{"t":"leaf"}')],
  ['a GO lock', (f) => fs.writeFileSync(path.join(f.handover, '.locks', 'go', '1.abc'), 'leaf')],
  ['a verdict file', (f) => fs.writeFileSync(path.join(f.handover, 'u', 'repo', 'verdicts', 'q', 'v.md'), 'leaf')],
  ['an ingest that has not covered it', (f) => f.cover(['parent'])],
]) {
  test(`plan excludes a thread named by ${name}`, async (t) => {
    const f = u4Fixture(t);
    seed(f);
    assert.equal(await f.run(['plan']), 0, f.text());
    assert.deepEqual(f.ids(), []);
  });
}

for (const [name, seed] of [
  ['.locks -> .', (f) => {
    fs.rmSync(path.join(f.handover, '.locks'), { recursive: true });
    fs.symlinkSync('.', path.join(f.handover, '.locks'));
    fs.mkdirSync(path.join(f.handover, 'go'));
    fs.writeFileSync(path.join(f.handover, 'go', 'lease.json'), '{"threadId":"leaf"}');
  }],
  ['.locks/go -> .', (f) => {
    fs.rmdirSync(path.join(f.handover, '.locks', 'go'));
    fs.symlinkSync('.', path.join(f.handover, '.locks', 'go'));
  }],
  ['verdicts -> .', (f) => fs.symlinkSync('.', path.join(f.handover, 'u', 'verdicts'))],
  ['a link back to an ancestor directory', (f) => fs.symlinkSync('..', path.join(f.handover, 'u', 'repo', 'up'))],
  ['.locks/go/.git -> ../..', (f) => fs.symlinkSync('../..', path.join(f.handover, '.locks', 'go', '.git'))],
]) {
  test(`plan and apply refuse a handover symlink cycle: ${name}`, async (t) => {
    const f = u4Fixture(t);
    assert.equal(await f.run(['plan']), 0, f.text());
    seed(f);
    assert.equal(await f.apply(), 1, f.text());
    assert.match(f.text(), /symlink cycle/);
    assert.deepEqual(f.deletes(), []);
    fs.rmSync(f.planFile());
    assert.equal(await f.run(['plan']), 1, f.text());
    assert.throws(() => f.planFile());
  });
}

for (const [name, seed] of [
  ['chief-target.json is missing',(f) => fs.rmSync(path.join(f.cp, 'chief-target.json'))],
  ['gh fails', (f) => sh(path.join(f.dir, 'bin', 'gh'), 'exit 1')],
  ['the handover root is missing', (f) => { f.deps.handoverRoot = path.join(f.dir, 'nope'); }],
  ['a list item lacks a field', (f) => f.put('threads.json', [{ threadId: 'leaf' }])],
]) {
  test(`plan refuses and writes nothing when ${name}`, async (t) => {
    const f = u4Fixture(t);
    seed(f);
    assert.equal(await f.run(['plan']), 1, f.text());
    assert.throws(() => f.planFile());
  });
}

test('a plan made without a live ingest is not applicable and apply refuses it', async (t) => {
  const f = u4Fixture(t);
  delete f.deps.ingest;
  assert.equal(await f.run(['plan']), 0, f.text());
  assert.equal(f.plan().applicable, false);
  assert.match(f.text(), /NOT APPLICABLE/);
  assert.equal(await f.apply(), 1);
  assert.deepEqual(f.deletes(), []);
});

test('apply refuses an empty plan once the store is gone', async (t) => {
  const f = u4Fixture(t, { threads: [root()] });
  await f.run(['plan']);
  assert.deepEqual(f.ids(), []);
  assert.equal(f.plan().applicable, true);
  delete f.deps.ingest;
  assert.equal(await f.apply(), 1);
  assert.match(f.report().halted_reason, /store is removed/);
});

test('apply deletes through the CLI and reads completion from the list', async (t) => {
  const f = u4Fixture(t);
  await f.run(['plan']);
  assert.equal(await f.apply(), 0, f.text());
  assert.deepEqual(f.deletes(), ['leaf']);
  assert.deepEqual(f.report(), { deleted: ['leaf'], skipped: [], pending: [], halted_reason: null });
});

test('apply refuses a wrong sha, an edited plan and a plan older than 1 h', async (t) => {
  const f = u4Fixture(t);
  await f.run(['plan']);
  assert.equal(await f.apply({ sha: 'abc' }), 1);
  const edited = f.plan();
  edited.threads.push({ threadId: 'parent' });
  const other = path.join(f.dir, 'edited.json');
  fs.writeFileSync(other, JSON.stringify(edited));
  assert.equal(await f.apply({ plan: other }), 1);
  f.deps.now = () => NOW + 3600001;
  assert.equal(await f.apply(), 1);
  assert.deepEqual(f.deletes(), []);
});

for (const [name, change, why] of [
  ['its show output changed by a PR link only', (f) => f.put('threads.json', f.get('threads.json').map((x) => (x.threadId === 'leaf' ? { ...x, pullRequests: ['#1'] } : x))), /changed/],
  ['it gained a message', (f) => f.put('config.json', { u4: true, messages: { leaf: ['hi'] } }), /changed/],
  ['it gained a child', (f) => f.put('threads.json', [...f.get('threads.json'), thread('new', { parentThreadId: 'leaf' })]), /leaf rule/],
  ['it left the list', (f) => f.put('threads.json', [root()]), /not listed/],
  ['an open PR now names it', (f) => f.setPrs([{ number: 2, body: 'leaf' }]), /named by/],
]) {
  test(`apply skips a thread when ${name}`, async (t) => {
    const f = u4Fixture(t);
    await f.run(['plan']);
    change(f);
    assert.equal(await f.apply(), 0, f.text());
    assert.deepEqual(f.deletes(), []);
    assert.match(f.report().skipped[0].reason, why);
  });
}

const leaves = (n) => [root(), ...Array.from({ length: n }, (_, i) => thread(`leaf-${i}`))];

test('apply stops at 50 deletes', async (t) => {
  const f = u4Fixture(t, { threads: leaves(52) });
  await f.run(['plan']);
  assert.equal(await f.apply(), 0, f.text());
  assert.equal(f.deletes().length, 50);
  assert.equal(f.report().deleted.length, 50);
});

test('apply halts at the first failed delete and at a bad list', async (t) => {
  const f = u4Fixture(t, { threads: leaves(3) });
  await f.run(['plan']);
  f.put('config.json', { u4: true, messages: {}, failDelete: 'leaf-1' });
  assert.equal(await f.apply(), 1);
  assert.deepEqual(f.report().deleted, ['leaf-0']);
  assert.match(f.report().halted_reason, /leaf-1/);
  assert.deepEqual(f.deletes(), ['leaf-0', 'leaf-1']);
  f.put('threads.json', [{ threadId: 'leaf-2' }]);
  assert.equal(await f.apply(), 1);
  assert.match(f.report().halted_reason, /missing/);
  assert.deepEqual(f.deletes(), ['leaf-0', 'leaf-1']);
});

test('apply re-reads the exclusion sources before each delete', async (t) => {
  const f = u4Fixture(t, { threads: leaves(2) });
  await f.run(['plan']);
  f.put('config.json', { u4: true, messages: {}, lockOnDelete: path.join(f.handover, '.locks', 'go', '2.def'), lockText: 'leaf-1' });
  assert.equal(await f.apply(), 0, f.text());
  assert.deepEqual(f.deletes(), ['leaf-0']);
  assert.match(f.report().skipped[0].reason, /named by GO locks/);
});

test('apply asks the ingest again and does not trust the plan', async (t) => {
  const f = u4Fixture(t);
  await f.run(['plan']);
  f.cover(['parent']);
  assert.equal(await f.apply(), 0, f.text());
  assert.match(f.report().skipped[0].reason, /ingest/);
  f.deps.ingest = async () => ({ live: false, reason: 'no-store', covered: new Set() });
  assert.equal(await f.apply(), 1);
  assert.match(f.report().halted_reason, /ingest is not live/);
  assert.deepEqual(f.deletes(), []);
});

test('a delete whose verification list fails is reported as pending', async (t) => {
  const f = u4Fixture(t);
  await f.run(['plan']);
  f.put('config.json', { u4: true, messages: {}, failListAfterDelete: true });
  assert.equal(await f.apply(), 1);
  assert.deepEqual(f.report().pending, ['leaf']);
  assert.deepEqual(f.report().deleted, []);
});

test('a thread still listed after delete is pending, not deleted', async (t) => {
  const f = u4Fixture(t);
  await f.run(['plan']);
  f.put('config.json', { u4: true, messages: {}, keep: 'leaf' });
  assert.equal(await f.apply(), 0, f.text());
  assert.deepEqual(f.report(), { deleted: [], skipped: [], pending: ['leaf'], halted_reason: null });
});

for (const [name, seed] of [
  ['its repository list is unavailable', (f) => fs.rmSync(path.join(f.dir, 'repo.json'))],
  ['it has no worktree path', (f) => f.put('threads.json', [root(), thread('leaf', { worktreePath: null })])],
  ['its worktree is gone', (f) => fs.rmSync(f.worktree, { recursive: true })],
  ['its worktree has no remote', (f) => spawnSync('git', ['-C', f.worktree, 'remote', 'remove', 'origin'])],
  ['its worktree path is only a directory inside a checkout', (f) => {
    fs.mkdirSync(path.join(f.worktree, 'sub'));
    f.put('threads.json', [root(), thread('leaf', { worktreePath: path.join(f.worktree, 'sub') })]);
  }],
  ['an open PR in its repository names it', (f) => f.setRepoPrs([{ number: 3, body: 'thread leaf' }])],
  ['its repository list has a pull request without a body', (f) => f.setRepoPrs([{ number: 3 }])],
]) {
  test(`plan leaves out, and apply skips, a thread when ${name}`, async (t) => {
    const planned = u4Fixture(t);
    seed(planned);
    assert.equal(await planned.run(['plan']), 0, planned.text());
    assert.deepEqual(planned.ids(), []);
    assert.match(planned.text(), /left out: leaf \((unverified-repo-prs|named by an open PR)/);
    const f = u4Fixture(t);
    assert.equal(await f.run(['plan']), 0, f.text());
    assert.deepEqual(f.ids(), ['leaf']);
    seed(f);
    assert.equal(await f.apply(), 0, f.text());
    assert.deepEqual(f.deletes(), []);
    assert.match(f.report().skipped[0].reason, /unverified-repo-prs|named by an open PR|show output changed/);
  });
}

for (const blank of ['', '   ']) {
  test(`plan leaves out, and apply skips, a thread whose worktree path is ${JSON.stringify(blank)}, even from inside a checkout`, async (t) => {
    const f = u4Fixture(t);
    assert.equal(await f.run(['plan']), 0, f.text());
    f.put('threads.json', [root(), thread('leaf', { worktreePath: blank })]);
    const cwd = process.cwd();
    t.after(() => process.chdir(cwd));
    process.chdir(f.worktree);
    assert.equal(await f.apply(), 0, f.text());
    assert.deepEqual(f.deletes(), []);
    assert.equal(f.report().skipped[0].reason, 'unverified-repo-prs');
    fs.rmSync(f.planFile());
    assert.equal(await f.run(['plan']), 0, f.text());
    assert.deepEqual(f.ids(), []);
  });
}

for (const [name, set] of [['the current repository', 'setPrs'], ['the search', 'setSearch']]) {
  test(`plan refuses when ${name} lists a pull request without a body`, async (t) => {
    const f = u4Fixture(t);
    f[set]([{ number: 1, body: null }]);
    assert.equal(await f.run(['plan']), 1, f.text());
    assert.throws(() => f.planFile());
  });
}

test('a remote URL with a space is kept whole and leaves the thread unverified, never read as team/project', async (t) => {
  const f = u4Fixture(t);
  assert.equal(await f.run(['plan']), 0, f.text());
  assert.equal(spawnSync('git', ['-C', f.worktree, 'remote', 'set-url', 'origin', 'team/project archive']).status, 0);
  sh(path.join(f.dir, 'bin', 'gh'), `if [ "$3" = --repo ] && [ "$4" != team/project ]; then exit 1; fi; echo '[]'`);
  assert.equal(await f.apply(), 0, f.text());
  assert.deepEqual(f.deletes(), []);
  assert.equal(f.report().skipped[0].reason, 'unverified-repo-prs');
  fs.rmSync(f.planFile());
  assert.equal(await f.run(['plan']), 0, f.text());
  assert.deepEqual(f.ids(), []);
});

for (const [name, url] of [['an embedded newline', 'team/project\nteam/project'], ['no value', '']]) {
  test(`a remote URL with ${name} leaves the thread unverified`, async (t) => {
    const f = u4Fixture(t);
    assert.equal(await f.run(['plan']), 0, f.text());
    assert.equal(spawnSync('git', ['-C', f.worktree, 'config', 'remote.origin.url', url]).status, 0);
    sh(path.join(f.dir, 'bin', 'gh'), `echo '[]'`);
    assert.equal(await f.apply(), 0, f.text());
    assert.deepEqual(f.deletes(), []);
    assert.equal(f.report().skipped[0].reason, 'unverified-repo-prs');
    fs.rmSync(f.planFile());
    assert.equal(await f.run(['plan']), 0, f.text());
    assert.deepEqual(f.ids(), []);
  });
}

test('a remote URL rewritten to nothing beside a valid one leaves the thread unverified', async (t) => {
  const f = u4Fixture(t);
  assert.equal(await f.run(['plan']), 0, f.text());
  const git = (...args) => assert.equal(spawnSync('git', ['-C', f.worktree, ...args]).status, 0);
  git('remote', 'add', 'backup', 'https://github.com/other/second.git');
  git('config', 'url..insteadOf', 'https://github.com/other/proj.git');
  sh(path.join(f.dir, 'bin', 'gh'), `echo '[]'`);
  assert.equal(await f.apply(), 0, f.text());
  assert.deepEqual(f.deletes(), []);
  assert.equal(f.report().skipped[0].reason, 'unverified-repo-prs');
  fs.rmSync(f.planFile());
  assert.equal(await f.run(['plan']), 0, f.text());
  assert.deepEqual(f.ids(), []);
});

test('a remote URL rewritten to a relative path beside a valid one leaves the thread unverified', async (t) => {
  const f = u4Fixture(t);
  assert.equal(await f.run(['plan']), 0, f.text());
  const git = (...args) => assert.equal(spawnSync('git', ['-C', f.worktree, ...args]).status, 0);
  git('remote', 'add', 'backup', 'https://github.com/other/second.git');
  git('config', 'url.team/.insteadOf', 'mirror:');
  git('remote', 'set-url', 'origin', 'mirror:project');
  sh(path.join(f.dir, 'bin', 'gh'), `echo '[]'`);
  assert.equal(await f.apply(), 0, f.text());
  assert.deepEqual(f.deletes(), []);
  assert.equal(f.report().skipped[0].reason, 'unverified-repo-prs');
  fs.rmSync(f.planFile());
  assert.equal(await f.run(['plan']), 0, f.text());
  assert.deepEqual(f.ids(), []);
});

for (const url of ['https://:443/team/project', 'https://user@/team/project', 'https:///team/project', 'git@[]:team/project', 'ssh://%2Fteam/project']) {
  test(`a remote URL ${url}, with no host, beside a valid one leaves the thread unverified`, async (t) => {
    const f = u4Fixture(t);
    assert.equal(await f.run(['plan']), 0, f.text());
    const git = (...args) => assert.equal(spawnSync('git', ['-C', f.worktree, ...args]).status, 0);
    git('remote', 'add', 'backup', 'https://github.com/other/second.git');
    git('remote', 'set-url', 'origin', url);
    sh(path.join(f.dir, 'bin', 'gh'), `echo '[]'`);
    assert.equal(await f.apply(), 0, f.text());
    assert.deepEqual(f.deletes(), []);
    assert.equal(f.report().skipped[0].reason, 'unverified-repo-prs');
    fs.rmSync(f.planFile());
    assert.equal(await f.run(['plan']), 0, f.text());
    assert.deepEqual(f.ids(), []);
  });
}

test('apply checks the repository and the planned output against one show snapshot', async (t) => {
  const f = u4Fixture(t);
  assert.equal(await f.run(['plan']), 0, f.text());
  const shows = () => f.threadCalls().filter((c) => c.startsWith('t3 thread show ')).length;
  const before = shows();
  assert.equal(await f.apply(), 0, f.text());
  assert.equal(shows() - before, 1);
  assert.deepEqual(f.deletes(), ['leaf']);
});
