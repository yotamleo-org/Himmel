#!/usr/bin/env node
// Resolve the Bash interpreter for Claude Code hooks before running the hook.
// This launcher selects a concrete, usable executable and fails closed when
// none exists. Node is intentionally
// required before the hook starts: if Node is missing, the launcher blocks the
// action rather than risking a guard script failing open under another shell.
'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { performance } = require('node:perf_hooks');
const { spawn, spawnSync } = require('node:child_process');
const {
  RUNNER_LIBS,
  denyIntegrityMismatch,
  gitBlobSha1,
  hookIntegrityDir,
  isNeverBypassHook,
  isPinDrift,
  isProjectMember,
  isWatchdogMember,
  loadIntegrityRecord,
  repairCommand,
  repairSkip,
  takeUnvouchedNotice,
  takeWatchdogSkipNotice,
  verifyProjectHookIntegrity,
  verifyRunnerLibs,
} = require('./hook-integrity.js');

const NON_GATING_EVENTS = new Set(['Stop', 'SubagentStop', 'TeammateIdle', 'TaskCompleted', 'PreCompact']);

const DRIFT_FALLBACK = 'its content differs from the session pin';

function skipNotice(hookInput, member, integrity) {
  const event = hookInput && typeof hookInput.hook_event_name === 'string' ? hookInput.hook_event_name : '';
  if (!NON_GATING_EVENTS.has(event)) return null;
  return `himmel hook-integrity: ${path.basename(member)} was NOT run on ${event} `
    + `(${integrity.reason || DRIFT_FALLBACK}); the session is allowed to continue. Start a new session to restore the guard.`;
}

function watchdogSkip(member, integrity) {
  return isWatchdogMember(member) && isPinDrift(integrity.reason);
}

function watchdogNotice(integrity) {
  return `himmel hook-integrity: auto-arm-on-cap.sh was NOT run (${integrity.relPath}: ${integrity.reason || DRIFT_FALLBACK}). `
    + 'It is a fail-open watchdog, so the tool call goes ahead. If its pin drifted, the usage-cap auto-arm stays off '
    + 'for the rest of this session: start a new session to restore it.';
}

const CONTEXT_GUARD_REL = 'scripts/hooks/guard-worker-context-handoff.sh';
const REPORT_PROJECT_DIR = /^\/[A-Za-z0-9._+/-]+$/;
const REPORT_APPEND = /^[ \t\n]*bash[ \t]+([A-Za-z0-9._+/-]+)[ \t]+(?:([A-Za-z0-9._+/-]+)|'([^'\n]*)')[ \t]+(?:'BLOCKED — [^'\n]*'|"BLOCKED — [^"$`\\\n]*")[ \t\n]*$/;
const REPORT_TRANSCRIPT_BYTES = 1024 * 1024;
const REPORT_TRANSCRIPT_LINES = 400;
const REPORT_SUCCESSION = /^- (?:[0-9][0-9]:[0-9][0-9] )?(?:LIVE — )?SUCCESSION accepted: (`[A-Za-z0-9_.-]+`|[A-Za-z0-9_.-]+) replaces (`[A-Za-z0-9_.-]+`|[A-Za-z0-9_.-]+)[ \t\r]*$/;

function isReadableFile(file) {
  try {
    if (!fs.statSync(file).isFile()) return false;
    fs.accessSync(file, fs.constants.R_OK);
    return true;
  } catch (_e) {
    return false;
  }
}

function firstUserText(transcript) {
  if (typeof transcript !== 'string' || !isReadableFile(transcript)) return '';
  const buffer = Buffer.alloc(REPORT_TRANSCRIPT_BYTES);
  const fd = fs.openSync(transcript, 'r');
  let length = 0;
  try {
    let read = 1;
    while (read > 0 && length < buffer.length) {
      read = fs.readSync(fd, buffer, length, buffer.length - length, null);
      length += read;
    }
  } finally {
    fs.closeSync(fd);
  }
  for (const line of buffer.toString('utf8', 0, length).split('\n').slice(0, REPORT_TRANSCRIPT_LINES)) {
    if (!line.trim()) continue;
    let entry;
    try {
      entry = JSON.parse(line);
    } catch (_e) {
      return '';
    }
    if (!entry || entry.type !== 'user' || entry.isMeta) continue;
    const content = entry.message ? entry.message.content : null;
    if (typeof content === 'string') return content;
    return Array.isArray(content) ? content.map((part) => (part && part.text) || '').join(' ') : '';
  }
  return '';
}

function reportContext(hookInput) {
  const ctx = { doc: null, chief: process.env.HIMMEL_CONSOLE_NAME };
  try {
    const text = firstUserText(hookInput.transcript_path);
    let doc = (/\/[^\s"'`]+\.md/.exec(text) || [])[0];
    if (!doc || !isReadableFile(doc)) doc = (/^load (\/.*\.md) and continue/.exec(text) || [])[1];
    if (!doc || !isReadableFile(doc)) return ctx;
    ctx.doc = doc;
    const accepted = new Set([ctx.chief]);
    let results = false;
    for (const line of fs.readFileSync(doc, 'utf8').split('\n')) {
      if (/^## Results(\s|$)/.test(line)) {
        results = true;
        continue;
      }
      const found = results ? REPORT_SUCCESSION.exec(line) : null;
      if (found && accepted.has(found[2].replace(/`/g, ''))) {
        ctx.chief = found[1].replace(/`/g, '');
        accepted.add(ctx.chief);
      }
    }
  } catch (_e) {
    return ctx;
  }
  return ctx;
}

function reportAppendScript() {
  const dir = normalize(process.env.CLAUDE_PROJECT_DIR);
  return REPORT_PROJECT_DIR.test(dir) ? `${dir}/scripts/handover/chief-kit/append-results.sh` : null;
}

function reportCallKind(hookInput, ctx) {
  const tool = hookInput.tool_name;
  if (tool === 'ListAgents') return tool;
  const input = hookInput.tool_input || {};
  if (tool === 'ToolSearch' && typeof input.query === 'string') {
    const query = input.query.trim();
    const names = query.startsWith('select:') ? query.slice('select:'.length).split(',') : [];
    return names.some((name) => name.trim() === 'SendMessage') ? tool : null;
  }
  if (tool === 'SendMessage') {
    return input.to === process.env.HIMMEL_CONSOLE_NAME || input.to === ctx.chief ? tool : null;
  }
  if (tool === 'Bash' && typeof input.command === 'string') {
    const found = REPORT_APPEND.exec(input.command);
    const script = reportAppendScript();
    return found && script && found[1] === script && ctx.doc && (found[2] || found[3]) === ctx.doc
      ? 'append-results' : null;
  }
  return null;
}

function reportPass(member, integrity, hookInput) {
  try {
    if (!hookInput || hookInput.hook_event_name !== 'PreToolUse') return null;
    if (!isProjectMember(member, CONTEXT_GUARD_REL) || !isPinDrift(integrity.reason)) return null;
    if (process.env.HIMMEL_CONSOLE_LEG !== '1' || !process.env.HIMMEL_CONSOLE_NAME) return null;
    const ctx = reportContext(hookInput);
    return { kind: reportCallKind(hookInput, ctx), ctx };
  } catch (_e) {
    return null;
  }
}

function reportNotice(kind, integrity) {
  return `himmel hook-integrity: guard-worker-context-handoff.sh was NOT run on this ${kind} report call `
    + `(${integrity.relPath}: ${integrity.reason || DRIFT_FALLBACK}); every other call stays refused.`;
}

function reportDenyLine(ctx) {
  const script = reportAppendScript();
  let append = `bash ${script} '${ctx.doc}' 'BLOCKED — <why, with no single quote>'`;
  if (!script) append = 'no append report: CLAUDE_PROJECT_DIR holds a character outside A-Za-z0-9._+/-';
  else if (!ctx.doc || ctx.doc.includes("'")) append = 'no append report: no usable handover doc was found for this session';
  return 'run-hook-with-bash: this session can still report while it is refused: ToolSearch select:SendMessage; '
    + `ListAgents; SendMessage to ${ctx.chief}; ${append}. Every other call stays refused: ask your chief to `
    + 'relaunch you through the bypass queue (docs/internals/bypass-launch-route.md).';
}

function skipOnNonGatingEvent(hookInput, member, integrity) {
  const notice = skipNotice(hookInput, member, integrity);
  if (notice === null) return false;
  process.stdout.write(`${JSON.stringify({ systemMessage: notice })}\n`);
  return true;
}

function normalize(candidate) {
  return String(candidate || '').replace(/\\/g, '/').replace(/\/+$/, '');
}

function isUsable(candidate) {
  if (!candidate) return false;
  try {
    const stat = fs.statSync(candidate);
    if (!stat.isFile()) return false;
    fs.accessSync(candidate, fs.constants.X_OK);
    return true;
  } catch (_e) {
    return false;
  }
}

function posixCandidates(env) {
  const candidates = [];
  for (const dir of String(env.PATH || '').split(path.posix.delimiter).filter(Boolean)) {
    candidates.push(path.posix.join(dir, 'bash'));
  }
  candidates.push('/bin/bash', '/usr/bin/bash');
  return candidates;
}

function resolveBash(options = {}) {
  const env = options.env || process.env;
  const usable = options.isUsable || isUsable;
  const candidates = posixCandidates(env);
  const seen = new Set();
  for (const candidate of candidates) {
    const key = normalize(candidate).toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    if (usable(candidate)) return normalize(candidate);
  }
  return null;
}

const ENTRY_TIMEOUT_OPTION = '--entry-timeout-s';
const ENTRY_TIMEOUT_DIGITS = /^[1-9][0-9]*$/;
const MIN_DECLARED_ENTRY_S = 61;
const MAX_DECLARED_ENTRY_S = 600;

function declaredEntryTimeout(argv, index, current) {
  const word = argv[index];
  const prefix = `${ENTRY_TIMEOUT_OPTION}=`;
  if (!word.startsWith(prefix)) throw new Error(`${ENTRY_TIMEOUT_OPTION} takes its value after '=' in the same word: ${word}`);
  if (current !== null) throw new Error(`${ENTRY_TIMEOUT_OPTION} given twice`);
  if (index === 0 || argv[index - 1] !== '--chain') throw new Error(`${word} must come right after --chain`);
  const text = word.slice(prefix.length);
  const seconds = ENTRY_TIMEOUT_DIGITS.test(text) ? Number(text) : NaN;
  if (!(seconds >= MIN_DECLARED_ENTRY_S && seconds <= MAX_DECLARED_ENTRY_S)) {
    throw new Error(`${word}: the value must be whole seconds from ${MIN_DECLARED_ENTRY_S} to ${MAX_DECLARED_ENTRY_S}`);
  }
  return seconds;
}

const EACH_WINDOW_OPTION = '--window-s';
const DEFAULT_EACH_WINDOW_S = 15;

function parseEachMembers(words) {
  const members = [];
  let options = [];
  let windowS = null;
  for (let index = 0; index < words.length; index += 1) {
    const word = words[index];
    if (!word.startsWith('--')) {
      const { hookArgs: [script], optional, failClosedWhen, himmelScope } = parseHookArgs([...options, word]);
      members.push({ script, optional, failClosedWhen, himmelScope, windowMs: (windowS || DEFAULT_EACH_WINDOW_S) * 1000 });
      options = [];
      windowS = null;
    } else if (word.startsWith(`${EACH_WINDOW_OPTION}=`)) {
      const text = word.slice(EACH_WINDOW_OPTION.length + 1);
      if (!ENTRY_TIMEOUT_DIGITS.test(text) || windowS !== null) throw new Error(`${word}: one whole number of seconds per member`);
      windowS = Number(text);
    } else if (word === '--fail-closed-when') {
      options.push(word, words[index += 1] || '');
    } else if (word === '--himmel-scope' || word === '--optional') {
      options.push(word);
    } else {
      throw new Error(`unknown member option: ${word}`);
    }
  }
  if (options.length > 0 || windowS !== null) throw new Error('member options without a member');
  if (members.length === 0) throw new Error('missing hook script path');
  return members;
}

function parseHookArgs(argv) {
  if (argv[0] === '--chain' && argv[2] === '--each') {
    const entryTimeoutS = declaredEntryTimeout(argv, 1, null);
    return { chain: true, each: parseEachMembers(argv.slice(3)), entryTimeoutS };
  }
  let optional = false;
  let failClosedWhen = null;
  let chain = false;
  let lifecycle = false;
  let entryTimeoutS = null;
  let himmelScope = false;
  let index = 0;

  while (index < argv.length && argv[index].startsWith('--')) {
    if (argv[index] === '--himmel-scope') {
      himmelScope = true;
      index += 1;
      continue;
    }
    if (argv[index] === '--chain') {
      chain = true;
      index += 1;
      continue;
    }
    if (argv[index].startsWith(ENTRY_TIMEOUT_OPTION)) {
      entryTimeoutS = declaredEntryTimeout(argv, index, entryTimeoutS);
      index += 1;
      continue;
    }
    if (argv[index] === '--lifecycle') {
      lifecycle = true;
      index += 1;
      continue;
    }
    if (argv[index] === '--optional') {
      optional = true;
      index += 1;
      continue;
    }
    if (argv[index] === '--fail-closed-when') {
      const condition = argv[index + 1] || '';
      const match = condition.match(/^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/);
      if (!match) throw new Error('--fail-closed-when requires NAME=VALUE');
      failClosedWhen = { name: match[1], value: match[2], display: condition };
      index += 2;
      continue;
    }
    throw new Error(`unknown option: ${argv[index]}`);
  }

  const hookArgs = argv.slice(index);
  if (hookArgs.length === 0) throw new Error('missing hook script path');
  if (failClosedWhen && !optional) throw new Error('--fail-closed-when requires --optional');
  if (chain && (optional || failClosedWhen)) {
    throw new Error('--chain cannot be combined with --optional/--fail-closed-when');
  }
  if (lifecycle && !chain) throw new Error('--lifecycle requires --chain');
  if (entryTimeoutS !== null && lifecycle) throw new Error(`${ENTRY_TIMEOUT_OPTION} cannot be combined with --lifecycle`);
  if (chain && hookArgs.some((arg) => arg.startsWith(ENTRY_TIMEOUT_OPTION))) {
    throw new Error(`${ENTRY_TIMEOUT_OPTION} must come right after --chain, before the members`);
  }
  return { hookArgs, optional, failClosedWhen, chain, lifecycle, entryTimeoutS, himmelScope };
}

const MERGEABLE_TOP_KEYS = new Set(['hookSpecificOutput', 'systemMessage', 'continue', 'stopReason']);
const MERGEABLE_HOOK_KEYS = new Set(['hookEventName', 'permissionDecision', 'permissionDecisionReason', 'additionalContext']);

const DEFAULT_MEMBER_TIMEOUT_MS = 15_000;

const DEFAULT_CHAIN_BUDGET_MS = 50_000;

const DEFAULT_ENTRY_TIMEOUT_MS = 60_000;
const DEFAULT_ENTRY_SAFETY_MARGIN_MS = 5_000;
const EACH_ENTRY_RESERVE_MS = 20_000;

const MIN_MEMBER_TIMEOUT_MS = 500;

const MEMBER_MAX_BUFFER = 16 * 1024 * 1024;
const OVERFLOW_HEAD_CHARS = 10_000;

const READINESS_GUARD = 'guard-readiness-tools.sh';

const MUST_RUN_CHAIN_MEMBERS = new Set([
  'block-read-secrets.sh',
  'block-destructive-commands.sh',
  'block-git-stash.sh',
  'block-rogue-claude-schedule.sh',
  'block-chokepoint-env-prefix.sh',
  'block-jira-compound-write.sh',
  'block-tail-pipe-on-gates.sh',
  'check-cr-marker-on-pr-create.sh',
  'guard-pr-check-literal.sh',
  'guard-chief-ctl-role.sh',
  'guard-outside-issue-create.sh',
  'block-edit-live-settings.sh',
  'block-write-into-main-checkout.sh',
  'guard-relay-writes.sh',
  'block-edit-on-main.sh',
  'guard-memory-capture.sh',
  'block-bare-qmd-query.sh',
  'block-bank-lift-writes.sh',
  'block-himmel-config-writes.sh',
  'block-subagent-release-operator.sh',
  'guard-judge-write-scope.sh',
  'guard-decision-number.sh',
  'block-agy-salus-egress.sh',
  'block-unexpanded-file-path.sh',
  READINESS_GUARD,
]);

function envMs(name, fallback) {
  const raw = Number(process.env[name]);
  return Number.isFinite(raw) && raw > 0 ? raw : fallback;
}

const DEFAULT_LONE_GUARD_TIMEOUT_MS = 12_000;

function killProcessGroup(pid) {
  if (!pid) return false;
  try {
    process.kill(-pid, 'SIGKILL');
  } catch (_e) {
    return false;
  }
  return true;
}

function loneGuardTimeoutMs() {
  return Math.max(1, Math.min(DEFAULT_LONE_GUARD_TIMEOUT_MS, Math.floor(envMs('RUN_HOOK_LONE_GUARD_TIMEOUT_MS', DEFAULT_LONE_GUARD_TIMEOUT_MS))));
}

const SIZE_SCALE_FREE_BYTES = 4096;
const SIZE_SCALE_MS_PER_KIB = 1000;
const SIZE_SCALE_MAX_EXTRA_MS = 30_000;

function memberTimeoutMs(payloadBytes = 0) {
  const pinned = Number(process.env.RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS);
  if (Number.isFinite(pinned) && pinned > 0) return pinned;
  const over = Math.max(0, payloadBytes - SIZE_SCALE_FREE_BYTES);
  const extra = Math.min(SIZE_SCALE_MAX_EXTRA_MS, Math.floor((over / 1024) * SIZE_SCALE_MS_PER_KIB));
  return DEFAULT_MEMBER_TIMEOUT_MS + extra;
}

function chainBudgetMs() {
  return envMs('RUN_HOOK_CHAIN_BUDGET_MS', DEFAULT_CHAIN_BUDGET_MS);
}

function entryTimeoutMs() {
  return envMs('RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS', DEFAULT_ENTRY_TIMEOUT_MS);
}

function entrySafetyMarginMs() {
  return envMs('RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS', DEFAULT_ENTRY_SAFETY_MARGIN_MS);
}

const SLOW_PACE_MS = 500;
const SLOW_LOAD_RATIO = 2.0;
const SLOW_HOST_STRETCH = 4;

function envRatio(name, fallback) {
  const text = process.env[name];
  if (typeof text !== 'string' || text.trim() === '') return fallback;
  const raw = Number(text);
  return Number.isFinite(raw) && raw >= 0 ? raw : fallback;
}

function slowPaceMs() {
  return envMs('RUN_HOOK_CHAIN_SLOW_PACE_MS', SLOW_PACE_MS);
}

function slowLoadRatio() {
  return envRatio('RUN_HOOK_CHAIN_SLOW_LOAD_RATIO', SLOW_LOAD_RATIO);
}

function declaredMarginMs(declaredS) {
  const pinned = Number(process.env.RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS);
  if (Number.isFinite(pinned) && pinned > 0) return pinned;
  return Math.max(DEFAULT_ENTRY_SAFETY_MARGIN_MS, Math.ceil((declaredS * 1000) / 12));
}

function readLoadRatio(osApi = os) {
  try {
    const load = osApi.loadavg()[0];
    if (typeof load !== 'number' || !Number.isFinite(load)) return null;
    let cpus = 1;
    if (typeof osApi.availableParallelism === 'function') cpus = osApi.availableParallelism();
    else if (typeof osApi.cpus === 'function') cpus = osApi.cpus().length;
    return load / (cpus >= 1 ? cpus : 1);
  } catch (_e) {
    return null;
  }
}

function hostSlow(ctx, st) {
  try {
    const samples = st.paceSamples;
    if (samples.length >= 2) {
      const sorted = [...samples].sort((a, b) => a - b);
      st.pace = sorted[Math.floor((sorted.length - 1) / 2)];
      return st.pace >= slowPaceMs();
    }
    st.pace = null;
    return typeof ctx.loadRatio === 'number' && ctx.loadRatio >= slowLoadRatio();
  } catch (_e) {
    return false;
  }
}

function skipLogPath() {
  if (process.env.RUN_HOOK_CHAIN_SKIP_LOG) return process.env.RUN_HOOK_CHAIN_SKIP_LOG;
  const projectDir = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  return path.join(projectDir, '.claude', 'logs', 'hook-chain-skips.jsonl');
}

function logChainSkip(row) {
  try {
    const file = skipLogPath();
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.appendFileSync(file, `${JSON.stringify(row)}\n`);
  } catch (e) {
    process.stderr.write(`run-hook-with-bash: could not write ${skipLogPath()} (${e.message})\n`);
  }
}

const SECRET_NAME_SHAPES = 'TOKEN|SECRET|KEY|PASSWORD|PASSWD|CREDENTIAL|COOKIE|AUTH|CHAT_ID|DSN|_URL|CONNECTION|PRIVATE|CERT|BEARER|SIGNATURE|SESSION_ID';
const NAMED_SECRET_ASSIGNMENT = new RegExp(
  `([A-Za-z0-9_]*(?:${SECRET_NAME_SHAPES})[A-Za-z0-9_]*\\s*[=:]\\s*)\\S+`, 'gi',
);
function redactSecrets(text) {
  return String(text)
    .replace(/\b(Bearer|Basic|Token)\s+\S+/gi, '$1 <redacted>')
    // and URL userinfo (`https://user:pass@host`) carry a credential outside
    .replace(/(^|[\s"'])(-u|--user)(\s+)\S+/gi, '$1$2$3<redacted>')
    .replace(/(https?:\/\/)[^\s/@]+:[^\s/@]+(@)/gi, '$1<redacted>$2')
    .replace(NAMED_SECRET_ASSIGNMENT, '$1<redacted>')
    .replace(/(https?:\/\/[^\s/]*\/bot)[^\s/]+/gi, '$1<redacted>')
    .replace(/\b(?:gh[pousr]|xox[baprs])_[A-Za-z0-9_-]{10,}/g, '<redacted>')
    .replace(/\b[A-Za-z0-9_-]{40,}\b/g, '<redacted>');
}

function redactionWindow(text, size) {
  const points = Array.from(text.slice(0, size * 2 + 2));
  if (points.length <= size) return points.join('');
  const cut = points.slice(0, size).join('');
  return /\S/.test(points[size - 1]) && /\S/.test(points[size]) ? cut.replace(/\S+$/, '<redacted>') : cut;
}

const TOOL_CALL_REDACT_WINDOW_CODE_POINTS = 1000;
function toolCallSummary(hookInput) {
  if (!hookInput || typeof hookInput !== 'object') return '';
  const name = typeof hookInput.tool_name === 'string' ? hookInput.tool_name : '';
  const ti = hookInput.tool_input && typeof hookInput.tool_input === 'object' ? hookInput.tool_input : {};
  const detail = ti.command || ti.cmd || ti.file_path || '';
  const summary = redactSecrets(redactionWindow(`${name} ${detail}`.trim(), TOOL_CALL_REDACT_WINDOW_CODE_POINTS));
  return summary.length > 120 ? `${summary.slice(0, 117)}...` : summary;
}

const CALL_ID_SHAPE = /^[A-Za-z0-9_.:-]{1,128}$/;
const TOOL_NAME_SHAPE = /^[A-Za-z0-9_.:-]{1,160}$/;
const EVENT_NAME_SHAPE = /^[A-Za-z]{1,40}$/;

function callIdentity(hookInput) {
  const input = hookInput && typeof hookInput === 'object' ? hookInput : {};
  const pick = (value, shape) => (typeof value === 'string' && shape.test(value) ? value : null);
  return {
    callId: pick(input.tool_use_id, CALL_ID_SHAPE),
    tool: pick(input.tool_name, TOOL_NAME_SHAPE),
    event: pick(input.hook_event_name, EVENT_NAME_SHAPE),
  };
}

function newInvocationId() {
  return crypto.randomBytes(6).toString('hex');
}

function chainOrigin() {
  return process.env.RUN_HOOK_CHAIN_SKIP_LOG || process.env.RUN_HOOK_CHAIN_RUN_LOG ? 'test' : 'production';
}

function bashParseFailure(script, stderr) {
  if (typeof stderr !== 'string') return false;
  for (const [, file] of stderr.matchAll(/^(.+): line [0-9]+: (?:syntax error|unexpected EOF)\b/gm)) {
    if (file === script) return true;
  }
  return false;
}

function recordHookFault(input, script, result) {
  const timedOut = result.error && result.error.code === 'ETIMEDOUT';
  if (!timedOut && result.status === 0) return;
  if (!timedOut && result.status === 2 && !bashParseFailure(script, result.stderr)) return;
  if (!timedOut && result.error && !isRecoverableEpipe(result)) return;
  const { event, callId } = callIdentity(input);
  if (event !== 'PreToolUse' || !callId || chainOrigin() !== 'production') return;
  try {
    const file = process.env.HIMMEL_AGENT_FAULTS_FILE || path.join(os.homedir(), '.himmel', 'state', 'agent-faults.jsonl');
    const name = path.basename(script);
    const row = {
      ts: Math.floor(Date.now() / 1000), v: 1, host: os.hostname(), source: 'run-hook-with-bash',
      kind: timedOut ? 'hook-timeout' : 'hook-crash',
      surface: /^[a-zA-Z0-9._-]{1,120}\.sh$/.test(name) ? name : 'hook',
    };
    fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
    const { O_APPEND, O_CREAT, O_WRONLY, O_NONBLOCK, O_NOFOLLOW } = fs.constants;
    fs.appendFileSync(file, `${JSON.stringify(row)}\n`, {
      mode: 0o600, flag: O_APPEND | O_CREAT | O_WRONLY | O_NONBLOCK | O_NOFOLLOW,
    });
  } catch (_e) {
    return;
  }
}

function rowIdentity(hookInput, invocation, occurrence) {
  const { callId, tool, event } = callIdentity(hookInput);
  return { callId, tool, event, invocation, occurrence, origin: chainOrigin() };
}

// eslint-disable-next-line no-control-regex
const ANSI_SEQUENCE = /\u001b\[[0-?]*[ -/]*[@-~]|\u001b\][^\u0007\u001b]*(?:\u0007|\u001b\\)|\u001b[@-Z\\-_]/g;
// eslint-disable-next-line no-control-regex
const WHITESPACE_CONTROL = /[\u000b\u000c]/g;
// eslint-disable-next-line no-control-regex
const CONTROL_CHARACTER = /[\u0000-\u0008\u000e-\u001f\u007f-\u009f]/g;
const DENY_LINE_MAX_CODE_POINTS = 240;
const DENY_MESSAGE_SCAN_MAX = 65536;
const DENY_REDACT_WINDOW_CODE_POINTS = 1000;
const LINE_BREAK = new RegExp('[\\r\\n' + String.fromCharCode(0x2028, 0x2029) + ']+');

function denyLine(message) {
  if (typeof message !== 'string') return null;
  const first = message
    .slice(0, DENY_MESSAGE_SCAN_MAX)
    .replace(ANSI_SEQUENCE, '')
    .replace(WHITESPACE_CONTROL, ' ')
    .replace(CONTROL_CHARACTER, '')
    .split(LINE_BREAK)
    .map((line) => line.trim())
    .find(Boolean);
  if (!first) return null;
  return Array.from(redactSecrets(redactionWindow(first, DENY_REDACT_WINDOW_CODE_POINTS))).slice(0, DENY_LINE_MAX_CODE_POINTS).join('');
}

function runLogPath() {
  if (process.env.RUN_HOOK_CHAIN_RUN_LOG) return process.env.RUN_HOOK_CHAIN_RUN_LOG;
  const projectDir = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  return path.join(projectDir, '.claude', 'logs', 'hook-runs.jsonl');
}

function shouldLogRun(callId) {
  if (process.env.RUN_HOOK_CHAIN_RUN_LOG) return true;
  if (process.env.RUN_HOOK_CHAIN_SKIP_LOG) return false;
  return callId !== null;
}

function logChainRun(ctx, st, code) {
  const { callId, tool, event } = callIdentity(ctx.hookInput);
  if (!shouldLogRun(callId)) return;
  try {
    const file = runLogPath();
    fs.mkdirSync(path.dirname(file), { recursive: true });
    const row = {
      ts: new Date(ctx.startedAt).toISOString(),
      v: 1,
      origin: chainOrigin(),
      event,
      session: ctx.sessionId,
      callId,
      tool,
      invocation: ctx.invocation,
      exit: code,
      elapsed: Date.now() - ctx.startedAt,
      host: {
        declaredS: ctx.declaredS,
        loadRatio: typeof ctx.loadRatio === 'number' ? Math.round(ctx.loadRatio * 100) / 100 : null,
        pace: st.pace,
        stretched: st.stretched,
        preClockMs: ctx.preClockMs,
      },
      fast: ctx.fast,
      members: st.runs,
    };
    fs.appendFileSync(file, `${JSON.stringify(row)}\n`);
  } catch (_e) {
  }
}

function parseJsonObject(text) {
  if (!String(text).trim()) return null;
  try {
    const value = JSON.parse(text);
    return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
  } catch (_e) {
    return null;
  }
}

function isDeny(output) {
  if (!output) return false;
  if (output.decision === 'block') return true;
  return Boolean(output.hookSpecificOutput) && output.hookSpecificOutput.permissionDecision === 'deny';
}

function mergeHookOutputs(items, onDrop = () => {}) {
  const hookOutput = {};
  const reasons = [];
  const contexts = [];
  const messages = [];
  let decision = null;
  let halted = false;
  let stopReason = null;

  for (const { source, output } of items) {
    for (const key of Object.keys(output)) {
      if (!MERGEABLE_TOP_KEYS.has(key)) onDrop(key, source);
    }
    if (output.continue === false) halted = true;
    if (typeof output.stopReason === 'string' && output.stopReason) stopReason = output.stopReason;
    if (typeof output.systemMessage === 'string' && output.systemMessage) messages.push(output.systemMessage);

    const specific = output.hookSpecificOutput;
    if (!specific || typeof specific !== 'object') continue;
    for (const key of Object.keys(specific)) {
      if (!MERGEABLE_HOOK_KEYS.has(key)) onDrop(`hookSpecificOutput.${key}`, source);
    }
    if (!hookOutput.hookEventName && typeof specific.hookEventName === 'string') {
      hookOutput.hookEventName = specific.hookEventName;
    }
    if (specific.permissionDecision === 'ask') decision = 'ask';
    else if (specific.permissionDecision === 'allow' && decision !== 'ask') decision = 'allow';
    if (typeof specific.permissionDecisionReason === 'string' && specific.permissionDecisionReason) {
      reasons.push(specific.permissionDecisionReason);
    }
    if (typeof specific.additionalContext === 'string' && specific.additionalContext) {
      contexts.push(specific.additionalContext);
    }
  }

  if (decision) hookOutput.permissionDecision = decision;
  if (reasons.length) hookOutput.permissionDecisionReason = reasons.join(' | ');
  if (contexts.length) hookOutput.additionalContext = contexts.join('\n');

  const merged = {};
  if (Object.keys(hookOutput).length) merged.hookSpecificOutput = hookOutput;
  if (messages.length) merged.systemMessage = messages.join('\n');
  if (halted) merged.continue = false;
  if (stopReason !== null) merged.stopReason = stopReason;
  return merged;
}

function readAllStdin() {
  try {
    return fs.readFileSync(0, 'utf8');
  } catch (_e) {
    return '';
  }
}

function isRecoverableEpipe(result) {
  if (!result.error || result.error.code !== 'EPIPE') return false;
  return typeof result.status === 'number' || typeof result.signal === 'string';
}

function budgetConsumer(memberTimings, chainDeadline) {
  let consumer = null;
  for (const entry of memberTimings) {
    const budgetShare = Math.max(0, Math.min(entry.elapsedMs, chainDeadline - entry.startedAt));
    if (budgetShare > 0 && (!consumer || budgetShare > consumer.budgetShare)) {
      consumer = { ...entry, budgetShare };
    }
  }
  return consumer;
}

function chainRefusal(members) {
  const seen = new Set();
  for (const member of members) {
    if (seen.has(member)) {
      process.stderr.write(`run-hook-with-bash: duplicate chain member ${member}; refusing to run chain\n`);
      return 2;
    }
    seen.add(member);
    let stat = null;
    try {
      stat = fs.statSync(member);
    } catch (_e) {
      stat = null;
    }
    if (!stat || !stat.isFile()) {
      process.stderr.write(`run-hook-with-bash: chain member not found: ${member}; refusing to run chain\n`);
      return 2;
    }
  }
  return null;
}

function hookChildEnv() {
  const env = { ...process.env, LC_COLLATE: 'C' };
  if (process.platform === 'darwin' || Object.prototype.hasOwnProperty.call(env, 'LC_ALL')) env.LC_ALL = 'C';
  return env;
}

function spawnMember(bash, member, input, bound, env = hookChildEnv()) {
  const result = spawnSync(bash, [member], {
    input,
    env,
    encoding: 'utf8',
    timeout: bound,
    killSignal: 'SIGKILL',
    maxBuffer: MEMBER_MAX_BUFFER,
    detached: true,
  });
  if (result.pid && result.error && (result.error.code === 'ETIMEDOUT' || result.error.code === 'ENOBUFS')) {
    try { process.kill(-result.pid, 'SIGKILL'); } catch (_e) { }
  }
  return result;
}

let running = null;

function stopMember(child) {
  if (!killProcessGroup(child.pid)) child.kill('SIGKILL');
}

function startMember(bash, member, input, bound, env) {
  return new Promise((resolve) => {
    const out = { stdout: [], stderr: [] };
    const bytes = { stdout: 0, stderr: 0 };
    let child = null;
    let ended = null;
    let inputError = null;
    let timer = null;
    let settled = false;
    const finish = (error = null) => {
      if (settled) return;
      settled = true;
      running = null;
      clearTimeout(timer);
      const text = (name) => Buffer.concat(out[name]).subarray(0, MEMBER_MAX_BUFFER).toString('utf8');
      resolve({ status: null, signal: null, ...ended, error: error || inputError, stdout: text('stdout'), stderr: text('stderr') });
    };
    const cut = (error) => {
      if (settled) return;
      stopMember(child);
      finish(error);
      for (const stream of child.stdio) stream.destroy();
      child.unref();
    };
    const limit = (code) => Object.assign(new Error(`spawn ${bash} ${code}`), { code });
    try {
      child = spawn(bash, [member], { env, detached: true });
    } catch (error) {
      finish(error);
      return;
    }
    running = child;
    child.on('error', finish);
    if (!child.stdout) return;
    for (const name of ['stdout', 'stderr']) {
      child[name].on('error', (error) => cut(Object.assign(new Error(`${name}: ${error.message}`), { code: 'EREAD' })));
      child[name].on('data', (chunk) => {
        out[name].push(chunk);
        bytes[name] += chunk.length;
        if (bytes[name] > MEMBER_MAX_BUFFER) cut(limit('ENOBUFS'));
      });
    }
    child.stdin.on('error', (error) => { inputError = error; });
    child.on('exit', (status, signal) => {
      ended = { status, signal };
      if (signal === null) return;
      let read = -1;
      const drain = () => {
        const now = bytes.stdout + bytes.stderr;
        if (now === read) return cut(null);
        read = now;
        return setImmediate(setImmediate, drain);
      };
      drain();
    });
    child.on('close', () => finish());
    child.stdin.end(input);
    timer = setTimeout(() => setImmediate(() => {
      if (!ended || ended.signal === null) cut(limit('ETIMEDOUT'));
    }), bound);
  });
}

function skipLifecycleMember(result, member, bound, memberStart, sessionId, hookInput, identity) {
  const basename = path.basename(member);
  const elapsed = Date.now() - memberStart;
  if (result.error.code === 'ETIMEDOUT' || result.error.code === 'ENOBUFS') {
    logChainSkip({
      ts: new Date().toISOString(),
      action: 'skip',
      member: basename,
      budget: bound,
      elapsed,
      reason: result.error.code,
      sessionId,
      toolCall: toolCallSummary(hookInput),
      ...identity,
    });
    process.stderr.write(
      `run-hook-with-bash: SKIP ${basename} (budget=${bound}ms elapsed=${elapsed}ms) — guard did not evaluate this call.\n`,
    );
  } else {
    process.stderr.write(
      `run-hook-with-bash: lifecycle member ${basename} skipped: ${result.error.message}\n`,
    );
  }
}

function runLifecycleChain(members, bash, input, sessionId, hookInput, childEnv = hookChildEnv(), integrityCache = new Map()) {
  const lifecycleDeadline = Date.now() + chainBudgetMs();
  const invocation = newInvocationId();
  const seen = new Map();
  for (const member of members) {
    const occurrence = (seen.get(member) || 0) + 1;
    seen.set(member, occurrence);
    const integrity = verifyProjectHookIntegrity(member, sessionId, integrityCache);
    if (!integrity.ok) {
      denyIntegrityMismatch(member, integrity.relPath, integrity.reason, sessionId, hookInput, REPAIR_REFUSE_ENV);
      continue;
    }
    const bound = Math.max(MIN_MEMBER_TIMEOUT_MS, Math.min(memberTimeoutMs(), lifecycleDeadline - Date.now()));
    const memberStart = Date.now();
    const result = spawnMember(bash, member, input, bound, childEnv);
    if (result.error && !isRecoverableEpipe(result)) {
      skipLifecycleMember(result, member, bound, memberStart, sessionId, hookInput, rowIdentity(hookInput, invocation, occurrence));
      continue;
    }
    if (result.stderr) process.stderr.write(result.stderr);
    const body = String(result.stdout || '').replace(/\n$/, '');
    if (body) process.stdout.write(`${body}\n`);
  }
  return 0;
}

const NEXT_MEMBER = Symbol('next-member');
const REPAIR_SKIP = Symbol('repair-skip');

function repairLine(member, hookInput) {
  return `himmel hook-integrity: REPAIR ${repairCommand(hookInput)} — ${path.basename(member)} drifted from its pin and was not run for this call`;
}

function gateMemberIntegrity(member, ctx, st) {
  const integrity = verifyProjectHookIntegrity(member, ctx.sessionId, ctx.integrityCache);
  if (!integrity.ok) {
    if (repairSkip(member, integrity, ctx.hookInput, ctx.sessionId, REPAIR_REFUSE_ENV)) {
      process.stderr.write(`${repairLine(member, ctx.hookInput)}\n`);
      return REPAIR_SKIP;
    }
    denyIntegrityMismatch(member, integrity.relPath, integrity.reason, ctx.sessionId, ctx.hookInput, REPAIR_REFUSE_ENV);
    const notice = skipNotice(ctx.hookInput, member, integrity);
    if (notice === null) return 2;
    const output = { systemMessage: notice };
    st.emitters.push({ source: 'hook-integrity', output, raw: `${JSON.stringify(output)}\n` });
    return NEXT_MEMBER;
  }
  if (integrity.unvouched && st.unvouchedMember === null) st.unvouchedMember = member;
  return undefined;
}

function memberTimeBounds(mustRun, input, ctx, st) {
  const memberWindow = memberTimeoutMs(Buffer.byteLength(input));
  const budgetBound = Math.max(MIN_MEMBER_TIMEOUT_MS, Math.min(memberWindow, ctx.chainDeadline - Date.now()));
  const sharedBound = Math.max(1, Math.min(budgetBound, ctx.entryDeadline - Date.now()));
  const starved = mustRun && sharedBound < memberWindow;
  const mustRunWindow = Math.min(Math.max(memberWindow, MIN_MEMBER_TIMEOUT_MS), ctx.entryDeadline - Date.now());
  if (mustRun && ctx.declaredS !== null && hostSlow(ctx, st)) {
    const now = Date.now();
    const floored = Math.max(memberWindow, MIN_MEMBER_TIMEOUT_MS);
    ctx.entryDeadline = ctx.declaredDeadline;
    st.stretched += 1;
    return {
      bound: Math.min(floored * SLOW_HOST_STRETCH, ctx.declaredDeadline - now),
      starved,
      stretched: true,
      baseBudget: Math.min(floored, ctx.fastDeadline - now),
    };
  }
  return { bound: mustRun ? mustRunWindow : sharedBound, starved, stretched: false };
}

function windowFields(win) {
  return { budget: win.bound, ...(win.stretched ? { stretched: true, baseBudget: win.baseBudget } : {}) };
}

function denyIfEntryExhausted(basename, bound, ctx, st, fields) {
  recordIncident(ctx, st, basename, {
    action: 'deny',
    reason: 'ENTRY_DEADLINE',
    budget: bound,
    elapsed: 0,
    starved: true,
    message: 'must-run guard was left no safe window before the entry deadline; failing closed',
    fields,
  });
  const consumer = budgetConsumer(st.memberTimings, ctx.chainDeadline);
  const consumerNote = consumer
    ? ` must-run guard was left no safe window before the entry deadline; the shared chain budget was mostly spent by ${consumer.basename} (${consumer.elapsedMs}ms); failing closed.`
    : ` must-run guard was left no safe window before the entry deadline; failing closed.`;
  process.stderr.write(`run-hook-with-bash: DENY ${basename} (entry deadline exhausted) —${consumerNote}\n`);
  return 2;
}

function recordIncident(ctx, st, basename, incident) {
  const { action, reason, budget, elapsed, starved, message, fields = {} } = incident;
  const deny = action === 'deny' ? { denyLine: denyLine(message) } : {};
  logChainSkip({
    ts: new Date().toISOString(),
    action,
    member: basename,
    budget,
    elapsed,
    reason,
    sessionId: ctx.sessionId,
    toolCall: toolCallSummary(ctx.hookInput),
    ...(starved ? { starved: true } : {}),
    ...rowIdentity(ctx.hookInput, ctx.invocation, st.occurrence),
    ...deny,
  });
  st.runs.push({ member: basename, occurrence: st.occurrence, outcome: action, reason, elapsed, budget, ...fields, ...deny });
}

function handleMemberRunError(result, basename, memberStart, elapsed, win, ctx, st) {
  const { bound, starved, mustRun, fields } = win;
  const overran = { ETIMEDOUT: true, ENOBUFS: true };
  if (!overran[result.error.code]) {
    st.runs.push({
      member: basename,
      occurrence: st.occurrence,
      outcome: 'deny',
      reason: 'SPAWN',
      elapsed,
      ...fields,
      denyLine: denyLine('the hook interpreter failed to start; failing closed'),
    });
    process.stderr.write(`run-hook-with-bash: failed to start ${ctx.bash}: ${result.error.message}\n`);
    return 2;
  }
  recordIncident(ctx, st, basename, {
    action: mustRun ? 'deny' : 'skip',
    reason: result.error.code,
    budget: bound,
    elapsed,
    starved: mustRun && starved,
    message: `must-run guard did not evaluate this call within its ${bound}ms window; failing closed`,
    fields,
  });
  if (mustRun) {
    const consumer = starved ? budgetConsumer(st.memberTimings, ctx.chainDeadline) : null;
    const consumerNote = consumer
      ? ` must-run guard did not evaluate this call within its ${bound}ms window; the shared chain budget was mostly spent by ${consumer.basename} (${consumer.elapsedMs}ms); failing closed.`
      : ` must-run guard did not evaluate this call; failing closed.`;
    process.stderr.write(
      `run-hook-with-bash: DENY ${basename} (budget=${bound}ms elapsed=${elapsed}ms) —${consumerNote}\n`,
    );
    return 2;
  }
  process.stderr.write(
    `run-hook-with-bash: SKIP ${basename} (budget=${bound}ms elapsed=${elapsed}ms) — guard did not evaluate this call.\n`,
  );
  st.memberTimings.push({ basename, elapsedMs: elapsed, startedAt: memberStart });
  if (st.carriedStatus === 0) st.carriedStatus = 1;
  return NEXT_MEMBER;
}

function denyCrashedMustRun(result, basename, stderr) {
  const rawStatus = result.status;
  const crashed = rawStatus === null || (typeof rawStatus === 'number' && rawStatus !== 0 && rawStatus !== 2);
  if (!crashed) return undefined;
  const reason = rawStatus === null ? `signal ${result.signal}` : `rc=${rawStatus}`;
  process.stderr.write(
    `run-hook-with-bash: DENY ${basename} (${reason}) — must-run guard crashed instead of deciding; failing closed.\n`,
  );
  if (stderr.trim()) {
    process.stderr.write(`run-hook-with-bash: ${basename} stderr: ${stderr.trim()}\n`);
  }
  return 2;
}

function readinessProtocolFault(result, stdout) {
  if (result.status === 2) return null;
  if (result.status === 0) return stdout === '' ? null : 'output on exit 0';
  return result.status === null ? `signal ${result.signal}` : `rc=${result.status}`;
}

function denyReadinessProtocolFault(basename, fault) {
  process.stderr.write(`run-hook-with-bash: DENY ${basename} (${fault}) — readiness guard left its allow/deny protocol; failing closed.\n`);
  return 2;
}

function jsonBlockReason(output) {
  return output && (output.decision === 'block' ? output.reason
    : output.hookSpecificOutput && output.hookSpecificOutput.permissionDecisionReason);
}

function relayDeny(output, stdout, stderr) {
  const blockReason = jsonBlockReason(output);
  if (typeof blockReason === 'string' && blockReason.trim() && !stderr.trim()) {
    process.stderr.write(`${blockReason}\n`);
  }
  process.stdout.write(stdout);
  process.stderr.write(stderr);
  return 2;
}

function collectMemberOutput(result, basename, stdout, stderr, st, run) {
  const status = typeof result.status === 'number' ? result.status : 2;
  const output = parseJsonObject(stdout);

  if (status === 2 || (status === 0 && isDeny(output))) {
    const blockReason = jsonBlockReason(output);
    run.outcome = 'deny';
    run.reason = 'RULE';
    run.denyLine = denyLine(stderr.trim() ? stderr : typeof blockReason === 'string' ? blockReason : '');
    return relayDeny(output, stdout, stderr);
  }
  if (status === 0 && output) {
    st.emitters.push({ source: basename, output, raw: stdout });
  } else if (stdout.trim()) {
    st.held.push(stdout.endsWith('\n') ? stdout : `${stdout}\n`);
  }
  if (stderr) st.held.push(stderr);
  if (status !== 0) {
    run.outcome = 'error';
    run.reason = `rc=${status}`;
    if (st.carriedStatus === 0) st.carriedStatus = status;
  }
  return undefined;
}

const LEG = ['HIMMEL_WORKER', 'HIMMEL_CONSOLE_LEG'];
const SUBJECT_ROWS = new Map(Object.entries({
  'guard-merge-compound.sh': { words: ['merge-on-green'] },
  'check-cr-marker-on-pr-create.sh': { words: ['gh'] },
  'block-fork-sync-pr.sh': { words: ['gh'] },
  'block-jira-compound-write.sh': { words: ['jira'] },
  'block-tail-pipe-on-gates.sh': { words: ['.sh'] },
  'read-clamp.sh': { need: ['HIMMEL_CONSOLE_LEG'] },
  'block-git-stash.sh': { words: ['stash', 'update-ref', 'symbolic-ref'] },
  'block-bare-qmd-query.sh': { words: ['qmd', 'tmux', 'screen', 'pwsh', 'powershell'] },
  'block-rogue-claude-schedule.sh': { words: ['claude'] },
  'guard-relay-writes.sh': { need: ['HIMMEL_CONSOLE_RELAY'] },
  'block-subagent-release-operator.sh': { words: ['release', 'decision', 'chief-target'], whole: true },
  'block-station-load-test.sh': { need: LEG, words: ['xargs', 'parallel', 'stress', '.sh', '.bash', '.py', '.js', '.mjs', '.cjs'] },
  'block-unbounded-tmp-walk.sh': { words: ['himmel_tmp'], whole: true },
  'guard-chief-ctl-role.sh': { words: ['chief', 'thread-doc', 'himmel_cp_token_file', 'chief_ctl_role_ok', 'succeed-token-file', 'env'], whole: true },
  'guard-outside-issue-create.sh': { words: ['issue', 'sh', 'env'] },
  'allow-thread-resolve.sh': { words: ['thread-resolve-action-cli'] },
  'block-docker-privesc.sh': { words: ['docker', 'podman'] },
  'block-infra-destroy.sh': { words: ['terraform', 'tofu', 'terragrunt', 'pulumi', 'kubectl', 'oc', 'helm', 'aws', 'gcloud', 'az', 'psql', 'mysql', 'mariadb', 'sqlite3', 'sqlcmd', 'duckdb', 'clickhouse-client', 'mongosh', 'redis-cli', 'valkey-cli', 'dropdb', 'dropuser', 'mysqladmin', 'prisma', 'docker', 'podman'] },
  'block-merged-pr-commit.sh': { words: ['commit'] },
  'block-unresolved-cr-merge.sh': { words: ['merge'] },
  'block-worker-write-fence.sh': { need: LEG },
  'block-graphify-egress.sh': { words: ['graphify'] },
  'block-lesson-enforcement-writes.sh': { need: ['HIMMEL_LESSON_LOOP'] },
  'guard-chief-foreground.sh': { need: ['HIMMEL_CONSOLE_DOC'] },
  'guard-chief-kill.sh': { need: ['HIMMEL_CONSOLE_DOC'] },
  'block-agent-native-egress.sh': { words: ['agent-native', 'agent_native', 'higgsfield', '\\u'], whole: true },
  'guard-judge-writes.sh': { words: ['judge'], whole: true, or: ['HIMMEL_CONSOLE_JUDGE'] },
  'guard-rm-writes.sh': { words: ['release'], whole: true, or: ['HIMMEL_RELEASE_MANAGER', 'HIMMEL_SIGNER'] },
  'block-vault-sweep.sh': { need: ['HIMMEL_VAULT_SWEEP_DENY'] },
}));
const SUBJECT_PINS = {
  'guard-merge-compound.sh': ['4f08bafc18fa41e1c3e53478702b40d90b5eb1ebc583d88b7489518926625487', '../lib/git-clean.sh', 'lib/hook-jq.sh'],
  'check-cr-marker-on-pr-create.sh': ['25a23da1b643dfa1410b625b776853e65d128437df48ceee8b1482b28bf68758', '../lib/lane-grants.sh', '../lib/nwo.sh', '../lib/portable-timeout.sh', '../lib/pr-head-reviewed.sh', 'lib/hook-jq.sh'],
  'block-fork-sync-pr.sh': ['ead6721fab27067f2efa6df999f1b77dbeff577117e8d43dcdb14bfae109ad24'],
  'block-jira-compound-write.sh': ['1767a5e21776df91660198913e8621e4b76cef5d0635fe3be12be1fd7f529b98', '../guardrails/lib.sh', 'auto-approve-safe-bash.sh', 'lib/hook-jq.sh'],
  'block-tail-pipe-on-gates.sh': ['fed49d3a19ad7705342b996c9a73c54dd3c92611e6bfdd33f821c675530ab545', '../guardrails/lib.sh', '../lib/bash-ast.sh', 'lib-cmdpos-clean.sh', 'lib/guard-unwrap.sh', 'lib/hook-jq.sh', 'lib/shell-tokenize.sh'],
  'read-clamp.sh': ['410373071be7eee1a04624c09078ab0ea4a52f64dce11de0de3f5ac5ccc65745', '../guardrails/lib.sh', '../lib/bash-ast.sh', '../lib/guard-empty-expansion.sh', '../lib/sha256-bin.sh', 'block-read-secrets.sh', 'lib/guard-unwrap.sh', 'lib/hook-jq.sh', 'lib/read-clamp-state.sh', 'lib/shell-tokenize.sh'],
  'block-git-stash.sh': ['3f09a334f565b7a85b3362df20f32633b91f6c2200e99ff9d4c79b40bb550eaf', '../lib/bash-ast.sh', 'lib/hook-jq.sh'],
  'block-bare-qmd-query.sh': ['46b590700ca6ce3af4b9513261e3d698c78573b88a58121ae108d00d54881500', '../lib/bash-ast.sh', '../lib/guard-empty-expansion.sh', 'lib/hook-jq.sh'],
  'block-rogue-claude-schedule.sh': ['e89787d85e8dbdb127c90c5eb3b49b43869d7b2874f74fd78bc40e073177c336', '../lib/workflow-guards.sh', 'lib/hook-jq.sh'],
  'guard-relay-writes.sh': ['4a8cb86a2caa8593858308fd9177b37289144382c1c8617b9d0be92b7ccc80a1', '../lib/handover-path.sh', '../lib/load-dotenv.sh', 'lib/guard-unwrap.sh', 'lib/hook-jq.sh', 'lib/shell-tokenize.sh'],
  'block-subagent-release-operator.sh': ['70b7e725a7b492f8f148d9692d8f1ae888fc5a3399e9f587d22be69865dd8034', 'lib/hook-jq.sh'],
  'block-station-load-test.sh': ['a7f1a4ba0254b1f1d37452c58e93f74e960efbced5243a9b3df33357855fcdff', 'lib/hook-jq.sh'],
  'block-unbounded-tmp-walk.sh': ['3ba8430cd456c4aa5482ba09d5fc0879f8c2f26f675d75619cf9c5fb5c492b87', '../lib/guard-empty-expansion.sh', 'lib/hook-jq.sh'],
  'guard-chief-ctl-role.sh': ['c258c6fb540254ec4ca131c70520cbc7721abbaa40785165c14b1809cf77b394'],
  'guard-outside-issue-create.sh': ['7a963529804a8239e25f0665bd411c7d33238450de03446ee69044bf8e33375e', '../lib/canon-path.sh', '../lib/git-clean.sh', '../lib/nwo.sh', '../lib/outside-issue-search.sh', '../lib/prim.sh', 'lib/guard-unwrap.sh', 'lib/hook-jq.sh', 'lib/shell-tokenize.sh'],
  'allow-thread-resolve.sh': ['06858d4ad02fd0f725ef19d8f20d9dddf0aa3417bacce96e9bbe97759216a7a4', '../lib/git-clean.sh', 'lib/hook-jq.sh'],
  'block-docker-privesc.sh': ['82ec7632f0aa856192d6ce6ab9daf3eea2dec017662c917cb66c01ac0233848d', '../lib/bash-ast.sh', 'lib/hook-jq.sh'],
  'block-infra-destroy.sh': ['68c1490445bc84a627a5edd023bffb15761b1ff844b5fc9e9b9a72d2867c148d', '../lib/bash-ast.sh', 'infra-destroy-verbs.json', 'lib/guard-unwrap.sh', 'lib/hook-jq.sh', 'lib/shell-tokenize.sh'],
  'block-merged-pr-commit.sh': ['b03a05846ce06a416e67c01c61e08f1e96c3521027d7b7133bbc3ef13a8bb7b7', '../lib/branch-shipped.sh', '../lib/canon-path.sh', '../lib/coderabbit-available.sh', '../lib/coderabbit-body-findings.sh', '../lib/coderabbit-signal.sh', '../lib/coderabbit-trigger-ledger.sh', '../lib/critics-config.sh', '../lib/forge-bitbucket.sh', '../lib/forge-github.sh', '../lib/forge-localgit.sh', '../lib/forge-none.sh', '../lib/forge.sh', '../lib/gh-graphql-budget.sh', '../lib/gh-quota.sh', '../lib/gh-read.sh', '../lib/load-dotenv.sh', '../lib/model-family.cjs', '../lib/nwo.sh', '../lib/prim.sh', '../lib/project-mode.sh', '../lib/resolve-node.sh', '../lib/review-ledger-evidence.sh', '../lib/review-merge-gate.sh', '../lib/timeout-bin.sh', 'lib/hook-jq.sh'],
  'block-unresolved-cr-merge.sh': ['0fc3a5a61b652b5bb596b6f4fe2462ec81e0ff8d585d3802e298766c9232d9a4', '../lib/canon-path.sh', '../lib/ci-green-gate.sh', '../lib/coderabbit-available.sh', '../lib/coderabbit-body-findings.sh', '../lib/coderabbit-signal.sh', '../lib/coderabbit-trigger-ledger.sh', '../lib/critics-config.sh', '../lib/forge-bitbucket.sh', '../lib/forge-github.sh', '../lib/forge-localgit.sh', '../lib/forge-none.sh', '../lib/forge.sh', '../lib/gh-graphql-budget.sh', '../lib/gh-quota.sh', '../lib/gh-read.sh', '../lib/git-clean.sh', '../lib/go-gate.sh', '../lib/handover-path.sh', '../lib/himmel-tmp.sh', '../lib/interaction-call.sh', '../lib/load-dotenv.sh', '../lib/model-family.cjs', '../lib/nwo.sh', '../lib/prim.sh', '../lib/project-mode.sh', '../lib/resolve-node.sh', '../lib/review-ledger-evidence.sh', '../lib/review-merge-gate.sh', '../lib/timeout-bin.sh', '../lib/user-slug.sh', 'lib/hook-jq.sh'],
  'block-worker-write-fence.sh': ['952f52147bf48152d47ef229f00e84bac22802db956552a2bb03967626e45975', 'lib/hook-jq.sh'],
  'block-graphify-egress.sh': ['c227bbbb798549b7559f1f451b6aac03a592b34fb035ac701336c6cef5f617c3', '../guardrails/graphify-fence.sh', '../guardrails/lib.sh', '../guardrails/phi-egress-lib.sh', '../lib/bash-ast.sh', '../lib/handover-path.sh', 'lib/hook-jq.sh'],
  'block-lesson-enforcement-writes.sh': ['0bdb236c4135bd97b9bf20140ec2bac4841b322ceb1f939cff52135d1d622e7a', '../guardrails/lesson-write-fence.sh', '../guardrails/lib.sh', 'lib/hook-jq.sh'],
  'guard-chief-foreground.sh': ['374ca1f042a15463de16d4921f3844e8aaa8458ecb5690f4167afee49e166af8', '../lib/bash-ast.sh', '../lib/session-name.sh', 'lib/hook-jq.sh'],
  'guard-chief-kill.sh': ['d8b2da33f4737e6f449806607392571a4bcf3d866b89e859e2c6e754caab86f9', '../lanes/lib/claude-sessions.sh', '../lib/proc-descendants.sh', '../lib/session-name.sh', 'lib/guard-unwrap.sh', 'lib/hook-jq.sh', 'lib/shell-tokenize.sh'],
  'block-agent-native-egress.sh': ['5bc67d6aff6a6d1da7889329038ee4617d1c4b22e41b4b7f97c91644f4335f7e'],
  'guard-judge-writes.sh': ['e3e495c5e9806d120bcce284e3915368ad361c7cf5e1415a9f62d6d04989ffd6'],
  'guard-rm-writes.sh': ['6819b9a196d58e328cc6504131beb732391b1f0cde816d0a47026bb92a2f4def'],
  'block-vault-sweep.sh': ['c28b2eb1db37a10449c481254c5ba822fcb145585861c46e9c78364e7a7d904d', 'block-agent-native-egress.sh'],
};
const PLAIN_COMMAND_RE = /^[A-Za-z0-9 _./:=,@+%-]+$/;
const SUBJECT_LOG_BYTES = 8 * 1024 * 1024;

function subjectCall(call, raw) {
  const command = call && call.tool_name === 'Bash' && call.tool_input ? call.tool_input.command : null;
  if (typeof command !== 'string' || !PLAIN_COMMAND_RE.test(command)) return null;
  const lower = command.toLowerCase();
  if (lower.includes('eval')) return null;
  const jq = process.platform === 'win32' ? 'jq.exe' : 'jq';
  if (!(process.env.PATH || '').split(path.delimiter).some((dir) => dir && runnable(path.join(dir, jq)))) return null;
  let on = false;
  try {
    on = fs.readFileSync(path.join(os.homedir(), '.himmel', 'chain-subject.conf'), 'utf8').trim() === 'on';
  } catch {
    on = false;
  }
  return { command: lower, whole: `${raw}\n${JSON.stringify(call)}`.toLowerCase(), on, reviewed: new Map() };
}

function runnable(file) {
  try {
    fs.accessSync(file, fs.constants.X_OK);
    return fs.statSync(file).isFile();
  } catch {
    return false;
  }
}

function asReviewed(member, reviewed) {
  if (!reviewed.has(member)) {
    let same = false;
    try {
      const [pin, ...loads] = SUBJECT_PINS[path.basename(member)];
      const digest = crypto.createHash('sha256').update(fs.readFileSync(member));
      for (const file of loads) digest.update(fs.readFileSync(path.join(path.dirname(member), file)));
      same = digest.digest('hex') === pin;
    } catch {
      same = false;
    }
    reviewed.set(member, same);
  }
  return reviewed.get(member);
}

function subjectAbsent(member, subject) {
  const row = subject && SUBJECT_ROWS.get(path.basename(member));
  if (!row || !asReviewed(member, subject.reviewed)) return false;
  const set = (name) => Boolean(process.env[name]);
  if (row.need && !row.need.some(set)) return true;
  if (!row.words || (row.or && row.or.some(set))) return false;
  const text = row.whole ? subject.whole : subject.command;
  return !row.words.some((word) => text.includes(word));
}

function subjectNote(file, line) {
  try {
    const dir = path.join(os.homedir(), '.himmel', 'log', 'subject');
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const full = path.join(dir, file);
    const held = fs.statSync(full, { throwIfNoEntry: false });
    if (held && held.size >= SUBJECT_LOG_BYTES) return;
    fs.appendFileSync(full, `${line}\n`, { mode: 0o600 });
  } catch {
    return;
  }
}

function subjectCount(member, result) {
  const name = path.basename(member);
  subjectNote('would-skip.log', name);
  if (result.status !== 0 || result.stdout || result.stderr) subjectNote('answered.log', `${name} ${result.status}`);
}

function runChainMember(member, ctx, st) {
  const basename = path.basename(member);
  st.occurrence = (st.occurrences.get(basename) || 0) + 1;
  st.occurrences.set(basename, st.occurrence);
  const gated = gateMemberIntegrity(member, ctx, st);
  if (gated !== undefined) {
    const skipped = gated === NEXT_MEMBER || gated === REPAIR_SKIP;
    st.runs.push({
      member: basename,
      occurrence: st.occurrence,
      outcome: skipped ? 'skip' : 'deny',
      reason: gated === REPAIR_SKIP ? 'INTEGRITY-REPAIR' : 'INTEGRITY',
      elapsed: 0,
      ...(skipped ? {} : { denyLine: denyLine('hook script differs from its integrity record') }),
    });
    return skipped ? undefined : gated;
  }
  const absent = subjectAbsent(member, ctx.subject);
  if (absent && ctx.subject.on) {
    st.runs.push({ member: basename, occurrence: st.occurrence, outcome: 'skip', reason: 'SUBJECT', elapsed: 0 });
    return undefined;
  }
  const mustRun = MUST_RUN_CHAIN_MEMBERS.has(basename);
  const win = memberTimeBounds(mustRun, ctx.input, ctx, st);
  const { bound, starved } = win;
  const fields = mustRun ? windowFields(win) : {};
  if (mustRun && bound < MIN_MEMBER_TIMEOUT_MS) return denyIfEntryExhausted(basename, bound, ctx, st, fields);
  const memberStart = Date.now();
  const result = spawnMember(ctx.bash, member, ctx.input, bound, ctx.childEnv);
  const elapsed = Date.now() - memberStart;
  recordHookFault(ctx.hookInput, member, result);
  if (absent) subjectCount(member, result);
  if (result.error && !isRecoverableEpipe(result)) {
    const handled = handleMemberRunError(result, basename, memberStart, elapsed, { bound, starved, mustRun, fields }, ctx, st);
    return handled === NEXT_MEMBER ? undefined : handled;
  }
  st.memberTimings.push({ basename, elapsedMs: elapsed, startedAt: memberStart });
  st.paceSamples.push(elapsed);
  const stdout = result.stdout || '';
  const stderr = result.stderr || '';
  const run = { member: basename, occurrence: st.occurrence, outcome: 'allow', elapsed, ...fields };
  st.runs.push(run);
  if (mustRun) {
    const crashed = denyCrashedMustRun(result, basename, stderr);
    if (crashed !== undefined) {
      run.outcome = 'deny';
      run.reason = 'CRASH';
      run.denyLine = denyLine('must-run guard crashed instead of deciding; failing closed');
      return crashed;
    }
  }
  if (basename === READINESS_GUARD) {
    const fault = readinessProtocolFault(result, stdout);
    if (fault !== null) {
      run.outcome = 'deny';
      run.reason = 'PROTOCOL';
      run.denyLine = denyLine('readiness guard left its allow/deny protocol; failing closed');
      return denyReadinessProtocolFault(basename, fault);
    }
  }
  return collectMemberOutput(result, basename, stdout, stderr, st, run);
}

function finishChain(st, sessionId) {
  const { emitters, held, carriedStatus, unvouchedMember } = st;
  if (held.length) process.stderr.write(held.join(''));

  const deliverable = emitters.length > 0 || carriedStatus === 0;
  const unvouchedNotice = unvouchedMember === null || !deliverable ? null : takeUnvouchedNotice(sessionId, unvouchedMember);
  if (unvouchedNotice) {
    process.stderr.write(`${unvouchedNotice}\n`);
    const output = { systemMessage: unvouchedNotice };
    if (emitters.length === 0) {
      process.stdout.write(`${JSON.stringify(output)}\n`);
      return carriedStatus;
    }
    emitters.push({ source: 'hook-integrity', output, raw: `${JSON.stringify(output)}\n` });
  }
  if (emitters.length === 0) return carriedStatus;
  if (emitters.length === 1) {
    process.stdout.write(emitters[0].raw);
    return 0;
  }
  const merged = mergeHookOutputs(emitters, (key, source) => {
    process.stderr.write(`run-hook-with-bash: chain: dropping unmergeable key ${key} from ${source}\n`);
  });
  process.stdout.write(`${JSON.stringify(merged)}\n`);
  return 0;
}

const UNROLL_MAX_ITEMS = 16;
const UNROLL_MAX_BYTES = 8 * 1024;
const UNROLL_BUDGET_MS = 2000;
const UNROLL_ITEM_RE = /^[A-Za-z0-9._/@%+:,-][A-Za-z0-9._/@%+=:,-]*$/;
const UNROLL_NAME_RE = /^[a-z][a-z0-9_]*$/;
const UNROLL_HOOK_ARRAY_RE = /_functions$/;
const UNROLL_SPECIAL_NAMES = new Set([
  'aliases', 'argv', 'auto_resume', 'builtins', 'cdpath', 'commands', 'dirstack', 'dis_aliases', 'dis_builtins',
  'dis_functions', 'dis_functions_source', 'dis_galiases', 'dis_patchars', 'dis_reswords',
  'dis_saliases', 'epochtime', 'errnos', 'fignore', 'fpath', 'funcfiletrace', 'funcsourcetrace',
  'funcstack', 'functions', 'functions_source', 'functrace', 'galiases', 'histchars', 'history',
  'historywords', 'jobdirs', 'jobstates', 'jobtexts', 'keymaps', 'langinfo', 'mailpath', 'manpath',
  'mapfile', 'module_path', 'modules', 'nameddirs', 'options', 'parameters', 'patchars', 'path',
  'pipestatus', 'prompt', 'psvar', 'reswords', 'saliases', 'signals', 'status', 'sysparams',
  'termcap', 'terminfo', 'userdirs', 'usergroups', 'watch', 'widgets', 'zcurses_attrs',
  'zcurses_colors', 'zcurses_keycodes', 'zcurses_windows', 'zsh_eval_context',
  'zsh_scheduled_events',
]);
const UNROLL_BODY_TYPES = new Set([
  'CallExpr', 'BinaryCmd', 'Block', 'Subshell', 'IfClause', 'CmdSubst', 'ProcSubst',
  'Word', 'Lit', 'SglQuoted', 'DblQuoted', 'ParamExp',
]);
const UNROLL_COMMANDS = new Set([
  'cat', 'cmp', 'cut', 'diff', 'du', 'echo', 'file', 'git', 'grep', 'head', 'jq', 'ls', 'readlink',
  'realpath', 'rg', 'sort', 'stat', 'tail', 'uniq', 'wc',
]);
const PARAM_EXP_OPERATORS = ['Excl', 'Length', 'Width', 'Index', 'Slice', 'Repl', 'Names', 'Exp'];

function shfmt(args, input, deadline) {
  const remaining = deadline - Date.now();
  if (remaining <= 0) return null;
  const result = spawnSync('shfmt', args, {
    input,
    encoding: 'utf8',
    timeout: remaining,
    killSignal: 'SIGKILL',
    maxBuffer: MEMBER_MAX_BUFFER,
  });
  return !result.error && result.status === 0 ? result.stdout : null;
}

function parseShell(text, deadline) {
  const out = shfmt(['--to-json', '-ln', 'bash'], text, deadline);
  return out === null ? null : parseJsonObject(out);
}

function countWord(text, word) {
  return (text.match(new RegExp(`(?<![A-Za-z0-9_])${word}(?![A-Za-z0-9_])`, 'g')) || []).length;
}

function isNameRef(node, name) {
  return Boolean(node) && node.Type === 'ParamExp' && Boolean(node.Param) && node.Param.Value === name;
}

function isCommandName(word) {
  const parts = (word && word.Parts) || [];
  return parts.length === 1 && parts[0].Type === 'Lit' && UNROLL_COMMANDS.has(parts[0].Value);
}

function bodyRefs(body, name, src) {
  const refs = [];
  let ok = true;
  const visit = (node, quoted, siblings) => {
    if (!ok || !node || typeof node !== 'object') return;
    if (Array.isArray(node)) {
      for (const child of node) visit(child, quoted, siblings);
      return;
    }
    if (node.Hdoc || (node.Type && !UNROLL_BODY_TYPES.has(node.Type))) { ok = false; return; }
    if (node.Type === 'CallExpr' && ((node.Assigns && node.Assigns.length) || !isCommandName((node.Args || [])[0]))) { ok = false; return; }
    if (node.Type === 'ParamExp') {
      if (PARAM_EXP_OPERATORS.some((key) => node[key])) { ok = false; return; }
      if (node.Short && '[:({'.includes(src.subarray(node.End.Offset, node.End.Offset + 1).toString('utf8'))) { ok = false; return; }
    }
    if (isNameRef(node, name)) {
      if (!quoted && siblings.some((part) => part.Type === 'Lit' && /[{}]|~[^/]*$/.test(part.Value))) { ok = false; return; }
      refs.push(node);
      return;
    }
    for (const [key, value] of Object.entries(node)) {
      if (!value || typeof value !== 'object') continue;
      if (node.Type === 'CmdSubst') visit(value, false, siblings);
      else if (key === 'Parts') visit(value, quoted || node.Type === 'DblQuoted', value);
      else visit(value, quoted, siblings);
    }
  };
  visit(body, false, []);
  return ok ? refs : null;
}

function unrollableLoop(stmt, src) {
  const loop = stmt.Cmd;
  if (!loop || loop.Type !== 'ForClause' || loop.Select) return null;
  if (stmt.Negated || stmt.Background || (stmt.Redirs && stmt.Redirs.length)) return null;
  const iter = loop.Loop;
  if (!iter || iter.Type !== 'WordIter') return null;
  const name = iter.Name.Value;
  if (!UNROLL_NAME_RE.test(name) || UNROLL_SPECIAL_NAMES.has(name) || UNROLL_HOOK_ARRAY_RE.test(name)
    || Object.hasOwn(process.env, name)) return null;
  const items = iter.Items || [];
  if (items.length === 0 || items.length > UNROLL_MAX_ITEMS) return null;
  const words = [];
  for (const item of items) {
    const parts = item.Parts || [];
    if (parts.length !== 1 || parts[0].Type !== 'Lit' || !UNROLL_ITEM_RE.test(parts[0].Value)) return null;
    words.push(parts[0].Value);
  }
  const body = loop.Do;
  const bodyText = src.subarray(loop.DoPos.Offset + 2, loop.DonePos.Offset).toString('utf8');
  const refs = bodyRefs(body, name, src);
  if (refs === null || countWord(bodyText, name) !== refs.length) return null;
  const outside = src.subarray(0, stmt.Pos.Offset).toString('utf8') + src.subarray(stmt.End.Offset).toString('utf8');
  if (countWord(outside, name) !== 0) return null;
  return { name, words, body };
}

function substituteWord(node, name, word) {
  if (Array.isArray(node)) return node.map((child) => substituteWord(child, name, word));
  if (!node || typeof node !== 'object') return node;
  if (isNameRef(node, name)) return { Type: 'Lit', Value: word };
  const copy = {};
  for (const [key, value] of Object.entries(node)) {
    if (key !== 'Comments' && !isPosition(value)) copy[key] = substituteWord(value, name, word);
  }
  return copy;
}

function isPosition(value) {
  return Boolean(value) && typeof value === 'object' && 'Offset' in value && 'Line' in value;
}

function normalizeTree(node) {
  if (Array.isArray(node)) {
    const out = [];
    for (const child of node.map(normalizeTree)) {
      const last = out[out.length - 1];
      if (last && last.Type === 'Lit' && child && child.Type === 'Lit') out[out.length - 1] = { Type: 'Lit', Value: last.Value + child.Value };
      else out.push(child);
    }
    return out;
  }
  if (!node || typeof node !== 'object') return node;
  const copy = {};
  for (const [key, value] of Object.entries(node)) {
    if (key !== 'Comments' && !isPosition(value)) copy[key] = normalizeTree(value);
  }
  return copy;
}

function unrollCommand(command) {
  if (typeof command !== 'string' || Buffer.byteLength(command) > UNROLL_MAX_BYTES) return null;
  if (countWord(command, 'for') === 0 || countWord(command, 'done') === 0) return null;
  const deadline = Date.now() + UNROLL_BUDGET_MS;
  const tree = parseShell(command, deadline);
  if (!tree || !Array.isArray(tree.Stmts)) return null;
  const src = Buffer.from(command, 'utf8');
  const pieces = [];
  const expected = [];
  let cursor = 0;
  let prefixChecked = true;
  for (const stmt of tree.Stmts) {
    const loop = prefixChecked ? unrollableLoop(stmt, src) : null;
    if (!loop) {
      if (prefixChecked && bodyRefs([stmt], null, src) === null) prefixChecked = false;
      expected.push(stmt);
      continue;
    }
    const stmts = loop.words.flatMap((word) => substituteWord(loop.body, loop.name, word));
    const printed = shfmt(['--from-json', '-ln', 'bash'], JSON.stringify({ Type: 'File', Stmts: stmts }), deadline);
    if (printed === null) return null;
    pieces.push(src.subarray(cursor, stmt.Pos.Offset).toString('utf8'), printed);
    cursor = stmt.End.Offset;
    expected.push(...stmts);
  }
  if (pieces.length === 0) return null;
  pieces.push(src.subarray(cursor).toString('utf8'));
  const unrolled = pieces.join('');
  if (Buffer.byteLength(unrolled) > UNROLL_MAX_BYTES) return null;
  const check = parseShell(unrolled, deadline);
  if (!check || JSON.stringify(normalizeTree(check.Stmts)) !== JSON.stringify(normalizeTree(expected))) return null;
  return unrolled;
}

function claudeLane(input, hookInput, memberInput) {
  return Boolean(hookInput)
    && hookInput.tool_name === 'Bash'
    && memberInput === input
    && !Object.prototype.hasOwnProperty.call(hookInput, 'himmel_lane');
}

function guardPayload(input, hookInput) {
  if (!hookInput || hookInput.hook_event_name !== 'PreToolUse' || hookInput.tool_name !== 'Bash') return input;
  const toolInput = hookInput.tool_input;
  if (!toolInput || typeof toolInput !== 'object') return input;
  let unrolled;
  try {
    unrolled = unrollCommand(toolInput.command);
  } catch (_e) {
    return input;
  }
  if (unrolled === null) return input;
  return JSON.stringify({ ...hookInput, tool_input: { ...toolInput, command: unrolled } });
}

function translatedInput(input, sessionId, integrityCache, hookScript, hookInput) {
  let libs;
  try {
    libs = verifyRunnerLibs(__dirname, sessionId, integrityCache, hookScript !== undefined && isNeverBypassHook(hookScript));
  } catch (error) {
    libs = { ok: false, relPath: RUNNER_LIBS.join(', '), reason: `the integrity check threw: ${error.message}` };
  }
  if (!libs.ok) {
    const call = parseJsonObject(input);
    if (!(call && typeof call.tool_name === 'string')) return { text: input };
    if (repairSkip(__filename, libs, hookInput, sessionId, REPAIR_REFUSE_ENV)) {
      process.stderr.write(`${repairLine(libs.relPath, hookInput)}\n`);
      return { text: input };
    }
    denyIntegrityMismatch(__filename, libs.relPath, libs.reason, sessionId, hookInput, REPAIR_REFUSE_ENV);
    return { refuse: `harness tool translation files failed their integrity check (${libs.relPath})` };
  }
  let result;
  try {
    result = require('./lib/harness-tool-translate.js').translateToolCall(input);
  } catch (error) {
    const call = parseJsonObject(input);
    result = call && typeof call.tool_name === 'string'
      ? { refuse: `harness tool translation failed to load: ${error.message}` }
      : { text: input };
  }
  if (result.refuse) process.stderr.write(`run-hook-with-bash: ${result.refuse}\n`);
  return result;
}

function runChain(members, lifecycle = false, entryTimeoutS = null) {
  const refusal = chainRefusal(members);
  if (refusal !== null) return refusal;

  const bash = resolveBash();
  if (!bash) {
    process.stderr.write('run-hook-with-bash: no usable Bash interpreter found; refusing to run hook\n');
    return 2;
  }

  const input = readAllStdin();
  const hookInput = parseJsonObject(input);
  const sessionId = hookInput && typeof hookInput.session_id === 'string' ? hookInput.session_id : null;
  const integrityCache = new Map();
  const translated = translatedInput(input, sessionId, integrityCache, undefined, hookInput);
  if (translated.refuse) return 2;
  const memberInput = translated.text;
  const memberCall = memberInput === input ? hookInput : parseJsonObject(memberInput);
  const childEnv = hookChildEnv();

  if (lifecycle) return runLifecycleChain(members, bash, memberInput, sessionId, hookInput, childEnv, integrityCache);

  const chainStartedAt = Date.now();
  const fastDeadline = chainStartedAt + entryTimeoutMs() - entrySafetyMarginMs();
  const declared = entryTimeoutS !== null;
  const declaredDeadline = declared ? Math.floor(performance.timeOrigin + entryTimeoutS * 1000 - declaredMarginMs(entryTimeoutS)) : null;
  const ctx = {
    bash,
    childEnv,
    integrityCache,
    input: guardPayload(memberInput, memberCall),
    hookInput,
    subject: subjectCall(memberCall, guardPayload(memberInput, memberCall)),
    fast: { verdict: 'none', reason: claudeLane(input, hookInput, memberInput) ? 'not-consulted' : 'lane' },
    sessionId,
    startedAt: chainStartedAt,
    invocation: newInvocationId(),
    chainDeadline: chainStartedAt + chainBudgetMs(),
    entryDeadline: declared ? Math.min(fastDeadline, declaredDeadline) : fastDeadline,
    fastDeadline,
    declaredS: entryTimeoutS,
    declaredDeadline,
    loadRatio: declared ? readLoadRatio() : null,
    preClockMs: Math.max(0, Math.round(chainStartedAt - performance.timeOrigin)),
  };
  const st = {
    emitters: [],
    unvouchedMember: null,
    held: [],
    carriedStatus: 0,
    memberTimings: [],
    paceSamples: [],
    pace: null,
    stretched: 0,
    runs: [],
    occurrences: new Map(),
    occurrence: 0,
  };

  let code;
  for (const member of members) {
    code = runChainMember(member, ctx, st);
    if (code !== undefined) break;
  }
  if (code === undefined) code = finishChain(st, sessionId);
  logChainRun(ctx, st, code);
  return code;
}

function failClosedIsActive(when) {
  return Boolean(when) && process.env[when.name] === when.value;
}

function resolveMember(spec, preRead) {
  const active = failClosedIsActive(spec.failClosedWhen);
  let input = preRead;
  let untrusted = false;
  if (spec.himmelScope) {
    const gated = himmelScopeGate(spec.optional, active, preRead);
    if (gated.out) return { exit: 0 };
    ({ untrusted, input } = gated);
  }
  if (spec.optional && (untrusted || !fs.existsSync(spec.script))) {
    return resolveMissingGuard(spec.script, spec.failClosedWhen, active, input, untrusted);
  }
  return { script: spec.script, input };
}

let scopeSkipAnswer = null;

function scopeSkips(spec) {
  if (!spec.himmelScope || failClosedIsActive(spec.failClosedWhen)) return false;
  if (scopeSkipAnswer === null) {
    const run = runScopeLib('skip');
    scopeSkipAnswer = Boolean(run) && run.status === 0;
  }
  return scopeSkipAnswer;
}

function parseAnswer(stdout) {
  return parseJsonObject(stdout.trim());
}

function says(text) {
  return typeof text === 'string' && /[^\s\p{C}\uFFFD]/u.test(text);
}

function wellFormed(text) {
  return text.replace(/\p{Cs}/gu, '\uFFFD');
}

function sound(text) {
  return typeof text === 'string' && wellFormed(text) === text;
}

function plainRefusal(output) {
  const { decision, reason, hookSpecificOutput: specific, systemMessage, ...rest } = output;
  if (Object.keys(rest).length || !(systemMessage === undefined || sound(systemMessage))) return null;
  const note = systemMessage === undefined ? {} : { systemMessage };
  if (specific === undefined) return decision === 'block' && says(reason) && sound(reason) ? { decision, reason, ...note } : null;
  if (decision !== undefined || reason !== undefined || !specific) return null;
  const { hookEventName, permissionDecision, permissionDecisionReason, ...more } = specific;
  if (Object.keys(more).length || hookEventName !== 'PreToolUse' || permissionDecision !== 'deny') return null;
  if (!says(permissionDecisionReason) || !sound(permissionDecisionReason)) return null;
  return { hookSpecificOutput: { hookEventName, permissionDecision, permissionDecisionReason }, ...note };
}

function denyReason(output) {
  const specific = output.hookSpecificOutput || {};
  return wellFormed([output.reason, specific.permissionDecisionReason].find(says) || '');
}

function refuseEach(member, { output = null, stderr = '', why = '' }) {
  const name = path.basename(member);
  const deny = isDeny(output);
  const reason = deny ? denyReason(output) : '';
  const texts = [reason, stderr.trim() === reason.trim() ? '' : stderr, why && `run-hook-with-bash: DENY ${name} (${why}) — failing closed.`]
    .filter(says);
  if (texts.length === 0) texts.push(`run-hook-with-bash: DENY ${name} — it refused without a text.`);
  if (deny) {
    const plain = { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: texts[0].trim() } };
    process.stdout.write(`${JSON.stringify(plainRefusal(output) || plain)}\n`);
  }
  process.stderr.write(texts.map((text) => (text.endsWith('\n') ? text : `${text}\n`)).join(''));
  return 2;
}

function keysIn(json) {
  return [...json.matchAll(/("[^"\\]*(?:\\.[^"\\]*)*")(\s*:)?/g)].filter((m) => m[2]).map((m) => JSON.parse(m[1]));
}

function countKeys(value) {
  if (!value || typeof value !== 'object') return 0;
  return Object.values(value).reduce((n, part) => n + countKeys(part), Array.isArray(value) ? 0 : Object.keys(value).length);
}

function plainAllow(output, stdout) {
  const { hookSpecificOutput: specific, systemMessage, ...rest } = output;
  const { hookEventName, permissionDecision, permissionDecisionReason, additionalContext, ...more } = specific;
  return permissionDecision === 'allow' && hookEventName === 'PreToolUse' && Object.keys({ ...rest, ...more }).length === 0
    && [systemMessage, permissionDecisionReason, additionalContext].every((text) => text === undefined || sound(text))
    && !/^\s*\uFEFF|\uFEFF\s*$|\uFFFD/.test(stdout);
}

function uncarried(output, stdout) {
  if (!output) return '';
  const specific = output.hookSpecificOutput || {};
  if (specific.updatedInput !== undefined) return 'updatedInput';
  if (specific.permissionDecision === 'defer') return 'permissionDecision "defer"';
  const keys = keysIn(stdout.trim());
  if (keys.length > countKeys(output) && keys.some((key) => key === 'decision' || key === 'permissionDecision')) return 'a decision in an answer that gives a key twice';
  return specific.permissionDecision === 'allow' && !plainAllow(output, stdout) ? 'an "allow" that is not in the plain form' : '';
}

function withoutDecision(output) {
  const specific = output.hookSpecificOutput;
  if (!specific || typeof specific !== 'object') return output;
  const { permissionDecision: _decision, permissionDecisionReason: _reason, ...hookSpecificOutput } = specific;
  return { ...output, hookSpecificOutput };
}

function judgeEach(result, member, { mustRun, bound, bash }, st) {
  const name = path.basename(member);
  const { status, signal, error, stdout, stderr } = result;
  const output = parseAnswer(stdout);
  const late = Boolean(error) && error.code === 'ETIMEDOUT';
  const refuse = (why) => refuseEach(member, { output, stderr: stderr.slice(0, OVERFLOW_HEAD_CHARS), why });
  if (error && error.code === 'ENOBUFS') return refuse(`it wrote more than ${MEMBER_MAX_BUFFER} bytes, so its answer cannot be read`);
  if (error && error.code === 'EREAD') return refuse(`its output could not be read: ${error.message}`);
  if (error && !late && !isRecoverableEpipe(result)) return refuse(`failed to start ${bash}: ${error.message}`);
  if (signal) return refuseEach(member, { output, stderr, why: mustRun || !stderr.trim() ? `signal ${signal}` : '' });
  if (mustRun && status !== 2 && (late || status !== 0 || stdout)) {
    return refuseEach(member, { output, stderr, why: late ? `no answer within ${bound} ms` : `exit ${status}${stdout ? ' with output' : ''}` });
  }
  if (status === 2 && !stdout.trim().startsWith('{') && says(stderr)) {
    process.stdout.write(stdout);
    process.stderr.write(stderr);
    return 2;
  }
  const plain = status === 0 && isDeny(output) ? plainRefusal(output) : null;
  if (plain) {
    process.stdout.write(`${JSON.stringify(plain)}\n`);
    process.stderr.write(stderr);
    return 0;
  }
  if (status === 2 || isDeny(output)) return refuseEach(member, { output, stderr });
  const odd = uncarried(output, stdout);
  if (odd) return refuseEach(member, { stderr, why: `a chain cannot pass on ${odd}` });
  if (late && status === null) {
    st.held.push(`run-hook-with-bash: SKIP ${name} (budget=${bound}ms) — guard did not evaluate this call.\n`);
    return undefined;
  }
  if (output) {
    const keeps = status === 0 || (output.hookSpecificOutput && output.hookSpecificOutput.permissionDecision === 'ask');
    st.emitters.push({ source: name, output: keeps ? output : withoutDecision(output) });
  }
  const brokenJson = !output && /^\s*\{[^]*\}\s*$/.test(stdout);
  if (status === 0 && !brokenJson) {
    st.asides.push(stderr);
    return undefined;
  }
  st.held.push(stderr || `run-hook-with-bash: ${name} failed (${brokenJson ? 'its output is no valid JSON' : `rc=${status}`}).\n`);
  return undefined;
}

function finishEach(st, sessionId) {
  const { emitters, held, asides, unvouchedMember } = st;
  const notice = unvouchedMember !== null ? takeUnvouchedNotice(sessionId, unvouchedMember) : null;
  if (notice) {
    asides.push(`${notice}\n`);
    emitters.push({ source: 'hook-integrity', output: { systemMessage: notice } });
  }
  if (held.length) emitters.push({ source: 'failed members', output: { systemMessage: held.join('').trimEnd() } });
  if (emitters.length === 0) {
    if (asides.some(Boolean)) process.stderr.write(asides.join(''));
    return 0;
  }
  const merged = mergeHookOutputs(emitters, (key, source) => {
    process.stderr.write(`run-hook-with-bash: chain: dropping unmergeable key ${key} from ${source}\n`);
  });
  if (merged.hookSpecificOutput) merged.hookSpecificOutput.hookEventName = 'PreToolUse';
  process.stdout.write(`${JSON.stringify(merged, (_key, value) => (typeof value === 'string' ? wellFormed(value) : value))}\n`);
  if (asides.some(Boolean)) process.stderr.write(asides.join(''));
  return 0;
}

async function runEachMember(spec, ctx, st) {
  if (scopeSkips(spec)) return undefined;
  const { exit, script } = resolveMember(spec, ctx.input);
  if (exit === 0 && scopeFailed) return refuseEach(spec.script, { why: 'the question whether this is a himmel project failed' });
  if (exit !== undefined) return exit || undefined;
  const gated = gateMemberIntegrity(script, ctx, st);
  if (gated !== undefined) return gated === NEXT_MEMBER || gated === REPAIR_SKIP ? undefined : gated;
  const mustRun = MUST_RUN_CHAIN_MEMBERS.has(path.basename(script)) && (!spec.failClosedWhen || failClosedIsActive(spec.failClosedWhen));
  const absent = subjectAbsent(script, ctx.subject);
  if (absent && ctx.subject.on) return undefined;
  const bound = spec.windowMs;
  const left = Math.max(0, Math.floor(ctx.entryDeadline - performance.now()));
  if (left < bound) return refuseEach(script, { why: `${left} ms left in this entry, its window is ${bound} ms` });
  const result = await startMember(ctx.bash, script, ctx.input, bound, ctx.childEnv);
  recordHookFault(ctx.hookInput, script, result);
  if (absent) subjectCount(script, result);
  return judgeEach(result, script, { mustRun, bound, bash: ctx.bash }, st);
}

async function readCall() {
  const chunks = [];
  for await (const chunk of process.stdin) chunks.push(chunk);
  return Buffer.concat(chunks).toString('utf8');
}

let eachEnded = false;

async function runEach(members, entryTimeoutS) {
  const code = await judgeCall(members, entryTimeoutS);
  eachEnded = true;
  return code;
}

async function judgeCall(members, entryTimeoutS) {
  const bash = resolveBash();
  if (!bash) {
    process.stderr.write('run-hook-with-bash: no usable Bash interpreter found; refusing to run hook\n');
    return 2;
  }
  const input = await readCall();
  const hookInput = parseJsonObject(input);
  if (!hookInput) {
    process.stderr.write('run-hook-with-bash: no readable call on stdin; failing closed\n');
    return 2;
  }
  const sessionId = typeof hookInput.session_id === 'string' ? hookInput.session_id : null;
  const integrityCache = new Map();
  const translated = translatedInput(input, sessionId, integrityCache, undefined, hookInput);
  if (translated.refuse) return 2;
  const ctx = {
    bash,
    childEnv: hookChildEnv(),
    integrityCache,
    input: translated.text,
    hookInput,
    subject: subjectCall(parseJsonObject(translated.text), translated.text),
    sessionId,
    entryDeadline: entryTimeoutS * 1000 - EACH_ENTRY_RESERVE_MS,
  };
  const st = { emitters: [], unvouchedMember: null, held: [], asides: [] };
  for (const spec of members) {
    let code;
    try {
      code = await runEachMember(spec, ctx, st);
    } catch (error) {
      code = refuseEach(spec.script, { why: `the runner failed: ${error && error.message}` });
    }
    if (code !== undefined) return code;
  }
  return finishEach(st, sessionId);
}

const GIT_REDIRECT_VARS = [
  'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE',
  'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_PREFIX',
  'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE',
  'GIT_REPLACE_REF_BASE', 'GIT_SHALLOW_FILE', 'GIT_CONFIG',
  'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT',
];
const REPAIR_REFUSE_ENV = [...GIT_REDIRECT_VARS, 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_SYSTEM', 'GIT_EXEC_PATH'];

function scrubbedGitEnv() {
  const env = { ...process.env };
  for (const name of GIT_REDIRECT_VARS) delete env[name];
  return env;
}

const NEVER_SKIP_OUTSIDE_HIMMEL = new Set([READINESS_GUARD, 'guard-chief-kill.sh']);

function gitOut(dir, args) {
  const run = spawnSync('git', ['-C', dir, ...args], { encoding: 'utf8', timeout: 5000, stdio: ['ignore', 'pipe', 'ignore'], env: scrubbedGitEnv() }); // git-env-ok: env from scrubbedGitEnv() drops every GIT_* redirect var
  if (run.error) return { unknown: true };
  return { unknown: false, ok: run.status === 0, out: String(run.stdout).trim() };
}

function resolveProjectDir(hookInput) {
  const fromEnv = process.env.CLAUDE_PROJECT_DIR;
  if (fromEnv) return fromEnv;
  const cwd = hookInput && typeof hookInput.cwd === 'string' ? hookInput.cwd : '';
  if (path.isAbsolute(cwd)) {
    const top = gitOut(cwd, ['rev-parse', '--show-toplevel']);
    return top.ok && top.out ? top.out : cwd;
  }
  return process.cwd();
}

function pluginLocalCopy(base) {
  const root = process.env.CLAUDE_PLUGIN_ROOT;
  if (!root || !path.isAbsolute(root)) return null;
  for (const sub of ['scripts', 'hooks']) {
    const candidate = path.join(root, sub, base);
    if (fs.existsSync(candidate)) return candidate;
  }
  return null;
}

function isUnderDir(dir, root) {
  const rel = path.relative(root, dir);
  return rel === '' || (rel !== '..' && !rel.startsWith(`..${path.sep}`) && !path.isAbsolute(rel));
}

function himmelScopeLib() {
  for (const candidate of [path.join(__dirname, 'lib', 'himmel-scope.sh'), path.join(__dirname, '..', 'lib', 'himmel-scope.sh')]) {
    if (fs.existsSync(candidate)) return candidate;
  }
  return null;
}

let scopeFailed = false;

function runScopeLib(...args) {
  const lib = himmelScopeLib();
  if (!lib) return null;
  const run = spawnSync('sh', [lib, ...args], { encoding: 'utf8', timeout: 5000, stdio: ['ignore', 'pipe', 'ignore'], env: scrubbedGitEnv() }); // git-env-ok: env from scrubbedGitEnv() drops every GIT_* redirect var
  if (run.error || run.signal || run.status > 1) scopeFailed = true;
  if (run.error) return null;
  return run;
}

const scopeAnswers = new Map();

function himmelScopeOf(dir) {
  if (!scopeAnswers.has(dir)) scopeAnswers.set(dir, readHimmelScope(dir));
  return scopeAnswers.get(dir);
}

function readHimmelScope(dir) {
  try {
    if (typeof dir !== 'string' || !path.isAbsolute(dir)) return 'unknown';
    const run = runScopeLib('scope', dir);
    if (!run || run.status !== 0) return 'unknown';
    const word = String(run.stdout).trim();
    return ['himmel', 'adopted', 'out'].includes(word) ? word : 'unknown';
  } catch (_e) {
    return 'unknown';
  }
}

function inHimmelScope(dir) {
  return himmelScopeOf(dir) !== 'out';
}

function himmelRepoCopy(base) {
  try {
    const repoEnv = process.env.HIMMEL_REPO;
    if (!repoEnv || !path.isAbsolute(repoEnv)) return null;
    const repo = fs.realpathSync.native(repoEnv);
    const hooked = runScopeLib('primary-hooked', repo);
    if (!hooked || hooked.status !== 0) return null;
    const candidate = path.join(repo, 'scripts', 'hooks', base);
    if (!fs.statSync(candidate).isFile()) return null;
    fs.accessSync(candidate, fs.constants.R_OK);
    return candidate;
  } catch (_e) {
    return null;
  }
}

function resolveMissingGuard(hookScript, failClosedWhen, failClosedActive, preRead = null, untrusted = false) {
  if (!failClosedActive) return { exit: 0 };
  const input = preRead === null ? readAllStdin() : preRead;
  const missingInput = parseJsonObject(input);
  const projectDir = resolveProjectDir(missingInput);
  const payloadCwd = missingInput && typeof missingInput.cwd === 'string' ? missingInput.cwd : '';
  const emptyPrefix = !process.env.CLAUDE_PROJECT_DIR && hookScript.startsWith('/scripts/hooks/');
  if (!untrusted && emptyPrefix && fs.existsSync(path.join(projectDir, hookScript))) return { script: path.join(projectDir, hookScript), input };
  const hookName = path.basename(hookScript, path.extname(hookScript));
  const local = pluginLocalCopy(path.basename(hookScript));
  if (local) return { script: local, input };
  if (!NEVER_SKIP_OUTSIDE_HIMMEL.has(path.basename(hookScript)) && !inHimmelScope(projectDir) && !inHimmelScope(payloadCwd)) {
    process.stderr.write(`${hookName}: not a himmel project (${projectDir}) - ${failClosedWhen.display} guard skipped\n`);
    return { exit: 0 };
  }
  const adopted = himmelScopeOf(projectDir) === 'adopted' || himmelScopeOf(payloadCwd) === 'adopted';
  const repoCopy = NEVER_SKIP_OUTSIDE_HIMMEL.has(path.basename(hookScript)) || adopted ? himmelRepoCopy(path.basename(hookScript)) : null;
  if (repoCopy && (adopted || (himmelScopeOf(projectDir) !== 'himmel' && himmelScopeOf(payloadCwd) !== 'himmel'))) return { script: repoCopy, input };
  process.stderr.write(`${hookName}: hook script missing while ${failClosedWhen.display} (stale checkout?) - failing closed\n`);
  return { exit: 2 };
}

function sameDir(left, right) {
  try {
    return fs.realpathSync.native(left) === fs.realpathSync.native(right);
  } catch (_e) {
    return left === right;
  }
}

function untrustedProject(dir, failClosedActive) {
  const scope = himmelScopeOf(dir);
  return failClosedActive ? scope !== 'himmel' : scope === 'out' || scope === 'unknown';
}

function himmelScopeGate(optional, failClosedActive, preRead) {
  const projectEnv = process.env.CLAUDE_PROJECT_DIR || '';
  const mixedPair = Boolean(projectEnv) && optional && !sameDir(projectEnv, process.cwd());
  if (!failClosedActive && projectEnv && !mixedPair) {
    return { untrusted: optional && untrustedProject(projectEnv, failClosedActive), input: preRead };
  }
  const input = preRead === null ? readAllStdin() : preRead;
  const hookInput = parseJsonObject(input);
  const projectDir = resolveProjectDir(hookInput);
  const payloadCwd = hookInput && typeof hookInput.cwd === 'string' ? hookInput.cwd : '';
  let untrusted = false;
  if (!failClosedActive && !projectEnv && himmelScopeOf(payloadCwd) === 'out') return { out: true };
  if (optional && (failClosedActive || mixedPair)) untrusted = untrustedProject(projectDir, failClosedActive);
  else if (optional && !projectEnv) untrusted = himmelScopeOf(payloadCwd) === 'unknown';
  return { untrusted, input };
}

function main() {
  let parsed;
  try {
    parsed = parseHookArgs(process.argv.slice(2));
  } catch (error) {
    process.stderr.write(`run-hook-with-bash: ${error.message}\n`);
    process.exit(2);
  }

  const { hookArgs, optional, failClosedWhen, chain, each, lifecycle, entryTimeoutS, himmelScope } = parsed;
  if (each) {
    process.exitCode = 2;
    const verdict = process.env.RUN_NODE_VERDICT === '1' ? { 0: 90, 2: 92 } : { 0: 0, 2: 2 };
    delete process.env.RUN_NODE_VERDICT;
    const end = (why) => {
      eachEnded = true;
      const print = () => fs.writeSync(2, `run-hook-with-bash: the runner failed: ${why}; failing closed\n`);
      for (const step of [() => running && stopMember(running), print]) {
        try {
          step();
        } catch (_e) {
          continue;
        }
      }
      process.exit(verdict[2]);
    };
    process.on('uncaughtException', (error) => end(error && error.message));
    for (const signal of ['TERM', 'INT', 'HUP', 'QUIT', 'ABRT', 'ALRM', 'USR1', 'USR2', 'XCPU', 'VTALRM'].map((s) => `SIG${s}`)) process.on(signal, () => end(`it got ${signal}`));
    process.on('exit', () => {
      if (!eachEnded) end('it ended without a verdict');
    });
    runEach(each, entryTimeoutS).then((code) => { process.exitCode = verdict[code]; });
    return;
  }
  if (chain) {
    process.exitCode = runChain(hookArgs, lifecycle, entryTimeoutS);
    return;
  }

  const failClosedActive = failClosedIsActive(failClosedWhen);
  const resolved = resolveMember({ script: hookArgs[0], optional, failClosedWhen, himmelScope }, null);
  if (resolved.exit !== undefined) process.exit(resolved.exit);
  const hookScript = resolved.script;
  let input = resolved.input;

  hookArgs[0] = hookScript;
  if (input === null) input = readAllStdin();
  const hookInput = parseJsonObject(input);
  const sessionId = hookInput && typeof hookInput.session_id === 'string' ? hookInput.session_id : null;
  const translated = translatedInput(input, sessionId, undefined, hookScript, hookInput);
  if (translated.refuse) process.exit(2);
  const integrity = verifyProjectHookIntegrity(hookScript, sessionId);
  if (!integrity.ok) {
    if (watchdogSkip(hookScript, integrity)) {
      const text = watchdogNotice(integrity);
      process.stderr.write(`${text}\n`);
      const once = takeWatchdogSkipNotice(sessionId, text);
      if (once) process.stdout.write(`${JSON.stringify({ systemMessage: once })}\n`);
      process.exitCode = 0;
      return;
    }
    const report = reportPass(hookScript, integrity, hookInput);
    if (report && report.kind) {
      process.stderr.write(`${reportNotice(report.kind, integrity)}\n`);
      process.exitCode = 0;
      return;
    }
    if (repairSkip(hookScript, integrity, hookInput, sessionId, REPAIR_REFUSE_ENV)) {
      process.stderr.write(`${repairLine(hookScript, hookInput)}\n`);
      process.exitCode = 0;
      return;
    }
    denyIntegrityMismatch(hookScript, integrity.relPath, integrity.reason, sessionId, hookInput, REPAIR_REFUSE_ENV);
    process.exitCode = skipOnNonGatingEvent(hookInput, hookScript, integrity) ? 0 : 2;
    if (report) {
      try {
        process.stderr.write(`${reportDenyLine(report.ctx)}\n`);
      } catch (_e) {
        return;
      }
    }
    return;
  }

  const bash = resolveBash();
  if (!bash) {
    process.stderr.write('run-hook-with-bash: no usable Bash interpreter found; refusing to run hook\n');
    process.exit(2);
  }
  const readinessGuard = failClosedActive && path.basename(hookScript) === READINESS_GUARD;
  const capture = integrity.unvouched === true || readinessGuard;
  const loneDeadlineMs = readinessGuard ? loneGuardTimeoutMs() : 0;
  const result = spawnSync(bash, hookArgs, {
    input: translated.text,
    stdio: ['pipe', capture ? 'pipe' : 'inherit', 'inherit'],
    env: hookChildEnv(),
    ...(capture ? { encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 } : {}),
    ...(readinessGuard ? { timeout: loneDeadlineMs, killSignal: 'SIGKILL', detached: true } : {}),
  });
  const readinessTimeout = readinessGuard && result.error && result.error.code === 'ETIMEDOUT';
  if (readinessTimeout) killProcessGroup(result.pid);
  recordHookFault(hookInput, hookScript, result);
  if (readinessTimeout) {
    process.exit(denyReadinessProtocolFault(path.basename(hookScript), `deadline ${loneDeadlineMs}ms`));
  }
  if (result.error && !isRecoverableEpipe(result)) {
    if (capture && typeof result.stdout === 'string') process.stdout.write(result.stdout);
    process.stderr.write(`run-hook-with-bash: failed to start ${bash}: ${result.error.message}\n`);
    process.exit(2);
  }
  if (readinessGuard) {
    const fault = readinessProtocolFault(result, typeof result.stdout === 'string' ? result.stdout : '');
    if (fault !== null) process.exit(denyReadinessProtocolFault(path.basename(hookScript), fault));
  }
  if (capture) {
    const out = typeof result.stdout === 'string' ? result.stdout : '';
    const parsed = out.trim() ? parseJsonObject(out) : {};
    const deliverable = integrity.unvouched === true && parsed && result.status === 0;
    const notice = deliverable ? takeUnvouchedNotice(sessionId, hookScript) : null;
    if (notice) process.stderr.write(`${notice}\n`);
    if (deliverable && notice) {
      parsed.systemMessage = typeof parsed.systemMessage === 'string' && parsed.systemMessage
        ? `${parsed.systemMessage}\n${notice}` : notice;
      process.stdout.write(`${JSON.stringify(parsed)}\n`);
    } else {
      process.stdout.write(out);
    }
  }
  process.exit(typeof result.status === 'number' ? result.status : 2);
}

module.exports = {
  DEFAULT_CHAIN_BUDGET_MS,
  DEFAULT_ENTRY_TIMEOUT_MS,
  readLoadRatio,
  hostSlow,
  DEFAULT_LONE_GUARD_TIMEOUT_MS,
  loneGuardTimeoutMs,
  MIN_MEMBER_TIMEOUT_MS,
  MUST_RUN_CHAIN_MEMBERS,
  parseHookArgs,
  claudeLane,
  memberTimeoutMs,
  isRecoverableEpipe,
  isUsable,
  mergeHookOutputs,
  resolveBash,
  unrollCommand,
  gitBlobSha1,
  hookIntegrityDir,
  loadIntegrityRecord,
  verifyProjectHookIntegrity,
  denyIntegrityMismatch,
};
if (require.main === module) main();
