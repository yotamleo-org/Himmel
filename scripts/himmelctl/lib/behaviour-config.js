'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const probesLib = require('./probes.js');
const configAudit = () => require('../../lib/config-audit.cjs');

function confPath({ home = os.homedir(), env = process.env } = {}) {
  return path.join(env.HIMMEL_CONFIG_DIR || path.join(home, '.himmel'), 'himmel.conf');
}

function confLocalPath(options) {
  return `${confPath(options)}.local`;
}

function configFiles(options = {}, key) {
  const conf = confPath(options);
  const local = confLocalPath(options);
  const env = options.env || process.env;
  const name = env.HIMMEL_PROFILE || (readParsed(local) || {}).HIMMEL_PROFILE;
  let profile;
  if (key === 'JIRA_BASE_URL' && name && !name.startsWith('.') && /^[A-Za-z0-9._-]+$/.test(name)) {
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

function readConfigVar(key, legacyEnvFile, options) {
  for (const file of [...configFiles(options, key), legacyEnvFile]) {
    if (!file) continue;
    const parsed = readParsed(file);
    if (parsed && parsed[key]) return { value: parsed[key], file };
  }
  return { value: '', file: confPath(options) };
}

function layersSetting(key, legacyEnvFile, options) {
  const files = [];
  for (const file of [...configFiles(options, key), legacyEnvFile]) {
    if (!file) continue;
    const parsed = readParsed(file);
    if (parsed && parsed[key]) files.push(file);
  }
  return files;
}

function writeTarget(key) {
  const local = confLocalPath();
  const parsed = readParsed(local);
  return parsed && parsed[key] ? local : confPath();
}

function upsertConfEntries(link, entries, dropKeys) {
  const file = linkTarget(link);
  const isKey = (l, k) => l.trimStart().startsWith(`${k}=`);
  let lines = [];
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
  try {
    fs.writeFileSync(tmp, `${lines.join('\n')}\n`, { mode });
    fs.renameSync(tmp, file);
  } catch (e) {
    try { fs.unlinkSync(tmp); } catch (_) { }
    throw e;
  }
  configAudit().post(auditId, file, 'write', 'himmelctl behaviour-config');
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
  return typeof v === 'string' && v.length <= 1024 && CONF_PATH_RE.test(v)
    && v === v.trim() && path.posix.normalize(v) === v;
}

module.exports = { confPath, confLocalPath, readConfigVar, layersSetting, writeTarget, upsertConfEntries, confPathOk };
