#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import process from 'node:process';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';

const WRAPPER = 'guardrail-skip-in-himmel.js';
const MODULE_DIR = path.dirname(fileURLToPath(import.meta.url));

const WIRE_LIB = path.join(MODULE_DIR, '..', 'lib', 'wire-pretooluse-hooks.sh');
const { resolveBash } = createRequire(import.meta.url)('./run-hook-with-bash.js');
const { RUNNER_LIBS } = createRequire(import.meta.url)('./hook-integrity.js');
const trioCache = new Map();
function trioSpecs(anchor, nodePath, bashPath) {
  const args = ['--print-trio', anchor, '--node', String(nodePath), '--bash', String(bashPath)];
  const key = JSON.stringify(args);
  if (!trioCache.has(key)) {
    trioCache.set(key, JSON.parse(execFileSync(resolveBash(), [WIRE_LIB, ...args], { encoding: 'utf8' })));
  }
  return trioCache.get(key);
}

export const GUARDRAILS = trioSpecs('/', 'node', 'bash').map((t) => ({
  basename: `${t.name}.sh`,
  matcher: t.stanza.matcher,
}));

function resolveAnchor() {
  const envRepo = process.env.HIMMEL_REPO;
  if (envRepo) return { repo: path.resolve(envRepo), source: 'HIMMEL_REPO' };
  return { repo: path.resolve(path.join(MODULE_DIR, '..', '..')), source: 'self-checkout' };
}

function resolveAuditAnchor(ctx = {}) {
  if (ctx.repoRoot) return { repo: path.resolve(ctx.repoRoot), source: 'ctx.repoRoot' };
  return { repo: path.resolve(path.join(MODULE_DIR, '..', '..')), source: 'self-checkout' };
}

function repoRoot() {
  return resolveAnchor().repo;
}

function settingsPath() {
  return process.env.CLAUDE_USER_SETTINGS || path.join(os.homedir(), '.claude', 'settings.json');
}

function parseArgs(argv) {
  const args = { _: [] };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--node' || arg === '--bash' || arg === '--stamp') {
      if (i + 1 >= argv.length) throw new Error(`${arg} requires a value`);
      args[arg.slice(2)] = argv[i + 1];
      i += 1;
    } else if (arg === '--json') {
      args.json = true;
    } else {
      args._.push(arg);
    }
  }
  return args;
}

function readSettings(file) {
  const text = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '{}';
  return { text, data: JSON.parse(text || '{}') };
}

function ensureHookRoot(data) {
  if (!data.hooks || typeof data.hooks !== 'object' || Array.isArray(data.hooks)) data.hooks = {};
  if (!Array.isArray(data.hooks.PreToolUse)) data.hooks.PreToolUse = [];
  return data.hooks.PreToolUse;
}

function hookGroups(data) {
  const groups = data?.hooks?.PreToolUse;
  return Array.isArray(groups) ? groups : [];
}

function isOwnedHook(hook, basename) {
  const command = hook?.command;
  if (typeof command !== 'string') return false;
  if (!command.includes(WRAPPER)) return false;
  return basename ? command.includes(basename) : true;
}

function commandFor({ nodePath, bashPath, himmelRepo, basename }) {
  const spec = trioSpecs(path.join(himmelRepo), nodePath, bashPath).find((t) => `${t.name}.sh` === basename);
  if (!spec) throw new Error(`not a trio guardrail: ${basename}`);
  return spec.cmd;
}

function desiredHook(opts, guardrail) {
  return {
    type: 'command',
    command: commandFor({ ...opts, basename: guardrail.basename }),
  };
}

function installData(data, opts) {
  const groups = ensureHookRoot(data);

  for (const guardrail of GUARDRAILS) {
    let homeGroup = null;
    for (const group of groups) {
      if (!Array.isArray(group.hooks)) continue;
      const kept = [];
      for (const hook of group.hooks) {
        if (isOwnedHook(hook, guardrail.basename)) {
          if (!homeGroup) homeGroup = group;
        } else {
          kept.push(hook);
        }
      }
      group.hooks = kept;
    }

    let targetGroup = homeGroup
      || groups.find((group) => group.matcher === guardrail.matcher && Array.isArray(group.hooks));
    if (!targetGroup) {
      targetGroup = { matcher: guardrail.matcher, hooks: [] };
      groups.push(targetGroup);
    }
    targetGroup.hooks.push(desiredHook(opts, guardrail));
  }

  data.hooks.PreToolUse = groups.filter((group) => !Array.isArray(group.hooks) || group.hooks.length > 0);
  return data;
}

function removeData(data) {
  const groups = hookGroups(data);
  for (const group of groups) {
    if (!Array.isArray(group.hooks)) continue;
    group.hooks = group.hooks.filter((hook) => !isOwnedHook(hook));
  }
  if (data?.hooks && Array.isArray(data.hooks.PreToolUse)) {
    data.hooks.PreToolUse = data.hooks.PreToolUse.filter((group) => !Array.isArray(group.hooks) || group.hooks.length > 0);
  }
  return data;
}

function stringify(data) {
  return `${JSON.stringify(data, null, 2)}\n`;
}

function backupPath(file, stamp) {
  const base = `${file}.${stamp}.bak`;
  if (!fs.existsSync(base)) return base;
  for (let i = 1; ; i += 1) {
    const candidate = `${base}.${i}`;
    if (!fs.existsSync(candidate)) return candidate;
  }
}

function atomicWrite(file, originalText, nextText, stamp) {
  if (nextText === originalText) return { wrote: false, backup: null };

  const dir = path.dirname(file);
  fs.mkdirSync(dir, { recursive: true });
  const backup = backupPath(file, stamp || String(Date.now()));
  const temp = path.join(dir, `${path.basename(file)}.${process.pid}.tmp`);

  if (fs.existsSync(file)) fs.copyFileSync(file, backup);
  fs.writeFileSync(temp, nextText);
  JSON.parse(fs.readFileSync(temp, 'utf8'));
  fs.renameSync(temp, file);
  return { wrote: true, backup };
}

export function detectMode(data) {
  for (const group of hookGroups(data)) {
    if (!Array.isArray(group.hooks)) continue;
    if (group.hooks.some((hook) => isOwnedHook(hook))) return 'global';
  }
  return 'project';
}

export function install(data, opts) {
  return installData(data, opts);
}

export function remove(data) {
  return removeData(data);
}

function requireAbsolute(name, value) {
  if (!value) throw new Error(`--${name} is required`);
  if (!path.isAbsolute(value)) throw new Error(`--${name} must be absolute`);
}

function nodeResolves(data) {
  for (const group of hookGroups(data)) {
    if (!Array.isArray(group.hooks)) continue;
    for (const hook of group.hooks) {
      if (!isOwnedHook(hook)) continue;
      const command = hook.command.replace(/^GUARDRAIL_BASH="[^"]*"\s+/, '');
      const match = command.match(/^"([^"]+)"/);
      if (match) return fs.existsSync(match[1]);
    }
  }
  return false;
}

const GENERATED_COMMAND_RE = /^GUARDRAIL_BASH="([^"]*)"\s+"([^"]*)"\s+"([^"]*)"\s+"([^"]*)"\s*$/;

function parseGeneratedCommand(hook) {
  if (!hook || hook.type !== 'command' || typeof hook.command !== 'string') return null;
  const match = hook.command.match(GENERATED_COMMAND_RE);
  if (!match) return null;
  const [, bashPath, nodePath, wrapperPath, scriptPath] = match;
  return { bashPath, nodePath, wrapperPath, scriptPath };
}

function ownsGuardrail(parsed, guardrail) {
  return Boolean(parsed)
    && path.basename(parsed.wrapperPath) === WRAPPER
    && path.basename(parsed.scriptPath) === guardrail.basename;
}

function findGuardrailEntries(data, guardrail) {
  const found = [];
  for (const group of hookGroups(data)) {
    if (!Array.isArray(group.hooks)) continue;
    for (const hook of group.hooks) {
      const parsed = parseGeneratedCommand(hook);
      if (ownsGuardrail(parsed, guardrail)) found.push({ hook, matcher: group.matcher, parsed });
    }
  }
  return found;
}

function referencesGuardrailIdentity(hook, guardrail) {
  if (!hook || hook.type !== 'command' || typeof hook.command !== 'string') return false;
  const quoted = [...hook.command.matchAll(/"([^"]*)"/g)].map((m) => m[1]);
  const hasWrapper = quoted.some((q) => path.basename(q) === WRAPPER);
  const hasScript = quoted.some((q) => path.basename(q) === guardrail.basename);
  return hasWrapper && hasScript;
}

function findNonCanonicalEntries(data, guardrail) {
  const found = [];
  for (const group of hookGroups(data)) {
    if (!Array.isArray(group.hooks)) continue;
    for (const hook of group.hooks) {
      if (ownsGuardrail(parseGeneratedCommand(hook), guardrail)) continue;
      if (referencesGuardrailIdentity(hook, guardrail)) found.push({ hook, matcher: group.matcher });
    }
  }
  return found;
}

function isReadableFile(p) {
  let stat;
  try {
    stat = fs.statSync(p);
  } catch (_e) {
    return false;
  }
  if (!stat.isFile()) return false;
  try {
    fs.accessSync(p, fs.constants.R_OK);
  } catch (_e) {
    return false;
  }
  return true;
}

function isRunnableExecutable(p) {
  if (!isReadableFile(p)) return false;
  try {
    fs.accessSync(p, fs.constants.X_OK);
  } catch (_e) {
    return false;
  }
  return true;
}

function isSaneContentFile(p) {
  if (!isReadableFile(p)) return false;
  try {
    return fs.readFileSync(p, 'utf8').trim().length > 0;
  } catch (_e) {
    return false;
  }
}

function sha256(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

function readGitDir(repo) {
  const dotGit = path.join(repo, '.git');
  let stat;
  try {
    stat = fs.statSync(dotGit);
  } catch (_e) {
    return null;
  }
  if (stat.isDirectory()) return dotGit;
  if (!stat.isFile()) return null;
  try {
    const text = fs.readFileSync(dotGit, 'utf8').trim();
    const match = text.match(/^gitdir:\s*(.+)$/i);
    if (!match) return null;
    return path.resolve(repo, match[1]);
  } catch (_e) {
    return null;
  }
}

function resolveCommonDir(gitDir) {
  try {
    const text = fs.readFileSync(path.join(gitDir, 'commondir'), 'utf8').trim();
    return path.resolve(gitDir, text);
  } catch (_e) {
    return gitDir;
  }
}

const KNOWN_GIT_EXTENSIONS = new Set([
  'objectformat',
  'refstorage',
  'worktreeconfig',
  'preciousobjects',
  'partialclone',
  'compatobjectformat',
]);

const GIT_EXTENSION_VALUES = {
  refstorage: ['files', 'reftable'],
  compatobjectformat: ['sha1', 'sha256'],
  worktreeconfig: 'bool',
  preciousobjects: 'bool',
  partialclone: 'nonempty',
};
const GIT_BOOL_LITERALS = new Set(['true', 'false', 'yes', 'no', 'on', 'off', '1', '0']);
function validExtensionValue(key, raw) {
  const spec = GIT_EXTENSION_VALUES[key];
  if (!spec) return true;
  const v = raw.trim().replace(/^"|"$/g, '');
  if (spec === 'bool') return GIT_BOOL_LITERALS.has(v.toLowerCase());
  if (spec === 'nonempty') return v.length > 0;
  return spec.includes(v);
}
function valueIsWellFormed(v) {
  if (!v.includes('"') && !v.includes('\\') && !v.includes(';') && !v.includes('#')) return true;
  return /^\s*"[^"\\]*"\s*$/.test(v);
}
function configuredObjectByteWidth(commonDir) {
  let text;
  try {
    text = fs.readFileSync(path.join(commonDir, 'config'), 'utf8');
  } catch (e) {
    return e.code === 'ENOENT' ? 20 : null;
  }
  let section = null;
  let version = 0;
  let versionMalformed = false;
  let malformed = false;
  const extensions = new Map();
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith('#') || line.startsWith(';')) continue;
    const sec = line.match(/^\[([^\]]*)\]$/);
    if (sec) {
      const bareHeader = sec[1].match(/^([A-Za-z0-9.-]+)$/);
      const subHeader = sec[1].match(/^([A-Za-z0-9.-]+)[ \t]+"((?:[^"\\\n]|\\.)*)"$/);
      if (bareHeader) {
        const name = bareHeader[1].toLowerCase();
        if (name.startsWith('extensions.')) malformed = true;
        else section = name;
      } else if (subHeader) {
        if (subHeader[1].toLowerCase() === 'extensions') malformed = true;
        else section = null;
      } else {
        malformed = true;
      }
      continue;
    }
    if (!section) {
      const oosKv = line.match(/^([A-Za-z][A-Za-z0-9-]*)\s*=\s*(.*)$/);
      if (oosKv) {
        if (!valueIsWellFormed(oosKv[2])) malformed = true;
      } else if (!/^[A-Za-z][A-Za-z0-9-]*$/.test(line)) {
        malformed = true;
      }
      continue;
    }
    const kv = line.match(/^([A-Za-z][A-Za-z0-9-]*)\s*=\s*(.*)$/);
    if (kv) {
      const key = kv[1].toLowerCase();
      if (!valueIsWellFormed(kv[2])) {
        malformed = true;
        continue;
      }
      if (section === 'core' && key === 'repositoryformatversion') {
        const v = kv[2].trim();
        if (/^\d+$/.test(v)) version = Number(v);
        else versionMalformed = true;
      } else if (section === 'extensions') {
        extensions.set(key, kv[2]);
      }
      continue;
    }
    const bare = line.match(/^([A-Za-z][A-Za-z0-9-]*)$/);
    if (bare) {
      const bkey = bare[1].toLowerCase();
      if (section === 'extensions') extensions.set(bkey, 'true');
      else if (section === 'core' && bkey === 'repositoryformatversion') versionMalformed = true;
      continue;
    }
    malformed = true;
  }
  if (malformed) return null;
  if (versionMalformed) return null;
  if (version > 1) return null;
  if (version === 0) return extensions.size > 0 ? null : 20;
  for (const key of extensions.keys()) {
    if (!KNOWN_GIT_EXTENSIONS.has(key)) return null;
  }
  for (const [key, raw] of extensions) {
    if (!validExtensionValue(key, raw)) return null;
  }
  if (!extensions.has('objectformat')) return 20;
  const objectFormat = extensions.get('objectformat').trim().replace(/^"|"$/g, '').toLowerCase();
  if (objectFormat === 'sha256') return 32;
  if (objectFormat === 'sha1') return 20;
  return null;
}

function readPackedRef(commonDir, ref) {
  try {
    const lines = fs.readFileSync(path.join(commonDir, 'packed-refs'), 'utf8').split(/\r?\n/);
    for (const line of lines) {
      if (!line || line.startsWith('#') || line.startsWith('^')) continue;
      const [oid, name] = line.split(' ');
      if (name === ref && hashAlgoForOid(oid)) return oid;
    }
  } catch (_e) {
  }
  return null;
}

export function readHeadOid(gitDir, commonDir) {
  let head;
  try {
    head = fs.readFileSync(path.join(gitDir, 'HEAD'), 'utf8').trim();
  } catch (_e) {
    return null;
  }
  if (hashAlgoForOid(head)) return head;
  const match = head.match(/^ref:\s*(.+)$/);
  if (!match) return null;
  const ref = match[1];
  try {
    const oid = fs.readFileSync(path.join(commonDir, ref), 'utf8').trim();
    if (hashAlgoForOid(oid)) return oid;
  } catch (_e) {
    return readPackedRef(commonDir, ref);
  }
  return null;
}

function readLooseObject(commonDir, oid) {
  if (!hashAlgoForOid(oid)) return null;
  const objectPath = path.join(commonDir, 'objects', oid.slice(0, 2), oid.slice(2));
  let inflated;
  try {
    inflated = zlib.inflateSync(fs.readFileSync(objectPath));
  } catch (_e) {
    return null;
  }
  const nul = inflated.indexOf(0);
  if (nul < 0) return null;
  const header = inflated.subarray(0, nul).toString('utf8');
  const [type] = header.split(' ');
  return { type, body: inflated.subarray(nul + 1) };
}

function readUint32BE(buf, off) {
  return (buf[off] * 0x1000000) + ((buf[off + 1] << 16) + (buf[off + 2] << 8) + buf[off + 3]);
}

function readUint64BE(buf, off) {
  return readUint32BE(buf, off) * 0x100000000 + readUint32BE(buf, off + 4);
}

const PACK_IDX_MAGIC = [0xff, 0x74, 0x4f, 0x63];
const PACK_TYPE_NAMES = { 1: 'commit', 2: 'tree', 3: 'blob', 4: 'tag' };

export function findPackOffset(idx, oidHex) {
  if (idx.length < 1032) return null;
  if (idx[0] !== PACK_IDX_MAGIC[0] || idx[1] !== PACK_IDX_MAGIC[1] || idx[2] !== PACK_IDX_MAGIC[2] || idx[3] !== PACK_IDX_MAGIC[3]) return null;
  if (readUint32BE(idx, 4) !== 2) return null;
  const width = oidByteWidth(oidHex);
  if (!width) return null;
  const fanoutOff = 8;
  const total = readUint32BE(idx, fanoutOff + 255 * 4);
  if (total === 0) return null;
  const oidsOff = fanoutOff + 256 * 4;
  const crcsOff = oidsOff + total * width;
  const offsOff = crcsOff + total * 4;
  const largeOff = offsOff + total * 4;
  if (largeOff > idx.length) return null;
  const oid = Buffer.from(oidHex, 'hex');
  const firstByte = oid[0];
  const lo = firstByte === 0 ? 0 : readUint32BE(idx, fanoutOff + (firstByte - 1) * 4);
  const hi = readUint32BE(idx, fanoutOff + firstByte * 4);
  if (hi > total || lo > hi) return null;
  let left = lo;
  let right = hi;
  while (left < right) {
    const mid = (left + right) >>> 1;
    const cmp = idx.compare(oid, 0, width, oidsOff + mid * width, oidsOff + mid * width + width);
    if (cmp === 0) {
      let off = readUint32BE(idx, offsOff + mid * 4);
      if (off & 0x80000000) {
        const largeIdx = off & 0x7fffffff;
        if (largeOff + largeIdx * 8 + 8 > idx.length) return null;
        off = readUint64BE(idx, largeOff + largeIdx * 8);
      }
      return off;
    }
    if (cmp < 0) left = mid + 1;
    else right = mid;
  }
  return null;
}

const MAX_OBJECT_SIZE = 0xffffffff;

function decodeSizeVarint(buf, p) {
  let value = 0;
  let mult = 1;
  for (let count = 1; ; count++) {
    if (p >= buf.length) return null;
    const b = buf[p++];
    value += (b & 0x7f) * mult;
    if (count > 10 || value > MAX_OBJECT_SIZE) return null;
    if (!(b & 0x80)) break;
    mult *= 0x80;
  }
  return { value, next: p };
}

export function applyDelta(base, delta) {
  let p = 0;
  const baseHdr = decodeSizeVarint(delta, p);
  if (!baseHdr) return null;
  const baseSize = baseHdr.value;
  p = baseHdr.next;
  if (baseSize !== base.length) return null;
  const targetHdr = decodeSizeVarint(delta, p);
  if (!targetHdr) return null;
  const targetSize = targetHdr.value;
  p = targetHdr.next;
  const chunks = [];
  while (p < delta.length) {
    const op = delta[p++];
    if (op & 0x80) {
      let cpOff = 0;
      if (op & 0x01) cpOff += delta[p++];
      if (op & 0x02) cpOff += delta[p++] * 0x100;
      if (op & 0x04) cpOff += delta[p++] * 0x10000;
      if (op & 0x08) cpOff += delta[p++] * 0x1000000;
      let cpSize = 0;
      /* oxlint-disable oxc/bad-bitwise-operator -- disjoint byte assembly (bits
         0-7/8-15/16-23), |= is correct here; ||= would short-circuit after the
         first nonzero byte and silently drop high-order size bits */
      if (op & 0x10) cpSize |= delta[p++];
      if (op & 0x20) cpSize |= delta[p++] << 8;
      if (op & 0x40) cpSize |= delta[p++] << 16;
      /* oxlint-enable oxc/bad-bitwise-operator */
      if (p > delta.length) return null;
      if (cpSize === 0) cpSize = 0x10000;
      if (!Number.isFinite(cpOff) || !Number.isFinite(cpSize) ||
          cpOff < 0 || cpSize < 0 || cpOff + cpSize > base.length) {
        return null;
      }
      chunks.push(base.subarray(cpOff, cpOff + cpSize));
    } else if (op > 0) {
      if (p + op > delta.length) return null;
      chunks.push(delta.subarray(p, p + op));
      p += op;
    } else {
      return null;
    }
  }
  const out = Buffer.concat(chunks);
  return out.length === targetSize ? out : null;
}

const MAX_DELTA_DEPTH = 64;

function readPackEntry(commonDir, pack, idx, off, depth = 0, lookup, oidWidth) {
  if (depth > MAX_DELTA_DEPTH) return null;
  let b = pack[off];
  const type = (b >> 4) & 7;
  let p = off + 1;
  while (b & 0x80) { b = pack[p++]; }
  const dataStart = p;
  if (type === 6) {
    b = pack[dataStart];
    p = dataStart + 1;
    let negOff = b & 0x7f;
    let count = 1;
    while (b & 0x80) {
      if (p >= pack.length) return null;
      b = pack[p++];
      if (++count > 10) return null;
      negOff = (negOff + 1) * 0x80 + (b & 0x7f);
    }
    if (!(negOff > 0) || negOff > off) return null;
    let delta;
    try { delta = zlib.inflateSync(pack.subarray(p)); } catch (_e) { return null; }
    const base = readPackEntry(commonDir, pack, idx, off - negOff, depth + 1, lookup, oidWidth);
    if (!base) return null;
    const body = applyDelta(base.body, delta);
    return body ? { type: base.type, body } : null;
  }
  if (type === 7) {
    if (!oidWidth) return null;
    const baseOid = pack.subarray(dataStart, dataStart + oidWidth).toString('hex');
    let delta;
    try { delta = zlib.inflateSync(pack.subarray(dataStart + oidWidth)); } catch (_e) { return null; }
    const base = readObject(commonDir, baseOid, depth + 1, lookup, oidWidth);
    if (!base) return null;
    const body = applyDelta(base.body, delta);
    return body ? { type: base.type, body } : null;
  }
  const typeName = PACK_TYPE_NAMES[type];
  let body;
  try { body = zlib.inflateSync(pack.subarray(dataStart)); } catch (_e) { return null; }
  return typeName ? { type: typeName, body } : null;
}

function readPackedObject(commonDir, oid, depth = 0, lookup, oidWidth) {
  let entries;
  try {
    entries = fs.readdirSync(path.join(commonDir, 'objects', 'pack'));
  } catch (_e) {
    return null;
  }
  for (const entry of entries) {
    if (!entry.endsWith('.idx')) continue;
    const idxPath = path.join(commonDir, 'objects', 'pack', entry);
    const packPath = `${idxPath.slice(0, -4)}.pack`;
    let idx;
    let pack;
    try {
      let cached = lookup.packCache.get(idxPath);
      if (!cached) {
        cached = { idx: fs.readFileSync(idxPath), pack: fs.readFileSync(packPath) };
        lookup.packCache.set(idxPath, cached);
      }
      idx = cached.idx;
      pack = cached.pack;
    } catch (_e) {
      continue;
    }
    try {
      const off = findPackOffset(idx, oid);
      if (off === null) continue;
      const width = oidWidth || oidByteWidth(oid);
      return readPackEntry(commonDir, pack, idx, off, depth, lookup, width);
    } catch (_e) {
      continue;
    }
  }
  return null;
}

function hashAlgoForOid(oid) {
  if (oid.length === 40 && /^[0-9a-f]{40}$/.test(oid)) return 'sha1';
  if (oid.length === 64 && /^[0-9a-f]{64}$/.test(oid)) return 'sha256';
  return null;
}

function oidByteWidth(oid) {
  if (oid.length === 40 && /^[0-9a-f]{40}$/.test(oid)) return 20;
  if (oid.length === 64 && /^[0-9a-f]{64}$/.test(oid)) return 32;
  return null;
}

function computeGitOid(type, body, algo) {
  return crypto.createHash(algo)
    .update(`${type} ${body.length}\0`, 'utf8')
    .update(body)
    .digest('hex');
}

export function readObject(commonDir, oid, depth = 0, lookup, oidWidth) {
  if (!lookup) lookup = { visited: new Set(), packCache: new Map() };
  if (oidWidth && oidByteWidth(oid) !== oidWidth) return null;
  if (lookup.visited.has(oid)) return null;
  lookup.visited.add(oid);
  const loose = readLooseObject(commonDir, oid);
  const obj = loose || readPackedObject(commonDir, oid, depth, lookup, oidWidth);
  if (obj) {
    const algo = hashAlgoForOid(oid);
    if (!algo || computeGitOid(obj.type, obj.body, algo) !== oid) return null;
  }
  return obj;
}

function commitTreeOid(body, oidWidth) {
  const lineEnd = body.indexOf(10);
  const firstLine = body.subarray(0, lineEnd < 0 ? body.length : lineEnd).toString('utf8');
  const match = firstLine.match(/^tree ([0-9a-f]{40}|[0-9a-f]{64})$/);
  if (!match) return null;
  if (oidWidth && oidByteWidth(match[1]) !== oidWidth) return null;
  return match[1];
}

function findTreeEntry(treeBody, name, oidWidth) {
  if (!oidWidth) return null;
  let i = 0;
  while (i < treeBody.length) {
    const space = treeBody.indexOf(32, i);
    if (space < 0) return null;
    const nul = treeBody.indexOf(0, space + 1);
    if (nul < 0 || nul + 1 + oidWidth > treeBody.length) return null;
    const mode = treeBody.subarray(i, space).toString('utf8');
    const entryName = treeBody.subarray(space + 1, nul).toString('utf8');
    const oid = treeBody.subarray(nul + 1, nul + 1 + oidWidth).toString('hex');
    if (entryName === name) return { mode, oid };
    i = nul + 1 + oidWidth;
  }
  return null;
}

export function sanitizedGitEnv() {
  const env = { ...process.env };
  for (const key of Object.keys(env)) {
    if (key.toUpperCase().startsWith('GIT_') && key.toUpperCase() !== 'GIT_TERMINAL_PROMPT') {
      delete env[key];
    }
  }
  return env;
}

function readHeadBlobFromGit(repo, relativePath) {
  try {
    return {
      ok: true,
      body: execFileSync('git', ['-C', repo, 'show', `HEAD:${relativePath}`], {
        encoding: 'buffer',
        maxBuffer: 10 * 1024 * 1024,
        env: sanitizedGitEnv(),
        stdio: ['ignore', 'pipe', 'ignore'],
      }),
    };
  } catch (_e) {
    return null;
  }
}

export function readHeadBlob(repo, relativePath) {
  const fromGit = readHeadBlobFromGit(repo, relativePath);
  if (fromGit) return fromGit;
  const gitDir = readGitDir(repo);
  if (!gitDir) return { ok: false, reason: 'reference-unavailable' };
  const commonDir = resolveCommonDir(gitDir);
  const headOid = readHeadOid(gitDir, commonDir);
  if (!headOid) return { ok: false, reason: 'reference-unavailable' };
  const oidWidth = configuredObjectByteWidth(commonDir);
  if (!oidWidth) return { ok: false, reason: 'reference-unavailable' };
  if (oidByteWidth(headOid) !== oidWidth) return { ok: false, reason: 'reference-unavailable' };
  const commit = readObject(commonDir, headOid, 0, undefined, oidWidth);
  if (!commit || commit.type !== 'commit') return { ok: false, reason: 'reference-unavailable' };
  let treeOid = commitTreeOid(commit.body, oidWidth);
  if (!treeOid) return { ok: false, reason: 'reference-unavailable' };
  const parts = relativePath.split('/');
  for (let i = 0; i < parts.length; i += 1) {
    const tree = readObject(commonDir, treeOid, 0, undefined, oidWidth);
    if (!tree || tree.type !== 'tree') return { ok: false, reason: 'reference-unavailable' };
    const entry = findTreeEntry(tree.body, parts[i], oidWidth);
    if (!entry) return { ok: false, reason: 'reference-unavailable' };
    if (i === parts.length - 1) {
      const blob = readObject(commonDir, entry.oid, 0, undefined, oidWidth);
      if (!blob || blob.type !== 'blob') return { ok: false, reason: 'reference-unavailable' };
      return { ok: true, body: blob.body };
    }
    treeOid = entry.oid;
  }
  return { ok: false, reason: 'reference-unavailable' };
}

function contentIntegrity(p, anchor, relativePath) {
  const reference = `git:HEAD:${relativePath}`;
  let actual;
  try {
    if (!isReadableFile(p)) throw new Error('unreadable');
    actual = fs.readFileSync(p);
  } catch (_e) {
    return { verdict: 'degraded', reason: 'unreadable', sha256: null, reference, referenceSha256: null };
  }
  const actualSha = sha256(actual);
  const blob = readHeadBlob(anchor.repo, relativePath);
  if (!blob.ok) {
    return { verdict: 'degraded', reason: blob.reason, sha256: actualSha, reference, referenceSha256: null };
  }
  const referenceSha = sha256(blob.body);
  return {
    verdict: actualSha === referenceSha ? 'healthy' : 'degraded',
    reason: actualSha === referenceSha ? 'matches-git-object' : 'content-mismatch',
    sha256: actualSha,
    reference,
    referenceSha256: referenceSha,
  };
}

function missingIntegrity(relativePath) {
  return { verdict: 'degraded', reason: 'missing-path', sha256: null, reference: `git:HEAD:${relativePath}`, referenceSha256: null };
}

function resolvedPath(p) {
  try {
    return fs.realpathSync(p);
  } catch (_e) {
    return path.resolve(p);
  }
}

function pathsMatchAnchor(configuredPath, anchorPath) {
  const a = resolvedPath(configuredPath);
  const b = resolvedPath(anchorPath);
  return a === b;
}

function resolveOwnedEntry(info, guardrail, anchor, auditAnchor) {
  const wrapperRelativePath = `scripts/hooks/${WRAPPER}`;
  const scriptRelativePath = `scripts/hooks/${guardrail.basename}`;
  const anchorWrapperPath = path.join(anchor.repo, 'scripts', 'hooks', WRAPPER);
  const anchorScriptPath = path.join(anchor.repo, 'scripts', 'hooks', guardrail.basename);
  const auditWrapperPath = path.join(auditAnchor.repo, 'scripts', 'hooks', WRAPPER);
  const auditScriptPath = path.join(auditAnchor.repo, 'scripts', 'hooks', guardrail.basename);
  return {
    matcher: info.matcher ?? null,
    matcherMatches: (info.matcher ?? null) === guardrail.matcher,
    bashPath: info.parsed.bashPath,
    bashResolves: isRunnableExecutable(info.parsed.bashPath),
    nodePath: info.parsed.nodePath,
    nodeResolves: isRunnableExecutable(info.parsed.nodePath),
    wrapperPath: info.parsed.wrapperPath,
    wrapperResolves: isSaneContentFile(info.parsed.wrapperPath),
    anchorWrapperPath,
    wrapperMatchesAnchor: pathsMatchAnchor(info.parsed.wrapperPath, anchorWrapperPath),
    auditWrapperPath,
    wrapperMatchesAuditAnchor: pathsMatchAnchor(info.parsed.wrapperPath, auditWrapperPath),
    wrapperIntegrity: contentIntegrity(info.parsed.wrapperPath, anchor, wrapperRelativePath),
    wrapperLibIntegrity: RUNNER_LIBS.map((rel) => {
      const relativePath = `scripts/hooks/${rel}`;
      const wrapperDir = path.dirname(resolvedPath(info.parsed.wrapperPath));
      const libPath = path.join(wrapperDir, rel);
      const integrity = contentIntegrity(libPath, anchor, relativePath);
      if (integrity.verdict === 'healthy' && resolvedPath(libPath) !== path.join(wrapperDir, rel)) {
        return { relativePath, ...integrity, verdict: 'degraded', reason: 'resolves-elsewhere' };
      }
      return { relativePath, ...integrity };
    }),
    scriptPath: info.parsed.scriptPath,
    scriptResolves: isSaneContentFile(info.parsed.scriptPath),
    anchorScriptPath,
    scriptMatchesAnchor: pathsMatchAnchor(info.parsed.scriptPath, anchorScriptPath),
    auditScriptPath,
    scriptMatchesAuditAnchor: pathsMatchAnchor(info.parsed.scriptPath, auditScriptPath),
    scriptIntegrity: contentIntegrity(info.parsed.scriptPath, anchor, scriptRelativePath),
  };
}

export function statusDetail(data, ctx = {}) {
  const mode = detectMode(data);
  const anchor = resolveAnchor();
  const auditAnchor = resolveAuditAnchor(ctx);
  const anchorMatchesAudit = pathsMatchAnchor(anchor.repo, auditAnchor.repo);
  const hooks = GUARDRAILS.map((guardrail) => {
    const found = findGuardrailEntries(data, guardrail);
    const nonCanonical = findNonCanonicalEntries(data, guardrail);
    const wrapperRelativePath = `scripts/hooks/${WRAPPER}`;
    const scriptRelativePath = `scripts/hooks/${guardrail.basename}`;
    const entry = {
      basename: guardrail.basename,
      matcher: null,
      expectedMatcher: guardrail.matcher,
      matcherMatches: false,
      present: found.length > 0,
      entryCount: found.length,
      bashPath: null,
      bashResolves: false,
      nodePath: null,
      nodeResolves: false,
      wrapperPath: null,
      wrapperResolves: false,
      anchorWrapperPath: path.join(anchor.repo, 'scripts', 'hooks', WRAPPER),
      wrapperMatchesAnchor: false,
      auditWrapperPath: path.join(auditAnchor.repo, 'scripts', 'hooks', WRAPPER),
      wrapperMatchesAuditAnchor: false,
      wrapperIntegrity: missingIntegrity(wrapperRelativePath),
      wrapperLibIntegrity: RUNNER_LIBS.map((rel) => ({ relativePath: `scripts/hooks/${rel}`, ...missingIntegrity(`scripts/hooks/${rel}`) })),
      scriptPath: null,
      scriptResolves: false,
      anchorScriptPath: path.join(anchor.repo, 'scripts', 'hooks', guardrail.basename),
      scriptMatchesAnchor: false,
      auditScriptPath: path.join(auditAnchor.repo, 'scripts', 'hooks', guardrail.basename),
      scriptMatchesAuditAnchor: false,
      scriptIntegrity: missingIntegrity(scriptRelativePath),
      duplicates: [],
      nonCanonicalCount: nonCanonical.length,
      nonCanonical: nonCanonical.map((info) => ({ matcher: info.matcher ?? null, command: info.hook.command })),
    };
    if (found.length > 0) {
      const primary = resolveOwnedEntry(found[0], guardrail, anchor, auditAnchor);
      entry.matcher = primary.matcher;
      entry.matcherMatches = primary.matcherMatches;
      entry.bashPath = primary.bashPath;
      entry.bashResolves = primary.bashResolves;
      entry.nodePath = primary.nodePath;
      entry.nodeResolves = primary.nodeResolves;
      entry.wrapperPath = primary.wrapperPath;
      entry.wrapperResolves = primary.wrapperResolves;
      entry.wrapperMatchesAnchor = primary.wrapperMatchesAnchor;
      entry.wrapperMatchesAuditAnchor = primary.wrapperMatchesAuditAnchor;
      entry.wrapperIntegrity = primary.wrapperIntegrity;
      entry.wrapperLibIntegrity = primary.wrapperLibIntegrity;
      entry.scriptPath = primary.scriptPath;
      entry.scriptResolves = primary.scriptResolves;
      entry.scriptMatchesAnchor = primary.scriptMatchesAnchor;
      entry.scriptMatchesAuditAnchor = primary.scriptMatchesAuditAnchor;
      entry.scriptIntegrity = primary.scriptIntegrity;
      entry.duplicates = found.slice(1).map((info) => resolveOwnedEntry(info, guardrail, anchor, auditAnchor));
    }
    return entry;
  });
  const complete = mode === 'global' && hooks.every((h) => (
    h.entryCount === 1 && h.nonCanonicalCount === 0
      && h.matcherMatches && h.bashResolves && h.nodeResolves && h.wrapperResolves && h.scriptResolves
      && h.wrapperMatchesAnchor && h.scriptMatchesAnchor
  ));
  const contentIntegrityComplete = hooks.every((h) => h.wrapperIntegrity.verdict === 'healthy' && h.scriptIntegrity.verdict === 'healthy'
    && h.wrapperLibIntegrity.every((lib) => lib.verdict === 'healthy'));
  const auditAnchorComplete = anchorMatchesAudit && hooks.every((h) => h.wrapperMatchesAuditAnchor && h.scriptMatchesAuditAnchor);
  const attestationComplete = complete && contentIntegrityComplete && auditAnchorComplete;
  return { mode, anchor, auditAnchor, anchorMatchesAudit, complete, contentIntegrityComplete, auditAnchorComplete, attestationComplete, hooks };
}

function run(argv = process.argv.slice(2)) {
  const args = parseArgs(argv);
  const command = args._[0];
  const file = settingsPath();

  if (!['detect', 'install', 'remove', 'status', 'global', 'project'].includes(command)) {
    throw new Error('usage: guardrail-block.mjs detect|install|remove|status|global|project [--node ABS --bash ABS] [--stamp VALUE] [--json]');
  }

  const { text, data } = readSettings(file);

  if (command === 'detect') {
    process.stdout.write(`${detectMode(data)}\n`);
    return;
  }

  if (command === 'status') {
    if (args.json) {
      process.stdout.write(`${JSON.stringify(statusDetail(data))}\n`);
    } else {
      process.stdout.write(`guardrail-mode=${detectMode(data)} node-resolves=${nodeResolves(data) ? 'yes' : 'no'}\n`);
    }
    return;
  }

  let next;
  if (command === 'install' || command === 'global') {
    requireAbsolute('node', args.node);
    requireAbsolute('bash', args.bash);
    next = installData(data, { nodePath: args.node, bashPath: args.bash, himmelRepo: repoRoot() });
  } else {
    next = removeData(data);
  }

  const result = atomicWrite(file, text, stringify(next), args.stamp);
  process.stdout.write(`${command === 'project' ? 'remove' : command}: ${result.wrote ? `updated ${file}` : 'no changes'}\n`);
}

const invoked = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (invoked) {
  try {
    run();
  } catch (e) {
    process.stderr.write(`guardrail-block: ${e.message}\n`);
    process.exit(1);
  }
}
