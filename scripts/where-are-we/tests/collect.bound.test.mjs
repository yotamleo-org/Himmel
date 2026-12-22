// Promise: a collector pass over a ledger past the size bound leaves it under the bound with the same folded state
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { writeFileSync, statSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import * as collector from '../collect.mjs';
import { LEDGER_BOUND_BYTES } from '../lib/append.mjs';
import { fold } from '../lib/fold.mjs';
import { readRecords } from '../lib/ledger.mjs';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

const quietReaders = { readJira: () => [], readPRs: () => [], readWorktrees: () => '' };
const NOW = '2026-12-22T12:00:00.000Z';

function bloatedLedger(dir) {
  const ledger = join(dir, 'ledger.jsonl');
  const lines = [];
  let bytes = 0;
  for (let i = 0; bytes <= LEDGER_BOUND_BYTES; i++) {
    const ts = new Date(Date.UTC(2026, 0, 1) + i * 1000).toISOString();
    const line = JSON.stringify({ ts, source: 'jira', kind: 'ticket', key: 'ACME-1', status: 'done' });
    lines.push(line);
    bytes += line.length + 1;
  }
  writeFileSync(ledger, lines.join('\n') + '\n');
  return ledger;
}

test('a collector pass over a ledger past the bound leaves it under the bound and folds the same', () => {
  const ledger = bloatedLedger(makeTmpDir('waw-bound-'));
  assert.ok(statSync(ledger).size > LEDGER_BOUND_BYTES);
  collector.main(['--ledger', ledger, '--now', NOW], { readers: quietReaders });
  assert.ok(statSync(ledger).size < LEDGER_BOUND_BYTES, `size ${statSync(ledger).size}`);
  assert.deepEqual(fold(readRecords(ledger)), fold(readRecords(ledger + '.pre-compact')));
});

test('repeated automatic compactions keep one previous copy and no temp files', () => {
  const dir = makeTmpDir('waw-bound-');
  const ledger = bloatedLedger(dir);
  collector.main(['--ledger', ledger, '--now', NOW], { readers: quietReaders });
  bloatedLedger(dir);
  collector.main(['--ledger', ledger, '--now', NOW], { readers: quietReaders });
  assert.deepEqual(readdirSync(dir).sort(), ['ledger.jsonl', 'ledger.jsonl.collect.lock', 'ledger.jsonl.pre-compact']);
});

test('a pass whose Jira read fails still compacts a ledger past the bound', () => {
  const ledger = bloatedLedger(makeTmpDir('waw-bound-'));
  const failing = { ...quietReaders, readJira: () => { throw new Error('jira down'); } };
  collector.main(['--ledger', ledger, '--now', NOW], { readers: failing });
  assert.ok(statSync(ledger).size < LEDGER_BOUND_BYTES);
});

test('a pass past its deadline leaves an oversized ledger for the next pass', () => {
  const ledger = bloatedLedger(makeTmpDir('waw-bound-'));
  collector.main(['--ledger', ledger, '--now', NOW], { readers: quietReaders, deadlineAt: Date.now() + 1 });
  assert.ok(statSync(ledger).size > LEDGER_BOUND_BYTES);
  collector.main(['--ledger', ledger, '--now', NOW], { readers: quietReaders });
  assert.ok(statSync(ledger).size < LEDGER_BOUND_BYTES);
});

test('a ledger under the bound is left alone by a pass', () => {
  const dir = makeTmpDir('waw-bound-');
  const ledger = join(dir, 'ledger.jsonl');
  writeFileSync(ledger, ['2026-01-01T00:00:00.000Z', '2026-01-02T00:00:00.000Z'].map((ts) => JSON.stringify({ ts, source: 'jira', kind: 'ticket', key: 'ACME-1', status: 'done' })).join('\n') + '\n');
  collector.main(['--ledger', ledger, '--now', NOW], { readers: quietReaders });
  assert.deepEqual(readdirSync(dir).filter((n) => n.endsWith('.pre-compact')), []);
});
