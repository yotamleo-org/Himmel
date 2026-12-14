#!/usr/bin/env node
// Operator policy. The project may raise a guard's mode or lower a ceiling.
// Only the legacy workflow shim accepts booleans from the behaviour directory.
import { execFileSync, spawnSync } from 'node:child_process';
import { closeSync, constants, existsSync, fstatSync, lstatSync, openSync, readFileSync, realpathSync } from 'node:fs';
import { userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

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

function projectConfig() {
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
  const mode = policy.guards?.[guard.id] ?? (optIn ? 'enforce' : guard.defaultMode);
  if (!modes.includes(mode) || !guard.allowedModes.includes(mode)) return 'enforce';
  const project = projectValue(text, 'policy.guards.' + guard.id);
  return modes.indexOf(project) > modes.indexOf(mode) && guard.allowedModes.includes(project) ? project : mode;
}

export function guardMode(id, legacyEnabled = false) {
  try {
    const { guards } = registry();
    const matches = guards.filter(g => g.id === id || (g.legacyKey && g.legacyKey === id));
    if (!matches.length || matches.some(g => g.tier !== 'workflow')) return 'enforce';
    const policy = config().policy ?? {};
    const text = projectConfig();
    const levels = matches.map(g => modes.indexOf(resolveGuard(g, policy, legacyEnabled, text)));
    return modes[Math.max(...levels)];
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
  const raw = projectValue(projectConfig(), 'policy.limits.' + name);
  const project = Number(raw);
  if (/^[0-9]+$/.test(raw) && valid(project) && project > 0 && (!ceiling || project < ceiling)) return project;
  return ceiling;
}

export function policyFeature(name, fallback) {
  try {
    const features = config().features;
    if (features != null && !record(features)) return false;
    if (features && Object.hasOwn(features, name)) return features[name] === true;
    if (fallback !== undefined) return fallback;
    const rows = readFile(lib, 'flags.tsv')?.split('\n') ?? [];
    return rows.some(row => {
      const cols = row.split('\t');
      return cols.length === 6 && cols[0] === name && cols[4] === 'operator' && cols[1] === 'on';
    });
  } catch {
    return false;
  }
}

if (process.argv[1] && existsSync(process.argv[1]) && realpathSync(process.argv[1]) === self) {
  const [, , action, key, value] = process.argv;
  try {
    if (!key) throw new Error('expected a policy key');
    switch (action) {
      case 'guard': console.log(guardMode(key)); break;
      case 'legacy': console.log(guardMode(key, value === '1')); break;
      case 'limit': console.log(policyLimit(key)); break;
      case 'feature': console.log(policyFeature(key, value === undefined ? undefined : value === 'on')); break;
      default: throw new Error('expected guard, limit or feature');
    }
  } catch (error) {
    console.error('policy:', error.message);
    process.exitCode = 2;
  }
}
