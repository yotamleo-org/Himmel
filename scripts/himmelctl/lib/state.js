'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { cacheDir, profileForVault, primaryCheckoutRoot, inClaudeSession } = require('./helpers.js');

function statePath() {
  return path.join(cacheDir(), 'state.json');
}

function stationStatePath() {
  return path.join(os.homedir(), '.claude', 'himmel', 'state.json');
}

function emptyState() {
  return { schemaVersion: 1, harness: 'claude', targets: {} };
}

function load(p = statePath()) {
  if (!fs.existsSync(p)) return emptyState();
  return JSON.parse(fs.readFileSync(p, 'utf8'));
}

function writeState(state) {
  const p = statePath();
  const tmp = `${p}.tmp-${process.pid}`;
  fs.writeFileSync(tmp, JSON.stringify(state, null, 2) + '\n');
  fs.renameSync(tmp, p);
}

const LOCK_WAIT_MS = 15000;

function withStateLock(fn) {
  const dir = cacheDir();
  fs.mkdirSync(dir, { recursive: true });
  const lock = path.join(dir, 'state.json.lock');
  const deadline = Date.now() + LOCK_WAIT_MS;
  for (;;) {
    try {
      fs.mkdirSync(lock);
      break;
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
      if (Date.now() > deadline) throw new Error(`state.json is locked (${lock}); if no himmelctl or adopt is running, a crashed one left it: remove that directory and retry`);
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 25);
    }
  }
  try {
    return fn();
  } finally {
    fs.rmSync(lock, { recursive: true, force: true });
  }
}

function save(state) {
  withStateLock(() => {
    const disk = load();
    if (disk.given) state.given = disk.given;
    else delete state.given;
    writeState(state);
  });
}

function targetKeyForScope(scope, dir = process.cwd()) {
  return scope === 'user' ? 'user' : givenKey(dir);
}

function itemMembership(item, profile, scope, cachedAnswers, targetPath = process.cwd()) {
  if (item.id === 'handover-wiring') {
    return Boolean(cachedAnswers.handover) && cachedAnswers.handover.mode !== 'none';
  }
  if (item.id === 'pre-commit') {
    const vault = cachedAnswers.vault;
    const usesFramework = Boolean(cachedAnswers.devOverlay) || Boolean(vault && vault.mode && vault.mode !== 'none');
    const shipsOwnConfig = scope === 'project'
      && fs.existsSync(path.join(targetPath, '.pre-commit-config.yaml'));
    if (!usesFramework && !shipsOwnConfig) return false;
  }
  if (!item.profiles.includes(profile)) return false;
  if (item.scopes.includes(scope)) return true;
  return Boolean(cachedAnswers.devOverlay)
    && Array.isArray(item.contributorScopes)
    && item.contributorScopes.includes(scope);
}

function deriveTarget(manifest, cachedAnswers, targetPath) {
  const profile = profileForVault(cachedAnswers);
  const scope = cachedAnswers.scope;
  const items = {};
  for (const item of manifest.items) {
    const enabled = itemMembership(item, profile, scope, cachedAnswers, targetPath);
    items[item.id] = { enabled, overrides: {} };
  }
  return { profile, scope, items, lastEnsured: null };
}

function hasDeliberateOverride(entry) {
  return Boolean(entry && entry.overrides && typeof entry.overrides === 'object'
    && !Array.isArray(entry.overrides) && Object.keys(entry.overrides).length > 0);
}

function isMigratedOff(entry) {
  return Boolean(entry && entry.overrides && typeof entry.overrides === 'object' && entry.overrides.migratedOff);
}

function hasMigratedOff(target) {
  return Boolean(target && target.items && Object.values(target.items).some(isMigratedOff));
}

function carryMigratedOff(state, fromEntry, toKey) {
  for (const [id, item] of Object.entries((fromEntry && fromEntry.items) || {})) {
    if (!isMigratedOff(item)) continue;
    if (!state.targets[toKey]) state.targets[toKey] = { items: {} };
    const kept = state.targets[toKey].items[id];
    const overrides = { ...item.overrides, ...((kept && kept.overrides) || {}), migratedOff: item.overrides.migratedOff };
    state.targets[toKey].items[id] = { enabled: false, overrides };
  }
}

function restoreTarget(state, key, entry) {
  if (entry === null) delete state.targets[key];
  else state.targets[key] = entry;
}

function migrateTargetItems(target, manifest, cachedAnswers) {
  const scope = cachedAnswers.scope;
  let changed = false;
  for (const item of manifest.items) {
    if (target.items[item.id]) continue;
    const enabled = itemMembership(item, target.profile, scope, cachedAnswers);
    target.items[item.id] = { enabled, overrides: {} };
    changed = true;
  }
  return changed;
}

function ensureTarget(state, manifest, cachedAnswers) {
  const key = targetKeyForScope(cachedAnswers.scope);
  if (!state.targets[key]) {
    state.targets[key] = deriveTarget(manifest, cachedAnswers);
  } else {
    migrateTargetItems(state.targets[key], manifest, cachedAnswers);
  }
  return state.targets[key];
}

function reconcileTarget(state, manifest, cachedAnswers, { profile, scope }) {
  const key = targetKeyForScope(scope);
  const existing = state.targets[key];
  const items = {};
  for (const item of manifest.items) {
    const enabled = itemMembership(item, profile, scope, cachedAnswers);
    const existingItem = existing && existing.items && existing.items[item.id];
    const rawOverrides = existingItem && existingItem.overrides;
    const overrides = (rawOverrides && typeof rawOverrides === 'object' && !Array.isArray(rawOverrides))
      ? rawOverrides
      : {};
    items[item.id] = { enabled: isMigratedOff(existingItem) ? false : enabled, overrides };
  }
  const lastEnsured = (existing && typeof existing.lastEnsured === 'string') ? existing.lastEnsured : null;
  const entry = { profile, scope, items, lastEnsured, profileSource: 'explicit' };
  state.targets[key] = entry;
  return entry;
}

function recordedProfileCategory(cachedAnswers) {
  const profile = cachedAnswers.profile;
  if (profile === 'starter') return 'core';
  if (profile === 'luna' || profile === 'operator') return 'all';
  return profileForVault(cachedAnswers);
}

function hasExplicitProfile(target) {
  return Boolean(target && target.profileSource === 'explicit');
}

function recordedDesired(target, entry, item, cachedAnswers, targetPath) {
  if (hasDeliberateOverride(entry)) return false;
  if (hasExplicitProfile(target)) return false;
  const profile = recordedProfileCategory(cachedAnswers);
  return itemMembership(item, profile, cachedAnswers.scope, cachedAnswers, targetPath);
}

function additiveReconcile(target, manifest, cachedAnswers) {
  let changed = false;
  const added = [];
  for (const item of manifest.items) {
    const entry = target.items[item.id];
    if (!entry || entry.enabled) continue;
    if (recordedDesired(target, entry, item, cachedAnswers)) {
      entry.enabled = true;
      changed = true;
      added.push(item.id);
    }
  }
  return { changed, added };
}

const RETIRED_ITEM_IDS = ['guardrail-block-global'];

function dropRetiredItems(state) {
  const dropped = [];
  for (const target of Object.values((state && state.targets) || {})) {
    if (!target || !target.items || typeof target.items !== 'object') continue;
    for (const id of RETIRED_ITEM_IDS) {
      if (Object.prototype.hasOwnProperty.call(target.items, id)) {
        delete target.items[id];
        if (!dropped.includes(id)) dropped.push(id);
      }
    }
  }
  return dropped;
}

function givenKey(dir) {
  const abs = path.resolve(dir);
  if (!fs.existsSync(abs)) return abs;
  return fs.realpathSync(primaryCheckoutRoot(abs));
}

function stateRepoVerdict(dir) {
  const script = path.join(__dirname, '..', '..', 'lib', 'launch-guard-check.sh');
  const r = spawnSync(process.env.HIMMELCTL_BASH || 'bash', [script, '--state-repo', dir], { encoding: 'utf8' });
  if (r.status === 1) return { stateRepo: false };
  if (r.status === 0) return { stateRepo: true };
  return { stateRepo: true, error: (r.stderr || '').trim() || `launch-guard-check.sh --state-repo exited ${r.status}` };
}

function addTarget(dir, { items = [], nwo, stateRepoOk = false } = {}) {
  if (!fs.existsSync(dir) || !fs.statSync(dir).isDirectory()) return { ok: false, error: `not a directory: ${dir}` };
  if (nwo !== undefined && !/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(nwo)) return { ok: false, error: `--nwo must be <owner>/<repo>, got: ${nwo}` };
  const key = givenKey(dir);
  if (!stateRepoOk) {
    const v = stateRepoVerdict(key);
    if (v.stateRepo) {
      return { ok: false, error: v.error || `${key} is a state repo; pass --state-repo-ok to list it anyway` };
    }
  }
  withStateLock(() => {
    const state = load();
    if (!state.given || typeof state.given !== 'object' || Array.isArray(state.given)) state.given = {};
    const prior = state.given[key];
    const priorItems = prior && Array.isArray(prior.items) ? prior.items : [];
    const entry = { items: [...new Set([...priorItems, ...items])] };
    const keptNwo = nwo !== undefined ? nwo : prior && prior.nwo;
    if (keptNwo) entry.nwo = keptNwo;
    entry.adoptedAt = (prior && typeof prior.adoptedAt === 'string') ? prior.adoptedAt : new Date().toISOString();
    state.given[key] = entry;
    writeState(state);
  });
  return { ok: true, key };
}

function removeTarget(dir) {
  if (inClaudeSession()) {
    return { ok: false, error: 'remove-target is operator-only; refused inside a Claude session (CLAUDECODE / CLAUDE_CODE_* is set). Run it from your own terminal.' };
  }
  const key = givenKey(dir);
  return withStateLock(() => {
    const state = load();
    if (!state.given || !Object.prototype.hasOwnProperty.call(state.given, key)) {
      return { ok: false, error: `not a given project: ${key}` };
    }
    delete state.given[key];
    writeState(state);
    return { ok: true, key };
  });
}

function forgetProject(dir) {
  const key = givenKey(dir);
  return withStateLock(() => {
    const state = load();
    if (state.given) delete state.given[key];
    if (state.targets) delete state.targets[key];
    writeState(state);
    return Object.keys(state.given || {}).sort();
  });
}

function userRecords(id) {
  const user = (load().targets || {}).user;
  const entry = user && user.items && user.items[id];
  return Boolean(entry && entry.enabled === true && !hasDeliberateOverride(entry));
}

function deleteTarget(key) {
  return withStateLock(() => {
    const state = load();
    if (!state.targets || !Object.prototype.hasOwnProperty.call(state.targets, key)) return false;
    if (key === 'user' && hasMigratedOff(state.targets[key])) return false;
    delete state.targets[key];
    writeState(state);
    return true;
  });
}

function listTargets({ station = false, forDir } = {}) {
  const state = load(station ? stationStatePath() : statePath());
  const given = (state.given && typeof state.given === 'object' && !Array.isArray(state.given)) ? state.given : {};
  const want = forDir === undefined ? null : givenKey(forDir);
  const rows = [];
  for (const key of Object.keys(given).sort()) {
    if (want !== null && key !== want) continue;
    const e = given[key] || {};
    const row = { path: key };
    if (e.nwo) row.nwo = e.nwo;
    if (e.adoptedAt) row.adoptedAt = e.adoptedAt;
    row.items = Array.isArray(e.items) ? e.items : [];
    rows.push(row);
  }
  return rows;
}

const CLI_USAGE = `usage:
  node state.js add-target <path> [--items <id>,...] [--nwo <owner>/<repo>] [--state-repo-ok]
  node state.js remove-target <path>     (operator-only: refused inside a Claude session)
  node state.js list-targets [--json] [--station] [--for <dir>]
  node state.js user-records <item id>   (exit 0 recorded, 1 not)`;

function cli(argv) {
  const [verb, ...rest] = argv;
  const opts = { items: [], json: false, station: false, stateRepoOk: false };
  const positional = [];
  for (let i = 0; i < rest.length; i++) {
    const a = rest[i];
    const value = () => {
      const v = rest[++i];
      if (v === undefined) throw new Error(`${a} requires a value`);
      return v;
    };
    try {
      if (a === '--items') opts.items = value().split(',').map((s) => s.trim()).filter(Boolean);
      else if (a === '--nwo') opts.nwo = value();
      else if (a === '--for') opts.forDir = value();
      else if (a === '--state-repo-ok') opts.stateRepoOk = true;
      else if (a === '--json') opts.json = true;
      else if (a === '--station') opts.station = true;
      else if (a.startsWith('--')) throw new Error(`unknown option: ${a}`);
      else positional.push(a);
    } catch (e) {
      console.error(`state.js: ${e.message}\n${CLI_USAGE}`);
      return 2;
    }
  }
  const allowed = {
    'add-target': ['items', 'nwo', 'stateRepoOk'],
    'remove-target': [],
    'list-targets': ['json', 'station', 'forDir'],
    'user-records': [],
  };
  if (!allowed[verb]) {
    console.error(CLI_USAGE);
    return 2;
  }
  const given = Object.keys(opts).filter((k) => (k === 'items' ? opts.items.length > 0 : Boolean(opts[k])));
  const stray = given.filter((k) => !allowed[verb].includes(k));
  const wantsPath = verb !== 'list-targets';
  if (stray.length > 0 || positional.length !== (wantsPath ? 1 : 0)) {
    console.error(CLI_USAGE);
    return 2;
  }
  if (verb === 'user-records') {
    try {
      return userRecords(positional[0]) ? 0 : 1;
    } catch (e) {
      console.error(`state.js: user-records: ${e.message}`);
      return 2;
    }
  }
  if (verb === 'list-targets') {
    const rows = listTargets({ station: opts.station, forDir: opts.forDir });
    if (opts.json) {
      process.stdout.write(JSON.stringify(rows) + '\n');
    } else if (rows.length === 0) {
      console.log('no given projects');
    } else {
      for (const r of rows) console.log(`${r.path}  items=${r.items.join(',') || '-'}${r.nwo ? `  nwo=${r.nwo}` : ''}`);
    }
    return 0;
  }
  const r = verb === 'add-target'
    ? addTarget(positional[0], { items: opts.items, nwo: opts.nwo, stateRepoOk: opts.stateRepoOk })
    : removeTarget(positional[0]);
  if (!r.ok) {
    console.error(`state.js: ${verb}: ${r.error}`);
    return 1;
  }
  console.log(`state.js: ${verb === 'add-target' ? 'listed' : 'removed'} ${r.key}`);
  return 0;
}

module.exports = {
  forgetProject,
  load, save, targetKeyForScope, deriveTarget, ensureTarget, reconcileTarget, migrateTargetItems,
  itemMembership, hasDeliberateOverride, recordedProfileCategory, recordedDesired, additiveReconcile, dropRetiredItems,
  addTarget, removeTarget, listTargets, deleteTarget, userRecords, isMigratedOff, hasMigratedOff, carryMigratedOff, restoreTarget,
};

if (require.main === module) {
  process.exitCode = cli(process.argv.slice(2));
}
