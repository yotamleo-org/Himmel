#!/usr/bin/env node
import { createHash, randomBytes } from 'node:crypto';
import { once } from 'node:events';
import {
  closeSync, createReadStream, createWriteStream, fsyncSync, lstatSync,
  openSync, readdirSync, readSync, realpathSync, renameSync, rmSync, unlinkSync,
} from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { Writable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';
import { createGunzip, createGzip } from 'node:zlib';
import { chainLogPaths } from '../eval/worker-digest/chain-incidents.mjs';

const PLAIN_DAYS = 8;
const RETENTION_DAYS = 90;
const DAY_MS = 86400000;
const DEFAULT_PART_BYTES = 64 * 1024 * 1024;
const SCAN_CHUNK = 64 * 1024;
const SCAN_CAP = 4 * 1024 * 1024;
const PIECE_TAIL_RE = /^(\d{4}-\d{2}-\d{2})_(\d{4}-\d{2}-\d{2})\.([0-9a-z]+-\d+-\d+)(?:\.p(\d{4,})\.jsonl\.gz|\.jsonl)$/;
let cutSeq = 0;

const utcDayOf = (ms) => new Date(ms).toISOString().slice(0, 10);
const dayMs = (day) => Date.parse(`${day}T00:00:00Z`);
const isValidDay = (s) => Number.isFinite(dayMs(s)) && utcDayOf(dayMs(s)) === s;
const dayDiff = (a, b) => Math.round((dayMs(b) - dayMs(a)) / DAY_MS);
const shiftDay = (day, delta) => utcDayOf(dayMs(day) + delta * DAY_MS);
const hookLogStem = (p) => { const b = basename(p); return b.endsWith('.jsonl') ? b.slice(0, -6) : b; };
const unlinkIfPresent = (p) => { try { unlinkSync(p); return true; } catch (e) { if (e?.code === 'ENOENT') return false; throw e; } };

export function parseHookLogPiece(fileName, stem = 'hook-runs') {
  const prefix = `${stem}.`;
  if (!fileName.startsWith(prefix)) return null;
  const m = PIECE_TAIL_RE.exec(fileName.slice(prefix.length));
  if (!m) return null;
  const [, firstDay, cutDay, unique, partStr] = m;
  const compressed = partStr !== undefined;
  const part = compressed ? Number(partStr) : null;
  if (!isValidDay(firstDay) || !isValidDay(cutDay) || firstDay > cutDay) return null;
  if (compressed && (!Number.isSafeInteger(part) || part < 1)) return null;
  return { name: fileName, firstDay, cutDay, unique, part, compressed, baseKey: `${stem}.${firstDay}_${cutDay}.${unique}` };
}

function listAllPieces(livePath) {
  const stem = hookLogStem(livePath);
  let names;
  try { names = readdirSync(dirname(livePath)); } catch (e) { if (e?.code === 'ENOENT') return []; throw e; }
  return names.map((n) => parseHookLogPiece(n, stem)).filter(Boolean);
}

const comparePieces = (a, b) =>
  (a.firstDay < b.firstDay ? -1 : a.firstDay > b.firstDay ? 1
    : a.cutDay < b.cutDay ? -1 : a.cutDay > b.cutDay ? 1
      : a.unique < b.unique ? -1 : a.unique > b.unique ? 1 : (a.part ?? 0) - (b.part ?? 0));

export function hasHookLogPieces(livePath) {
  try { return listAllPieces(livePath).length > 0; } catch { return false; }
}

function readablePieces(livePath) {
  const dir = dirname(livePath);
  const all = listAllPieces(livePath);
  const plainKeys = new Set(all.filter((p) => !p.compressed).map((p) => p.baseKey));
  return all
    .filter((p) => !p.compressed || !plainKeys.has(p.baseKey))
    .sort(comparePieces)
    .map((p) => ({ ...p, path: join(dir, p.name), earliestMs: dayMs(p.firstDay) - DAY_MS }));
}

export function listWindowPieces(livePath, window) {
  const firstDay = window?.firstDay ?? null;
  const lastDay = window?.lastDay ?? null;
  return readablePieces(livePath)
    .filter((p) => (!firstDay || p.cutDay >= firstDay) && (!lastDay || shiftDay(p.firstDay, -1) <= lastDay));
}

export function listOlderPieces(livePath, window) {
  return window?.firstDay ? readablePieces(livePath).filter((p) => p.cutDay < window.firstDay) : [];
}

function parseTsDay(line) {
  const t = line.trim();
  if (!t) return null;
  let r;
  try { r = JSON.parse(t); } catch { return null; }
  const ms = typeof r?.ts === 'string' ? Date.parse(r.ts) : NaN;
  return Number.isFinite(ms) && Math.abs(ms) <= 8640000000000000 ? utcDayOf(ms) : null;
}

function readFirstDay(livePath) {
  const st = lstatSync(livePath, { throwIfNoEntry: false });
  if (!st || !st.isFile() || st.size === 0) return null;
  const fd = openSync(livePath, 'r');
  try {
    const limit = Math.min(st.size, SCAN_CAP);
    const buf = Buffer.allocUnsafe(Math.min(SCAN_CHUNK, limit));
    let pos = 0, carry = '';
    while (pos < limit) {
      const n = readSync(fd, buf, 0, Math.min(buf.length, limit - pos), pos);
      if (n <= 0) break;
      pos += n;
      const parts = (carry + buf.subarray(0, n).toString('utf8')).split('\n');
      carry = parts.pop() ?? '';
      for (const line of parts) { const day = parseTsDay(line); if (day) return day; }
    }
    return carry ? parseTsDay(carry) : null;
  } finally { closeSync(fd); }
}

function pidAlive(pid) {
  if (!Number.isSafeInteger(pid) || pid <= 0) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return e?.code === 'EPERM'; }
}

function cleanDeadTemps(dir, stem) {
  let names;
  try { names = readdirSync(dir); } catch { return; }
  for (const name of names) {
    const idx = name.indexOf('.jsonl.gz.tmp.');
    if (idx < 0 || !parseHookLogPiece(name.slice(0, idx + 9), stem)) continue;
    const m = /^(\d+)\.[0-9a-f]+$/.exec(name.slice(idx + 14));
    if (m && !pidAlive(Number(m[1]))) rmSync(join(dir, name), { force: true });
  }
}

async function digestStream(...streams) {
  const hash = createHash('sha256');
  let bytes = 0;
  const sink = new Writable({
    write(chunk, _enc, cb) { bytes += chunk.length; hash.update(chunk); cb(); },
  });
  await pipeline(...streams, sink);
  return { bytes, sha256: hash.digest('hex') };
}

async function packPiece(dir, stem, piece, maxPartBytes) {
  const plainPath = join(dir, piece.name);
  if (!lstatSync(plainPath, { throwIfNoEntry: false })?.isFile()) return [];
  let partNo = 0, part = null;
  const written = [];

  const openPart = () => {
    const name = `${piece.baseKey}.p${String(++partNo).padStart(4, '0')}.jsonl.gz`;
    const finalPath = join(dir, name);
    const tmpPath = `${finalPath}.tmp.${process.pid}.${randomBytes(4).toString('hex')}`;
    const gz = createGzip();
    const done = pipeline(gz, createWriteStream(tmpPath, { flags: 'wx', mode: 0o600 }));
    done.catch(() => {});
    part = { name, finalPath, tmpPath, gz, done, hash: createHash('sha256'), bytes: 0 };
  };

  const finishPart = async () => {
    if (!part) return;
    const cur = part;
    part = null;
    try {
      cur.gz.end();
      await cur.done;
      const fd = openSync(cur.tmpPath, 'r+');
      try { fsyncSync(fd); } finally { closeSync(fd); }
      const verified = await digestStream(createReadStream(cur.tmpPath), createGunzip());
      if (verified.bytes !== cur.bytes || verified.sha256 !== cur.hash.digest('hex')) {
        throw new Error(`gzip verification mismatch for ${cur.name}`);
      }
      renameSync(cur.tmpPath, cur.finalPath);
      written.push(cur.name);
    } finally { rmSync(cur.tmpPath, { force: true }); }
  };

  const emit = async (bufs, len, boundary) => {
    if (boundary && part && part.bytes > 0 && part.bytes + len > maxPartBytes) await finishPart();
    if (!part) openPart();
    for (const b of bufs) {
      part.bytes += b.length;
      part.hash.update(b);
      if (!part.gz.write(b)) await once(part.gz, 'drain');
    }
  };

  try {
    let carry = [], carryLen = 0, inLong = false;
    for await (const chunk of createReadStream(plainPath, { highWaterMark: SCAN_CHUNK })) {
      for (let start = 0; start < chunk.length;) {
        const nl = chunk.indexOf(10, start);
        if (nl < 0) {
          const tail = chunk.subarray(start);
          carry.push(tail);
          carryLen += tail.length;
          if (carryLen > maxPartBytes) { await emit(carry, carryLen, !inLong); carry = []; carryLen = 0; inLong = true; }
          break;
        }
        const slice = chunk.subarray(start, nl + 1);
        await emit([...carry, slice], carryLen + slice.length, !inLong);
        carry = []; carryLen = 0; inLong = false;
        start = nl + 1;
      }
    }
    if (carry.length) await emit(carry, carryLen, !inLong);
    if (!part && partNo === 0) openPart();
    await finishPart();
  } catch (e) {
    if (part) { part.gz.destroy(); await part.done.catch(() => {}); rmSync(part.tmpPath, { force: true }); part = null; }
    if (e?.code === 'ENOENT') return [];
    throw e;
  }

  for (const existing of listAllPieces(join(dir, `${stem}.jsonl`))) {
    if (existing.baseKey === piece.baseKey && existing.compressed && existing.part > partNo) unlinkIfPresent(join(dir, existing.name));
  }
  unlinkIfPresent(plainPath);
  return written;
}

export async function rotateHookLog(livePath, options) {
  const nowRaw = options?.now ?? Date.now();
  const nowMs = typeof nowRaw === 'string' ? Date.parse(nowRaw) : nowRaw;
  const today = utcDayOf(nowMs);
  const maxPartBytes = options?.maxPartBytes ?? DEFAULT_PART_BYTES;
  const dir = dirname(livePath), stem = hookLogStem(livePath);
  const summary = { cut: [], packed: [], removed: [] };

  cleanDeadTemps(dir, stem);
  const firstDay = readFirstDay(livePath);
  if (firstDay && firstDay < today) {
    const destName = `${stem}.${firstDay}_${today}.${nowMs.toString(36)}-${process.pid}-${++cutSeq}.jsonl`;
    try { renameSync(livePath, join(dir, destName)); summary.cut.push(destName); } catch (e) { if (e?.code !== 'ENOENT') throw e; }
  }

  for (const piece of listAllPieces(livePath)) {
    const age = dayDiff(piece.cutDay, today);
    if (age > RETENTION_DAYS) {
      if (unlinkIfPresent(join(dir, piece.name))) summary.removed.push(piece.name);
    } else if (!piece.compressed && age > PLAIN_DAYS) {
      summary.packed.push(...(await packPiece(dir, stem, piece, maxPartBytes)));
    }
  }
  return summary;
}

export async function rotateAllHookLogs(env = process.env, repoRoot = null, options = undefined) {
  const paths = chainLogPaths(env, repoRoot), livePaths = [...paths.run];
  if (!(env.RUN_HOOK_CHAIN_RUN_LOG || '').trim()) {
    for (const dir of options?.projects ?? []) if (dir) livePaths.push(join(dir, '.claude', 'logs', 'hook-runs.jsonl'));
  }
  const seen = new Set(), results = [], errors = [];
  if (paths.worktreesUnreadable) errors.push({ path: repoRoot, error: 'a worktree folder could not be read' });
  for (const livePath of livePaths) {
    const key = resolve(livePath);
    if (seen.has(key)) continue;
    seen.add(key);
    try { results.push({ path: livePath, ...(await rotateHookLog(livePath, options)) }); }
    catch (e) { errors.push({ path: livePath, error: String(e?.message || e) }); }
  }
  return { results, errors };
}

async function main() {
  const args = process.argv.slice(2);
  const repoRoot = args[0] || process.env.HIMMEL_REPO || resolve(dirname(fileURLToPath(import.meta.url)), '../..');
  const { errors } = await rotateAllHookLogs(process.env, repoRoot, { projects: args.slice(1) });
  if (errors.length) {
    for (const e of errors) console.error(`hook-log-rotate: ${e.path}: ${e.error}`);
    process.exitCode = 1;
  }
}

export function isEntryInvocation(ctx = {}) {
  const metaMain = 'metaMain' in ctx ? ctx.metaMain : import.meta.main;
  const argv1 = 'argv1' in ctx ? ctx.argv1 : process.argv[1];
  const execArgv = 'execArgv' in ctx ? ctx.execArgv : process.execArgv;
  const moduleUrl = 'moduleUrl' in ctx ? ctx.moduleUrl : import.meta.url;
  if (typeof metaMain === 'boolean') return metaMain;
  if (!argv1) return false;
  if (execArgv.some((a) => /^-(?:[ep]+|-eval|-print)(?:=|$)/.test(a))) return false;
  try { return realpathSync(argv1) === realpathSync(fileURLToPath(moduleUrl)); }
  catch { return false; }
}

if (isEntryInvocation()) {
  await main();
}
