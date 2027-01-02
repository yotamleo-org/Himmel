'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { redact } = require('./redact.js');
const configAudit = () => require('../../lib/config-audit.cjs');

const HALF = 256 * 1024;
const LONGEST = 2000;
const CONFIG_NAMES = new Set(require('./config-keys.json').keys.filter((k) => k.class === 'config').map((k) => k.name));

const stationDir = ({ home = os.homedir(), env = process.env } = {}) => env.HIMMEL_CONFIG_DIR || path.join(home, '.himmel');
const historyFile = (dir) => path.join(dir, 'state', 'settings-history.jsonl');
const given = (value) => (value === undefined || value === '' ? null : value);
const text = (value) => JSON.stringify(given(value));

function lineOf(change, source, time) {
  const { name, layer, project, keys, wasDefault } = change;
  const line = { id: crypto.randomBytes(6).toString('hex'), time, name, layer, project, source, keys, ...(wasDefault ? { wasDefault } : {}) };
  const both = [text(change.from), text(change.to)];
  if (change.secret || both.some((t) => redact(t) !== t)) return { ...line, secret: given(change.to) === null ? 'removed' : 'replaced' };
  return both.some((t) => t.length > LONGEST) ? { ...line, tooLong: true } : { ...line, from: given(change.from), to: given(change.to) };
}

function turnOver(file, dir) {
  const name = path.join(dir, path.basename(file));
  configAudit().lock(name);
  try {
    if (fs.statSync(file).size >= HALF) fs.renameSync(file, `${file}.1`);
  } finally {
    configAudit().unlock(name);
  }
}

function append(file, body) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const { O_WRONLY, O_APPEND, O_CREAT, O_NOFOLLOW } = fs.constants;
  const fd = fs.openSync(file, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600);
  try {
    fs.fchmodSync(fd, 0o600);
    fs.writeSync(fd, body);
    return fs.fstatSync(fd).size;
  } finally {
    fs.closeSync(fd);
  }
}

function record(changes, dir = stationDir()) {
  const source = process.env.HIMMEL_SETTINGS_SOURCE === 'page' ? 'page' : 'command';
  const time = new Date().toISOString();
  const lines = changes.filter((c) => c.secret || text(c.from) !== text(c.to)).map((c) => `${JSON.stringify(lineOf(c, source, time))}\n`);
  if (lines.length === 0) return;
  const file = historyFile(dir);
  try {
    if (append(file, lines.join('')) >= HALF) turnOver(file, dir);
  } catch (e) {
    console.error(`himmelctl: WARN: the setting is saved, but the history of settings has no line for it: ${e.message}`);
  }
}

function confPlace(link) {
  const dir = path.dirname(path.resolve(link));
  const base = path.basename(link);
  if (base === 'project.conf') return { layer: 'project', project: path.dirname(dir) };
  if (base === 'himmel.conf') return { layer: 'computer', dir };
  return base === 'himmel.conf.local' ? { layer: 'local', dir } : { layer: 'other' };
}

function recordConf(link, before, after, names) {
  const { dir, ...place } = confPlace(link);
  const changed = names.filter((name) => text(before[name]) !== text(after[name]));
  record(changed.map((name) => ({ name, from: before[name], to: after[name], secret: !CONFIG_NAMES.has(name), ...place })), dir);
}

function readLines(file) {
  let all;
  try { all = fs.readFileSync(file, 'utf8'); } catch (e) { if (e.code === 'ENOENT') return []; throw e; }
  return all.split('\n').flatMap((l) => { try { return l ? [JSON.parse(l)] : []; } catch { return []; } });
}

const read = (file = historyFile(stationDir())) => [...readLines(`${file}.1`), ...readLines(file)].reverse();

module.exports = { read, record, recordConf, stationDir };
