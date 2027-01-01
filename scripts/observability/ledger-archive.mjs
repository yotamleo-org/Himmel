// Crash-safe, lossless JSONL generations. Domain retention and fence adoption
// are deliberately separate: a registry row is not a deployment readiness proof.
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, constants, existsSync, fchmodSync, fchownSync, fstatSync, fsyncSync, linkSync, lstatSync,
  mkdirSync, openSync, readFileSync, readSync, readdirSync,
  realpathSync, renameSync, rmSync, statSync, statfsSync, unlinkSync, writeFileSync,
} from 'node:fs';
import { homedir, userInfo } from 'node:os';
import { basename, dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { collectionLock, findBin } from '../where-are-we/lib/runtime.mjs';
import { releaseUsageStoreLock, takeUsageStoreLock } from '../usage/store-lock.mjs';

import { DatabaseSync } from 'node:sqlite';
import { Worker, workerData } from 'node:worker_threads';
import { pipeline } from 'node:stream/promises';
import * as usage from './retention/usage-records.mjs';
import * as evals from './retention/eval-runs.mjs';

const REPO = fileURLToPath(new URL('../../', import.meta.url));
const ROTATIONS = new Set([
  'fold-compact-zst', 'key-latest-plus-window-zst', 'baseline-preserving-zst',
  'active-branch-closure-zst', 'incident-window-zst', 'audit-preserving-zst',
]);
const digest = bytes => createHash('sha256').update(bytes).digest('hex');
const json = value => JSON.stringify(value);
const equal = (a, b) => json(a) === json(b);
const assert = (condition, message) => {
  if (!condition) throw new Error(message);
};

function refuseAuthority(id, path, row) {
  assert(id !== 'ticket-status-events' && !row?.authoritative &&
    basename(path || '').toLowerCase() !== 'status-events.jsonl', 'authoritative status-events.jsonl cannot be compacted');
}

function canonicalFile(path) {
  const canonical = realpathSync(path);
  const st = lstatSync(canonical);
  assert(st.isFile() && st.nlink === 1, 'ledger must be a regular file without hard links');
  return canonical;
}

/** Resolve directory-valued writer overrides and file-valued overrides to an absolute ledger path. */
export function registryPath(row, env = process.env, cwd = process.cwd()) {
  const override = row.override_env && env[row.override_env];
  if (override) {
    return ['HIMMEL_USAGE_STORE', 'WHERE_ARE_WE_STATE_DIR', 'TICKET_STATUS_STATE_DIR'].includes(row.override_env)
      ? resolve(override, basename(row.default_path)) : resolve(override);
  }
  const path = row.default_path;
  assert(typeof path === 'string' && path.length, 'registry default path missing');
  if (path.startsWith('~/')) return resolve(env.HOME || homedir(), path.slice(2));
  if (path.startsWith('<repo>/')) {
    const root = execFileSync('git', ['-C', cwd, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
    return resolve(root, path.slice(7));
  }
  if (path.startsWith('<git-common-dir>/')) {
    const common = execFileSync('git', ['-C', cwd, 'rev-parse', '--path-format=absolute', '--git-common-dir'], { encoding: 'utf8' }).trim();
    return resolve(common, path.slice(17));
  }
  assert(path.startsWith('/'), 'registry path must be absolute or a known path template');
  return resolve(path);
}

function knownWriter(writer) {
  if (typeof writer !== 'string' || isAbsolute(writer)) return false;
  const target = resolve(REPO, writer);
  if (relative(REPO, target).startsWith('..')) return false;
  try { return lstatSync(target).isFile(); } catch { return false; }
}

export function registeredLedger(options) {
  const { registry, id, writer, path, env, cwd } = options;
  refuseAuthority(id, path);
  const matches = registry?.ledgers?.filter(row => row.id === id) ?? [];
  assert(matches.length === 1, 'unregistered or ambiguous ledger id');
  const [row] = matches;
  refuseAuthority(id, row.default_path, row);
  const configured = registryPath(row, env, cwd);
  refuseAuthority(id, configured);
  assert(row.format === 'jsonl' && writer === row.writer && knownWriter(row.writer),
    'unknown ledger writer or format');
  assert(Array.isArray(row.additional_writers ?? []) && (row.additional_writers ?? []).every(knownWriter),
    'unknown additional ledger writer');
  assert(ROTATIONS.has(row.rotation), 'rotation is none, descriptive, or unknown');
  for (const source of [row, options]) {
    if (Object.hasOwn(source, 'rotation_policy')) {
      assert(source.rotation_policy === row.rotation, 'unknown or conflicting rotation_policy');
    }
  }
  if (options.alternateRegistry) {
    assert(!inside(join(userInfo().homedir, '.himmel'), configured), 'alternate registry cannot target live paths');
  }
  const canonical = canonicalFile(configured);
  if (options.alternateRegistry) {
    assert(!inside(join(userInfo().homedir, '.himmel'), canonical), 'alternate registry cannot target live paths');
    if (options.maintenanceWrite) scratchOnly(canonical, env ?? process.env);
  }
  refuseAuthority(id, canonical);
  if (path !== undefined) {
    refuseAuthority(id, path);
    assert(resolve(path) === resolve(configured), 'unregistered ledger path');
  }
  return { row, path: canonical };
}

const policies = new Map([['usage-records', usage], ['eval-runs', evals]]);
const defaultRegistry = JSON.parse(readFileSync(new URL('./ledgers.json', import.meta.url), 'utf8'));
const MAX = 64 * 1024 ** 2;
const manifestPath = path => path + '.manifest.json';
const journalPath = path => path + '.journal.json';
const archivePath = (path, gen) => path + '.' + gen + '.jsonl.zst';
const stagedHot = (path, gen) => path + '.' + gen + '.hot.tmp';
const nextPath = (path, gen) => path + '.manifest.' + gen + '.next.json';
const noop = () => {};
const inside = (root, path) => path.startsWith(root + '/');

function scratchOnly(path, env) {
  const root = env.HIMMEL_TMP_ROOT || env.TMPDIR;
  assert(root && isAbsolute(root) && resolve(root) === realpathSync(root) && inside(root, path) &&
    env.HOME && isAbsolute(env.HOME) && inside(root, resolve(env.HOME)) && realpathSync(env.HOME) === resolve(env.HOME) &&
    !inside(join(userInfo().homedir, '.himmel'), path), 'fixture requires canonical scratch HOME and ledger');
}

function publicationPolicy(options, row, path) {
  assert(row.rotation_active === true, 'rotation_active required');
  assert(!Object.hasOwn(options, 'keep'), 'keep removed; use a registered policy');
  const original = defaultRegistry.ledgers.find(r => r.id === row.id);
  const fixture = !equal(original, row);
  if (fixture) scratchOnly(path, options.env ?? process.env);
  const policy = policies.get(row.id);
  if (policy) assert(row.rotation === policy.rotation, 'policy rotation mismatch');
  if (options.policyOverride !== undefined) {
    assert(fixture && typeof options.policyOverride === 'function', 'scratch policyOverride required');
    return null;
  }
  assert(policy, 'no retention policy for ' + row.id);
  return policy;
}

function checkCommit(path, id) {
  if (id !== 'usage-records') return;
  for (const leaf of ['.commit', '.commit.new']) {
    assert(!lstatSync(join(dirname(path), leaf), { throwIfNoEntry: false }), 'usage commit journal pending; operation refused');
  }
}

function startTime(pid) {
  const ps = spawnSync('ps', ['-p', String(pid), '-o', 'lstart='], { encoding: 'utf8', env: { ...process.env, LC_ALL: 'C' } });
  assert(ps.status === 0 && ps.stdout.trim(), 'cannot verify lock owner start time');
  return ps.stdout.trim();
}

function acquireFence(path, usageStore, phase = noop, deadline) {
  const dir = join(dirname(path), '.lock'), owner = join(dir, 'owner.json');
  let ownerBytes, releasePid;
  if (usageStore) {
    checkCommit(path, 'usage-records');
    ownerBytes = json({ pid: process.pid, start_time: startTime(process.pid), op: 'ledger-archive',
      started_at: new Date().toISOString() });
    releasePid = takeUsageStoreLock(dir, 'ledger lock busy');
  }
  const releaseStore = () => {
    if (!releasePid) return;
    const release = releasePid;
    releasePid = null;
    try { rmSync(owner, { force: true }); }
    finally { release(); }
  };
  let lock;
  try {
    if (usageStore) {
      writeFileSync(owner, ownerBytes, { flag: 'wx', mode: 0o600 });
      phase('lock-usage');
      checkCommit(path, 'usage-records');
    }
    lock = collectionLock(path, deadline, { busy: 'ledger lock busy' });
    phase('lock-collect');
    return { release() { try { lock.release(); } finally { releaseStore(); } } };
  } catch (e) { lock?.release(); releaseStore(); throw e; }
}

function locked(path, options, fn, deadline) {
  const fence = acquireFence(path, options.id === 'usage-records', options.onPhase, deadline);
  try { return fn(); } finally { fence.release(); }
}
function assertCompleteTail(path) {
  const fd = openSync(path, 'r');
  try {
    const { size } = fstatSync(fd);
    if (size === 0) return;
    const last = Buffer.alloc(1);
    assert(readSync(fd, last, 0, 1, size - 1) === 1 && last[0] === 10,
      'torn or incomplete JSONL tail; append refused');
  } finally { closeSync(fd); }
}

/**
 * Acquire a writer fence. Every participant must use the same lock backend.
 * Open the hot file only after acquisition: registered recovery may replace its inode.
 * A prepared journal must be recovered before append; without one, acquisition
 * does not scan history. Raw lock-only callers refuse a prepared journal.
 * Directory locks fail closed on owner death; never remove a stale lock
 * without externally verified producer quiescence.
 */
export function ledgerLock(path, options = {}) {
  refuseAuthority(options.id, path);
  if (!options.registry) {
    assert(options.id !== 'hook-runs' && basename(path || '').toLowerCase() !== 'hook-runs.jsonl',
      'hook-runs uses daily-rename-gz; ledger-archive refuses it');
  }
  const registered = options.registry ? registeredLedger({ ...options, path }) : null;
  const canonical = registered?.path ?? canonicalFile(path);
  refuseAuthority(options.id, canonical);
  const lock = acquireFence(canonical, registered?.row.id === 'usage-records' || options.usageStore);
  try {
    if (existsSync(journalPath(canonical))) {
      assert(registered, 'prepared journal requires registered recovery before append');
      recover(canonical);
      cleanupStaging(canonical);
    }
    assertCompleteTail(canonical);
    return lock;
  } catch (error) {
    lock.release();
    throw error;
  }
}

function generationId(number) {
  return 'g' + String(number).padStart(8, '0') + '-' + randomUUID();
}

function validGeneration(value, number) {
  return typeof value === 'string' && new RegExp('^g' + String(number).padStart(8, '0') + '-[0-9a-f-]{36}$').test(value);
}

function remaining(deadline) {
  if (!deadline) return undefined;
  const ms = deadline - Date.now();
  if (ms <= 0) throw Object.assign(new Error('phase B deadline expired'), { code: 'DEADLINE' });
  return ms;
}

function step(phase, name, fn, deadline) {
  phase('before-' + name);
  remaining(deadline);
  fn();
  phase('after-' + name);
}

function syncDir(path, phase = noop, label = 'metadata', deadline) {
  const fd = openSync(dirname(path), 'r');
  try { step(phase, 'fsync-dir-' + label, () => fsyncSync(fd), deadline); } finally { closeSync(fd); }
}

const encode = body => json({ ...body, integrity: digest(json(body)) }) + '\n';

function stageMetadata(path, body, phase, label, deadline) {
  const fd = openSync(path, 'wx', 0o600);
  try {
    writeFileSync(fd, encode(body));
    step(phase, 'fsync-' + label, () => fsyncSync(fd), deadline);
  } finally { closeSync(fd); }
}

function writeMetadata(path, body, phase = noop, label = 'metadata', deadline, renamed = noop) {
  const stage = path + '.tmp-' + randomUUID();
  try {
    stageMetadata(stage, body, phase, label, deadline);
    step(phase, 'rename-' + label, () => { renameSync(stage, path); renamed(); }, deadline);
    syncDir(path, phase, label);
  } finally { rmSync(stage, { force: true }); }
}

function readMetadata(path) {
  const { integrity, ...body } = JSON.parse(readFileSync(path, 'utf8'));
  assert(integrity === digest(json(body)), 'manifest/journal integrity or mapping mismatch: ' + path);
  return body;
}

function* chunks(fd, end, start = 0, deadline) {
  while (start < end) {
    remaining(deadline);
    const buf = Buffer.allocUnsafe(Math.min(1024 ** 2, end - start));
    const n = readSync(fd, buf, 0, buf.length, start);
    assert(n > 0, 'ledger prefix truncated');
    yield buf.subarray(0, n);
    start += n;
  }
}

function hashFd(fd, size = fstatSync(fd).size, deadline) {
  const hash = createHash('sha256');
  for (const chunk of chunks(fd, size, 0, deadline)) hash.update(chunk);
  return hash.digest('hex');
}

function opened(path, fn) {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try { return fn(fd); } finally { closeSync(fd); }
}

const hashFile = (path, deadline) => opened(path, fd => hashFd(fd, undefined, deadline));
function* lines(source, path, offset = 0, lineNo = 0) {
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let parts = [], size = 0;
  for (const chunk of source) {
    let start = 0;
    while (start < chunk.length) {
      const end = chunk.indexOf(10, start);
      const part = chunk.subarray(start, end < 0 ? chunk.length : end + 1);
      size += part.length;
      assert(size <= MAX, 'oversized-record');
      if (end < 0) { parts.push(part); break; }
      const raw = parts.length ? Buffer.concat([...parts, part], size) : part;
      parts = []; size = 0; lineNo++;
      let record;
      try { record = JSON.parse(decoder.decode(raw)); }
      catch { throw new Error('malformed JSONL at ' + path + ':' + lineNo); }
      assert(record && typeof record === 'object' && !Array.isArray(record), 'malformed JSONL record at ' + path + ':' + lineNo);
      yield { raw, record, offset, lineNo };
      offset += raw.length;
      start = end + 1;
    }
  }
  assert(!size, 'torn JSONL line at ' + path);
}

async function pump({ fd, start, end, output, control, data, deadline }) {
  Atomics.store(control, 2, 1);
  Atomics.notify(control, 2);
  const signal = value => { Atomics.store(control, 0, value); Atomics.notify(control, 0); };
  let child;
  try {
    for (const arg of output === undefined ? ['-t', '-dc'] : ['-c']) {
      child = spawn('zstd', [arg], { stdio: ['pipe', output ?? 'pipe', 'ignore'] });
      const done = new Promise((resolve, reject) => {
        child.on('error', reject);
        child.on('close', code => code === 0 ? resolve() : reject(new Error('zstd failed')));
      });
      const input = chunks(fd, end, start);
      const feed = pipeline(input, child.stdin);
      const drain = async () => {
        if (!child.stdout) return;
        for await (const chunk of child.stdout) {
          if (arg === '-t') continue;
          for (let i = 0; i < chunk.length; i += data.length) {
            const bytes = chunk.subarray(i, i + data.length);
            data.set(bytes);
            signal(bytes.length);
            if (Atomics.load(control, 1)) throw new Error('cancelled');
            while (Atomics.load(control, 0) === bytes.length && !Atomics.load(control, 1)) {
              Atomics.wait(control, 0, bytes.length);
            }
            if (Atomics.load(control, 1)) throw new Error('cancelled');
          }
        }
      };
      if (deadline) child.once('spawn', () => {
        const timer = setTimeout(() => child.kill('SIGKILL'), Math.max(0, deadline - Date.now()));
        child.once('close', () => clearTimeout(timer));
      });
      await Promise.all([done, feed, drain()]);
    }
    signal(-1);
  } catch {
    child?.kill('SIGKILL');
    signal(-2);
  }
}

if (workerData?.ledgerZstd) await pump(workerData);

function* zstd(fd, { start = 0, end = fstatSync(fd).size, output, deadline } = {}) {
  remaining(deadline);
  const control = new Int32Array(new SharedArrayBuffer(12));
  const data = new Uint8Array(new SharedArrayBuffer(128 * 1024));
  const worker = new Worker(new URL(import.meta.url), {
    execArgv: [], workerData: { ledgerZstd: true, fd, start, end, output, control, data, deadline },
  });
  try {
    if (Atomics.wait(control, 2, 0, remaining(deadline) ?? 10000) === 'timed-out') {
      worker.terminate();
      remaining(deadline);
      throw new Error('zstd worker startup timed out');
    }
    for (;;) {
      while (Atomics.load(control, 0) === 0) Atomics.wait(control, 0, 0, remaining(deadline));
      remaining(deadline);
      const size = Atomics.load(control, 0);
      if (size === -1) return;
      assert(size > 0, 'zstd stream failed');
      yield Buffer.from(data.subarray(0, size));
      Atomics.store(control, 0, 0);
      Atomics.notify(control, 0);
    }
  } finally {
    Atomics.store(control, 1, 1);
    const pending = Atomics.load(control, 0);
    if (pending > 0) {
      Atomics.compareExchange(control, 0, pending, 0);
      Atomics.notify(control, 0);
    }
    Atomics.wait(control, 0, 0, 1000);
    worker.unref();
  }
}

function compress(fd, path, start, end, phase = noop, deadline) {
  const output = openSync(path, 'wx', 0o600);
  try {
    for (const _ of zstd(fd, { start, end, output, deadline })) { }
    step(phase, 'fsync-archive', () => fsyncSync(output), deadline);
  } finally { closeSync(output); }
}

function* decode(fd, sha256, path, rawHash) {
  assert(hashFd(fd) === sha256, 'archive or sidecar SHA-256 mismatch: ' + path);
  const hash = createHash('sha256');
  for (const chunk of zstd(fd)) {
    hash.update(chunk);
    yield chunk;
  }
  if (rawHash) assert(hash.digest('hex') === rawHash, 'archive decompressed hash mismatch');
}

function generationZero(fd, pure) {
  const { dev, ino } = fstatSync(fd);
  return { v: 2, ledger_uuid: pure ? null : randomUUID(), generation: 0, generation_id: generationId(0),
    next_ordinal: 0, hot: { dev, ino, bytes: 0, sha256: digest(''), kept: [], count: 0 }, archives: [] };
}

function loadManifest(path, fd, pure = false) {
  if (existsSync(manifestPath(path))) {
    const m = readMetadata(manifestPath(path));
    assert(typeof m.ledger_uuid === 'string' && m.ledger_uuid, 'missing ledger identity');
    return m;
  }
  assert(!readdirSync(dirname(path)).some(n => n.startsWith(basename(path) + '.') && n.endsWith('.jsonl.zst')),
    'archive history exists without manifest');
  return generationZero(fd, pure);
}

function checkManifest(path, m) {
  assert([1, 2].includes(m.v) && Number.isSafeInteger(m.generation) && m.generation >= 0 &&
    m.archives.length === m.generation && validGeneration(m.generation_id, m.generation), 'invalid manifest generation');
  let previous, ordinal = 0, inherited = 0;
  for (const [i, a] of m.archives.entries()) {
    assert(validGeneration(a.origin_generation, i) && validGeneration(a.generation_id, i + 1) &&
      (!previous || previous === a.origin_generation) && a.archive_path === archivePath(path, a.generation_id),
    'wrong archive generation or path');
    if (m.v === 2) {
      assert(a.inherited_count === inherited && a.first_new_ordinal === ordinal &&
        a.new_count === a.archived_count - inherited && a.new_count >= 0, 'archive mapping count mismatch');
      for (const [name, list] of [['map', a.map], ['keep', a.kept]]) {
        assert(Array.isArray(list) || list?.path === path + '.' + a.generation_id + '.' + name + '.zst', 'invalid mapping path');
      }
    }
    ordinal += a.archived_count - inherited;
    inherited = a.kept_count;
    previous = a.generation_id;
  }
  assert(!previous || previous === m.generation_id, 'wrong hot generation');
  if (m.v === 2) {
    assert(equal(m.hot.kept, m.archives.at(-1)?.kept ?? []) && m.hot.count >= inherited &&
      m.next_ordinal === ordinal + m.hot.count - inherited, 'invalid hot mapping');
  }
  return { ordinal, inherited };
}

function capture(path, { pure = false, adopt = false, legacy, hotFile = path } = {}) {
  const fds = new Map();
  function open(file) {
    if (!fds.has(file)) {
      const fd = openSync(file, constants.O_RDONLY | constants.O_NOFOLLOW);
      fds.set(file, fd);
      assert(fstatSync(fd).isFile(), 'archive or sidecar is not a regular file');
    }
    return fds.get(file);
  }
  function close() { for (const fd of fds.values()) closeSync(fd); fds.clear(); }
  try {
    assert(legacy || !existsSync(journalPath(path)), 'prepared journal, retry');
    const fd = open(hotFile);
    const adopted = existsSync(manifestPath(path));
    const manifest = legacy ?? loadManifest(path, fd, pure);
    const state = checkManifest(path, manifest);
    const { dev, ino, size } = fstatSync(fd);
    assert(dev === manifest.hot.dev && ino === manifest.hot.ino && size >= manifest.hot.bytes, 'hot generation or prefix hash mismatch');
    for (const a of manifest.archives) {
      open(a.archive_path);
      for (const list of [a.map, a.kept]) if (list?.path) open(list.path);
    }
    if (adopt && !existsSync(manifestPath(path))) writeMetadata(manifestPath(path), manifest);
    const snap = { manifest, adopted, path, fds, hot: { fd, dev, ino, size }, ...state, close,
      entries: () => logicalEntries(snap),
      archiveLines: a => archiveLines(snap, a),
      hotLines: (start = 0) => lines(chunks(fd, size, start), path, start) };
    return snap;
  } catch (e) { close(); throw e; }
}

/** Capture under the ledger fences. Caller holds any outer ingest.lock and must close the snapshot. */
export function snapshotLedger(options, { pure = false } = {}) {
  const { path } = registeredLedger(options);
  checkCommit(path, options.id);
  if (pure && !existsSync(path + '.collect.lock')) {
    assert(findBin(['flock', 'perl', 'python3']), 'collector lock unavailable');
    if (options.id === 'usage-records') assert(!existsSync(join(dirname(path), '.lock')), 'ledger lock busy');
    const snap = capture(path, { pure });
    if (!existsSync(path + '.collect.lock') && (options.id !== 'usage-records' || !existsSync(join(dirname(path), '.lock')))) return snap;
    snap.close();
  }
  return locked(path, options, () => capture(path, { pure, adopt: !pure }));
}

function* archiveLines(snap, a) {
  const fd = snap.fds.get(a.archive_path);
  yield* lines(decode(fd, a.archive_sha256, a.archive_path, a.raw_sha256), a.archive_path);
}

function* runs(snap, list) {
  if (Array.isArray(list)) yield* list;
  else for (const line of lines(decode(snap.fds.get(list.path), list.sha256, list.path), list.path)) yield line.record;
}

function* expand(snap, list) {
  for (const run of runs(snap, list)) {
    assert(Number.isSafeInteger(run.count) && run.count > 0, 'invalid mapping run');
    for (let i = 0; i < run.count; i++) yield { run, i, ordinal: run.first_ordinal + i };
  }
}

function* mapped(snap, source, prior, generation, first, inherited) {
  const retained = expand(snap, prior);
  let offset = 0, hash, index = 0;
  try {
    for (const line of source) {
      let item;
      if (index < inherited) {
        const entry = retained.next().value;
        assert(entry, 'missing inherited mapping');
        const { run, i, ordinal } = entry;
        if (!i) { offset = run.first_origin_offset; hash = createHash('sha256'); }
        item = { generationId: run.origin_generation, ordinal, offset, lineNo: run.first_line + i };
        offset += line.raw.length;
        hash.update(line.raw);
        if (i + 1 === run.count) assert(offset === run.first_origin_offset + run.bytes && hash.digest('hex') === run.sha256,
          'retained row hash or mapping mismatch');
      } else {
        item = { generationId: generation, ordinal: first + index - inherited, offset: line.offset, lineNo: line.lineNo };
      }
      yield { ...line, item, index: index++ };
    }
    assert(index >= inherited && retained.next().done, 'missing hot mapping');
  } finally { retained.return(); }
}

function* checkedArchive(snap, a, prior) {
  const map = runs(snap, a.map), kept = runs(snap, a.kept);
  let run, remainingRows = 0, bytes = 0, rawBytes = 0, count = 0, keptCount = 0, hash, keptBytes;
  try {
    let k = kept.next().value;
    for (const line of mapped(snap, archiveLines(snap, a), prior, a.origin_generation, a.first_new_ordinal, a.inherited_count)) {
      const { item, index, raw } = line;
      if (!remainingRows) {
        run = map.next().value;
        assert(run && run.first_origin_offset === item.offset && run.first_ordinal === item.ordinal &&
          run.origin_generation === item.generationId && run.first_line === item.lineNo, 'archive mapping mismatch');
        remainingRows = run.count;
        bytes = 0;
      }
      rawBytes += raw.length;
      bytes += raw.length;
      if (!--remainingRows) assert(bytes === run.bytes, 'archive mapping length mismatch');
      const retained = k && index >= k.start;
      if (retained) {
        if (index === k.start) {
          assert(k.first_ordinal === item.ordinal && k.first_origin_offset === item.offset &&
            k.origin_generation === item.generationId && k.first_line === item.lineNo, 'kept mapping mismatch');
          hash = createHash('sha256'); keptBytes = 0;
        }
        hash.update(raw); keptBytes += raw.length; keptCount++;
        if (index + 1 === k.start + k.count) {
          assert(keptBytes === k.bytes && hash.digest('hex') === k.sha256, 'kept mapping hash mismatch');
          k = kept.next().value;
        }
      }
      count++;
      yield { ...line, retained };
    }
    assert(!remainingRows && map.next().done && !k && rawBytes === a.raw_bytes && count === a.archived_count && keptCount === a.kept_count,
      'archive mapping count mismatch');
  } finally { map.return(); kept.return(); }
}

function runWriter(path, kind, files) {
  const inline = [];
  let run, hash, fd, buffer = '', raw;
  function flush() {
    if (!run) return;
    if (hash) run.sha256 = hash.digest('hex');
    if (!files || (fd === undefined && inline.length < 512)) inline.push(run);
    else {
      if (fd === undefined) {
        raw = path + '.raw.tmp';
        fd = openSync(raw, 'wx', 0o600);
        buffer = inline.map(r => json(r) + '\n').join('');
      }
      buffer += json(run) + '\n';
      if (buffer.length >= 65536) { writeFileSync(fd, buffer); buffer = ''; }
    }
    run = undefined;
  }
  return {
    add({ raw, item, index }) {
      if (!run || run.origin_generation !== item.generationId || run.first_ordinal + run.count !== item.ordinal ||
          run.first_origin_offset + run.bytes !== item.offset || (kind === 'keep' && run.start + run.count !== index)) {
        flush();
        run = { origin_generation: item.generationId, first_origin_offset: item.offset, first_ordinal: item.ordinal,
          first_line: item.lineNo, count: 0, bytes: 0 };
        if (kind === 'keep') { run.start = index; hash = createHash('sha256'); }
      }
      run.bytes += raw.length;
      run.count++;
      hash?.update(raw);
    },
    finish() {
      flush();
      if (fd === undefined) return inline;
      writeFileSync(fd, buffer);
      closeSync(fd); fd = undefined;
      const temp = path + '.tmp';
      opened(raw, input => compress(input, temp, 0, fstatSync(input).size));
      verifyFrame(temp, hashFile(raw));
      unlinkSync(raw);
      const ref = { path, sha256: hashFile(temp) };
      files.push(ref);
      return ref;
    },
    close() { if (fd !== undefined) closeSync(fd); if (raw) rmSync(raw, { force: true }); },
  };
}

function builders(path, gen, files) {
  const map = runWriter(path + '.' + gen + '.map.zst', 'map', files);
  const kept = runWriter(path + '.' + gen + '.keep.zst', 'keep', files);
  return { map, kept, close() { map.close(); kept.close(); } };
}

function legacyFields({ generation_id, origin_generation, archive_path, archive_sha256, raw_sha256, archived_count, kept_count }) {
  return { generation_id, origin_generation, archive_path, archive_sha256, raw_sha256, archived_count, kept_count };
}

function upgrade(snap) {
  const m = snap.manifest;
  if (m.v === 2) return;
  let inherited = 0, ordinal = 0, prior = [];
  const archives = [];
  for (const a of m.archives) {
    const b = builders(snap.path, a.generation_id);
    const keep = new Set(a.kept_ordinals);
    let bytes = 0, count = 0;
    for (const line of mapped(snap, archiveLines(snap, a), prior, a.origin_generation, ordinal, inherited)) {
      assert(equal(a.mapping[count++], { ...line.item, sha256: digest(line.raw) }), 'legacy archive mapping mismatch');
      b.map.add(line);
      if (keep.delete(line.item.ordinal)) b.kept.add(line);
      bytes += line.raw.length;
    }
    assert(!keep.size && a.mapping.length === count && count === a.archived_count &&
      a.kept_count === a.kept_ordinals.length, 'legacy archive count mismatch');
    prior = b.kept.finish();
    const fields = legacyFields(a);
    archives.push({ ...fields, raw_bytes: bytes, inherited_count: inherited, first_new_ordinal: ordinal,
      new_count: count - inherited, map: b.map.finish(), kept: prior });
    ordinal += count - inherited;
    inherited = a.kept_count;
  }
  const { mapping, ...hot } = m.hot;
  let count = 0;
  for (const line of mapped(snap, lines(chunks(snap.hot.fd, hot.bytes), snap.path), prior, m.generation_id, ordinal, inherited)) {
    assert(equal(mapping[count++], { ...line.item, sha256: digest(line.raw) }), 'legacy hot mapping mismatch');
  }
  assert(mapping.length === count, 'legacy hot count mismatch');
  snap.manifest = { ...m, v: 2, archives, hot: { ...hot, kept: prior, count }, next_ordinal: ordinal + count - inherited };
}

function* hotRows(snap) {
  const m = snap.manifest;
  assert(hashFd(snap.hot.fd, m.hot.bytes) === m.hot.sha256, 'hot generation or prefix hash mismatch');
  let prefix = 0;
  for (const line of mapped(snap, snap.hotLines(), m.hot.kept, m.generation_id, snap.ordinal, snap.inherited)) {
    if (line.index < m.hot.count) prefix += line.raw.length;
    yield line;
  }
  assert(prefix === m.hot.bytes, 'hot mapping length mismatch');
}

function result(m, line, archived) {
  const { record, raw, item: { generationId, offset, ordinal, lineNo } } = line;
  return { record, raw, generationId, offset, ordinal, lineNo, archived,
    occurrenceId: m.ledger_uuid ? m.ledger_uuid + ':' + generationId + ':' + offset : null };
}

function* logicalEntries(snap, sealOptions) {
  const original = snap.manifest;
  upgrade(snap);
  const seal = sealOptions && snap.hot.size > original.hot.bytes ? prepareSeal(snap, sealOptions, original) : noop;
  const m = snap.manifest;
  const hot = expand(snap, m.hot.kept);
  let prior = [];
  try {
    let next = hot.next().value;
    for (const a of m.archives) {
      for (const line of checkedArchive(snap, a, prior)) {
        if (line.index < a.inherited_count) continue;
        const archived = next?.ordinal !== line.item.ordinal;
        if (!archived) next = hot.next().value;
        yield result(m, line, archived);
      }
      prior = a.kept;
    }
    assert(!next, 'unknown retained occurrence');
    seal();
    let count = 0;
    for (const line of hotRows(snap)) {
      if (count++ >= snap.inherited) yield result(m, line, false);
    }
    snap.count = count;
  } finally { hot.return(); }
}

function prepareSeal(snap, options, m) {
  const { path, hot } = snap;
  let count = 0;
  const hash = createHash('sha256');
  const mapping = m.v === 1 ? [] : null;
  for (const line of hotRows(snap)) {
    hash.update(line.raw);
    count++;
    if (mapping) mapping.push({ ...line.item, sha256: digest(line.raw) });
  }
  const sha256 = hash.digest('hex');
  return () => locked(path, options, () => {
    const current = readMetadata(manifestPath(path));
    assert(current.ledger_uuid === m.ledger_uuid, 'manifest changed, retry');
    if (current.generation > m.generation && current.archives[m.generation]?.origin_generation === m.generation_id) return;
    assert(!existsSync(journalPath(path)) && current.generation_id === m.generation_id &&
      current.v === m.v, 'manifest changed, retry');
    if (current.hot.bytes >= hot.size) {
      assert(current.hot.bytes > hot.size || current.hot.sha256 === sha256, 'hot generation or prefix hash mismatch');
      return;
    }
    assert(equal(current, m), 'manifest changed, retry');
    const observed = { ...m.hot, bytes: hot.size, sha256 };
    const next = mapping ? { ...m, hot: { ...observed, mapping } } :
      { ...m, next_ordinal: snap.ordinal + count - snap.inherited, hot: { ...observed, count } };
    writeMetadata(manifestPath(path), next);
  });
}

export function* readLogicalLedger(options, { pure = options.pure ?? false } = {}) {
  const { path } = registeredLedger(options);
  if (!pure && existsSync(journalPath(path))) recoverLedger(options);
  const snap = snapshotLedger(options, { pure });
  try {
    yield* logicalEntries(snap, pure ? undefined : options);
  } finally { snap.close(); }
}

function retentionPass(snap, policy, options, file) {
  if (!policy) return { keep: line => options.policyOverride(line.record), close: noop };
  const old = process.env.SQLITE_TMPDIR;
  process.env.SQLITE_TMPDIR = dirname(file);
  let db;
  function close() {
    try { db?.close(); } finally {
      if (old === undefined) delete process.env.SQLITE_TMPDIR;
      else process.env.SQLITE_TMPDIR = old;
      rmSync(file, { force: true });
    }
  }
  try {
    closeSync(openSync(file, 'wx', 0o600));
    db = new DatabaseSync(file);
    db.exec(`PRAGMA cache_size=-65536; PRAGMA temp_store=FILE; PRAGMA journal_mode=OFF;
      CREATE TABLE keep(ordinal INTEGER PRIMARY KEY); BEGIN`);
    const plan = policy.retention(db, options.now ?? Date.now());
    for (const line of hotRows(snap)) plan.add(line.record, line.item.ordinal);
    plan.finish();
    db.exec('COMMIT');
    const cursor = db.prepare('SELECT ordinal FROM keep ORDER BY ordinal').iterate();
    let next = cursor.next().value;
    return {
      keep(line) {
        if (next?.ordinal !== line.item.ordinal) return false;
        next = cursor.next().value;
        return true;
      },
      close,
    };
  } catch (e) { close(); throw e; }
}

function same(fd, desc) {
  const st = fstatSync(fd);
  return st.dev === desc.dev && st.ino === desc.ino && st.size === desc.bytes && hashFd(fd) === desc.sha256;
}

function install(path, j, phase, moveHot, moveManifest) {
  if (moveHot) {
    step(phase, 'rename-hot', () => renameSync(j.stage, path));
    syncDir(path, phase, 'hot');
    phase('after-hot');
  }
  if (moveManifest) {
    step(phase, 'rename-manifest', () => renameSync(j.next, manifestPath(path)));
    syncDir(path, phase, 'manifest');
    phase('after-manifest');
  }
  unlinkSync(journalPath(path));
  syncDir(path, phase, 'removed');
}

function recoverLegacy(path, { old, next, preimage }, phase) {
  const current = readMetadata(manifestPath(path));
  const pending = !equal(current, next);
  assert((!pending || equal(current, old)) && next.ledger_uuid === old.ledger_uuid &&
    next.generation === old.generation + 1 && equal(next.archives.slice(0, -1), old.archives) &&
    next.archives.at(-1).origin_generation === old.generation_id &&
    next.archives.at(-1).raw_sha256 === preimage.sha256, 'legacy journal generation mismatch');
  checkManifest(path, next);
  const moveHot = !opened(path, fd => same(fd, next.hot));
  const stage = stagedHot(path, next.generation_id);
  if (moveHot) assert(pending && opened(path, fd => same(fd, preimage)) &&
    opened(stage, fd => same(fd, next.hot)), 'legacy staged hot mismatch');
  const snap = capture(path, { legacy: next, hotFile: moveHot ? stage : path });
  try { for (const _ of snap.entries()) { } } finally { snap.close(); }
  if (moveHot) {
    step(phase, 'rename-hot', () => renameSync(stage, path));
    syncDir(path, phase, 'hot');
  }
  if (pending) writeMetadata(manifestPath(path), next, phase, 'manifest');
  unlinkSync(journalPath(path));
  syncDir(path, phase, 'removed');
}

function recover(path, phase = noop) {
  if (!existsSync(journalPath(path))) return;
  const j = readMetadata(journalPath(path));
  if (j.old?.v === 1 && j.next?.v === 1) return recoverLegacy(path, j, phase);
  const installed = hashFile(manifestPath(path));
  const pending = installed !== j.next_sha256;
  assert(!pending || installed === j.old_sha256, 'journal does not match installed manifest');
  assert(j.stage === stagedHot(path, j.generation_id) && j.next === nextPath(path, j.generation_id), 'invalid journal paths');
  const source = pending ? j.next : manifestPath(path);
  assert(hashFile(source) === j.next_sha256, 'staged manifest mismatch');
  const next = readMetadata(source), last = next.archives.at(-1);
  checkManifest(path, next);
  assert(next.generation_id === j.generation_id && last.raw_sha256 === j.preimage.sha256 &&
    equal(next.hot, j.hot) && last.archive_path === j.archive.path && last.archive_sha256 === j.archive.sha256,
  'journal generation mismatch');
  if (pending) {
    const old = readMetadata(manifestPath(path));
    assert(next.ledger_uuid === old.ledger_uuid && next.generation === old.generation + 1 &&
      last.origin_generation === old.generation_id, 'journal lineage mismatch');
  }
  for (const a of next.archives) {
    assert(hashFile(a.archive_path) === a.archive_sha256, 'archive journal mismatch');
    for (const ref of [a.map, a.kept]) {
      if (ref.path) assert(hashFile(ref.path) === ref.sha256, 'sidecar journal mismatch');
    }
  }
  const moveHot = !opened(path, fd => same(fd, j.hot));
  if (moveHot) assert(pending && opened(path, fd => same(fd, j.preimage)) &&
    opened(j.stage, fd => same(fd, j.hot)), 'hot ledger matches neither journal generation');
  install(path, j, phase, moveHot, pending);
}

function alive(pid) {
  try { process.kill(pid, 0); return true; }
  catch (e) { if (e.code === 'ESRCH') return false; throw e; }
}

function cleanupStaging(path) {
  if (existsSync(journalPath(path))) { readMetadata(journalPath(path)); return; }
  const prefix = basename(path) + '.', dir = dirname(path);
  const names = readdirSync(dir).filter(n => n.startsWith(prefix));
  for (const name of names) {
    const suffix = name.slice(prefix.length);
    if (/^(manifest|journal)\.json\.tmp-[0-9a-f-]{36}$/.test(suffix)) rmSync(join(dir, name), { force: true });
    const gen = suffix.match(/^(g\d{8}-[0-9a-f-]{36})\.owner\.tmp$/)?.[1];
    if (!gen) continue;
    const owner = join(dir, name);
    if (alive(Number(readFileSync(owner, 'utf8')))) continue;
    const installed = existsSync(manifestPath(path)) && readMetadata(manifestPath(path)).archives.some(a => a.generation_id === gen);
    for (const ext of ['hot.tmp', 'tail.tmp', 'keep.db.tmp', 'jsonl.zst.tmp', 'keep.zst.tmp', 'map.zst.tmp', 'keep.zst.raw.tmp',
      'map.zst.raw.tmp', ...installed ? [] : ['jsonl.zst', 'map.zst', 'keep.zst']]) {
      rmSync(path + '.' + gen + '.' + ext, { force: true });
    }
    for (const n of names) {
      if (n.startsWith(prefix + gen + '.') && /^legacy(-[0-9]+)?\.tmp$/.test(n.slice(prefix.length + gen.length + 1))) {
        rmSync(join(dir, n), { force: true });
      }
    }
    rmSync(nextPath(path, gen), { force: true });
    unlinkSync(owner);
  }
}

function recoverLocked(path, options) {
  recover(path, options.onPhase);
  cleanupStaging(path);
  const snap = capture(path, { adopt: true });
  try {
    const m = snap.manifest;
    for (const _ of snap.entries()) { }
    return m;
  } finally { snap.close(); }
}

export function recoverLedger(options) {
  const { path } = registeredLedger(options);
  return locked(path, options, () => recoverLocked(path, options));
}

export function recoverOrphanLock(options) {
  const { path, row } = registeredLedger(options);
  checkCommit(path, row.id);
  assert(options.maintenance && row.id === 'usage-records', 'usage-records --maintenance required');
  const dir = join(dirname(path), '.lock'), owner = join(dir, 'owner.json');
  const lock = collectionLock(path, undefined, { busy: 'ledger lock busy' });
  try {
    assert(lstatSync(dir).isDirectory() && lstatSync(owner).isFile(), 'invalid lock owner');
    const info = JSON.parse(readFileSync(owner, 'utf8'));
    assert(info.op === 'ledger-archive' && Number.isSafeInteger(info.pid) && info.pid > 0 && info.start_time &&
      (!alive(info.pid) || startTime(info.pid) !== info.start_time), 'unknown or live usage lock owner');
    recoverLocked(path, options);
    unlinkSync(owner);
    releaseUsageStoreLock(dir);
  } finally { lock.release(); }
}

function verifyFrame(path, sha256, deadline) {
  opened(path, fd => {
    const hash = createHash('sha256');
    for (const chunk of zstd(fd, { deadline })) hash.update(chunk);
    assert(hash.digest('hex') === sha256, 'zstd frame hash mismatch');
  });
}

function spillLegacy(m, path, base, sidecars) {
  for (const a of m.archives) {
    for (const field of ['map', 'kept']) {
      const list = a[field];
      if (list.length <= 512) continue;
      const target = path + '.' + a.generation_id + (field === 'map' ? '.map.zst' : '.keep.zst');
      const raw = base + '.legacy.tmp';
      const fd = openSync(raw, 'wx', 0o600);
      try { for (const run of list) writeFileSync(fd, json(run) + '\n'); }
      finally { closeSync(fd); }
      const ref = { path: target };
      const temp = base + '.legacy-' + sidecars.length + '.tmp';
      sidecars.push(ref);
      opened(raw, input => compress(input, temp, 0, fstatSync(input).size));
      verifyFrame(temp, hashFile(raw));
      ref.sha256 = hashFile(temp);
      unlinkSync(raw);
      a[field] = ref;
    }
  }
  m.hot.kept = m.archives.at(-1)?.kept ?? [];
}

function appendRun(list, run, path, sidecars, deadline, phase) {
  if (!run) return list;
  if (Array.isArray(list) && list.length < 512) return [...list, run];
  const rows = Array.isArray(list) ? [...list, run] : [run];
  const ref = Array.isArray(list) ? { path } : list;
  if (Array.isArray(list)) sidecars.push(ref);
  const fd = openSync(path + '.tmp', Array.isArray(list) ? 'wx' : 'a', 0o600);
  try {
    const input = Buffer.from(rows.map(r => json(r) + '\n').join(''));
    const frame = execFileSync('zstd', ['-c'], { input, timeout: remaining(deadline), killSignal: 'SIGKILL' });
    const check = execFileSync('zstd', ['-dc'], { input: frame, timeout: remaining(deadline), killSignal: 'SIGKILL' });
    assert(input.equals(check), 'zstd sidecar hash mismatch');
    writeFileSync(fd, frame);
    step(phase, 'fsync-sidecar', () => fsyncSync(fd), deadline);
  } finally { closeSync(fd); }
  ref.sha256 = hashFile(path + '.tmp', deadline);
  return ref;
}

function publish(options, path, row) {
  const policy = publicationPolicy(options, row, path);
  const phase = options.onPhase ?? noop;
  checkCommit(path, row.id);
  const snap = capture(path);
  const old = snap.manifest, hot = snap.hot;
  const generation = old.generation + 1, gen = generationId(generation);
  const base = path + '.' + gen, stage = stagedHot(path, gen), next = nextPath(path, gen);
  const archive = archivePath(path, gen), owner = base + '.owner.tmp';
  const sidecars = [], linked = [];
  const b = builders(path, gen, sidecars);
  let out, plan, installed = false;
  try {
    writeFileSync(owner, String(process.pid), { flag: 'wx', mode: 0o600 });
    upgrade(snap);
    const m = snap.manifest;
    let prior = [];
    for (const a of m.archives) {
      for (const _ of checkedArchive(snap, a, prior)) { }
      prior = a.kept;
    }
    const prefix = hashFd(hot.fd, hot.size);
    plan = retentionPass(snap, policy, options, base + '.keep.db.tmp');
    out = openSync(stage, 'wx+', 0o600);
    const retainedHash = createHash('sha256'), rawHash = createHash('sha256');
    let count = 0, keptCount = 0;
    for (const line of hotRows(snap)) {
      rawHash.update(line.raw);
      b.map.add(line);
      count++;
      if (plan.keep(line)) {
        b.kept.add(line);
        retainedHash.update(line.raw);
        writeFileSync(out, line.raw);
        keptCount++;
      }
    }
    plan.close(); plan = null;
    assert(rawHash.copy().digest('hex') === prefix, 'hot changed in phase A');
    let map = b.map.finish(), kept = b.kept.finish();
    if (old.v === 1) spillLegacy(m, path, base, sidecars);
    phase('before-archive');
    compress(hot.fd, archive + '.tmp', 0, hot.size);
    verifyFrame(archive + '.tmp', prefix);
    const source = fstatSync(hot.fd), staged = fstatSync(out);
    if (source.uid !== staged.uid || source.gid !== staged.gid) fchownSync(out, source.uid, source.gid);
    fchmodSync(out, source.mode & 0o7777);
    fsyncSync(out);
    assert(hashFd(out) === retainedHash.copy().digest('hex'), 'staged hot hash mismatch');

    const deadline = Date.now() + 5000;
    return locked(path, options, () => {
      phase('phase-b');
      remaining(deadline);
      assert(!existsSync(journalPath(path)), 'prepared journal, retry');
      const current = statSync(path);
      assert(current.dev === hot.dev && current.ino === hot.ino && current.size >= hot.size &&
        hashFd(hot.fd, hot.size, deadline) === prefix, 'hot changed before publication');
      const file = manifestPath(path);
      if (existsSync(file)) assert(equal(readMetadata(file), old), 'manifest changed before publication');
      else assert(!snap.adopted, 'manifest disappeared');
      if (current.size > hot.size) {
        const tail = builders(path, gen);
        const tailHash = createHash('sha256');
        for (const line of lines(chunks(hot.fd, current.size, hot.size, deadline), path, hot.size, count)) {
          remaining(deadline);
          const item = { generationId: m.generation_id, ordinal: snap.ordinal + count - snap.inherited,
            offset: line.offset, lineNo: line.lineNo };
          const entry = { ...line, item, index: count++ };
          tail.map.add(entry); tail.kept.add(entry);
          rawHash.update(line.raw); tailHash.update(line.raw); retainedHash.update(line.raw);
          writeFileSync(out, line.raw);
          keptCount++;
        }
        compress(hot.fd, base + '.tail.tmp', hot.size, current.size, phase, deadline);
        verifyFrame(base + '.tail.tmp', tailHash.digest('hex'), deadline);
        const fd = openSync(archive + '.tmp', 'a');
        try {
          opened(base + '.tail.tmp', input => {
            for (const chunk of chunks(input, fstatSync(input).size, 0, deadline)) writeFileSync(fd, chunk);
          });
          step(phase, 'fsync-frames', () => fsyncSync(fd), deadline);
        } finally { closeSync(fd); }
        map = appendRun(map, tail.map.finish()[0], base + '.map.zst', sidecars, deadline, phase);
        kept = appendRun(kept, tail.kept.finish()[0], base + '.keep.zst', sidecars, deadline, phase);
      }
      step(phase, 'fsync-hot', () => fsyncSync(out), deadline);
      const preimage = { dev: hot.dev, ino: hot.ino, bytes: current.size, sha256: rawHash.digest('hex') };
      const ref = { path: archive, sha256: hashFile(archive + '.tmp', deadline) };
      const a = { generation_id: gen, origin_generation: m.generation_id, archive_path: archive, archive_sha256: ref.sha256,
        raw_sha256: preimage.sha256, raw_bytes: current.size, inherited_count: snap.inherited, first_new_ordinal: snap.ordinal,
        new_count: count - snap.inherited, archived_count: count, kept_count: keptCount, map, kept };
      const newHot = { dev: staged.dev, ino: staged.ino, bytes: fstatSync(out).size,
        sha256: retainedHash.digest('hex'), kept, count: keptCount };
      const body = { ...m, generation, generation_id: gen, next_ordinal: snap.ordinal + a.new_count,
        hot: newHot, archives: [...m.archives, a] };
      checkManifest(path, body);
      stageMetadata(next, body, phase, 'next', deadline);
      syncDir(path, phase, 'next', deadline);
      if (!existsSync(file)) writeMetadata(file, old, phase, 'adopt', deadline);
      for (const target of [ref, ...sidecars]) {
        remaining(deadline);
        if (target.path.startsWith(base + '.')) {
          linkSync(target.path + '.tmp', target.path);
          linked.push(target.path);
          unlinkSync(target.path + '.tmp');
        } else {
          const index = sidecars.indexOf(target);
          step(phase, 'rename-legacy-' + index,
            () => renameSync(base + '.legacy-' + index + '.tmp', target.path), deadline);
        }
      }
      syncDir(path, phase, 'archive', deadline);
      phase('after-archive');
      const j = { generation_id: gen, old_sha256: hashFile(file, deadline), next, next_sha256: hashFile(next, deadline),
        preimage, stage, hot: newHot, archive: ref, sidecars };
      checkCommit(path, row.id);
      assert(statSync(path).size === current.size, 'ledger changed under writer fence');
      writeMetadata(journalPath(path), j, phase, 'journal', deadline, () => { installed = true; });
      phase('after-journal');
      install(path, j, phase, true, true);
      return body;
    }, deadline);
  } catch (e) {
    if (e.code === 'ETIMEDOUT') e.code = 'DEADLINE';
    throw e;
  } finally {
    snap.close();
    if (out !== undefined) closeSync(out);
    plan?.close();
    b.close();
    const prepared = existsSync(journalPath(path)) && lstatSync(journalPath(path)).isFile();
    if (!installed && !prepared) {
      for (const file of [stage, next, ...linked]) rmSync(file, { force: true });
    }
    for (const [i, ref] of sidecars.entries()) {
      if (!ref.path.startsWith(base + '.')) rmSync(base + '.legacy-' + i + '.tmp', { force: true });
    }
    for (const file of [owner, base + '.legacy.tmp', base + '.tail.tmp', archive + '.tmp', base + '.map.zst.tmp', base + '.keep.zst.tmp']) {
      rmSync(file, { force: true });
    }
  }
}

export function compactLedger(options) {
  const { path, row } = registeredLedger(options);
  return publish(options, path, row);
}

export function downgradeManifest(options) {
  const { path, row } = registeredLedger(options);
  checkCommit(path, row.id);
  assert(options.maintenance, '--maintenance required');
  return locked(path, options, () => {
    recover(path);
    const snap = capture(path);
    try {
      if (snap.manifest.v === 1) return;
      downgrade(snap, options.onPhase ?? noop);
    } finally { snap.close(); }
  });
}

function* legacyBody(snap) {
  const m = snap.manifest;
  const { dev, ino } = snap.hot;
  const mapping = line => json({ ...line.item, sha256: digest(line.raw) });
  yield json({ v: 1, ledger_uuid: m.ledger_uuid, generation: m.generation, generation_id: m.generation_id,
    hot: { dev, ino, bytes: snap.hot.size, sha256: hashFd(snap.hot.fd, snap.hot.size) } }).slice(0, -2) + ',"mapping":[';
  for (const line of hotRows(snap)) yield (line.index ? ',' : '') + mapping(line);
  yield ']},"archives":[';
  let prior = [];
  for (const [i, a] of m.archives.entries()) {
    const fields = legacyFields(a);
    yield (i ? ',' : '') + json(fields).slice(0, -1) + ',"mapping":[';
    for (const line of checkedArchive(snap, a, prior)) yield (line.index ? ',' : '') + mapping(line);
    yield '],"kept_ordinals":[';
    let comma = '';
    for (const entry of expand(snap, a.kept)) { yield comma + entry.ordinal; comma = ','; }
    yield ']}';
    prior = a.kept;
  }
  yield ']';
}

function downgrade(snap, phase) {
  const path = manifestPath(snap.path), stage = path + '.tmp-' + randomUUID();
  const limit = 'v1 manifest exceeds 64 MiB';
  const suffix = hash => ',"integrity":"' + hash + '"}\n';
  let size = suffix(digest('')).length;
  for (const a of snap.manifest.archives) assert(a.archived_count * 100 <= MAX, limit);
  for (const text of legacyBody(snap)) {
    size += Buffer.byteLength(text);
    assert(size <= MAX, limit);
  }
  const { bsize, bavail } = statfsSync(path);
  assert(bsize * bavail >= size * 2, 'insufficient free space for manifest downgrade');
  const hash = createHash('sha256');
  const fd = openSync(stage, 'wx', 0o600);
  try {
    try {
      for (const text of legacyBody(snap)) { hash.update(text); writeFileSync(fd, text); }
      writeFileSync(fd, suffix(hash.update('}').digest('hex')));
      fsyncSync(fd);
      assert(fstatSync(fd).size === size, 'downgrade size changed');
    } finally { closeSync(fd); }
    step(phase, 'rename-downgrade', () => renameSync(stage, path));
    syncDir(path);
  } finally { rmSync(stage, { force: true }); }
}
