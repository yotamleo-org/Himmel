// scripts/where-are-we/lib/append.mjs
import {
  openSync, writeSync, fsyncSync, closeSync, renameSync, linkSync, unlinkSync,
  statSync, chmodSync, mkdtempSync, rmSync,
} from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { REQUIRED, validateRecord } from './schema.mjs';
import { appendRecord, readRecords } from './ledger.mjs';
import { fold } from './fold.mjs';
import { collectionLock, findBin } from './runtime.mjs';

/**
 * Take the collection's kernel lock (`<ledger>.collect.lock`, flock): the one lock
 * the collector holds for a whole pass. The kernel frees it when its holder dies,
 * so a killed writer blocks nobody and nothing is ever freed by age.
 *
 * @param {string} ledgerPath
 * @param {{ timeoutMs?: number }} opts
 * @returns {{ fd: number, release: () => void }}
 */
export function acquireLock(ledgerPath, opts = {}) {
  const { timeoutMs = 10000 } = opts;
  return collectionLock(ledgerPath, undefined, { waitMs: timeoutMs, busy: 'append: lock timeout for ' + ledgerPath });
}

/**
 * Validate each record, drop invalid ones, then append all valid records under
 * the collection's kernel lock. A caller that already holds it (the collector,
 * for its whole pass) passes `held: true`.
 *
 * @param {string} ledgerPath
 * @param {object[]} records
 * @param {object} opts  - timeoutMs for the lock wait; held: the caller holds the lock
 * @returns {{ appended: number, dropped: number, dropReasons: Array<{index: number, error: string}> }}
 */
export function appendRecords(ledgerPath, records, opts = {}) {
  const valid = [];
  const dropReasons = [];
  for (let i = 0; i < records.length; i++) {
    const result = validateRecord(records[i]);
    if (result.ok) {
      valid.push(records[i]);
    } else {
      dropReasons.push({ index: i, error: result.error });
    }
  }
  const lock = opts.held ? null : acquireLock(ledgerPath, opts);
  try {
    for (const r of valid) {
      appendRecord(ledgerPath, r);
    }
  } finally {
    lock?.release();
  }
  return { appended: valid.length, dropped: dropReasons.length, dropReasons };
}

/**
 * Which records can be dropped without changing what fold() builds.
 * A write is dead when a LATER record of the same key, source and kind carries the
 * same field: those two records have the same authority, so the later one lands
 * whenever the earlier did, and neither lands when the field is not theirs to set.
 * Kept besides the live writes: each key's first record (item insertion order, which
 * orders locks and awaiting_operator) and last record (the item's kind). Records are
 * kept verbatim and in order, so a record appended later folds exactly as it would
 * have on the full ledger, whatever its ts.
 *
 * @param {object[]} records  in file order
 * @returns {object[]} the records to keep, in file order
 */
export function compactRecords(records) {
  const order = records.map((_, i) => i).filter((i) => validateRecord(records[i]).ok)
    .sort((a, b) => (records[a].ts < records[b].ts ? -1 : records[a].ts > records[b].ts ? 1 : 0));
  const keep = new Set();
  const seenFirst = new Set();
  for (const i of order) {
    if (!seenFirst.has(records[i].key)) { seenFirst.add(records[i].key); keep.add(i); }
  }
  const covered = new Map();
  const seenLast = new Set();
  for (let n = order.length - 1; n >= 0; n--) {
    const r = records[order[n]];
    const id = JSON.stringify([r.key, r.source, r.kind]);
    const cov = covered.get(id) ?? new Set();
    covered.set(id, cov);
    const fields = Object.keys(r).filter((f) => !REQUIRED.includes(f));
    if (!seenLast.has(r.key) || fields.some((f) => !cov.has(f))) keep.add(order[n]);
    seenLast.add(r.key);
    for (const f of fields) cov.add(f);
  }
  return records.filter((_, i) => keep.has(i));
}

function writeAll(fd, bytes) {
  let offset = 0;
  while (offset < bytes.length) {
    offset += writeSync(fd, bytes, offset, bytes.length - offset);
  }
}

function writeRecords(path, records) {
  const fd = openSync(path, 'w');
  try {
    const buffer = Buffer.allocUnsafe(256 * 1024);
    let used = 0;
    for (const record of records) {
      const line = Buffer.from(JSON.stringify(record) + '\n');
      if (used + line.length > buffer.length) {
        writeAll(fd, buffer.subarray(0, used));
        used = 0;
      }
      if (line.length > buffer.length) {
        writeAll(fd, line);
      } else {
        line.copy(buffer, used);
        used += line.length;
      }
    }
    writeAll(fd, buffer.subarray(0, used));
    fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
}

/**
 * Archive the plain pre-compact backup. Only remove it once zstd has verified
 * the new archive. Returns false (keeping the plain backup) if zstd fails or
 * is not installed. A caller already holding the collection lock passes held.
 */
export function archivePreCompactZst(ledgerPath, opts = {}) {
  const zstd = findBin(['zstd']);
  if (!zstd) return false;
  const lock = opts.held ? null : acquireLock(ledgerPath, opts);
  try {
    const pre = resolve(ledgerPath + '.pre-compact');
    const scratch = mkdtempSync(join(dirname(pre), '.pre-compact-'));
    try {
      const archive = join(scratch, 'archive.zst');
      const compressed = spawnSync(zstd, ['-3', '-q', pre, '-o', archive], { stdio: 'ignore' });
      if (compressed.status !== 0) return false;
      if (spawnSync(zstd, ['-t', '-q', archive], { stdio: 'ignore' }).status !== 0) return false;
      chmodSync(archive, statSync(pre).mode & 0o7777);
      const fd = openSync(archive, 'r');
      try { fsyncSync(fd); } finally { closeSync(fd); }
      renameSync(archive, pre + '.zst');
      unlinkSync(pre);
      return true;
    } finally {
      rmSync(scratch, { recursive: true, force: true });
    }
  } finally {
    lock?.release();
  }
}

/**
 * Size bound for the live ledger. A compacted ledger of 21,720 rows is about 3 MB, so
 * 16 MiB leaves five times that before the next collector pass compacts it, and a
 * compaction at that size is still a sub-second step of a pass.
 */
export const LEDGER_BOUND_BYTES = 16 * 1024 * 1024;

/**
 * Rewrite the ledger without its dead records, under the writers' lock. Refuses
 * (leaving the ledger untouched) on a malformed ledger, or if the result would not
 * fold to the same state, key order included. The original stays beside it as
 * `<ledger>.pre-compact` (a hard link, replaced on the next compaction).
 * With compressPreCompact, archive it as .pre-compact.zst if zstd succeeds.
 * Runs under the collection's kernel lock, so it waits out a running collector.
 *
 * @param {string} ledgerPath
 * @param {object} opts  - forwarded to acquireLock; compressPreCompact is opt-in
 * @returns {{ kept: number, dropped: number }}
 */
export function compactLedger(ledgerPath, opts = {}) {
  const lock = opts.held ? null : acquireLock(ledgerPath, opts);
  const tmp = ledgerPath + '.compact.tmp';
  try {
    const records = readRecords(ledgerPath);
    const kept = compactRecords(records);
    const dropped = records.length - kept.length;
    if (dropped === 0) return { kept: kept.length, dropped };
    const before = fold(records);
    const after = fold(kept);
    if (!isDeepStrictEqual(before, after)
        || !isDeepStrictEqual(Object.keys(before.items), Object.keys(after.items))) {
      throw new Error('compact: refused, the compacted ledger would fold differently');
    }
    writeRecords(tmp, kept);
    chmodSync(tmp, statSync(ledgerPath).mode & 0o7777);
    try { unlinkSync(ledgerPath + '.pre-compact'); } catch (e) { if (e.code !== 'ENOENT') throw e; }
    linkSync(ledgerPath, ledgerPath + '.pre-compact');
    renameSync(tmp, ledgerPath);
    if (opts.compressPreCompact) archivePreCompactZst(ledgerPath, { held: true });
    return { kept: kept.length, dropped };
  } finally {
    try { unlinkSync(tmp); } catch { }
    lock?.release();
  }
}
