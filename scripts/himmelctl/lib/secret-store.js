'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const manifest = require('./secrets-manifest.json');
const behaviourConfig = require('./behaviour-config.js');
const settingsHistory = require('./settings-history.js');
const configNames = new Set(require('./config-keys.json').keys.filter((k) => k.class === 'config' && !k.envOnly).map((k) => k.name));

const PLACEHOLDER = /^(?:<.*>|your[_-].*|changeme|change[_-]me|xxx+|todo|replace[_-]?me)$/i;
const KEY_RE = /^[A-Za-z_][A-Za-z0-9_]*$/;
const MCP_REL = ['.config', 'himmel', 'mcp-secrets'];

class SecretStoreError extends Error {}
const refuse = (msg) => { throw new SecretStoreError(msg); };

const CONFIG_SETTINGS = [
  { name: 'JIRA_EMAIL', obtain: 'The Atlassian account email the JIRA_API_TOKEN was created under.', feature: 'core', required: 'optional', collect: 'file', validate: 'email', store: 'himmel-conf', legacy: 'himmel-env' },
  { name: 'JIRA_PROJECT_KEY', obtain: 'The key prefix of your Jira project: the capital letters before the dash in an issue key.', feature: 'core', required: 'optional', collect: 'file', validate: 'project-key', store: 'himmel-conf', legacy: 'project-env' },
];
const entryOf = (name) => manifest.secrets.find((s) => s.name === name) || manifest.stationSecrets.find((s) => s.name === name && s.store) || CONFIG_SETTINGS.find((s) => s.name === name);
const confSetting = (name) => name === 'JIRA_BASE_URL' || CONFIG_SETTINGS.some((s) => s.name === name);
const legacyStore = (e) => (e.store === 'himmel-conf' ? e.legacy : e.store);

const RULES = {
  'https-host': (v) => { try { const u = new URL(v); return u.protocol === 'https:' && u.hostname.length > 0; } catch { return false; } },
  email: (v) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v),
  'token-nonempty': (v) => v.length > 0 && !/\s/.test(v),
  'project-key': (v) => /^[A-Z][A-Z0-9]+$/.test(v),
  'telegram-token': (v) => /^\d+:[A-Za-z0-9_-]{35}$/.test(v),
};

function unwritable(v) {
  return /[\r\n\0#]/.test(v) || /^["']/.test(v) || v !== v.trim();
}

const SHELL_META = /[$`;\\&|<>()'"\s]/;

function validate(name, value) {
  const e = entryOf(name);
  if (!e) return { ok: false, rule: 'known-secret' };
  if (typeof value !== 'string') return { ok: false, rule: 'string' };
  if (unwritable(value)) return { ok: false, rule: 'single-line' };
  if (SHELL_META.test(value)) return { ok: false, rule: 'shell-safe' };
  const rule = RULES[e.validate];
  if (!rule) return { ok: false, rule: e.validate };
  return rule(value) ? { ok: true } : { ok: false, rule: e.validate };
}

function telegramEnv(ctx) {
  const o = (ctx.env || {}).TELEGRAM_ENV;
  if (o) return /^~\//.test(o) ? path.join(ctx.home, o.slice(2)) : o;
  return path.join(ctx.home, '.claude', 'channels', 'telegram', '.env');
}
function envAnchor(root) {
  try {
    const m = /^gitdir:\s*(.+?)\s*$/m.exec(fs.readFileSync(path.join(root, '.git'), 'utf8'));
    if (!m) return root;
    const gitdir = path.resolve(root, m[1]);
    const common = path.resolve(gitdir, fs.readFileSync(path.join(gitdir, 'commondir'), 'utf8').trim());
    return path.basename(common) === '.git' ? path.dirname(common) : root;
  } catch { return root; }
}
function storeFile(storeId, ctx) {
  switch (storeId) {
    case 'himmel-env': return path.join(envAnchor(ctx.himmelRoot), '.env');
    case 'project-env': return path.join(envAnchor(ctx.projectRoot), '.env');
    case 'bridge-env': return telegramEnv(ctx);
    default: return null;
  }
}
const mcpDir = (ctx) => path.join(ctx.home, ...MCP_REL);
const storePaths = (ctx) => ['himmel-env', 'project-env', 'bridge-env'].map((s) => storeFile(s, ctx));

function readEnvKey(file, key) {
  let raw;
  try { raw = fs.readFileSync(file, 'utf8'); } catch (e) { if (e.code === 'ENOENT') return ''; throw e; }
  for (const line of raw.split(/\r?\n/)) {
    const m = /^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/.exec(line);
    if (m && m[1] === key) return m[2].replace(/^(["'])(.*)\1$/, '$2');
  }
  return '';
}
const usable = (v) => typeof v === 'string' && v !== '' && !PLACEHOLDER.test(v);

function keyringLib() {
  try { return require('../../lib/resolve-secrets.mjs'); } catch { return null; }
}
function resolveSecrets(root, names, env) {
  const lib = keyringLib();
  return lib ? lib.resolveSecrets(root, names, env) : {};
}
const bridgeKeyOf = (e, ctx) => e.store === 'bridge-env' && e.validate === 'telegram-token' && !(ctx.env || {}).TELEGRAM_ENV;
const keyringStored = (e, ctx) => Boolean(e) && ((e.store === 'himmel-env' && e.validate === 'token-nonempty') || bridgeKeyOf(e, ctx));
function keyringValue(e, ctx) {
  if (!keyringStored(e, ctx)) return '';
  if (bridgeKeyOf(e, ctx)) return require('./bot-roles.js').bridgeKeyring(e.name, ctx.home ? { ...ctx.env, HOME: ctx.home } : ctx.env);
  return resolveSecrets(ctx.himmelRoot, [e.name], ctx.env)[e.name];
}
const keyringFlags = (name, ctx) => (bridgeKeyOf(entryOf(name), ctx) ? ['--bridge'] : []);
function putKeyring(name, value, ctx) {
  const lib = keyringLib();
  if (!lib || !lib.keyringUnlocked(ctx.himmelRoot, ctx.env)) return false;
  const env = ctx.home ? { ...ctx.env, HOME: ctx.home } : ctx.env;
  if (value === null ? lib.removeSecret(ctx.himmelRoot, name, env, keyringFlags(name, ctx)) : lib.putSecret(ctx.himmelRoot, name, value, env, keyringFlags(name, ctx))) return true;
  return refuse(`the keyring refused the store; nothing was written; run \`himmel-secrets put ${name}\` in a terminal to see why`);
}

function mcpHas(name, ctx) {
  let servers;
  try { servers = fs.readdirSync(mcpDir(ctx)); } catch { return false; }
  return servers.some((s) => { try { return fs.statSync(path.join(mcpDir(ctx), s, name)).size > 0; } catch { return false; } });
}

function fileDetect(name, ctx) {
  if ((entryOf(name) || {}).store === 'model-file') return { status: 'probe', source: 'cmd:whisper_ready' };
  const live = (ctx.env || {})[name];
  if (usable(live)) return { status: 'set', source: 'live-env' };
  const e = entryOf(name);
  if (usable(keyringValue(e, ctx))) return { status: 'set', source: 'keyring' };
  const file = e && storeFile(legacyStore(e), ctx);
  let v = '';
  if (file) {
    v = configNames.has(name) ? behaviourConfig.readConfigVar(name, file, ctx).value : readEnvKey(file, name);
    if (usable(v)) return { status: 'set', source: 'store' };
  }
  if (file && v !== '') return { status: 'placeholder', source: 'store' };
  if (mcpHas(name, ctx)) return { status: 'set', source: 'mcp-store' };
  return { status: 'not-set', source: null };
}

function ownedByMe(st, ctx) {
  const uid = ctx.uid !== undefined ? ctx.uid : (process.getuid ? process.getuid() : st.uid);
  return st.uid === uid;
}
function privateGroup(st, ctx) {
  const gid = ctx.gid !== undefined ? ctx.gid : (process.getgid ? process.getgid() : st.gid);
  if (st.gid !== gid) return false;
  const files = ctx.accountFiles || { group: '/etc/group', passwd: '/etc/passwd' };
  const me = os.userInfo().username;
  try {
    let named = false;
    for (const l of fs.readFileSync(files.group, 'utf8').split('\n')) {
      const f = l.split(':');
      if (Number(f[2]) !== gid) continue;
      if (f[0] === me) named = true;
      if (f[3] && f[3].split(',').some((u) => u && u !== me)) return false;
    }
    if (!named) return false;
    for (const l of fs.readFileSync(files.passwd, 'utf8').split('\n')) {
      const f = l.split(':');
      if (Number(f[3]) === gid && f[0] !== me) return false;
    }
  } catch { return false; }
  return true;
}
function inWorkTree(dir) {
  for (let d = dir; ; d = path.dirname(d)) {
    if (fs.existsSync(path.join(d, '.git'))) return true;
    if (path.dirname(d) === d) return false;
  }
}

function fileWrite(name, value, ctx) {
  const e = entryOf(name);
  const file = e && storeFile(legacyStore(e), ctx);
  if (!file) refuse('secret has no writable file store (card entry)');
  const held = value === null && usable(keyringValue(e, ctx));
  const lib = value === null && !held && keyringStored(e, ctx) && keyringLib();
  if (lib && lib.keyringLocked(ctx.himmelRoot, ctx.env)) refuse('the OS keyring is locked and may hold this key too; unlock it, then retry');
  if (held && !putKeyring(name, null, ctx)) refuse('the OS keyring holds this key and is locked; unlock it, then retry');
  if (value !== null && keyringStored(e, ctx) && putKeyring(name, value, ctx)) {
    if (bridgeKeyOf(e, ctx)) fileEdit(name, null, file, ctx);
    return { ok: true, path: 'the OS keyring (himmel-secrets)', tightened: false };
  }
  if (confSetting(name)) {
    const target = behaviourConfig.readConfigVar(name, undefined, ctx).file;
    const files = value === null ? behaviourConfig.layersSetting(name, file, ctx) : [target];
    const saved = [];
    try {
      for (const config of files) {
        const bytes = value === null ? fs.readFileSync(config) : null;
        behaviourConfig.upsertConfEntries(config, value === null ? [] : [[name, value]], [name], settingsHistory.stationDir(ctx));
        if (bytes) saved.push([config, bytes]);
      }
    } catch (err) {
      const unrestored = [];
      for (const [config, bytes] of saved) {
        try { fs.writeFileSync(fs.realpathSync(config), bytes); } catch { unrestored.push(config); }
      }
      if (unrestored.length) err.message += ` (rollback also failed for ${unrestored.join(', ')})`;
      throw err;
    }
    return { ok: true, path: target, tightened: false, ...(value === null ? { removed: files.length > 0 } : {}) };
  }
  const done = fileEdit(name, value, file, ctx);
  return held ? { ...done, removed: true } : done;
}

function editedLines(existing, name, value) {
  const eol = existing.includes('\r\n') ? '\r\n' : '\n';
  const lines = existing === '' ? [] : existing.split('\n');
  const keyLine = new RegExp('^\\s*(?:export\\s+)?' + name + '\\s*=');
  let placed = false;
  const out = [];
  let matched = false;
  for (const l of lines) {
    if (keyLine.test(l)) {
      matched = true;
      if (value === null) continue;
      if (!placed) { out.push(name + '=' + value + (l.endsWith('\r') ? '\r' : '')); placed = true; } continue; }
    out.push(l);
  }
  if (value === null && !matched) return null;
  if (value !== null && !placed) {
    if (out.length && out[out.length - 1] === '') out.pop();
    out.push(name + '=' + value + (eol === '\r\n' ? '\r' : ''), '');
  }
  return out;
}

function fileEdit(name, value, file, ctx) {
  const dir = path.dirname(file);
  if (value === null && !fs.existsSync(file)) return { ok: true, path: file, tightened: false, removed: false };
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const dst = fs.statSync(dir);
  if (!ownedByMe(dst, ctx)) refuse('store directory is owned by another user');
  if ((dst.mode & 0o002) || ((dst.mode & 0o020) && !privateGroup(dst, ctx))) refuse('store directory is group or world writable');
  if (inWorkTree(dir)) {
    if (typeof ctx.gitCheckIgnore !== 'function') refuse('store sits in a git work tree and no gitignore check was supplied');
    if (ctx.gitCheckIgnore(file) !== true) refuse('store file is not ignored by git (add it to .gitignore first)');
  }
  let existing = '', tightened = false;
  let rfd = null;
  try { rfd = fs.openSync(file, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0)); } catch (err) {
    if (err.code === 'ELOOP') refuse('store file is a symlink');
    if (err.code !== 'ENOENT') throw err;
  }
  if (rfd !== null) {
    try {
      const st = fs.fstatSync(rfd);
      if (!st.isFile()) refuse('store file is not a regular file');
      if (!ownedByMe(st, ctx)) refuse('store file is owned by another user');
      tightened = (st.mode & 0o077) !== 0;
      existing = fs.readFileSync(rfd, 'utf8');
    } finally { fs.closeSync(rfd); }
    if (existing.includes('�')) refuse('store file is not valid UTF-8, refusing to rewrite it');
  }
  const out = editedLines(existing, name, value);
  if (!out) return { ok: true, path: file, tightened: false, removed: false };
  const tmp = path.join(dir, '.' + path.basename(file) + '.' + process.pid + '.' + Math.random().toString(36).slice(2) + '.tmp');
  const flags = fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL | (fs.constants.O_NOFOLLOW || 0);
  const fd = fs.openSync(tmp, flags, 0o600);
  try {
    fs.fchmodSync(fd, 0o600);
    fs.writeFileSync(fd, out.join('\n'));
    fs.fsyncSync(fd);
  } catch (err) {
    fs.closeSync(fd);
    try { fs.unlinkSync(tmp); } catch { }
    throw err;
  }
  fs.closeSync(fd);
  try { fs.renameSync(tmp, file); } catch (err) { try { fs.unlinkSync(tmp); } catch { } throw err; }
  return { ok: true, path: file, tightened, ...(value === null ? { removed: true } : {}) };
}

const backends = { file: { detect: fileDetect, write: fileWrite } };
function registerBackend(id, b) {
  if (!b || typeof b.detect !== 'function' || typeof b.write !== 'function') throw new SecretStoreError('backend needs detect and write');
  backends[id] = b;
}
const backendOf = (ctx) => backends[ctx.backend || 'file'] || refuse('unknown backend');

function detect(name, ctx) { return backendOf(ctx).detect(name, ctx); }

function recorded(name, secret, ctx, result) {
  if (!confSetting(name) && result.removed !== false) settingsHistory.record([{ name, layer: 'key', secret }], settingsHistory.stationDir(ctx));
  return result;
}

function write(name, value, ctx) {
  if (!KEY_RE.test(name)) refuse('secret name is not a valid env key');
  const e = entryOf(name);
  if (!e) refuse('unknown secret');
  if (e.collect !== 'file') refuse('card entry: the wizard shows its status but never collects it');
  const v = validate(name, value);
  if (!v.ok) refuse('value failed rule "' + v.rule + '"');
  return recorded(name, 'replaced', ctx, backendOf(ctx).write(name, value, ctx));
}

function remove(name, ctx) {
  if (!KEY_RE.test(name)) refuse('secret name is not a valid env key');
  const e = entryOf(name);
  if (!e) refuse('unknown secret');
  if (e.collect !== 'file') refuse('card entry: the wizard shows its status but never collects it');
  return recorded(name, 'removed', ctx, backendOf(ctx).write(name, null, ctx));
}

function probePlan(name, values) {
  if (name === 'TELEGRAM_BOT_TOKEN') return { via: 'telegram-getme', host: 'api.telegram.org', needsConsent: false };
  if (/^JIRA_/.test(name)) {
    let host = '';
    try { host = new URL((values || {}).JIRA_BASE_URL).hostname; } catch { }
    return { via: 'jira-cli', host, needsConsent: !/(^|\.)atlassian\.net$/.test(host) };
  }
  return { via: null, host: '', needsConsent: false };
}

module.exports = { CONFIG_SETTINGS, detect, write, remove, validate, probePlan, registerBackend, storePaths, mcpDir, SecretStoreError, PLACEHOLDER };
