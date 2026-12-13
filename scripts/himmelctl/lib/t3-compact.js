'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const readline = require('readline');
const { spawnSync } = require('child_process');
const { shellQuote } = require('./helpers.js');

const UNITS = ['himmel-ui.service', 'himmel-mcp-measurements.service', 'himmel-telemetry-ingest.timer', 'himmel-telemetry-ingest.service'];
const SIDECARS = ['-wal', '-shm'];
const U4 = 'needs t3 thread list --include-subagents --all-projects and t3 thread delete';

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

async function run(argv, deps = {}) {
  if (argv[0] === 'vacuum' && argv.length === 1) return vacuum(deps);
  if (argv[0] === 'plan' || argv[0] === 'apply') {
    console.error(`himmelctl t3-compact ${argv[0]}: ${U4}`);
    return 1;
  }
  console.error('usage: himmelctl t3-compact <vacuum|plan|apply>');
  return 2;
}

module.exports = { run };
