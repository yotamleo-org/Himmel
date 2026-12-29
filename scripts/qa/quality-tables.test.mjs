import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const REPO = join(dirname(fileURLToPath(import.meta.url)), '..', '..');

test('every script the quality tables name is a tracked file', () => {
  const doc = readFileSync(join(REPO, 'docs/internals/blackbox-qa.md'), 'utf8');
  const section = doc.split(/^## /m).find(part => part.startsWith('The quality tables'));
  assert.ok(section, 'the section exists');
  const named = [...section.matchAll(/(?:`|^node )(scripts\/[A-Za-z0-9_./-]+)/gm)].map(m => m[1]);
  assert.ok(named.length >= 8, `scripts found: ${named.length}`);
  const tracked = new Set(execFileSync('git', ['-C', REPO, 'ls-files'], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).split('\n'));
  assert.deepEqual(named.filter(path => !tracked.has(path)), []);
});
