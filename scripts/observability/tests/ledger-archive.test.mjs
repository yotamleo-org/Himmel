// Promise: archive recovery preserves ordered occurrences
import { after, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFileSync, chmodSync, chownSync, linkSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, statSync, symlinkSync, truncateSync, writeFileSync } from 'node:fs';
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as engine from '../ledger-archive.mjs';
import { compactLedger, readLogicalLedger, recoverLedger, ledgerLock } from '../ledger-archive.mjs';

const parent = process.env.HIMMEL_TMP_ROOT || join(process.env.HOME, 'himmel_tmp', 'archive-tests');
fs.mkdirSync(parent, { recursive: true });
const root = fs.realpathSync(fs.mkdtempSync(join(parent, 'archive-test-')));
after(() => fs.rmSync(root, { recursive: true, force: true }));
for (const name of ['home', 'tmp', 't3']) fs.mkdirSync(join(root, name));
Object.assign(process.env, { HOME: join(root, 'home'), HIMMEL_TMP_ROOT: root, TMPDIR: join(root, 'tmp'),
  SQLITE_TMPDIR: join(root, 'tmp'), HIMMEL_TELEMETRY_DB_DIR: join(root, 'store'), T3CODE_HOME: join(root, 't3'),
  HIMMEL_USAGE_STORE: join(root, 'usage'), HIMMEL_EVAL_RUNS_LEDGER: join(root, 'eval.jsonl'),
  CR_LEDGER: join(root, 'cr.jsonl'), RUN_HOOK_CHAIN_RUN_LOG: join(root, 'hooks.jsonl'),
  HIMMEL_LEDGER_REGISTRY: join(root, 'registry.json') });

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
  const row = { id: 'fixture', rotation_active: true, default_path: path, writer, format: 'jsonl', rotation: 'key-latest-plus-window-zst' };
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
  compactLedger({ ...f, policyOverride: keep });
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
  compactLedger({ ...f, policyOverride: r => r.n === 4 });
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
      compactLedger({...JSON.parse(options), policyOverride: row => row.n >= 2,
        onPhase: at => { if (at === phase) process.kill(process.pid, 'SIGKILL'); }});
    `, JSON.stringify(f), phase);
    assert.equal(result.signal, 'SIGKILL', result.stderr);
    recoverLedger(f);
    assert.equal(readdirSync(f.dir).filter(n => n.endsWith('.tmp')).length, 0);
    const recovered = records(f);
    assert.deepEqual(recovered.map(r => r.record), rows);
    assert.deepEqual(ids(recovered), ids(expected));
    compactLedger({ ...f, policyOverride: keep });
    assert.deepEqual(ids(records(f)), ids(expected));
  });
}

test('a cooperating appender cannot enter while compaction holds the same kernel lock', t => {
  const f = fixture(t);
  const lock = ledgerLock(f.path);
  try {
    const result = child(`
      import {compactLedger} from ${JSON.stringify(moduleUrl)};
      compactLedger({...JSON.parse(process.argv[1]), policyOverride: () => false});
    `, JSON.stringify(f));
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /lock|busy|running/i);
    appendFileSync(f.path, jsonl([{ n: 4 }]));
  } finally { lock.release(); }
  compactLedger({ ...f, policyOverride: keep });
  assert.deepEqual(records(f).map(r => r.record), [...rows, { n: 4 }]);
});

test('malformed or torn row refuses publication without changing hot bytes', t => {
  const f = fixture(t);
  appendFileSync(f.path, '{bad\n');
  const before = readFileSync(f.path);
  assert.throws(() => compactLedger({ ...f, policyOverride: keep }), /JSON|malformed/);
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

test('truncated archive makes both reading and further rotation fail closed', t => {
  const f = fixture(t);
  compactLedger({ ...f, policyOverride: keep });
  const [archive] = archives(f);
  writeFileSync(archive, readFileSync(archive).subarray(0, 5));
  const before = readFileSync(f.path);
  assert.throws(() => records(f), /archive|hash|zstd/i);
  assert.throws(() => compactLedger({ ...f, policyOverride: keep }), /archive|hash|zstd/i);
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
    assert.throws(() => compactLedger({ ...bad, policyOverride: keep }), /register|writer|rotation|policy/i);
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
    for (const flags of [[], ['--dry-run'], ['--recover'], ['--apply'], ['--read'], ['--adopt'], ['--downgrade-manifest', '--maintenance'], ['--recover-orphan-lock', '--maintenance']]) {
      const result = spawnSync(process.execPath, [cli, '--registry', registryPath, '--id', f.id, ...flags], { encoding: 'utf8', env: { ...process.env, HOME: f.dir } });
      assert.notEqual(result.status, 0);
      assert.match(result.stderr, /authoritative|status-events/i);
      assert.equal(sha(readFileSync(f.path)), sha(before));
    }
    assert.throws(() => compactLedger({ ...f, policyOverride: keep, rotation_policy: 'fold-compact-zst' }), /authoritative|status-events/i);
    assert.equal(sha(readFileSync(f.path)), sha(before));
    assert.deepEqual(archives(f), []);
  });
}

test('a previously observed appended suffix cannot disappear or be replaced', t => {
  const f = fixture(t);
  compactLedger({ ...f, policyOverride: keep });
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
    compactLedger({ ...f, policyOverride: keep });
    const manifestPath = f.path + '.manifest.json';
    const { integrity: _old, ...manifest } = JSON.parse(readFileSync(manifestPath, 'utf8'));
    if (damage === 'missing-map') manifest.hot.kept.pop();
    else manifest.generation_id = manifest.archives[0].origin_generation;
    writeFileSync(manifestPath, JSON.stringify({ ...manifest, integrity: sha(JSON.stringify(manifest)) }));
    const before = readFileSync(f.path);
    assert.throws(() => records(f), /mapping|generation/i);
    assert.throws(() => compactLedger({ ...f, policyOverride: keep }), /mapping|generation/i);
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
  try { assert.throws(() => compactLedger({ ...f, policyOverride: keep }), /zstd/i); }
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
  assert.throws(() => compactLedger({ ...f, policyOverride: keep }), /lock busy/i);
  rmSync(storeLock, { recursive: true });
  const commit = join(f.dir, '.commit.new');
  writeFileSync(commit, 'pending');
  const before = readFileSync(f.path);
  assert.throws(() => compactLedger({ ...f, policyOverride: keep }), /commit journal/i);
  assert.throws(() => records(f), /commit journal/i);
  assert.equal(readFileSync(commit, 'utf8'), 'pending');
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

test('usage archive defers to the shell PID claim after creating the lock directory', t => {
  const f = domain(t, 'usage-records');
  const lock = join(f.dir, '.lock');
  const pid = join(lock, 'pid');
  const mkdir = fs.mkdirSync;
  fs.mkdirSync = (path, ...args) => {
    mkdir(path, ...args);
    if (path === lock) writeFileSync(pid, 'shell owner\n', { flag: 'wx' });
  };
  syncBuiltinESMExports();
  try {
    assert.throws(() => compactLedger(f), /ledger lock busy/);
    assert.equal(readFileSync(pid, 'utf8'), 'shell owner\n');
    assert.deepEqual(readdirSync(lock), ['pid']);
  } finally {
    fs.mkdirSync = mkdir;
    syncBuiltinESMExports();
  }
});

test('status-events symlink alias cannot opt into a custom registry rotation', t => {
  const f = fixture(t, 'status-events.jsonl');
  const alias = join(f.dir, 'alias.jsonl');
  symlinkSync(f.path, alias);
  f.registry.ledgers[0].default_path = alias;
  const before = readFileSync(f.path);
  assert.throws(() => compactLedger({ ...f, path: alias, policyOverride: keep }), /authoritative/i);
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

test('journal publication IO failure preserves the hot preimage and recovery remains possible', t => {
  const f = fixture(t);
  const initial = records(f);
  const before = readFileSync(f.path);
  const journal = f.path + '.journal.json';
  assert.throws(() => compactLedger({ ...f, policyOverride: keep, onPhase(phase) {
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
  compactLedger({ ...f, policyOverride: () => false });
  assert.equal(statSync(f.path).size, 0);
  assert.deepEqual(ids(records(f)), ids(initial));
  appendFileSync(f.path, jsonl([{ n: 1 }]));
  const next = records(f);
  assert.deepEqual(next.map(r => r.record), [...rows, { n: 1 }]);
  compactLedger({ ...f, policyOverride: () => false });
  assert.deepEqual(ids(records(f)), ids(next));
});


for (const phase of ['after-journal', 'after-hot']) {
  test(`appender acquires only after recovery of ${phase}`, t => {
    const f = fixture(t);
    const initial = records(f);
    const crash = child(`
      import {compactLedger} from ${JSON.stringify(moduleUrl)};
      compactLedger({...JSON.parse(process.argv[1]), policyOverride: row => row.n >= 2,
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

test('ordinary registered append does not require an archive decompressor when no recovery is pending', t => {
  const f = fixture(t);
  compactLedger({ ...f, policyOverride: keep });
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
  compactLedger({ ...f, policyOverride: keep });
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

function domain(t, id) {
  const f = fixture(t);
  const evals = id === 'eval-runs';
  f.id = id;
  if (evals) f.writer = 'scripts/eval/lib/eval_runs.py';
  Object.assign(f.registry.ledgers[0], { id, writer: f.writer,
    rotation: evals ? 'baseline-preserving-zst' : 'key-latest-plus-window-zst' });
  return f;
}

function command(f, ...args) {
  const file = join(f.dir, 'registry.json');
  writeFileSync(file, JSON.stringify(f.registry));
  return spawnSync(process.execPath, [cli, '--registry', file, '--id', f.id, ...args], { encoding: 'utf8' });
}

const listing = f => readdirSync(f.dir).filter(n => n !== 'registry.json').map(n => [n, statSync(join(f.dir, n)).mtimeMs]);
const manifest = f => JSON.parse(readFileSync(f.path + '.manifest.json'));

test('publication boundary refuses inactive, mismatched, hard-linked and non-scratch targets', t => {
  const f = domain(t, 'eval-runs'), row = f.registry.ledgers[0];
  const before = readFileSync(f.path);
  row.rotation_active = false;
  assert.equal(command(f, '--read').status, 0);
  assert.notEqual(command(f, '--apply').status, 0);
  assert.throws(() => compactLedger(f), /active/);
  assert.throws(() => compactLedger({ ...f, policyOverride: keep }), /active/);
  row.rotation_active = true;
  assert.throws(() => compactLedger({ ...f, keep }), /keep/);
  row.rotation = 'incident-window-zst';
  assert.throws(() => compactLedger(f), /policy|rotation/);
  const env = { ...process.env, HIMMEL_TMP_ROOT: process.env.HOME };
  assert.throws(() => compactLedger({ ...f, env, policyOverride: keep }), /scratch/);
  linkSync(f.path, f.path + '.alias');
  assert.throws(() => compactLedger(f), /hard links/);
  assert.deepEqual(readFileSync(f.path), before);
  assert.deepEqual(archives(f), []);
});

test('pure reads never adopt, update growth, or finish a prepared journal', t => {
  const f = fixture(t);
  for (const phase of ['initial', 'grown', 'journal']) {
    if (phase === 'grown') { records(f); appendFileSync(f.path, jsonl(rows)); }
    if (phase === 'journal') assert.throws(() => compactLedger({ ...f, policyOverride: keep,
      onPhase(at) { if (at === 'after-journal') throw new Error('stop'); } }), /stop/);
    const before = listing(f);
    const read = () => [...readLogicalLedger(f, { pure: true })];
    if (phase === 'journal') {
      assert.throws(read, /prepared journal, retry/);
      assert.throws(() => engine.snapshotLedger(f), /prepared journal, retry/);
      assert.match(command(f, '--read').stderr, /prepared journal, retry/);
    } else {
      assert.equal(read().length, phase === 'initial' ? 4 : 8);
      assert.equal(command(f, '--read').status, 0);
    }
    assert.deepEqual(listing(f), before);
  }
  f.registry.ledgers[0].rotation_active = false;
  assert.equal(recoverLedger(f).generation, 1);
});

test('snapshotLedger pins hot bytes and archives across rotation and append', t => {
  const f = fixture(t);
  const first = compactLedger({ ...f, policyOverride: keep });
  const snap = engine.snapshotLedger(f);
  try {
    assert.equal(snap.manifest.generation_id, first.generation_id);
    assert.equal(snap.hot.size, statSync(f.path).size);
    appendFileSync(f.path, jsonl(rows));
    compactLedger({ ...f, policyOverride: keep });
    renameSync(first.archives[0].archive_path, f.path + '.moved');
    assert.deepEqual([...snap.entries()].map(r => r.record), rows);
  } finally { snap.close(); }
});

test('usage and eval keepers preserve latest keys, hot-only readers and commit journals', t => {
  const u = domain(t, 'usage-records');
  const old = [{ ticket: 'a' }, { kind: 'phase-cost', phase: 'p', session: 's' },
    { kind: 'route-call', session: 's', tool_use_id: 't' }];
  const usage = [...old, ...old, { ...old[1], account: 'b' }].map((r, i) => ({ day: '2021-01-01', i, ...r }));
  writeFileSync(u.path, jsonl(usage));
  compactLedger(u);
  assert.equal(readFileSync(u.path, 'utf8'), jsonl(usage.slice(3)));
  for (const name of ['.commit', '.commit.new']) {
    const file = join(u.dir, name);
    writeFileSync(file, 'pending');
    for (const fn of [compactLedger, recoverLedger, engine.snapshotLedger, records, engine.downgradeManifest, engine.recoverOrphanLock]) {
      assert.throws(() => fn({ ...u, maintenance: true }), /commit journal/);
      assert.equal(readFileSync(file, 'utf8'), 'pending');
    }
    rmSync(file);
  }
  const f = domain(t, 'eval-runs');
  const data = [...Array.from({ length: 13 }, (_, i) => ({ i, status: 'ok', meta: { baseline: i === 0 } })),
    { status: 'failed' }, ...['retrieval-eval', 'answer-ab'].flatMap(evalName => [{ eval: evalName }, { eval: evalName }])]
    .map(r => ({ ts: '2021-01-01', eval: 'leg-trajectory', ...r }));
  writeFileSync(f.path, jsonl(data));
  compactLedger(f);
  assert.equal(readFileSync(f.path, 'utf8'), jsonl([data[0], ...data.slice(3)]));
});

test('streaming and decode verify exit after valid bytes, even with unusable TMPDIR', async t => {
  const f = domain(t, 'eval-runs');
  const old = { ...process.env };
  t.after(() => { process.env.TMPDIR = old.TMPDIR; process.env.PATH = old.PATH; });
  process.env.TMPDIR = f.path;
  compactLedger({ ...f, policyOverride: keep });
  compactLedger({ ...f, policyOverride: keep });
  assert.deepEqual(records(f).map(r => r.record), rows);
  const zstd = spawnSync('sh', ['-c', 'command -v zstd'], { encoding: 'utf8' }).stdout.trim();
  writeFileSync(join(f.dir, 'zstd'), '#!/bin/sh\n"' + zstd + '" "$@" || exit 1\nif [ "$1" = -dc ]; then exit 9; fi\n', { mode: 0o700 });
  process.env.PATH = f.dir + ':' + old.PATH;
  const iter = readLogicalLedger(f);
  assert.deepEqual(iter.next().value.record, rows[0]);
  assert.throws(() => [...iter], /zstd/);
  const out = command(f, '--read');
  assert.notEqual(out.status, 0);
  assert.equal(out.stdout, jsonl(rows));
  const { ingestJsonl } = await import('../../telemetry/ingest-jsonl.mjs');
  assert.throws(() => ingestJsonl(process.env, { registry: f.registry, ledgers: [f.id] }), /zstd/);
  assert.ok(!readdirSync(f.dir).some(n => n.includes('.tmp')));
});

function seed(file, n, make) {
  writeFileSync(file, '');
  const hash = createHash('sha256');
  for (let i = 0; i < n; i += 1000) {
    const block = jsonl(Array.from({ length: Math.min(1000, n - i) }, (_, j) => make(i + j)));
    hash.update(block);
    appendFileSync(file, block);
  }
  return hash.digest('hex');
}

test('run-encoded manifest fits 64 KiB for 2M lines, inline and fragmented', t => {
  assert.equal(typeof engine.snapshotLedger, 'function');
  for (const fragmented of [false, true]) {
    const f = fixture(t);
    const expected = seed(f.path, 2_000_000, n => ({ n }));
    const next = compactLedger({ ...f, policyOverride: r => fragmented && r.n % 2 === 0 });
    assert.equal(next.next_ordinal, 2_000_000);
    assert.ok(statSync(f.path + '.manifest.json').size <= 65536);
    if (fragmented) assert.equal(statSync(next.hot.kept.path).mode & 0o777, 0o600);
    const hash = createHash('sha256');
    for (const entry of readLogicalLedger(f)) hash.update(entry.raw);
    assert.equal(hash.digest('hex'), expected);
    const before = listing(f);
    assert.match(command(f, '--downgrade-manifest', '--maintenance').stderr, /64 MiB/);
    assert.deepEqual(listing(f), before);
  }
});

for (const side of ['sender', 'receiver']) {
  test(`a late wake-up of the zstd ${side} loses no bytes`, t => {
    const f = fixture(t);
    const expected = seed(f.path, 40_000, n => ({ n }));
    compactLedger({ ...f, policyOverride: () => false });
    const { wait, notify } = Atomics;
    const sleep = () => wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
    let late = 0;
    t.after(() => { Atomics.wait = wait; });
    Atomics.wait = (control, index, value, timeout) => {
      if (index !== 0) return wait(control, index, value, timeout);
      if (side === 'receiver' && !late && !Atomics.load(control, 0)) { late++; return 'ok'; }
      const woke = wait(control, index, value, timeout);
      if (side === 'sender' && !late && Atomics.load(control, 0) > 0) {
        sleep();
        late += notify(control, 0);
        if (late) sleep();
      }
      return woke;
    };
    const hash = createHash('sha256');
    for (const entry of readLogicalLedger(f)) hash.update(entry.raw);
    assert.ok(late > 0, `no late wake-up reached the ${side}`);
    assert.equal(hash.digest('hex'), expected);
  });
}

test('streaming retention matches v1 for 700 MiB usage and 1M eval rows on a 256 MiB heap', t => {
  assert.equal(typeof engine.snapshotLedger, 'function');
  const base = spawnSync('git', ['show', '0757fa00af:scripts/observability/compact-ledgers.mjs'], { encoding: 'utf8' });
  assert.equal(base.status, 0, base.stderr);
  for (const id of ['usage-records', 'eval-runs']) {
    const f = domain(t, id);
    const pad = 'x'.repeat(253);
    if (id === 'usage-records') {
      seed(f.path, 2_200_000, i => ({ day: '2020-01-01', ticket: 't' + (i % 500000), session: 's',
        ...(i < 2_000_000 ? { kind: 'route-call', tool_use_id: i } : { kind: 'phase-cost', phase: i % 100000 }), pad }));
      assert.ok(statSync(f.path).size >= 700 * 1024 ** 2);
    } else seed(f.path, 1_000_000, i => ({ eval: 'q', confighash: i % 50000, ts: '2020-01-01', status: 'ok', i }));
    const reference = join(f.dir, 'reference.mjs');
    writeFileSync(reference, `import fs from 'node:fs'; import readline from 'node:readline';
      ${base.stdout.slice(base.stdout.indexOf('const DAY_MS'), base.stdout.indexOf('/** keep(record)'))}
      const rows = [], hash = (await import('node:crypto')).createHash('sha256');
      for await (const line of readline.createInterface({input:fs.createReadStream(process.argv[2])})) rows.push(JSON.parse(line));
      const keep = POLICIES[process.argv[3]].keepers(rows, Date.now());
      rows.forEach((r, i) => { if (keep.has(i)) hash.update(JSON.stringify(r)+'\\n'); });
      console.log(hash.digest('hex'));`);
    const ref = spawnSync(process.execPath, ['--max-old-space-size=6144', reference, f.path, id], { encoding: 'utf8' });
    assert.equal(ref.status, 0, ref.stderr);
    compactLedger(f);
    assert.equal(spawnSync('sh', ['-c', 'shasum -a 256 < "$1"', 'sh', f.path], { encoding: 'utf8' }).stdout.split(' ')[0], ref.stdout.trim());
  }
});

test('streaming retention refuses a 65 MiB record', t => {
  const f = fixture(t);
  writeFileSync(f.path, Buffer.alloc(65 * 1024 ** 2, 32));
  appendFileSync(f.path, '{}\n');
  assert.throws(() => compactLedger({ ...f, policyOverride: keep }), /oversized-record/);
});

test('manifest downgrade reads through the original engine, then upgrades on publish', t => {
  const f = fixture(t);
  const expected = records(f);
  compactLedger({ ...f, policyOverride: keep });
  appendFileSync(f.path, jsonl(rows));
  compactLedger({ ...f, policyOverride: keep });
  const before = records(f);
  assert.equal(command(f, '--downgrade-manifest', '--maintenance').status, 0);
  assert.equal(manifest(f).v, 1);
  const base = join(f.dir, 'scripts/observability/ledger-archive.mjs');
  for (const file of ['scripts/observability/ledger-archive.mjs', 'scripts/where-are-we/lib/runtime.mjs', f.writer]) {
    const dest = join(f.dir, file);
    mkdirSync(join(dest, '..'), { recursive: true });
    const blob = spawnSync('git', ['show', '0757fa00af:' + file]);
    assert.equal(blob.status, 0);
    writeFileSync(dest, blob.stdout);
  }
  const legacy = child(`import {readLogicalLedger} from ${JSON.stringify('file://' + base)};
    for(const entry of readLogicalLedger(JSON.parse(process.argv[1]))) process.stdout.write(entry.raw);`, JSON.stringify(f));
  assert.equal(legacy.status, 0, legacy.stderr);
  assert.equal(legacy.stdout, jsonl([...rows, ...rows]));
  assert.deepEqual(ids(records(f)), ids(before));
  assert.equal(manifest(f).v, 1);
  assert.equal(compactLedger({ ...f, policyOverride: keep }).v, 2);
  assert.deepEqual(ids(records(f)).slice(0, 4), ids(expected));
});

test('fragmented downgrade and re-upgrade keep origin offsets through sidecars', t => {
  const f = fixture(t);
  seed(f.path, 1101, n => ({ n }));
  compactLedger({ ...f, policyOverride: r => r.n % 2 === 0,
    onPhase(at) { if (at === 'before-archive') appendFileSync(f.path, jsonl([{ n: 1101 }])); } });
  const expected = ids(records(f));
  assert.equal(command(f, '--downgrade-manifest', '--maintenance').status, 0);
  const next = compactLedger({ ...f, policyOverride: keep });
  assert.ok(next.archives[0].kept.path);
  assert.ok(next.archives[1].map.path);
  assert.deepEqual(ids(records(f)), expected);
});

test('a stopped reader seals its observed suffix and overlapping readers accept the same snapshot', t => {
  const f = fixture(t);
  records(f);
  appendFileSync(f.path, jsonl(rows));
  const a = readLogicalLedger(f), b = readLogicalLedger(f);
  a.next(); b.next();
  assert.equal([...a].length, 7);
  assert.equal([...b].length, 7);
  appendFileSync(f.path, jsonl(rows));
  const partial = readLogicalLedger(f);
  for (let i = 0; i < 9; i++) partial.next();
  partial.return();
  truncateSync(f.path, jsonl(rows).length * 2);
  assert.throws(() => records(f), /prefix|generation/);
});

test('a corrupt sidecar compressor cannot publish even when it exits zero', t => {
  const f = fixture(t);
  const old = process.env.PATH;
  const zstd = spawnSync('sh', ['-c', 'command -v zstd'], { encoding: 'utf8' }).stdout.trim();
  assert.ok(zstd);
  seed(f.path, 1200, n => ({ n }));
  writeFileSync(join(f.dir, 'zstd'), `#!/bin/sh
if [ "$1" = -c ] && [ ! -e "${f.dir}/called" ]; then
  touch "${f.dir}/called"
  cat >/dev/null
  printf wrong | "${zstd}" -c
else exec "${zstd}" "$@"; fi
`, { mode: 0o700 });
  process.env.PATH = f.dir + ':' + old;
  try { assert.throws(() => compactLedger({ ...f, policyOverride: r => r.n % 2 === 0 }), /zstd frame hash mismatch/); }
  finally { process.env.PATH = old; }
  assert.ok(fs.existsSync(join(f.dir, 'called')));
  assert.deepEqual(archives(f), []);
});

test('v1 journals recover before and after the legacy hot rename', t => {
  for (const phase of ['after-journal', 'after-hot', 'after-manifest']) {
    const f = fixture(t);
    const base = join(f.dir, 'scripts/observability/ledger-archive.mjs');
    for (const file of ['scripts/observability/ledger-archive.mjs', 'scripts/where-are-we/lib/runtime.mjs', f.writer]) {
      const dest = join(f.dir, file);
      mkdirSync(join(dest, '..'), { recursive: true });
      const blob = spawnSync('git', ['show', '0757fa00af:' + file]);
      assert.equal(blob.status, 0);
      writeFileSync(dest, blob.stdout);
    }
    const p = child(`import {compactLedger} from ${JSON.stringify('file://' + base)};
      compactLedger({...JSON.parse(process.argv[1]), keep:r=>r.n>=2,
        onPhase(at) { if (at === process.argv[2]) process.kill(process.pid,'SIGKILL'); }});`, JSON.stringify(f), phase);
    assert.equal(p.signal, 'SIGKILL', p.stderr);
    f.registry.ledgers[0].rotation_active = false;
    assert.equal(recoverLedger(f).generation, 1);
    assert.equal(readFileSync(f.path, 'utf8'), jsonl(rows.slice(2)));
    assert.deepEqual(records(f).map(r => r.record), rows);
  }
});

test('archive failure leaves a grown hot prefix unsealed', t => {
  const f = fixture(t);
  compactLedger({ ...f, policyOverride: keep });
  const before = manifest(f);
  appendFileSync(f.path, jsonl(rows));
  const [file] = archives(f);
  const bytes = readFileSync(file);
  truncateSync(file);
  assert.throws(() => records(f), /archive|zstd/);
  assert.deepEqual(manifest(f), before);
  writeFileSync(file, bytes);
  truncateSync(f.path, before.hot.bytes);
  assert.deepEqual(records(f).map(r => r.record), rows);
});

test('alternate registry maintenance checks apply to writes only', t => {
  const f = fixture(t);
  const file = join(f.dir, 'registry.json');
  writeFileSync(file, JSON.stringify(f.registry));
  const link = join(f.dir, 'link');
  symlinkSync(file, link);
  const env = { ...process.env, HIMMEL_TMP_ROOT: process.env.HOME };
  const run = mode => spawnSync(process.execPath, [cli, '--registry', link, '--id', f.id, mode, '--maintenance'], { env, encoding: 'utf8' });
  const adopt = run('--adopt');
  assert.equal(adopt.status, 1);
  assert.match(adopt.stderr, /scratch/);
  assert.equal(run('--dry-run').status, 0);
  const read = run('--read');
  assert.equal(read.status, 0, read.stderr);
  assert.equal(read.stdout, jsonl(rows));
});

test('non-pure readers check growth before yielding and finish across concurrent rotation', t => {
  const f = fixture(t);
  compactLedger({ ...f, policyOverride: keep });
  const size = statSync(f.path).size;
  appendFileSync(f.path, '{"n":');
  const torn = readLogicalLedger(f);
  try { assert.throws(() => torn.next(), /torn|incomplete|malformed/); }
  finally { torn.return(); }
  truncateSync(f.path, size);
  appendFileSync(f.path, jsonl(rows));
  const reader = readLogicalLedger(f);
  const first = reader.next().value;
  compactLedger({ ...f, policyOverride: keep });
  const captured = [first, ...reader];
  assert.deepEqual(ids(captured), ids(records(f)));
  assert.deepEqual(captured.map(r => r.record), [...rows, ...rows]);
});
