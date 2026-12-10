// Promise: streaming where-are-we ledger reads and compact writes handle >512 MiB files without V8 ERR_STRING_TOO_LONG or UTF-8 boundary corruption.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { constants } from 'node:buffer';
import { spawnSync } from 'node:child_process';
import { appendFileSync, chmodSync, existsSync, readFileSync, statSync, symlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { readRecords } from '../lib/ledger.mjs';
import { compactLedger } from '../lib/append.mjs';
import { fold } from '../lib/fold.mjs';
import { findBin } from '../lib/runtime.mjs';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

const ledgerPath = () => join(makeTmpDir('waw-stream-'), 'ledger.jsonl');

test('readRecords reads a ledger larger than the V8 string limit', () => {
  const ledger = ledgerPath();
  const blank = Buffer.alloc(1024 * 1024, 32);
  blank[blank.length - 1] = 10;
  writeFileSync(ledger, '{"first":1}\n');
  for (let i = 0; i <= constants.MAX_STRING_LENGTH / blank.length; i++) {
    appendFileSync(ledger, blank);
  }
  appendFileSync(ledger, '{"last":2}');
  assert.deepEqual(readRecords(ledger), [{ first: 1 }, { last: 2 }]);
});

test('readRecords preserves UTF-8 characters and line endings across byte boundaries', () => {
  const ledger = ledgerPath();
  const records = [{ text: '🚀' }, { text: 'ü日本語🚀' }, { text: '日本語' }];
  const raw = records.map((r) => JSON.stringify(r)).join('\r\n\r\n');
  for (const suffix of ['', '\r\n \r\n\n']) {
    writeFileSync(ledger, raw + suffix);
    for (const chunkBytes of [1, 13, 17]) {
      assert.deepEqual(readRecords(ledger, { chunkBytes }), records);
    }
  }
});

test('readRecords reports the exact malformed line including blanks, even at EOF', () => {
  const ledger = ledgerPath();
  for (const suffix of ['', '\n']) {
    writeFileSync(ledger, '{"text":"🚀"}\r\n\r\n \nnot JSON' + suffix);
    assert.throws(() => readRecords(ledger, { chunkBytes: 13 }), {
      message: `malformed JSON at ${ledger}:4`,
    });
  }
  assert.deepEqual(readRecords(ledger + '.missing', { chunkBytes: 13 }), []);
});

function churnedLedger() {
  const base = { ts: '1', source: 'jira', key: 'K-1', kind: 'ticket', status: '🚀'.repeat(70000) };
  const middle = { ...base, ts: '2', status: 'superseded' };
  const last = { ...base, ts: '3', status: '日本語'.repeat(30000) };
  const others = Array.from({ length: 200 }, (_, i) => ({
    ...base, key: `K-${i + 2}`, status: 'ü'.repeat(1000),
  }));
  const records = [base, middle, ...others, last];
  const raw = records.map((r) => JSON.stringify(r) + '\n').join('');
  const ledger = ledgerPath();
  writeFileSync(ledger, raw);
  return { ledger, records, kept: [base, ...others, last], raw };
}

test('compactLedger preserves every kept record across buffered writes and retains its plain backup by default', () => {
  const { ledger, records, kept, raw } = churnedLedger();
  assert.deepEqual(compactLedger(ledger), { kept: kept.length, dropped: 1 });
  assert.deepEqual(readRecords(ledger), kept);
  assert.deepEqual(fold(readRecords(ledger)), fold(records));
  assert.equal(readFileSync(ledger + '.pre-compact', 'utf8'), raw);
});

test('compactLedger optionally archives the exact original in zstd format', { skip: !findBin(['zstd']) }, () => {
  const { ledger, records, kept, raw } = churnedLedger();
  chmodSync(ledger, 0o600);
  assert.deepEqual(compactLedger(ledger, { compressPreCompact: true }), { kept: kept.length, dropped: 1 });
  const archive = ledger + '.pre-compact.zst';
  assert.equal(statSync(archive).mode & 0o777, 0o600);
  assert.equal(existsSync(ledger + '.pre-compact'), false);
  assert.equal(spawnSync('zstd', ['-t', '-q', archive]).status, 0);
  const restored = spawnSync('zstd', ['-dc', archive], { encoding: 'utf8', maxBuffer: 2 * 1024 * 1024 });
  assert.equal(restored.status, 0);
  assert.equal(restored.stdout, raw);
  assert.deepEqual(fold(readRecords(ledger)), fold(records));
});

test('compactLedger retains the exact plain backup when zstd is unavailable', () => {
  const { ledger, records, kept, raw } = churnedLedger();
  const lockBin = findBin(['flock', 'perl', 'python3']);
  assert.ok(lockBin, 'the existing collection lock requires a supported binary');
  const dir = makeTmpDir('waw-stream-path-');
  symlinkSync(lockBin, join(dir, lockBin.split('/').at(-1)));
  const originalPath = process.env.PATH;
  try {
    process.env.PATH = dir;
    assert.deepEqual(compactLedger(ledger, { compressPreCompact: true }), { kept: kept.length, dropped: 1 });
  } finally {
    process.env.PATH = originalPath;
  }
  assert.equal(existsSync(ledger + '.pre-compact.zst'), false);
  assert.equal(readFileSync(ledger + '.pre-compact', 'utf8'), raw);
  assert.deepEqual(fold(readRecords(ledger)), fold(records));
});
