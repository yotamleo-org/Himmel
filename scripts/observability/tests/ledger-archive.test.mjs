// Promise: archive recovery preserves ordered occurrences
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFileSync, chmodSync, chownSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, statSync, symlinkSync, truncateSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compactLedger, readLogicalLedger, recoverLedger, ledgerLock } from '../ledger-archive.mjs';

const moduleUrl = new URL('../ledger-archive.mjs', import.meta.url).href;
const cli = fileURLToPath(new URL('../compact-ledgers.mjs', import.meta.url));
const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const rows = [{ n: 1 }, { n: 1 }, { n: 2 }, { n: 3 }];
const jsonl = records => records.map(r => JSON.stringify(r) + '\n').join('');
const records = options => [...readLogicalLedger(options)];
const ids = result => result.map(r => r.occurrenceId);

function fixture(t, name = 'fixture.jsonl') {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), 'ledger-archive-')));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const path = join(dir, name);
  writeFileSync(path, jsonl(rows), { mode: 0o640 });
  chmodSync(path, 0o640);
  const writer = 'scripts/usage/usage-compute.sh';
  const row = { id: 'fixture', default_path: path, writer, format: 'jsonl', rotation: 'key-latest-plus-window-zst' };
  return { dir, path, id: row.id, writer, registry: { ledgers: [row] } };
}

const keep = row => row.n >= 2;
const archives = f => readdirSync(f.dir).filter(n => n.endsWith('.jsonl.zst')).map(n => join(f.dir, n));
const child = (code, ...args) => spawnSync(process.execPath, ['--input-type=module', '-e', code, ...args], { encoding: 'utf8' });

test('two rotations preserve duplicates and stable origin identities in append order', t => {
  const f = fixture(t);
  const first = records(f);
  assert.deepEqual(first.map(r => r.record), rows);
  assert.equal(new Set(ids(first)).size, rows.length);
  const oldStat = statSync(f.path);
  compactLedger({ ...f, keep });
  assert.equal(readFileSync(f.path, 'utf8'), jsonl(rows.slice(2)));
  assert.equal(statSync(f.path).uid, oldStat.uid);
  assert.equal(statSync(f.path).gid, oldStat.gid);
  assert.equal(statSync(f.path).mode & 0o777, 0o640);
  const [old] = archives(f);
  assert.equal(statSync(old).mode & 0o777, 0o600);
  const oldHash = sha(readFileSync(old));
  assert.deepEqual(ids(records(f)), ids(first));
  appendFileSync(f.path, jsonl([{ n: 1 }, { n: 4 }]));
  const beforeSecond = records(f);
  compactLedger({ ...f, keep: r => r.n === 4 });
  const final = records(f);
  assert.equal(archives(f).length, 2);
  assert.equal(sha(readFileSync(old)), oldHash);
  assert.deepEqual(final.map(r => r.record), [...rows, { n: 1 }, { n: 4 }]);
  assert.deepEqual(ids(final), ids(beforeSecond));
  assert.deepEqual(final.map(r => r.archived), [true, true, true, true, true, false]);
});

for (const phase of ['before-archive', 'after-archive', 'after-journal', 'after-hot', 'after-manifest']) {
  test(`SIGKILL at ${phase} recovers the exact logical stream`, t => {
    const f = fixture(t);
    const expected = records(f);
    const result = child(`
      import { compactLedger } from ${JSON.stringify(moduleUrl)};
      const [options, phase] = process.argv.slice(1);
      compactLedger({...JSON.parse(options), keep: row => row.n >= 2,
        onPhase: at => { if (at === phase) process.kill(process.pid, 'SIGKILL'); }});
    `, JSON.stringify(f), phase);
    assert.equal(result.signal, 'SIGKILL', result.stderr);
    recoverLedger(f);
    assert.equal(readdirSync(f.dir).filter(n => n.endsWith('.tmp')).length, 0);
    const recovered = records(f);
    assert.deepEqual(recovered.map(r => r.record), rows);
    assert.deepEqual(ids(recovered), ids(expected));
    compactLedger({ ...f, keep });
    assert.deepEqual(ids(records(f)), ids(expected));
  });
}

test('a cooperating appender cannot enter while compaction holds the same kernel lock', t => {
  const f = fixture(t);
  const lock = ledgerLock(f.path);
  try {
    const result = child(`
      import {compactLedger} from ${JSON.stringify(moduleUrl)};
      compactLedger({...JSON.parse(process.argv[1]), keep: () => false});
    `, JSON.stringify(f));
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /lock|busy|running/i);
    appendFileSync(f.path, jsonl([{ n: 4 }]));
  } finally { lock.release(); }
  compactLedger({ ...f, keep });
  assert.deepEqual(records(f).map(r => r.record), [...rows, { n: 4 }]);
});

test('malformed or torn row refuses publication without changing hot bytes', t => {
  const f = fixture(t);
  appendFileSync(f.path, '{bad\n');
  const before = readFileSync(f.path);
  assert.throws(() => compactLedger({ ...f, keep }), /JSON|malformed/);
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

test('truncated archive makes both reading and further rotation fail closed', t => {
  const f = fixture(t);
  compactLedger({ ...f, keep });
  const [archive] = archives(f);
  writeFileSync(archive, readFileSync(archive).subarray(0, 5));
  const before = readFileSync(f.path);
  assert.throws(() => records(f), /archive|hash|zstd/i);
  assert.throws(() => compactLedger({ ...f, keep }), /archive|hash|zstd/i);
  assert.deepEqual(readFileSync(f.path), before);
});

test('an unregistered path, unknown writer, or unknown explicit class is refused', t => {
  const f = fixture(t);
  const before = readFileSync(f.path);
  for (const bad of [
    { ...f, id: 'unregistered' },
    { ...f, path: join(f.dir, 'unregistered.jsonl') },
    { ...f, writer: 'other' },
    { ...f, writer: 'nonexistent-writer.mjs',
      registry: { ledgers: [{ ...f.registry.ledgers[0], writer: 'nonexistent-writer.mjs' }] } },
    { ...f, registry: { ledgers: [{ ...f.registry.ledgers[0], rotation_policy: 'unknown' }] } },
    { ...f, registry: { ledgers: [{ ...f.registry.ledgers[0], rotation: 'none' }] } },
  ]) {
    assert.throws(() => compactLedger({ ...bad, keep }), /register|writer|rotation|policy/i);
  }
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

for (const name of ['status-events.jsonl', 'renamed-status.jsonl']) {
  test(`I12 refuses ${name} even under custom policies`, t => {
    const f = fixture(t, name);
    if (name !== 'status-events.jsonl') {
      f.id = 'ticket-status-events';
      f.registry.ledgers[0].id = f.id;
    }
    const before = readFileSync(f.path);
    const registryPath = join(f.dir, 'registry.json');
    writeFileSync(registryPath, JSON.stringify(f.registry));
    for (const flags of [[], ['--dry-run'], ['--recover']]) {
      const result = spawnSync(process.execPath, [cli, '--registry', registryPath, '--id', f.id, ...flags], { encoding: 'utf8', env: { ...process.env, HOME: f.dir } });
      assert.notEqual(result.status, 0);
      assert.match(result.stderr, /authoritative|status-events/i);
      assert.equal(sha(readFileSync(f.path)), sha(before));
    }
    assert.throws(() => compactLedger({ ...f, keep, rotation_policy: 'fold-compact-zst' }), /authoritative|status-events/i);
    assert.equal(sha(readFileSync(f.path)), sha(before));
    assert.deepEqual(archives(f), []);
  });
}

test('a previously observed appended suffix cannot disappear or be replaced', t => {
  const f = fixture(t);
  compactLedger({ ...f, keep });
  const initialSize = statSync(f.path).size;
  appendFileSync(f.path, jsonl([{ n: 5 }]));
  const observed = records(f);
  assert.equal(observed.at(-1).record.n, 5);
  truncateSync(f.path, initialSize);
  assert.throws(() => records(f), /prefix|generation|truncat/i);
});

test('replacement with identical bytes is not a continuation of the hot generation', t => {
  const f = fixture(t);
  records(f);
  const next = f.path + '.replacement';
  writeFileSync(next, readFileSync(f.path));
  renameSync(next, f.path);
  assert.throws(() => records(f), /generation|prefix/i);
});

for (const damage of ['missing-map', 'wrong-generation']) {
  test(`manifest ${damage} refuses rotation and logical output`, t => {
    const f = fixture(t);
    compactLedger({ ...f, keep });
    const manifestPath = f.path + '.manifest.json';
    const { integrity: _old, ...manifest } = JSON.parse(readFileSync(manifestPath, 'utf8'));
    if (damage === 'missing-map') manifest.hot.mapping.pop();
    else manifest.generation_id = manifest.archives[0].origin_generation;
    writeFileSync(manifestPath, JSON.stringify({ ...manifest, integrity: sha(JSON.stringify(manifest)) }));
    const before = readFileSync(f.path);
    assert.throws(() => records(f), /mapping|generation/i);
    assert.throws(() => compactLedger({ ...f, keep }), /mapping|generation/i);
    assert.deepEqual(readFileSync(f.path), before);
  });
}

test('zstd integrity failure cannot publish or replace the hot preimage', t => {
  const f = fixture(t);
  const bin = join(f.dir, 'bin');
  mkdirSync(bin);
  const zstd = spawnSync('sh', ['-c', 'command -v zstd'], { encoding: 'utf8' }).stdout.trim();
  assert.ok(zstd);
  writeFileSync(join(bin, 'zstd'), `#!/bin/sh
if [ "$1" = "-c" ]; then printf 'not a zstd frame'; else exec "${zstd}" "$@"; fi
`, { mode: 0o700 });
  const before = readFileSync(f.path);
  const oldPath = process.env.PATH;
  process.env.PATH = bin + ':' + oldPath;
  try { assert.throws(() => compactLedger({ ...f, keep }), /zstd/i); }
  finally { process.env.PATH = oldPath; }
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

test('usage store lock and pending commit prevent compaction', t => {
  const f = fixture(t);
  f.id = 'usage-records';
  f.registry.ledgers[0].id = f.id;
  const storeLock = join(f.dir, '.lock');
  mkdirSync(storeLock);
  assert.throws(() => compactLedger({ ...f, keep }), /lock busy/i);
  rmSync(storeLock, { recursive: true });
  const commit = join(f.dir, '.commit.new');
  writeFileSync(commit, 'pending');
  const before = readFileSync(f.path);
  assert.throws(() => compactLedger({ ...f, keep }), /commit journal/i);
  assert.throws(() => records(f), /commit journal/i);
  assert.equal(readFileSync(commit, 'utf8'), 'pending');
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

test('mkdir fallback never steals an existing lock', t => {
  const f = fixture(t);
  const result = child(`
    import assert from 'node:assert/strict';
    import { ledgerLock } from ${JSON.stringify(moduleUrl)};
    process.env.PATH = process.argv[2];
    const lock = ledgerLock(process.argv[1]);
    try { assert.throws(() => ledgerLock(process.argv[1]), /lock busy/); }
    finally { lock.release(); }
    ledgerLock(process.argv[1]).release();
  `, f.path, f.dir);
  assert.equal(result.status, 0, result.stderr);
});

test('status-events symlink alias cannot opt into a custom registry rotation', t => {
  const f = fixture(t, 'status-events.jsonl');
  const alias = join(f.dir, 'alias.jsonl');
  symlinkSync(f.path, alias);
  f.registry.ledgers[0].default_path = alias;
  const before = readFileSync(f.path);
  assert.throws(() => compactLedger({ ...f, path: alias, keep }), /authoritative/i);
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

test('journal publication IO failure preserves the hot preimage and recovery remains possible', t => {
  const f = fixture(t);
  const initial = records(f);
  const before = readFileSync(f.path);
  const journal = f.path + '.journal.json';
  assert.throws(() => compactLedger({ ...f, keep, onPhase(phase) {
    if (phase === 'after-archive') mkdirSync(journal);
  } }), /EISDIR|ENOTDIR|ENOTEMPTY/);
  assert.deepEqual(readFileSync(f.path), before);
  rmSync(journal, { recursive: true });
  recoverLedger(f);
  assert.deepEqual(ids(records(f)), ids(initial));
});

test('CLI never dispatches legacy prose or disabled rotations, and only dry-runs an enabled plan', t => {
  const f = fixture(t);
  const registryPath = join(f.dir, 'registry.json');
  for (const rotation of ['none', 'writer-owned trim every 30d', 'unknown-zst', 'key-latest-plus-window-zst']) {
    f.registry.ledgers[0].rotation = rotation;
    writeFileSync(registryPath, JSON.stringify(f.registry));
    const result = spawnSync(process.execPath, [cli, '--registry', registryPath, '--id', f.id, '--dry-run'], {
      encoding: 'utf8', env: { ...process.env, HOME: f.dir },
    });
    if (rotation === 'key-latest-plus-window-zst') {
      assert.equal(result.status, 0, result.stderr);
      assert.equal(JSON.parse(result.stdout).activated, false);
    } else {
      assert.notEqual(result.status, 0);
      assert.match(result.stderr, /rotation/i);
    }
    assert.deepEqual(readdirSync(f.dir).sort(), ['fixture.jsonl', 'registry.json']);
  }
});

test('an empty hot generation can be appended and rotated without changing historical identities', t => {
  const f = fixture(t);
  const initial = records(f);
  compactLedger({ ...f, keep: () => false });
  assert.equal(statSync(f.path).size, 0);
  assert.deepEqual(ids(records(f)), ids(initial));
  appendFileSync(f.path, jsonl([{ n: 1 }]));
  const next = records(f);
  assert.deepEqual(next.map(r => r.record), [...rows, { n: 1 }]);
  compactLedger({ ...f, keep: () => false });
  assert.deepEqual(ids(records(f)), ids(next));
});


for (const phase of ['after-journal', 'after-hot']) {
  test(`appender acquires only after recovery of ${phase}`, t => {
    const f = fixture(t);
    const initial = records(f);
    const crash = child(`
      import {compactLedger} from ${JSON.stringify(moduleUrl)};
      compactLedger({...JSON.parse(process.argv[1]), keep: row => row.n >= 2,
        onPhase: at => { if (at === process.argv[2]) process.kill(process.pid, 'SIGKILL'); }});
    `, JSON.stringify(f), phase);
    assert.equal(crash.signal, 'SIGKILL', crash.stderr);
    assert.throws(() => ledgerLock(f.path), /journal|recover/i);
    const lock = ledgerLock(f.path, f);
    try { appendFileSync(f.path, jsonl([{ n: 5 }])); }
    finally { lock.release(); }
    const result = records(f);
    assert.deepEqual(result.map(r => r.record), [...rows, { n: 5 }]);
    assert.deepEqual(ids(result.slice(0, rows.length)), ids(initial));
  });
}

test('unregistered logical reads cannot publish a manifest or recover a journal', t => {
  const f = fixture(t);
  assert.throws(() => records({ ...f, id: 'unknown' }), /unregistered/i);
  assert.deepEqual(readdirSync(f.dir), ['fixture.jsonl']);
});

test('killed mkdir lock owner leaves a fail-closed fence for operator quiescence verification', t => {
  const f = fixture(t);
  const result = child(`
    import {ledgerLock} from ${JSON.stringify(moduleUrl)};
    process.env.PATH = process.argv[2];
    ledgerLock(process.argv[1]);
    process.kill(process.pid, 'SIGKILL');
  `, f.path, f.dir);
  assert.equal(result.signal, 'SIGKILL');
  const retry = child(`
    import {ledgerLock} from ${JSON.stringify(moduleUrl)};
    process.env.PATH = process.argv[2];
    ledgerLock(process.argv[1]);
  `, f.path, f.dir);
  assert.notEqual(retry.status, 0);
  assert.match(retry.stderr, /lock busy/);
  assert.deepEqual(readFileSync(f.path, 'utf8'), jsonl(rows));
});


test('ordinary registered append does not require an archive decompressor when no recovery is pending', t => {
  const f = fixture(t);
  compactLedger({ ...f, keep });
  const bin = join(f.dir, 'bin');
  mkdirSync(bin);
  writeFileSync(join(bin, 'zstd'), '#!/bin/sh\nexit 99\n', { mode: 0o700 });
  const oldPath = process.env.PATH;
  process.env.PATH = bin + ':' + oldPath;
  try {
    const lock = ledgerLock(f.path, f);
    try { appendFileSync(f.path, jsonl([{ n: 7 }])); }
    finally { lock.release(); }
  } finally { process.env.PATH = oldPath; }
  assert.deepEqual(records(f).map(r => r.record), [...rows, { n: 7 }]);
});

test('rotation preserves a hot file with a different supplementary group', t => {
  const f = fixture(t);
  const old = statSync(f.path);
  const group = process.getgroups?.().find(gid => gid !== old.gid);
  if (group === undefined) { t.skip('no alternate supplementary group'); return; }
  chownSync(f.path, old.uid, group);
  compactLedger({ ...f, keep });
  assert.equal(statSync(f.path).gid, group);
  assert.equal(statSync(f.path).uid, old.uid);
});

test('registered append refuses a torn hot tail without changing bytes or creating a manifest', t => {
  const f = fixture(t);
  appendFileSync(f.path, '{"n":');
  const before = readFileSync(f.path);
  assert.throws(() => ledgerLock(f.path, f), /torn|incomplete/i);
  assert.deepEqual(readFileSync(f.path), before);
  assert.equal(readdirSync(f.dir).some(n => n.endsWith('.manifest.json')), false);
  truncateSync(f.path, 0);
  ledgerLock(f.path, f).release();
});
