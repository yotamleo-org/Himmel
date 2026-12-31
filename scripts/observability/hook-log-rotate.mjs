#!/usr/bin/env node
import { createHash, randomBytes } from 'node:crypto';
import {
  closeSync, createReadStream, createWriteStream, fsyncSync, linkSync, lstatSync,
  openSync, readdirSync, readFileSync, readSync, realpathSync, renameSync, rmSync,
  unlinkSync, writeFileSync,
} from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { Transform, Writable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';
import { createGunzip, createGzip } from 'node:zlib';
import { chainLogPaths } from '../eval/worker-digest/chain-incidents.mjs';

export const PLAIN_DAYS = 8;
export const RETENTION_DAYS = 90;
const DAY_MS = 86400000;
const SCAN_CHUNK = 64 * 1024;
const SCAN_CAP = 4 * 1024 * 1024;
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;

function isValidDay(s) {
  if (!DAY_RE.test(s)) return false;
  const ms = Date.parse(`${s}T00:00:00Z`);
  return Number.isFinite(ms) && new Date(ms).toISOString().slice(0, 10) === s;
}

export function utcDayOf(ms) {
  return new Date(ms).toISOString().slice(0, 10);
}

export function dayDiff(earlierDay, laterDay) {
  return Math.round((Date.parse(`${laterDay}T00:00:00Z`) - Date.parse(`${earlierDay}T00:00:00Z`)) / DAY_MS);
}

export function hookLogStem(livePath) {
  const base = basename(livePath);
  return base.endsWith('.jsonl') ? base.slice(0, -6) : base;
}

export function formatHookLogPiece(stem, firstDay, lastDay, seq, compressed) {
  const suffix = seq ? `.${seq}` : '';
  return `${stem}.${firstDay}_${lastDay}${suffix}.jsonl${compressed ? '.gz' : ''}`;
}

export function parseHookLogPiece(fileName, stem = 'hook-runs') {
  const prefix = `${stem}.`;
  if (!fileName.startsWith(prefix)) return null;
  let rest = fileName.slice(prefix.length);
  let compressed = false;
  if (rest.endsWith('.jsonl.gz')) {
    compressed = true;
    rest = rest.slice(0, -9);
  } else if (rest.endsWith('.jsonl')) {
    rest = rest.slice(0, -6);
  } else {
    return null;
  }
  const m = /^(\d{4}-\d{2}-\d{2})_(\d{4}-\d{2}-\d{2})(?:\.([1-9]\d*))?$/.exec(rest);
  if (!m) return null;
  const firstDay = m[1];
  const lastDay = m[2];
  if (!isValidDay(firstDay) || !isValidDay(lastDay) || firstDay > lastDay) return null;
  const seq = m[3] ? Number(m[3]) : null;
  const baseKey = `${stem}.${firstDay}_${lastDay}${seq ? `.${seq}` : ''}`;
  return { name: fileName, firstDay, lastDay, seq, compressed, baseKey };
}

export function pieceOverlapsWindow(piece, firstDay, lastDay) {
  if (firstDay && piece.lastDay < firstDay) return false;
  if (lastDay && piece.firstDay > lastDay) return false;
  return true;
}

export function listHookLogPieces(livePath) {
  const dir = dirname(livePath);
  const stem = hookLogStem(livePath);
  let names;
  try { names = readdirSync(dir); } catch { return []; }
  const pieces = [];
  for (const name of names) {
    const parsed = parseHookLogPiece(name, stem);
    if (parsed) pieces.push(parsed);
  }
  return pieces;
}

function comparePieces(a, b) {
  if (a.firstDay !== b.firstDay) return a.firstDay < b.firstDay ? -1 : 1;
  if (a.lastDay !== b.lastDay) return a.lastDay < b.lastDay ? -1 : 1;
  return (a.seq ?? 0) - (b.seq ?? 0);
}

export function expandHookLogFiles(livePath, window) {
  const firstDay = window?.firstDay ?? null;
  const lastDay = window?.lastDay ?? null;
  const dir = dirname(livePath);
  const byKey = new Map();
  for (const piece of listHookLogPieces(livePath)) {
    const prev = byKey.get(piece.baseKey);
    if (!prev || (!piece.compressed && prev.compressed)) byKey.set(piece.baseKey, piece);
  }
  const matched = [...byKey.values()]
    .filter((p) => pieceOverlapsWindow(p, firstDay, lastDay))
    .sort(comparePieces)
    .map((p) => join(dir, p.name));
  matched.push(livePath);
  return matched;
}

function parseTsDay(line) {
  const trimmed = line.trim();
  if (!trimmed) return null;
  let row;
  try { row = JSON.parse(trimmed); } catch { return null; }
  if (!row || typeof row !== 'object' || typeof row.ts !== 'string') return null;
  const ms = Date.parse(row.ts);
  if (!Number.isFinite(ms) || Math.abs(ms) > 8640000000000000) return null;
  return utcDayOf(ms);
}

function readFirstDay(fd, size) {
  const limit = Math.min(size, SCAN_CAP);
  const buf = Buffer.allocUnsafe(Math.min(SCAN_CHUNK, limit || 1));
  let pos = 0;
  let carry = '';
  while (pos < limit) {
    const want = Math.min(buf.length, limit - pos);
    const n = readSync(fd, buf, 0, want, pos);
    if (n <= 0) break;
    pos += n;
    const text = carry + buf.subarray(0, n).toString('utf8');
    const parts = text.split('\n');
    carry = parts.pop() ?? '';
    for (const line of parts) {
      const day = parseTsDay(line);
      if (day) return day;
    }
  }
  return carry ? parseTsDay(carry) : null;
}

function readLastDay(fd, size) {
  const floor = Math.max(0, size - SCAN_CAP);
  let end = size;
  let tail = '';
  while (end > floor) {
    const start = Math.max(floor, end - SCAN_CHUNK);
    const len = end - start;
    const buf = Buffer.allocUnsafe(len);
    const n = readSync(fd, buf, 0, len, start);
    if (n <= 0) break;
    const text = buf.subarray(0, n).toString('utf8') + tail;
    const parts = text.split('\n');
    tail = start > floor ? (parts.shift() ?? '') : '';
    for (let i = parts.length - 1; i >= 0; i--) {
      const day = parseTsDay(parts[i]);
      if (day) return day;
    }
    end = start;
  }
  return tail ? parseTsDay(tail) : null;
}

function pathPresent(filePath) {
  return Boolean(lstatSync(filePath, { throwIfNoEntry: false }));
}

function nextFreePieceName(dir, stem, firstDay, lastDay) {
  for (let seq = null; ; seq = seq === null ? 2 : seq + 1) {
    const plain = formatHookLogPiece(stem, firstDay, lastDay, seq, false);
    const gz = formatHookLogPiece(stem, firstDay, lastDay, seq, true);
    if (!pathPresent(join(dir, plain)) && !pathPresent(join(dir, gz))) return plain;
  }
}

function pidAlive(pid) {
  if (!Number.isSafeInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e?.code === 'EPERM';
  }
}

function acquireRotateLock(lockPath) {
  const body = `${process.pid}\n`;
  for (let attempt = 0; attempt < 2; attempt++) {
    const tmp = `${lockPath}.tmp.${process.pid}.${randomBytes(4).toString('hex')}`;
    writeFileSync(tmp, body, { flag: 'wx', mode: 0o600 });
    try {
      linkSync(tmp, lockPath);
      return { release: () => rmSync(lockPath, { force: true }) };
    } catch (e) {
      if (e?.code !== 'EEXIST') throw e;
    } finally {
      rmSync(tmp, { force: true });
    }
    let ownerPid = NaN;
    try { ownerPid = Number(readFileSync(lockPath, 'utf8').trim()); } catch { continue; }
    if (pidAlive(ownerPid)) return null;
    try { unlinkSync(lockPath); } catch { }
  }
  return null;
}

function inspectLiveForCut(livePath, today) {
  const st = lstatSync(livePath, { throwIfNoEntry: false });
  if (!st || !st.isFile() || st.size === 0) return null;
  const fd = openSync(livePath, 'r');
  try {
    const firstDay = readFirstDay(fd, st.size);
    if (!firstDay || firstDay >= today) return null;
    const rawLast = readLastDay(fd, st.size) ?? firstDay;
    return firstDay <= rawLast
      ? { firstDay, lastDay: rawLast }
      : { firstDay: rawLast, lastDay: firstDay };
  } finally {
    closeSync(fd);
  }
}

function parseDeadTempFile(name, stem) {
  const idx = name.indexOf('.jsonl.gz.tmp.');
  if (idx < 0) return null;
  const piecePart = name.slice(0, idx + 9);
  if (!parseHookLogPiece(piecePart, stem)) return null;
  const tail = name.slice(idx + 14);
  const m = /^(\d+)\.[0-9a-f]+$/.exec(tail);
  if (!m) return null;
  return { name, pid: Number(m[1]) };
}

function needsWork(livePath, today) {
  const dir = dirname(livePath);
  const stem = hookLogStem(livePath);
  if (!pathPresent(dir)) return false;
  if (inspectLiveForCut(livePath, today)) return true;
  let names;
  try { names = readdirSync(dir); } catch { return false; }
  const grouped = new Map();
  for (const name of names) {
    const tmp = parseDeadTempFile(name, stem);
    if (tmp && !pidAlive(tmp.pid)) return true;
    const piece = parseHookLogPiece(name, stem);
    if (!piece) continue;
    const age = dayDiff(piece.lastDay, today);
    if (age > RETENTION_DAYS) return true;
    if (!piece.compressed && age > PLAIN_DAYS) return true;
    const entry = grouped.get(piece.baseKey) ?? { plain: false, gz: false };
    if (piece.compressed) entry.gz = true; else entry.plain = true;
    grouped.set(piece.baseKey, entry);
  }
  for (const entry of grouped.values()) {
    if (entry.plain && entry.gz) return true;
  }
  return false;
}

async function hashAndCountStream(readable) {
  const hash = createHash('sha256');
  let bytes = 0;
  const sink = new Writable({
    write(chunk, _enc, cb) {
      bytes += chunk.length;
      hash.update(chunk);
      cb();
    },
  });
  await pipeline(readable, sink);
  return { bytes, sha256: hash.digest('hex') };
}

async function verifyGzipFile(gzPath) {
  const hash = createHash('sha256');
  let bytes = 0;
  const sink = new Writable({
    write(chunk, _enc, cb) {
      bytes += chunk.length;
      hash.update(chunk);
      cb();
    },
  });
  await pipeline(createReadStream(gzPath), createGunzip(), sink);
  return { bytes, sha256: hash.digest('hex') };
}

async function packAndVerify(plainPath, gzPath) {
  const stBefore = lstatSync(plainPath);
  if (!stBefore.isFile()) return false;
  const tmpPath = `${gzPath}.tmp.${process.pid}.${randomBytes(6).toString('hex')}`;
  try {
    const srcHash = createHash('sha256');
    let srcBytes = 0;
    const tap = new Transform({
      transform(chunk, _enc, cb) {
        srcBytes += chunk.length;
        srcHash.update(chunk);
        cb(null, chunk);
      },
    });
    await pipeline(
      createReadStream(plainPath),
      tap,
      createGzip(),
      createWriteStream(tmpPath, { flags: 'wx', mode: 0o600 }),
    );
    const fd = openSync(tmpPath, 'r+');
    try { fsyncSync(fd); } finally { closeSync(fd); }
    const verified = await verifyGzipFile(tmpPath);
    const expectedSha = srcHash.digest('hex');
    if (verified.bytes !== srcBytes || verified.sha256 !== expectedSha) {
      throw new Error(`gzip verification mismatch for ${basename(plainPath)}`);
    }
    const stAfter = lstatSync(plainPath, { throwIfNoEntry: false });
    if (!stAfter || stAfter.dev !== stBefore.dev || stAfter.ino !== stBefore.ino || stAfter.size !== srcBytes) {
      return false;
    }
    renameSync(tmpPath, gzPath);
    unlinkSync(plainPath);
    return true;
  } finally {
    rmSync(tmpPath, { force: true });
  }
}

export async function rotateHookLog(livePath, options) {
  const now = options?.now ?? Date.now();
  const today = utcDayOf(typeof now === 'string' ? Date.parse(now) : now);
  const summary = { cut: [], packed: [], removed: [], skippedBusy: false };
  if (!needsWork(livePath, today)) return summary;

  const dir = dirname(livePath);
  const stem = hookLogStem(livePath);
  const lock = acquireRotateLock(join(dir, `.${stem}.rotate.lock`));
  if (!lock) {
    summary.skippedBusy = true;
    return summary;
  }
  try {
    for (const name of readdirSync(dir)) {
      const tmp = parseDeadTempFile(name, stem);
      if (tmp && !pidAlive(tmp.pid)) rmSync(join(dir, tmp.name), { force: true });
    }

    const cutSpan = inspectLiveForCut(livePath, today);
    if (cutSpan) {
      let destName = nextFreePieceName(dir, stem, cutSpan.firstDay, cutSpan.lastDay);
      let destPath = join(dir, destName);
      renameSync(livePath, destPath);
      if (cutSpan.lastDay < today) {
        const st = lstatSync(destPath, { throwIfNoEntry: false });
        if (st && st.isFile() && st.size > 0) {
          const fd = openSync(destPath, 'r');
          let actualLast = null;
          try { actualLast = readLastDay(fd, st.size); } finally { closeSync(fd); }
          if (actualLast && actualLast > cutSpan.lastDay) {
            const updatedName = nextFreePieceName(dir, stem, cutSpan.firstDay, actualLast);
            renameSync(destPath, join(dir, updatedName));
            destName = updatedName;
          }
        }
      }
      summary.cut.push(destName);
    }

    const grouped = new Map();
    for (const piece of listHookLogPieces(livePath)) {
      const entry = grouped.get(piece.baseKey) ?? { baseKey: piece.baseKey, lastDay: piece.lastDay, plain: null, gz: null };
      if (piece.compressed) entry.gz = piece; else entry.plain = piece;
      grouped.set(piece.baseKey, entry);
    }

    for (const entry of grouped.values()) {
      const age = dayDiff(entry.lastDay, today);
      const plainPath = entry.plain ? join(dir, entry.plain.name) : null;
      const gzPath = entry.gz ? join(dir, entry.gz.name) : null;
      if (age > RETENTION_DAYS) {
        if (plainPath) { unlinkSync(plainPath); summary.removed.push(entry.plain.name); }
        if (gzPath) { unlinkSync(gzPath); summary.removed.push(entry.gz.name); }
        continue;
      }
      if (plainPath && gzPath) {
        const plainDigest = await hashAndCountStream(createReadStream(plainPath));
        let gzMatches = false;
        try {
          const gzDigest = await verifyGzipFile(gzPath);
          gzMatches = gzDigest.bytes === plainDigest.bytes && gzDigest.sha256 === plainDigest.sha256;
        } catch {
          gzMatches = false;
        }
        if (gzMatches) {
          unlinkSync(plainPath);
          summary.packed.push(entry.gz.name);
        } else if (age > PLAIN_DAYS) {
          if (await packAndVerify(plainPath, gzPath)) summary.packed.push(entry.gz.name);
        } else {
          unlinkSync(gzPath);
        }
        continue;
      }
      if (plainPath && age > PLAIN_DAYS) {
        const targetName = `${entry.baseKey}.jsonl.gz`;
        if (await packAndVerify(plainPath, join(dir, targetName))) summary.packed.push(targetName);
      }
    }
    return summary;
  } finally {
    lock.release();
  }
}

export async function rotateAllHookLogs(env = process.env, repoRoot = null, options = undefined) {
  const { run } = chainLogPaths(env, repoRoot, { liveOnly: true });
  const seen = new Set();
  const results = [];
  const errors = [];
  for (const livePath of run) {
    const key = resolve(livePath);
    if (seen.has(key)) continue;
    seen.add(key);
    try {
      const res = await rotateHookLog(livePath, options);
      results.push({ path: livePath, ...res });
    } catch (e) {
      errors.push({ path: livePath, error: String(e?.message || e) });
    }
  }
  return { results, errors };
}

async function main() {
  const repoRoot = process.argv[2] || process.env.HIMMEL_REPO || resolve(dirname(fileURLToPath(import.meta.url)), '../..');
  const { errors } = await rotateAllHookLogs(process.env, repoRoot);
  if (errors.length) {
    for (const e of errors) console.error(`hook-log-rotate: ${e.path}: ${e.error}`);
    process.exitCode = 1;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  await main();
}
