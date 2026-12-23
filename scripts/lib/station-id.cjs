'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { policyConfigPath } = require('./policy-home.cjs');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const isStationId = (s) => typeof s === 'string' && /^[a-z0-9][a-z0-9-]{0,31}$/.test(s);

function normalizeHost(name) {
  const slug = String(name).split('.')[0].toLowerCase()
    .replace(/[^a-z0-9-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 32).replace(/-+$/, '');
  if (!isStationId(slug)) throw new Error('cannot derive a station id from host name ' + JSON.stringify(name));
  return slug;
}

function station() {
  const file = policyConfigPath();
  let cfg;
  try {
    cfg = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (err) {
    if (err.code === 'ENOENT') return {};
    throw new Error('local config unreadable: ' + file);
  }
  return (cfg && typeof cfg === 'object' && cfg.station && typeof cfg.station === 'object') ? cfg.station : {};
}

function resolve() {
  const id = station().id;
  if (id === undefined || id === null || id === '') return { id: normalizeHost(os.hostname()), source: 'hostname' };
  if (!isStationId(id)) throw new Error('configured station id is not a valid station slug: ' + JSON.stringify(id));
  return { id, source: 'config.json' };
}

const stationId = () => resolve().id;

function t3File() {
  return path.join(process.env.T3CODE_HOME || path.join(process.env.HOME || os.homedir(), '.t3'), 'userdata', 'environment-id');
}

function t3Binding() {
  const configured = station().t3_environment_id ?? null;
  if (configured !== null && !UUID.test(String(configured))) {
    throw new Error('configured .station.t3_environment_id is not a lowercase UUID');
  }
  const file = t3File();
  let actual = null;
  if (fs.existsSync(file)) {
    let text;
    try { text = fs.readFileSync(file, 'utf8'); } catch { throw new Error('T3 environment-id unreadable: ' + file); }
    text = text.replace(/\n$/, '');
    if (!UUID.test(text)) throw new Error('T3 environment-id malformed: ' + file);
    actual = text;
  }
  let state = 'absent';
  if (actual !== null) state = configured === null ? 'unbound' : (configured === actual ? 'bound' : 'mismatch');
  return { actual, configured, state };
}

function peer() {
  const p = station().peer;
  if (p === undefined || p === null) return null;
  if (!isStationId(p.id)) throw new Error('.station.peer.id is not a valid station slug');
  if (!UUID.test(String(p.t3_environment_id))) throw new Error('.station.peer.t3_environment_id is not a lowercase UUID');
  if (p.id === stationId()) throw new Error('.station.peer.id equals the local station id');
  return { id: p.id, t3_environment_id: p.t3_environment_id };
}

const BIND_HINT = (id) => 'bind with: set .station.t3_environment_id in ~/.himmel/config.json on ' + id
  + ' to the content of ~/.t3/userdata/environment-id';

module.exports = { stationId, normalizeHost, isStationId, t3Binding, peer, resolve, BIND_HINT };

if (require.main === module) {
  const [cmd, flag, extra] = process.argv.slice(2);
  if (cmd !== 'id' || (flag !== undefined && flag !== '--source') || extra !== undefined) {
    process.stderr.write('usage: station-id.cjs id [--source]\n');
    process.exit(2);
  }
  try {
    const r = resolve();
    if (flag === undefined) {
      process.stdout.write(r.id + '\n');
    } else {
      const b = t3Binding();
      const a8 = b.actual && b.actual.slice(0, 8);
      const c8 = b.configured && b.configured.slice(0, 8);
      let t3;
      if (b.state === 'bound') t3 = 't3 ' + a8 + ' bound';
      else if (b.state === 'unbound') t3 = 't3 ' + a8 + ' unbound';
      else if (b.state === 'mismatch') t3 = 't3 MISMATCH: config ' + c8 + ', T3 ' + a8;
      else t3 = c8 ? 't3 absent, config ' + c8 + ' set' : 't3 absent';
      process.stdout.write(r.id + ' (' + r.source + '; ' + t3 + ')\n');
      if (b.state === 'mismatch') process.stderr.write(BIND_HINT(r.id) + '\n');
    }
  } catch (err) {
    process.stderr.write(err.message + '\n');
    process.exit(2);
  }
}
