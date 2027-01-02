// Promise: every suite that a registered model replays joins the affected list for each source of that model, and the run after a merge leaves it to the nightly run.
// Layer: static check of three files. Nearest test: scripts/qa/model-replay.test.mjs, which runs the replay and never reads the list.
// Seen failing: without the rows it names each suite and source. Deterministic: it only reads files of this checkout.
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { REPO } from '../qa/qa-lib.mjs';
import { loadRegistry, sourcesOf } from '../qa/qa-registry.mjs';

const read = (path) => readFileSync(join(REPO, path), 'utf8');
const models = loadRegistry(join(REPO, 'scripts/qa/model-registry.json')).models;
const rows = read('scripts/ci/tree-invariant-suites.txt').split('\n').filter((line) => line !== '' && !line.startsWith('#')).map((line) => line.split('\t'));
const skipped = read('.github/workflows/main-tree-checks.yml').match(/TREE_SUITE_SKIP: >-\n([\s\S]*?)\n +run:/)[1].trim().split(/\s+/);

function gaps(someModels, someRows, someSkipped) {
  const found = new Set();
  for (const model of someModels) {
    for (const step of model.replay) {
      const suites = step.cmd.filter((arg) => /\.(sh|mjs|ts)$/.test(arg)).map((arg) => (step.cwd ? `${step.cwd}/${arg}` : arg));
      if (suites.length === 0) found.add(`${model.id} replays a command that names no suite`);
      for (const suite of suites) {
        if (!existsSync(join(REPO, suite))) found.add(`${suite} is not in the tree`);
        if (!someSkipped.includes(suite)) found.add(`${suite} is not on TREE_SUITE_SKIP`);
        const mine = someRows.filter(([name, , mode]) => name === suite && !mode).map(([, pattern]) => new RegExp(pattern));
        for (const source of sourcesOf(model)) if (!mine.some((pattern) => pattern.test(source))) found.add(`${suite} has no row for ${source}`);
      }
    }
  }
  return [...found];
}

test('the registry, the list and the skip list agree', () => {
  assert.ok(models.some((model) => model.replay.length > 0));
  assert.deepEqual(gaps(models, rows, skipped), []);
});

test('a source without a row, a row taken out and a suite off the skip list are named', () => {
  const replayed = models.find((model) => model.replay.length > 0);
  const first = { ...replayed, replay: [replayed.replay[0]] };
  const [suite] = first.replay[0].cmd.slice(-1);
  const more = { ...first, synced: { ...first.synced, blobs: { ...first.synced.blobs, 'scripts/none.sh': 'x' } } };
  assert.deepEqual(gaps([more], rows, skipped), [`${suite} has no row for scripts/none.sh`]);
  assert.deepEqual(gaps([first], rows.filter(([name]) => name !== suite), skipped), sourcesOf(first).map((source) => `${suite} has no row for ${source}`));
  assert.deepEqual(gaps([first], rows, skipped.filter((name) => name !== suite)), [`${suite} is not on TREE_SUITE_SKIP`]);
});
