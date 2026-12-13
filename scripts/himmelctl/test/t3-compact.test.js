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

test('plan and apply exit 1 with the U4 message', () => {
  for (const argv of [['plan'], ['apply', '--plan', 'x.json', '--confirm', 'abc']]) {
    const r = spawnSync(process.execPath, [BIN, 't3-compact', ...argv], { encoding: 'utf8' });
    assert.equal(r.status, 1, r.stderr);
    assert.match(r.stderr, /needs t3 thread list --include-subagents --all-projects and t3 thread delete/);
  }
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
  assert.match(calls[start], /himmel-telemetry-ingest\.timer/);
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
