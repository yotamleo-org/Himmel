import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { classify, hasDesignSpec } from '../build-class.mjs';

const CLI = join(dirname(fileURLToPath(import.meta.url)), '..', 'build-class.mjs');

function fixture() {
  const root = mkdtempSync(join(tmpdir(), 'build-class-'));
  const mirror = join(root, 'mirror');
  const specs = join(root, 'specs');
  mkdirSync(mirror);
  mkdirSync(specs);
  return { root, mirror, specs };
}

function ticket(mirror, key, type, relates = []) {
  const links = relates.map((k) => `"relates to ${k}"`).join(',');
  writeFileSync(join(mirror, `${key}.md`), `---\nkey: "${key}"\ntype: "${type}"\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: [${links}]\n---\n\n# ${key}: a ticket\n`);
}

function spec(specs, name, tickets) {
  writeFileSync(join(specs, name), `---\ntickets: ${tickets}\nstage: design\n---\n\n# a spec\n`);
}

test('five or more code files is many-file', () => {
  assert.equal(classify({ codeFiles: 5, ticketType: 'Task', hasSpec: false }), 'many-file');
  assert.equal(classify({ codeFiles: 4, ticketType: 'Task', hasSpec: false }), 'ordinary');
});

test('a design spec is spec-backed', () => {
  assert.equal(classify({ codeFiles: 2, ticketType: 'Task', hasSpec: true }), 'spec-backed');
});

test('type Bug is bug-fix', () => {
  assert.equal(classify({ codeFiles: 2, ticketType: 'Bug', hasSpec: false }), 'bug-fix');
  assert.equal(classify({ codeFiles: 2, ticketType: 'bug', hasSpec: false }), 'bug-fix');
});

test('none of the above is ordinary', () => {
  assert.equal(classify({ codeFiles: 1, ticketType: 'Task', hasSpec: false }), 'ordinary');
  assert.equal(classify({ codeFiles: 0, ticketType: '', hasSpec: false }), 'ordinary');
});

test('first match wins: a Bug with six code files is many-file; a spec-backed Bug is spec-backed', () => {
  assert.equal(classify({ codeFiles: 6, ticketType: 'Bug', hasSpec: false }), 'many-file');
  assert.equal(classify({ codeFiles: 6, ticketType: 'Bug', hasSpec: true }), 'many-file');
  assert.equal(classify({ codeFiles: 2, ticketType: 'Bug', hasSpec: true }), 'spec-backed');
});

test('a spec whose tickets line names the key', () => {
  const f = fixture();
  try {
    spec(f.specs, 'a.md', 'HIMMEL-100 (Sector), HIMMEL-200');
    ticket(f.mirror, 'HIMMEL-200', 'Task');
    assert.equal(hasDesignSpec('HIMMEL-200', f.mirror, f.specs), true);
    assert.equal(hasDesignSpec('HIMMEL-100', f.mirror, f.specs), true);
  } finally {
    rmSync(f.root, { recursive: true, force: true });
  }
});

test('a key that is only a prefix of a listed key has no spec', () => {
  const f = fixture();
  try {
    spec(f.specs, 'a.md', 'HIMMEL-1000');
    ticket(f.mirror, 'HIMMEL-100', 'Task');
    assert.equal(hasDesignSpec('HIMMEL-100', f.mirror, f.specs), false);
  } finally {
    rmSync(f.root, { recursive: true, force: true });
  }
});

test('a slice ticket whose spec carries its parent key has a spec (finding G6)', () => {
  const f = fixture();
  try {
    spec(f.specs, 'parent.md', 'HIMMEL-300');
    ticket(f.mirror, 'HIMMEL-301', 'Task', ['HIMMEL-300']);
    assert.equal(hasDesignSpec('HIMMEL-301', f.mirror, f.specs), true);
  } finally {
    rmSync(f.root, { recursive: true, force: true });
  }
});

test('a ticket with no spec and a parent with no spec has none', () => {
  const f = fixture();
  try {
    spec(f.specs, 'other.md', 'HIMMEL-999');
    ticket(f.mirror, 'HIMMEL-301', 'Task', ['HIMMEL-300']);
    assert.equal(hasDesignSpec('HIMMEL-301', f.mirror, f.specs), false);
    assert.equal(hasDesignSpec('HIMMEL-404', f.mirror, f.specs), false);
  } finally {
    rmSync(f.root, { recursive: true, force: true });
  }
});

test('a missing specs directory means no spec', () => {
  const f = fixture();
  try {
    assert.equal(hasDesignSpec('HIMMEL-1', f.mirror, join(f.root, 'nope')), false);
  } finally {
    rmSync(f.root, { recursive: true, force: true });
  }
});

test('command line: class from counts', () => {
  const r = spawnSync('node', [CLI, '--code-files', '6', '--type', 'Bug', '--spec', 'no'], { encoding: 'utf8' });
  assert.equal(r.status, 0);
  assert.equal(r.stdout.trim(), 'many-file');
  const s = spawnSync('node', [CLI, '--code-files', '1', '--type', 'Task', '--spec', 'yes'], { encoding: 'utf8' });
  assert.equal(s.stdout.trim(), 'spec-backed');
});

test('command line: spec lookup prints yes or no', () => {
  const f = fixture();
  try {
    spec(f.specs, 'parent.md', 'HIMMEL-300');
    ticket(f.mirror, 'HIMMEL-301', 'Task', ['HIMMEL-300']);
    const yes = spawnSync('node', [CLI, '--ticket', 'HIMMEL-301', '--mirror', f.mirror, '--specs', f.specs], { encoding: 'utf8' });
    assert.equal(yes.status, 0);
    assert.equal(yes.stdout.trim(), 'yes');
    const no = spawnSync('node', [CLI, '--ticket', 'HIMMEL-5', '--mirror', f.mirror, '--specs', f.specs], { encoding: 'utf8' });
    assert.equal(no.stdout.trim(), 'no');
  } finally {
    rmSync(f.root, { recursive: true, force: true });
  }
});

test('command line: bad arguments exit 2', () => {
  const r = spawnSync('node', [CLI, '--code-files', 'x', '--type', 'Bug', '--spec', 'maybe'], { encoding: 'utf8' });
  assert.equal(r.status, 2);
  const s = spawnSync('node', [CLI], { encoding: 'utf8' });
  assert.equal(s.status, 2);
});
