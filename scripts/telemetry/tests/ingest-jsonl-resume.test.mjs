// Promise: JSONL ingestion resumes only inside a validated lineage, backfills old rows, fails closed and stays within a bounded heap.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import { userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { openTelemetryWriter, SCHEMA_CATALOG } from '../db.mjs';
import * as ingester from '../ingest-jsonl.mjs';
const { ingestJsonl } = ingester;
import { readEvalTelemetry } from '../read.mjs';
import { compactLedger } from '../../observability/ledger-archive.mjs';

const WRITERS = { 'usage-records': 'scripts/usage/usage-compute.sh', 'eval-runs': 'scripts/eval/lib/eval_runs.py',
  'hook-runs': 'scripts/hooks/run-hook-with-bash.js' };
const ROTATION = { 'usage-records': 'key-latest-plus-window-zst', 'eval-runs': 'baseline-preserving-zst', 'hook-runs': 'incident-window-zst' };
const IDS = Object.keys(WRITERS);
const repo = fileURLToPath(new URL('../../../', import.meta.url));
const archiveUrl = new URL('../../observability/ledger-archive.mjs', import.meta.url).href;
const ingestUrl = new URL('../ingest-jsonl.mjs', import.meta.url).href;
const cli = fileURLToPath(new URL('../telemetry-cli.mjs', import.meta.url));
const HISTORY = ['jsonl_occurrence_facts', 'usage_phase_rollups', 'usage_daily_rollups', 'usage_ticket_rollups', 'eval_run_rollups',
  'hook_daily_rollups', 'hook_incident_rollups'];
const MiB = 1024 ** 2;

const jsonl = rows => rows.map(r => JSON.stringify(r) + '\n').join('');
const usage = (n, from = 0) => Array.from({ length: n }, (_, j) => {
  const i = from + j;
  return i % 2 ? { ticket: `HIMMEL-${i % 7}`, kind: 'leg', ts: '2026-12-01T00:00:00Z', usd: i, tokens: 5 * i }
    : { kind: 'phase-cost', day: `2026-12-0${1 + (i % 3)}`, session: `s${i % 5}`, parent: null, lane: 'impl', class: 'leg', model: 'm', phase: `p${i % 2}`,
      phase_rule: 'r', calls: 1 + (i % 9), in: 10, out: 1, cache_read: 3, cc_5m: 0, cc_1h: 0, usd: 0.1 * (1 + (i % 7)), mark: 'counted' };
});
const evals = (n, from = 0) => Array.from({ length: n }, (_, j) => {
  const i = from + j;
  return { v: 1, ts: `2026-12-0${1 + (i % 2)}T00:00:00Z`, kind: 'eval-run', eval: i % 4 ? 'lane-quality' : 'leg-trajectory', status: i % 3 === 2 ? 'partial' : 'ok',
    confighash: `c${i % 2}`, metrics: { score: i % 10 }, ...(i % 4 ? {} : { run_id: `r${i}`, config: { profile: 'p' }, meta: { leg: true } }) };
});
const hooks = (n, from = 0, pad = 0) => Array.from({ length: n }, (_, j) => {
  const i = from + j;
  return { v: 1, ts: `2026-12-0${1 + (i % 2)}T01:00:00Z`, event: 'PreToolUse', exit: i % 3 === 0 ? 2 : 0, elapsed: 5 + i,
    members: [{ member: 'b.sh', outcome: i % 3 === 0 ? 'deny' : 'allow' }], ...(pad ? { pad: 'x'.repeat(pad) } : {}) };
});

function scratch(t) {
  const parent = process.env.HIMMEL_TMP_ROOT || join(userInfo().homedir, 'himmel_tmp', 'telemetry-tests');
  fs.mkdirSync(parent, { recursive: true, mode: 0o700 });
  const root = fs.realpathSync(fs.mkdtempSync(join(fs.realpathSync(parent), 'resume-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  return root;
}

function world(t) {
  const root = scratch(t);
  for (const dir of ['home', 'ledgers', 'tmp']) fs.mkdirSync(join(root, dir));
  const env = { PATH: process.env.PATH, HOME: join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, 'telemetry'),
    TMPDIR: join(root, 'tmp'), SQLITE_TMPDIR: join(root, 'tmp') };
  const paths = {}, rows = [];
  for (const id of IDS) {
    paths[id] = join(root, 'ledgers', id + '.jsonl');
    fs.writeFileSync(paths[id], '', { mode: 0o600 });
    rows.push({ id, default_path: paths[id], writer: WRITERS[id], format: 'jsonl', rotation_active: true, rotation: ROTATION[id] });
  }
  const registry = { ledgers: rows };
  const db = join(root, 'telemetry', 'himmel-telemetry.db');
  const w = { root, env, paths, registry, db,
    append: (id, records) => fs.appendFileSync(paths[id], jsonl(records)),
    ingest: (id, extra = {}) => ingestJsonl(env, { registry, cwd: root, ledgers: [id], ...extra }).ledgers[id],
    compact: (id, keep = () => true) => compactLedger({ registry, id, writer: WRITERS[id], env, cwd: root, policyOverride: keep }),
    query: (sql, ...args) => {
      const handle = new DatabaseSync(db, { readOnly: true });
      try { return handle.prepare(sql).all(...args).map(r => ({ ...r })); } finally { handle.close(); }
    },
    exec: sql => { const handle = openTelemetryWriter(env); try { handle.exec(sql); } finally { handle.close(); } },
    state: id => w.query('SELECT * FROM jsonl_ledger_state WHERE ledger_id=?', id)[0],
    cursor: id => w.query('SELECT * FROM jsonl_ingest_cursors WHERE ledger_id=?', id)[0],
    history: () => digest(db),
    content: () => Object.fromEntries(HISTORY.map(name => [name, name === 'jsonl_occurrence_facts'
      ? w.query('SELECT ledger_id,ordinal,line_sha256,day,kind,data_json FROM jsonl_occurrence_facts ORDER BY ledger_id,ordinal')
      : w.query(`SELECT * FROM ${name} ORDER BY 1,2,3,4`)])) };
  return w;
}

function digest(file) {
  const db = new DatabaseSync(file, { readOnly: true });
  try {
    return Object.fromEntries(HISTORY.map(name => {
      const hash = createHash('sha256');
      for (const row of db.prepare(`SELECT * FROM ${name} ORDER BY 1,2,3`).iterate()) hash.update(JSON.stringify(row) + '\n');
      return [name, hash.digest('hex')];
    }));
  } finally { db.close(); }
}

/** Run a fresh full ingest of the given rows: the aggregate any lineage walk must reproduce. */
function reference(t, id, rows) {
  const w = world(t);
  w.append(id, rows);
  w.ingest(id);
  return w.content();
}

/** Count every byte the ingester pulls through readSync while fn runs. */
function counted(t, fn, short) {
  const real = fs.readSync;
  let bytes = 0;
  const mock = t.mock.method(fs, 'readSync', (fd, buffer, offset, length, position) => {
    const n = short ? short(real, fd, buffer, offset, length, position) : real(fd, buffer, offset, length, position);
    bytes += n;
    return n;
  });
  syncBuiltinESMExports();
  try { const value = fn(); return { value, bytes }; }
  finally { mock.mock.restore(); syncBuiltinESMExports(); }
}

/** Overwrite bytes in place: same inode, the way a rewrite (not an append or a rename) looks. */
function rewrite(file, position, text) {
  const fd = fs.openSync(file, 'r+');
  try { fs.writeSync(fd, Buffer.from(text), 0, Buffer.byteLength(text), position); } finally { fs.closeSync(fd); }
}

function writeRepeated(file, count, line, batch = 1000) {
  const fd = fs.openSync(file, 'a');
  try {
    for (let i = 0; i < count; i += batch) {
      let chunk = '';
      for (let j = i; j < Math.min(count, i + batch); j++) chunk += line(j);
      fs.writeSync(fd, chunk);
    }
  } finally { fs.closeSync(fd); }
}

test('resume reads only new bytes', t => {
  const w = world(t);
  const file = w.paths['hook-runs'];
  const row = JSON.stringify(hooks(1, 0, 64 * 1024)[0]) + '\n';
  writeRepeated(file, Math.ceil(1024 * MiB / row.length), () => row, 64);
  assert.ok(fs.statSync(file).size >= 1024 * MiB);
  const first = w.ingest('hook-runs');
  assert.equal(first.read.payload, fs.statSync(file).size);
  assert.deepEqual([first.read.prefix, first.read.boundary, first.read.audit], [0, 0, 0]);

  const appended = jsonl(hooks(5, 100));
  fs.appendFileSync(file, appended);
  const { value: next, bytes } = counted(t, () => w.ingest('hook-runs'));
  assert.equal(next.added, 5);
  assert.equal(next.total, first.total + 5);
  assert.equal(next.read.payload, Buffer.byteLength(appended));
  assert.equal(next.read.prefix, 4096);
  assert.ok(next.read.boundary > 0 && next.read.boundary <= 4 * MiB, `boundary ${next.read.boundary}`);
  assert.ok(next.read.audit > 0 && next.read.audit <= 256 * MiB, `audit ${next.read.audit}`);
  assert.equal(bytes, next.read.payload + next.read.prefix + next.read.boundary + next.read.audit);
  assert.equal(w.state('hook-runs').byte_offset, fs.statSync(file).size);

  for (let pass = 0; pass < 5; pass++) w.ingest('hook-runs');
  assert.ok(w.state('hook-runs').last_full_audit_at, 'a 1 GiB ledger is fully audited within 5 passes');
});

test('resume: offset zero, an empty retained hot and logical_next_ordinal from occurrence ordinals', t => {
  const w = world(t);
  assert.equal(w.ingest('hook-runs').total, 0);
  assert.equal(w.state('hook-runs').byte_offset, 0);
  w.append('hook-runs', hooks(6));
  assert.equal(w.ingest('hook-runs').added, 6);
  w.compact('hook-runs', () => false);
  assert.equal(fs.statSync(w.paths['hook-runs']).size, 0);
  assert.equal(w.ingest('hook-runs').added, 0);
  assert.equal(w.state('hook-runs').byte_offset, 0);
  assert.equal(w.state('hook-runs').logical_next_ordinal, 6);
  w.append('hook-runs', hooks(2, 6));
  assert.equal(w.ingest('hook-runs').total, 8);
  assert.deepEqual(w.query('SELECT ordinal FROM jsonl_occurrence_facts ORDER BY ordinal').map(r => r.ordinal), [0, 1, 2, 3, 4, 5, 6, 7]);
});

test('lineage: two rotations between passes equal a fresh full ingest', t => {
  const rows = usage(40);
  const expected = reference(t, 'usage-records', rows);
  const w = world(t);
  w.append('usage-records', rows.slice(0, 10));
  w.ingest('usage-records');
  w.append('usage-records', rows.slice(10, 20));
  w.compact('usage-records', r => r.kind === 'phase-cost');
  w.append('usage-records', rows.slice(20, 30));
  w.compact('usage-records', r => r.kind === 'phase-cost' && r.phase === 'p0');
  w.append('usage-records', rows.slice(30));
  const result = w.ingest('usage-records');
  assert.equal(result.added, 30);
  assert.equal(result.total, 40);
  assert.deepEqual(w.content(), expected);
  assert.equal(w.ingest('usage-records').added, 0);
  assert.deepEqual(w.content(), expected);
  assert.equal(w.query('SELECT count(DISTINCT generation_id) AS n FROM jsonl_consumed_segments')[0].n, 1);
});

test('lineage: rotation after the capture and before COMMIT stays consistent, and the next pass continues', t => {
  const rows = hooks(20);
  const expected = reference(t, 'hook-runs', rows);
  const w = world(t);
  w.append('hook-runs', rows.slice(0, 10));
  assert.equal(w.ingest('hook-runs', { onPhase: at => {
    if (at !== 'after-capture') return;
    w.compact('hook-runs', r => r.exit !== 0);
    w.append('hook-runs', rows.slice(10));
  } }).added, 10);
  assert.equal(w.ingest('hook-runs').added, 10);
  assert.deepEqual(w.content(), expected);
});

test('lineage: the compactor is blocked while the fence is held between the generation read and the hot open', t => {
  const w = world(t);
  w.append('hook-runs', hooks(8));
  let attempt;
  w.ingest('hook-runs', { onPhase: at => {
    if (at !== 'lock-collect' || attempt) return;
    attempt = spawnSync(process.execPath, ['--input-type=module', '-e', `
      import { compactLedger } from ${JSON.stringify(archiveUrl)};
      const [registry, env, cwd] = process.argv.slice(1);
      compactLedger({ registry: JSON.parse(registry), id: 'hook-runs', writer: ${JSON.stringify(WRITERS['hook-runs'])}, env: JSON.parse(env), cwd, policyOverride: () => false });
    `, JSON.stringify(w.registry), JSON.stringify(w.env), w.root], { env: w.env, encoding: 'utf8', timeout: 30_000 });
  } });
  assert.notEqual(attempt.status, 0);
  assert.match(attempt.stderr, /ledger lock busy/);
  assert.equal(fs.readdirSync(join(w.root, 'ledgers')).filter(n => n.endsWith('.jsonl.zst')).length, 0);
});

test('lineage: broken identity or history fails that ledger closed', async t => {
  const alternate = () => { let i = 0; return () => i++ % 2 === 0; };
  const ledger = w => w.paths['hook-runs'];
  const archives = w => fs.readdirSync(join(w.root, 'ledgers')).filter(n => n.startsWith('hook-runs.'));
  const flip = file => { const bytes = fs.readFileSync(file); bytes[bytes.length >> 1] ^= 0xff; fs.writeFileSync(file, bytes); };
  const cases = {
    'another ledger_uuid': [w => fs.rmSync(ledger(w) + '.manifest.json'), /identity changed/],
    'cursor generation outside the chain': [w => w.exec("UPDATE jsonl_ledger_state SET generation_id='g00000009-00000000-0000-0000-0000-000000000000'"), /outside lineage/],
    'deleted archive': [w => { w.compact('hook-runs'); fs.rmSync(join(w.root, 'ledgers', archives(w).find(n => n.endsWith('.jsonl.zst')))); }, /ENOENT/],
    'corrupt archive': [w => { w.compact('hook-runs'); flip(join(w.root, 'ledgers', archives(w).find(n => n.endsWith('.jsonl.zst')))); }, /SHA-256 mismatch/],
    'corrupt sidecar': [w => { w.compact('hook-runs', alternate()); const side = archives(w).find(n => n.endsWith('.keep.zst')); assert.ok(side, 'fixture needs a sidecar'); flip(join(w.root, 'ledgers', side)); }, /SHA-256 mismatch/],
    'ordinal gap': [w => w.exec('UPDATE jsonl_occurrence_facts SET ordinal=ordinal+1 WHERE ordinal=(SELECT max(ordinal) FROM jsonl_occurrence_facts)'), /ordinal discontinuity|conflicting occurrence/],
    'conflicting occurrence': [w => w.exec("DELETE FROM jsonl_ledger_state; UPDATE jsonl_occurrence_facts SET line_sha256='0' WHERE ordinal=3"), /conflicting occurrence/],
  };
  for (const [name, [damage, message]] of Object.entries(cases)) {
    await t.test(name, t => {
      const w = world(t);
      w.append('hook-runs', hooks(1100));
      w.ingest('hook-runs');
      damage(w);
      w.append('hook-runs', hooks(3, 1100));
      const before = w.history();
      assert.throws(() => w.ingest('hook-runs'), message);
      assert.deepEqual(w.history(), before);
      assert.equal(w.cursor('hook-runs').complete, 0);
      assert.ok(w.state('hook-runs').coverage_reason);
      assert.throws(() => w.ingest('hook-runs'), message);
      assert.deepEqual(w.history(), before);
    });
  }
});

test('lineage: a rewritten sealed prefix is refused before any batch of the new rows commits', t => {
  const w = world(t);
  const file = w.paths['hook-runs'];
  w.append('hook-runs', hooks(6));
  w.ingest('hook-runs');
  w.compact('hook-runs');
  rewrite(file, fs.readFileSync(file).indexOf('"elapsed":6'), '"elapsed":9');
  writeRepeated(file, 12_000, i => JSON.stringify(hooks(1, 6 + i)[0]) + '\n');
  const before = w.history();
  assert.throws(() => w.ingest('hook-runs'), /prefix hash mismatch/);
  assert.deepEqual(w.history(), before);
});

test('lineage: a rewritten sealed prefix is refused before unseen archived rows commit', t => {
  const w = world(t);
  const file = w.paths['hook-runs'];
  w.append('hook-runs', hooks(6));
  w.ingest('hook-runs');
  w.append('hook-runs', hooks(12_000, 6));
  w.compact('hook-runs');
  rewrite(file, fs.readFileSync(file).indexOf('"elapsed":6'), '"elapsed":9');
  const before = w.history();
  assert.throws(() => w.ingest('hook-runs'), /prefix hash mismatch/);
  assert.deepEqual(w.history(), before);
});

test('lineage: a hot file truncated after the seal check commits nothing and leaves no poisoned cursor', t => {
  const w = world(t);
  const file = w.paths['hook-runs'];
  w.append('hook-runs', hooks(12_000, 0, 200));
  w.compact('hook-runs');
  const original = fs.readFileSync(file);
  let batches = 0;
  const onPhase = phase => {
    if (phase === 'after-batch' && !batches++) fs.truncateSync(file, original.indexOf('\n') + 20);
  };
  assert.throws(() => w.ingest('hook-runs', { onPhase }), /prefix hash mismatch/);
  assert.equal(w.query('SELECT count(*) AS n FROM jsonl_occurrence_facts')[0].n, 10_000);
  fs.writeFileSync(file, original);
  assert.equal(w.ingest('hook-runs').total, 12_000);
});

test('lineage: a sealed row rewritten after the seal check is not committed', t => {
  const w = world(t);
  const file = w.paths['hook-runs'];
  w.append('hook-runs', hooks(12_000, 0, 200));
  w.compact('hook-runs');
  let batches = 0;
  const onPhase = phase => {
    if (phase !== 'after-batch' || batches++) return;
    rewrite(file, fs.readFileSync(file).indexOf('"elapsed":12004'), '"elapsed":99999');
  };
  assert.throws(() => w.ingest('hook-runs', { onPhase }), /prefix hash mismatch/);
  assert.equal(w.query('SELECT count(*) AS n FROM jsonl_occurrence_facts')[0].n, 10_000);
  assert.equal(w.cursor('hook-runs').complete, 0);
});

test('lineage: a path that merely names a retry still marks the failed ledger incomplete', t => {
  const w = world(t);
  const dir = join(w.root, 'retry-logs');
  fs.mkdirSync(dir);
  const moved = join(dir, 'hook-runs.jsonl');
  fs.renameSync(w.paths['hook-runs'], moved);
  w.paths['hook-runs'] = moved;
  w.registry.ledgers.find(r => r.id === 'hook-runs').default_path = moved;
  w.append('hook-runs', hooks(3));
  w.ingest('hook-runs');
  fs.appendFileSync(moved, '{not json}\n');
  assert.throws(() => w.ingest('hook-runs'), /malformed JSONL/);
  assert.equal(w.cursor('hook-runs').complete, 0);
});

test('lineage: an interrupted adoption leaves no manifest and the next pass adopts', t => {
  const w = world(t);
  w.append('hook-runs', hooks(4));
  const manifest = w.paths['hook-runs'] + '.manifest.json';
  const rename = fs.renameSync;
  const mock = t.mock.method(fs, 'renameSync', (from, to) => {
    if (to === manifest) throw new Error('adoption interrupted');
    return rename(from, to);
  });
  syncBuiltinESMExports();
  try { assert.throws(() => w.ingest('hook-runs'), /adoption interrupted/); }
  finally { mock.mock.restore(); syncBuiltinESMExports(); }
  assert.equal(fs.existsSync(manifest), false);
  assert.equal(w.ingest('hook-runs').added, 4);
  assert.equal(fs.existsSync(manifest), true);
});

test('rewrite detection: in-place rewrites are caught by the audit and History is unchanged', async t => {
  const line = i => `{"v":1, "ts":"2026-12-01T01:00:00Z","event":"PreToolUse","exit":0,"elapsed":${1000000 + i},"pad":"${'x'.repeat(2000)}"}\n`;
  const cases = {
    'equal-length rewrite after byte 4096': file => {
      const at = fs.readFileSync(file).indexOf('1000005');
      assert.ok(at > 4096);
      rewrite(file, at, '9000005');
    },
    'byte-distinct, semantically equal JSON': file => {
      const bytes = fs.readFileSync(file);
      const at = bytes.indexOf('\n{"v":1, "ts"', 8192) + 1;
      const before = '{"v":1, "ts":', after = '{"v": 1,"ts":';
      assert.equal(bytes.subarray(at, at + before.length).toString(), before);
      rewrite(file, at, after);
      assert.deepEqual(JSON.parse(fs.readFileSync(file).subarray(at, bytes.indexOf(10, at))), JSON.parse(bytes.subarray(at, bytes.indexOf(10, at))));
    },
    'truncate and regrow past 4 KiB': file => {
      const size = fs.statSync(file).size;
      fs.truncateSync(file, 5000);
      writeRepeated(file, size / 1000, i => line(i + 500000));
      assert.ok(fs.statSync(file).size > size);
    },
  };
  for (const [name, damage] of Object.entries(cases)) {
    await t.test(name, t => {
      const w = world(t);
      const file = w.paths['hook-runs'];
      writeRepeated(file, 3000, line);
      assert.ok(fs.statSync(file).size > 4 * MiB, 'two segments, so only the audit can see the first');
      w.ingest('hook-runs');
      assert.ok(w.query('SELECT count(*) AS n FROM jsonl_consumed_segments')[0].n >= 2);
      const before = w.history();
      damage(file);
      assert.throws(() => w.ingest('hook-runs'), /segment mismatch/);
      assert.deepEqual(w.history(), before);
      assert.equal(w.cursor('hook-runs').complete, 0);
      assert.throws(() => w.ingest('hook-runs'), /segment mismatch|conflicting occurrence|malformed JSONL/, 'a replay must not launder the rewrite');
      assert.deepEqual(w.history(), before);
    });
  }
  await t.test('line_sha256 values from a pre-S2 store are accepted', t => {
    const w = world(t);
    writeRepeated(w.paths['hook-runs'], 20, line);
    w.ingest('hook-runs');
    const before = w.history();
    w.exec('DELETE FROM jsonl_ledger_state; DELETE FROM jsonl_consumed_segments');
    assert.equal(w.ingest('hook-runs').added, 0);
    assert.deepEqual(w.history(), before);
    assert.equal(w.cursor('hook-runs').complete, 1);
  });
});

test('torn tail: a partial last line waits at the previous newline and is ingested once', t => {
  const w = world(t);
  const file = w.paths['hook-runs'];
  w.append('hook-runs', hooks(3));
  const end = fs.statSync(file).size;
  const next = JSON.stringify(hooks(1, 3)[0]);
  fs.appendFileSync(file, next.slice(0, 20));
  assert.throws(() => w.ingest('hook-runs'), /torn JSONL/);
  assert.equal(w.cursor('hook-runs').byte_offset, end);
  assert.equal(w.cursor('hook-runs').complete, 0);
  assert.equal(w.query('SELECT count(*) AS n FROM jsonl_occurrence_facts')[0].n, 3);
  fs.appendFileSync(file, next.slice(20) + '\n');
  assert.equal(w.ingest('hook-runs').added, 1);
  assert.equal(w.cursor('hook-runs').complete, 1);
  assert.equal(w.ingest('hook-runs').added, 0);
  assert.equal(w.query('SELECT count(*) AS n FROM jsonl_occurrence_facts')[0].n, 4);
});

test('torn tail: a malformed complete row refuses the ledger', t => {
  const w = world(t);
  w.append('hook-runs', hooks(3));
  w.ingest('hook-runs');
  const before = w.history();
  fs.appendFileSync(w.paths['hook-runs'], '{not json}\n' + jsonl(hooks(1, 4)));
  assert.throws(() => w.ingest('hook-runs'), /malformed JSONL/);
  assert.deepEqual(w.history(), before);
  assert.equal(w.cursor('hook-runs').complete, 0);
});

test('torn tail: a short read never advances the cursor past the last newline', t => {
  const w = world(t);
  w.append('hook-runs', hooks(6));
  const bytes = fs.readFileSync(w.paths['hook-runs']);
  const newline = bytes.lastIndexOf(10, bytes.length - 2) + 1;
  const stop = newline + 10;
  assert.throws(() => counted(t, () => w.ingest('hook-runs'), (real, fd, buffer, offset, length, position) =>
    (position >= stop ? 0 : real(fd, buffer, offset, Math.min(7, length, stop - position), position))), /torn JSONL/);
  assert.equal(w.cursor('hook-runs').byte_offset, newline);
  assert.equal(w.cursor('hook-runs').complete, 0);
  assert.equal(w.ingest('hook-runs').added, 1);
  assert.equal(w.query('SELECT count(*) AS n FROM jsonl_occurrence_facts')[0].n, 6);
});

/** Make a store look as S1 left it: no 004 state, leg facts without `row`, one fact under an older rollup key. */
function degrade(w) {
  w.exec(`DELETE FROM jsonl_ledger_state; DELETE FROM jsonl_consumed_segments;
    UPDATE jsonl_occurrence_facts SET data_json=json_remove(data_json,'$.row','$.truncated') WHERE ledger_id='eval-runs';
    UPDATE jsonl_occurrence_facts SET data_json=json_set(data_json,'$.status','old-status') WHERE ledger_id='eval-runs' AND ordinal=0;
    INSERT INTO eval_run_rollups SELECT json_extract(data_json,'$.eval'), json_extract(data_json,'$.confighash'), day, 'old-status', 1, ordinal, NULL, '{}'
      FROM jsonl_occurrence_facts WHERE ledger_id='eval-runs' AND ordinal=0`);
}
const legsWithoutRow = w => w.query("SELECT count(*) AS n FROM jsonl_occurrence_facts WHERE json_extract(data_json,'$.eval')='leg-trajectory' AND json_extract(data_json,'$.row') IS NULL")[0].n;

test('normalize backfill: an EOF-only v1 store re-normalizes archived and hot rows and recomputes old and new keys', t => {
  const rows = evals(25_000);
  const expected = reference(t, 'eval-runs', rows);
  const w = world(t);
  w.append('eval-runs', rows.slice(0, 12_000));
  w.ingest('eval-runs');
  w.compact('eval-runs', r => r.status === 'ok');
  w.append('eval-runs', rows.slice(12_000));
  w.ingest('eval-runs');
  degrade(w);
  assert.equal(w.cursor('eval-runs').complete, 1);
  assert.ok(legsWithoutRow(w) > 0);
  const seen = [];
  const result = w.ingest('eval-runs', { onPhase: at => {
    if (at === 'after-batch') seen.push([w.cursor('eval-runs').complete, readEvalTelemetry(w.env).available]);
  } });
  assert.equal(result.added, 0);
  assert.ok(seen.length >= 3, `batches ${seen.length}`);
  assert.deepEqual(seen.slice(0, -1), seen.slice(0, -1).map(() => [0, false]), 'complete=1 only at the end');
  assert.deepEqual(seen.at(-1), [1, true]);
  assert.equal(legsWithoutRow(w), 0);
  assert.deepEqual(w.content(), expected);
  assert.equal(w.state('eval-runs').normalize_version, ingester.NORMALIZE_VERSION);
  assert.equal(w.ingest('eval-runs').added, 0);
  assert.deepEqual(w.content(), expected);
});

test('normalize backfill: a killed backfill resumes from backfill_through_ordinal and is idempotent', t => {
  const w = world(t);
  w.append('eval-runs', evals(25_000));
  w.ingest('eval-runs');
  const expected = w.content();
  degrade(w);
  const run = spawnSync(process.execPath, ['--input-type=module', '-e', `
    import { ingestJsonl } from ${JSON.stringify(ingestUrl)};
    const [registry, env, cwd] = process.argv.slice(1);
    ingestJsonl(JSON.parse(env), { registry: JSON.parse(registry), cwd, ledgers: ['eval-runs'],
      onPhase: at => { if (at === 'after-batch') process.kill(process.pid, 'SIGKILL'); } });
  `, JSON.stringify(w.registry), JSON.stringify(w.env), w.root], { env: w.env, encoding: 'utf8' });
  assert.equal(run.signal, 'SIGKILL', run.stderr);
  assert.equal(w.state('eval-runs').backfill_through_ordinal, 9999);
  assert.equal(w.cursor('eval-runs').complete, 0);
  assert.equal(readEvalTelemetry(w.env).available, false);
  w.exec("UPDATE jsonl_occurrence_facts SET data_json=json_set(data_json,'$.marker',1) WHERE ordinal=4");
  w.ingest('eval-runs');
  assert.equal(w.query("SELECT json_extract(data_json,'$.marker') AS m FROM jsonl_occurrence_facts WHERE ordinal=4")[0].m, 1, 'ordinals at or below the mark are not redone');
  w.exec("UPDATE jsonl_occurrence_facts SET data_json=json_remove(data_json,'$.marker') WHERE ordinal=4");
  assert.equal(w.state('eval-runs').backfill_through_ordinal, null);
  assert.equal(w.cursor('eval-runs').complete, 1);
  assert.deepEqual(w.content(), expected);
});

test('normalize backfill: an immutable identity change refuses, and cursor loss recomputes identical rollups', t => {
  const w = world(t);
  for (const [id, rows] of [['usage-records', usage(30)], ['eval-runs', evals(30)], ['hook-runs', hooks(30)]]) {
    w.append(id, rows);
    w.ingest(id);
    w.compact(id, r => r.status === 'ok' || r.exit === 0 || r.kind === 'phase-cost');
    w.ingest(id);
  }
  const expected = w.content();
  w.exec('DELETE FROM jsonl_ingest_cursors; DELETE FROM jsonl_ledger_state; DELETE FROM jsonl_consumed_segments');
  for (const id of IDS) assert.equal(w.ingest(id).added, 0);
  assert.deepEqual(w.content(), expected);
  w.exec("DELETE FROM jsonl_ledger_state; UPDATE jsonl_occurrence_facts SET start_offset=start_offset+1 WHERE ledger_id='hook-runs' AND ordinal=2");
  const before = w.history();
  assert.throws(() => w.ingest('hook-runs'), /conflicting occurrence/);
  assert.deepEqual(w.history(), before);
});

test('bounded heap and indexes: 1 GiB and 2M tickets ingest under a 256 MiB heap', t => {
  const w = world(t);
  const file = w.paths['usage-records'];
  const pad = 'x'.repeat(460);
  const hot = '2026-12-01';
  writeRepeated(file, 2_000_000, i => {
    const day = i % 2 ? `2026-11-${String(1 + (i % 28)).padStart(2, '0')}` : hot;
    return `{"ticket":"HIMMEL-${i}","kind":"leg","day":"${day}","usd":1,"tokens":2,"pad":"${pad}"}\n`;
  });
  w.append('usage-records', usage(2000).filter(r => r.kind === 'phase-cost'));
  assert.ok(fs.statSync(file).size >= 1024 * MiB, `fixture is ${fs.statSync(file).size} bytes`);
  const before = fs.statSync(w.env.TMPDIR, { bigint: true }).mtimeNs;
  const run = spawnSync(process.execPath, ['--max-old-space-size=256', '--input-type=module', '-e', `
    import { ingestJsonl } from ${JSON.stringify(ingestUrl)};
    const [registry, env, cwd] = process.argv.slice(1);
    console.log(JSON.stringify(ingestJsonl(JSON.parse(env), { registry: JSON.parse(registry), cwd, ledgers: ['usage-records'] })));
  `, JSON.stringify(w.registry), JSON.stringify(w.env), w.root], { env: w.env, encoding: 'utf8' });
  assert.equal(run.status, 0, run.stderr.slice(-2000));
  assert.equal(JSON.parse(run.stdout).ledgers['usage-records'].total, 2_001_000);
  assert.equal(w.query('SELECT count(*) AS n FROM usage_ticket_rollups')[0].n, 2_000_000);
  assert.equal(w.query('SELECT count(*) AS n FROM jsonl_occurrence_facts WHERE ledger_id=? AND day=?', 'usage-records', hot)[0].n >= 1_000_000, true);
  assert.deepEqual(fs.readdirSync(w.env.TMPDIR), []);
  assert.equal(fs.statSync(w.env.TMPDIR, { bigint: true }).mtimeNs, before, 'nothing was created under TMPDIR, not even an unlinked sort file');

  const plan = (sql, ...args) => w.query('EXPLAIN QUERY PLAN ' + sql, ...args).map(r => r.detail).join(' | ');
  for (const sql of [ingester.ROLLUP_SQL.phaseDay, ingester.ROLLUP_SQL.evalDay, ingester.ROLLUP_SQL.hookDay]) {
    assert.match(plan(sql, 'usage-records', hot), /jsonl_facts_ledger_day_idx \(ledger_id=\? AND day=\?\)/);
  }
  assert.match(plan(ingester.ROLLUP_SQL.ticket, 'usage-records', 'one-ticket'), /jsonl_facts_ticket_idx \(ledger_id=\? AND <expr>=\?\)/);
});

test('bounded heap: a 65 MiB line refuses with oversized-record and the cursor stops before it', t => {
  const w = world(t);
  w.append('hook-runs', hooks(3));
  const end = fs.statSync(w.paths['hook-runs']).size;
  fs.appendFileSync(w.paths['hook-runs'], jsonl(hooks(1, 3, 65 * MiB)));
  assert.throws(() => w.ingest('hook-runs'), /oversized-record/);
  assert.ok((w.cursor('hook-runs')?.byte_offset ?? 0) <= end);
});

test('v4 rollback: daily money sums are bit-identical to the S1 accumulation', t => {
  const w = world(t);
  const phase = (session, usd) => ({ kind: 'phase-cost', day: '2026-12-01', session, parent: null, lane: 'impl', class: 'leg', model: 'm', phase: 'p',
    phase_rule: 'r', calls: 1, in: 1, out: 1, cache_read: 0, cc_5m: 0, cc_1h: 0, usd, mark: 'counted' });
  w.append('usage-records', [phase('a', 0.1), phase('b', 0.2), phase('c', 0.3)]);
  w.ingest('usage-records');
  assert.equal(w.query('SELECT usd FROM usage_daily_rollups')[0].usd, 0.1 + 0.2 + 0.3);
});

/** The rollback target: today's tree minus this slice's schema, with S1's ingester from its merge commit. */
function previous(root, env) {
  const base = join(root, 'base');
  fs.mkdirSync(base);
  const run = (program, args, cwd = repo) => {
    const result = spawnSync(program, args, { cwd, env, encoding: 'utf8', maxBuffer: 32 * MiB });
    assert.equal(result.status, 0, result.stderr || result.error?.message);
    return result.stdout;
  };
  const tar = join(root, 'base.tar');
  run('git', ['archive', '--output', tar, '829d730e7c', 'scripts']);
  run('tar', ['-xf', tar, '-C', base]);
  fs.writeFileSync(join(base, 'scripts', 'telemetry', 'ingest-jsonl.mjs'), run('git', ['show', '42dd2aef16:scripts/telemetry/ingest-jsonl.mjs']));
  return join(base, 'scripts', 'telemetry');
}

for (const fromV1 of [false, true]) {
  test(`v4 rollback: downgrade --to 3, then S1's ingester ingests and reads (${fromV1 ? 'upgraded' : 'fresh'} store)`, t => {
    const w = world(t);
    if (fromV1) {
      fs.mkdirSync(dirname(w.db), { mode: 0o700 });
      const legacy = new DatabaseSync(w.db);
      legacy.exec(SCHEMA_CATALOG[0].up);
      legacy.close();
      fs.chmodSync(w.db, 0o600);
    }
    for (const [id, rows] of [['usage-records', usage(400)], ['eval-runs', evals(20)], ['hook-runs', hooks(20)]]) {
      w.append(id, rows);
      w.ingest(id);
    }
    const before = w.history();
    const down = spawnSync(process.execPath, [cli, 'downgrade', '--maintenance', '--to', '3'], { env: w.env, encoding: 'utf8' });
    assert.equal(down.status, 0, down.stderr);
    assert.deepEqual([JSON.parse(down.stdout).from, JSON.parse(down.stdout).to], [4, 3]);
    assert.deepEqual(w.history(), before);
    const old = previous(w.root, w.env);
    const script = `
      import { ingestJsonl } from ${JSON.stringify(join(old, 'ingest-jsonl.mjs'))};
      import { readJsonlTelemetryRollups } from ${JSON.stringify(join(old, 'read.mjs'))};
      const [registry, env, cwd] = process.argv.slice(1).map((v, i) => (i < 2 ? JSON.parse(v) : v));
      const result = ingestJsonl(env, { registry, cwd });
      console.log(JSON.stringify({ result, available: readJsonlTelemetryRollups(env).available }));`;
    const run = spawnSync(process.execPath, ['--input-type=module', '-e', script, JSON.stringify(w.registry), JSON.stringify(w.env), w.root], { env: w.env, encoding: 'utf8' });
    assert.equal(run.status, 0, run.stderr);
    const out = JSON.parse(run.stdout);
    assert.equal(out.available, true);
    assert.deepEqual(Object.values(out.result.ledgers).map(l => l.added), [0, 0, 0]);
    assert.deepEqual(w.history(), before);
    assert.equal(w.query('PRAGMA user_version')[0].user_version, 3);
  });
}
