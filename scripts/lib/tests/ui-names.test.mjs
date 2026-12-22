// Promise: the shared UI glossary validates and the loader, lookups and CLI return every ruled plain-English name.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  DEFAULT_GLOSSARY_PATH, loadGlossary, validateGlossary, uiStepName, uiWordName, formatDisplayLabel,
} from '../ui-names.mjs';

const CLI = fileURLToPath(new URL('../ui-names.mjs', import.meta.url));
const run = (...args) => spawnSync(process.execPath, [CLI, ...args], { encoding: 'utf8' });

const STEPS = [
  ['Instructions written', 'Waiting for an agent to start'],
  ['With the chief', 'Waiting for the chief’s decision'],
  ['Independent judge', 'Waiting for the independent reviewer (judge)'],
  ['Agent says ready', 'Agent ready to merge'],
  ['Cleared to push', 'Ready to open pull request'],
  ['Behind another change', 'Waiting for another change to merge'],
  ['Review not settled after three rounds', 'Waiting for a review decision (limit reached)'],
  ['Launch refused, chief must answer', 'Start blocked, awaiting chief'],
  ['Waiting for a test slot', 'Waiting for test capacity'],
  ['Closed out', 'Agent finished, workspace cleared'],
  ['Trust review', 'Reviewing changes to protected files'],
];

const WORDS = [
  ['chief', 'chief'],
  ['judge', 'independent reviewer (judge)'],
  ['critic', 'independent reviewer (critic)'],
  ['station', 'local machine'],
  ['held by code', 'enforced automatically'],
  ['only written', 'instructions only'],
  ['slice', 'subtask'],
  ['worker, builder', 'assigned agent'],
  ['worker', 'assigned agent'],
  ['builder', 'assigned agent'],
  ['brief', 'instructions'],
  ['ruling', 'decision'],
  ['green, red', 'passed, failed'],
  ['green', 'passed, failed'],
  ['red', 'passed, failed'],
  ['refused', 'blocked'],
  ['A rule breaks here', 'A rule breaks here'],
  ['Paused, out of budget', 'Paused, out of budget'],
  ['Check 25', 'PR proof'],
];

test('canonical glossary loads and validates', () => {
  const g = loadGlossary();
  assert.equal(g.steps.length, 11);
  assert.equal(g.words.length, 15);
  assert.equal(loadGlossary(DEFAULT_GLOSSARY_PATH).steps.length, 11);
});

for (const [internal, ui] of STEPS) {
  test(`step "${internal}"`, () => assert.equal(uiStepName(internal), ui));
}
for (const [internal, ui] of WORDS) {
  test(`word "${internal}"`, () => assert.equal(uiWordName(internal), ui));
}

test('unknown keys resolve to undefined', () => {
  assert.equal(uiStepName('nope'), undefined);
  assert.equal(uiWordName('nope'), undefined);
});

test('validateGlossary rejects malformed data naming the field', () => {
  const ok = { steps: [{ internal: 'a', ui: 'b' }], words: [{ internal: 'c', ui: 'd' }] };
  assert.doesNotThrow(() => validateGlossary(ok));
  assert.throws(() => validateGlossary(null), /JSON object/);
  assert.throws(() => validateGlossary({ words: [] }), /"steps"/);
  assert.throws(() => validateGlossary({ steps: [], words: 'x' }), /"words"/);
  assert.throws(() => validateGlossary({ ...ok, steps: [{ internal: 'a', ui: '' }] }), /steps\[0\]\.ui/);
  assert.throws(() => validateGlossary({ ...ok, steps: [{ internal: 5, ui: 'x' }] }), /steps\[0\]\.internal/);
  assert.throws(() => validateGlossary({ ...ok, words: [{ internal: 'c', ui: 'd' }, { internal: 'c', ui: 'e' }] }), /duplicate/);
  assert.throws(() => validateGlossary({ ...ok, words: [{ internal: 'c, d', ui: 'x' }, { internal: 'd', ui: 'y' }] }), /duplicate/);
  assert.doesNotThrow(() => validateGlossary({ ...ok, steps: [{ internal: 'a, b', ui: 'x' }, { internal: 'a, c', ui: 'y' }] }));
  assert.throws(() => validateGlossary({ ...ok, words: ['str'] }), /words\[0\] must be an object/);
  assert.throws(() => validateGlossary({ ...ok, words: [{ internal: 'c', ui: 'd', note: 3 }] }), /words\[0\]\.note/);
});

test('CLI', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-names-'));
  try {
    const bad = join(dir, 'bad.json');
    writeFileSync(bad, '{not json');
    const noSteps = join(dir, 'nosteps.json');
    writeFileSync(noSteps, JSON.stringify({ words: [] }));
    const dup = join(dir, 'dup.json');
    writeFileSync(dup, JSON.stringify({ steps: [], words: [{ internal: 'a', ui: 'b' }, { internal: 'a', ui: 'c' }] }));
    const emptyUi = join(dir, 'emptyui.json');
    writeFileSync(emptyUi, JSON.stringify({ steps: [{ internal: 'a', ui: '' }], words: [] }));
    const nonObj = join(dir, 'nonobj.json');
    writeFileSync(nonObj, JSON.stringify({ steps: [7], words: [] }));

    const v = run('validate');
    assert.equal(v.status, 0);
    assert.match(v.stdout, /11 steps, 15 words/);
    assert.equal(run('validate', '--file', bad).status, 2);
    assert.match(run('validate', '--file', noSteps).stderr, /"steps"/);
    assert.match(run('validate', '--file', dup).stderr, /duplicate/);
    assert.match(run('validate', '--file', emptyUi).stderr, /steps\[0\]\.ui/);
    assert.match(run('validate', '--file', nonObj).stderr, /steps\[0\] must be an object/);
    assert.equal(run('validate', '--file', join(dir, 'missing.json')).status, 2);

    const link = join(dir, 'linked.mjs');
    symlinkSync(CLI, link);
    const viaLink = spawnSync(process.execPath, [link, 'validate', '--file', bad], { encoding: 'utf8' });
    assert.equal(viaLink.status, 2);

    assert.equal(run('step', 'Closed out').stdout.trim(), 'Agent finished, workspace cleared');
    assert.equal(run('word', 'Check 25').stdout.trim(), 'PR proof');
    assert.equal(run('word', 'builder').stdout.trim(), 'assigned agent');
    assert.equal(run('word', 'nope').status, 1);
    assert.equal(run('word', 'nope', '--fallback').stdout.trim(), 'nope');
    assert.equal(run('word', 'nope', '--fallback').status, 0);

    const d = run('dump');
    assert.equal(d.status, 0);
    assert.deepEqual(JSON.parse(d.stdout), loadGlossary());

    assert.equal(run().status, 2);
    assert.equal(run('step').status, 2);
    assert.equal(run('bogus').status, 2);
    assert.equal(run('validate', '--file').status, 2);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('importing from a script piped on stdin does not run the CLI or throw', () => {
  const src = `import { uiWordName } from ${JSON.stringify(new URL('../ui-names.mjs', import.meta.url).href)}; console.log(uiWordName('worker'));`;
  const r = spawnSync(process.execPath, ['--input-type=module', '-'], { input: src, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'assigned agent');
});

test('validateGlossary rejects empty aliases and intra-row duplicate aliases', () => {
  const ok = { steps: [], words: [{ internal: 'a', ui: 'x' }] };
  assert.throws(() => validateGlossary({ ...ok, words: [{ internal: 'b,', ui: 'x' }] }), /empty alias/);
  assert.throws(() => validateGlossary({ ...ok, words: [{ internal: ', b', ui: 'x' }] }), /empty alias/);
  assert.throws(() => validateGlossary({ ...ok, words: [{ internal: 'a,, b', ui: 'x' }] }), /empty alias/);
  assert.throws(() => validateGlossary({ ...ok, words: [{ internal: 'a, a', ui: 'x' }] }), /duplicate/);
  assert.doesNotThrow(() => validateGlossary({ ...ok, words: [{ internal: 'a, b', ui: 'x' }] }));
});

test('formatDisplayLabel resolves words, then steps, else keeps the internal name', () => {
  assert.equal(formatDisplayLabel('Check 25'), 'PR proof');
  assert.equal(formatDisplayLabel('worker'), 'assigned agent');
  assert.equal(formatDisplayLabel('With the chief'), 'Waiting for the chief’s decision');
  assert.equal(formatDisplayLabel('some-internal-id'), 'some-internal-id');
  assert.equal(run('label', 'Check 25').stdout.trim(), 'PR proof');
  assert.equal(run('label', 'unmapped').stdout.trim(), 'unmapped');
});

test('label fails closed on a malformed glossary', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-names-'));
  try {
    const bad = join(dir, 'bad.json');
    writeFileSync(bad, JSON.stringify({ steps: [], words: [{ internal: 'b,', ui: 'x' }] }));
    const r = run('label', 'worker', '--file', bad);
    assert.equal(r.status, 2);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /empty alias/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('dump flushes its whole output to a slow pipe reader', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-names-'));
  try {
    const big = join(dir, 'big.json');
    const words = Array.from({ length: 20000 }, (_, i) => ({ internal: `w${i}`, ui: `plain name number ${i}` }));
    writeFileSync(big, JSON.stringify({ steps: [], words }));
    const child = spawn(process.execPath, [CLI, 'dump', '--file', big], { stdio: ['ignore', 'pipe', 'inherit'] });
    child.stdout.pause();
    await new Promise((r) => child.stdout.once('readable', r));
    const chunks = [];
    child.stdout.on('data', (c) => chunks.push(c));
    child.stdout.resume();
    const code = await new Promise((r) => child.on('close', r));
    assert.equal(code, 0);
    assert.equal(JSON.parse(Buffer.concat(chunks).toString('utf8')).words.length, 20000);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
