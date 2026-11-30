import { describe, expect, it } from 'vitest';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const guard = join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'lib', 'test-run-guard');

describe('the jira suite scratch', () => {
  it('runs every test with TMPDIR in a himmel_tmp run dir', () => {
    expect(tmpdir()).toMatch(/\/himmel_tmp\/(run|session)\.[^/]+/);
  });

  it('lets a station-simulating guard call through for a target in that scratch', () => {
    const r = spawnSync('bash', [guard, 'check', 'scratch-probe', join(tmpdir(), 'probe')], {
      env: { ...process.env, HIMMEL_TEST_FIXTURE: '1', HIMMEL_REAL_STATE_ASSUME_STATION: '1' },
      encoding: 'utf8',
    });
    expect(r.status, r.stderr).toBe(0);
  });
});
