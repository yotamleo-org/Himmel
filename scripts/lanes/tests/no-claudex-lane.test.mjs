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

const DELETED = ['scripts/claudex/test-probe-chunk.sh', 'scripts/claudex/probe-chunk.sh', 'scripts/vm/claudex-guest.sh', 'scripts/vm/test-claudex-guest.sh'];

test('no tracked suite selector, trust profile or doc names a script slice 1 deleted', () => {
  for (const p of [
    'scripts/cr/test-suite-file-selection.sh',
    'scripts/lanes/plugin-profiles.mjs',
    'scripts/lanes/test-plugin-profiles-automode.sh',
    'scripts/lanes/tests/plugin-profiles.test.mjs',
    'scripts/codex/README.md',
    'scripts/ci/suite-durations.tsv',
    'docs/internals/testing.md',
    'docs/setup/vms.md',
  ]) {
    const text = read(p);
    for (const d of DELETED) assert.ok(!text.includes(d), `${p} still names the deleted ${d}`);
  }
});
