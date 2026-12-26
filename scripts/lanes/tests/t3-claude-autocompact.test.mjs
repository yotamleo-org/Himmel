import { test } from 'node:test';
import assert from 'node:assert/strict';
import * as PP from '../plugin-profiles.mjs';

const PROVIDER_SUMMARY = 367000;

test('the shipped registry sets no summary size for T3 threads', () => {
  assert.equal(PP.loadRegistry().t3ClaudeAutocompact, undefined);
});

test('no Claude role is called too long before the provider summarises', () => {
  const limits = PP.loadRegistry().t3RoleLimits;
  for (const role of ['chief', 'coordinator', 'design', 'claude_worker', 'claude_standard']) {
    assert.ok(limits[role] >= PROVIDER_SUMMARY, `${role} ${limits[role]}`);
  }
});
