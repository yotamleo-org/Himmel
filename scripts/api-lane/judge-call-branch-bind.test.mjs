// Promise: only an eligible branch review bound to the exact open PR can earn trust.
// Layer: end-to-end, shared with the evidence driver.
// Nearest test: judge-call.test.mjs stops at the recorded PR verdict. Seen failing: the branch invocation refused --lane-rubric. Deterministic: isolated checkout, generated key, mocked judge and gh.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../..', import.meta.url));

test('branch API judge → signed PR binds → ready-check item 22 → trust-reviewed GO', () => {
  const result = spawnSync('bash', ['scripts/evidence/drivers/himmel/12776.sh'], {
    cwd: root, encoding: 'utf8', env: { HOME: process.env.HOME, PATH: process.env.PATH },
  });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /EVIDENCE-CLAIM holds\s*$/);
});
