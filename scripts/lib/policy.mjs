#!/usr/bin/env node
// Operator policy. The project may raise a guard's mode or lower a ceiling.
// Only the legacy workflow shim accepts booleans from the behaviour directory.
import { spawnSync } from 'node:child_process';
import { closeSync, constants, existsSync, fstatSync, lstatSync, openSync, readFileSync, realpathSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { policyConfigPath } from './policy-home.cjs';

const self = fileURLToPath(import.meta.url);
const lib = dirname(self);
const modes = ['off', 'warn', 'enforce'];

function record(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function sameFile(a, b) {
  return a.dev === b.dev && a.ino === b.ino;
}

function openDirectory(dir) {
  if (process.platform !== 'linux' || !existsSync('/proc/self/fd')) return undefined;
  try {
    return openSync(dir, constants.O_DIRECTORY | constants.O_NOFOLLOW);
  } catch (error) {
    if (error.code !== 'EACCES') throw error;
    return undefined;
  }
}

function verifyInDirectory(dir, parent, name, opened) {
  const result = spawnSync(process.execPath, ['-e', `
    const fs = require('node:fs');
    const [name, dev, ino, fileDev, fileIno] = process.argv.slice(1);
    const cwd = fs.statSync('.', { bigint: true });
    if (cwd.dev !== BigInt(dev) || cwd.ino !== BigInt(ino)) process.exit(1);
    const file = fs.lstatSync(name, { bigint: true });
    if (!file.isFile() || file.dev !== BigInt(fileDev) || file.ino !== BigInt(fileIno)) process.exit(1);
  `, name, String(parent.dev), String(parent.ino), String(opened.dev), String(opened.ino)], { cwd: dir });
  if (result.status !== 0) throw new Error('policy path changed');
}

function readFile(dir, name) {
  let parent, dirFd, fd;
  try {
    parent = lstatSync(dir, { bigint: true });
    if (!parent.isDirectory()) throw new Error('unsafe policy directory');
    dirFd = openDirectory(dir);
    if (dirFd !== undefined && !sameFile(parent, fstatSync(dirFd, { bigint: true }))) {
      throw new Error('policy directory changed');
    }
    const file = join(dirFd === undefined ? dir : '/proc/self/fd/' + dirFd, name);
    const before = lstatSync(file, { bigint: true });
    if (!before.isFile()) throw new Error('unsafe policy file');
    fd = openSync(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    const opened = fstatSync(fd, { bigint: true });
    if (!sameFile(before, opened)) throw new Error('policy file changed');
    if (dirFd === undefined) verifyInDirectory(dir, parent, name, opened);
    return readFileSync(fd, 'utf8');
  } catch (error) {
    if (error.code !== 'ENOENT' || fd !== undefined) throw error;
    if (parent && !sameFile(parent, lstatSync(dir, { bigint: true }))) throw new Error('policy directory changed');
    return undefined;
  } finally {
    if (fd !== undefined) closeSync(fd);
    if (dirFd !== undefined) closeSync(dirFd);
  }
}

let held;

function once(name, read) {
  if (!held) return read();
  if (!held.has(name)) held.set(name, read());
  return held.get(name);
}

const registry = () => once('registry', () => JSON.parse(readFile(join(lib, '../guardrails'), 'guards.json')));

const config = () => once('config', readConfig);

function readConfig() {
  const file = policyConfigPath();
  const raw = readFile(dirname(file), basename(file));
  const doc = raw === undefined ? {} : JSON.parse(raw);
  const objects = [doc?.policy, doc?.policy?.guards, doc?.policy?.workflowGuards];
  if (!record(doc) || objects.some(value => value != null && !record(value))) throw new Error('invalid policy');
  return doc;
}

const projectConfig = () => once('project', readProjectConfig);

function readProjectConfig() {
  const git = spawnSync('git', ['rev-parse', '--path-format=absolute', '--git-common-dir'], {
    env: { PATH: process.env.PATH, LC_ALL: 'C' }, encoding: 'utf8',
  });
  if (git.status !== 0) {
    if (git.stderr?.includes('not a git repository')) return '';
    throw new Error('cannot resolve primary checkout');
  }
  return readFile(join(dirname(git.stdout.trimEnd()), '.himmel'), 'project.conf') ?? '';
}

function projectValue(text, key) {
  for (const line of text.split('\n')) {
    const i = line.indexOf('=');
    if (i < 0 || line.slice(0, i).trim() !== key) continue;
    const value = line.slice(i + 1).replace(/\s+#.*$/, '').trim();
    return value.replace(/^(["'])(.*)\1$/, '$2');
  }
  return undefined;
}

function resolveGuard(guard, policy, legacyEnabled, text) {
  const legacy = guard.legacyKey && policy.workflowGuards?.[guard.legacyKey];
  const optIn = legacy === true || (legacy == null && guard.legacyKey && legacyEnabled);
  const set = policy.guards?.[guard.id];
  const value = set ?? (optIn ? 'enforce' : guard.defaultMode);
  if (!modes.includes(value) || !guard.allowedModes.includes(value)) return { value: 'enforce', layer: 'error' };
  const project = projectValue(text, 'policy.guards.' + guard.id);
  if (modes.indexOf(project) > modes.indexOf(value) && guard.allowedModes.includes(project)) {
    return { value: project, layer: 'project.conf' };
  }
  if (set != null) return { value, layer: 'config.json:policy.guards' };
  if (optIn) return { value, layer: legacy === true ? 'config.json:workflowGuards' : 'behaviour-dir' };
  return { value, layer: 'registry-default' };
}

function guardLayered(id, legacyEnabled) {
  try {
    const { guards } = registry();
    const matches = guards.filter(g => g.id === id || (g.legacyKey && g.legacyKey === id));
    if (!matches.length) return { value: 'enforce', layer: 'error' };
    if (matches.some(g => g.tier !== 'workflow')) return { value: 'enforce', layer: 'registry-default' };
    const policy = config().policy ?? {};
    const text = projectConfig();
    return matches.map(g => resolveGuard(g, policy, legacyEnabled, text))
      .reduce((a, b) => (modes.indexOf(b.value) > modes.indexOf(a.value) ? b : a));
  } catch {
    return { value: 'enforce', layer: 'error' };
  }
}

function raisedMode(id) {
  const guard = registry().guards.find(g => g.id === id);
  const mode = projectValue(projectConfig(), 'policy.guards.' + id);
  return modes.includes(mode) && guard?.allowedModes.includes(mode) ? mode : 'off';
}

export function guardMode(id, legacyEnabled = false) {
  return guardLayered(id, legacyEnabled).value;
}

function limitValid(spec, n) {
  return Number.isSafeInteger(n) && (n > 0 || (n === 0 && spec.zeroDisables))
    && n <= (spec.max ?? Number.MAX_SAFE_INTEGER);
}

function limitLayered(name) {
  const { limits } = registry();
  if (!Object.hasOwn(limits, name)) throw new Error('unknown policy limit');
  const spec = limits[name];
  const direction = spec.direction ?? 'lower';
  if (spec.type !== 'integer' || !limitValid(spec, spec.default) || !['lower', 'higher'].includes(direction)) {
    throw new Error('invalid policy limit schema');
  }
  const n = name.split('.').reduce((value, part) => value?.[part], config().policy?.limits);
  const operator = limitValid(spec, n);
  const ceiling = operator ? n : spec.default;
  const raw = projectValue(projectConfig(), 'policy.limits.' + name);
  const project = Number(raw);
  const stricter = direction === 'higher' ? project > ceiling : !ceiling || project < ceiling;
  if (/^[0-9]+$/.test(raw) && limitValid(spec, project) && project > 0 && stricter) {
    return { value: project, layer: 'project.conf' };
  }
  return { value: ceiling, layer: operator ? 'config.json:policy.limits' : 'registry-default' };
}

export function policyLimit(name) {
  return limitLayered(name).value;
}

function operatorRow(name) {
  const rows = once('flags', () => readFile(lib, 'flags.tsv')?.split('\n') ?? []);
  return rows.map(row => row.split('\t')).find(cols => cols.length === 6 && cols[0] === name && cols[4] === 'operator');
}

function featureLayered(name, fallback) {
  try {
    const features = config().features;
    if (features != null && !record(features)) return { value: false, layer: 'error' };
    if (features && Object.hasOwn(features, name)) return { value: features[name] === true, layer: 'config.json:features' };
    if (fallback !== undefined) return { value: fallback, layer: 'fallback' };
    return { value: operatorRow(name)?.[1] === 'on', layer: 'registry-default' };
  } catch {
    return { value: false, layer: 'error' };
  }
}

export function policyFeature(name, fallback) {
  return featureLayered(name, fallback).value;
}

export const SPEC_SIGNER_POLICIES = ['chief-default', 'explicit-only', 'always-operator'];

export function specSignerPolicy() {
  try {
    const value = config().policy?.specSignerPolicy;
    if (value === undefined) return { value: 'chief-default', layer: 'default' };
    if (typeof value === 'string' && SPEC_SIGNER_POLICIES.includes(value)) return { value, layer: 'config.json:policy' };
    return {
      value: 'invalid',
      layer: 'error',
      reason: 'policy.specSignerPolicy is ' + JSON.stringify(value) + ', not one of ' + SPEC_SIGNER_POLICIES.join(', '),
    };
  } catch (error) {
    return { value: 'invalid', layer: 'error', reason: 'config.json cannot be read safely (' + error.message + ')' };
  }
}

export function explain(kind, key, legacyEnabled = false) {
  switch (kind) {
    case 'guard': return guardLayered(key, legacyEnabled);
    case 'limit': return limitLayered(key);
    case 'feature': return featureLayered(key);
    default: throw new Error('expected guard, limit or feature');
  }
}

export function explainAll(entries) {
  held = new Map();
  try {
    return entries.map(({ kind, name }) => explain(kind, name));
  } finally {
    held = undefined;
  }
}

export function limitName(path) {
  const rest = path.replace(/^policy\.limits\./, '');
  return Object.keys(registry().limits)
    .filter(name => rest === name || rest.startsWith(name + '.'))
    .sort((a, b) => b.length - a.length)[0];
}

export function validate(kind, key, value) {
  const no = reason => ({ ok: false, reason });
  const yes = { ok: true, reason: '' };
  const data = registry();
  switch (kind) {
    case 'guard': {
      const guard = data.guards.find(g => g.id === key);
      if (!guard) return no('unknown guard id');
      return guard.allowedModes.includes(value) ? yes : no('not in allowedModes [' + guard.allowedModes.join(', ') + ']');
    }
    case 'limit': {
      if (!Object.hasOwn(data.limits, key)) return no('unknown policy limit');
      const spec = data.limits[key];
      if (limitValid(spec, value)) return yes;
      return no('must be an integer ' + (spec.zeroDisables ? '>= 0' : '> 0') + (spec.max ? ' and <= ' + spec.max : ''));
    }
    case 'feature':
      if (typeof value !== 'boolean') return no('must be a boolean');
      return operatorRow(key) ? yes : no('not an operator-scope row of scripts/lib/flags.tsv');
    case 'workflowGuard':
      if (!data.guards.some(g => g.tier === 'workflow' && g.legacyKey === key)) return no('not a registered workflow guard key');
      return typeof value === 'boolean' ? yes : no('must be a boolean');
    default:
      throw new Error('expected guard, limit, feature or workflowGuard');
  }
}

function validateAll(doc) {
  const rows = [];
  const row = (kind, key, value) => rows.push({ kind, key, ...validate(kind, key, value) });
  const block = (kind, value, walk) => {
    if (value === undefined || value === null) return;
    if (!record(value)) rows.push({ kind, key: '', ok: false, reason: 'must be an object' });
    else walk(value);
  };
  const each = kind => value => { for (const [k, v] of Object.entries(value)) row(kind, k, v); };
  const policy = doc.policy ?? {};
  block('guard', policy.guards, each('guard'));
  block('limit', policy.limits, value => {
    const { limits } = registry();
    const walk = (node, prefix) => {
      for (const [k, v] of Object.entries(node)) {
        const name = prefix + k;
        if (k.includes('.')) rows.push({ kind: 'limit', key: name, ok: false, reason: 'a dotted key is never read; nest it' });
        else if (!Object.hasOwn(limits, name) && record(v)) walk(v, name + '.');
        else row('limit', name, v);
      }
    };
    walk(value, '');
  });
  block('workflowGuard', policy.workflowGuards, each('workflowGuard'));
  block('feature', doc.features, each('feature'));
  return rows;
}

function main([action, key, value, json]) {
  if (action === 'validate-all') {
    console.log(JSON.stringify(validateAll(JSON.parse(readFileSync(0, 'utf8')))));
    return;
  }
  if (action === 'signer') {
    console.log(JSON.stringify(specSignerPolicy()));
    return;
  }
  if (!key) throw new Error('expected a policy key');
  switch (action) {
    case 'guard': console.log(guardMode(key)); break;
    case 'legacy': console.log(guardMode(key, value === '1')); break;
    case 'raised': console.log(raisedMode(key)); break;
    case 'limit': console.log(policyLimit(key)); break;
    case 'feature': console.log(policyFeature(key, value === undefined ? undefined : value === 'on')); break;
    case 'explain': console.log(JSON.stringify(explain(key, value, json === '1'))); break;
    case 'validate': {
      const result = validate(key, value, JSON.parse(json));
      if (!result.ok) {
        console.log(result.reason);
        process.exitCode = 1;
      }
      break;
    }
    default: throw new Error('expected guard, raised, limit, feature, explain, validate, validate-all or signer');
  }
}

if (process.argv[1] && existsSync(process.argv[1]) && realpathSync(process.argv[1]) === self) {
  try {
    main(process.argv.slice(2));
  } catch (error) {
    console.error('policy:', error.message);
    process.exitCode = 2;
  }
}
