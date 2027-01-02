'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { redact } = require('./redact.js');
const configAudit = () => require('../../lib/config-audit.cjs');

const HALF = 256 * 1024;
const LONGEST = 6002;
const CONFIG_NAMES = new Set(require('./config-keys.json').keys.filter((k) => k.class === 'config').map((k) => k.name));

const stationDir = ({ home = os.homedir(), env = process.env } = {}) => env.HIMMEL_CONFIG_DIR || path.join(home, '.himmel');
const historyFile = (dir) => path.join(dir, 'state', 'settings-history.jsonl');
const given = (value) => value ?? null;
const empty = (value) => given(value) === null || value === '';
const text = (value) => JSON.stringify(given(value));

const wordFor = ({ from, to }) => (empty(to) ? 'removed' : empty(from) ? 'saved' : 'replaced');
const idOf = (line) => crypto.createHash('sha256').update(JSON.stringify(line)).digest('hex').slice(0, 12);
const withId = (line) => ({ id: idOf(line), ...line });

function lineOf(change, source, ts) {
  const { name, layer, project, vault, keys, wasDefault } = change;
  const line = { v: 1, ts, host: os.hostname(), source, kind: 'setting', name, layer, project, vault, keys, ...(wasDefault ? { wasDefault } : {}) };
  const both = [text(change.from), text(change.to)];
  if (change.secret || both.some((t) => redact(t) !== t)) return { ...line, secret: change.secret || wordFor(change) };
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
  const ts = new Date().toISOString();
  const lines = changes.filter((c) => c.secret || text(c.from) !== text(c.to)).map((c) => `${JSON.stringify(withId(JSON.parse(JSON.stringify(lineOf(c, source, ts)))))}\n`);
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
  if (base === 'project.conf.local') return { layer: 'project-local', project: path.dirname(dir) };
  if (base === 'himmel.conf') return { layer: 'computer', dir };
  return base === 'himmel.conf.local' ? { layer: 'local', dir } : { layer: 'other' };
}

function recordConf(link, before, after, names, station) {
  const { dir = station, ...place } = confPlace(link);
  const changed = names.map((name) => ({ name, from: before[name] || null, to: after[name] || null })).filter(({ from, to }) => from !== to);
  record(changed.map((c) => ({ ...c, ...(CONFIG_NAMES.has(c.name) ? {} : { secret: wordFor(c) }), ...place })), dir);
}

function readLines(file) {
  let all;
  try { all = fs.readFileSync(file, 'utf8'); } catch (e) { if (e.code === 'ENOENT') return []; throw e; }
  return all.split('\n').flatMap((l) => { try { const { id, ...line } = JSON.parse(l); return id === idOf(line) ? [{ id, ...line }] : []; } catch { return []; } });
}

const read = (file = historyFile(stationDir())) => [...readLines(`${file}.1`), ...readLines(file)].reverse();

function recordKey(name, word) {
  if (!/^[A-Za-z][A-Za-z0-9_:-]{0,63}$/.test(name || '') || redact(name) !== name || !['saved', 'replaced', 'removed'].includes(word)) return false;
  record([{ name, layer: 'key', secret: word }]);
  return true;
}

module.exports = { read, record, recordConf, recordKey, stationDir };

if (require.main === module) {
  const [kind, name, word, ...more] = process.argv.slice(2);
  if (kind !== 'key' || more.length > 0 || !recordKey(name, word)) {
    console.error('usage: settings-history.js key <name of the key, never its value> saved|replaced|removed');
    process.exitCode = 2;
  }
}
