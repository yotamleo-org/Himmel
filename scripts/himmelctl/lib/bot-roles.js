'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');

const ROLES = ['main', 'bridge', 'notice', 'relay'];
const ID_RE = /^[0-9]{1,15}$/;

function idFromToken(token) {
  const m = /^([0-9]{1,15}):/.exec(typeof token === 'string' ? token : '');
  return m ? m[1] : '';
}

function roleConflict(candidateId, role, ids) {
  const id = String(candidateId === undefined || candidateId === null ? '' : candidateId);
  const known = ids || {};
  if (!ID_RE.test(id)) return null;
  for (const r of ROLES) {
    if (r === role) continue;
    if (known[r] !== undefined && known[r] !== null && String(known[r]) === id) {
      return { conflictsWith: r, reason: `this bot is already your ${r} bot` };
    }
  }
  const pending = Array.isArray(known.pending) ? known.pending.map(String) : [];
  const own = known[role] === undefined || known[role] === null ? '' : String(known[role]);
  if (pending.includes(id) && own !== id) {
    return { conflictsWith: 'pending', reason: 'this bot is reserved by a setup step that was interrupted' };
  }
  return null;
}

function readEnvKey(file, key) {
  let raw;
  try { raw = fs.readFileSync(file, 'utf8'); } catch (_e) { return ''; }
  for (const line of raw.split(/\r?\n/)) {
    const m = /^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/.exec(line);
    if (m && m[1] === key) return m[2].replace(/^(["'])(.*)\1$/, '$2');
  }
  return '';
}

function bridgeKeyring(key, env) {
  try { return require('../../lib/resolve-secrets.mjs').bridgeKey(key, env); } catch (_e) { return ''; }
}

function homeOf(opts) {
  return opts.home || (opts.env && opts.env.HOME) || os.homedir();
}

function mainEnvFile(opts) {
  const home = homeOf(opts);
  const o = opts.env && opts.env.TELEGRAM_ENV;
  if (o) return /^~\//.test(o) ? path.join(home, o.slice(2)) : o;
  return path.join(home, '.claude', 'channels', 'telegram', '.env');
}

function botsFile(opts) {
  return path.join(homeOf(opts), '.himmel', 'remote-setup', 'bots.json');
}

function readPublished(opts) {
  const out = { bridge: undefined, bridgePublishedAt: undefined, notice: undefined, pending: [] };
  let doc;
  try { doc = JSON.parse(fs.readFileSync(botsFile(opts || {}), 'utf8')); } catch (_e) { return out; }
  if (!doc || typeof doc !== 'object') return out;
  for (const role of ['bridge', 'notice']) {
    const e = doc[role];
    if (!e || typeof e !== 'object' || !ID_RE.test(String(e.id))) continue;
    out[role] = String(e.id);
    if (e.pending === true) out.pending.push(String(e.id));
    if (role === 'bridge' && typeof e.publishedAt === 'string') out.bridgePublishedAt = e.publishedAt;
  }
  return out;
}

function readRoleIds(opts) {
  const o = opts || {};
  const published = readPublished(o);
  const main = idFromToken(bridgeKeyring('TELEGRAM_BOT_TOKEN', { ...(o.env || {}), HOME: homeOf(o) }) || readEnvKey(mainEnvFile(o), 'TELEGRAM_BOT_TOKEN'));
  const relay = o.repoRoot ? idFromToken(readEnvKey(path.join(o.repoRoot, '.env'), 'TELEGRAM_BOT_TOKEN')) : '';
  return {
    main: main || undefined,
    relay: relay || undefined,
    bridge: published.bridge,
    bridgePublishedAt: published.bridgePublishedAt,
    notice: published.notice,
    pending: published.pending,
  };
}

module.exports = { bridgeKeyring, ROLES, idFromToken, roleConflict, readRoleIds, readPublished, mainEnvFile, botsFile };
