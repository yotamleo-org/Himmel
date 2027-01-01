// Spec for the hook-stack benchmark + the hook timeout invariant.
//
// Scope (operator, 2026-08-20): pin OUR contract — the report shape the
// re-benchmark recipe in docs/internals/enforcement.md tells a reader to
// diff, and the structural rule that no hook is left on Claude Code's 600s
// default. Claude Code's own hook runner is NOT under test here.

import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

import {
  SLO_P95_MS,
  MIN_TIMEOUT_HEADROOM,
  enumerateHooks,
  toolNameFor,
  toolNamesFor,
  payloadFor,
  percentile,
  summarize,
  statusFor,
  labelFor,
  formatReport,
  pluginRootFor,
  benchEnv,
  isFailedRun,
  parseRuns,
  SKIP,
} from './bench-hook-stack.mjs';
import { declaredSeconds } from '../himmel/phase-share.mjs';

const REPO = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const CONFIGS = [
  join(REPO, '.claude', 'settings.json'),
  join(REPO, 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'hooks.json'),
];

test('enumerateHooks flattens every command hook with its event, matcher and timeout', () => {
  const rows = enumerateHooks({
    hooks: {
      PreToolUse: [{ matcher: 'Bash', hooks: [{ type: 'command', command: 'a', timeout: 15 }] }],
      SessionStart: [{ hooks: [{ type: 'command', command: 'b' }] }],
    },
  });
  assert.deepEqual(rows, [
    { event: 'PreToolUse', matcher: 'Bash', command: 'a', timeout: 15 },
    { event: 'SessionStart', matcher: '', command: 'b', timeout: null },
  ]);
});

test('enumerateHooks ignores non-command entries and a missing hooks tree', () => {
  assert.deepEqual(enumerateHooks({}), []);
  assert.deepEqual(
    enumerateHooks({ hooks: { Stop: [{ hooks: [{ type: 'prompt', command: 'x' }] }] } }),
    [],
  );
});

test('toolNameFor picks the first literal alternative, defaulting to Bash', () => {
  assert.equal(toolNameFor('Bash|Read'), 'Bash');
  assert.equal(toolNameFor('*'), 'Bash');
  assert.equal(toolNameFor(''), 'Bash');
  assert.equal(toolNameFor('mcp__plugin_atlassian_atlassian__.*'), 'mcp__plugin_atlassian_atlassian__');
  assert.equal(toolNameFor('Agent'), 'Agent');
});

test('toolNamesFor returns EVERY alternative, so a slower branch gets benched too', () => {
  assert.deepEqual(toolNamesFor('Bash|Read|Grep'), ['Bash', 'Read', 'Grep']);
  assert.deepEqual(toolNamesFor('Edit|Write|MultiEdit|NotebookEdit'), ['Edit', 'Write', 'MultiEdit', 'NotebookEdit']);
  assert.deepEqual(toolNamesFor('*'), ['Bash']);
  assert.deepEqual(toolNamesFor(''), ['Bash']);
  assert.deepEqual(toolNamesFor('^([^B].*|Bash.+)$'), ['Read']);
  assert.deepEqual(toolNamesFor('.*Bash.+|.+Bash.*|Grep|mcp__.*qmd.*'), ['Grep', 'mcp__qmd']);
  assert.deepEqual(toolNamesFor('Bash|Read|mcp__.*'), ['Bash', 'Read', 'mcp__']);
});

test('payloadFor carries the event name and a BENIGN command so acting branches stay dormant', () => {
  const pre = payloadFor('PreToolUse', 'Bash', '/repo');
  assert.equal(pre.hook_event_name, 'PreToolUse');
  assert.equal(pre.tool_name, 'Bash');
  assert.equal(pre.tool_input.command, 'echo himmel-hook-bench');

  const post = payloadFor('PostToolUse', 'Agent', '/repo');
  assert.equal(post.tool_response.stdout, 'himmel-hook-bench');
  assert.doesNotMatch(JSON.stringify(post).toLowerCase(), /session limit|usage limit reached/);

  assert.equal(payloadFor('SessionStart', '', '/repo').source, 'startup');
  assert.equal(payloadFor('SessionEnd', '', '/repo').reason, 'clear');
  assert.equal(payloadFor('Stop', '', '/repo').stop_hook_active, false);
});

test('payloadFor shapes tool_input per tool so a hook finds the field it reads', () => {
  assert.equal(payloadFor('PreToolUse', 'Agent', '/repo').tool_input.subagent_type, 'Explore');
  assert.ok(payloadFor('PreToolUse', 'Skill', '/repo').tool_input.skill);
  assert.equal(payloadFor('PreToolUse', 'Grep', '/repo').tool_input.pattern, 'himmel-hook-bench');
  assert.match(payloadFor('PreToolUse', 'Edit|Write', '/repo').tool_input.file_path, /README\.md$/);
});

test('benchEnv redirects every write-through hook at the scratch dir', () => {
  const env = benchEnv('/scratch', '/repo');
  assert.equal(env.CLAUDE_PROJECT_DIR, '/repo');
  assert.equal(env.HIMMEL_TRUST_LEDGER_DIR, '/scratch');
  assert.match(env.HIMMEL_SESSION_RUNS_LEDGER, /session-runs\.jsonl$/);
  assert.equal(env.AUTO_ARM_BIN, '/bin/true');
  for (const key of ['AUTO_ARM_STATE_DIR', 'WHERE_ARE_WE_STATE_DIR', 'UPDATE_CHECK_STATE_DIR', 'QMD_STALENESS_CACHE_DIR']) {
    assert.match(env[key], /^[\\/]scratch[\\/]/, key);
  }
  assert.equal(env.CLAUDE_PLUGIN_ROOT, undefined);
  assert.equal(benchEnv('/scratch', '/repo', '/plugin').CLAUDE_PLUGIN_ROOT, '/plugin');
});

test('pluginRootFor resolves <plugin>/hooks/hooks.json, and nothing else', () => {
  assert.equal(pluginRootFor('a/b/marketplace/plugins/himmel-ops/hooks/hooks.json'), 'a/b/marketplace/plugins/himmel-ops');
  assert.equal(pluginRootFor('/repo/.claude/settings.json'), null);
});

test('canary: the CJS bash resolver is reachable from this ESM module', () => {
  const { resolveBash } = createRequire(import.meta.url)('./run-hook-with-bash.js');
  assert.equal(typeof resolveBash, 'function');
  assert.ok(resolveBash(), 'no usable bash on this machine');
});

test('percentile uses nearest-rank and tolerates an empty sample', () => {
  assert.equal(percentile([], 95), 0);
  assert.equal(percentile([10], 95), 10);
  assert.equal(percentile([5, 1, 3, 2, 4], 50), 3);
  assert.equal(percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 95), 10);
});

test('summarize reports the WORST matcher alternative, not a pooled distribution', () => {
  const fast = Array(100).fill(100);
  const slow = [900];
  assert.equal(percentile([...fast, ...slow], 95), 100);
  assert.deepEqual(summarize([fast, slow]), { p50: 900, p95: 900, max: 900 });
  assert.deepEqual(summarize([fast]), { p50: 100, p95: 100, max: 100 });
  assert.deepEqual(summarize([[], []]), { p50: 0, p95: 0, max: 0 });
});

test('statusFor flags a failed run, a missing timeout, a tight timeout and an SLO breach', () => {
  assert.equal(statusFor({ skipped: true }), 'skipped');
  assert.equal(statusFor({ timeout: null, p95: 5, failures: 0 }), 'warn:no-timeout');
  assert.equal(statusFor({ timeout: 15, p95: 800, failures: 0 }), 'ok');
  assert.equal(statusFor({ timeout: 15, p95: 6000, failures: 0 }), 'warn:tight');
  assert.equal(statusFor({ timeout: 60, p95: SLO_P95_MS + 1, failures: 0 }), 'warn:slo');
  assert.equal(statusFor({ timeout: 15, p95: 2, failures: 1 }), 'warn:failed');
});

test('isFailedRun accepts only the two hook OUTCOMES, not every protocol exit', () => {
  assert.equal(isFailedRun({ status: 0 }), false);
  assert.equal(isFailedRun({ status: 2 }), false);
  assert.equal(isFailedRun({ status: 1 }), true);
  assert.equal(isFailedRun({ status: 127 }), true);
  assert.equal(isFailedRun({ error: new Error('ENOENT') }), true);
  assert.equal(isFailedRun({ status: null, signal: 'SIGTERM' }), true);
  assert.equal(isFailedRun({ status: null }), true);
  assert.equal(isFailedRun(null), true);
});

test('parseRuns refuses anything that would make the statistics meaningless', () => {
  assert.equal(parseRuns('7'), 7);
  assert.equal(parseRuns(3), 3);
  for (const bad of [undefined, '0', '-1', '2.5', 'abc', '']) {
    assert.throws(() => parseRuns(bad), /--runs needs a positive integer/, `runs=${bad}`);
  }
});

test('labelFor reduces a wrapped hook command to the script it runs', () => {
  assert.equal(
    labelFor('node "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js" "$CLAUDE_PROJECT_DIR/scripts/hooks/block-git-stash.sh"'),
    'block-git-stash.sh',
  );
  assert.equal(
    labelFor('node "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js" --chain "$CLAUDE_PROJECT_DIR/scripts/hooks/a.sh" "$CLAUDE_PROJECT_DIR/scripts/hooks/b.sh"'),
    'chain(a.sh+b.sh)',
  );
  assert.equal(
    labelFor('node "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js" --chain --entry-timeout-s=61 --each --himmel-scope --fail-closed-when "A=1" "$CLAUDE_PROJECT_DIR/scripts/hooks/a.sh" --window-s=10 "$CLAUDE_PROJECT_DIR/scripts/hooks/b.sh"'),
    'chain(a.sh+b.sh)',
  );
  assert.equal(labelFor('C:/Users/x/.local/bin/graphify.EXE hook-guard search'), 'graphify.EXE');
  assert.equal(labelFor('/usr/bin/somehook --flag value'), 'somehook');
});

test('formatReport emits the header, one tab-separated row per hook, and a SUMMARY', () => {
  const rows = [
    { event: 'PreToolUse', matcher: 'Bash', command: 'x/a.sh', timeout: 15, skipped: false, failures: 0, p50: 300, p95: 400, max: 500 },
    { event: 'PostToolUse', matcher: 'Bash', command: 'x/trigger-cr-on-push.sh', timeout: 60, skipped: true, failures: 0 },
    { event: 'Stop', matcher: '', command: 'x/c.sh', timeout: null, skipped: false, failures: 0, p50: 1, p95: 2, max: 3 },
  ];
  const lines = formatReport(rows, { settings: '/s.json', runs: 7 }).split('\n');
  assert.match(lines[0], /^hook-stack bench — settings=\/s\.json runs=7 slo_p95_ms=1000$/);
  assert.equal(lines[1], 'EVENT\tTIMEOUT\tP50\tP95\tMAX\tSTATUS\tHOOK');
  assert.equal(lines[2], 'PreToolUse\t15s\t300ms\t400ms\t500ms\tok\ta.sh');
  assert.equal(lines[3], 'PostToolUse\t60s\t-\t-\t-\tskipped\ttrigger-cr-on-push.sh');
  assert.equal(lines[4], 'Stop\t-\t1ms\t2ms\t3ms\twarn:no-timeout\tc.sh');
  assert.equal(lines[5], 'SUMMARY: hooks=3 measured=2 skipped=1 warn=1 no_timeout=1 failed=0 slowest_hook_p95_ms=400');
  assert.equal(lines.length, 6);
});

test('SKIP covers every hook that emits something outbound and irreversible', () => {
  assert.deepEqual([...SKIP].sort(), [
    'jira-nudge-on-end.sh',
    'telegram-notification.sh',
    'telegram-session-end.sh',
    'trigger-cr-on-pr-create.sh',
    'trigger-cr-on-push.sh',
  ]);
});

function scriptPathsFor(command, pluginRoot) {
  return command.split(/\s+/).filter(Boolean)
    .filter((p) => /\.(sh|mjs|js|ts)"?$/.test(p) && !p.includes('run-hook-with-bash.js'))
    .map((token) => token.replace(/^"|"$/g, '')
      .replace('${CLAUDE_PLUGIN_ROOT}', pluginRoot)
      .replace('$CLAUDE_PROJECT_DIR', REPO));
}

const OUTBOUND_MARKERS = [
  /api\.telegram\.org/,
  /scripts\/telegram\/session-status\.ts/,
  /(cr|coderabbit)-trigger-ledger/,
  /gh (pr|issue) comment/,
  /gh (issue|release|api)[^\n]*(--method|-X) *(POST|PUT|PATCH|DELETE)/,
  /gh api (?!graphql\b)[^\n]*(-f |--field |--raw-field )/,
  /gh api graphql[^\n]*mutation/,
  /gh api[^\n]*--input /,
  /curl[^\n]*(-X|--request) *(POST|PUT|PATCH|DELETE)/,
  /curl[^\n]*(--data|-d |--form|-F |--upload-file|-T )/,
];

const codeOnly = (text) => text
  .split('\n').filter((l) => !/^\s*#/.test(l)).join('\n')
  .replace(/\\\r?\n\s*/g, ' ');

function sourceOf(script) {
  const body = codeOnly(readFileSync(script, 'utf8'));
  const helpers = [...body.matchAll(/lib\/([a-z0-9-]+\.sh)/g)]
    .map((m) => join(REPO, 'scripts', 'lib', m[1]))
    .filter((p) => existsSync(p));
  return [body, ...helpers.map((p) => codeOnly(readFileSync(p, 'utf8')))].join('\n');
}

test('no wired hook can emit outbound without being in SKIP', () => {
  let scanned = 0;
  for (const config of CONFIGS) {
    if (!existsSync(config)) continue;
    const pluginRoot = pluginRootFor(config) ?? '';
    for (const hook of enumerateHooks(JSON.parse(readFileSync(config, 'utf8')))) {
      for (const script of scriptPathsFor(hook.command, pluginRoot)) {
        if (!existsSync(script)) continue;
        scanned += 1;
        const body = sourceOf(script);
        if (!OUTBOUND_MARKERS.some((m) => m.test(body))) continue;
        assert.ok(
          SKIP.some((s) => hook.command.includes(s)),
          `${labelFor(hook.command)} can emit outbound but is not in SKIP — benchmarking it would send for real`,
        );
      }
    }
  }
  assert.ok(scanned > 20, `expected to resolve most hook scripts, only scanned ${scanned}`);
});

for (const config of CONFIGS) {
  test(`every command hook in ${config.split(/[\\/]/).slice(-2).join('/')} carries an explicit timeout`, (t) => {
    if (!existsSync(config)) return t.skip('config not present in this checkout');
    const hooks = enumerateHooks(JSON.parse(readFileSync(config, 'utf8')));
    assert.ok(hooks.length > 0, 'expected at least one command hook');
    const untimed = hooks.filter((h) => h.timeout === null).map((h) => labelFor(h.command));
    assert.deepEqual(untimed, [], `left on Claude Code's 600s default: ${untimed.join(', ')}`);
    const ALLOWED = [3, 10, 15, 20, declaredSeconds('PreToolUse', 'mcp-policy', 15), 30, 60, 180, declaredSeconds('PreToolUse', 'shell-chain', 180), 400];
    const outOfBand = hooks.filter((h) => !ALLOWED.includes(h.timeout));
    assert.deepEqual(outOfBand.map((h) => `${labelFor(h.command)}=${h.timeout}s`), []);
    assert.ok(Math.min(...ALLOWED) >= SLO_P95_MS * MIN_TIMEOUT_HEADROOM / 1000);
  });
}

test('exactly 1 PreToolUse matcher group in .claude/settings.json matches the Bash tool', (t) => {
  const config = join(REPO, '.claude', 'settings.json');
  if (!existsSync(config)) return t.skip('config not present in this checkout');
  const settings = JSON.parse(readFileSync(config, 'utf8'));
  const groups = (settings.hooks && settings.hooks.PreToolUse) || [];
  const bashGroups = groups.filter((g) => toolNamesFor(g.matcher).includes('Bash'));
  assert.deepEqual(
    bashGroups.map((g) => g.matcher),
    ['Bash'],
  );
});
