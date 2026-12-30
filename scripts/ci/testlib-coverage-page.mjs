// Exercise the same report that Pages builds, including real Node line hits.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { mergeCoverage } from './coverage.mjs';
import { renderCoverage } from '../../site/src/coverage.mjs';

test('the nightly coverage page reports counts and no traces', () => {
  const workflow = readFileSync(new URL('../../.github/workflows/pages.yml', import.meta.url), 'utf8');
  assert.match(workflow, /bash scripts\/ci\/collect-coverage\.sh[\s\S]*npm run build[\s\S]*actions\/upload-pages-artifact/);
  assert.match(readFileSync(new URL('collect-coverage.sh', import.meta.url), 'utf8'), /PAGES_COVERAGE=.*>> "\$GITHUB_ENV"/);
  assert.match(readFileSync(new URL('workflow-red-list.txt', import.meta.url), 'utf8'), /^Pages$/m);

  const dir = mkdtempSync(join(tmpdir(), 'coverage-'));
  try {
    const put = (file, data) => writeFileSync(join(dir, file), data);
    put('partial.mjs', 'export function missed() {\n  return 42;\n}\nexport const used = 1;\n');
    put('full.mjs', 'export const used = 1;\n');
    put('example.test.mjs', "import './partial.mjs';\nimport './full.mjs';\n");
    const outsideTestRun = { ...process.env };
    delete outsideTestRun.NODE_TEST_CONTEXT;
    execFileSync(process.execPath, ['--test', '--experimental-test-coverage',
      '--test-reporter=lcov', '--test-reporter-destination=node.info', 'example.test.mjs'],
    { cwd: dir, env: outsideTestRun });
    put('bun.info', 'SF:client.ts\nDA:1,1\nDA:2,0\nend_of_record\n');
    put('go.out', 'mode: set\nhimmel/core/a.go:1.1,2.4 1 1\nhimmel/core/a.go:2.4,3.2 1 0\n');
    put('python.info', 'SF:cli.py\nDA:1,1\nDA:2,0\nend_of_record\n');
    put('shell.paths', 'run.sh\0run.sh\0+ export EXAMPLE=private-marker\0/elsewhere/script.sh\0');
    const files = ['partial.mjs', 'full.mjs', 'example.test.mjs', 'client.ts',
      'core/a.go', 'cli.py', 'run.sh', 'miss.sh', 'untouched.ts'];
    const report = mergeCoverage(dir, dir, files);
    const row = name => report.files.find(f => f.path === name);
    assert.ok(row('partial.mjs').hit > 0 && row('partial.mjs').hit < row('partial.mjs').total);
    assert.equal(row('full.mjs').hit, row('full.mjs').total);
    assert.equal(row('core/a.go').total, 3);
    assert.equal(row('core/a.go').hit, 2);
    assert.equal(row('untouched.ts').hit, 0);
    assert.equal(row('example.test.mjs'), undefined);
    const page = renderCoverage(report);
    const shown = name => page.split('<tr>').find(r => r.includes(`<code>${name}</code>`)).split('</tr>')[0];
    assert.ok(row('full.mjs').total > 0);
    assert.match(shown('full.mjs'), />100%</);
    assert.match(shown('partial.mjs'), />[1-9]\d?(\.\d)?%</);
    assert.match(page, /1 \/ 2 scripts/);
    assert.match(page, /\d{4}-\d{2}-\d{2}/);
    assert.doesNotMatch(page + JSON.stringify(report), /\+ export|EXAMPLE=|private-marker|elsewhere|example\.test/);
    put('bun.info', '');
    assert.throws(() => mergeCoverage(dir, dir, files), /bun/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
