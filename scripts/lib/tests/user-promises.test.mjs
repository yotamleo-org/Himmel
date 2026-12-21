// Promise: a user can create, list, edit and remove their own promises through a CLI that stores them as deterministic JSON and refuses a malformed store, a bad record or a missing id.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { mkdirSync, utimesSync, mkdtempSync, writeFileSync, readFileSync, readdirSync, rmSync, symlinkSync, chmodSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const CLI = fileURLToPath(new URL('../user-promises.mjs', import.meta.url));
const NOW = '2026-01-02T03:04:05.000Z';
const LATER = '2026-02-03T04:05:06.000Z';

function scratch() {
  const dir = mkdtempSync(join(tmpdir(), 'user-promises-'));
  return { dir, file: join(dir, 'store.json'), done: () => rmSync(dir, { recursive: true, force: true }) };
}
const run = (file, now, ...args) => spawnSync(process.execPath, [CLI, ...args, '--file', file], {
  encoding: 'utf8',
  env: { ...process.env, HIMMEL_PROMISES_NOW: now, HIMMEL_PROMISES_FILE: '' },
});
const store = (file) => JSON.parse(readFileSync(file, 'utf8'));

test('create, list, edit and remove make a full lifecycle with JSON readback', () => {
  const s = scratch();
  try {
    const c = run(s.file, NOW, 'create', '--title', 'Ship the thing', '--ticket', 'DEMO-7', '--check', 'suite:user-promises', '--json');
    assert.equal(c.status, 0, c.stderr);
    const made = JSON.parse(c.stdout);
    assert.deepEqual(made, {
      id: 'up-1', title: 'Ship the thing', owner: 'user', tickets: ['DEMO-7'],
      checks: ['suite:user-promises'], status: 'active', createdAt: NOW, updatedAt: NOW,
    });

    const l = run(s.file, NOW, 'list', '--json');
    assert.equal(l.status, 0, l.stderr);
    assert.deepEqual(JSON.parse(l.stdout), [made]);

    const e = run(s.file, LATER, 'edit', '--id', 'up-1', '--title', 'Ship it', '--status', 'met', '--json');
    assert.equal(e.status, 0, e.stderr);
    const edited = JSON.parse(e.stdout);
    assert.equal(edited.title, 'Ship it');
    assert.equal(edited.status, 'met');
    assert.equal(edited.createdAt, NOW);
    assert.equal(edited.updatedAt, LATER);
    assert.deepEqual(edited.tickets, ['DEMO-7']);

    assert.deepEqual(store(s.file).promises, [edited]);

    const r = run(s.file, LATER, 'remove', '--id', 'up-1', '--json');
    assert.equal(r.status, 0, r.stderr);
    assert.equal(JSON.parse(r.stdout).id, 'up-1');
    assert.deepEqual(JSON.parse(run(s.file, NOW, 'list', '--json').stdout), []);
    assert.deepEqual(store(s.file).promises, []);
  } finally { s.done(); }
});

test('ids count up, the store is sorted and --json output is byte-stable', () => {
  const s = scratch();
  try {
    run(s.file, NOW, 'create', '--title', 'B');
    run(s.file, NOW, 'create', '--title', 'A', '--id', 'alpha');
    run(s.file, NOW, 'create', '--title', 'C');
    const ids = store(s.file).promises.map((p) => p.id);
    assert.deepEqual(ids, ['alpha', 'up-1', 'up-2']);
    const first = run(s.file, NOW, 'list', '--json').stdout;
    assert.equal(run(s.file, NOW, 'list', '--json').stdout, first);
    const text = readFileSync(s.file, 'utf8');
    assert.ok(text.endsWith('}\n'));
    assert.equal(text, JSON.stringify(JSON.parse(text), null, 2) + '\n');
    assert.deepEqual(Object.keys(store(s.file).promises[0]), ['checks', 'createdAt', 'id', 'owner', 'status', 'tickets', 'title', 'updatedAt']);
    assert.deepEqual(JSON.parse(run(s.file, NOW, 'list', '--status', 'met', '--json').stdout), []);
  } finally { s.done(); }
});

test('a write leaves no temp file behind', () => {
  const s = scratch();
  try {
    run(s.file, NOW, 'create', '--title', 'x');
    assert.deepEqual(readdirSync(s.dir), ['store.json']);
  } finally { s.done(); }
});

test('create refuses an empty title, a bad status, a bad ticket and a duplicate id, exit 2', () => {
  const s = scratch();
  try {
    assert.equal(run(s.file, NOW, 'create', '--title', '   ').status, 2);
    assert.equal(run(s.file, NOW, 'create').status, 2);
    assert.equal(run(s.file, NOW, 'create', '--title', 'x', '--status', 'bogus').status, 2);
    assert.equal(run(s.file, NOW, 'create', '--title', 'x', '--ticket', 'nope').status, 2);
    assert.equal(run(s.file, NOW, 'create', '--title', 'x', '--check', '').status, 2);
    assert.equal(existsSync(s.file), false);
    assert.equal(run(s.file, NOW, 'create', '--title', 'x', '--id', 'dup').status, 0);
    const d = run(s.file, NOW, 'create', '--title', 'y', '--id', 'dup');
    assert.equal(d.status, 2);
    assert.match(d.stderr, /duplicate/);
    assert.equal(store(s.file).promises.length, 1);
  } finally { s.done(); }
});

test('edit and remove refuse a missing or unknown id, exit 2', () => {
  const s = scratch();
  try {
    run(s.file, NOW, 'create', '--title', 'x');
    assert.equal(run(s.file, NOW, 'edit', '--title', 'y').status, 2);
    assert.equal(run(s.file, NOW, 'remove').status, 2);
    assert.equal(run(s.file, NOW, 'edit', '--id', 'up-9', '--title', 'y').status, 2);
    assert.equal(run(s.file, NOW, 'remove', '--id', 'up-9').status, 2);
    assert.equal(run(s.file, NOW, 'edit', '--id', 'up-1', '--status', 'bogus').status, 2);
    assert.equal(run(s.file, NOW, 'edit', '--id', 'up-1', '--title', '').status, 2);
    assert.equal(store(s.file).promises[0].title, 'x');
  } finally { s.done(); }
});

const REC = '"title":"t","owner":"user","status":"active","createdAt":"x","updatedAt":"x"';

test('a malformed store is refused and never overwritten', () => {
  const s = scratch();
  try {
    const bad = [
      '{not json',
      '[]',
      `{"version":1,"promises":[{"id":"a",${REC},"extra":1}]}`,
      `{"version":1,"promises":[{"id":"a",${REC.replace('"user"', '"system"')}}]}`,
      `{"version":1,"promises":[{"id":"a",${REC.replace('"active"', '"bogus"')}}]}`,
      `{"version":1,"promises":[{"id":"a",${REC.replace('"t"', '""')}}]}`,
      `{"version":1,"promises":[{"id":"a",${REC}},{"id":"a",${REC}}]}`,
      '{"version":2,"promises":[]}',
      '{"version":1,"promises":[],"extra":true}',
    ];
    for (const text of bad) {
      writeFileSync(s.file, text);
      for (const args of [['list'], ['create', '--title', 'z'], ['remove', '--id', 'a']]) {
        const r = run(s.file, NOW, ...args);
        assert.equal(r.status, 2, `${text} / ${args[0]}`);
        assert.equal(r.stdout, '');
      }
      assert.equal(readFileSync(s.file, 'utf8'), text);
    }
  } finally { s.done(); }
});

test('a symlinked or unreadable store is refused', () => {
  const s = scratch();
  try {
    const real = join(s.dir, 'real.json');
    writeFileSync(real, '{"version":1,"promises":[]}\n');
    symlinkSync(real, s.file);
    assert.equal(run(s.file, NOW, 'list').status, 2);
    assert.equal(run(s.file, NOW, 'create', '--title', 'x').status, 2);
    rmSync(s.file);
    writeFileSync(s.file, '{"version":1,"promises":[]}\n');
    chmodSync(s.file, 0o000);
    try {
      if (process.getuid && process.getuid() !== 0) assert.equal(run(s.file, NOW, 'list').status, 2);
    } finally { chmodSync(s.file, 0o600); }
  } finally { s.done(); }
});

test('the store path comes from HIMMEL_PROMISES_FILE when --file is absent', () => {
  const s = scratch();
  try {
    const r = spawnSync(process.execPath, [CLI, 'create', '--title', 'env', '--json'], {
      encoding: 'utf8', env: { ...process.env, HIMMEL_PROMISES_FILE: s.file, HIMMEL_PROMISES_NOW: NOW },
    });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(store(s.file).promises[0].title, 'env');
  } finally { s.done(); }
});

test('usage errors exit 2 and a missing store lists empty', () => {
  const s = scratch();
  try {
    assert.equal(run(s.file, NOW, 'bogus').status, 2);
    assert.equal(run(s.file, NOW).status, 2);
    assert.equal(run(s.file, NOW, 'list', '--bogus').status, 2);
    assert.equal(run(s.file, NOW, 'list', '--json').stdout.trim(), '[]');
  } finally { s.done(); }
});

test('a large listing is not truncated on a stdout pipe', () => {
  const s = scratch();
  try {
    const promises = Array.from({ length: 400 }, (_, i) => ({
      id: 'p-' + String(i).padStart(4, '0'), title: 'x'.repeat(200), owner: 'user', status: 'active', tickets: [], checks: [], createdAt: NOW, updatedAt: NOW,
    }));
    writeFileSync(s.file, JSON.stringify({ version: 1, promises }));
    const r = run(s.file, NOW, 'list', '--json');
    assert.equal(r.status, 0);
    assert.equal(JSON.parse(r.stdout).length, 400);
  } finally { s.done(); }
});

test('a flag value that is another flag, or an empty --file, is a usage error, exit 2', () => {
  const s = scratch();
  try {
    const t = run(s.file, NOW, 'create', '--title', '--json');
    assert.equal(t.status, 2);
    assert.equal(existsSync(s.file), false);
    const f = spawnSync(process.execPath, [CLI, 'list', '--file', ''], {
      encoding: 'utf8', env: { ...process.env, HIMMEL_PROMISES_FILE: s.file },
    });
    assert.equal(f.status, 2);
    assert.match(f.stderr, /--file needs a non-empty path/);
  } finally { s.done(); }
});

test('a store with invalid UTF-8 is refused by list and create and its bytes stay intact', () => {
  const s = scratch();
  try {
    const bytes = Buffer.concat([
      Buffer.from('{"version":1,"promises":[{"id":"a","title":"caf'),
      Buffer.from([0xe9]),
      Buffer.from('","owner":"user","status":"active","createdAt":"x","updatedAt":"x"}]}'),
    ]);
    writeFileSync(s.file, bytes);
    for (const args of [['list'], ['create', '--title', 'next']]) {
      const r = run(s.file, NOW, ...args);
      assert.equal(r.status, 2, args[0]);
      assert.deepEqual(readFileSync(s.file), bytes, args[0]);
    }
  } finally { s.done(); }
});

test('twelve parallel creates against one store all succeed and all survive', async () => {
  const s = scratch();
  try {
    const runs = Array.from({ length: 12 }, (_, i) => new Promise((resolve) => {
      const child = spawn(process.execPath, [CLI, 'create', '--title', `p${i}`, '--file', s.file], {
        env: { ...process.env, HIMMEL_PROMISES_NOW: NOW, HIMMEL_PROMISES_FILE: '' },
      });
      let err = '';
      child.stderr.on('data', (d) => { err += d; });
      child.on('close', (code) => resolve({ code, err }));
    }));
    const results = await Promise.all(runs);
    assert.deepEqual(results.map((r) => r.code), Array(12).fill(0), results.map((r) => r.err).join());
    const titles = store(s.file).promises.map((p) => p.title).sort();
    assert.deepEqual(titles, Array.from({ length: 12 }, (_, i) => `p${i}`).sort());
    assert.equal(existsSync(`${s.file}.lock`), false);
  } finally { s.done(); }
});

test('a crashed holder lock is reclaimed once: eight parallel creates all succeed and all survive', async () => {
  const s = scratch();
  try {
    const dead = spawnSync(process.execPath, ['-e', '0']).pid;
    mkdirSync(`${s.file}.lock`);
    writeFileSync(`${s.file}.lock.pid`, `${dead}\n`);
    const old = new Date(Date.now() - 120000);
    utimesSync(`${s.file}.lock`, old, old);
    const runs = Array.from({ length: 8 }, (_, i) => new Promise((resolve) => {
      const child = spawn(process.execPath, [CLI, 'create', '--title', `r${i}`, '--file', s.file], {
        env: { ...process.env, HIMMEL_PROMISES_NOW: NOW, HIMMEL_PROMISES_FILE: '' },
      });
      child.on('close', (code) => resolve(code));
    }));
    const codes = await Promise.all(runs);
    const titles = store(s.file).promises.map((p) => p.title).sort();
    assert.deepEqual(codes, Array(8).fill(0));
    assert.deepEqual(titles, Array.from({ length: 8 }, (_, i) => `r${i}`).sort());
    assert.equal(existsSync(`${s.file}.lock`), false);
  } finally { s.done(); }
});
