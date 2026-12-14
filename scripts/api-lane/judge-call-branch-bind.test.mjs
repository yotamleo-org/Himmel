// Promise: only an eligible branch review bound to the exact open PR can earn trust.
// Layer: end-to-end, shared with the evidence driver.
// Nearest test: judge-call.test.mjs stops at the recorded PR verdict. Seen failing: the branch invocation refused --lane-rubric. Deterministic: isolated checkout, generated key, mocked judge and gh.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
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

test('branch review PR snapshot: --limit 1000, 999 rows accepted, 1,000 refused', () => {
  const source = readFileSync(`${root}/scripts/api-lane/judge-call.sh`, 'utf8');
  const guard = source.match(/^no_prior_pr\(\) \{\n[\s\S]*?\n\}$/m)?.[0];
  assert.ok(guard, 'no_prior_pr not found in judge-call.sh');
  const script = `${guard}
gh() {
  printf '%s\\n' "$@" >&2
  jq -nc --argjson n "$ROWS" '[range($n) | {state: "MERGED", isCrossRepository: false}]'
}
no_prior_pr`;
  for (const [rows, status] of [[999, 0], [1000, 1]]) {
    const result = spawnSync('bash', ['-c', script], {
      encoding: 'utf8', env: { PATH: process.env.PATH, ORIGIN: 'example.org/o/r', BRANCH: 'feat/x', ROWS: String(rows) },
    });
    assert.equal(result.status, status, `${rows} rows: ${result.stderr}`);
    assert.deepEqual(result.stderr.trimEnd().split('\n'), ['pr', 'list', '--repo', 'example.org/o/r',
      '--head', 'feat/x', '--state', 'all', '--limit', '1000', '--json', 'state,isCrossRepository']);
  }
});
