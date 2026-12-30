#!/usr/bin/env node
// scripts/lanes/set-lane-override.mjs — idempotent machine-local overlay
// writer for scripts/lanes/lanes.local.json.
//
// Writes/merges ONE lane's `probe` override by id into the gitignored
// machine-local overlay file that resolve.mjs's loadRegistry() reads on top
// of the shared scripts/lanes/lanes.json registry (see resolve.mjs's
// mergeLocalOverlay()). NEVER touches lanes.json itself — this script only
// ever opens the file named by --file (default: lanes.local.json next to
// this script), so a hard-coded local-only path is the only thing it can
// write. Idempotent: re-running with the same (id, probeKind) reaches the
// same end-state; every OTHER lane's existing override in the file is left
// untouched (a shallow per-id upsert, not a wholesale rewrite).
//
// Usage:
//   node set-lane-override.mjs <lane-id> <always|never> [--file <path>]
//
// probeKind is deliberately restricted to `always`/`never` (force-on /
// force-off) — the two forced-override kinds `evalProbe` (probe.mjs)
// understands; a config toggle that needs a genuinely conditional probe
// (env/path/installed/crprofile) is hand-authored in lanes.local.json
// directly, same as lanes.json itself.
import { readFileSync, writeFileSync, existsSync, mkdirSync, rmSync, statSync, renameSync, accessSync, chmodSync, constants } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const DEFAULT_FILE = join(SCRIPT_DIR, 'lanes.local.json');
const SHARED_REGISTRY = join(SCRIPT_DIR, 'lanes.json');

export function applyLaneOverride(local, laneId, probeKind, managed = false) {
  const lanes = (local && Array.isArray(local.lanes)) ? local.lanes : [];
  const idx = lanes.findIndex((l) => l && l.id === laneId);
  const probe = { kind: probeKind };
  const nextLanes = idx === -1
    ? [...lanes, { id: laneId, probe }]
    : lanes.map((l, i) => (i === idx ? { ...l, id: laneId, probe } : l));
  const next = { ...(local || {}), lanes: nextLanes };
  if (probeKind === 'always'
      && Array.isArray(next.profileAllowlist)
      && (!Array.isArray(next.profileAllowlistScope)
        || next.profileAllowlistScope.includes(laneId)
        || managed)
      && !next.profileAllowlist.includes(laneId)) {
    next.profileAllowlist = [...next.profileAllowlist, laneId];
  }
  return next;
}

export function applyProfileAllowlist(local, laneIds, scopeLaneIds) {
  const lanes = (local && Array.isArray(local.lanes)) ? local.lanes : [];
  const dedupeIds = (ids) => {
    const out = [];
    for (const id of ids || []) {
      if (typeof id === 'string' && !out.includes(id)) out.push(id);
    }
    return out;
  };
  const selected = dedupeIds(laneIds);
  const legacyGlobal = Array.isArray(local?.profileAllowlist)
    && !Array.isArray(local?.profileAllowlistScope);
  if (legacyGlobal) {
    const wizardScope = new Set(dedupeIds(scopeLaneIds));
    const preserved = dedupeIds(local.profileAllowlist).filter((id) => !wizardScope.has(id));
    const next = { ...(local || {}), lanes, profileAllowlist: dedupeIds([...preserved, ...selected]) };
    delete next.profileAllowlistScope;
    return next;
  }
  const next = { ...(local || {}), lanes, profileAllowlist: selected };
  if (Array.isArray(scopeLaneIds)) next.profileAllowlistScope = dedupeIds(scopeLaneIds);
  return next;
}

function loadLocal(file) {
  if (!existsSync(file)) return { lanes: [] };
  let parsed;
  try {
    parsed = JSON.parse(readFileSync(file, 'utf8'));
  } catch (e) {
    throw new Error(`set-lane-override: ${file} is not valid JSON: ${e.message}`);
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    const shape = Array.isArray(parsed) ? 'top-level array' : String(parsed);
    throw new Error(`set-lane-override: ${file} must be a non-array object whose 'lanes' property is an array or absent (got ${shape})`);
  }
  if (parsed.lanes !== undefined && !Array.isArray(parsed.lanes)) {
    const shape = parsed.lanes === null ? 'null' : typeof parsed.lanes;
    throw new Error(`set-lane-override: ${file} must be a non-array object whose 'lanes' property is an array or absent (got 'lanes' ${shape})`);
  }
  return parsed;
}

const LOCK_STALE_MS = 30000;

function _lockIsStale(lockPath) {
  try {
    const pid = Number(readFileSync(join(lockPath, 'owner'), 'utf8').trim());
    if (Number.isInteger(pid) && pid > 0) {
      try { process.kill(pid, 0); }
      catch (e) { if (e.code === 'ESRCH') return true; }
    }
  } catch {}
  try { return Date.now() - statSync(lockPath).mtimeMs > LOCK_STALE_MS; }
  catch { return false; }
}

export function acquireLock(file, opts = {}) {
  const { timeoutMs = 10000, backoffMs = 20 } = opts;
  const lockPath = `${file}.lock`;
  const deadline = Date.now() + timeoutMs;
  let reclaimed = false;
  while (true) {
    try {
      mkdirSync(lockPath);
      try { writeFileSync(join(lockPath, 'owner'), String(process.pid)); } catch {}
      return;
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
      if (!reclaimed && _lockIsStale(lockPath)) {
        reclaimed = true;
        try {
          const dead = `${lockPath}.dead.${process.pid}`;
          renameSync(lockPath, dead);
          rmSync(dead, { recursive: true, force: true });
        } catch {}
        continue;
      }
      if (Date.now() >= deadline) {
        throw new Error(`set-lane-override: lock timeout for ${file}`);
      }
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, backoffMs);
    }
  }
}

export function releaseLock(file) {
  const lockPath = `${file}.lock`;
  try {
    const owner = readFileSync(join(lockPath, 'owner'), 'utf8').trim();
    if (owner && Number(owner) !== process.pid) return;
  } catch {}
  try {
    rmSync(lockPath, { recursive: true, force: true });
  } catch (e) {
    if (e.code !== 'ENOENT') throw e;
  }
}

function sameAsSharedRegistry(file) {
  const ciFs = process.platform === 'darwin';
  return ciFs
    ? resolve(file).toLowerCase() === resolve(SHARED_REGISTRY).toLowerCase()
    : resolve(file) === resolve(SHARED_REGISTRY);
}

export function validateProfileAllowlistTarget(file) {
  const target = file || DEFAULT_FILE;
  if (sameAsSharedRegistry(target)) {
    throw new Error(`set-lane-override: --file must not point at the shared registry (${SHARED_REGISTRY})`);
  }
  loadLocal(target);
  let probe = dirname(target);
  while (!existsSync(probe)) {
    const parent = dirname(probe);
    if (parent === probe) break;
    probe = parent;
  }
  try {
    if (!statSync(probe).isDirectory()) throw new Error('parent is not a directory');
    accessSync(probe, constants.W_OK);
    if (existsSync(target)) {
      if (!statSync(target).isFile()) throw new Error('target is not a regular file');
      accessSync(target, constants.W_OK);
    }
  } catch (e) {
    const code = e && e.code ? ` (${e.code})` : '';
    throw new Error(`set-lane-override: overlay target is not writable: ${target}${code}`);
  }
  return target;
}

function writeLocal(file, update) {
  if (sameAsSharedRegistry(file)) {
    throw new Error(`set-lane-override: --file must not point at the shared registry (${SHARED_REGISTRY})`);
  }
  mkdirSync(dirname(file), { recursive: true });
  acquireLock(file);
  try {
    const next = update(loadLocal(file));
    const tmp = `${file}.tmp.${process.pid}`;
    try {
      // an existing file keeps its own mode, not the umask's
      const mode = existsSync(file) ? statSync(file).mode & 0o777 : undefined;
      // a new file every time: a leftover at this name would keep its mode, or lead elsewhere
      rmSync(tmp, { force: true });
      writeFileSync(tmp, JSON.stringify(next, null, 2) + '\n', { flag: 'wx', mode });
      if (mode !== undefined) chmodSync(tmp, mode);
      renameSync(tmp, file);
    } catch (e) {
      try { rmSync(tmp, { force: true }); } catch {}
      throw e;
    }
  } finally {
    releaseLock(file);
  }
}

export function writeProfileAllowlist(file, laneIds, scopeLaneIds) {
  const target = validateProfileAllowlistTarget(file);
  let preservedLegacyGlobal = false;
  writeLocal(target, (local) => {
    preservedLegacyGlobal = Array.isArray(local.profileAllowlist)
      && !Array.isArray(local.profileAllowlistScope);
    return applyProfileAllowlist(local, laneIds, scopeLaneIds);
  });
  return preservedLegacyGlobal;
}

const { isProfileManaged } = createRequire(import.meta.url)('./profile-managed.cjs');
function sharedLaneIsManaged(laneId) {
  try {
    const lane = JSON.parse(readFileSync(SHARED_REGISTRY, 'utf8')).lanes.find((l) => l && l.id === laneId);
    return isProfileManaged(lane);
  } catch { return true; }
}

function main(argv) {
  let laneId = null;
  let probeKind = null;
  let file = DEFAULT_FILE;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--file') {
      if (i + 1 >= argv.length) {
        throw new Error('Usage: set-lane-override.mjs <lane-id> <always|never> [--file <path>]');
      }
      file = argv[++i];
      continue;
    }
    if (laneId === null) { laneId = a; continue; }
    if (probeKind === null) { probeKind = a; continue; }
    throw new Error(`set-lane-override: unexpected arg: ${a}`);
  }
  if (!laneId || !probeKind) {
    throw new Error('Usage: set-lane-override.mjs <lane-id> <always|never> [--file <path>]');
  }
  if (probeKind !== 'always' && probeKind !== 'never') {
    throw new Error(`set-lane-override: probeKind must be 'always' or 'never' (got '${probeKind}')`);
  }
  let extendedProfileAllowlist = false;
  writeLocal(file, (local) => {
    const next = applyLaneOverride(local, laneId, probeKind, sharedLaneIsManaged(laneId));
    extendedProfileAllowlist = Array.isArray(local.profileAllowlist)
      && Array.isArray(next.profileAllowlist)
      && !local.profileAllowlist.includes(laneId)
      && next.profileAllowlist.includes(laneId);
    return next;
  });
  const profileNote = extendedProfileAllowlist ? '; added to profileAllowlist' : '';
  process.stdout.write(`OK set-lane-override: lane '${laneId}' -> probe.kind=${probeKind}${profileNote} in ${file}\n`);
}

if (process.argv[1]?.endsWith('set-lane-override.mjs')) {
  try {
    main(process.argv.slice(2));
  } catch (e) {
    process.stderr.write(`${e.message}\n`);
    process.exit(1);
  }
}
