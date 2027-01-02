// Tests for guardrail-skip-in-himmel.js. Dependency-free:
//   node --test scripts/hooks/guardrail-skip-in-himmel.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, writeFileSync, readFileSync, chmodSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const WRAPPER = join(HERE, 'guardrail-skip-in-himmel.js');
const GUARD = 'block-read-secrets.sh';
const CURSOR_READ = readFileSync(join(HERE, 'fixtures/harness-tool-translation/cursor-Read.json'), 'utf8');

function runWrapper({ projectDir, declares, bash, script, input = '{}', guardExit = 0 }) {
  const work = makeTmpDir('gskip-');
  const proj = projectDir ?? join(work, 'proj');
  mkdirSync(join(proj, '.claude'), { recursive: true });
  writeFileSync(
    join(proj, '.claude', 'settings.json'),
    declares ? JSON.stringify({ hooks: { PreToolUse: [{ command: `bash ${GUARD}` }] } }) : '{}',
  );
  const marker = join(work, 'ran.marker');
  const guardPath = script ?? join(work, GUARD);
  writeFileSync(guardPath, `#!/usr/bin/env bash\necho ran > "${marker.replace(/\\/g, '/')}"\nexit ${guardExit}\n`);
  try { chmodSync(guardPath, 0o755); } catch { }

  const env = { ...process.env, CLAUDE_PROJECT_DIR: proj };
  delete env.HIMMEL_REPO;
  if (bash !== undefined) env.GUARDRAIL_BASH = bash;

  let code = 0;
  try {
    execFileSync(process.execPath, [WRAPPER, guardPath], { env, input, stdio: ['pipe', 'ignore', 'ignore'] });
  } catch (e) {
    code = typeof e.status === 'number' ? e.status : -1;
  }
  let ran = false;
  try { readFileSync(marker); ran = true; } catch { ran = false; }
  return { code, ran };
}

test('runs the guardrail on a node that dies on a text read of stdin', () => {
  const stub = join(makeTmpDir('gskip-stub-'), 'text-read-crashes.cjs');
  writeFileSync(stub, "const fs = require('fs'); const read = fs.readFileSync;\n"
    + 'fs.readFileSync = function (file, options, ...rest) { if (file === 0 && options) process.kill(process.pid, 9); return read.call(this, file, options, ...rest); };\n');
  const before = process.env.NODE_OPTIONS;
  process.env.NODE_OPTIONS = `--require="${stub.replace(/\\/g, '/')}"`;
  try {
    const r = runWrapper({ declares: false, bash: '/bin/bash' });
    assert.equal(r.code, 0);
    assert.equal(r.ran, true, 'the guardrail must still run');
  } finally {
    if (before === undefined) delete process.env.NODE_OPTIONS;
    else process.env.NODE_OPTIONS = before;
  }
});

test('skips (exit 0, no bash spawn) when project settings declare the guardrail', () => {
  const bash = '/bin/bash';
  const r = runWrapper({ declares: true, bash });
  assert.equal(r.code, 0);
  assert.equal(r.ran, false, 'guardrail must NOT run when project already declares it');
});

test('runs the guardrail for a Cursor call although the project declares it', () => {
  const r = runWrapper({ declares: true, bash: '/bin/bash', input: CURSOR_READ });
  assert.equal(r.code, 0);
  assert.equal(r.ran, true, 'Cursor may have dropped the project settings, so the guardrail must run');
});

test('a guardrail that refuses a Cursor call stops it', () => {
  const r = runWrapper({ declares: true, bash: '/bin/bash', input: CURSOR_READ, guardExit: 2 });
  assert.equal(r.code, 2);
});

test('still skips the same call from Claude, and a call it cannot read', () => {
  const claude = JSON.parse(CURSOR_READ);
  delete claude.cursor_version;
  for (const input of [JSON.stringify(claude), 'not json']) {
    const r = runWrapper({ declares: true, bash: '/bin/bash', input });
    assert.equal(r.code, 0);
    assert.equal(r.ran, false);
  }
});

test('runs the resolved bash guardrail when the project does not declare it', () => {
  const bash = '/bin/bash';
  const r = runWrapper({ declares: false, bash });
  assert.equal(r.code, 0);
  assert.equal(r.ran, true, 'guardrail MUST run when the project does not cover it');
});

test('fails closed (exit 2) when the resolved bash cannot be spawned', () => {
  const r = runWrapper({ declares: false, bash: join(tmpdir(), 'no-such-bash-xyz') });
  assert.equal(r.code, 2);
});

test('fails closed (exit 2) when no guardrail path arg is given', () => {
  let code = 0;
  try {
    execFileSync(process.execPath, [WRAPPER], { input: '{}', stdio: ['pipe', 'ignore', 'ignore'] });
  } catch (e) { code = e.status; }
  assert.equal(code, 2);
});

test('source contains no hardcoded home path literal', () => {
  const src = readFileSync(WRAPPER, 'utf8');
  assert.ok(!/Users\/[^/]+\/(Documents|github)/i.test(src), 'no committed home path');
});
