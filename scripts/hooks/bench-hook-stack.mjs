#!/usr/bin/env node
// bench-hook-stack.mjs — measure the Claude-side hook stack's latency so the
// per-hook `timeout` values in .claude/settings.json can be SIZED rather than
// guessed.
//
// WHY: Claude Code defaults an unset command-hook timeout to 600s. A wedged
// hook therefore stalls a tool call for ten minutes, and a timed-out PreToolUse
// command hook fails OPEN — the guardrail is silently skipped. Setting a
// timeout is only safe if we know the real p95; a bound that fires under normal
// suite load is worse than 600s. This is the measuring stick.
//
// REPORT-ONLY: no measurement can make it exit non-zero — a slow, wedged,
// unbounded or outright broken hook is reported, never enforced, so this is
// safe to wire anywhere as an advisory. A usage error (bad --runs, unreadable
// or malformed settings file) still exits non-zero; that is a caller mistake,
// not a finding.
//
// Side-effect containment is three-layered, and DELIBERATELY not "run it in a
// clean env" — a hook stripped of PATH/HOME/git config takes an error path in
// milliseconds and the number we measure is a lie:
//   1. BENIGN payload — an `echo`, an empty agent result — so no hook's acting
//      branch is reached (no destructive command to block, no push to trigger
//      on, no cap sentinel to arm from).
//   2. Env REDIRECT for the hooks that write regardless — the trust ledger, the
//      session-runs ledger, the auto-arm state dir + arm binary, and the three
//      cache/ledger dirs the injectors regenerate — all pointed at a scratch dir
//      via each hook's own documented test seam (see benchEnv). Side benefit:
//      a cold cache is the SLOW path, so the measurement stays conservative.
//   3. SKIP for the handful that can emit something OUTBOUND and irreversible
//      (a PR comment, a Telegram message) — see SKIP.
// The hook still inherits the caller's real environment and the real repo as
// cwd, credentials included. That is the point: this measures the stack as the
// session actually runs it. The accepted consequence, stated so the next reader
// does not have to rediscover it: a hook that writes LOCAL state writes it here
// too, exactly as it does on every ordinary tool call — that is in scope by
// design, and layer 2 exists to keep the ones we know about out of real paths.
// What is NOT accepted is anything irreversible or visible to someone else, and
// that is what layer 3 covers. A new hook that emits outbound must be added to
// SKIP — and the suite fails the commit if it is not, so that is a gate, not a
// reminder.
//
// Usage:
//   node scripts/hooks/bench-hook-stack.mjs [--runs N] [--settings PATH]
//
// Re-benchmark recipe + the timeout policy it feeds:
// docs/internals/enforcement.md ("Hook timeout policy").

import { spawnSync } from 'node:child_process';
import { readFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const { resolveBash } = createRequire(import.meta.url)('./run-hook-with-bash.js');

export const SLO_P95_MS = 1000;

export const MIN_TIMEOUT_HEADROOM = 3;

export const SKIP = [
  'trigger-cr-on-pr-create.sh',
  'trigger-cr-on-push.sh',
  'telegram-notification.sh',
  'telegram-session-end.sh',
  'jira-nudge-on-end.sh',
];

export function pluginRootFor(settingsPath) {
  const parts = String(settingsPath).split(/[\\/]/);
  if (parts[parts.length - 1] !== 'hooks.json') return null;
  return parts.slice(0, -2).join('/');
}

export function benchEnv(scratchDir, projectDir, pluginRoot) {
  return {
    CLAUDE_PROJECT_DIR: projectDir,
    ...(pluginRoot ? { CLAUDE_PLUGIN_ROOT: pluginRoot } : {}),
    HIMMEL_TRUST_LEDGER_DIR: scratchDir,
    HIMMEL_SESSION_RUNS_LEDGER: join(scratchDir, 'session-runs.jsonl'),
    AUTO_ARM_BIN: '/bin/true',
    AUTO_ARM_CHECK_INTERVAL: '0',
    AUTO_ARM_STATE_DIR: join(scratchDir, 'auto-arm'),
    WHERE_ARE_WE_STATE_DIR: join(scratchDir, 'where-are-we'),
    UPDATE_CHECK_STATE_DIR: join(scratchDir, 'update-check'),
    QMD_STALENESS_CACHE_DIR: join(scratchDir, 'qmd-staleness'),
  };
}

export function enumerateHooks(settings) {
  const out = [];
  const tree = (settings && settings.hooks) || {};
  for (const [event, groups] of Object.entries(tree)) {
    if (!Array.isArray(groups)) continue;
    for (const group of groups) {
      for (const hook of (group && group.hooks) || []) {
        if (!hook || hook.type !== 'command' || typeof hook.command !== 'string') continue;
        out.push({
          event,
          matcher: group.matcher ?? '',
          command: hook.command,
          timeout: typeof hook.timeout === 'number' ? hook.timeout : null,
        });
      }
    }
  }
  return out;
}

export function toolNamesFor(matcher) {
  const raw = String(matcher || '').trim();
  if (!raw || raw === '*' || raw === '.*') return ['Bash'];
  if (raw.startsWith('^')) return ['Read'];
  const names = raw.split('|').filter((part) => part !== '.*Bash.+' && part !== '.+Bash.*')
    .map((part) => part.trim().replace(/[^A-Za-z0-9_]/g, ''))
    .filter(Boolean);
  return names.length ? names : ['Bash'];
}

export function toolNameFor(matcher) {
  return toolNamesFor(matcher)[0];
}

export function matcherMatches(matcher, tool) {
  const raw = String(matcher || '').trim();
  if (!raw || raw === '*') return true;
  try {
    return new RegExp(`^(?:${raw})$`).test(tool);
  } catch {
    return false;
  }
}

export function chainMembers(command, projectDir) {
  const text = String(command);
  const found = /(^|\s)--chain(?=\s|$)/.exec(text);
  if (!found || /\s--each(?=\s|$)/.test(text)) return null;
  const tail = text.slice(found.index + found[0].length).split(';')[0];
  return (tail.match(/"[^"]*"|'[^']*'|\S+/g) || [])
    .map((tok) => tok.replace(/^["']|["']$/g, ''))
    .filter((tok) => tok && !tok.startsWith('--'))
    .map((tok) => tok.replace(/\$\{?CLAUDE_PROJECT_DIR\}?/g, projectDir));
}

export function payloadFor(event, matcher, cwd) {
  const base = {
    session_id: 'bench-hook-stack',
    transcript_path: join(cwd, '.claude', 'bench-hook-stack-transcript.jsonl'),
    cwd,
    hook_event_name: event,
  };
  const tool = toolNameFor(matcher);
  let toolInput;
  if (tool === 'Bash' || tool === 'PowerShell') toolInput = { command: 'echo himmel-hook-bench' };
  else if (tool === 'Agent') toolInput = { description: 'himmel hook bench', prompt: 'himmel hook bench', subagent_type: 'Explore' };
  else if (tool === 'Skill') toolInput = { skill: 'himmel-ops:stuck-playbook' };
  else if (tool === 'Grep' || tool === 'Glob') toolInput = { pattern: 'himmel-hook-bench', path: cwd };
  else if (tool === 'Read') toolInput = { file_path: join(cwd, 'README.md') };
  else {
    const body = '- himmel hook bench line one\n- himmel hook bench line two\n';
    toolInput = { file_path: join(cwd, 'README.md'), content: body, old_string: '', new_string: body };
  }
  switch (event) {
    case 'PreToolUse':
    case 'PermissionRequest':
      return { ...base, tool_name: tool, tool_input: toolInput };
    case 'PermissionDenied':
      return { ...base, tool_name: tool, tool_input: toolInput, permission_decision: 'deny' };
    case 'PostToolUse':
      return { ...base, tool_name: tool, tool_input: toolInput, tool_response: { stdout: 'himmel-hook-bench', stderr: '' } };
    case 'PostToolUseFailure':
      return { ...base, tool_name: tool, tool_input: toolInput, error: 'himmel-hook-bench', tool_response: { stdout: '', stderr: 'himmel-hook-bench' } };
    case 'SessionStart':
      return { ...base, source: 'startup' };
    case 'SessionEnd':
      return { ...base, reason: 'clear' };
    case 'Stop':
    case 'SubagentStop':
      return { ...base, stop_hook_active: false };
    case 'Notification':
      return { ...base, message: 'himmel-hook-bench' };
    default:
      return base;
  }
}

export function percentile(samples, p) {
  if (!samples.length) return 0;
  const sorted = [...samples].sort((a, b) => a - b);
  const rank = Math.ceil((p / 100) * sorted.length);
  return sorted[Math.min(sorted.length - 1, Math.max(0, rank - 1))];
}

export function statusFor(row) {
  if (row.skipped) return 'skipped';
  if (row.failures) return 'warn:failed';
  if (row.timeout === null) return 'warn:no-timeout';
  if (row.p95 > row.timeout * 1000 / MIN_TIMEOUT_HEADROOM) return 'warn:tight';
  if (row.p95 > SLO_P95_MS) return 'warn:slo';
  return 'ok';
}

export function labelFor(command) {
  const parts = String(command).split(/\s+/).filter(Boolean);
  if (parts.includes('--chain')) {
    const members = parts.slice(parts.indexOf('--chain') + 1)
      .filter((p) => /\.sh"?;?$/.test(p) || !(p.startsWith('--') || parts.includes('--each')))
      .map((p) => p.replace(/^"|"$/g, '').split(/[\\/]/).pop());
    return `chain(${members.join('+')})`;
  }
  const script = [...parts].reverse().find((p) => /\.(sh|mjs|js|ts|EXE|exe)"?$/.test(p));
  const chosen = (script || parts[0] || command).replace(/^"|"$/g, '');
  return chosen.split(/[\\/]/).pop();
}

export function formatReport(rows, meta) {
  const lines = [];
  lines.push(`hook-stack bench — settings=${meta.settings} runs=${meta.runs} slo_p95_ms=${SLO_P95_MS}`);
  lines.push(['EVENT', 'TIMEOUT', 'P50', 'P95', 'MAX', 'STATUS', 'HOOK'].join('\t'));
  for (const row of rows) {
    lines.push([
      row.event,
      row.timeout === null ? '-' : `${row.timeout}s`,
      row.skipped ? '-' : `${row.p50}ms`,
      row.skipped ? '-' : `${row.p95}ms`,
      row.skipped ? '-' : `${row.max}ms`,
      statusFor(row),
      labelFor(row.command),
    ].join('\t'));
  }
  const counted = rows.filter((r) => !r.skipped);
  const warn = rows.filter((r) => statusFor(r).startsWith('warn')).length;
  const slowest = counted.length ? Math.max(...counted.map((r) => r.p95)) : 0;
  lines.push(`SUMMARY: hooks=${rows.length} measured=${counted.length} skipped=${rows.length - counted.length} warn=${warn} no_timeout=${rows.filter((r) => r.timeout === null).length} failed=${rows.filter((r) => r.failures).length} slowest_hook_p95_ms=${slowest}`);
  return lines.join('\n');
}

export function isFailedRun(result) {
  if (!result || result.error) return true;
  if (result.signal) return true;
  return result.status !== 0 && result.status !== 2;
}

export function summarize(groups) {
  const nonEmpty = groups.filter((g) => g.length);
  if (!nonEmpty.length) return { p50: 0, p95: 0, max: 0 };
  return {
    p50: Math.max(...nonEmpty.map((g) => percentile(g, 50))),
    p95: Math.max(...nonEmpty.map((g) => percentile(g, 95))),
    max: Math.max(...nonEmpty.flat()),
  };
}

export function benchOne(hook, { runs, cwd, env, bash }) {
  if (SKIP.some((s) => hook.command.includes(s))) {
    return { ...hook, skipped: true, samples: [], failures: 0 };
  }
  const groups = [];
  const samples = [];
  let failures = 0;
  for (const tool of toolNamesFor(hook.matcher)) {
    const input = JSON.stringify(payloadFor(hook.event, tool, cwd)) + '\n';
    const group = [];
    groups.push(group);
    for (let i = 0; i < runs; i += 1) {
      const started = process.hrtime.bigint();
      const result = spawnSync(bash, ['-c', hook.command], {
        input,
        cwd,
        env: { ...process.env, ...env },
        encoding: 'utf8',
        timeout: 60_000,
      });
      if (isFailedRun(result)) failures += 1;
      const elapsed = Number((process.hrtime.bigint() - started) / 1_000_000n);
      group.push(elapsed);
      samples.push(elapsed);
    }
  }
  return { ...hook, skipped: false, samples, failures, ...summarize(groups) };
}

export function parseRuns(value) {
  const runs = Number(value);
  if (!Number.isInteger(runs) || runs < 1) {
    throw new Error(`--runs needs a positive integer, got: ${value === undefined ? '(missing)' : value}`);
  }
  return runs;
}

function main(argv) {
  let runs = 5;
  let settingsPath = null;
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--runs') { runs = parseRuns(argv[i + 1]); i += 1; continue; }
    if (argv[i] === '--settings') {
      settingsPath = argv[i + 1];
      if (!settingsPath) throw new Error('--settings needs a path');
      i += 1;
      continue;
    }
    throw new Error(`unknown argument: ${argv[i]} (usage: bench-hook-stack.mjs [--runs N] [--settings PATH])`);
  }
  const cwd = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  settingsPath = settingsPath || join(cwd, '.claude', 'settings.json');
  const settings = JSON.parse(readFileSync(settingsPath, 'utf8'));
  const bash = resolveBash();
  if (!bash) throw new Error('no usable bash found (same resolver the wired hooks use) — cannot measure');
  const scratch = mkdtempSync(join(tmpdir(), 'hook-bench-'));
  try {
    const env = benchEnv(scratch, cwd, pluginRootFor(settingsPath));
    const rows = enumerateHooks(settings).map((h) => benchOne(h, { runs, cwd, env, bash }));
    process.stdout.write(formatReport(rows, { settings: settingsPath, runs }) + '\n');
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
  return 0;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  process.exit(main(process.argv.slice(2)));
}
