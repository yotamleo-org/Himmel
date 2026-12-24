#!/usr/bin/env node
// standalone-cli: operator — locked, size-bounded line append by hand; log-append.sh runs it when python3 is absent, and test-log-append-parity.sh holds it byte-identical with log_append.py
import fs from 'node:fs';
import path from 'node:path';

const usage = () => {
  process.stderr.write('usage: log-append.mjs [--max-bytes N] [--] FILE LINE\n');
  process.stderr.write('  append LINE to FILE under FILE.lock; past N bytes FILE rotates to FILE.1 (N=0: never)\n');
  process.stderr.write('  exit 0 ok, 2 refused (symlink or not a regular file), 64 usage, 1 failure\n');
  process.exit(64);
};
const refuse = (p) => { process.stderr.write(`log-append: refusing ${p} (symlink or not a regular file)\n`); process.exit(2); };
const fail = (m) => { process.stderr.write(`log-append: ${m}\n`); process.exit(1); };
const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const quietly = (fn) => { try { fn(); return true; } catch { return false; } };

const args = process.argv.slice(2);
let max = '0';
while (args.length) {
  const a = args[0];
  if (a === '--max-bytes') { if (args.length < 2) usage(); max = args[1]; args.splice(0, 2); }
  else if (a.startsWith('--max-bytes=')) { max = a.slice(12); args.shift(); }
  else if (a === '--') { args.shift(); break; }
  else if (a.startsWith('-') && a.length > 1) usage();
  else break;
}
if (args.length !== 2) usage();
const [file, line] = args;
if (!file || !/^[0-9]+$/.test(max) || max.length > 15 || line.includes('\n')) usage();
const maxBytes = Number(max);

const lstat = (p, opts) => { try { return fs.lstatSync(p, opts); } catch { return null; } };
const ownerFiles = (d = lock) => { try { return fs.readdirSync(d).filter((n) => /^p\./.test(n)); } catch { return []; } };
const hasOwner = (d) => ownerFiles(d).some((n) => /^p\.[0-9]+$/.test(n));
const sweep = (aside) => {
  if (quietly(() => fs.rmdirSync(lock)) || hasOwner(lock)) return;
  if (!quietly(() => fs.renameSync(lock, aside))) return;
  const st = lstat(aside);
  if (st && st.isDirectory() && hasOwner(aside)) quietly(() => fs.renameSync(aside, lock));
};

const dir = path.dirname(file);
if (!fs.statSync(dir, { throwIfNoEntry: false })) {
  try { fs.mkdirSync(dir, { recursive: true, mode: 0o700 }); } catch (e) { if (!fs.existsSync(dir)) fail(`cannot create ${dir}: ${e.message}`); }
}

const lock = `${file}.lock`;
const rot = `${file}.1`;
const tmp = `${file}.new.${process.pid}`;
const bak = `${file}.bak.${process.pid}`;
const mineP = `${lock}/p.${process.pid}`;
let mine = false;
const release = () => {
  fs.rmSync(tmp, { force: true });
  if (mine) {
    mine = false;
    fs.rmSync(mineP, { force: true });
    quietly(() => fs.rmdirSync(lock));
  }
};
process.on('exit', release);
for (const [sig, code] of [['SIGHUP', 129], ['SIGINT', 130], ['SIGTERM', 143]]) process.on(sig, () => process.exit(code));
process.on('SIGXFSZ', () => {});

const alive = (pid) => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };
const deadline = Date.now() + 30000;
let nopid = 0;
let stale = 0;
let errs = 0;
for (;;) {
  if (Date.now() >= deadline) fail(`timed out on lock ${lock}`);
  let made = false;
  try { fs.mkdirSync(lock, { mode: 0o700 }); made = true; } catch (e) {
    if (e.code !== 'EEXIST' && !lstat(lock) && ++errs > 5) fail(`cannot create lock ${lock}`);
  }
  if (made) {
    const claimed = quietly(() => fs.writeFileSync(mineP, `${process.pid}\n`, { flag: 'wx', mode: 0o600 }));
    if (claimed) {
      mine = true;
      if (ownerFiles().length === 1) break;
      mine = false;
      fs.rmSync(mineP, { force: true });
    } else {
      quietly(() => { fs.rmSync(mineP, { force: true }); fs.rmdirSync(lock); });
    }
    sleep(20);
    continue;
  }
  const st = lstat(lock);
  if (st && (st.isSymbolicLink() || !st.isDirectory())) refuse(lock);
  if (st) {
    const owner = ownerFiles().map((n) => n.slice(2)).find((n) => /^[0-9]+$/.test(n));
    if (owner === undefined) {
      nopid += 1;
      if (nopid > 150) {
        nopid = 0;
        stale += 1;
        sweep(`${lock}.stale.${process.pid}.${stale}`);
        continue;
      }
    } else {
      nopid = 0;
      if (!alive(Number(owner))) {
        quietly(() => { fs.unlinkSync(`${lock}/p.${owner}`); fs.rmdirSync(lock); });
        continue;
      }
    }
  }
  sleep(20);
}

const NO_LINK = new Set(['EPERM', 'ENOTSUP', 'EOPNOTSUPP', 'EXDEV', 'ENOSYS']);
const { O_RDONLY, O_WRONLY, O_APPEND, O_CREAT, O_EXCL, O_NOFOLLOW, O_NONBLOCK } = fs.constants;
const stillLocked = () => { if (!lstat(mineP)) fail(`lost lock ${lock}`); };
const writeAll = (fd, body) => {
  let off = 0;
  while (off < body.length) off += fs.writeSync(fd, body, off);
};
const copyNew = (src, dst) => {
  const sfd = fs.openSync(src, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
  try {
    if (!fs.fstatSync(sfd).isFile()) throw Object.assign(new Error(`not a regular file: ${src}`), { code: 'EINVAL' });
    const tfd = fs.openSync(dst, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600);
    try {
      const buf = Buffer.alloc(65536);
      for (let n = fs.readSync(sfd, buf); n > 0; n = fs.readSync(sfd, buf)) writeAll(tfd, buf.subarray(0, n));
    } catch (e) {
      const made = fs.fstatSync(tfd, { bigint: true });
      fs.closeSync(tfd);
      if (same(made, lstat(dst, { bigint: true }))) fs.rmSync(dst, { force: true });
      throw e;
    }
    fs.closeSync(tfd);
  } finally {
    fs.closeSync(sfd);
  }
  quietly(() => fs.unlinkSync(src));
};
const place = (src, dst) => {
  try { fs.linkSync(src, dst); } catch (e) {
    if (!NO_LINK.has(e.code)) throw e;
    copyNew(src, dst);
  }
};
const same = (a, b) => a !== null && b !== null && a.dev === b.dev && a.ino === b.ino;
const dropBackup = () => {
  const b = lstat(bak, { bigint: true });
  return b === null || (same(b, lstat(rot, { bigint: true })) && quietly(() => fs.unlinkSync(bak)));
};

stillLocked();
for (const p of [file, rot]) {
  const st = lstat(p);
  if (st && (st.isSymbolicLink() || !st.isFile())) refuse(p);
}
const body = Buffer.from(`${line}\n`, 'utf8');
const cur = lstat(file);
const size = cur ? cur.size : 0;
if (maxBytes > 0 && size > 0 && size + body.length > maxBytes) {
  fs.rmSync(tmp, { force: true });
  try {
    const tfd = fs.openSync(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600);
    try { writeAll(tfd, body); } finally { fs.closeSync(tfd); }
  } catch (e) {
    fail(`cannot stage ${tmp}: ${e.message}`);
  }
  stillLocked();
  const kept = lstat(rot) !== null;
  if (kept) {
    try { place(rot, bak); } catch (e) { fail(`cannot keep the archive ${rot}: ${e.message}`); }
  }
  try { fs.renameSync(file, rot); } catch (e) {
    if (kept && !lstat(rot)) quietly(() => fs.renameSync(bak, rot));
    if (!dropBackup()) fail(`cannot rotate ${file}: ${e.message}; the archive is kept as ${bak}`);
    fail(`cannot rotate ${file}: ${e.message}`);
  }
  try { place(tmp, file); } catch (e) {
    if (quietly(() => place(rot, file))) {
      if (kept) quietly(() => fs.renameSync(bak, rot)); else fs.rmSync(rot, { force: true });
    }
    fail(`cannot replace ${file}: ${e.message}`);
  }
  fs.rmSync(bak, { force: true });
  process.exit(0);
}
let fd;
try {
  fd = fs.openSync(file, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600);
} catch (e) {
  if (e.code === 'ELOOP' || e.code === 'ENXIO') refuse(file);
  fail(`cannot open ${file}: ${e.message}`);
}
if (!fs.fstatSync(fd).isFile()) refuse(file);
try { writeAll(fd, body); } catch (e) { fail(`cannot append to ${file}: ${e.message}`); }
fs.closeSync(fd);
