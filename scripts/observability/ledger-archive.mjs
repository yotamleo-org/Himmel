// Crash-safe, lossless JSONL generations. Domain retention and fence adoption
// are deliberately separate: a registry row is not a deployment readiness proof.
import { execFileSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, constants, existsSync, fchmodSync, fchownSync, fstatSync, fsyncSync, linkSync, lstatSync,
  mkdirSync, mkdtempSync, openSync, readFileSync, readSync, readdirSync,
  realpathSync, renameSync, rmdirSync, rmSync, statSync, unlinkSync, writeFileSync,
} from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { basename, dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { collectionLock, findBin } from '../where-are-we/lib/runtime.mjs';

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
  const canonical = canonicalFile(configured);
  refuseAuthority(id, canonical);
  if (path !== undefined) {
    refuseAuthority(id, path);
    assert(resolve(path) === resolve(configured), 'unregistered ledger path');
  }
  return { row, path: canonical };
}

function mkdirLock(path) {
  try { mkdirSync(path, { mode: 0o700 }); }
  catch (error) {
    if (error.code === 'EEXIST') throw new Error('ledger lock busy');
    throw error;
  }
  return { release: () => rmdirSync(path) };
}

function acquireFence(path, usageStore) {
  const store = usageStore ? mkdirLock(join(dirname(path), '.lock')) : null;
  try {
    if (usageStore) {
      for (const name of ['.commit', '.commit.new']) {
        assert(!existsSync(join(dirname(path), name)), 'usage commit journal pending; operation refused');
      }
    }
    const lock = findBin(['flock', 'perl', 'python3'])
      ? collectionLock(path, undefined, { busy: 'ledger lock busy' })
      : mkdirLock(path + '.collect.lock.d');
    return { release() { try { lock.release(); } finally { store?.release(); } } };
  } catch (error) {
    store?.release();
    throw error;
  }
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

function locked(path, id, fn) {
  const lock = acquireFence(path, id === 'usage-records');
  try { return fn(); } finally { lock.release(); }
}

function fsyncPath(path) {
  const fd = openSync(path, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0));
  try { fsyncSync(fd); } finally { closeSync(fd); }
}

function durableWrite(path, bytes, mode = 0o600) {
  const fd = openSync(path, 'wx', 0o600);
  try {
    writeFileSync(fd, bytes);
    fchmodSync(fd, mode);
    fsyncSync(fd);
  } finally { closeSync(fd); }
}

function writeMetadata(path, body) {
  const stage = path + '.tmp-' + randomUUID();
  durableWrite(stage, json({ ...body, integrity: digest(json(body)) }) + '\n');
  renameSync(stage, path);
  fsyncPath(dirname(path));
}

function readMetadata(path) {
  const { integrity, ...body } = JSON.parse(readFileSync(path, 'utf8'));
  assert(integrity === digest(json(body)), 'manifest/journal integrity or mapping mismatch: ' + path);
  return body;
}

function hashFile(path, limit = statSync(path).size) {
  const hash = createHash('sha256');
  const fd = openSync(path, 'r');
  try {
    const chunk = Buffer.allocUnsafe(1024 * 1024);
    let offset = 0;
    while (offset < limit) {
      const n = readSync(fd, chunk, 0, Math.min(chunk.length, limit - offset), offset);
      assert(n > 0, 'ledger prefix truncated');
      hash.update(chunk.subarray(0, n));
      offset += n;
    }
    return hash.digest('hex');
  } finally { closeSync(fd); }
}

function descriptor(path) {
  const { dev, ino, size } = statSync(path);
  return { dev, ino, bytes: size, sha256: hashFile(path, size) };
}

function matchesDescriptor(path, desc, prefix = false) {
  const st = statSync(path);
  return st.dev === desc.dev && st.ino === desc.ino &&
    (prefix ? st.size >= desc.bytes : st.size === desc.bytes) &&
    hashFile(path, desc.bytes) === desc.sha256;
}

function* lines(path) {
  const fd = openSync(path, 'r');
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let parts = [], offset = 0, lineNo = 0;
  const buf = Buffer.allocUnsafe(1024 * 1024);
  try {
    let n;
    while ((n = readSync(fd, buf, 0, buf.length, null)) > 0) {
      const chunk = buf.subarray(0, n);
      let start = 0, end;
      while ((end = chunk.indexOf(10, start)) !== -1) {
        const raw = Buffer.concat([...parts, chunk.subarray(start, end + 1)]);
        parts = [];
        lineNo++;
        let record;
        try { record = JSON.parse(decoder.decode(raw)); }
        catch { throw new Error(`malformed JSONL at ${path}:${lineNo}`); }
        assert(record && typeof record === 'object' && !Array.isArray(record), 'malformed JSONL record at ' + path + ':' + lineNo);
        yield { raw, record, offset, lineNo };
        offset += raw.length;
        start = end + 1;
      }
      if (start < n) parts.push(Buffer.from(chunk.subarray(start)));
    }
    assert(parts.length === 0, 'torn JSONL line at ' + path);
  } finally { closeSync(fd); }
}

function occurrence(generation, ordinal, line) {
  return { generationId: generation, ordinal, offset: line.offset, lineNo: line.lineNo, sha256: digest(line.raw) };
}

function generationId(number) {
  return 'g' + String(number).padStart(8, '0') + '-' + randomUUID();
}

function validGeneration(value, number) {
  return typeof value === 'string' && new RegExp('^g' + String(number).padStart(8, '0') + '-[0-9a-f-]{36}$').test(value);
}

const manifestPath = path => path + '.manifest.json';
const journalPath = path => path + '.journal.json';
const archivePath = (path, generation) => path + '.' + generation + '.jsonl.zst';
const stagedHot = (path, generation) => path + '.' + generation + '.hot.tmp';

function cleanupStaging(path, except) {
  const prefix = basename(path);
  const dir = dirname(path);
  let removed = false;
  for (const name of readdirSync(dir)) {
    if (!name.startsWith(prefix + '.')) continue;
    const suffix = name.slice(prefix.length);
    if (!/^\.g\d{8}-[0-9a-f-]{36}\.(hot|jsonl\.zst)\.tmp$/.test(suffix) &&
        !/^\.(manifest|journal)\.json\.tmp-[0-9a-f-]{36}$/.test(suffix)) continue;
    const candidate = join(dir, name);
    if (candidate === except || !lstatSync(candidate).isFile()) continue;
    unlinkSync(candidate);
    removed = true;
  }
  if (removed) fsyncPath(dir);
}


function loadManifest(path) {
  if (existsSync(manifestPath(path))) return readMetadata(manifestPath(path));
  assert(!readdirSync(dirname(path)).some(name =>
    name.startsWith(basename(path) + '.') && name.endsWith('.jsonl.zst')),
  'archive history exists without manifest');
  const hot = descriptor(path);
  const uuid = randomUUID(), generation_id = generationId(0);
  const mapping = [];
  for (const line of lines(path)) mapping.push(occurrence(generation_id, mapping.length, line));
  assert(matchesDescriptor(path, hot), 'ledger changed during adoption');
  const manifest = { v: 1, ledger_uuid: uuid, generation: 0, generation_id,
    hot: { ...hot, mapping }, archives: [] };
  writeMetadata(manifestPath(path), manifest);
  return manifest;
}

function zstd(args, input, output) {
  const fd = openSync(output, 'wx', 0o600);
  try {
    execFileSync('zstd', [...args, '--', input], { stdio: ['ignore', fd, 'pipe'] });
    fsyncSync(fd);
  } finally { closeSync(fd); }
}

function testArchive(path) {
  execFileSync('zstd', ['-t', '--', path], { stdio: ['ignore', 'ignore', 'pipe'] });
}

function decodeArchive(archive, path, fn, source = archive.archive_path) {
  assert(archive.archive_path === archivePath(path, archive.generation_id), 'wrong archive generation or path');
  assert(lstatSync(source).isFile(), 'archive is not a regular file');
  assert(hashFile(source) === archive.archive_sha256, 'archive SHA-256 mismatch');
  testArchive(source);
  const dir = mkdtempSync(join(tmpdir(), 'ledger-decode-'));
  try {
    const raw = join(dir, 'decoded.jsonl');
    zstd(['-dc'], source, raw);
    assert(hashFile(raw) === archive.raw_sha256, 'archive decompressed hash mismatch');
    return fn(raw);
  } finally { rmSync(dir, { recursive: true, force: true }); }
}

function validateMappedLine(actual, expected, line) {
  assert(expected && equal(actual, expected) && actual.sha256 === digest(line.raw),
    'missing or conflicting occurrence mapping');
}

function scanArchive(path, archive, prior, ordinal, source = archive.archive_path) {
  assert(Array.isArray(archive.mapping) && Array.isArray(archive.kept_ordinals) &&
    archive.archived_count === archive.mapping.length && archive.kept_count === archive.kept_ordinals.length,
  'archive count or mapping mismatch');
  return decodeArchive(archive, path, raw => {
    let i = 0;
    const retained = [], kept = new Set(archive.kept_ordinals);
    assert(kept.size === archive.kept_count, 'duplicate kept occurrence');
    for (const line of lines(raw)) {
      const item = archive.mapping[i];
      const expected = i < prior.length ? prior[i] : occurrence(archive.origin_generation, ordinal++, line);
      validateMappedLine(item, expected, line);
      if (kept.delete(item.ordinal)) retained.push(item);
      i++;
    }
    assert(i === archive.archived_count && i >= prior.length && kept.size === 0, 'archive mapping count mismatch');
    return { retained, ordinal };
  }, source);
}

function history(path, manifest) {
  assert(manifest.v === 1 && typeof manifest.ledger_uuid === 'string' &&
    Number.isSafeInteger(manifest.generation) && manifest.generation >= 0 &&
    Array.isArray(manifest.archives) && manifest.archives.length === manifest.generation &&
    validGeneration(manifest.generation_id, manifest.generation), 'invalid manifest generation');
  let retained = [], ordinal = 0;
  let previous;
  for (const [index, archive] of manifest.archives.entries()) {
    assert(validGeneration(archive.origin_generation, index) &&
      validGeneration(archive.generation_id, index + 1) &&
      (!previous || archive.origin_generation === previous), 'wrong archive generation');
    ({ retained, ordinal } = scanArchive(path, archive, retained, ordinal));
    previous = archive.generation_id;
  }
  assert(!previous || previous === manifest.generation_id, 'wrong hot generation');
  assert(Array.isArray(manifest.hot?.mapping), 'missing hot occurrence mapping');
  if (manifest.generation > 0) {
    assert(equal(manifest.hot.mapping.slice(0, retained.length), retained), 'missing hot occurrence mapping or wrong generation');
  }
  return { retained, ordinal };
}

function* scanHot(path, manifest, state, exact = false) {
  const hot = manifest.hot;
  assert(matchesDescriptor(path, hot, !exact), 'hot generation or prefix hash mismatch');
  let i = 0, ordinal = state.ordinal, prefixBytes = 0;
  for (const line of lines(path)) {
    const inherited = i < state.retained.length;
    const item = inherited ? state.retained[i] : occurrence(manifest.generation_id, ordinal++, line);
    if (i < hot.mapping.length) {
      validateMappedLine(item, hot.mapping[i], line);
      prefixBytes += line.raw.length;
    }
    yield { item, ...line, inherited };
    i++;
  }
  assert(i >= hot.mapping.length && prefixBytes === hot.bytes, 'missing hot mapping or prefix length mismatch');
}

function validateHot(path, manifest, state, exact = false) {
  const mapping = [];
  for (const row of scanHot(path, manifest, state, exact)) mapping.push(row.item);
  return mapping;
}

function observeHot(path, manifest, state) {
  const observed = descriptor(path);
  const mapping = validateHot(path, manifest, state);
  assert(matchesDescriptor(path, observed), 'hot ledger changed while reading');
  if (observed.bytes !== manifest.hot.bytes) {
    const next = { ...manifest, hot: { ...observed, mapping } };
    writeMetadata(manifestPath(path), next);
    return next;
  }
  return manifest;
}

function recover(path) {
  const journalFile = journalPath(path);
  if (!existsSync(journalFile)) return loadManifest(path);
  const journal = readMetadata(journalFile);
  const current = readMetadata(manifestPath(path));
  const { next, old, preimage } = journal;
  assert(equal(current, old) || equal(current, next), 'journal does not match current manifest generation');
  assert(next.ledger_uuid === old.ledger_uuid && next.generation === old.generation + 1 &&
    equal(next.archives.slice(0, -1), old.archives) &&
    next.archives.at(-1).origin_generation === old.generation_id &&
    next.archives.at(-1).raw_sha256 === preimage.sha256, 'wrong journal generation');
  const state = history(path, next);
  if (matchesDescriptor(path, next.hot)) {
    validateHot(path, next, state, true);
  } else {
    assert(equal(current, old) && matchesDescriptor(path, preimage), 'hot ledger matches neither journal generation');
    const stage = stagedHot(path, next.generation_id);
    validateHot(stage, next, state, true);
    renameSync(stage, path);
    fsyncPath(dirname(path));
  }
  if (!equal(current, next)) writeMetadata(manifestPath(path), next);
  unlinkSync(journalFile);
  fsyncPath(dirname(path));
  return next;
}

export function recoverLedger(options) {
  const { path, row } = registeredLedger(options);
  return locked(path, row.id, () => {
    const manifest = recover(path);
    validateHot(path, manifest, history(path, manifest));
    cleanupStaging(path);
    return manifest;
  });
}

function stageHot(path, stage, manifest, state, keep) {
  const fd = openSync(stage, 'wx', 0o600);
  const mapping = [], retained = [];
  try {
    for (const line of scanHot(path, manifest, state)) {
      mapping.push(line.item);
      if (keep(line.record)) {
        writeFileSync(fd, line.raw);
        retained.push(line.item);
      }
    }
    const source = statSync(path), staged = fstatSync(fd);
    if (source.uid !== staged.uid || source.gid !== staged.gid) fchownSync(fd, source.uid, source.gid);
    fchmodSync(fd, source.mode & 0o7777);
    fsyncSync(fd);
  } finally { closeSync(fd); }
  return { mapping, retained };
}

function publish(path, manifest, keep, onPhase) {
  const state = history(path, manifest);
  const preimage = descriptor(path);
  const generation = manifest.generation + 1, generation_id = generationId(generation);
  const stage = stagedHot(path, generation_id);
  const archive_path = archivePath(path, generation_id);
  const tempArchive = archive_path + '.tmp';
  let prepared = false;
  try {
    const { mapping, retained } = stageHot(path, stage, manifest, state, keep);
    cleanupStaging(path, stage);
    onPhase('before-archive');
    zstd(['-c'], path, tempArchive);
    const archive = {
      generation_id, origin_generation: manifest.generation_id, archive_path,
      archive_sha256: hashFile(tempArchive), raw_sha256: preimage.sha256,
      archived_count: mapping.length, kept_count: retained.length,
      mapping, kept_ordinals: retained.map(item => item.ordinal),
    };
    const next = { ...manifest, generation, generation_id,
      hot: { ...descriptor(stage), mapping: retained }, archives: [...manifest.archives, archive] };
    const nextState = scanArchive(path, archive, state.retained, state.ordinal, tempArchive);
    validateHot(stage, next, nextState, true);
    assert(matchesDescriptor(path, preimage), 'hot ledger changed under writer fence');
    linkSync(tempArchive, archive_path);
    unlinkSync(tempArchive);
    fsyncPath(dirname(path));
    onPhase('after-archive');
    assert(matchesDescriptor(path, preimage), 'hot ledger changed under writer fence');
    writeMetadata(journalPath(path), { old: manifest, next, preimage });
    prepared = true;
    onPhase('after-journal');
    renameSync(stage, path);
    fsyncPath(dirname(path));
    onPhase('after-hot');
    writeMetadata(manifestPath(path), next);
    onPhase('after-manifest');
    unlinkSync(journalPath(path));
    fsyncPath(dirname(path));
    return next;
  } finally {
    if (!prepared && !existsSync(journalPath(path))) rmSync(stage, { force: true });
    rmSync(tempArchive, { force: true });
  }
}

/** Rotate under the writer fence; keep is the caller-provided, reviewed retention predicate. */
export function compactLedger(options) {
  const { path, row } = registeredLedger(options);
  assert(typeof options.keep === 'function', 'domain retention policy required');
  return locked(path, row.id, () => publish(path, recover(path), options.keep, options.onPhase ?? (() => {})));
}

function result(manifest, item, record, archived, raw) {
  return { record, raw, occurrenceId: `${manifest.ledger_uuid}:${item.generationId}:${item.offset}`,
    generationId: item.generationId, lineNo: item.lineNo, archived };
}

/** Yield each occurrence once in append order; holds the shared writer fence until exhausted or closed. */
export function* readLogicalLedger(options) {
  const { path, row } = registeredLedger(options);
  const lock = acquireFence(path, row.id === 'usage-records');
  try {
    const recovered = recover(path);
    const state = history(path, recovered);
    const manifest = observeHot(path, recovered, state);
    cleanupStaging(path);
    const hotOrdinals = new Set(manifest.hot.mapping.map(item => item.ordinal));
    let prior = [];
    for (const archive of manifest.archives) {
      const dir = mkdtempSync(join(tmpdir(), 'ledger-read-'));
      try {
        const raw = join(dir, 'archive.jsonl');
        assert(hashFile(archive.archive_path) === archive.archive_sha256, 'archive SHA-256 mismatch');
        zstd(['-dc'], archive.archive_path, raw);
        assert(hashFile(raw) === archive.raw_sha256, 'archive decompressed hash mismatch');
        let i = 0;
        for (const line of lines(raw)) {
          const item = archive.mapping[i];
          if (i >= prior.length) yield result(manifest, item, line.record, !hotOrdinals.has(item.ordinal), line.raw);
          i++;
        }
      } finally { rmSync(dir, { recursive: true, force: true }); }
      prior = archive.kept_ordinals;
    }
    for (const line of scanHot(path, manifest, state)) {
      if (!line.inherited) yield result(manifest, line.item, line.record, false, line.raw);
    }
  } finally { lock.release(); }
}
