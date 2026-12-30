// a profile answers a context mode and no size.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import * as PP from '../plugin-profiles.mjs';

const registry = () => ({
  floor: ['qmd@himmel'], catalog: ['qmd@himmel'], profiles: {
    operator: null,
    'worker-impl': { enable: [], contextBudget: 35000, contextMode: 'standard' },
    chief: { enable: [], contextBudget: 50000, contextMode: 'standard' },
    design: { enable: [], contextBudget: 50000, contextMode: '1m' },
  },
});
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
