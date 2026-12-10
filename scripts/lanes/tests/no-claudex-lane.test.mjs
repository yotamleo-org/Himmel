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

test('no upstream pin or secrets entry names the local CLI proxy', () => {
  assert.doesNotMatch(read('scripts/upstreams.json'), /cli-proxy-api|8317/);
  assert.doesNotMatch(read('scripts/upstreams/pin-holds.json'), /cli-proxy-api/);
  assert.doesNotMatch(read('scripts/himmelctl/lib/secrets-manifest.json'), /CLIPROXY|cliproxy/i);
});

test('the claudex launcher, spawner and proxy installer are gone', () => {
  for (const p of [
    'scripts/claude-codex',
    'scripts/telegram/spawn-claudex.ts',
    'scripts/claudex/probe-chunk.sh',
    'scripts/lanes/claudex-session-root.mjs',
    'scripts/setup/cli-proxy-lane.sh',
    'docs/setup/cli-proxy-lane.md',
  ]) assert.ok(!existsSync(join(REPO, p)), `${p} must not exist`);
});
