// Every hook named in a wirer inventory has a paired suite, test-<name>.sh or
// <name>.test.mjs, beside it in scripts/hooks, unless paired-suite-baseline.txt
// lists it. The baseline may only shrink: a row whose suite now exists is an error.
// Run by check-hook-lib-suites.sh (pre-commit hook-lib-node-suites, and CI).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { EXPECTED_SCRIPT_ORDER } from './wire-hook-bash.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));

export const BASELINE_MAX = 14;

export function pluginHookScripts(source) {
  return [...source.matchAll(/script: '([^']+\.sh)'/g)].map((m) => m[1]);
}

export function baselineRows(text) {
  return text.split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
}

export function pairedSuiteFindings({ scripts, baseline, hasSuite }) {
  const wired = [...new Set(scripts)];
  const inBaseline = new Set(baseline);
  const unpaired = wired.filter((s) => !hasSuite(s) && !inBaseline.has(s));
  const stale = baseline.filter((s) => !wired.includes(s) || hasSuite(s));
  return { unpaired, stale };
}

const hasSuiteOnDisk = (script) => {
  const name = script.replace(/\.sh$/, '');
  return existsSync(join(HERE, `test-${name}.sh`)) || existsSync(join(HERE, `${name}.test.mjs`));
};

function realFindings() {
  const plugin = pluginHookScripts(readFileSync(join(HERE, 'wire-plugin-hook-bash.mjs'), 'utf8'));
  return pairedSuiteFindings({
    scripts: [...EXPECTED_SCRIPT_ORDER, ...plugin],
    baseline: baselineRows(readFileSync(join(HERE, 'paired-suite-baseline.txt'), 'utf8')),
    hasSuite: hasSuiteOnDisk,
  });
}

test('every wired hook has a paired suite or a baseline row', () => {
  const { unpaired } = realFindings();
  assert.deepEqual(unpaired, [], `wired hook(s) with no test-<name>.sh or <name>.test.mjs: ${unpaired.join(', ')}`);
});

test('the paired-suite baseline lists only real gaps (it may only shrink)', () => {
  const { stale } = realFindings();
  assert.deepEqual(stale, [], `delete these rows from paired-suite-baseline.txt: ${stale.join(', ')}`);
});

test('the paired-suite baseline has not grown', () => {
  const rows = baselineRows(readFileSync(join(HERE, 'paired-suite-baseline.txt'), 'utf8'));
  assert.ok(rows.length <= BASELINE_MAX, `paired-suite-baseline.txt has ${rows.length} rows, more than ${BASELINE_MAX}: the baseline only shrinks, so write the new hook's suite instead of adding a row`);
  assert.equal(rows.length, BASELINE_MAX, `the baseline shrank: lower BASELINE_MAX to ${rows.length}`);
});

test('a seeded unpaired hook is reported, and a baselined one is not', () => {
  const none = () => false;
  assert.deepEqual(pairedSuiteFindings({ scripts: ['a.sh'], baseline: [], hasSuite: none }).unpaired, ['a.sh']);
  assert.deepEqual(pairedSuiteFindings({ scripts: ['a.sh'], baseline: ['a.sh'], hasSuite: none }).unpaired, []);
});

test('a baseline row whose suite now exists, or whose hook is unwired, is stale', () => {
  const all = () => true;
  assert.deepEqual(pairedSuiteFindings({ scripts: ['a.sh'], baseline: ['a.sh'], hasSuite: all }).stale, ['a.sh']);
  assert.deepEqual(pairedSuiteFindings({ scripts: [], baseline: ['gone.sh'], hasSuite: () => false }).stale, ['gone.sh']);
});
