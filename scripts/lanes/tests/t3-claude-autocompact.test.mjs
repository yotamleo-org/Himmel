import { test } from 'node:test';
import assert from 'node:assert/strict';
import * as PP from '../plugin-profiles.mjs';

test('the shipped registry sets no summary size for T3 threads', () => {
  assert.equal(PP.loadRegistry().t3ClaudeAutocompact, undefined);
  assert.equal(PP.loadRegistry().t3RoleLimits, undefined);
});

test('the shipped registry holds no compaction or context size on any profile', () => {
  const registry = PP.loadRegistry();
  assert.equal(registry.contextDefaultsOff, undefined);
  for (const [name, spec] of Object.entries(registry.profiles)) {
    assert.deepEqual(Object.keys(spec ?? {}).filter((k) => /autocompact|ContextGuard|ContextShare/i.test(k)), [], name);
  }
});
