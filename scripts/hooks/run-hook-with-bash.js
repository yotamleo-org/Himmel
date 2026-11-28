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
const { spawnSync } = require('node:child_process');
// Directory-relative on purpose: the canonical launcher gets
// scripts/hooks/hook-integrity.js and the vendored plugin copy gets
// marketplace/plugins/himmel-ops/hooks/hook-integrity.js. Both copies of that
// module are byte-identical (test-plugin-hook-bash-wiring.sh proves it).
const {
  RUNNER_LIBS,
  denyIntegrityMismatch,
  gitBlobSha1,
  hookIntegrityDir,
  isPinDrift,
  isProjectMember,
  isWatchdogMember,
  loadIntegrityRecord,
  takeUnvouchedNotice,
  takeWatchdogSkipNotice,
  verifyProjectHookIntegrity,
  verifyRunnerLibs,
} = require('./hook-integrity.js');

// On these events exit 2 does not deny a single action, it keeps
// the session going (Stop/SubagentStop block the stop and feed stderr to the
// model, TeammateIdle/TaskCompleted keep the teammate working, PreCompact
// blocks the compaction). The missing-record deny is permanent for the
// session, so exit 2 here is a loop the model cannot leave. An integrity
// failure on one of them still never runs the hook; it skips it, says so, and
// exits 0. Every other event, including one not listed (a new event, or a
// payload with no hook_event_name), keeps exit 2: a gate must never fail open
// because it did not recognise its caller. Gating, kept at exit 2 on purpose:
// PreToolUse, PermissionRequest, UserPromptSubmit (a deny stops one action or
// prompt, not the session), PostToolUse, PostToolUseFailure, SessionStart,
// Notification, SessionEnd (stderr is shown, nothing loops), PermissionDenied
// (Claude Code ignores its exit code, so exit 2 changes nothing and loops
// nothing; it stays unclassified rather than fail open).
const NON_GATING_EVENTS = new Set(['Stop', 'SubagentStop', 'TeammateIdle', 'TaskCompleted', 'PreCompact']);

// Display text for an integrity failure that carries no reason.
const DRIFT_FALLBACK = 'its content differs from the session pin';

// The skip notice for an integrity failure on a non-gating event, or null when
// the failure must still deny (exit 2).
function skipNotice(hookInput, member, integrity) {
  const event = hookInput && typeof hookInput.hook_event_name === 'string' ? hookInput.hook_event_name : '';
  if (!NON_GATING_EVENTS.has(event)) return null;
  return `himmel hook-integrity: ${path.basename(member)} was NOT run on ${event} `
    + `(${integrity.reason || DRIFT_FALLBACK}); the session is allowed to continue. Start a new session to restore the guard.`;
}

// A pin drift on the fail-open auto-arm-on-cap watchdog (single-hook
// mode only) skips it instead of denying; see isWatchdogMember / isPinDrift.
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

// Returns true when the integrity failure was reported as a skipped hook on a
// non-gating event (caller exits 0), false when it must still deny (exit 2).
// denyIntegrityMismatch writes the reason to stderr; the systemMessage on
// stdout is the channel these events surface to the user.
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

// Hook-integrity verification (rewrite fence and re-pin)
// lives in ./hook-integrity.js, required above — see that file's header for the
// full mechanism, the fail-open cases, and the honest residuals.
/**
 * The entry ceiling a chain may declare: one word, `--entry-timeout-s=<n>`, right
 * after `--chain`, once, never with `--lifecycle`; whole seconds 61 to 600, matched
 * as text (`^[1-9][0-9]*$`), the grammar wire-hook-bash.mjs and launch-guard-p.mjs share.
 */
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

function parseHookArgs(argv) {
  let optional = false;
  let failClosedWhen = null;
  let chain = false;
  let lifecycle = false;
  let entryTimeoutS = null;
  let index = 0;

  while (index < argv.length && argv[index].startsWith('--')) {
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
  // --chain owns every remaining argument as a chain MEMBER, so there is no
  // room left for the single-script options' semantics (extra hook args, an
  // absent-script carve-out). Refusing the combination is cheaper than
  // inventing a meaning for it.
  if (chain && (optional || failClosedWhen)) {
    throw new Error('--chain cannot be combined with --optional/--fail-closed-when');
  }
  // --lifecycle only changes how a CHAIN combines its members' output; on a lone
  // hook the launcher already passes stdout/stderr straight through.
  if (lifecycle && !chain) throw new Error('--lifecycle requires --chain');
  if (entryTimeoutS !== null && lifecycle) throw new Error(`${ENTRY_TIMEOUT_OPTION} cannot be combined with --lifecycle`);
  if (chain && hookArgs.some((arg) => arg.startsWith(ENTRY_TIMEOUT_OPTION))) {
    throw new Error(`${ENTRY_TIMEOUT_OPTION} must come right after --chain, before the members`);
  }
  return { hookArgs, optional, failClosedWhen, chain, lifecycle, entryTimeoutS };
}

// ---------------------------------------------------------------- chain mode
//
// Claude Code launches one command hook per settings.json entry,
// and each of ours is a node + Git Bash pair; a Bash tool call matched 13 of
// them, 11 of those through this launcher. Process launches pin kernel pool
// objects, so the launch COUNT is the lever: `--chain a.sh b.sh
// ...` runs the same guardrails, in the same order, from ONE node process.
// Scope of the win, stated plainly: the N-1 NODE launches go away; the members
// stay one Git Bash each, deliberately (no extra wrapper shell). Twin of the
// Codex-side dispatcher in
// .codex/codex-hook-adapter.sh; same invariants: whole-chain
// validation before any member runs, first deny short-circuits, and a
// side-effecting hook either stays OUT of every chain (auto-arm-on-cap.sh) or
// runs LAST in its chain, so an earlier deny leaves no side effect
// (check-write-hold.sh).
// Its pin-drift skip (watchdogSkip) lives only in main's single-hook integrity branch.

// Claude Code reads our stdout as ONE JSON object (or nothing). These are the
// keys a chain knows how to combine; anything else is dropped with a warning
// rather than silently mis-merged.
const MERGEABLE_TOP_KEYS = new Set(['hookSpecificOutput', 'systemMessage', 'continue', 'stopReason']);
const MERGEABLE_HOOK_KEYS = new Set(['hookEventName', 'permissionDecision', 'permissionDecisionReason', 'additionalContext']);

// Per-MEMBER bound. The settings entry's own `timeout` now bounds
// the whole chain, so without this one hung member could burn the shared budget
// and have Claude Code kill the entry with the later security guards never run —
// and a PreToolUse timeout fails OPEN, so they would be skipped silently. 15 s is
// not a new number: it is the fast-guard tier these members each carried as their
// own settings entry, restored per member. Env override for slow boxes and for
// the suite, which cannot afford to wait out the real bound.
const DEFAULT_MEMBER_TIMEOUT_MS = 15_000;

// ...but N members at the full per-member bound can outlast the ENTRY's own
// timeout (ten × 15 s against a 60 s entry), and blowing that budget is the very
// thing the per-member bound exists to prevent: Claude Code kills the entry and
// the untried tail is skipped SILENTLY. So the chain also carries a whole-run
// budget and hands each member the smaller of its own bound and what is left —
// the same clamp critic-panel.sh applies to its members. Every
// skip is then reported by US, and the launcher still reaches its merge/emit
// path. Set just inside the default 60 s entry timeout of a chain that declares none.
const DEFAULT_CHAIN_BUDGET_MS = 50_000;

// The whole-chain budget above bounds ADVISORY
// members, but a must-run SECURITY member below is deliberately let run past
// a spent shared budget so a slow upstream neighbour cannot deny a guard that
// never got to decide. Left uncapped, several such members can still
// collectively outrun the settings.json entry's own `timeout` (that of every
// chain that carries a must-run member) — Claude Code kills the entry, and a
// killed PreToolUse hook fails OPEN, silently skipping every guard that had
// not run yet. So a must-run member's window is ALSO capped, by an
// entry-safe deadline derived from this timeout minus a safety margin
// (start-up overhead before the chain's own clock starts, plus the time this
// launcher needs to merge/write/exit after the last member), for a caller that
// declares no ceiling: 60s entry, 55s deadline. Env override for slow boxes and the suite.
const DEFAULT_ENTRY_TIMEOUT_MS = 60_000;
const DEFAULT_ENTRY_SAFETY_MARGIN_MS = 5_000;

// ...and a member is never clamped below this, even by a fully spent budget. A
// clamp with no floor kills the tail after ~0ms — technically "reported", but
// no guard ever gets to decide, which is the starvation the clamp exists to
// bound rather than to cause. The floor is affordable BY CONSTRUCTION: every
// window is still capped by the entry-safe deadline. 500ms is also
// past the ~210ms per-member p95, so a floored member usually still finishes.
const MIN_MEMBER_TIMEOUT_MS = 500;

// A chained member's output is BUFFERED (we parse it as a decision), where a
// lone hook keeps `stdio: 'inherit'` and streams with no ceiling at all. The
// spawnSync default is 1 MiB and surfaces overflow as an `ENOBUFS` error, so
// without an explicit, generous ceiling AND the skip handling below, a chatty
// hook would DENY the tool call. 16 MiB is far past anything a guardrail that
// prints a refusal message emits.
const MEMBER_MAX_BUFFER = 16 * 1024 * 1024;

// The readiness role's tool allow-list, named once: it is a must-run member
// below, and the one guard whose allow/deny protocol this launcher checks
// itself (readinessProtocolFault).
const READINESS_GUARD = 'guard-readiness-tools.sh';

// Under load the shared chain budget above can starve a LATE
// member down to the MIN_MEMBER_TIMEOUT_MS floor, and the launcher's response
// to that was uniform: skip it, note it on stderr, keep going. Fine for an
// advisory nudge (require-quiet-run.sh already fails open by design) — wrong
// for a security fence: a starved block-read-secrets.sh means the secret read
// it exists to catch just runs. Those members must FAIL CLOSED on a starved
// budget instead of being silently skipped.
//
// "fail closed" is not the same as "deny without ever running".
// A must-run member below gets its own per-member window (memberTimeoutMs(),
// same tier as any other member) regardless of what the SHARED chain budget
// has left — a slow upstream neighbour must not deny a must-run guard that
// never got to decide. It still denies on a real timeout or crash within that
// own window (unchanged from before); only the "clamped to whatever is left"
// path is gone for these members.
//
// Keyed by BASENAME here rather than an inline `--must-run` marker inside the
// .claude/settings.json chain command string (the other shape this ticket
// considered): wire-hook-bash.mjs's classifyCommand() parses that exact
// command string with a frozen regex to police the owned-hook inventory
// — teaching it a new inline token is a second,
// riskier change to a security-reviewed chokepoint for a property that is
// pure LAUNCHER execution policy, not wiring. A basename set here is legible
// next to the members it governs, needs no wire-hook-bash.mjs change, and
// still lets any future chain (PreToolUse Bash *and* PowerShell both wire
// these same guardrails) pick it up for free.
const MUST_RUN_CHAIN_MEMBERS = new Set([
  'block-read-secrets.sh',
  'block-destructive-commands.sh',
  'block-git-stash.sh',
  'block-rogue-claude-schedule.sh',
  'block-chokepoint-env-prefix.sh',
  'block-jira-compound-write.sh',
  'block-tail-pipe-on-gates.sh',
  'check-cr-marker-on-pr-create.sh',
  // Fences the auto-allowed bare /pr-check scripts/cr literals; a
  // starved run would let a branch-edited reviewer run without the check.
  'guard-pr-check-literal.sh',
  // Fences writes to the live settings files; a starved
  // or overrun run was skipped (exit 1, non-blocking) and the write went through.
  'block-edit-live-settings.sh',
  // The destination-write fence. This set is
  // BASENAME-keyed and is consulted only when a member with that basename has
  // been starved of budget, so naming a file that does not exist yet is inert:
  // nothing looks the entry up until that hook is actually wired into a chain.
  'block-write-into-main-checkout.sh',
  // Guard D — self-describes as a SECURITY FENCE that
  // fails CLOSED; a starved run let its relay write-deny be skipped.
  'guard-relay-writes.sh',
  // Self-describes as "this security hook" and fails CLOSED on
  // a missing lib; a starved run let an edit on main slip through unchecked.
  'block-edit-on-main.sh',
  // The auto-memory index's only form gate (line/growth caps);
  // a starved run let a malformed MEMORY.md write through unchecked.
  'guard-memory-capture.sh',
  // Fails CLOSED; a starved run let a bare `qmd query` through,
  // and that is the call that orphans a GPU-bound bun child for hours.
  'block-bare-qmd-query.sh',
  // Fails CLOSED; a starved run let an agent write the
  // operator-only bank lift (or run `usage-lift.sh set`) unchecked.
  'block-bank-lift-writes.sh',
  // Fails CLOSED; a starved run let an agent write
  // ~/.himmel/config.json and grant itself the graphify salus opt-in unchecked.
  'block-himmel-config-writes.sh',
  // Fails CLOSED; a starved run let a subagent write an operator-chain row.
  'block-subagent-release-operator.sh',
  'guard-judge-write-scope.sh',
  'block-agy-salus-egress.sh',
  'block-unexpanded-file-path.sh',
  // The readiness tool allow-list: a crash, signal, overrun or exhausted entry
  // deadline denies instead of being carried or skipped.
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

// A member's cost grows with the hook payload (the chokepoint
// text guard timed out its 15 s window on ~15 KB heredoc commands: 257 logged
// denies, nothing ran). The window therefore grows 1 s per KiB of payload past
// 4 KiB, capped at +30 s. Direction is unchanged: a member that still outruns
// its window is DENIED (must-run) or skipped (advisory), never allowed. The
// entry-safe deadline caps the larger window for every member; the chain
// budget caps it for advisory members only (a must-run member runs on its own
// window). An explicit RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS pins the window and
// disables the scaling.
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

/**
 * Slow host: a chain that declares its entry ceiling stretches a must-run window
 * SLOW_HOST_STRETCH times when the host is slow, capped at process start + the
 * ceiling - declaredMarginMs; the first stretch latches the chain onto that
 * deadline. Slow is pace (the lower median of completed members >= SLOW_PACE_MS),
 * or, before 2 samples, load per CPU >= SLOW_LOAD_RATIO. Every deny path stays.
 */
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

/** The 1-minute load average per CPU, or null on any error; never throws. */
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

/**
 * Whether this chain run sees a slow host; sets st.pace from st.paceSamples (members
 * that ran to completion). A null load ratio is never slow. Any error returns false.
 */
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

// Durable record of every starved member — the stderr line
// below is one line for a reason (session-context noise), so the detail
// (which member, how starved, for which tool call) has to live somewhere a
// human can later ask "how often is this happening". RUN_HOOK_CHAIN_SKIP_LOG
// overrides the path for the test suite; the default sits next to the
// project's own tree so it travels with the checkout that produced it and a
// stale worktree's log never mixes with another's.
function skipLogPath() {
  if (process.env.RUN_HOOK_CHAIN_SKIP_LOG) return process.env.RUN_HOOK_CHAIN_SKIP_LOG;
  const projectDir = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  return path.join(projectDir, '.claude', 'logs', 'hook-chain-skips.jsonl');
}

// Best-effort: a log write failing must never change the chain's allow/deny
// decision — this is observability, not policy, so any error here is swallowed
// (never thrown), but noted on stderr once so a permissions/disk issue isn't
// completely invisible.
function logChainSkip(row) {
  try {
    const file = skipLogPath();
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.appendFileSync(file, `${JSON.stringify(row)}\n`);
  } catch (e) {
    process.stderr.write(`run-hook-with-bash: could not write ${skipLogPath()} (${e.message})\n`);
  }
}

// Same shape-based secret redaction as scripts/hooks/stop-queue.mjs's
// redactSecrets/NAMED_SECRET_ASSIGNMENT: the
// tool call a starved guard never evaluated can BE a secret read
// (block-read-secrets.sh is itself must-run-able), so its raw command text
// must not land verbatim in a durable log. Duplicated rather than imported —
// stop-queue.mjs is ESM and this launcher is CommonJS, so a cross-module
// require() is not portable here, and extracting a shared lib is out of this
// ticket's scope for a 4-line regex chain.
const SECRET_NAME_SHAPES = 'TOKEN|SECRET|KEY|PASSWORD|PASSWD|CREDENTIAL|COOKIE|AUTH|CHAT_ID|DSN|_URL|CONNECTION|PRIVATE|CERT|BEARER|SIGNATURE|SESSION_ID';
const NAMED_SECRET_ASSIGNMENT = new RegExp(
  `([A-Za-z0-9_]*(?:${SECRET_NAME_SHAPES})[A-Za-z0-9_]*\\s*[=:]\\s*)\\S+`, 'gi',
);
function redactSecrets(text) {
  return String(text)
    // An `Authorization: Bearer <token>`
    // header has the credential in a SEPARATE word after the scheme, so
    // NAMED_SECRET_ASSIGNMENT below — which only redacts the single \S+ run
    // right after "Authorization[=:]" (the scheme word itself) — leaves the
    // actual token untouched. Catch the scheme+credential pair first, before
    // that pass can consume the scheme word and remove the anchor this needs.
    .replace(/\b(Bearer|Basic|Token)\s+\S+/gi, '$1 <redacted>')
    // curl-style basic auth: `-u user:pass`
    // and URL userinfo (`https://user:pass@host`) carry a credential outside
    // every other pattern's shape. Boundary is start-of-string/whitespace/
    // quote, not just whitespace — a real command usually has the flag
    // sitting right inside a quoted string (`"-u user:pass"`).
    .replace(/(^|[\s"'])(-u|--user)(\s+)\S+/gi, '$1$2$3<redacted>')
    .replace(/(https?:\/\/)[^\s/@]+:[^\s/@]+(@)/gi, '$1<redacted>$2')
    .replace(NAMED_SECRET_ASSIGNMENT, '$1<redacted>')
    .replace(/(https?:\/\/[^\s/]*\/bot)[^\s/]+/gi, '$1<redacted>')
    .replace(/\b(?:gh[pousr]|xox[baprs])_[A-Za-z0-9_-]{10,}/g, '<redacted>')
    .replace(/\b[A-Za-z0-9_-]{40,}\b/g, '<redacted>');
}

// The secret patterns backtrack badly on a long identifier-like run, and the deny
// line and the tool-call summary are built for a refused call too, so the patterns
// only see a window of the text that is wider than the short form they keep.
// A window that ends inside a word leaves a secret fragment too short for any
// pattern, and redacting the longer words before it shortens the text enough to
// bring that fragment into the short form: so a word the window cuts is replaced
// by the marker, never kept in part. The slice bounds the work on a huge text; a
// code point takes at most two UTF-16 units, so it still holds one past the window.
function redactionWindow(text, size) {
  const points = Array.from(text.slice(0, size * 2 + 2));
  if (points.length <= size) return points.join('');
  const cut = points.slice(0, size).join('');
  return /\S/.test(points[size - 1]) && /\S/.test(points[size]) ? cut.replace(/\S+$/, '<redacted>') : cut;
}

// A short, greppable stand-in for the tool call a starved guard never saw —
// capped at 120 chars so one runaway command can't bloat the JSONL row.
const TOOL_CALL_REDACT_WINDOW_CODE_POINTS = 1000;
function toolCallSummary(hookInput) {
  if (!hookInput || typeof hookInput !== 'object') return '';
  const name = typeof hookInput.tool_name === 'string' ? hookInput.tool_name : '';
  const ti = hookInput.tool_input && typeof hookInput.tool_input === 'object' ? hookInput.tool_input : {};
  const detail = ti.command || ti.cmd || ti.file_path || '';
  const summary = redactSecrets(redactionWindow(`${name} ${detail}`.trim(), TOOL_CALL_REDACT_WINDOW_CODE_POINTS));
  return summary.length > 120 ? `${summary.slice(0, 117)}...` : summary;
}

// ---------------------------------------------------------------- identity
//
// A durable row has to name the exact call it is about, or a reader can only
// guess which tool call a guard refused. The ids come from the hook payload
// and are kept only when they have the plain shape of an id: a payload that
// puts anything else there gets null, never a free-text field in the log.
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

// One id per launch of the chain: the same call refused twice in a session, or
// the same member listed twice in one chain, stay distinguishable.
function newInvocationId() {
  return crypto.randomBytes(6).toString('hex');
}

// A log path override exists for the test suite alone, so a row written under
// one is test-origin by construction. The reader excludes those rows from
// production counts instead of guessing from a member's file name.
function chainOrigin() {
  return process.env.RUN_HOOK_CHAIN_SKIP_LOG || process.env.RUN_HOOK_CHAIN_RUN_LOG ? 'test' : 'production';
}

function rowIdentity(hookInput, invocation, occurrence) {
  const { callId, tool, event } = callIdentity(hookInput);
  return { callId, tool, event, invocation, occurrence, origin: chainOrigin() };
}

// ------------------------------------------------------------------ deny line
//
// The one line of a refusal message the log keeps. Control and ANSI sequences
// are stripped first, so a name an escape sequence had split is whole again
// when the secret patterns run. Those patterns backtrack badly on a long
// identifier-like run, and this runs on the refusal path, where a stall would
// let a hook timeout drop the refusal: the text they see is bounded, first to
// a prefix of the message, then to a window of the first line that is wider
// than the clip (redactionWindow), so a secret that straddles the clip boundary
// is still whole inside the window and is redacted before the cut.
// Markup is kept as text: the renderer escapes it.
// eslint-disable-next-line no-control-regex
const ANSI_SEQUENCE = /\u001b\[[0-?]*[ -/]*[@-~]|\u001b\][^\u0007\u001b]*(?:\u0007|\u001b\\)|\u001b[@-Z\\-_]/g;
// Vertical tab and form feed are whitespace to the secret patterns, so they become a
// space: dropping them would join a scheme or a flag to the credential after it.
// eslint-disable-next-line no-control-regex
const WHITESPACE_CONTROL = /[\u000b\u000c]/g;
// eslint-disable-next-line no-control-regex
const CONTROL_CHARACTER = /[\u0000-\u0008\u000e-\u001f\u007f-\u009f]/g;
const DENY_LINE_MAX_CODE_POINTS = 240;
const DENY_MESSAGE_SCAN_MAX = 65536;
const DENY_REDACT_WINDOW_CODE_POINTS = 1000;
// U+2028 and U+2029 end a line too; they are built from their code points so the
// source file never holds the raw separator characters.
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

// ----------------------------------------------------------------- run log
//
// One row per chain invocation: every member that ran, how long it took and
// how it ended, including the rule denials the skip log never held. Written
// only for a real call (a payload with a call id) or when a path is given
// explicitly, so a suite that feeds the launcher made-up payloads cannot fill
// a checkout's log. Best-effort and silent: this is observability, and a note
// on stderr per tool call would be noise in the session context.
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
      members: st.runs,
    };
    fs.appendFileSync(file, `${JSON.stringify(row)}\n`);
  } catch (_e) {
    /* observability only: a failed write never changes the chain's decision */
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

// Both spellings of "block this call". The legacy top-level `decision: "block"`
// is not one our hooks emit today, but it IS valid PreToolUse output — and the
// merge allowlist would drop it, so a member blocking that way could have had
// another member's `allow` win. A refusal silently becoming an allow is the one
// failure this chain must not have, so recognise it HERE, where it
// short-circuits and is passed through verbatim, rather than trusting that no
// future hook uses the documented form.
function isDeny(output) {
  if (!output) return false;
  if (output.decision === 'block') return true;
  return Boolean(output.hookSpecificOutput) && output.hookSpecificOutput.permissionDecision === 'deny';
}

// Combine the JSON decisions several chain members emitted. `deny` never
// reaches here (it short-circuits the chain), so the decision lattice is just
// ask > allow. onDrop(key, source) is called for every key this cannot merge.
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

// spawnSync surfaces EPIPE on the parent's stdin WRITE when the
// child exits before draining it (a guard that returns on its first line, or
// the write racing the child's exit under load — 2d687f9c, main red
// 2026-09-12). The child still ran to completion, so its own status/stdout/
// stderr are the real verdict; only a numeric status proves it actually
// exited — EPIPE with a null status stays fail-closed like any other error.
function isRecoverableEpipe(result) {
  return Boolean(result.error) && result.error.code === 'EPIPE' && typeof result.status === 'number';
}

// Which prior chain member actually ate the SHARED chain budget,
// so a starvation-adjacent denial can name the real consumer instead of just
// the member that was starved by it. The largest raw elapsed
// time is not always the right answer — a must-run member can run long
// inside its OWN entry-safe window, started only after the shared budget
// (chainDeadline) was already gone, and none of that time was budget spend.
// Score each prior member by how much of ITS run happened before
// chainDeadline, floored at 0, and pick the largest.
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

// Validate the WHOLE chain before running any of it: a typo'd or duplicated
// member must deny outright, never run a prefix of the chain. Returns the exit
// code to refuse with, or null when the chain is sound.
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

// A bracket range such as [A-Za-z0-9] in a guard is judged by the locale's
// collation: bash 3.2 under a UTF-8 locale lets non-ASCII bytes through it.
// Every hook child collates by bytes; LC_ALL, which overrides LC_COLLATE, is
// replaced only when the caller set it.
function hookChildEnv() {
  const env = { ...process.env, LC_COLLATE: 'C' };
  if (Object.prototype.hasOwnProperty.call(env, 'LC_ALL')) env.LC_ALL = 'C';
  return env;
}

// On POSIX each member leads its own process group, so a member killed for
// its bound takes its children (a jq it waits on) with it.
function spawnMember(bash, member, input, bound) {
  const result = spawnSync(bash, [member], {
    input,
    env: hookChildEnv(),
    encoding: 'utf8',
    timeout: bound,
    killSignal: 'SIGKILL',
    maxBuffer: MEMBER_MAX_BUFFER,
    detached: true,
  });
  if (result.pid && result.error && (result.error.code === 'ETIMEDOUT' || result.error.code === 'ENOBUFS')) {
    try { process.kill(-result.pid, 'SIGKILL'); } catch (_e) { /* the group already ended */ }
  }
  return result;
}

// Advisory: a lifecycle member that hung, flooded, or failed to start is
// dropped with a note and the chain continues — never a nonzero exit. No
// must-run concept here: a --lifecycle chain is advisory BY DEFINITION
// (always exits 0), so nothing on it can fail closed.
function skipLifecycleMember(result, member, bound, memberStart, sessionId, hookInput, identity) {
  const basename = path.basename(member);
  const elapsed = Date.now() - memberStart;
  // only ETIMEDOUT/ENOBUFS are budget
  // starvation — the thing this durable log is FOR. A launch failure
  // (missing/unexecutable hook, e.g. ENOENT/EACCES) is a different
  // problem and must not be counted alongside real skips, or the C22
  // doctor advisory misreads a broken hook as budget pressure. Mirrors
  // the ETIMEDOUT/ENOBUFS gate the non-lifecycle chain below already has.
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

// `--lifecycle` chains a SessionStart-class event, where hooks are
// ADVISORY: Claude injects a hook's plain stdout as context and there is no
// permission gate, so the PreToolUse rules (one JSON object or nothing,
// deny short-circuits, plain stdout diverted to stderr) are all wrong here.
// Instead: concatenate every member's stdout, forward every member's stderr,
// and always exit 0 — one broken advisory must never silence the rest of the
// chain or colour the session's startup. Whole-chain validation still fails
// closed, so a stale checkout is loud rather than silently degraded.
// No JSON merging: a member emitting a hookSpecificOutput envelope would be
// concatenated as text like any other body (none does today).
function runLifecycleChain(members, bash, input, sessionId, hookInput) {
  // Same per-member clamp and buffer ceiling the PreToolUse chain carries: an
  // advisory that hangs would otherwise burn the ENTRY's timeout and have
  // Claude Code kill the whole chain, silently losing every later notice.
  const lifecycleDeadline = Date.now() + chainBudgetMs();
  const invocation = newInvocationId();
  const seen = new Map();
  for (const member of members) {
    const occurrence = (seen.get(member) || 0) + 1;
    seen.set(member, occurrence);
    // advisory-lane rewrite protection is symmetric with the
    // must-run lane — a tampered lifecycle member is skipped (not
    // fatal, matching this loop's existing advisory contract) rather than
    // silently run.
    const integrity = verifyProjectHookIntegrity(member, sessionId);
    if (!integrity.ok) {
      denyIntegrityMismatch(member, integrity.relPath, integrity.reason);
      continue;
    }
    const bound = Math.max(MIN_MEMBER_TIMEOUT_MS, Math.min(memberTimeoutMs(), lifecycleDeadline - Date.now()));
    const memberStart = Date.now();
    const result = spawnMember(bash, member, input, bound);
    if (result.error && !isRecoverableEpipe(result)) {
      skipLifecycleMember(result, member, bound, memberStart, sessionId, hookInput, rowIdentity(hookInput, invocation, occurrence));
      continue;
    }
    if (result.stderr) process.stderr.write(result.stderr);
    // Emit each body as it lands rather than joining at the end: byte-identical
    // output, and whatever the chain already collected survives an outer
    // SIGKILL. For an advisory lane partial context beats none.
    // Drop ONE trailing newline so exactly one separator lands per body.
    const body = String(result.stdout || '').replace(/\n$/, '');
    if (body) process.stdout.write(`${body}\n`);
  }
  return 0;
}

// Returned by the per-member helpers below when the member is finished with
// and the chain moves on to the next one (as opposed to a number = exit now,
// or undefined = keep going inside this member).
const NEXT_MEMBER = Symbol('next-member');

// a tampered project-local member must not run at all — deny
// the whole chain the same way a must-run member's starvation does,
// since a security-fence member reachable via --chain is exactly as
// rewrite-able as one reachable via --optional.
function gateMemberIntegrity(member, ctx, st) {
  const integrity = verifyProjectHookIntegrity(member, ctx.sessionId);
  if (!integrity.ok) {
    denyIntegrityMismatch(member, integrity.relPath, integrity.reason);
    // on a non-gating event the failing member is skipped ALONE.
    // Returning here would silence the intact members after it and drop what
    // earlier members already collected, a Stop decision block included.
    const notice = skipNotice(ctx.hookInput, member, integrity);
    if (notice === null) return 2;
    const output = { systemMessage: notice };
    st.emitters.push({ source: 'hook-integrity', output, raw: `${JSON.stringify(output)}\n` });
    return NEXT_MEMBER;
  }
  if (integrity.unvouched && st.unvouchedMember === null) st.unvouchedMember = member;
  return undefined;
}

// The window one member gets: `bound` is what it actually runs under; `starved` whether the shared clock
// alone clamped a must-run member below its own full window (diagnostics only).
function memberTimeBounds(mustRun, input, ctx, st) {
  // Clamped to what is left of the chain budget, but never below the floor:
  // a spent budget must not reduce the remaining guards to a 0ms execution
  // slice — each still gets a real, if small, chance to decide.
  const memberWindow = memberTimeoutMs(Buffer.byteLength(input));
  const budgetBound = Math.max(MIN_MEMBER_TIMEOUT_MS, Math.min(memberWindow, ctx.chainDeadline - Date.now()));
  // that floor guards against a spent SHARED budget, but
  // must never push an advisory member's window past the entry-safe
  // deadline itself — several floored members in a row can otherwise add up
  // to more time than is actually left before Claude Code's own entry
  // `timeout` fires, and a killed entry fails the whole chain OPEN. Clamp
  // down (never back up) by what is left before entryDeadline, floored at
  // 1ms — never 0 or negative, which spawnSync's `timeout` treats as "no
  // timeout at all" rather than "expire immediately".
  const sharedBound = Math.max(1, Math.min(budgetBound, ctx.entryDeadline - Date.now()));
  // a must-run SECURITY member gets its own window regardless
  // of what the shared budget has left — a slow upstream neighbour must not
  // deny a must-run guard that never got to run — but that window is ALSO
  // capped by the entry-safe deadline: the chain must always
  // decide before Claude Code's own entry `timeout` kills it and fails the
  // whole chain OPEN. `starved` records whether the shared clock alone
  // would have clamped this member below its own full window, purely to
  // drive the denial message's diagnostics.
  const starved = mustRun && sharedBound < memberWindow;
  // floor the CONFIGURED member timeout at the same
  // MIN_MEMBER_TIMEOUT_MS floor every other member gets before capping by
  // the entry-safe deadline — otherwise a RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS
  // override below the floor made mustRunWindow always land under it, so
  // the pre-spawn deny check fired for every must-run member
  // regardless of how much of the real entry deadline was actually left.
  // Capping by entryDeadline afterward is unchanged, so a genuinely
  // exhausted entry deadline still denies exactly as before.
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

// even the floor cannot fit before the entry
// deadline — spawning anyway would either get killed mid-run (still a
// fail-open once Claude Code reaps the entry) or hand the guard a slice
// too small to mean anything. Deny WITHOUT spawning, naming whoever
// actually spent the budget, the same as the ETIMEDOUT path does
// for a member that DID get to run.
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

// One starvation incident: the skip-log row, carrying the exact call it is
// about, and the matching entry in this invocation's run record. A deny also
// keeps its redacted first line; a skip is not a refusal and keeps none.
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

// A member that outran a LIMIT of ours is not a launcher failure. Two
// limits reach here: the per-member timeout, and the output buffer (a
// single hook keeps `stdio: 'inherit'` and has no buffer at all, so
// overflow is a hazard chaining introduced). What happens
// next now depends on whether this member is MUST_RUN_CHAIN_MEMBERS —
// an advisory member is skipped exactly as before (Claude Code killing
// the hung ENTRY would have skipped the sibling entries the same way);
// a must-run SECURITY member instead fails the whole chain CLOSED,
// because a guard that still doesn't decide inside its own window is a
// guard that never got to deny — the window only changes what window
// it got, not what happens when even that window runs out.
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

// a must-run member that CRASHES — any status other than 0
// or 2, or killed by a signal (null status) — is exactly as unevaluated
// as one that times out, so it denies the same way the ETIMEDOUT branch
// above does, instead of falling to the generic non-blocking error path
// (which would let a later member decide in its place).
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

// guard-readiness-tools.sh speaks one protocol: exit 0 with NO stdout (allow)
// or exit 2 (deny). Anything else is a guard that did not decide, and in the
// readiness role that must refuse, not be carried as a non-blocking error or
// read as an allow. Returns the reason, or null for a valid verdict. It reads
// stdout only: stderr is not a decision channel, and a stray warning there must
// not deny a call the guard allowed.
function readinessProtocolFault(result, stdout) {
  if (result.status === 2) return null;
  if (result.status === 0) return stdout === '' ? null : 'output on exit 0';
  return result.status === null ? `signal ${result.signal}` : `rc=${result.status}`;
}

function denyReadinessProtocolFault(basename, fault) {
  process.stderr.write(`run-hook-with-bash: DENY ${basename} (${fault}) — readiness guard left its allow/deny protocol; failing closed.\n`);
  return 2;
}

// Ends the chain: relays a deny (exit 2, or a JSON deny on exit 0) verbatim.
function jsonBlockReason(output) {
  return output && (output.decision === 'block' ? output.reason
    : output.hookSpecificOutput && output.hookSpecificOutput.permissionDecisionReason);
}

function relayDeny(output, stdout, stderr) {
  // Claude Code ignores stdout JSON on exit 2 and reads stderr
  // as the reason, so a JSON block must carry its own reason there — else
  // stderr holds only an earlier member's unrelated notice. A member that
  // wrote its own stderr already chose its reason, so that stays as is.
  const blockReason = jsonBlockReason(output);
  if (typeof blockReason === 'string' && blockReason.trim() && !stderr.trim()) {
    process.stderr.write(`${blockReason}\n`);
  }
  process.stdout.write(stdout);
  process.stderr.write(stderr);
  return 2;
}

// File one finished, non-crashed member's output into the chain state.
// Returns 2 when the member denied (ending the chain), else undefined.
function collectMemberOutput(result, basename, stdout, stderr, st, run) {
  const status = typeof result.status === 'number' ? result.status : 2;
  const output = parseJsonObject(stdout);

  // exit 2 is the deny convention; a deny expressed as JSON on exit 0 is the
  // same decision in the structured channel. Both end the chain here.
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
    // Plain stdout on exit 0 is transcript-only for a lone hook, but our
    // stdout must stay one JSON object or empty — so it goes to stderr.
    st.held.push(stdout.endsWith('\n') ? stdout : `${stdout}\n`);
  }
  if (stderr) st.held.push(stderr);
  // Any other non-zero exit is a non-blocking error: report it, keep going,
  // and carry the first rc so the chain still reports the failure.
  if (status !== 0) {
    run.outcome = 'error';
    run.reason = `rc=${status}`;
    if (st.carriedStatus === 0) st.carriedStatus = status;
  }
  return undefined;
}

// Runs one PreToolUse chain member. Returns a number to end the chain with
// that exit code, or undefined to carry on with the next member.
function runChainMember(member, ctx, st) {
  const basename = path.basename(member);
  st.occurrence = (st.occurrences.get(basename) || 0) + 1;
  st.occurrences.set(basename, st.occurrence);
  const gated = gateMemberIntegrity(member, ctx, st);
  if (gated !== undefined) {
    st.runs.push({
      member: basename,
      occurrence: st.occurrence,
      outcome: gated === NEXT_MEMBER ? 'skip' : 'deny',
      reason: 'INTEGRITY',
      elapsed: 0,
      ...(gated === NEXT_MEMBER ? {} : { denyLine: denyLine('hook script differs from its integrity record') }),
    });
    return gated === NEXT_MEMBER ? undefined : gated;
  }
  const mustRun = MUST_RUN_CHAIN_MEMBERS.has(basename);
  const win = memberTimeBounds(mustRun, ctx.input, ctx, st);
  const { bound, starved } = win;
  const fields = mustRun ? windowFields(win) : {};
  if (mustRun && bound < MIN_MEMBER_TIMEOUT_MS) return denyIfEntryExhausted(basename, bound, ctx, st, fields);
  const memberStart = Date.now();
  const result = spawnMember(ctx.bash, member, ctx.input, bound);
  const elapsed = Date.now() - memberStart;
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

// What the chain says once every member has run: held notices, the
// once-per-session UNVERIFIED notice, then the merged JSON output (or the
// lone member's, or just the carried status).
function finishChain(st, sessionId) {
  const { emitters, held, carriedStatus, unvouchedMember } = st;
  if (held.length) process.stderr.write(held.join(''));

  // JSON on a non-zero exit is ignored by Claude Code, so only take the
  // once-per-session flag when a channel can carry the notice.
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

// ------------------------------------------------------ literal-loop unroll
//
// A loop variable is an expansion, and a guard that cannot resolve an
// expansion statically denies it, so a read-only
// `for d in A B; do cat "/abs/$d.md"; done` was refused. Before a PreToolUse
// Bash chain runs, each top-level `for NAME in w1..wn` that passes every rule
// in unrollableLoop() is rewritten FOR THE GUARDS ONLY into its n iterations,
// each `$NAME` replaced by its word, so every guard judges
// equivalent literal text. The command Claude Code runs is not changed. Any
// other shape, a missing shfmt, or a parse failure leaves the payload
// byte-for-byte as it came: the unroller only ever adds allows for loops it
// can prove equivalent, it never removes a deny.
//
const UNROLL_MAX_ITEMS = 16;
const UNROLL_MAX_BYTES = 8 * 1024;
// One budget for every shfmt call of one command; the chain clock is running.
const UNROLL_BUDGET_MS = 2000;
// No quote, glob, brace, tilde, `$`, backslash or space; no leading `=` (zsh
// expands `=cmd` to a path in the word list).
const UNROLL_ITEM_RE = /^[A-Za-z0-9._/@%+:,-][A-Za-z0-9._/@%+=:,-]*$/;
// Lowercase only: the variables bash itself reads (PATH, IFS, BASH_ENV, ...)
// and the usual exported ones are uppercase, except histchars and
// auto_resume, listed below. zsh ties these lowercase names to behaviour, so
// a loop over one is not a plain variable: every lowercase special parameter
// of zsh 5.9 with all its modules loaded.
const UNROLL_NAME_RE = /^[a-z][a-z0-9_]*$/;
// zsh runs the functions named in a hook array (zshexit_functions,
// chpwd_functions, ...), so any *_functions name is refused, listed or not.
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
// A body may hold only these node types. Anything else (arithmetic, `[[ ]]`,
// declare, case, a function, a nested loop) can set a variable by a computed
// name, so the loop is not unrolled.
const UNROLL_BODY_TYPES = new Set([
  'CallExpr', 'BinaryCmd', 'Block', 'Subshell', 'IfClause', 'CmdSubst', 'ProcSubst',
  'Word', 'Lit', 'SglQuoted', 'DblQuoted', 'ParamExp',
]);
// The commands a body may run: programs, or builtins with no way to set a
// shell variable or run text as code (no printf -v, read, eval, source).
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

// Every `$NAME` in the loop body, or null when the body holds anything that
// could set NAME unseen, a heredoc, or a reference that is not plain. With a
// null NAME it only checks the statements.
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
      // An operator can assign (`${y:=v}`) or read arithmetic (a subscript).
      if (PARAM_EXP_OPERATORS.some((key) => node[key])) { ok = false; return; }
      // zsh reads `$d[1]` and `$d:h` as a subscript and a modifier, and an
      // unquoted `$d{a,b}` brace-expands into other names first.
      if (node.Short && '[:({'.includes(src.subarray(node.End.Offset, node.End.Offset + 1).toString('utf8'))) { ok = false; return; }
    }
    if (isNameRef(node, name)) {
      // Unquoted, a brace or an open tilde prefix (`~$d`, no `/` yet) next to
      // the reference expands before the variable in bash and after it in zsh,
      // so the literal can read either way.
      if (!quoted && siblings.some((part) => part.Type === 'Lit' && /[{}]|~[^/]*$/.test(part.Value))) { ok = false; return; }
      refs.push(node);
      return;
    }
    for (const [key, value] of Object.entries(node)) {
      if (!value || typeof value !== 'object') continue;
      // A command substitution's words are not in the outer quotes.
      if (node.Type === 'CmdSubst') visit(value, false, siblings);
      else if (key === 'Parts') visit(value, quoted || node.Type === 'DblQuoted', value);
      else visit(value, quoted, siblings);
    }
  };
  visit(body, false, []);
  return ok ? refs : null;
}

// The loop's NAME and words when the statement is a loop the guards may see
// unrolled, else null. Each rule is a reason the unrolled text could differ
// from what the shell runs.
function unrollableLoop(stmt, src) {
  const loop = stmt.Cmd;
  if (!loop || loop.Type !== 'ForClause' || loop.Select) return null;
  if (stmt.Negated || stmt.Background || (stmt.Redirs && stmt.Redirs.length)) return null;
  const iter = loop.Loop;
  if (!iter || iter.Type !== 'WordIter') return null;
  const name = iter.Name.Value;
  if (!UNROLL_NAME_RE.test(name) || UNROLL_SPECIAL_NAMES.has(name) || UNROLL_HOOK_ARRAY_RE.test(name)
    || Object.hasOwn(process.env, name)) return null;
  // No items is `for NAME; do`, which loops over the positional parameters.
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
  // Every NAME in the body is one of those references: none in single quotes,
  // escaped, assigned, read, exported, unset or looped over again.
  if (refs === null || countWord(bodyText, name) !== refs.length) return null;
  // ...and none outside the loop, before or after it.
  const outside = src.subarray(0, stmt.Pos.Offset).toString('utf8') + src.subarray(stmt.End.Offset).toString('utf8');
  if (countWord(outside, name) !== 0) return null;
  return { name, words, body };
}

// A deep copy of the body for one word: no source positions (the printer then
// lays the statements out itself), comments dropped, each `$NAME` replaced by
// the word as a literal.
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

// A tree in the form two parses of the same syntax share: positions and
// comments dropped, adjacent literals joined into one.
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

// The command with every qualifying top-level loop unrolled, or null when
// nothing qualified or the result fails its own re-check.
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
  // A statement before a loop could define a function named like a command
  // the body runs, or change IFS, so a loop unrolls only after statements that
  // pass the same checks as a body.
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
  // The re-parse must be the substituted tree itself, so it holds no reference
  // to any unrolled NAME: a word that re-reads as an assignment, a keyword or a
  // different split is not the command that runs. The printer writes a
  // backtick substitution as `$(...)`, so a body with one never re-reads equal.
  const check = parseShell(unrolled, deadline);
  if (!check || JSON.stringify(normalizeTree(check.Stmts)) !== JSON.stringify(normalizeTree(expected))) return null;
  return unrolled;
}

// The payload the guards see: a PreToolUse Bash call whose command unrolls
// gets the unrolled command, every other payload is passed on unchanged. A
// throw is a failed unroll like any other: an uncaught one would exit 1, which
// Claude Code treats as a non-blocking error and runs the call unguarded.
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

function translatedInput(input, sessionId) {
  let libs;
  try {
    libs = verifyRunnerLibs(__dirname, sessionId);
  } catch (error) {
    libs = { ok: false, relPath: RUNNER_LIBS.join(', '), reason: `the integrity check threw: ${error.message}` };
  }
  if (!libs.ok) {
    const call = parseJsonObject(input);
    if (!(call && typeof call.tool_name === 'string')) return { text: input };
    denyIntegrityMismatch(__filename, libs.relPath, libs.reason);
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

// Returns the exit code rather than calling process.exit(): on Windows a pipe
// stdout is ASYNC, so exiting immediately after a write can truncate the very
// JSON decision this exists to deliver. The caller sets process.exitCode and
// lets node drain and exit on its own.
function runChain(members, lifecycle = false, entryTimeoutS = null) {
  const refusal = chainRefusal(members);
  if (refusal !== null) return refusal;

  const bash = resolveBash();
  if (!bash) {
    process.stderr.write('run-hook-with-bash: no usable Bash interpreter found; refusing to run hook\n');
    return 2;
  }

  // Read once, fan the same payload to every member — each sees the full hook
  // JSON exactly as it would as its own entry.
  const input = readAllStdin();
  // Parsed once for the skip/deny log rows below — never for
  // chain decisions, which stay per-member exactly as before.
  const hookInput = parseJsonObject(input);
  const sessionId = hookInput && typeof hookInput.session_id === 'string' ? hookInput.session_id : null;
  const translated = translatedInput(input, sessionId);
  if (translated.refuse) return 2;
  const memberInput = translated.text;
  const memberCall = memberInput === input ? hookInput : parseJsonObject(memberInput);

  if (lifecycle) return runLifecycleChain(members, bash, memberInput, sessionId, hookInput);

  const chainStartedAt = Date.now();
  const fastDeadline = chainStartedAt + entryTimeoutMs() - entrySafetyMarginMs();
  const declared = entryTimeoutS !== null;
  const declaredDeadline = declared ? Math.floor(performance.timeOrigin + entryTimeoutS * 1000 - declaredMarginMs(entryTimeoutS)) : null;
  const ctx = {
    bash,
    input: guardPayload(memberInput, memberCall),
    hookInput,
    sessionId,
    startedAt: chainStartedAt,
    invocation: newInvocationId(),
    chainDeadline: chainStartedAt + chainBudgetMs(),
    // the hard ceiling a must-run member's window is
    // capped against, derived from the settings.json entry timeout so the whole
    // chain always decides safely inside it, regardless of the shared budget.
    entryDeadline: declared ? Math.min(fastDeadline, declaredDeadline) : fastDeadline,
    fastDeadline,
    declaredS: entryTimeoutS,
    declaredDeadline,
    loadRatio: declared ? readLoadRatio() : null,
    preClockMs: Math.max(0, Math.round(chainStartedAt - performance.timeOrigin)),
  };
  const st = {
    emitters: [],
    // the first member the launcher could not vouch for. The
    // once-per-session "this session ran UNVERIFIED" notice is taken only after
    // the loop, on a non-deny return, so a deny never consumes the flag with no
    // channel to show it (exit-0 stderr reaches nobody; a systemMessage does).
    unvouchedMember: null,
    // Everything a non-denying member said, flushed to OUR stderr after the
    // chain. Held rather than streamed so a later member's deny reaches the
    // model on its own, verbatim.
    held: [],
    carriedStatus: 0,
    // per-member elapsed times seen so far in THIS chain run, so a
    // starvation-adjacent denial can name the member that ate the budget, not
    // merely the one that was starved by it.
    memberTimings: [],
    paceSamples: [],
    pace: null,
    stretched: 0,
    // what each member did, in order, for the run log; `occurrence` is the
    // ordinal of the member now running, so a member listed twice stays two
    // distinct entries.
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

function main() {
  let parsed;
  try {
    parsed = parseHookArgs(process.argv.slice(2));
  } catch (error) {
    process.stderr.write(`run-hook-with-bash: ${error.message}\n`);
    process.exit(2);
  }

  const { hookArgs, optional, failClosedWhen, chain, lifecycle, entryTimeoutS } = parsed;
  if (chain) {
    process.exitCode = runChain(hookArgs, lifecycle, entryTimeoutS);
    return;
  }

  const hookScript = hookArgs[0];
  const failClosedActive = Boolean(failClosedWhen) && process.env[failClosedWhen.name] === failClosedWhen.value;
  if (optional && !fs.existsSync(hookScript)) {
    if (failClosedActive) {
      const hookName = path.basename(hookScript, path.extname(hookScript));
      process.stderr.write(`${hookName}: hook script missing while ${failClosedWhen.display} (stale checkout?) - failing closed\n`);
      process.exit(2);
    }
    process.exit(0);
  }

  // Stdin has to be READ (to recover session_id for the integrity
  // check below) rather than left as a live 'inherit' pipe, so it is buffered
  // once here and replayed to the child via `input` — byte-identical to what
  // the child would have read directly, since these hooks read one JSON
  // payload and stop.
  const input = readAllStdin();
  const hookInput = parseJsonObject(input);
  const sessionId = hookInput && typeof hookInput.session_id === 'string' ? hookInput.session_id : null;
  const translated = translatedInput(input, sessionId);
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
    denyIntegrityMismatch(hookScript, integrity.relPath, integrity.reason);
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
  // A session no recorder vouched for says so once, in a
  // systemMessage. The child's stdout is captured while the session is
  // unvouched, so the hook's own JSON can carry it. The once-per-session flag is
  // taken only after the output is known to be deliverable (empty or a JSON
  // object); plain-text output is passed through untouched and leaves the flag
  // for the next call. maxBuffer is raised so a verbose hook is not killed by
  // spawnSync's 1 MiB default now that stdout is no longer inherited.
  // The readiness guard under its own condition has its stdout checked against
  // its protocol, so it is captured like an unvouched session's.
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
  if (readinessGuard && result.error && result.error.code === 'ETIMEDOUT') {
    killProcessGroup(result.pid);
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
    // Only a clean exit 0 can carry a systemMessage; a deny (exit 2) or any
    // other failure ignores stdout, so it must not consume the flag.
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
  memberTimeoutMs,
  isRecoverableEpipe,
  isUsable,
  mergeHookOutputs,
  resolveBash,
  unrollCommand,
  // Re-exported from ./hook-integrity.js so the launcher's test surface is
  // unchanged by the module split.
  gitBlobSha1,
  hookIntegrityDir,
  loadIntegrityRecord,
  verifyProjectHookIntegrity,
  denyIntegrityMismatch,
};
if (require.main === module) main();
