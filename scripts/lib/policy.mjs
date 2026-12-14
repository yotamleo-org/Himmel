#!/usr/bin/env node
// Operator policy. The project may raise a guard's mode or lower a ceiling.
// Only the legacy workflow shim accepts booleans from the behaviour directory.
import { execFileSync, spawnSync } from 'node:child_process';
import { lstatSync, readFileSync, realpathSync } from 'node:fs';
import { userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const self = fileURLToPath(import.meta.url);
const lib = dirname(self);
const modes = ['off', 'warn', 'enforce'];

function record(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function readFile(dir, name) {
  const file = join(dir, name);
  try {
    if (!lstatSync(dir).isDirectory() || !lstatSync(file).isFile()) throw new Error('unsafe policy path');
    return readFileSync(file, 'utf8');
  } catch (error) {
    if (error.code === 'ENOENT') return undefined;
    throw error;
  }
}

function registry() {
  return JSON.parse(readFile(join(lib, '../guardrails'), 'guards.json'));
}

function config() {
  let home = userInfo().homedir;
  if (process.env.HIMMEL_POLICY_FOLLOWS_HOME === '1') {
    home = execFileSync('bash', [join(lib, 'policy.sh'), 'test-home'], { encoding: 'utf8' });
  }
  if (!home) throw new Error('missing policy home');
  const raw = readFile(join(home, '.himmel'), 'config.json');
  const doc = raw === undefined ? {} : JSON.parse(raw);
  if (!record(doc) || (doc.policy != null && !record(doc.policy))) throw new Error('invalid policy');
  return doc;
}

function projectValue(key) {
  const git = spawnSync('git', ['rev-parse', '--path-format=absolute', '--git-common-dir'], {
    env: { PATH: process.env.PATH, LC_ALL: 'C' }, encoding: 'utf8',
  });
  if (git.status !== 0) {
    if (git.stderr?.includes('not a git repository')) return undefined;
    throw new Error('cannot resolve primary checkout');
  }
  const text = readFile(join(dirname(git.stdout.trimEnd()), '.himmel'), 'project.conf') ?? '';
  for (const line of text.split('\n')) {
    const i = line.indexOf('=');
    if (i < 0 || line.slice(0, i).trim() !== key) continue;
    const value = line.slice(i + 1).replace(/\s+#.*$/, '').trim();
    return value.replace(/^(["'])(.*)\1$/, '$2');
  }
  return undefined;
}

export function guardMode(id, legacyValue) {
  try {
    const { guards } = registry();
    const guard = guards.find(g => g.id === id) ?? guards.find(g => g.legacyKey === id);
    if (guard?.tier !== 'workflow') return 'enforce';
    const policy = config().policy ?? {};
    const legacy = policy.workflowGuards?.[guard.legacyKey] ?? legacyValue;
    const fallback = typeof legacy === 'boolean' && guard.legacyKey
      ? (legacy ? 'enforce' : 'off') : guard.defaultMode;
    const mode = policy.guards?.[guard.id] ?? fallback;
    if (!modes.includes(mode) || !guard.allowedModes.includes(mode)) return 'enforce';
    const project = projectValue('policy.guards.' + guard.id);
    return modes.indexOf(project) > modes.indexOf(mode) && guard.allowedModes.includes(project) ? project : mode;
  } catch {
    return 'enforce';
  }
}

export function policyLimit(name) {
  const { limits } = registry();
  if (!Object.hasOwn(limits, name)) throw new Error('unknown policy limit');
  const spec = limits[name];
  const valid = n => Number.isSafeInteger(n) && (n > 0 || (n === 0 && spec.zeroDisables))
    && n <= (spec.max ?? Number.MAX_SAFE_INTEGER);
  if (spec.type !== 'integer' || !valid(spec.default)) throw new Error('invalid policy limit schema');
  const n = name.split('.').reduce((value, part) => value?.[part], config().policy?.limits);
  const ceiling = valid(n) ? n : spec.default;
  const raw = projectValue('policy.limits.' + name);
  const project = Number(raw);
  if (/^[0-9]+$/.test(raw) && valid(project) && project > 0 && (!ceiling || project < ceiling)) return project;
  return ceiling;
}

export function policyFeature(name, fallback = false) {
  try {
    const features = config().features;
    if (!record(features) || !Object.hasOwn(features, name)) return fallback;
    return features[name] === true;
  } catch {
    return false;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === self) {
  const [, , action, key, value] = process.argv;
  try {
    if (!key) throw new Error('expected a policy key');
    switch (action) {
      case 'guard': console.log(guardMode(key)); break;
      case 'legacy': console.log(guardMode(key, value === '1' ? true : value === '0' ? false : undefined)); break;
      case 'limit': console.log(policyLimit(key)); break;
      case 'feature': console.log(policyFeature(key, value === 'on')); break;
      default: throw new Error('expected guard, limit or feature');
    }
  } catch (error) {
    console.error('policy:', error.message);
    process.exitCode = 2;
  }
}
