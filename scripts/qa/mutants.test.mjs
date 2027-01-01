// Promise: each rule of qa-pr-models.mjs, taken out, turns pr-models.test.mjs red. Only in this trial.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { scratch } from './qa-fixtures.mjs';
import { REPO } from './qa-lib.mjs';

const P = 'scripts/qa/qa-pr-models.mjs';
const RULES = [
  ['a break read as clear', P, "CONFIRMED: 'broken'", "CONFIRMED: 'clear'"],
  ['not checked counts as clear', P, "FROM_REPLAY[m.verdict] ?? 'unchecked'", "FROM_REPLAY[m.verdict] ?? 'clear'"],
  ['an edited entry is not run', P, 'if (paths.includes(REGISTRY))', 'if (false)'],
  ['a model outside the repository is run', P, "if (!model.spec.startsWith('scripts/'))", 'if (false)'],
  ['exit 1 of a path check is not broken', P, "{ 0: 'clear', 1: 'broken' }", "{ 0: 'clear' }"],
  ['not checked wins over broken', P, "['broken', 'unchecked', 'clear']", "['unchecked', 'broken', 'clear']"],
  ['the job also runs when not checked', '.github/workflows/pr.yml', "needs.model-run.outputs.said == 'broken' }}", "needs.model-run.outputs.said != '' }}"],
];

test('every rule taken out turns the test red', (t) => {
  const dir = join(scratch(t), 'wt');
  const env = { ...process.env };
  delete env.NODE_TEST_CONTEXT;
  assert.equal(spawnSync('git', ['clone', '-q', '--shared', REPO, dir]).status, 0);
  const red = () => {
    const r = spawnSync(process.execPath, ['--test', '--test-reporter=tap', 'scripts/qa/pr-models.test.mjs'], { cwd: dir, encoding: 'utf8', env });
    return r.stdout.split('\n').filter((l) => l.startsWith('not ok'));
  };
  const asItIs = red();
  console.log(`MUTANT as it is: ${asItIs.length} red`);
  assert.deepEqual(asItIs, []);
  for (const [name, file, from, to] of RULES) {
    const text = readFileSync(join(dir, file), 'utf8');
    assert.equal(text.split(from).length, 2, name);
    writeFileSync(join(dir, file), text.replace(from, () => to));
    const rows = red();
    writeFileSync(join(dir, file), text);
    console.log(`MUTANT ${name}: ${rows.length} red: ${rows.join('; ')}`);
    assert.notEqual(rows.length, 0, name);
  }
});
