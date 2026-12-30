// Promise: a run that is cut off has already shown why a test failed.
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { spawnSync, type SpawnSyncReturns } from 'node:child_process';
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const jiraRoot = fileURLToPath(new URL('..', import.meta.url));

describe.skipIf(!!process.versions.bun)('a run cut off on a slow child', () => {
  let dir = '';
  let run: SpawnSyncReturns<string>;
  beforeAll(() => {
    dir = realpathSync(mkdtempSync(join(tmpdir(), 'cut-off-')));
    writeFileSync(join(dir, 'vitest.config.mjs'),
      `export default { test: { globals: true, include: ['*.test.mjs'], setupFiles: [${JSON.stringify(join(jiraRoot, 'vitest.setup.ts'))}] } };\n`);
    writeFileSync(join(dir, 'cut.test.mjs'),
      "import { execFileSync } from 'node:child_process';\n"
      + "it('fails before the hang', () => { expect('seen').toBe('expected'); });\n"
      + "it('waits on a slow child', () => { execFileSync('sleep', ['9'], { stdio: 'ignore' }); });\n");
    run = spawnSync(process.execPath, [join(jiraRoot, 'node_modules/vitest/vitest.mjs'), 'run', '--root', dir, '--config', join(dir, 'vitest.config.mjs')],
      { cwd: jiraRoot, encoding: 'utf8', timeout: 8000, killSignal: 'SIGKILL' });
  });
  afterAll(() => rmSync(dir, { recursive: true, force: true }));

  it('has already printed why an earlier test failed', () => {
    expect(run.error?.message).toMatch(/ETIMEDOUT/);
    expect(run.stderr).toContain('FAILED NOW fails before the hang');
    expect(run.stderr).toContain("expected 'seen' to be 'expected'");
  });
});
