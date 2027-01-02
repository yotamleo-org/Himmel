'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const probesLib = require('./probes.js');
const configAudit = () => require('../../lib/config-audit.cjs');
const settingsHistory = require('./settings-history.js');

function confPath({ home = os.homedir(), env = process.env } = {}) {
  return path.join(env.HIMMEL_CONFIG_DIR || path.join(home, '.himmel'), 'himmel.conf');
}

function confLocalPath(options) {
  return `${confPath(options)}.local`;
}

const BLANKS = /^[ \t\r\n\v\f]+|[ \t\r\n\v\f]+$/g;
const CONF_CLASS_KEYS = new Set(
  require('./config-keys.json').keys.filter((k) => k.class === 'config' && !k.envOnly).map((k) => k.name),
);
const PROJECT_KEYS = new Set(require('./config-keys.json').keys.filter((k) => k.project).map((k) => k.name));
const PERSON_KEYS = new Set(require('./config-keys.json').keys.filter((k) => k.project || k.person).map((k) => k.name));
const LAYERS = ['computer', 'local', 'project', 'project-local'];

const projectConfPaths = new Map();
function projectConfPath(cwd = process.cwd()) {
  if (!projectConfPaths.has(cwd)) projectConfPaths.set(cwd, findProjectConf(cwd));
  return projectConfPaths.get(cwd);
}

function findProjectConf(cwd) {
  const r = spawnSync('git', ['rev-parse', '--git-common-dir'], { cwd, encoding: 'utf8' });
  const common = r.status === 0 ? r.stdout.replace(/\n$/, '') : '';
  return common ? path.join(path.resolve(cwd, common), '..', '.himmel', 'project.conf') : null;
}

const layersOf = (key) => LAYERS.filter((layer) => (layer === 'project' ? PROJECT_KEYS : layer === 'project-local' ? PERSON_KEYS : CONF_CLASS_KEYS).has(key));

const gitEnv = () => ({ PATH: process.env.PATH, HOME: process.env.HOME });

function ownConfProblem(file) {
  const root = path.dirname(path.dirname(file));
  const r = spawnSync('git', ['ls-files', '--', ':(icase).himmel'], { cwd: root, encoding: 'utf8', env: gitEnv() });
  if (r.status !== 0) return 'git cannot say whether it is shared';
  return /^\.himmel(\/project\.conf\.local)?$/im.test(r.stdout) ? 'git tracks it, and this file is for one person only (git rm --cached takes it out)' : '';
}

function keepOwnConfOut(file) {
  const root = path.dirname(path.dirname(file));
  const opts = { cwd: root, encoding: 'utf8', env: gitEnv() };
  const keptOut = () => spawnSync('git', ['check-ignore', '-q', '.himmel/project.conf.local'], opts).status === 0;
  if (keptOut()) return;
  const r = spawnSync('git', ['rev-parse', '--git-path', 'info/exclude'], opts);
  if (r.status !== 0) throw new Error(`git names no exclude file: ${r.stderr.trim()}`);
  const exclude = path.resolve(root, r.stdout.trim());
  fs.mkdirSync(path.dirname(exclude), { recursive: true });
  const old = fs.existsSync(exclude) ? fs.readFileSync(exclude, 'utf8') : '';
  fs.appendFileSync(exclude, `${old && !old.endsWith('\n') ? '\n' : ''}/.himmel/project.conf.local\n`);
  if (!keptOut()) throw new Error('a rule in a .gitignore of this project lets git share this file; take the rule out first');
}

function layerFile(layer, options) {
  if (layer === 'project') return projectConfPath();
  if (layer === 'project-local') {
    const shared = projectConfPath();
    return shared && `${shared}.local`;
  }
  return layer === 'local' ? confLocalPath(options) : confPath(options);
}

const valueFits = (key, value) => value !== '' && !/[\0-\x08\x0b-\x1f\x7f]/.test(value) && parseConf(`${key}=${value}`)[key] === value;
const sets = (file, key) => Boolean((readConf(file) || {})[key]);

function stripComment(v) {
  let quote = '';
  let started = false;
  let escaped = false;
  for (let i = 0; i < v.length; i += 1) {
    const c = v[i];
    if (!started) {
      if (c === ' ' || c === '\t') continue;
      started = true;
      if (c === '"' || c === "'") { quote = c; continue; }
    }
    if (quote) {
      if (quote === '"' && escaped) { escaped = false; continue; }
      if (quote === '"' && c === '\\') { escaped = true; continue; }
      if (c === quote) quote = '';
      continue;
    }
    if (c === '#' && i > 0 && (v[i - 1] === ' ' || v[i - 1] === '\t')) return v.slice(0, i);
  }
  return v;
}

function parseConf(text, { raw = false } = {}) {
  const out = Object.create(null);
  for (const rawLine of text.split('\n')) {
    const line = rawLine.endsWith('\r') ? rawLine.slice(0, -1) : rawLine;
    if (line === '' || line[0] === '#') continue;
    const eq = line.indexOf('=');
    if (eq === -1) continue;
    const key = line.slice(0, eq).replace(BLANKS, '');
    if (key in out) continue;
    let value = stripComment(line.slice(eq + 1)).replace(BLANKS, '');
    if (!raw && value.length >= 2 && (value[0] === '"' || value[0] === "'") && value[value.length - 1] === value[0]) {
      value = value.slice(1, -1);
    }
    out[key] = value;
  }
  return out;
}

function readConf(file, opts) {
  try {
    return parseConf(fs.readFileSync(file, 'utf8'), opts);
  } catch (e) {
    return null;
  }
}

function configFiles(options = {}, key) {
  const conf = confPath(options);
  const local = confLocalPath(options);
  const env = options.env || process.env;
  const name = env.HIMMEL_PROFILE || (readConf(local, { raw: true }) || {}).HIMMEL_PROFILE;
  let profile;
  if (CONF_CLASS_KEYS.has(key) && name && !name.startsWith('.') && /^[A-Za-z0-9._-]+$/.test(name)) {
    try {
      const target = path.resolve(path.dirname(conf), fs.readlinkSync(conf));
      profile = path.join(path.dirname(target), 'profiles', `${name}.conf`);
    } catch (e) { if (e.code !== 'ENOENT' && e.code !== 'EINVAL') throw e; }
  }
  return [local, profile, conf].filter(Boolean);
}

function readParsed(file) {
  let raw;
  try {
    raw = fs.readFileSync(file, 'utf8');
  } catch (e) {
    if (e && e.code === 'ENOENT') return null;
    throw e;
  }
  return probesLib.parseDotEnv(raw);
}

function layers(options, key, legacyEnvFile) {
  const out = configFiles(options, key).map((file) => ({ file, read: () => readConf(file) }));
  if (legacyEnvFile) out.push({ file: legacyEnvFile, read: () => readParsed(legacyEnvFile) });
  return out;
}

function readConfigVar(key, legacyEnvFile, options) {
  for (const { file, read } of layers(options, key, legacyEnvFile)) {
    const parsed = read();
    if (parsed && parsed[key]) return { value: parsed[key], file };
  }
  return { value: '', file: confPath(options) };
}

function envOrConf(key, options = {}) {
  const env = options.env || process.env;
  if (env[key]) return env[key];
  try { return readConfigVar(key, null, options).value; } catch (e) { return ''; }
}

function layersSetting(key, legacyEnvFile, options) {
  const files = [];
  for (const { file, read } of layers(options, key, legacyEnvFile)) {
    const parsed = read();
    if (parsed && parsed[key]) files.push(file);
  }
  return files;
}

function profileLayer(key) {
  return configFiles({}, key).find((f) => f !== confLocalPath() && f !== confPath()) || null;
}

function writeTarget(key) {
  const local = confLocalPath();
  const parsed = readConf(local);
  if (parsed === null) {
    let exists = true;
    try { fs.statSync(local); } catch (e) { exists = false; }
    if (exists) return local;
  } else if (parsed[key]) {
    return local;
  }
  const profile = configFiles({}, key).find((f) => f !== local && f !== confPath());
  const profileParsed = profile ? readConf(profile) : null;
  return profileParsed && profileParsed[key] ? local : confPath();
}

function explain(key, legacyEnvFile, options, { own = true } = {}) {
  const local = confLocalPath(options);
  const conf = confPath(options);
  const person = own && PERSON_KEYS.has(key) ? layerFile('project-local') : null;
  if (person && sets(person, key) && !ownConfProblem(person)) return { value: readConf(person)[key], layer: 'project.conf.local', file: person };
  const project = own && PROJECT_KEYS.has(key) ? projectConfPath() : null;
  if (project && sets(project, key)) return { value: readConf(project)[key], layer: 'project.conf', file: project };
  for (const { file, read } of layers(options, key, legacyEnvFile)) {
    const parsed = read();
    if (!parsed || !parsed[key]) continue;
    const layer = file === local ? 'himmel.conf.local' : file === conf ? 'himmel.conf' : file === legacyEnvFile ? 'env-file' : 'profile';
    return { value: parsed[key], layer, file };
  }
  return { value: '', layer: 'default', file: conf };
}

function upsertConfEntries(link, entries, dropKeys, station) {
  configAudit().lock(link);
  try {
    rewriteConf(link, entries, dropKeys, station);
  } finally {
    configAudit().unlock(link);
  }
}

function rewriteConf(link, entries, dropKeys, station) {
  const file = linkTarget(link);
  const isKey = (l, k) => {
    const eq = l.indexOf('=');
    return eq !== -1 && l.slice(0, eq).replace(BLANKS, '') === k;
  };
  let lines = [];
  const before = readConf(file) || {};
  try { lines = fs.readFileSync(file, 'utf8').split('\n'); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  if (lines.length > 0 && lines[lines.length - 1] === '') lines.pop();
  const kept = new Set(entries.map(([k]) => k));
  for (const k of dropKeys || []) {
    if (!kept.has(k)) lines = lines.filter((l) => !isKey(l, k));
  }
  for (const [k, v] of entries) {
    const idx = lines.findIndex((l) => isKey(l, k));
    if (idx === -1) { lines.push(`${k}=${v}`); continue; }
    lines[idx] = `${k}=${v}`;
    lines = lines.filter((l, i) => i <= idx || !isKey(l, k));
  }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  let mode = 0o644;
  try { mode = fs.statSync(file).mode & 0o777; } catch (e) { if (e.code !== 'ENOENT') throw e; }
  const tmp = `${file}.${process.pid}.tmp`;
  const auditId = configAudit().pre(file, 'himmelctl behaviour-config');
  let recorded = '';
  try {
    fs.writeFileSync(tmp, `${lines.join('\n')}\n`, { mode });
    recorded = configAudit().staged(auditId, file, tmp, 'write', 'himmelctl behaviour-config');
    fs.renameSync(tmp, file);
  } catch (e) {
    try { fs.unlinkSync(tmp); } catch (_) { }
    throw e;
  }
  configAudit().post(auditId, file, 'write', 'himmelctl behaviour-config', recorded);
  settingsHistory.recordConf(link, before, parseConf(lines.join('\n')), [...new Set([...kept, ...(dropKeys || [])])], station);
}

function linkTarget(file) {
  try { return fs.realpathSync(file); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  let target = file;
  for (let hops = 0; hops < 40; hops += 1) {
    let next;
    try { next = fs.readlinkSync(target); } catch (e) {
      if (e.code === 'ENOENT' || e.code === 'EINVAL') return target;
      throw e;
    }
    target = path.resolve(path.dirname(target), next);
  }
  throw Object.assign(new Error(`too many links: ${file}`), { code: 'ELOOP' });
}

const CONF_PATH_RE = /^(\/[A-Za-z0-9._@+,:=~ -]+)+$/;
function confPathOk(v) {
  if (typeof v !== 'string' || v.length > 1024 || v !== v.trim()) return false;
  return CONF_PATH_RE.test(v) && path.posix.normalize(v) === v;
}

module.exports = { confPath, confLocalPath, configFiles, readConfigVar, envOrConf, layersSetting, profileLayer, writeTarget, upsertConfEntries, confPathOk, explain, sets, projectConfPath, LAYERS, layersOf, layerFile, valueFits, ownConfProblem, keepOwnConfOut };
