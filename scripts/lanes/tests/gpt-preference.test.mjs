// Promise: Sol is the GPT default and the codex-t3 pick, models.gpt changes both, a bogus one falls back to Sol, and never clamps a max or persistent request that Astra can take.
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { loadRegistry } from '../resolve.mjs';
import { rankedModels, resolveModel } from '../route.mjs';

const REPO = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');

function configDir(models) {
  const dir = makeTmpDir('gpt-pref-');
  if (models !== undefined) writeFileSync(join(dir, 'config.json'), JSON.stringify({ models }));
  return dir;
}

function run(args, dir) {
  const env = { ...process.env, HIMMEL_CONFIG_DIR: dir, HOME: dir };
  return spawnSync('node', args, { env, encoding: 'utf8', cwd: REPO });
}

const familyDefault = (dir) => run([join(REPO, 'scripts/lib/supported-models.cjs'), 'nearest', '--model', 'gpt-9'], dir);
const codexPick = (dir) => JSON.parse(run([join(REPO, 'scripts/lanes/route.mjs'), 'ask', '--kind', 'implement', '--lane', 'codex-t3', '--no-lanes'], dir).stdout).model;

test('unset preference leaves the family default, the codex-t3 pick and the lane default on Sol', () => {
  const dir = configDir();
  assert.equal(familyDefault(dir).stdout.trim(), 'gpt-6.2-sol');
  assert.equal(codexPick(dir), 'gpt-6.2-sol');
  assert.equal(loadRegistry().lanes.find((l) => l.id === 'codex-t3').defaultModel, 'gpt-6.2-sol');
});

test('models.gpt = gpt-6.3-astra brings Astra back for the family default and the codex-t3 standard pick', () => {
  const dir = configDir({ gpt: 'gpt-6.3-astra' });
  assert.equal(familyDefault(dir).stdout.trim(), 'gpt-6.3-astra');
  assert.equal(codexPick(dir), 'gpt-6.3-astra');
});

test('a bogus models.gpt falls back to Sol and warns naming the key', () => {
  const dir = configDir({ gpt: 'gpt-0-bogus' });
  const r = familyDefault(dir);
  assert.equal(r.stdout.trim(), 'gpt-6.2-sol');
  assert.match(r.stderr, /models\.gpt "gpt-0-bogus"/);
  assert.equal(codexPick(dir), 'gpt-6.2-sol');
});

test('ROUTE: spec verifies persistent effort on Astra and never on Sol', () => {
  const verify = (model) => JSON.parse(run([join(REPO, 'scripts/lanes/route.mjs'), 'verify', '--helper', '--route-line', 'ROUTE: spec', '--lane', 'codex-t3', '--model', model, '--effort', 'persistent'], configDir()).stdout);
  assert.equal(verify('gpt-6.3-astra').ok, true);
  assert.equal(verify('gpt-6.2-sol').ok, false);
  const reg = loadRegistry();
  const sol = resolveModel(reg, { lane: 'codex-t3', modelClass: 'deep', chain: 'impl', effort: 'persistent', model: 'gpt-6.2-sol', named: true });
  assert.equal(sol.effort_sent, 'xhigh');
});

test('a non-gpt models.gpt leaves candidate ordering unchanged', () => {
  const reg = loadRegistry();
  const order = () => ['leaf', 'standard', 'deep', 'top'].map((cls) => rankedModels(reg, 'antigravity-t3', cls, 'impl').map((r) => r.model.id));
  const before = order();
  assert.ok(before.some((ids) => ids.includes('gemini-4-carbon')));
  const saved = process.env.HIMMEL_CONFIG_DIR;
  process.env.HIMMEL_CONFIG_DIR = configDir({ gpt: 'gemini-4-carbon' });
  try {
    assert.deepEqual(order(), before);
  } finally {
    process.env.HIMMEL_CONFIG_DIR = saved;
  }
});

test('max is accepted on Astra and never sent to Sol', () => {
  const reg = loadRegistry();
  const at = (model, modelClass) => resolveModel(reg, { lane: 'codex-t3', modelClass, chain: 'impl', effort: 'max', model, named: true });
  assert.equal(at('gpt-6.3-astra', 'top').effort_sent, 'max');
  assert.equal(at('gpt-6.3-astra', 'deep').effort_sent, 'max');
  assert.equal(at('gpt-6.2-sol', 'deep').effort_sent, 'xhigh');
  assert.equal(at('gpt-6.2-sol', 'deep').clamped, true);
});

test('the Sol default still routes an unnamed deep max or persistent request to Astra unclamped', () => {
  const reg = loadRegistry();
  const saved = process.env.HIMMEL_CONFIG_DIR;
  process.env.HIMMEL_CONFIG_DIR = configDir();
  try {
    for (const effort of ['max', 'persistent']) {
      assert.equal(rankedModels(reg, 'codex-t3', 'deep', 'impl', { effort })[0].model.id, 'gpt-6.3-astra');
    }
    assert.equal(rankedModels(reg, 'codex-t3', 'deep', 'impl', { effort: 'high' })[0].model.id, 'gpt-6.2-sol');
  } finally {
    process.env.HIMMEL_CONFIG_DIR = saved;
  }
});
