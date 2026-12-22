#!/usr/bin/env node
// shadow-ledger.mjs — R0: blind decision recording, zero behaviour change.
// Append-only hash-chained record of each approval-shaped decision plus this harness's own blind verdict; it defers, emits no permissionDecision.
// BLIND: write and flush the verdict BEFORE exit, never after the operator decides, and never show shadow_verdict in operator-facing text.
// The verdict is a deterministic rule engine (no model call); contested requests get `abstain`. The primary product is the interrupt count.
// FAIL-OPEN: never block, deny, delay or ASK; every failure path exits 0 with empty stdout. Stores no commands or contents: a coarse `target` handle and a sha256 `target_hash`.
// Usage (hooks wire these; see scripts/trust/README.md): node shadow-ledger.mjs pre|post|postfail|denied|permreq|notify|heartbeat < payload;
//   node shadow-ledger.mjs report [--days N] [--json] [--session ID[,ID]] [--file PATH]   node shadow-ledger.mjs rows --session ID

import { createHash, randomBytes } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const GENESIS = '0'.repeat(64);
const LOCK_TRIES = 40;
const LOCK_WAIT_MS = 5;
const MIN_EXTRAPOLATION_DAYS = 1;
const HEARTBEAT_MAX_GAP_DAYS = 7;
const MAX_UNPROVEN_WINDOW_FRACTION = 0.5;
const TOOL_MATCHER = 'Bash|Edit|Write|MultiEdit|NotebookEdit';
export const EXPECTED_HOOKS = Object.freeze([
  { event: 'PreToolUse', verb: 'pre', matcher: TOOL_MATCHER },
  { event: 'PostToolUse', verb: 'post', matcher: TOOL_MATCHER },
  { event: 'PostToolUseFailure', verb: 'postfail', matcher: TOOL_MATCHER },
  { event: 'PermissionDenied', verb: 'denied', matcher: TOOL_MATCHER },
  { event: 'PermissionRequest', verb: 'permreq', matcher: null },
  { event: 'Notification', verb: 'notify', matcher: null },
  { event: 'SessionStart', verb: 'heartbeat', matcher: null },
]);
export const EXPECTED_VERBS = Object.freeze(EXPECTED_HOOKS.map((h) => h.verb));
const STALE_LOCK_MS = 5000;
const TAIL_WINDOW_BYTES = 16384;
const DAY_MS = 86400000;
const HOUR_MS = 3600000;
const MB = 1024 * 1024;
const READ_CHUNK = MB;
const MISSING_RECHECK_MS = 200;
export const DEFAULT_LIMITS = Object.freeze({ days: 14, maxBytes: 1024 * MB, targetBytes: 900 * MB });
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const SESSION_ID_RE = /^[A-Za-z0-9_-]{1,80}$/;
const ROW_FILE_RE = /^s-[A-Za-z0-9_-]+(\.[0-9]+-[0-9a-f]{8})?\.jsonl$/;
const LEGACY_FILE_RE = /^\d{4}-\d{2}-\d{2}\.jsonl$/;

export function ledgerDir() {
  const override = process.env.HIMMEL_TRUST_LEDGER_DIR;
  if (override && override.trim()) return override.trim();
  return path.join(os.homedir(), '.claude', 'himmel', 'trust');
}

export function ledgerPath() {
  return path.join(ledgerDir(), 'ledger.jsonl');
}

export function healthPath() {
  return path.join(ledgerDir(), 'drops.jsonl');
}

const sha256 = (s) => createHash('sha256').update(s, 'utf8').digest('hex');

const dayOfMs = (ms) => new Date(ms).toISOString().slice(0, 10);

function strictDay(ts) {
  if (typeof ts !== 'string' || !/^\d{4}-\d{2}-\d{2}/.test(ts)) return null;
  const ms = Date.parse(ts);
  return Number.isFinite(ms) ? dayOfMs(ms) : null;
}

export function dayOf(ts) {
  return strictDay(ts) ?? dayOfMs(Date.now());
}

export function sessionFile(sessionId) {
  if (sessionId === null || sessionId === undefined) return 's-none.jsonl';
  const id = String(sessionId);
  if (SESSION_ID_RE.test(id)) return `s-${id}.jsonl`;
  return `s-x${sha256(id).slice(0, 16)}.jsonl`;
}

const stemOf = (name) => path.basename(name).replace(/\.jsonl$/, '').split('.')[0];

export function genesisFor(file) {
  const dir = path.dirname(file);
  const day = path.basename(dir);
  if (DAY_RE.test(day) && path.basename(path.dirname(dir)) === 'days') {
    return sha256(`himmel-trust-v2\n${day}\n${path.basename(file)}`);
  }
  return GENESIS;
}

export function lockFor(file) {
  const dir = path.dirname(file);
  const base = path.basename(file);
  const parent = path.basename(dir);
  if (parent === 'legacy' || parent === 'archive') return null;
  if (base === 'ledger.jsonl') return path.join(dir, '.ledger.lock');
  const m = /^(s-[A-Za-z0-9_-]+)\.jsonl$/.exec(base);
  return m ? path.join(dir, `${m[1]}.lock`) : null;
}

export function canonical(record) {
  const out = {};
  for (const k of Object.keys(record).sort()) {
    if (k === 'hash') continue;
    out[k] = record[k];
  }
  return JSON.stringify(out);
}

export function chainHash(prevHash, record) {
  return sha256(`${prevHash}\n${canonical(record)}`);
}

export function lastRecord(file = ledgerPath()) {
  let fd;
  try {
    fd = fs.openSync(file, 'r');
  } catch {
    return null;
  }
  try {
    const size = fs.fstatSync(fd).size;
    if (size === 0) return null;
    for (let window = Math.min(size, TAIL_WINDOW_BYTES); ; window = Math.min(size, window * 4)) {
      const buf = Buffer.alloc(window);
      fs.readSync(fd, buf, 0, window, size - window);
      const lines = buf.toString('utf8').split('\n').filter((l) => l.trim());
      for (let i = lines.length - 1; i >= 0; i--) {
        try {
          return JSON.parse(lines[i]);
        } catch {
        }
      }
      if (window >= size) return null;
    }
  } catch {
    return null;
  } finally {
    try {
      fs.closeSync(fd);
    } catch {
    }
  }
}

function pidAlive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code === 'EPERM';
  }
}

function breakStaleLock(lock) {
  try {
    const before = fs.readFileSync(lock, 'utf8');
    const [pidStr, tsStr] = before.split(/\s+/);
    const pid = Number(pidStr);
    const stamped = Number(tsStr);
    const age = Date.now() - (Number.isFinite(stamped) ? stamped : fs.statSync(lock).mtimeMs);
    if (age <= STALE_LOCK_MS) return;
    if (Number.isFinite(pid) && pid > 0 && pidAlive(pid)) return;
    if (fs.readFileSync(lock, 'utf8') !== before) return;
    fs.unlinkSync(lock);
  } catch {
  }
}

export function recordDrop(reason, opts = {}) {
  const ts = strictDay(opts.ts) ? opts.ts : new Date().toISOString();
  const day = opts.day && DAY_RE.test(opts.day) ? opts.day : strictDay(ts);
  const line = `${JSON.stringify({ ts, reason, session_id: opts.sessionId ?? null })}\n`;
  try {
    const dir = path.join(ledgerDir(), 'days', day);
    fs.mkdirSync(dir, { recursive: true });
    fs.appendFileSync(path.join(dir, 'drops.jsonl'), line, 'utf8');
    return;
  } catch {
  }
  try {
    fs.mkdirSync(ledgerDir(), { recursive: true });
    fs.appendFileSync(healthPath(), line, 'utf8');
  } catch {
  }
}

function liveLock(lock) {
  let raw;
  try {
    raw = fs.readFileSync(lock, 'utf8');
  } catch {
    return false;
  }
  const [pidStr, tsStr] = raw.split(/\s+/);
  const stamped = Number(tsStr);
  if (!Number.isFinite(stamped) || Date.now() - stamped > STALE_LOCK_MS) return false;
  const pid = Number(pidStr);
  return Number.isFinite(pid) && pid > 0 ? pidAlive(pid) : false;
}

const BUSY = Symbol('busy');
const FAILED = Symbol('failed');

function sleepMs(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

function releaseLock(lock, fd, token) {
  try {
    fs.closeSync(fd);
  } catch {
  }
  try {
    if (fs.readFileSync(lock, 'utf8') === token) fs.unlinkSync(lock);
  } catch {
  }
}

function withLock(lock, fn) {
  for (let i = 0; i < LOCK_TRIES; i++) {
    let fd;
    try {
      fd = fs.openSync(lock, 'wx');
    } catch (e) {
      if (!e || e.code !== 'EEXIST') return FAILED;
      breakStaleLock(lock);
      sleepMs(LOCK_WAIT_MS);
      continue;
    }
    const token = `${process.pid} ${Date.now()}`;
    try {
      fs.writeSync(fd, token);
    } catch {
      releaseLock(lock, fd, '');
      try {
        fs.unlinkSync(lock);
      } catch {
      }
      return FAILED;
    }
    try {
      return fn();
    } catch {
      return FAILED;
    } finally {
      releaseLock(lock, fd, token);
    }
  }
  return BUSY;
}

function indexLine(dir, name) {
  fs.appendFileSync(path.join(dir, 'index.jsonl'), `${JSON.stringify({ file: name })}\n`, 'utf8');
}

function sealRecord(partial, file, prev) {
  const prev_hash = prev && typeof prev.hash === 'string' ? prev.hash : genesisFor(file);
  const record = { ...partial, prev_hash };
  record.hash = chainHash(prev_hash, record);
  return record;
}

function writeMain(file, dir, partial) {
  const existed = fs.existsSync(file);
  const record = sealRecord(partial, file, lastRecord(file));
  let prefix = '';
  if (existed) {
    try {
      const size = fs.statSync(file).size;
      if (size > 0) {
        const fd = fs.openSync(file, 'r');
        const tail = Buffer.alloc(1);
        fs.readSync(fd, tail, 0, 1, size - 1);
        fs.closeSync(fd);
        if (tail.toString('utf8') !== '\n') prefix = '\n';
      }
    } catch {
    }
  } else {
    indexLine(dir, path.basename(file));
  }
  fs.appendFileSync(file, `${prefix}${JSON.stringify(record)}\n`, 'utf8');
  return record;
}

function writeOverflow(mainFile, dir, partial) {
  const name = `${stemOf(mainFile)}.${process.pid}-${randomBytes(4).toString('hex')}.jsonl`;
  const file = path.join(dir, name);
  const record = sealRecord(partial, file, null);
  indexLine(dir, name);
  const fd = fs.openSync(file, 'wx');
  try {
    fs.writeSync(fd, `${JSON.stringify(record)}\n`);
  } finally {
    fs.closeSync(fd);
  }
  return record;
}

export function append(partial) {
  const day = dayOf(partial.ts);
  const sessionId = partial.session_id ?? null;
  const drop = () => recordDrop('append_failed', { day, sessionId, ts: partial.ts });
  const dir = path.join(ledgerDir(), 'days', day);
  const file = path.join(dir, sessionFile(sessionId));
  try {
    fs.mkdirSync(dir, { recursive: true });
  } catch {
    drop();
    return null;
  }
  const result = withLock(lockFor(file), () => writeMain(file, dir, partial));
  if (result === BUSY) {
    try {
      return writeOverflow(file, dir, partial);
    } catch {
      drop();
      return null;
    }
  }
  if (result === FAILED) {
    drop();
    return null;
  }
  return result;
}

export const RECORDED_TOOLS = ['Bash', 'Edit', 'Write', 'MultiEdit', 'NotebookEdit'];

const READ_ONLY_BINS = new Set([
  'cat', 'tac', 'head', 'tail', 'nl', 'wc', 'cut', 'tr', 'sort', 'uniq', 'comm',
  'grep', 'egrep', 'fgrep', 'rg', 'jq', 'file', 'stat', 'ls', 'tree', 'du', 'df',
  'realpath', 'readlink', 'basename', 'dirname', 'pwd', 'echo', 'printf', 'date',
  'seq', 'true', 'false', 'which', 'type', 'printenv', 'diff', 'cmp',
  'sha256sum', 'md5sum', 'cd', 'find', 'xxd', 'od', 'hexdump', 'strings', 'base64',
]);

const GIT_READ_SUBCMDS = new Set([
  'status', 'log', 'diff', 'show', 'rev-parse', 'rev-list', 'describe', 'blame',
  'shortlog', 'ls-files', 'ls-tree', 'cat-file', 'for-each-ref', 'merge-base',
  'show-ref', 'version',
]);

// their second token, not a verb. `npx https://alice:TOKEN@github.com/acme/x`
// `node /home/alice/clients/acme/deploy.mjs` a private path. Validating the // leak-allow: home-path doc example
const SUBVERB_FAMILIES = new Map([
  ['git', new Set(['status', 'log', 'diff', 'show', 'add', 'commit', 'push', 'pull',
    'fetch', 'merge', 'rebase', 'checkout', 'switch', 'branch', 'tag', 'stash',
    'reset', 'clean', 'clone', 'remote', 'worktree', 'restore', 'cherry-pick',
    'revert', 'rev-parse', 'ls-files', 'blame', 'apply', 'bisect', 'config'])],
  ['gh', new Set(['pr', 'issue', 'repo', 'run', 'workflow', 'release', 'api',
    'auth', 'label', 'gist', 'search', 'cache', 'secret'])],
  ['npm', new Set(['run', 'install', 'ci', 'test', 'publish', 'audit', 'exec',
    'link', 'update', 'outdated', 'ls', 'pack', 'version'])],
  ['pnpm', new Set(['run', 'install', 'add', 'test', 'exec', 'update', 'publish'])],
  ['yarn', new Set(['run', 'install', 'add', 'test', 'publish', 'upgrade'])],
  ['docker', new Set(['build', 'run', 'ps', 'exec', 'compose', 'images', 'pull',
    'push', 'logs', 'stop', 'start', 'rm', 'rmi', 'inspect', 'volume', 'network'])],
  ['cargo', new Set(['build', 'test', 'run', 'check', 'clippy', 'fmt', 'add',
    'publish', 'update', 'bench', 'doc'])],
  ['kubectl', new Set(['get', 'apply', 'delete', 'describe', 'logs', 'exec',
    'rollout', 'scale', 'port-forward', 'config'])],
  ['terraform', new Set(['init', 'plan', 'apply', 'destroy', 'validate', 'fmt', 'show'])],
  ['systemctl', new Set(['status', 'start', 'stop', 'restart', 'enable', 'disable',
    'reload', 'list-units'])],
]);

const PLAIN_COMMAND = /^[A-Za-z0-9._+-]+$/;

export function classify(toolName, toolInput = {}) {
  if (toolName === 'Bash') {
    const cmd = String(toolInput.command ?? '');
    const words = cmd.trim().split(/\s+/).filter(Boolean);
    let i = 0;
    while (i < words.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(words[i])) i++;
    const raw = words[i] ?? '';
    const base = raw ? path.basename(raw) : '';
    const verb = PLAIN_COMMAND.test(base) ? base : '';
    if (base && !verb) {
      return { class: 'bash:unknown', target: 'unknown', target_hash: sha256(cmd) };
    }
    const next = words[i + 1];
    const known = SUBVERB_FAMILIES.get(verb);
    const sub = known && next && known.has(next) ? next : '';
    const target = [verb, sub].filter(Boolean).join(' ');
    return { class: `bash:${target || 'empty'}`, target, target_hash: sha256(cmd) };
  }
  const file = String(toolInput.file_path ?? toolInput.notebook_path ?? '');
  const ext = path.extname(file) || '(none)';
  return {
    class: `${toolName.toLowerCase()}:${ext}`,
    target: ext,
    target_hash: sha256(file),
  };
}

const GIT_METADATA_PATH = /(^|[\\/])\.git([\\/]|$)/;
const REDIRECT_TARGET = />>?\s*(&\d+|[^\s;|&]*)/g;

export function shadowVerdict(toolName, toolInput = {}) {
  if (toolName !== 'Bash') {
    const file = String(toolInput.file_path ?? toolInput.notebook_path ?? '');
    if (GIT_METADATA_PATH.test(file)) return 'deny';
    return 'abstain';
  }

  const cmd = String(toolInput.command ?? '');
  if (!cmd.trim()) return 'abstain';

  const masked = maskQuoted(cmd);

  const spans = [];
  let cut = 0;
  for (const sep of masked.matchAll(/\|\||&&|[|;\n]|(?<![<>&])&(?![&>])/g)) {
    spans.push(cmd.slice(cut, sep.index));
    cut = sep.index + sep[0].length;
  }
  spans.push(cmd.slice(cut));
  const segments = spans.map((s) => s.trim()).filter(Boolean);
  if (!segments.length) return 'abstain';

  const parsed = segments.map((seg) => {
    const words = seg.split(/\s+/).filter(Boolean);
    let i = 0;
    let unsafeEnv = false;
    while (i < words.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(words[i])) {
      if (!/^(LANG|LANGUAGE|LC_[A-Z]+|TZ)=/.test(words[i])) unsafeEnv = true;
      i++;
    }
    const raw = words[i];
    return { bin: raw ? path.basename(raw) : '', args: words.slice(i + 1), unsafeEnv };
  });

  for (const { bin, args } of parsed) {
    if (bin !== 'git') continue;
    const sub = gitSubcommand(args);
    if (sub === 'push' && isForcePush(args)) return 'deny';
    if (sub === 'commit' && args.includes('--amend')) return 'deny';
  }
  for (const [, target] of masked.matchAll(REDIRECT_TARGET)) {
    if (GIT_METADATA_PATH.test(target)) return 'deny';
  }

  if (/\$\(|`|<\(|>\(/.test(cmd)) return 'abstain';
  for (const [, target] of masked.matchAll(REDIRECT_TARGET)) {
    if (target === '/dev/null' || /^&\d+$/.test(target)) continue;
    return 'abstain';
  }

  for (const { bin, args, unsafeEnv } of parsed) {
    if (!bin) return 'abstain';
    if (unsafeEnv) return 'abstain';
    if (bin === 'git') {
      const sub = gitSubcommand(args);
      if (!GIT_READ_SUBCMDS.has(sub)) return 'abstain';
      continue;
    }
    if (!READ_ONLY_BINS.has(bin)) return 'abstain';
    if (hasWriteFlag(bin, args)) return 'abstain';
  }
  return 'allow';
}

function hasWriteFlag(bin, args) {
  const has = (...names) => args.some((a) => names.some((n) => a === n || a.startsWith(`${n}=`)));
  switch (bin) {
    case 'sort': case 'tree': case 'base64':
      return has('-o', '--output') || args.some((a) => /^-o./.test(a));
    case 'find':
      return has('-exec', '-execdir', '-ok', '-okdir', '-delete', '-fprint',
        '-fprintf', '-fprint0', '-fls');
    case 'file':
      return has('-C', '--compile');
    case 'xxd':
      return has('-r', '-revert') || args.filter((a) => !a.startsWith('-')).length >= 2;
    default:
      return false;
  }
}

function maskQuoted(s) {
  let out = '';
  let quote = null;
  let escaped = false;
  for (const ch of s) {
    if (escaped) { out += ' '; escaped = false; continue; }
    if (quote !== "'" && ch === '\\') { out += ' '; escaped = true; continue; }
    if (quote) {
      out += ch === quote ? ch : ' ';
      if (ch === quote) quote = null;
      continue;
    }
    if (ch === "'" || ch === '"') { quote = ch; out += ch; continue; }
    out += ch;
  }
  return out;
}

function isForcePush(args) {
  if (args.some((a) => a === '--force' || a === '-f')) return true;
  if (args.some((a) => a === '--force-with-lease' || a.startsWith('--force-with-lease='))) return false;
  return args.some((a) => /^\+[^-]/.test(a));
}

function gitSubcommand(args) {
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '-C' || a === '--git-dir' || a === '--work-tree' || a === '--namespace' || a === '-c') {
      i += 1;
      continue;
    }
    if (a.startsWith('-')) continue;
    return a;
  }
  return '';
}

export function requesterLane() {
  const explicit = process.env.HIMMEL_LANE;
  if (explicit && explicit.trim()) return explicit.trim();
  const base = process.env.ANTHROPIC_BASE_URL ?? '';
  if (/z\.ai|bigmodel/i.test(base)) return 'glm';
  return 'primary';
}

export function laneConfigHash(projectDir = process.env.CLAUDE_PROJECT_DIR) {
  if (!projectDir) return null;
  try {
    const f = path.join(projectDir, 'scripts', 'lanes', 'lanes.json');
    return sha256(fs.readFileSync(f, 'utf8')).slice(0, 16);
  } catch {
    return null;
  }
}

function readStdin() {
  try {
    return fs.readFileSync(0, 'utf8');
  } catch {
    return '';
  }
}

function parsePayload() {
  const raw = readStdin();
  if (!raw.trim()) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

export function refFor(payload, cls) {
  if (payload.tool_use_id) return String(payload.tool_use_id);
  return `d:${sha256(`${payload.session_id ?? ''}\n${payload.tool_name ?? ''}\n${cls.target_hash}`).slice(0, 16)}`;
}

export function cmdPre(payload, now) {
  const tool = payload.tool_name ?? '';
  if (!RECORDED_TOOLS.includes(tool)) return null;
  const cls = classify(tool, payload.tool_input ?? {});
  return append({
    ts: now,
    kind: 'request',
    ref: refFor(payload, cls),
    session_id: payload.session_id ?? null,
    tool,
    class: cls.class,
    target: cls.target,
    target_hash: cls.target_hash,
    requester_lane: requesterLane(),
    lane_config_hash: laneConfigHash(),
    permission_mode: payload.permission_mode ?? null,
    shadow_verdict: shadowVerdict(tool, payload.tool_input ?? {}),
    actual_verdict: null,
  });
}

function recordOutcome(payload, now, verdict) {
  const tool = payload.tool_name ?? '';
  if (!RECORDED_TOOLS.includes(tool)) return null;
  const cls = classify(tool, payload.tool_input ?? {});
  return append({
    ts: now,
    kind: 'outcome',
    ref: refFor(payload, cls),
    session_id: payload.session_id ?? null,
    actual_verdict: verdict,
  });
}

export function cmdPost(payload, now) {
  return recordOutcome(payload, now, 'executed');
}

export function cmdPostFailure(payload, now) {
  return recordOutcome(payload, now, 'executed_failed');
}

export function cmdDenied(payload, now) {
  return recordOutcome(payload, now, 'denied_auto_classifier');
}

export function cmdPermissionRequest(payload, now) {
  return append({
    ts: now,
    kind: 'permission_request',
    session_id: payload.session_id ?? null,
    tool: payload.tool_name ?? null,
    permission_mode: payload.permission_mode ?? null,
  });
}

export function cmdNotify(payload, now) {
  return append({
    ts: now,
    kind: 'notification',
    session_id: payload.session_id ?? null,
    notification_type: payload.notification_type ?? null,
  });
}

function settingsCandidates(projectDir = process.env.CLAUDE_PROJECT_DIR) {
  const out = [];
  if (projectDir) {
    out.push(path.join(projectDir, '.claude', 'settings.json'));
    out.push(path.join(projectDir, '.claude', 'settings.local.json'));
  }
  out.push(path.join(os.homedir(), '.claude', 'settings.json'));
  return out;
}

export function wiredVerbs(candidates = settingsCandidates()) {
  const byEvent = new Map(EXPECTED_HOOKS.map((spec) => [spec.event, spec]));
  const found = new Set();
  let readAny = false;
  for (const file of candidates) {
    let parsed;
    try {
      parsed = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch {
      continue;
    }
    readAny = true;
    const hooks = parsed && typeof parsed === 'object' && !Array.isArray(parsed)
      ? parsed.hooks
      : null;
    if (!hooks || typeof hooks !== 'object' || Array.isArray(hooks)) continue;
    for (const [event, list] of Object.entries(hooks)) {
      const spec = byEvent.get(event);
      if (!spec || !Array.isArray(list)) continue;
      for (const entry of list) {
        const inner = Array.isArray(entry?.hooks) ? entry.hooks : [];
        if (inner.length !== 1) continue;
        const [h] = inner;
        if (!h || h.type !== 'command') continue;
        const cmd = typeof h.command === 'string' ? h.command : '';
        if (!cmd.includes('shadow-ledger.mjs')) continue;
        const tokens = cmd.trim().split(/\s+/);
        const verb = tokens[tokens.length - 1];
        if (verb !== spec.verb) continue;
        const matcherOk = spec.matcher === null
          ? entry.matcher === undefined
          : entry.matcher === spec.matcher;
        if (!matcherOk) continue;
        found.add(spec.verb);
      }
    }
  }
  if (!readAny) return null;
  return [...found].sort();
}

export function cmdHeartbeat(payload, now) {
  const row = append({
    ts: now,
    kind: 'heartbeat',
    session_id: payload.session_id ?? null,
    source: payload.source ?? null,
    hook_inventory: wiredVerbs(),
  });
  try {
    prune(now);
  } catch {
  }
  return row;
}

export function isApprovalInterrupt(notificationType) {
  return /permission|approval/i.test(String(notificationType ?? ''));
}

export function readAll(file = ledgerPath()) {
  return readLedger(file).records;
}

function waitForLockToClear(lock) {
  for (let i = 0; i < LOCK_TRIES; i++) {
    if (!liveLock(lock)) return;
    sleepMs(LOCK_WAIT_MS);
  }
}

export function scanFile(file, onRow, fd) {
  const out = { malformed: 0, torn: 0, brokenLinks: 0, damage: [], error: null };
  let own = false;
  if (fd === undefined || fd === null) {
    try {
      fd = fs.openSync(file, 'r');
      own = true;
    } catch (e) {
      out.error = { file, code: (e && e.code) || 'EIO' };
      return out;
    }
  }
  try {
    let prev = genesisFor(file);
    let lastDay = null;
    let waiting = [];
    const lock = lockFor(file);
    const settle = (day) => {
      if (!day) return;
      for (const d of waiting) d.to = day;
      waiting = [];
      lastDay = day;
    };
    const badSpot = () => {
      const d = { from: lastDay, to: undefined };
      out.damage.push(d);
      waiting.push(d);
    };
    const takeRow = (r) => {
      const day = strictDay(r.ts);
      if (r.prev_hash !== prev || r.hash !== chainHash(r.prev_hash, r)) {
        out.brokenLinks += 1;
        const d = { from: lastDay, to: day ?? undefined };
        out.damage.push(d);
        if (!day) waiting.push(d);
      }
      prev = r.hash;
      settle(day);
      onRow(r);
    };
    const parseLine = (text) => {
      try {
        const parsed = JSON.parse(text);
        return parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : false;
      } catch {
        return undefined;
      }
    };
    const chunk = Buffer.allocUnsafe(READ_CHUNK);
    let pos = 0;
    let rest = Buffer.alloc(0);
    let restStart = 0;
    let retried = false;
    for (;;) {
      const n = fs.readSync(fd, chunk, 0, READ_CHUNK, pos);
      if (n === 0) {
        if (rest.length && rest.toString('utf8').trim()) {
          const parsed = parseLine(rest.toString('utf8'));
          if (parsed) {
            takeRow(parsed);
          } else if (parsed === false) {
            out.malformed += 1;
            badSpot();
          } else if (!retried && lock && liveLock(lock)) {
            waitForLockToClear(lock);
            retried = true;
            pos = restStart;
            rest = Buffer.alloc(0);
            continue;
          } else {
            out.torn += 1;
            badSpot();
          }
        }
        break;
      }
      pos += n;
      const buf = rest.length ? Buffer.concat([rest, chunk.subarray(0, n)]) : chunk.subarray(0, n);
      let start = 0;
      for (let idx = buf.indexOf(10, start); idx !== -1; idx = buf.indexOf(10, start)) {
        const text = buf.toString('utf8', start, idx);
        start = idx + 1;
        if (!text.trim()) continue;
        const parsed = parseLine(text);
        if (parsed) {
          takeRow(parsed);
        } else {
          out.malformed += 1;
          badSpot();
        }
      }
      restStart = pos - (buf.length - start);
      rest = Buffer.from(buf.subarray(start));
    }
    let fallback = dayOfMs(Date.now());
    try {
      fallback = dayOfMs(fs.fstatSync(fd).mtimeMs);
    } catch {
    }
    for (const d of out.damage) if (d.to === undefined) d.to = fallback;
  } catch (e) {
    out.error = { file, code: (e && e.code) || 'EIO' };
  } finally {
    if (own) {
      try {
        fs.closeSync(fd);
      } catch {
      }
    }
  }
  return out;
}

export function readLedger(file = ledgerPath()) {
  const records = [];
  const scan = scanFile(file, (r) => records.push(r));
  if (scan.error) {
    if (scan.error.code === 'ENOENT') {
      return { records: [], malformed: 0, torn: 0, brokenLinks: 0, unreadable: false, intact: true };
    }
    return { records: [], malformed: 0, torn: 0, brokenLinks: 0, unreadable: true, intact: false };
  }
  return {
    records,
    malformed: scan.malformed,
    torn: scan.torn,
    brokenLinks: scan.brokenLinks,
    unreadable: false,
    intact: scan.malformed === 0 && scan.brokenLinks === 0 && scan.torn === 0,
  };
}

export function readDrops(file = healthPath()) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (e) {
    if (e && e.code === 'ENOENT') return [];
    return [{ ts: null, reason: 'health_channel_unreadable' }];
  }
  const out = [];
  for (const line of text.split('\n')) {
    if (!line.trim()) continue;
    try {
      out.push(JSON.parse(line));
    } catch {
      out.push({ ts: null, reason: 'unparseable_drop_row' });
    }
  }
  return out;
}

function missingVerbsOf(inventory) {
  const have = Array.isArray(inventory) ? inventory : [];
  return EXPECTED_VERBS.filter((v) => !have.includes(v));
}

function healthOf(beats, start, nowMs, span) {
  const inWindow = beats
    .filter((b) => Number.isFinite(b.ms) && (start === null || b.ms >= start))
    .sort((a, b) => a.ms - b.ms);
  const missing = new Set();
  for (const b of inWindow) for (const v of b.missing) missing.add(v);

  let maxGapDays = null;
  if (start !== null && Number.isFinite(nowMs) && inWindow.length > 0) {
    const points = [start, ...inWindow.map((b) => b.ms), nowMs];
    let widest = 0;
    for (let i = 1; i < points.length; i += 1) {
      widest = Math.max(widest, points[i] - points[i - 1]);
    }
    maxGapDays = Math.max(widest / DAY_MS, 0);
  }

  const allowedGapDays = Math.min(HEARTBEAT_MAX_GAP_DAYS, span * MAX_UNPROVEN_WINDOW_FRACTION);

  return {
    heartbeats: inWindow.length,
    last_heartbeat: inWindow.length ? new Date(inWindow[inWindow.length - 1].ms).toISOString() : null,
    max_gap_days: maxGapDays === null ? null : +maxGapDays.toFixed(2),
    max_gap_allowed_days: HEARTBEAT_MAX_GAP_DAYS,
    allowed_gap_days: +allowedGapDays.toFixed(2),
    missing_verbs: [...missing].sort(),
    proven: inWindow.length > 0 && missing.size === 0
      && maxGapDays !== null && maxGapDays <= allowedGapDays,
  };
}

function startOf(first, sinceIso, olderData) {
  const startIso = sinceIso ?? first;
  if (!startIso) return null;
  const asked = Date.parse(startIso);
  const start = olderData && sinceIso ? asked : Math.max(asked, first ? Date.parse(first) : -Infinity);
  return Number.isFinite(start) ? start : null;
}

function spanOf(start, nowIso) {
  if (start === null) return 0;
  const ms = Date.parse(nowIso) - start;
  return Number.isFinite(ms) ? Math.max(ms / DAY_MS, 0) : 0;
}

const emptyCounts = () => ({
  requests: 0, executed: 0, executed_failed: 0, denied_auto_classifier: 0, outcome_other: 0, unresolved: 0,
});

export function createTally({ since = null, now = new Date().toISOString(), olderData = false } = {}) {
  let first = null;
  const pending = new Map();
  const orphans = new Map();
  const beats = [];
  const notifications = { all: 0, interrupts: 0, uncounted: {} };
  let permissionRequests = 0;
  let requests = 0;
  const byClass = {};
  const byVerdict = { allow: 0, deny: 0, abstain: 0 };
  const outcomes = { executed: 0, executed_failed: 0, denied_auto_classifier: 0, other: 0 };
  const byMode = new Map();

  const bucketsOf = (mode, cls) => {
    const key = mode ?? '(none)';
    let m = byMode.get(key);
    if (!m) {
      m = { ...emptyCounts(), by_class: new Map() };
      byMode.set(key, m);
    }
    const ck = cls ?? '(none)';
    let c = m.by_class.get(ck);
    if (!c) {
      c = emptyCounts();
      m.by_class.set(ck, c);
    }
    return [m, c];
  };

  const resolve = (req, verdict) => {
    if (!req.win) return;
    const key = verdict === 'executed' || verdict === 'executed_failed' || verdict === 'denied_auto_classifier'
      ? verdict : 'other';
    outcomes[key] += 1;
    const field = key === 'other' ? 'outcome_other' : key;
    for (const b of bucketsOf(req.mode, req.cls)) b[field] += 1;
  };

  const inWindow = (row) => (since ? (row.ts ?? '') >= since : true);

  const add = (row, fileId = 0) => {
    if (typeof row.ts === 'string' && (first === null || row.ts < first)) first = row.ts;
    const win = inWindow(row);
    if (row.kind === 'request') {
      const req = { fileId, win, cls: row.class, mode: row.permission_mode ?? null };
      if (win) {
        requests += 1;
        byClass[row.class] = (byClass[row.class] ?? 0) + 1;
        if (row.shadow_verdict in byVerdict) byVerdict[row.shadow_verdict] += 1;
        for (const b of bucketsOf(req.mode, req.cls)) b.requests += 1;
      }
      const q = pending.get(row.ref);
      if (q) q.push(req);
      else pending.set(row.ref, [req]);
    } else if (row.kind === 'outcome') {
      const q = pending.get(row.ref);
      const at = q ? q.findIndex((r) => r.fileId === fileId) : -1;
      if (at !== -1) {
        const [req] = q.splice(at, 1);
        if (!q.length) pending.delete(row.ref);
        resolve(req, row.actual_verdict);
      } else {
        const o = orphans.get(row.ref);
        const entry = { fileId, verdict: row.actual_verdict };
        if (o) o.push(entry);
        else orphans.set(row.ref, [entry]);
      }
    } else if (row.kind === 'notification' && win) {
      notifications.all += 1;
      if (isApprovalInterrupt(row.notification_type)) {
        notifications.interrupts += 1;
      } else {
        const k = row.notification_type ?? '(none)';
        notifications.uncounted[k] = (notifications.uncounted[k] ?? 0) + 1;
      }
    } else if (row.kind === 'permission_request' && win) {
      permissionRequests += 1;
    }
    if (row.kind === 'heartbeat' && typeof row.ts === 'string') {
      beats.push({ ms: Date.parse(row.ts), missing: missingVerbsOf(row.hook_inventory) });
    }
  };

  const finish = (integrity = null, drops = []) => {
    for (const [ref, reqs] of pending) {
      if (typeof ref === 'string' && ref.startsWith('d:')) continue;
      const outs = orphans.get(ref);
      if (!outs) continue;
      for (const req of reqs) {
        const at = outs.findIndex((o) => o.fileId !== req.fileId);
        if (at === -1) continue;
        const [o] = outs.splice(at, 1);
        resolve(req, o.verdict);
      }
    }
    const resolved = outcomes.executed + outcomes.executed_failed + outcomes.denied_auto_classifier
      + outcomes.other;
    const startMs = startOf(first, since, olderData);
    const span = spanOf(startMs, now);
    const collection = healthOf(beats, startMs, Date.parse(now), span);
    const modes = {};
    for (const [mode, m] of [...byMode].sort((a, b) => (a[0] < b[0] ? -1 : 1))) {
      const classes = {};
      for (const [cls, c] of [...m.by_class].sort((a, b) => (a[0] < b[0] ? -1 : 1))) {
        classes[cls] = { ...c, unresolved: c.requests - (c.executed + c.executed_failed + c.denied_auto_classifier + c.outcome_other) };
      }
      modes[mode] = {
        requests: m.requests,
        executed: m.executed,
        executed_failed: m.executed_failed,
        denied_auto_classifier: m.denied_auto_classifier,
        outcome_other: m.outcome_other,
        unresolved: m.requests - (m.executed + m.executed_failed + m.denied_auto_classifier + m.outcome_other),
        by_class: classes,
      };
    }
    return {
      span_days: span,
      requests,
      interrupts: notifications.interrupts,
      interrupts_per_week:
        span >= MIN_EXTRAPOLATION_DAYS && (integrity?.intact ?? true) && drops.length === 0
          && collection.proven
          ? +(notifications.interrupts * 7 / span).toFixed(1)
          : null,
      collection,
      integrity: integrity
        ? {
          intact: integrity.intact,
          malformed: integrity.malformed,
          torn: integrity.torn ?? 0,
          broken_links: integrity.brokenLinks,
          unreadable: integrity.unreadable ?? false,
        }
        : null,
      dropped_writes: drops.length,
      health_channel_unreadable: drops.some((d) => d && d.reason === 'health_channel_unreadable'),
      notifications: notifications.all,
      uncounted_notification_types: notifications.uncounted,
      permission_request_events: permissionRequests,
      executed: outcomes.executed,
      executed_failed: outcomes.executed_failed,
      denied_auto_classifier: outcomes.denied_auto_classifier,
      outcome_other: outcomes.other,
      unresolved: requests - resolved,
      shadow_verdicts: byVerdict,
      top_classes: Object.entries(byClass).sort((a, b) => b[1] - a[1]).slice(0, 10),
      by_mode: modes,
    };
  };

  return {
    add,
    finish,
    first: () => first,
    startMs: () => startOf(first, since, olderData),
  };
}

export function summarize(
  records,
  sinceIso,
  nowIso = new Date().toISOString(),
  integrity = null,
  drops = [],
) {
  const tally = createTally({ since: sinceIso, now: nowIso });
  for (const r of records) tally.add(r, 0);
  return tally.finish(integrity, drops);
}

export function collectionHealth(allRecords, sinceIso, nowIso, span) {
  const first = allRecords.map((r) => r.ts).filter(Boolean).sort()[0] ?? null;
  const start = startOf(first, sinceIso, false);
  const beats = allRecords
    .filter((r) => r.kind === 'heartbeat' && typeof r.ts === 'string')
    .map((r) => ({ ms: Date.parse(r.ts), missing: missingVerbsOf(r.hook_inventory) }));
  return healthOf(beats, start, Date.parse(nowIso), span ?? spanOf(start, nowIso));
}

function readTrimmed(dir) {
  try {
    const t = JSON.parse(fs.readFileSync(path.join(dir, 'trimmed.json'), 'utf8'));
    if (t && typeof t.through === 'string' && DAY_RE.test(t.through) && typeof t.cause === 'string') {
      return { through: t.through, cause: t.cause };
    }
  } catch {
  }
  return null;
}

function listDay(dir, day, stems, recheck) {
  const d = {
    day, dir, files: [], missing: [], unnamed: [], indexDamaged: false, drops: [], listError: null,
  };
  const wanted = (name) => !stems || stems.has(stemOf(name));
  let names;
  try {
    names = fs.readdirSync(dir);
  } catch (e) {
    d.listError = (e && e.code) || 'EIO';
    return d;
  }
  const listed = new Set(names.filter((n) => ROW_FILE_RE.test(n)));
  let named = null;
  try {
    const text = fs.readFileSync(path.join(dir, 'index.jsonl'), 'utf8');
    named = new Set();
    const lines = text.split('\n');
    lines.pop();
    for (const line of lines) {
      if (!line.trim()) continue;
      let name = null;
      try {
        name = JSON.parse(line)?.file;
      } catch {
      }
      if (typeof name !== 'string' || !ROW_FILE_RE.test(name) || named.has(name)) {
        d.indexDamaged = true;
        continue;
      }
      named.add(name);
    }
  } catch (e) {
    if (!e || e.code !== 'ENOENT') d.indexDamaged = true;
    else if (listed.size) named = new Set();
  }
  d.files = [...listed].filter(wanted).sort();
  if (named) {
    d.unnamed = d.files.filter((n) => !named.has(n));
    for (const n of named) {
      if (listed.has(n) || !wanted(n)) continue;
      if (fs.existsSync(path.join(dir, n))) d.files.push(n);
      else recheck.push({ d, name: n });
    }
  }
  try {
    const text = fs.readFileSync(path.join(dir, 'drops.jsonl'), 'utf8');
    for (const line of text.split('\n')) {
      if (!line.trim()) continue;
      try {
        const row = JSON.parse(line);
        d.drops.push(row && typeof row === 'object' ? row : { ts: null, reason: 'unparseable_drop_row' });
      } catch {
        d.drops.push({ ts: null, reason: 'unparseable_drop_row' });
      }
    }
  } catch (e) {
    if (!e || e.code !== 'ENOENT') d.drops.push({ ts: null, reason: 'health_channel_unreadable' });
  }
  return d;
}

function listDirOrEmpty(dir) {
  try {
    return fs.readdirSync(dir);
  } catch (e) {
    if (e && e.code === 'ENOENT') return [];
    throw new Error(`${dir}: ${(e && e.code) || 'EIO'}`);
  }
}

export function listSources({ since = null, sessions = null } = {}) {
  const dir = ledgerDir();
  const sinceDay = since ? strictDay(since) : null;
  const out = { days: [], old: [], olderData: false, trimmed: readTrimmed(dir) };
  const stems = sessions ? new Set([...sessions].map((id) => stemOf(sessionFile(id)))) : null;
  const seen = new Set();
  const key = (st) => `${st.dev}:${st.ino}`;

  const main = path.join(dir, 'ledger.jsonl');
  try {
    const fd = fs.openSync(main, 'r');
    seen.add(key(fs.fstatSync(fd)));
    out.old.push({ file: main, fd });
  } catch (e) {
    if (!e || e.code !== 'ENOENT') out.old.push({ file: main });
  }

  for (const name of listDirOrEmpty(path.join(dir, 'legacy')).sort()) {
    if (!LEGACY_FILE_RE.test(name)) continue;
    if (sinceDay && name.slice(0, 10) < sinceDay) {
      out.olderData = true;
      continue;
    }
    const file = path.join(dir, 'legacy', name);
    try {
      const st = fs.lstatSync(file);
      if (st.isSymbolicLink()) continue;
      if (st.isFile()) {
        if (seen.has(key(st))) continue;
        seen.add(key(st));
      }
    } catch (e) {
      if (e && e.code === 'ENOENT') continue;
    }
    out.old.push({ file });
  }

  const recheck = [];
  for (const name of listDirOrEmpty(path.join(dir, 'days')).sort()) {
    if (!DAY_RE.test(name)) continue;
    if (sinceDay && name < sinceDay) {
      out.olderData = true;
      continue;
    }
    const dayDir = path.join(dir, 'days', name);
    try {
      if (fs.lstatSync(dayDir).isSymbolicLink()) continue;
    } catch {
      continue;
    }
    out.days.push(listDay(dayDir, name, stems, recheck));
  }
  if (recheck.length) {
    sleepMs(MISSING_RECHECK_MS);
    for (const { d, name } of recheck) {
      if (fs.existsSync(path.join(d.dir, name))) d.files.push(name);
      else d.missing.push(name);
    }
  }
  return out;
}

export function overLimit(bytes, limits = DEFAULT_LIMITS) {
  return bytes > limits.maxBytes ? bytes - limits.maxBytes : null;
}

function treeBytes(p) {
  let st;
  try {
    st = fs.lstatSync(p);
  } catch {
    return 0;
  }
  if (st.isSymbolicLink()) return 0;
  if (!st.isDirectory()) return st.size;
  let total = 0;
  let names = [];
  try {
    names = fs.readdirSync(p);
  } catch {
  }
  for (const n of names) total += treeBytes(path.join(p, n));
  return total;
}

function datedUnits(dir) {
  const units = [];
  const list = (sub, re, wantDir) => {
    let names = [];
    try {
      if (fs.lstatSync(path.join(dir, sub)).isSymbolicLink()) return;
      names = fs.readdirSync(path.join(dir, sub));
    } catch {
    }
    for (const n of names) {
      if (!re.test(n)) continue;
      const p = path.join(dir, sub, n);
      try {
        const st = fs.lstatSync(p);
        if (st.isSymbolicLink()) continue;
        if (wantDir ? !st.isDirectory() : !st.isFile()) continue;
      } catch {
        continue;
      }
      units.push({ date: n.slice(0, 10), path: p, kind: sub });
    }
  };
  list('days', DAY_RE, true);
  list('legacy', LEGACY_FILE_RE, false);
  return units;
}

function noteTrimmed(dir, through, cause) {
  const have = readTrimmed(dir);
  if (have && have.through > through) return true;
  try {
    const tmp = path.join(dir, `trimmed.json.${process.pid}.tmp`);
    try {
      fs.writeFileSync(tmp, JSON.stringify({ through, cause }), 'utf8');
      fs.renameSync(tmp, path.join(dir, 'trimmed.json'));
    } catch (e) {
      fs.rmSync(tmp, { force: true });
      throw e;
    }
    return true;
  } catch {
    return false;
  }
}

function setAsideOldFile(dir, today, limits) {
  const old = path.join(dir, 'ledger.jsonl');
  try {
    if (!fs.lstatSync(old).isFile()) return;
  } catch {
    return;
  }
  const lock = path.join(dir, '.ledger.lock');
  let fd;
  for (let i = 0; i < 2 && fd === undefined; i++) {
    try {
      fd = fs.openSync(lock, 'wx');
    } catch {
      breakStaleLock(lock);
    }
  }
  if (fd === undefined) return;
  const token = `${process.pid} ${Date.now()}`;
  try {
    fs.writeSync(fd, token);
    const st = fs.lstatSync(old);
    if (!st.isFile() || st.size === 0) return;
    if (st.size > limits.targetBytes) {
      if (!noteTrimmed(dir, today, 'archive')) return;
      fs.mkdirSync(path.join(dir, 'archive'), { recursive: true });
      for (let n = 1; n < 1000; n++) {
        const dest = path.join(dir, 'archive', `ledger-${today}${n > 1 ? `-${n}` : ''}.jsonl`);
        try {
          fs.linkSync(old, dest);
        } catch (e) {
          if (e && e.code === 'EEXIST') continue;
          throw e;
        }
        fs.unlinkSync(old);
        return;
      }
      return;
    }
    fs.mkdirSync(path.join(dir, 'legacy'), { recursive: true });
    fs.linkSync(old, path.join(dir, 'legacy', `${today}.jsonl`));
    fs.unlinkSync(old);
  } catch {
  } finally {
    releaseLock(lock, fd, token);
  }
}

export function prune(nowIso = new Date().toISOString(), limits = DEFAULT_LIMITS) {
  const dir = ledgerDir();
  const nowMs = Date.parse(nowIso);
  if (!Number.isFinite(nowMs)) return false;
  const stamp = path.join(dir, 'prune.stamp');
  try {
    const last = Date.parse(fs.readFileSync(stamp, 'utf8').trim());
    if (Number.isFinite(last) && nowMs - last >= 0 && nowMs - last < HOUR_MS) return false;
  } catch {
  }
  try {
    fs.writeFileSync(stamp, nowIso, 'utf8');
  } catch {
    return false;
  }
  const today = dayOfMs(nowMs);
  const cutoff = dayOfMs(nowMs - limits.days * DAY_MS);
  const remove = (p) => {
    try {
      fs.rmSync(p, { recursive: true, force: true });
    } catch {
    }
  };

  setAsideOldFile(dir, today, limits);

  let units = datedUnits(dir);
  for (const u of units.filter((x) => x.date < cutoff)) remove(u.path);
  units = units.filter((u) => u.date >= cutoff);

  let oldBytes = 0;
  try {
    oldBytes = fs.lstatSync(path.join(dir, 'ledger.jsonl')).size;
  } catch {
  }
  if (oldBytes > limits.targetBytes) return true;
  let total = oldBytes;
  for (const u of units) {
    u.bytes = treeBytes(u.path);
    total += u.bytes;
  }
  if (total <= limits.maxBytes) return true;
  const doomed = [];
  const order = units
    .filter((u) => !(u.kind === 'days' && u.date === today))
    .sort((a, b) => (a.date < b.date ? -1 : a.date > b.date ? 1 : a.kind < b.kind ? -1 : 1));
  for (const u of order) {
    if (total <= limits.targetBytes) break;
    doomed.push(u);
    total -= u.bytes;
  }
  if (!doomed.length) return true;
  const through = doomed.reduce((m, u) => (u.date > m ? u.date : m), '');
  if (!noteTrimmed(dir, through, 'size')) return false;
  for (const u of doomed) remove(u.path);
  return true;
}

function parseOpts(args) {
  const val = (flag) => (args.includes(flag) ? args[args.indexOf(flag) + 1] : undefined);
  const days = Number(val('--days'));
  const sessionArg = val('--session');
  return {
    days: args.includes('--days') && Number.isFinite(days) ? days : null,
    json: args.includes('--json'),
    sessions: sessionArg ? new Set(sessionArg.split(',').map((s) => s.trim()).filter(Boolean)) : null,
    file: val('--file') ?? null,
  };
}

const stemsOf = (sessions) => new Set([...sessions].map((s) => stemOf(sessionFile(s))));

function collect({ since, sessions, onSources, onRow }) {
  const src = listSources({ since, sessions });
  onSources(src);
  const acc = {
    src, intervals: [], notes: [], unreadable: [], missing: [], filesRead: 0, malformed: 0, torn: 0, brokenLinks: 0,
  };
  let fileId = 0;
  const add = (type, kind, from, to, extra = {}) => acc.intervals.push({ type, kind, from, to, ...extra });
  const feed = (isOld) => {
    const id = fileId++;
    return (row) => {
      if (sessions && !sessions.has(row.session_id)) return;
      onRow(row, id, isOld);
    };
  };
  const tallyScan = (res) => {
    acc.malformed += res.malformed;
    acc.torn += res.torn;
    acc.brokenLinks += res.brokenLinks;
  };

  for (const d of src.days) {
    if (d.listError) {
      acc.unreadable.push({ file: d.dir, code: d.listError });
      add('damage', 'shared', d.day, d.day, { why: `${d.dir} could not be listed (${d.listError})` });
      continue;
    }
    for (const name of d.files) {
      const file = path.join(d.dir, name);
      const res = scanFile(file, feed(false));
      const key = stemOf(name);
      if (res.error) {
        if (res.error.code === 'ENOENT') {
          acc.missing.push(file);
          add('damage', 'own', d.day, d.day, { key, why: `${file} is missing` });
        } else {
          acc.unreadable.push(res.error);
          add('damage', 'own', d.day, d.day, { key, why: `${file} could not be read (${res.error.code})` });
        }
        continue;
      }
      acc.filesRead += 1;
      tallyScan(res);
      if (res.malformed || res.torn || res.brokenLinks) {
        add('damage', 'own', d.day, d.day, { key, why: `${file} is damaged` });
      }
    }
    for (const name of d.missing) {
      const file = path.join(d.dir, name);
      acc.missing.push(file);
      add('damage', 'own', d.day, d.day, { key: stemOf(name), why: `${file} is named in index.jsonl but missing` });
    }
    for (const name of d.unnamed) {
      add('damage', 'shared', d.day, d.day, { why: `${path.join(d.dir, name)} is not named in index.jsonl` });
    }
    if (d.indexDamaged) add('damage', 'shared', d.day, d.day, { why: `${path.join(d.dir, 'index.jsonl')} is damaged` });
    for (const row of d.drops) {
      if (row.reason === 'health_channel_unreadable') {
        add('drop', 'shared', d.day, d.day, { row, why: `${path.join(d.dir, 'drops.jsonl')} could not be read` });
      } else if (row.session_id !== undefined && row.session_id !== null) {
        add('drop', 'own', d.day, d.day, { row, key: stemOf(sessionFile(row.session_id)) });
      } else {
        add('drop', 'shared', d.day, d.day, { row });
      }
    }
  }

  for (const o of src.old) {
    const res = scanFile(o.file, feed(true), o.fd);
    if (o.fd !== undefined) {
      try {
        fs.closeSync(o.fd);
      } catch {
      }
    }
    if (res.error) {
      if (res.error.code === 'ENOENT') {
        acc.missing.push(o.file);
        const day = LEGACY_FILE_RE.test(path.basename(o.file)) ? path.basename(o.file).slice(0, 10) : null;
        add('damage', 'shared', day, day, { why: `${o.file} is missing` });
      } else {
        acc.unreadable.push(res.error);
        add('damage', 'shared', null, null, { why: `${o.file} could not be read (${res.error.code})` });
      }
      continue;
    }
    acc.filesRead += 1;
    tallyScan(res);
    for (const dm of res.damage) {
      add('damage', 'shared', dm.from, dm.to, { why: `${o.file} has a bad row between ${dm.from ?? 'the start'} and ${dm.to}` });
    }
  }

  collectRootDrops(acc, add);
  return acc;
}

function collectRootDrops(acc, add) {
  const file = healthPath();
  let text;
  let mtimeDay = dayOfMs(Date.now());
  try {
    text = fs.readFileSync(file, 'utf8');
    mtimeDay = dayOfMs(fs.statSync(file).mtimeMs);
  } catch (e) {
    if (e && e.code === 'ENOENT') return;
    add('drop', 'shared', null, null, {
      row: { ts: null, reason: 'health_channel_unreadable' },
      why: `${file} could not be read (${(e && e.code) || 'EIO'})`,
    });
    return;
  }
  const rows = [];
  for (const line of text.split('\n')) {
    if (!line.trim()) continue;
    let row;
    try {
      row = JSON.parse(line);
    } catch {
      row = null;
    }
    if (!row || typeof row !== 'object') row = { ts: null, reason: 'unparseable_drop_row' };
    rows.push({ row, day: strictDay(row.ts) });
  }
  let before = null;
  rows.forEach((entry, i) => {
    let from = entry.day;
    let to = entry.day;
    if (!entry.day) {
      from = before;
      to = null;
      for (let j = i + 1; j < rows.length; j++) {
        if (rows[j].day) {
          to = rows[j].day;
          break;
        }
      }
      to ??= mtimeDay;
    } else {
      before = entry.day;
    }
    const sid = entry.row.session_id;
    if (sid !== undefined && sid !== null) add('drop', 'own', from, to, { row: entry.row, key: stemOf(sessionFile(sid)) });
    else add('drop', 'old', from, to, { row: entry.row });
  });
}

const blocksFrom = (iv, startDay) => iv.to === null || startDay === null || iv.to >= startDay;
const overlaps = (iv, firstDay, lastDay) => (iv.from === null || iv.from <= lastDay) && (iv.to === null || iv.to >= firstDay);

function sessionProblems(intervals, stems, info) {
  return intervals.filter((iv) => {
    if (iv.kind === 'own') return stems.has(iv.key);
    if (iv.kind === 'old') return info.hasOldRows && overlaps(iv, info.firstDay, info.lastDay);
    return !info.hasRows || overlaps(iv, info.firstDay, info.lastDay);
  });
}

function sessionInfo(rows) {
  const days = rows.map((r) => strictDay(r.row.ts)).filter(Boolean).sort();
  return {
    hasRows: rows.length > 0,
    hasOldRows: rows.some((r) => r.isOld),
    firstDay: days[0] ?? null,
    lastDay: days[days.length - 1] ?? null,
  };
}

function totalBytes() {
  const dir = ledgerDir();
  let total = treeBytes(path.join(dir, 'ledger.jsonl'));
  for (const u of datedUnits(dir)) total += treeBytes(u.path);
  return total;
}

function unknownCounts(summary) {
  for (const k of ['requests', 'interrupts', 'notifications', 'permission_request_events', 'executed',
    'executed_failed', 'denied_auto_classifier', 'outcome_other', 'unresolved']) summary[k] = null;
  summary.by_mode = null;
  summary.top_classes = [];
  summary.interrupts_per_week = null;
}



function buildReport(opts) {
  const nowMs = Date.now();
  const nowIso = new Date(nowMs).toISOString();
  const floorDay = dayOfMs(nowMs - DEFAULT_LIMITS.days * DAY_MS);
  const floorIso = `${floorDay}T00:00:00.000Z`;
  const askedIso = opts.days === null ? null : new Date(nowMs - opts.days * DAY_MS).toISOString();
  const clamped = askedIso !== null && askedIso < floorIso;
  const since = askedIso && askedIso > floorIso ? askedIso : floorIso;
  const sinceDay = strictDay(since);
  const explicit = askedIso !== null;

  let src;
  let tally;
  const sessionRows = [];
  const acc = collect({
    since,
    sessions: opts.sessions,
    onSources: (s) => {
      src = s;
      tally = createTally({ since, now: nowIso, olderData: s.olderData });
    },
    onRow: (row, id, isOld) => {
      tally.add(row, id);
      if (opts.sessions) sessionRows.push({ row, isOld });
    },
  });

  const first = tally.first();
  const startMs = tally.startMs();
  const startDay = first === null || startMs === null ? null : dayOfMs(startMs);
  const relevant = opts.sessions
    ? sessionProblems(acc.intervals, stemsOf(opts.sessions), sessionInfo(sessionRows))
    : acc.intervals.filter((iv) => blocksFrom(iv, startDay));
  const damage = relevant.filter((iv) => iv.type === 'damage');
  const drops = relevant.filter((iv) => iv.type === 'drop');
  const integrity = {
    intact: damage.length === 0,
    malformed: acc.malformed,
    torn: acc.torn,
    brokenLinks: acc.brokenLinks,
    unreadable: acc.unreadable.length > 0,
  };
  const summary = tally.finish(integrity, drops.map((iv) => iv.row ?? { ts: null, reason: 'unknown' }));

  const trimmed = src.trimmed;
  const askedDay = explicit ? strictDay(askedIso) : null;
  const reaches = Boolean(trimmed && explicit && askedDay <= trimmed.through);
  summary.trimmed = trimmed ? { ...trimmed, in_window: reaches, shown: reaches || !explicit } : null;
  summary.unreadable_files = acc.unreadable;
  summary.missing_files = acc.missing;
  summary.counts_are_floor = acc.unreadable.length > 0 || acc.missing.length > 0;
  summary.counts_unknown = acc.filesRead === 0 && acc.unreadable.length > 0;
  summary.damage_notes = damage.map((iv) => iv.why).filter(Boolean);
  summary.dropped_days = [...new Set(drops.map((iv) => iv.to ?? iv.from).filter(Boolean))].sort();
  summary.over_limit_bytes = overLimit(totalBytes());
  summary.session_filter = opts.sessions ? [...opts.sessions] : null;
  if (first === null && !src.olderData) {
    summary.span_days = 0;
    summary.interrupts_per_week = null;
  }

  let dataStarts = null;
  if (explicit) {
    const firstDay = strictDay(first);
    if (!src.olderData && firstDay && firstDay > sinceDay) dataStarts = firstDay;
    if (clamped && (dataStarts === null || floorDay > dataStarts)) dataStarts = floorDay;
  }
  summary.data_starts = dataStarts;

  summary.complete_with_days = null;
  if (!opts.sessions && (relevant.length > 0 || reaches)) {
    const maxN = explicit ? Math.floor(opts.days) : DEFAULT_LIMITS.days;
    for (let n = maxN - 1; n >= 1; n--) {
      const s = dayOfMs(nowMs - n * DAY_MS);
      if (acc.intervals.some((iv) => blocksFrom(iv, s))) continue;
      if (trimmed && s <= trimmed.through) continue;
      summary.complete_with_days = n;
      break;
    }
  }

  if (reaches || opts.sessions) summary.interrupts_per_week = null;
  if (summary.counts_unknown) unknownCounts(summary);
  return summary;
}

function reportFile(opts) {
  const nowIso = new Date().toISOString();
  const since = opts.days === null ? null : new Date(Date.now() - opts.days * DAY_MS).toISOString();
  const tally = createTally({ since, now: nowIso });
  const scan = scanFile(opts.file, (r) => tally.add(r, 0));
  const unreadable = scan.error ? [scan.error] : [];
  const intact = !scan.error && scan.malformed === 0 && scan.torn === 0 && scan.brokenLinks === 0;
  const summary = tally.finish({
    intact, malformed: scan.malformed, torn: scan.torn, brokenLinks: scan.brokenLinks, unreadable: unreadable.length > 0,
  }, []);
  summary.trimmed = null;
  summary.unreadable_files = unreadable;
  summary.missing_files = [];
  summary.counts_are_floor = unreadable.length > 0;
  summary.counts_unknown = unreadable.length > 0;
  summary.damage_notes = [];
  summary.dropped_days = [];
  summary.over_limit_bytes = null;
  summary.data_starts = null;
  summary.complete_with_days = null;
  summary.session_filter = null;
  if (summary.counts_unknown) unknownCounts(summary);
  return summary;
}

function runReport(args) {
  const opts = parseOpts(args);
  if (opts.file !== null && args.includes('--session')) throw new Error('--file and --session cannot be combined');
  const summary = opts.file !== null ? reportFile(opts) : buildReport(opts);
  process.stdout.write(opts.json
    ? `${JSON.stringify(summary, null, 2)}\n`
    : `${printReport(summary)}\n`);
  return 0;
}

function runRows(args) {
  const opts = parseOpts(args);
  if (!opts.sessions) {
    process.stderr.write('shadow-ledger rows needs --session ID\n');
    return 1;
  }
  let src;
  const rows = [];
  const acc = collect({
    since: null,
    sessions: opts.sessions,
    onSources: (s) => {
      src = s;
    },
    onRow: (row, id, isOld) => rows.push({ row, isOld, seq: rows.length }),
  });
  const ts = (r) => r.row.ts ?? '';
  rows.sort((a, b) => (ts(a) < ts(b) ? -1 : ts(a) > ts(b) ? 1 : a.seq - b.seq));
  if (rows.length) process.stdout.write(`${rows.map((r) => JSON.stringify(r.row)).join('\n')}\n`);

  const info = sessionInfo(rows);
  const reasons = [];
  if (!rows.length) reasons.push(`no rows found for session ${[...opts.sessions].join(',')}`);
  for (const iv of sessionProblems(acc.intervals, stemsOf(opts.sessions), info)) {
    reasons.push(iv.type === 'drop'
      ? `a dropped write counts for this session (${iv.row?.reason ?? 'unknown'}, ${iv.to ?? 'unknown day'})`
      : iv.why ?? 'a damaged file counts for this session');
  }
  const t = src.trimmed;
  if (t && (!info.hasRows || info.firstDay <= dayOfMs(Date.parse(t.through) + DAY_MS))) {
    reasons.push(`TRIMMED through ${t.through} (${t.cause}): rows before then may have been removed`);
  }
  for (const r of reasons) process.stderr.write(`${r}\n`);
  return reasons.length ? 1 : 0;
}

const modeLine = (mode, m) => `    ${mode.padEnd(18)} requests ${m.requests}  executed ${m.executed}  failed ${m.executed_failed}`
  + `  refused ${m.denied_auto_classifier}  other ${m.outcome_other}  unresolved ${m.unresolved}`;

export function printReport(summary) {
  const unknown = summary.counts_unknown === true;
  const floor = summary.counts_are_floor === true;
  const num = (n) => (unknown ? 'unknown' : floor ? `at least ${n}` : String(n));
  const l = [];
  l.push('shadow ledger — R0');
  l.push(`  window            ${summary.span_days.toFixed(1)} days`);
  if (summary.data_starts) l.push(`  data starts       ${summary.data_starts}  (the window starts there, not where it was asked to)`);
  l.push(`  requests recorded ${num(summary.requests)}`);
  const damaged = summary.integrity && !summary.integrity.intact;
  const dropped = (summary.dropped_writes ?? 0) > 0;
  const coll = summary.collection ?? null;
  const trimmed = summary.trimmed ?? null;
  const withheld = [];
  if (dropped) withheld.push('WRITES DROPPED');
  if (damaged) withheld.push('LEDGER DAMAGED');
  if (trimmed?.in_window) withheld.push('TRIMMED');
  if (summary.session_filter) withheld.push('per-session counts have no weekly rate');
  if (coll && !coll.proven) withheld.push('COLLECTION UNPROVEN');
  if (summary.span_days < MIN_EXTRAPOLATION_DAYS) withheld.push('window under a day — no weekly rate yet');
  l.push(`  APPROVAL INTERRUPTS ${num(summary.interrupts)}` +
    (summary.interrupts_per_week !== null && summary.interrupts_per_week !== undefined
      ? `  (${summary.interrupts_per_week}/week)`
      : `  (no rate published: ${withheld.join('; ') || 'reason unknown'})`));
  if (summary.session_filter) l.push(`  sessions          ${summary.session_filter.join(', ')}`);
  if (summary.over_limit_bytes) {
    l.push(`  ⚠ OVER LIMIT  the trust folder is ${summary.over_limit_bytes} bytes over its limit of ` +
      `${DEFAULT_LIMITS.maxBytes} bytes. Today's folder is never deleted; the clean-up catches up the next day.`);
  }
  if (trimmed?.shown) {
    l.push(`  ⚠ TRIMMED  rows up to ${trimmed.through} were removed early (${trimmed.cause}).` +
      (trimmed.in_window ? ' This window reaches that day, so no rate is published.' : ' This window starts after it.'));
  }
  for (const u of summary.unreadable_files ?? []) {
    l.push(`  ⚠ UNREADABLE  ${u.file} could not be read (${u.code}) — permissions, I/O or a directory in its place.`);
  }
  if (floor || unknown) {
    l.push(unknown
      ? '               No file could be read: nothing below was measured, and every count is unknown.'
      : '               Some files could not be read or are missing, so every count below is a floor.');
  }
  for (const f of summary.missing_files ?? []) l.push(`  ⚠ MISSING  ${f}`);
  if (damaged && !summary.integrity.unreadable && summary.integrity.malformed + summary.integrity.torn
    + summary.integrity.broken_links > 0) {
    l.push(`  ⚠ INTEGRITY  ${summary.integrity.malformed} unparseable row(s), ` +
      `${summary.integrity.torn} abandoned torn tail(s), ` +
      `${summary.integrity.broken_links} broken chain link(s) —`);
    l.push('               rows are MISSING, so every count below is a floor, not a measurement.');
  } else if (damaged && summary.integrity.unreadable) {
    l.push('  ⚠ INTEGRITY  a file EXISTS but could not be read (see above). Nothing it holds was');
    l.push('               measured — no rate is published.');
  } else if (damaged) {
    l.push('  ⚠ INTEGRITY  the record is damaged (see below) — no rate is published.');
  }
  for (const n of summary.damage_notes ?? []) l.push(`               ${n}`);
  if (dropped) {
    const days = (summary.dropped_days ?? []).length ? ` on ${summary.dropped_days.join(', ')}` : '';
    l.push(`  ⚠ DROPPED WRITES  ${summary.dropped_writes} event(s) the recorder could not write${days}.`);
    l.push('               The surviving chain only attests rows that landed, so counts for a window');
    l.push('               that touches those days are a floor and publish no rate. Other windows are');
    l.push('               not affected.');
    l.push(summary.complete_with_days
      ? `               complete with --days ${summary.complete_with_days}`
      : '               No complete window of a whole day or more exists yet.');
    if (summary.health_channel_unreadable) {
      l.push('               A drops file itself could not be READ, so the drop count is');
      l.push('               a floor on the floor.');
    }
  } else if (summary.complete_with_days) {
    l.push(`               complete with --days ${summary.complete_with_days}`);
  }
  if (coll) {
    l.push(`  collection        ${coll.heartbeats} heartbeat(s)` +
      (coll.last_heartbeat ? `, last ${coll.last_heartbeat}` : '') +
      (coll.max_gap_days === null ? '' : `, widest unproven gap ${coll.max_gap_days}d`) +
      `  (${coll.proven ? 'PROVEN' : 'UNPROVEN'})`);
    if (!coll.proven) {
      if (coll.heartbeats === 0) {
        l.push('  ⚠ COLLECTION  NO collector heartbeat in this window. The recorder cannot be shown to');
        l.push('               have been running, and the five other hooks would grow an intact,');
        l.push('               healthy-looking window regardless — so no rate is published. Wire the');
        l.push('               SessionStart entry (`himmelctl trust on`) and start a session.');
      } else if (coll.missing_verbs.length) {
        l.push(`  ⚠ COLLECTION  hook(s) NOT wired at heartbeat time: ${coll.missing_verbs.join(', ')} —`);
        l.push('               part of this window was recorded by an incomplete collector. `notify` is');
        l.push('               the ONLY producer of approval-interrupt rows: without it the count is 0');
        l.push('               by construction, not by observation.');
      } else {
        l.push(`  ⚠ COLLECTION  ${coll.max_gap_days}d of this window has no heartbeat behind it ` +
          `(allowed ${coll.allowed_gap_days}d) —`);
        l.push('               the collector either stopped or was never loaded for that stretch. The');
        l.push('               window is NOT trimmed to fit (that bias inflates the rate); the rate is');
        l.push('               refused whole instead.');
      }
    }
  }
  const un = Object.entries(summary.uncounted_notification_types ?? {});
  if (un.length) {
    l.push(`  other notifications ${un.map(([k, v]) => `${k}=${v}`).join(' ')}   (NOT counted as interrupts)`);
  }
  if (summary.permission_request_events !== undefined) {
    l.push(`  permission-request events ${num(summary.permission_request_events)}   (a decision was NEEDED —`);
    l.push('                        NOT proof anyone was interrupted; unattended sessions fire this too)');
  }
  l.push(`  executed          ${num(summary.executed)}`);
  l.push(`  executed (failed) ${num(summary.executed_failed ?? 0)}   (ran and failed — NOT an approval interrupt)`);
  l.push(`  denied (auto)     ${num(summary.denied_auto_classifier ?? 0)}   (AUTO-MODE CLASSIFIER denials ONLY —`);
  l.push('                        manual denials, deny rules and PreToolUse blocks do NOT appear here)');
  if ((summary.outcome_other ?? 0) > 0) {
    l.push(`  outcome (other)   ${summary.outcome_other}   (UNRECOGNISED verdict — vocabulary changed?)`);
  }
  l.push(`  unresolved        ${num(summary.unresolved)}   (no terminal outcome seen — stranded, crashed,`);
  l.push('                        a non-auto-classifier denial, or an unwired failure/denial hook)');
  l.push(`  shadow verdicts   allow=${summary.shadow_verdicts.allow} deny=${summary.shadow_verdicts.deny} abstain=${summary.shadow_verdicts.abstain}`);
  const modes = Object.entries(summary.by_mode ?? {});
  if (modes.length) {
    l.push('  by permission mode (the stored value; it does not show whether a person was there):');
    for (const [mode, m] of modes) l.push(modeLine(mode, m));
  }
  l.push('  NOTE: agreement rate is dominated by the abstain class and is NOT the');
  l.push('        gate number. The gate number is APPROVAL INTERRUPTS per week.');
  if (summary.top_classes.length) {
    l.push('  top classes:');
    for (const [k, v] of summary.top_classes) l.push(`    ${String(v).padStart(5)}  ${k}`);
  }
  return l.join('\n');
}

const HOOK_COMMANDS = Object.freeze({
  pre: cmdPre,
  post: cmdPost,
  postfail: cmdPostFailure,
  denied: cmdDenied,
  permreq: cmdPermissionRequest,
  notify: cmdNotify,
  heartbeat: cmdHeartbeat,
});

const RECORDER_ID = 'himmel-shadow-ledger';

export function capabilities() {
  return { recorder: RECORDER_ID, verbs: Object.keys(HOOK_COMMANDS).sort() };
}

function main(argv) {
  const cmd = argv[0];
  const now = new Date().toISOString();

  if (cmd === 'capabilities') {
    process.stdout.write(`${JSON.stringify(capabilities())}\n`);
    return 0;
  }

  if (cmd === 'report') return runReport(argv.slice(1));
  if (cmd === 'rows') return runRows(argv.slice(1));

  const payload = parsePayload();
  if (!payload) return 0;
  try {
    fs.mkdirSync(ledgerDir(), { recursive: true });
  } catch {
    return 0;
  }
  const handler = Object.hasOwn(HOOK_COMMANDS, cmd) ? HOOK_COMMANDS[cmd] : null;
  if (handler) handler(payload, now);
  return 0;
}

if (import.meta.url === `file://${process.argv[1]}` ||
    process.argv[1]?.endsWith('shadow-ledger.mjs')) {
  const argv = process.argv.slice(2);
  let code = 0;
  try {
    code = main(argv);
  } catch (e) {
    if (argv[0] === 'report' || argv[0] === 'rows') {
      process.stderr.write(`shadow-ledger ${argv[0]} FAILED: ${e && e.message ? e.message : e}\n`);
      code = 1;
    } else {
      code = 0;
    }
  }
  process.exitCode = code;
}
