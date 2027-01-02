// Promise: a planted copy that cannot run says nothing about the code, so the path check answers "not checked" (3) and not "broken" (1); a model whose code has moved answers "old" (4); a rule that no planted fault breaks, or a step that never happens, is broken (1).
// Layer: the real path-check.mjs on a small program with a stand-in for Java. Nearest test: pr-models.test.mjs, which only reads the exit code of a path check.
// Seen failing: before the repair the copy without its library ended with 1, the moved line with 3, and a rule without a fault and a dead step with 0. Deterministic: a scratch folder, no network, no wait.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';

const PATH_CHECK = pathToFileURL(join(dirname(fileURLToPath(import.meta.url)), 'path-check.mjs')).href;
const { PATH } = process.env;

function check(t, { copied = ['lib', 'door'], line = 'state !== LOCKED', planted = 'true || LOCKED', rules = 'StaysShut', steps = '<Push line 1>: 1:2' }) {
  const dir = mkdtempSync(join(tmpdir(), 'path-check-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  for (const d of ['lib', 'door', 'model', 'tmp']) mkdirSync(join(dir, d));
  writeFileSync(join(dir, 'lib/word.mjs'), "export const LOCKED = 'locked';\n");
  writeFileSync(join(dir, 'door/door.mjs'), "import { LOCKED } from '../lib/word.mjs';\nexport const opens = (state) => state !== LOCKED;\n");
  writeFileSync(join(dir, 'model/Door.tla'), '');
  writeFileSync(join(dir, 'model/Door.cfg'), `CONSTANT Fault = "none"\nINVARIANTS ${rules}\nCHECK_DEADLOCK FALSE\n`);
  writeFileSync(join(dir, 'model/check.mjs'), `import { pathCheck } from ${JSON.stringify(PATH_CHECK)};
const drive = async (code) => !(await import(new URL('door/door.mjs', 'file://' + code + '/').href)).opens('locked');
await pathCheck({ here: ${JSON.stringify(join(dir, 'model'))}, code: ${JSON.stringify(dir)}, copied: ${JSON.stringify(copied)},
  models: { Door: { constant: 'Fault', good: 'none', file: 'door/door.mjs', drive, faults: { open: ['StaysShut', [${JSON.stringify(line)}, ${JSON.stringify(planted)}, 1]] } } } });
`);
  const java = join(dir, 'java');
  writeFileSync(java, `#!/bin/sh
if grep -q none Door.cfg; then echo 'No error has been found'; case "$*" in *'-coverage 1'*) echo '${steps}' ;; esac; exit; fi
printf 'Error: Invariant StaysShut is violated.\\nState 1: <Init>\\n/\\\\ open = FALSE\\n\\nState 2: <Push line 1>\\n/\\\\ open = TRUE\\n\\n'
`);
  chmodSync(java, 0o755);
  return spawnSync(process.execPath, [join(dir, 'model/check.mjs')], { encoding: 'utf8', env: { PATH, JAVA: java, TLA2TOOLS: 'none', HIMMEL_TMP_ROOT: join(dir, 'tmp') } });
}

test('the planted copy lets the path through: the code follows the model', (t) => {
  const r = check(t, {});
  assert.equal(r.status, 0, r.stdout + r.stderr);
});

test('a planted copy that cannot start is not checked, not broken', (t) => {
  const r = check(t, { copied: ['door'] });
  assert.equal(r.status, 3, r.stdout + r.stderr);
  assert.match(r.stdout, /^NO ANSWER - Door, fault "open": the planted copy did not run to the end of the path$/m);
  assert.doesNotMatch(r.stdout, /^FAIL/m);
});

test('a planted fault that the code still stops is broken', (t) => {
  const r = check(t, { planted: 'LOCKED !== state' });
  assert.equal(r.status, 1, r.stdout + r.stderr);
});

test('a line that the code no longer has makes the model old', (t) => {
  const r = check(t, { line: 'state === LOCKED' });
  assert.equal(r.status, 4, r.stdout + r.stderr);
  assert.match(r.stdout, /^OLD - Door, fault "open": door\/door\.mjs no longer holds /m);
});

test('a rule that no planted fault breaks is named', (t) => {
  const r = check(t, { rules: 'StaysShut \\* a comment\nINVARIANT NeverTested' });
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stdout, /^without one: NeverTested$/m);
});

test('a step of the model that never happens is named, and no count of the steps is no answer', (t) => {
  const r = check(t, { steps: '<Push line 1>: 1:2\n<Knock line 9>: 0:0' });
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stdout, /^never: Knock$/m);
  assert.equal(check(t, { steps: '' }).status, 3);
});
