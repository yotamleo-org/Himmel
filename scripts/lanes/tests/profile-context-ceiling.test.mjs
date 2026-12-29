// a profile's context mode must reach the launchers; no launcher passes a size.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import * as PP from '../plugin-profiles.mjs';
import { BASH_BIN } from './lib/resolve-bash.mjs';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '../../..');
const registry = () => ({
  floor: ['qmd@himmel'], catalog: ['qmd@himmel'], profiles: {
    operator: null,
    'worker-impl': { enable: [], contextBudget: 35000, contextMode: 'standard' },
    chief: { enable: [], contextBudget: 50000, contextMode: 'standard' },
    design: { enable: [], contextBudget: 50000, contextMode: '1m' },
  },
});
const BRIEF_HEAD = '---\ndescription: hermetic fixture\n---\n> **Prior art:** none found (qmd -c jira-himmel "fixture")\n';
function fixture(t, reg = registry()) {
  const dir = mkdtempSync(join(tmpdir(), 'profile-ceiling-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, 'config'));
  mkdirSync(join(dir, 'handovers'));
  writeFileSync(join(dir, 'registry.json'), JSON.stringify(reg));
  writeFileSync(join(dir, 'brief.md'), BRIEF_HEAD + '# Hermetic fixture\n');
  return { dir, env: { PATH: process.env.PATH, HOME: dir, CLAUDE_CONFIG_DIR: join(dir, 'config'),
    PLUGIN_PROFILES_REGISTRY: join(dir, 'registry.json'), HANDOVER_DIR: join(dir, 'handovers'),
    WORKER_SESSION_REPO: dir, HEADED_ARM_REPO: dir, HIMMELCTL_CACHE_DIR: join(dir, 'cache'),
    HIMMEL_DENIAL_ACK_DIR: join(dir, 'acks'), XDG_RUNTIME_DIR: dir,
    UNGUARDED_LAUNCH_OK: '1', HEADED_ARM_CPUSLICE: 'off' } };
}
test('context resolver answers a mode and no size', () => {
  const r = registry();
  delete r.profiles['worker-impl'].contextMode;
  assert.deepEqual(PP.contextForProfile(r, 'worker-impl'), { contextMode: 'standard' });
  assert.deepEqual(PP.contextForProfile(r, 'operator'), { contextMode: 'standard' });
  assert.deepEqual(PP.resolveProfile(r, 'worker-impl'), { enabledPlugins: { 'qmd@himmel': true }, permissions: { deny: ['Artifact'] } });
});
test('a composed profile takes the 1m mode of any member', () => {
  assert.deepEqual(PP.contextForProfile(registry(), 'worker-impl,design'), { contextMode: '1m' });
  assert.throws(() => PP.contextForProfile(registry(), 'missing'));
  assert.throws(() => PP.contextForProfile(registry(), 'constructor'));
});
for (const value of ['auto', null]) {
  test(`validator refuses contextMode=${JSON.stringify(value)}`, () => {
    const r = registry(); r.profiles['worker-impl'].contextMode = value;
    assert.ok(PP.validateRegistry(r).some((e) => e.includes('contextMode')), 'invalid context field was accepted');
  });
}
