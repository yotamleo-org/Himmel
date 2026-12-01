import { lstat, mkdir, readdir, rename, unlink } from 'node:fs/promises';
import { constants } from 'node:fs';
import { join, resolve, dirname, parse } from 'node:path';
import { homedir } from 'node:os';
import { randomUUID } from 'node:crypto';
import * as zlib from 'node:zlib';
import { appendChained, readPast, commitCursor, chainHash, openChainFile, withChainLock } from '../../../../scripts/telegram/bus.ts';

export { readPast, commitCursor };
export const ROTATE_BYTES = 256 * 1024;
export const SESSION_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const initial = () => ({ k: 0, off: 0, n: 0, h: '' });

async function info(path) {
  try { return await lstat(path); } catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}

// kind 'private': himmel/bus and below, own uid and exactly 0700. kind
// 'shared': the XDG state home and himmel/, which other tools use too; owned by
// this uid or root and not group- or other-writable.
async function directory(path, kind = 'private') {
  const stat = await info(path);
  if (!stat?.isDirectory() || stat.isSymbolicLink()) throw new Error(`symlink or non-directory: ${path}`);
  if (kind === 'private' && (stat.uid !== process.getuid() || (stat.mode & 0o777) !== 0o700)) throw new Error(`unsafe directory permissions: ${path}`);
  if (kind === 'shared' && ((stat.uid !== process.getuid() && stat.uid !== 0) || (stat.mode & 0o022) !== 0)) throw new Error(`unsafe directory permissions: ${path}`);
}

export async function busRoot({ stateHome = process.env.XDG_STATE_HOME || join(homedir(), '.local/state') } = {}) {
  if (!stateHome.startsWith('/')) throw new Error('state home must be absolute');
  const root = join(resolve(stateHome), 'himmel/bus');
  const home = resolve(stateHome);
  let path = parse(root).root;
  for (const part of root.slice(path.length).split('/')) {
    path = join(path, part);
    const stat = await info(path);
    if (stat?.isSymbolicLink()) throw new Error(`symlink: ${path}`);
    if (!stat) await mkdir(path, { mode: 0o700 }).catch(error => { if (error.code !== 'EEXIST') throw error; });
    // Ancestors above the XDG state home (e.g. /tmp, /home) are not checked.
    // The state home and himmel/ are shared with other tools: owned and not
    // group/other-writable. Only himmel/bus and below must be private.
    const inside = path === home || path.startsWith(home + '/');
    await directory(path, path === root ? 'private' : inside ? 'shared' : 'none');
    if (await info(join(path, '.git'))) throw new Error(`bus root inside a git work tree: ${path}`);
  }
  for (const name of ['peers', 'log', 'cur', 'ack', 'lock']) {
    await mkdir(join(root, name), { mode: 0o700 }).catch(error => { if (error.code !== 'EEXIST') throw error; });
    await directory(join(root, name));
  }
  await mkdir(join(root, 'seen'), { mode: 0o700 }).catch(error => { if (error.code !== 'EEXIST') throw error; });
  return root;
}

async function paths(root, name) {
  if (!SESSION_NAME.test(name)) throw new Error('invalid session name');
  // Re-check on every operation, not just startup; a replaced root must fail.
  let path = resolve(root);
  while (true) {
    const stat = await info(path);
    if (stat?.isSymbolicLink()) throw new Error(`symlink: ${path}`);
    if (await info(join(path, '.git'))) throw new Error(`bus root inside a git work tree: ${path}`);
    if (dirname(path) === path) break;
    path = dirname(path);
  }
  await directory(dirname(dirname(root)), 'shared');
  await directory(dirname(root), 'shared');
  await directory(root);
  for (const dir of ['log', 'cur', 'lock']) await directory(join(root, dir));
  return { file: join(root, 'log', name + '.jsonl'), cursor: join(root, 'cur', name), lock: join(root, 'lock', name) };
}

async function bytes(path) {
  const handle = await openChainFile(path, constants.O_RDONLY);
  try { return await handle.readFile(); } finally { await handle.close(); }
}

async function create(path) {
  const handle = await openChainFile(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL);
  await handle.close();
}

async function segments(root, name) {
  const pattern = new RegExp(`^${name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\.(\\d+)\\.jsonl(?:\\.(zst|gz))?$`);
  const found = new Map();
  for (const file of await readdir(join(root, 'log'))) {
    const match = pattern.exec(file);
    if (!match) continue;
    const k = Number(match[1]);
    if (!Number.isSafeInteger(k) || k < 0) throw new Error('invalid segment number');
    if (!found.has(k)) found.set(k, []);
    found.get(k).push(join(root, 'log', file));
  }
  return [...found].sort((a, b) => a[0] - b[0]);
}

function tail(buf) {
  if (!buf.length) return { n: 0, h: '' };
  if (buf[buf.length - 1] !== 10) throw new Error('incomplete segment tail');
  return JSON.parse(buf.subarray(buf.lastIndexOf(10, buf.length - 2) + 1, buf.length - 1).toString('utf8'));
}

async function segment(files) {
  let data;
  for (const file of files) {
    const raw = await bytes(file);
    const decoded = file.endsWith('.zst') ? zlib.zstdDecompressSync(raw) : file.endsWith('.gz') ? zlib.gunzipSync(raw) : raw;
    if (data && !data.equals(decoded)) throw new Error('conflicting segment');
    data = decoded;
  }
  return data;
}

function validateCursor(cur) {
  if (!cur || typeof cur !== 'object' || Array.isArray(cur) || !Number.isSafeInteger(cur.k) || cur.k < 0 || !Number.isSafeInteger(cur.off) || cur.off < 0 || !Number.isSafeInteger(cur.n) || cur.n < 0 || typeof cur.h !== 'string' || (cur.n === 0 ? cur.h !== '' : !/^[0-9a-f]{64}$/.test(cur.h)) || (cur.halted !== undefined && (!Number.isSafeInteger(cur.halted) || cur.halted < 1))) {
    throw Object.assign(new Error('invalid bus cursor'), { code: 'BUS_CURSOR_INVALID' });
  }
  return cur;
}

function filesystemError(error) {
  return ['EACCES', 'EPERM', 'EIO', 'EMFILE', 'ENFILE', 'ELOOP'].includes(error.code) || /permissions|symlink/.test(error.message);
}

async function cursor(file) {
  let cur;
  try { cur = JSON.parse((await bytes(file)).toString('utf8')); }
  catch (error) {
    if (error.code === 'ENOENT') return initial();
    if (error instanceof SyntaxError) throw Object.assign(new Error('invalid bus cursor: unreadable JSON'), { code: 'BUS_CURSOR_INVALID' });
    throw error;
  }
  return validateCursor(cur);
}

export async function append(root, name, record) {
  const p = await paths(root, name);
  return appendChained(p.file, record, p.lock, async () => {
    const cur = await cursor(p.cursor);
    if (cur.halted) throw new Error(`log ${name} halted`);
    const closed = await segments(root, name);
    const k = closed.length ? closed.at(-1)[0] + 1 : 0;
    let live;
    try { live = await bytes(p.file); }
    catch (error) {
      if (error.code !== 'ENOENT') throw error;
      if (cur.k === k && cur.off > 0) throw new Error('committed live bytes missing');
      await create(p.file); live = Buffer.alloc(0);
    }
    if (cur.k === k && live.length < cur.off) throw new Error('committed live bytes truncated');
    if (live.length >= ROTATE_BYTES) {
      const plain = join(root, 'log', `${name}.${k}.jsonl`);
      if (await info(plain)) throw new Error('segment already exists');
      // The plain segment is recoverable if compression or a crash interrupts
      // rotation. Publish compressed bytes before removing that plain segment.
      await rename(p.file, plain);
      await create(p.file);
      const codec = zlib.zstdCompressSync ? 'zst' : 'gz';
      const compressed = codec === 'zst' ? zlib.zstdCompressSync(live) : zlib.gzipSync(live);
      const temp = plain + '.' + codec + '.tmp';
      const handle = await openChainFile(temp, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL);
      try { await handle.writeFile(compressed); } finally { await handle.close(); }
      await rename(temp, plain + '.' + codec);
      await unlink(plain);
      return tail(live);
    }
    return live.length ? tail(live) : closed.length ? tail(await segment(closed.at(-1)[1])) : { n: 0, h: '' };
  });
}

export async function read(root, name) {
  const p = await paths(root, name);
  return withChainLock(p.lock, async () => {
    let cur;
    try { cur = await cursor(p.cursor); }
    catch (error) {
      if (error.code !== 'BUS_CURSOR_INVALID') throw error;
      const next = { ...initial(), halted: 1 };
      await commitCursor(p.cursor, next);
      return { records: [], next, cursors: [], notice: `bus: log ${name} halted: ${error.message}; explicit unhalt replays from the beginning` };
    }
    if (cur.halted) return { records: [], next: cur, cursors: [] };
    const records = [], cursors = [];
    let next = { ...cur };
    try {
      const closed = await segments(root, name);
      const liveK = closed.length ? closed.at(-1)[0] + 1 : 0;
      const load = async k => {
        const found = closed.find(([n]) => n === k);
        if (found) return [found, await segment(found[1])];
        if (k !== liveK) throw new Error('cursor segment missing');
        try { return [undefined, await bytes(p.file)]; }
        catch (error) { if (error.code !== 'ENOENT') throw error; return [undefined, Buffer.alloc(0)]; }
      };
      let [selected, buf] = await load(cur.k);
      // One segment per batch bounds decompression independently of backlog.
      if (cur.off > buf.length) throw new Error('cursor beyond EOF');
      if (cur.off > 0 && buf[cur.off - 1] !== 10) throw new Error('cursor not on record boundary');
      if (selected && cur.off === buf.length) {
        next = { ...cur, k: cur.k + 1, off: 0 };
        [selected, buf] = await load(next.k);
      }
      while (next.off < buf.length) {
        // Verify each parsed record before reading the next: a malformed
        // later line must not hide an earlier break or its actual sequence.
        const batch = await readPast(buf, next, 1);
        if (!batch.records.length) throw new Error('incomplete log tail');
        const record = batch.records[0];
        if (record.n !== next.n + 1 || record.h !== chainHash(next.h, record)) throw new Error('chain mismatch');
        next = batch.next;
        records.push(record); cursors.push(next);
      }
      if (selected) next = { ...next, k: next.k + 1, off: 0 };
      return { records, next, cursors };
    } catch (error) {
      // Filesystem failures are retryable errors, not evidence of tampering.
      if (filesystemError(error)) throw error;
      const halted = next.n + 1;
      next = { ...cur, halted };
      await commitCursor(p.cursor, next);
      // Fail closed for this entire batch: nothing was emitted or delivered.
      // The delivery hook owns notifying the console, not this store primitive.
      return { records: [], next, cursors: [], notice: `bus: log ${name} chain broken at #${halted}` };
    }
  });
}

// Every record of a log from the start, chain-verified, independent of the
// delivery cursor and with no writes. A broken or unreadable log yields [].
export async function scan(root, name) {
  const p = await paths(root, name);
  return withChainLock(p.lock, () => scanBody(root, name, p));
}

async function scanBody(root, name, p) {
  const records = [];
  let state = initial();
  try {
    const bufs = [];
    for (const [, files] of await segments(root, name)) bufs.push(await segment(files));
    try { bufs.push(await bytes(p.file)); } catch (error) { if (error.code !== 'ENOENT') throw error; }
    for (const buf of bufs) {
      state = { ...state, off: 0 };
      while (state.off < buf.length) {
        const batch = await readPast(buf, state, 1);
        if (!batch.records.length) return [];
        const record = batch.records[0];
        if (record.n !== state.n + 1 || record.h !== chainHash(state.h, record)) return [];
        state = batch.next;
        records.push(record);
      }
    }
    return records;
  } catch { return []; }
}

export async function commit(root, name, next) {
  validateCursor(next);
  if (next.halted !== undefined) throw new Error('invalid bus cursor: delivery cannot halt a log');
  const p = await paths(root, name);
  return withChainLock(p.lock, async () => {
    const cur = await cursor(p.cursor);
    if (cur.halted) throw new Error(`log ${name} halted`);
    if (next.n < cur.n || next.k < cur.k || (next.k === cur.k && next.off < cur.off) || (next.n === cur.n && next.h !== cur.h)) throw new Error('stale delivery cursor');
    await commitCursor(p.cursor, next);
  });
}

// Explicit retry after repair; read still verifies the chain before delivery.
export async function unhalt(root, name) {
  const p = await paths(root, name);
  return withChainLock(p.lock, async () => {
    const cur = await cursor(p.cursor);
    const { halted, ...next } = cur;
    if (halted) await commitCursor(p.cursor, next);
    await directory(join(root, 'seen')).then(() => unlink(join(root, 'seen', name))).catch(() => {});
    return next;
  });
}

// Shared predicate for the wait CLI: a halted log never creates a hot loop.
export async function pending(root, name) {
  const p = await paths(root, name);
  return withChainLock(p.lock, () => pendingBody(root, name, p));
}

async function pendingBody(root, name, p) {
  let cur;
  try { cur = await cursor(p.cursor); }
  catch (error) { if (error.code === 'BUS_CURSOR_INVALID') return true; throw error; }
  if (cur.halted) return false;
  let closed;
  try { closed = await segments(root, name); }
  catch (error) {
    if (filesystemError(error)) throw error;
    // Invalid archive metadata wakes read() to persist the halt and notice.
    return true;
  }
  const selected = closed.find(([k]) => k === cur.k);
  if (selected) {
    for (const file of selected[1]) {
      const stat = await info(file);
      if (!stat?.isFile() || stat.isSymbolicLink() || stat.uid !== process.getuid() || (stat.mode & 0o777) !== 0o600) throw new Error(`unsafe file permissions: ${file}`);
    }
    return true;
  }
  const liveK = closed.length ? closed.at(-1)[0] + 1 : 0;
  let size = 0;
  try {
    const handle = await openChainFile(p.file, constants.O_RDONLY);
    try { size = (await handle.stat()).size; } finally { await handle.close(); }
  } catch (error) { if (error.code !== 'ENOENT') throw error; }
  // Shrinkage/missing bytes wake the reader too, so it can persist a halt.
  return liveK !== cur.k || size !== cur.off;
}

const above = (cur, n) => n > cur.n;

async function marks(cur, root, name) {
  try {
    await directory(join(root, 'seen'));
    const listed = JSON.parse((await bytes(join(root, 'seen', name))).toString('utf8'));
    if (!Array.isArray(listed) || !listed.every(n => Number.isSafeInteger(n) && n > 0)) return new Set();
    return new Set(listed.filter(n => above(cur, n)));
  } catch { return new Set(); }
}

export async function markRead(root, name, n) {
  try {
    const p = await paths(root, name);
    return await withChainLock(p.lock, async () => {
      const cur = await cursor(p.cursor);
      if (cur.halted) return false;
      if (!above(cur, n)) return true;
      const dir = join(root, 'seen');
      await mkdir(dir, { mode: 0o700 }).catch(error => { if (error.code !== 'EEXIST') throw error; });
      await directory(dir);
      const next = [...new Set([...await marks(cur, root, name), n])].sort((a, b) => a - b);
      const file = join(dir, name);
      const temp = `${file}.${randomUUID()}.tmp`;
      const handle = await openChainFile(temp, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL);
      try {
        try { await handle.writeFile(JSON.stringify(next)); } finally { await handle.close(); }
        await rename(temp, file);
      } catch (error) { await unlink(temp).catch(() => {}); throw error; }
      return true;
    });
  } catch { return false; }
}

export async function unread(root, name) {
  const p = await paths(root, name);
  return withChainLock(p.lock, () => unreadBody(root, name, p));
}

async function unreadBody(root, name, p) {
  let cur;
  try { cur = await cursor(p.cursor); }
  catch (error) {
    if (error.code !== 'BUS_CURSOR_INVALID') throw error;
    return { above: [], unmarked: [], newest: 0, broken: true };
  }
  if (cur.halted) return { above: [], unmarked: [], newest: 0, broken: false };
  const verified = await scanBody(root, name, p);
  const newest = verified.at(-1)?.n ?? 0;
  const past = verified.filter(rec => above(cur, rec.n));
  const broken = newest < cur.n || (cur.n === 0 && newest === 0 && await pendingBody(root, name, p));
  const seen = await marks(cur, root, name);
  return { above: past, unmarked: past.filter(rec => !seen.has(rec.n)), newest, broken };
}

async function stamp(root, name, p) {
  const files = [p.file, p.cursor, join(root, 'seen', name)];
  try {
    for (const [, segment] of await segments(root, name)) files.push(...segment);
  } catch { return randomUUID(); }
  const parts = [];
  for (const file of files) {
    try {
      const stat = await lstat(file);
      parts.push(`${file} ${stat.ino} ${stat.size} ${stat.mtimeMs}`);
    } catch (error) {
      if (error.code !== 'ENOENT') return randomUUID();
      parts.push(`${file} none`);
    }
  }
  return parts.join('\n');
}

export async function wake(root, name, prev) {
  const p = await paths(root, name);
  return withChainLock(p.lock, async () => {
    if (!await pendingBody(root, name, p)) return { wake: false, scanned: false };
    const current = await stamp(root, name, p);
    if (prev?.stamp === current) return { wake: prev.wake, stamp: current, scanned: false };
    const { unmarked, broken } = await unreadBody(root, name, p);
    return { wake: unmarked.length > 0 || broken, stamp: current, scanned: true };
  });
}
