#!/usr/bin/env node
// shadow-ledger.mjs — R0: blind decision recording, zero behaviour change.
//
// WHAT THIS IS
// An append-only, hash-chained decision record written from Claude Code hooks.
// For every approval-shaped decision point it records the request (class,
// target, requester lane, lane-config hash) and this harness's OWN blind
// verdict, then DEFERS — it emits no permissionDecision, so nothing about the
// prompt flow moves. Removing it changes no behaviour; adding it changes no
// behaviour. It only records.
//
// WHY "BLIND" IS THE WHOLE POINT
// The shadow verdict is computed, hash-chained and flushed to disk BEFORE this
// process exits and the request continues to the permission layer. Ordering is
// mechanical, not conventional. If the operator could see the harness's guess
// while deciding, any agreement rate would measure anchoring rather than
// competence — and the evidence would be worthless in a way that is invisible
// when it is worthless. Do not "optimise" the write to happen after the
// decision, and do not surface shadow_verdict in any operator-facing string.
//
// WHAT THE SHADOW VERDICT IS — AND IS NOT (read before trusting a number)
// It is a small, deterministic rule engine (see shadowVerdict below). It is NOT
// a model judgement — a hook cannot call a model, and must not try. It answers
// a narrow question: "is this request provably safe / provably refused under
// the harness's own current rules, or is it contested?" Contested requests get
// `abstain`, and abstain is the honest answer for exactly the cases a trust
// ladder would have to adjudicate.
//
// Consequence, stated plainly so nobody over-reads the output: the PRIMARY
// product of this ledger is the INTERRUPT COUNT — approval-interrupts per week,
// the number this ledger exists to produce and which nobody currently knows.
// Agreement rate between shadow and actual is a SECONDARY output and is
// dominated by the abstain class; `report` prints it with that caveat attached.
//
// WHO SIGNS
// The hook process, on behalf of the dispatch identity — never the agent. A
// model cannot hold a key: its context is readable and exfiltratable. In R0
// "signing" is the hash chain only; keyed signatures and chain-verification
// tooling are deliberately deferred (the threat model here is model drift and
// confusion, not an adversary with filesystem access).
//
// FAIL-OPEN, ALWAYS
// This hook must never block, deny, delay or ASK. A hook that returns `ask`
// reintroduces the permission dialog that `defaultMode: auto` exists to remove,
// and in an armed session that dialog is unanswerable and unbounded (measured:
// 902.5s, still blocked when killed). Every failure path here exits 0 with
// empty stdout. There is no code path in this file that prints a
// permissionDecision.
//
// PRIVACY
// Commands and file contents are NOT stored. `target` keeps a coarse handle
// (verb + subverb, or a repo-relative path) and `target_hash` a sha256 of the
// full request, so identical requests correlate without the ledger becoming a
// transcript lake. Records point at sessions; they do not embed them.
//
// USAGE (hooks wire these; see scripts/trust/README.md)
//   node shadow-ledger.mjs pre      < PreToolUse payload
//   node shadow-ledger.mjs post     < PostToolUse payload
//   node shadow-ledger.mjs postfail < PostToolUseFailure payload
//   node shadow-ledger.mjs denied   < PermissionDenied payload
//   node shadow-ledger.mjs permreq  < PermissionRequest payload
//   node shadow-ledger.mjs notify   < Notification payload
//   node shadow-ledger.mjs heartbeat < SessionStart payload
//   node shadow-ledger.mjs report [--days N] [--json]

import { createHash } from 'node:crypto';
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

export function recordDrop(reason) {
  try {
    fs.mkdirSync(ledgerDir(), { recursive: true });
    fs.appendFileSync(
      healthPath(),
      `${JSON.stringify({ ts: new Date().toISOString(), reason })}\n`,
      'utf8',
    );
  } catch {
  }
}

function liveWriterPresent(file = ledgerPath()) {
  const lock = path.join(path.dirname(file), '.ledger.lock');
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

function withLock(fn) {
  const lock = path.join(ledgerDir(), '.ledger.lock');
  for (let i = 0; i < LOCK_TRIES; i++) {
    let fd;
    let token;
    try {
      fd = fs.openSync(lock, 'wx');
      token = `${process.pid} ${Date.now()}`;
      fs.writeSync(fd, token);
    } catch {
      breakStaleLock(lock);
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, LOCK_WAIT_MS);
      continue;
    }
    try {
      return fn();
    } catch {
      recordDrop('append_failed');
      return null;
    } finally {
      try {
        fs.closeSync(fd);
      } catch {
      }
      try {
        if (fs.readFileSync(lock, 'utf8') === token) fs.unlinkSync(lock);
      } catch {
      }
    }
  }
  recordDrop('lock_exhausted');
  return null;
}

export function append(partial) {
  return withLock(() => {
    const prev = lastRecord();
    const prev_hash = prev && typeof prev.hash === 'string' ? prev.hash : GENESIS;
    const record = { ...partial, prev_hash };
    record.hash = chainHash(prev_hash, record);
    let prefix = '';
    try {
      const size = fs.statSync(ledgerPath()).size;
      if (size > 0) {
        const fd = fs.openSync(ledgerPath(), 'r');
        const tail = Buffer.alloc(1);
        fs.readSync(fd, tail, 0, 1, size - 1);
        fs.closeSync(fd);
        if (tail.toString('utf8') !== '\n') prefix = '\n';
      }
    } catch {
    }
    fs.appendFileSync(ledgerPath(), `${prefix}${JSON.stringify(record)}\n`, 'utf8');
    return record;
  });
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
  if (process.env.CLAUDE_CODE_EFFORT_LEVEL) return 'claudex';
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
  return append({
    ts: now,
    kind: 'heartbeat',
    session_id: payload.session_id ?? null,
    source: payload.source ?? null,
    hook_inventory: wiredVerbs(),
  });
}

export function isApprovalInterrupt(notificationType) {
  return /permission|approval/i.test(String(notificationType ?? ''));
}

export function readAll(file = ledgerPath()) {
  return readLedger(file).records;
}

function parseLedgerText(text) {
  const lines = text.split('\n');
  const records = [];
  let malformed = 0;
  let torn = 0;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (!line.trim()) continue;
    try {
      const parsed = JSON.parse(line);
      if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
        malformed += 1;
        continue;
      }
      records.push(parsed);
    } catch {
      if (i === lines.length - 1) torn += 1;
      else malformed += 1;
    }
  }
  return { records, malformed, torn };
}

function waitForLockToClear(file) {
  const idle = new Int32Array(new SharedArrayBuffer(4));
  for (let i = 0; i < LOCK_TRIES; i++) {
    if (!liveWriterPresent(file)) return;
    Atomics.wait(idle, 0, 0, LOCK_WAIT_MS);
  }
}

export function readLedger(file = ledgerPath()) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (e) {
    if (e && e.code === 'ENOENT') {
      return { records: [], malformed: 0, torn: 0, brokenLinks: 0, unreadable: false, intact: true };
    }
    return { records: [], malformed: 0, torn: 0, brokenLinks: 0, unreadable: true, intact: false };
  }
  let { records, malformed, torn } = parseLedgerText(text);
  if (torn > 0 && liveWriterPresent(file)) {
    waitForLockToClear(file);
    let retext;
    try {
      retext = fs.readFileSync(file, 'utf8');
    } catch {
      retext = null;
    }
    if (retext !== null) ({ records, malformed, torn } = parseLedgerText(retext));
  }
  let brokenLinks = 0;
  let prev = GENESIS;
  for (const r of records) {
    if (r.prev_hash !== prev || r.hash !== chainHash(r.prev_hash, r)) brokenLinks += 1;
    prev = r.hash;
  }
  return {
    records,
    malformed,
    torn,
    brokenLinks,
    unreadable: false,
    intact: malformed === 0 && brokenLinks === 0 && torn === 0,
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

export function summarize(
  records,
  sinceIso,
  nowIso = new Date().toISOString(),
  integrity = null,
  drops = [],
) {
  const rows = sinceIso ? records.filter((r) => (r.ts ?? '') >= sinceIso) : records;
  const allRequests = [];
  records.forEach((r, idx) => {
    if (r.kind === 'request') allRequests.push({ ...r, __idx: idx });
  });
  const notifications = rows.filter((r) => r.kind === 'notification');
  const interrupts = notifications.filter((r) => isApprovalInterrupt(r.notification_type));
  const permissionRequests = rows.filter((r) => r.kind === 'permission_request');

  const droppedWrites = drops.length;

  const outcomesByRef = new Map();
  records.forEach((r, idx) => {
    if (r.kind !== 'outcome') return;
    const entry = { idx, verdict: r.actual_verdict };
    const q = outcomesByRef.get(r.ref);
    if (q) q.push(entry);
    else outcomesByRef.set(r.ref, [entry]);
  });
  const cursor = new Map();
  const outcomes = { executed: 0, executed_failed: 0, denied_auto_classifier: 0, other: 0 };
  const verdictFor = new Map();
  for (const r of allRequests) {
    const q = outcomesByRef.get(r.ref);
    if (!q) continue;
    let i = cursor.get(r.ref) ?? 0;
    while (i < q.length && q[i].idx <= r.__idx) i += 1;
    cursor.set(r.ref, i);
    if (i >= q.length) continue;
    cursor.set(r.ref, i + 1);
    verdictFor.set(r.__idx, q[i].verdict);
  }
  const requests = sinceIso
    ? allRequests.filter((r) => (r.ts ?? '') >= sinceIso)
    : allRequests;
  for (const r of requests) {
    const v = verdictFor.get(r.__idx);
    if (v === undefined) continue;
    if (v === 'executed' || v === 'executed_failed' || v === 'denied_auto_classifier') outcomes[v] += 1;
    else outcomes.other += 1;
  }
  const resolved = outcomes.executed + outcomes.executed_failed
    + outcomes.denied_auto_classifier + outcomes.other;
  const executedCount = outcomes.executed;

  const uncounted = {};
  for (const n of notifications) {
    if (isApprovalInterrupt(n.notification_type)) continue;
    const k = n.notification_type ?? '(none)';
    uncounted[k] = (uncounted[k] ?? 0) + 1;
  }

  const span = observedDays(records, sinceIso, nowIso);
  const collection = collectionHealth(records, sinceIso, nowIso, span);
  const byClass = {};
  const byVerdict = { allow: 0, deny: 0, abstain: 0 };
  for (const r of requests) {
    byClass[r.class] = (byClass[r.class] ?? 0) + 1;
    if (r.shadow_verdict in byVerdict) byVerdict[r.shadow_verdict] += 1;
  }
  return {
    span_days: span,
    requests: requests.length,
    interrupts: interrupts.length,
    interrupts_per_week:
      span >= MIN_EXTRAPOLATION_DAYS && (integrity?.intact ?? true) && droppedWrites === 0
        && collection.proven
        ? +(interrupts.length * 7 / span).toFixed(1)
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
    dropped_writes: droppedWrites,
    health_channel_unreadable: drops.some((d) => d && d.reason === 'health_channel_unreadable'),
    notifications: notifications.length,
    uncounted_notification_types: uncounted,
    permission_request_events: permissionRequests.length,
    executed: executedCount,
    executed_failed: outcomes.executed_failed,
    denied_auto_classifier: outcomes.denied_auto_classifier,
    outcome_other: outcomes.other,
    unresolved: requests.length - resolved,
    shadow_verdicts: byVerdict,
    top_classes: Object.entries(byClass).sort((a, b) => b[1] - a[1]).slice(0, 10),
  };
}

function windowStartMs(allRecords, sinceIso) {
  const first = allRecords.map((r) => r.ts).filter(Boolean).sort()[0];
  const startIso = sinceIso ?? first;
  if (!startIso) return null;
  const start = Math.max(Date.parse(startIso), first ? Date.parse(first) : -Infinity);
  return Number.isFinite(start) ? start : null;
}

function observedDays(allRecords, sinceIso, nowIso) {
  const start = windowStartMs(allRecords, sinceIso);
  if (start === null) return 0;
  const ms = Date.parse(nowIso) - start;
  return Number.isFinite(ms) ? Math.max(ms / 86400000, 0) : 0;
}

export function collectionHealth(allRecords, sinceIso, nowIso, span = observedDays(allRecords, sinceIso, nowIso)) {
  const start = windowStartMs(allRecords, sinceIso);
  const nowMs = Date.parse(nowIso);
  const beats = allRecords
    .filter((r) => r.kind === 'heartbeat' && typeof r.ts === 'string')
    .map((r) => ({ ms: Date.parse(r.ts), inventory: r.hook_inventory }))
    .filter((b) => Number.isFinite(b.ms) && (start === null || b.ms >= start))
    .sort((a, b) => a.ms - b.ms);

  const missing = new Set();
  for (const b of beats) {
    const have = Array.isArray(b.inventory) ? b.inventory : [];
    for (const v of EXPECTED_VERBS) if (!have.includes(v)) missing.add(v);
  }

  let maxGapDays = null;
  if (start !== null && Number.isFinite(nowMs) && beats.length > 0) {
    const points = [start, ...beats.map((b) => b.ms), nowMs];
    let widest = 0;
    for (let i = 1; i < points.length; i += 1) {
      widest = Math.max(widest, points[i] - points[i - 1]);
    }
    maxGapDays = Math.max(widest / 86400000, 0);
  }

  const allowedGapDays = Math.min(HEARTBEAT_MAX_GAP_DAYS, span * MAX_UNPROVEN_WINDOW_FRACTION);

  return {
    heartbeats: beats.length,
    last_heartbeat: beats.length ? new Date(beats[beats.length - 1].ms).toISOString() : null,
    max_gap_days: maxGapDays === null ? null : +maxGapDays.toFixed(2),
    max_gap_allowed_days: HEARTBEAT_MAX_GAP_DAYS,
    allowed_gap_days: +allowedGapDays.toFixed(2),
    missing_verbs: [...missing].sort(),
    proven: beats.length > 0 && missing.size === 0
      && maxGapDays !== null && maxGapDays <= allowedGapDays,
  };
}

function printReport(summary) {
  const l = [];
  l.push('shadow ledger — R0');
  l.push(`  window            ${summary.span_days.toFixed(1)} days`);
  l.push(`  requests recorded ${summary.requests}`);
  const damaged = summary.integrity && !summary.integrity.intact;
  const dropped = (summary.dropped_writes ?? 0) > 0;
  const coll = summary.collection ?? null;
  const withheld = [];
  if (dropped) withheld.push('WRITES DROPPED');
  if (damaged) withheld.push('LEDGER DAMAGED');
  if (coll && !coll.proven) withheld.push('COLLECTION UNPROVEN');
  if (summary.span_days < MIN_EXTRAPOLATION_DAYS) withheld.push('window under a day — no weekly rate yet');
  l.push(`  APPROVAL INTERRUPTS ${summary.interrupts}` +
    (summary.interrupts_per_week !== null
      ? `  (${summary.interrupts_per_week}/week)`
      : `  (no rate published: ${withheld.join('; ') || 'reason unknown'})`));
  if (damaged && summary.integrity.unreadable) {
    l.push('  ⚠ INTEGRITY  the ledger file EXISTS but could not be read (permissions, I/O, or a');
    l.push('               directory in its place). Nothing below was measured — no rate is published.');
  } else if (damaged) {
    l.push(`  ⚠ INTEGRITY  ${summary.integrity.malformed} unparseable row(s), ` +
      `${summary.integrity.torn} abandoned torn tail(s), ` +
      `${summary.integrity.broken_links} broken chain link(s) —`);
    l.push('               rows are MISSING, so every count below is a floor, not a measurement.');
  }
  if (dropped) {
    l.push(`  ⚠ DROPPED WRITES  ${summary.dropped_writes} event(s) the recorder could not write`);
    l.push('               (see drops.jsonl). The surviving chain still validates — it can only');
    l.push('               attest rows that landed — so these counts are a floor. Drops do NOT');
    l.push('               expire, and deleting drops.jsonl does not make the lost event exist —');
    l.push('               restoring a rate honestly needs the recorder checkpoint (not built yet).');
    if (summary.health_channel_unreadable) {
      l.push('               The health channel itself could not be READ, so the drop count is');
      l.push('               a floor on the floor.');
    }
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
    l.push(`  permission-request events ${summary.permission_request_events}   (a decision was NEEDED —`);
    l.push('                        NOT proof anyone was interrupted; unattended sessions fire this too)');
  }
  l.push(`  executed          ${summary.executed}`);
  l.push(`  executed (failed) ${summary.executed_failed ?? 0}   (ran and failed — NOT an approval interrupt)`);
  l.push(`  denied (auto)     ${summary.denied_auto_classifier ?? 0}   (AUTO-MODE CLASSIFIER denials ONLY —`);
  l.push('                        manual denials, deny rules and PreToolUse blocks do NOT appear here)');
  if ((summary.outcome_other ?? 0) > 0) {
    l.push(`  outcome (other)   ${summary.outcome_other}   (UNRECOGNISED verdict — vocabulary changed?)`);
  }
  l.push(`  unresolved        ${summary.unresolved}   (no terminal outcome seen — stranded, crashed,`);
  l.push('                        a non-auto-classifier denial, or an unwired failure/denial hook)');
  l.push(`  shadow verdicts   allow=${summary.shadow_verdicts.allow} deny=${summary.shadow_verdicts.deny} abstain=${summary.shadow_verdicts.abstain}`);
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

  if (cmd === 'report') {
    const days = Number(argv[argv.indexOf('--days') + 1]);
    const since = argv.includes('--days') && Number.isFinite(days)
      ? new Date(Date.now() - days * 86400000).toISOString()
      : null;
    const led = readLedger();
    const summary = summarize(led.records, since, new Date().toISOString(), led, readDrops());
    process.stdout.write(argv.includes('--json')
      ? `${JSON.stringify(summary, null, 2)}\n`
      : `${printReport(summary)}\n`);
    return 0;
  }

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
    if (argv[0] === 'report') {
      process.stderr.write(`shadow-ledger report FAILED: ${e && e.message ? e.message : e}\n`);
      code = 1;
    } else {
      code = 0;
    }
  }
  process.exitCode = code;
}
