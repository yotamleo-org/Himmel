// Promise: a claudex lane row or routing entry reappearing in lanes.json or routing-table.json fails this test
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..', '..');
const read = (p) => readFileSync(join(REPO, p), 'utf8');

test('the lane registry declares no claudex lane', () => {
  const ids = JSON.parse(read('scripts/lanes/lanes.json')).lanes.map((l) => l.id);
  assert.ok(!ids.includes('claudex'), 'claudex lane is retired (Decision 2033)');
});

test('no routing-table chain names claudex', () => {
  assert.doesNotMatch(read('scripts/lanes/routing-table.json'), /claudex/);
});

test('the claudex probe and guest scripts are gone', () => {
  for (const p of [
    'scripts/claudex/probe-chunk.sh',
    'scripts/vm/claudex-guest.sh',
  ]) assert.ok(!existsSync(join(REPO, p)), `${p} must not exist`);
});
