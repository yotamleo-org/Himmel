// scripts/where-are-we/lib/ledger.mjs
import { appendFileSync, openSync, readSync, closeSync } from 'node:fs';

export function appendRecord(ledgerPath, obj) {
  appendFileSync(ledgerPath, JSON.stringify(obj) + '\n');
}

export function readRecords(ledgerPath, { chunkBytes = 8 * 1024 * 1024 } = {}) {
  if (!Number.isSafeInteger(chunkBytes) || chunkBytes < 1) {
    throw new RangeError('chunkBytes must be a positive integer');
  }
  let fd;
  try {
    fd = openSync(ledgerPath, 'r');
  } catch (e) {
    if (e.code === 'ENOENT') return [];
    throw e;
  }
  const out = [];
  let lineNumber = 0;
  const parseLine = (bytes) => {
    lineNumber++;
    const line = bytes.toString('utf8').trim();
    if (!line) return;
    try { out.push(JSON.parse(line)); }
    catch { throw new Error(`malformed JSON at ${ledgerPath}:${lineNumber}`); }
  };
  try {
    const buffer = Buffer.allocUnsafe(chunkBytes);
    let pending = [];
    let count;
    while ((count = readSync(fd, buffer, 0, buffer.length, null)) > 0) {
      const chunk = buffer.subarray(0, count);
      let start = 0;
      let end;
      while ((end = chunk.indexOf(10, start)) !== -1) {
        const part = chunk.subarray(start, end);
        parseLine(pending.length ? Buffer.concat([...pending, part]) : part);
        pending = [];
        start = end + 1;
      }
      if (start < count) pending.push(Buffer.from(chunk.subarray(start)));
    }
    if (pending.length) parseLine(Buffer.concat(pending));
  } finally {
    closeSync(fd);
  }
  return out;
}
