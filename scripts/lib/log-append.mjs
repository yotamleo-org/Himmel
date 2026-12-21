#!/usr/bin/env node
// standalone-cli: operator — locked, size-bounded line append by hand; test-log-append-parity.sh holds it byte-identical with log-append.sh and log_append.py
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

const lstat = (p) => { try { return fs.lstatSync(p); } catch { return null; } };

const dir = path.dirname(file);
if (!fs.statSync(dir, { throwIfNoEntry: false })) {
  try { fs.mkdirSync(dir, { recursive: true, mode: 0o700 }); } catch (e) { if (!fs.existsSync(dir)) fail(`cannot create ${dir}: ${e.message}`); }
}

const lock = `${file}.lock`;
const rot = `${file}.1`;
let mine = false;
const release = () => { if (mine) { mine = false; fs.rmSync(lock, { recursive: true, force: true }); } };
process.on('exit', release);
for (const [sig, code] of [['SIGHUP', 129], ['SIGINT', 130], ['SIGTERM', 143]]) process.on(sig, () => process.exit(code));

const alive = (pid) => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };
const deadline = Date.now() + 30000;
let nopid = 0;
let errs = 0;
for (;;) {
  try { fs.mkdirSync(lock, { mode: 0o700 }); break; } catch (e) {
    if (e.code !== 'EEXIST' && !lstat(lock) && ++errs > 5) fail(`cannot create lock ${lock}`);
  }
  const st = lstat(lock);
  if (st && (st.isSymbolicLink() || !st.isDirectory())) refuse(lock);
  if (st) {
    let owner = '';
    try { owner = fs.readFileSync(`${lock}/pid`, 'utf8').trim(); } catch { owner = ''; }
    let stale = false;
    if (!/^[0-9]+$/.test(owner)) { nopid += 1; stale = nopid > 150; }
    else stale = !alive(Number(owner));
    if (stale) {
      const dead = `${lock}.dead.${process.pid}`;
      let broke = false;
      try { fs.renameSync(lock, dead); broke = true; fs.rmSync(dead, { recursive: true, force: true }); } catch { nopid = 0; }
      nopid = 0;
      if (broke) continue;
    }
  }
  if (Date.now() >= deadline) fail(`timed out on lock ${lock}`);
  sleep(20);
}
mine = true;
fs.writeFileSync(`${lock}/pid`, `${process.pid}\n`);

for (const p of [file, rot]) {
  const st = lstat(p);
  if (st && (st.isSymbolicLink() || !st.isFile())) refuse(p);
}
const body = Buffer.from(`${line}\n`, 'utf8');
const cur = lstat(file);
const size = cur ? cur.size : 0;
if (maxBytes > 0 && size > 0 && size + body.length > maxBytes) fs.renameSync(file, rot);
let fd;
try {
  fd = fs.openSync(file, fs.constants.O_WRONLY | fs.constants.O_APPEND | fs.constants.O_CREAT | fs.constants.O_NOFOLLOW, 0o600);
} catch (e) {
  if (e.code === 'ELOOP') refuse(file);
  fail(`cannot open ${file}: ${e.message}`);
}
if (!fs.fstatSync(fd).isFile()) refuse(file);
let off = 0;
while (off < body.length) off += fs.writeSync(fd, body, off);
fs.closeSync(fd);
