#!/usr/bin/env node
// hooks/wire-plugin-hook-bash.mjs — sanctioned plugin wiring chokepoint.
// Kept separate from wire-hook-bash.mjs because installed-plugin commands use
// CLAUDE_PLUGIN_ROOT plus optional project-local targets, a different grammar.

import { readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const EXPECTED_COUNTS = Object.freeze({
  PreToolUse: 25,
  SessionStart: 7,
  SessionEnd: 4,
  Notification: 1,
  PostToolUse: 3,
  PostToolUseFailure: 3,
});
export const EXPECTED_HOOKS = Object.freeze([
  { event: 'PreToolUse', script: 'inject-minerva-critic.sh', source: 'plugin' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-docker-privesc.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-infra-destroy.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-merged-pr-commit.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-unresolved-cr-merge.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-worker-write-fence.sh', failClosedWhen: 'HIMMEL_WORKER=1' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-graphify-egress.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-rogue-codex-exec.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-lesson-enforcement-writes.sh', failClosedWhen: 'HIMMEL_LESSON_LOOP=1' , himmelScope: true },
  { event: 'PreToolUse', script: 'guard-implementor-dispatch.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'guard-chief-dispatch.sh', failClosedWhen: 'HIMMEL_CONSOLE=1' , himmelScope: true },
  { event: 'PreToolUse', script: 'guard-subagent-model.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'guard-retask-channel.sh' , himmelScope: true },
  { event: 'PreToolUse', script: 'guard-chief-foreground.sh', failClosedWhen: 'HIMMEL_CONSOLE=1' , himmelScope: true },
  { event: 'PreToolUse', script: 'guard-chief-kill.sh', failClosedWhen: 'HIMMEL_CONSOLE=1' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-agent-native-egress.sh', source: 'plugin' , himmelScope: false },
  { event: 'PreToolUse', script: 'guard-judge-writes.sh', source: 'plugin' , himmelScope: false },
  { event: 'PreToolUse', script: 'guard-rm-writes.sh', source: 'plugin' , himmelScope: false },
  { event: 'PreToolUse', script: 'block-busy-loop.sh', source: 'plugin' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-vault-sweep.sh', source: 'plugin' , himmelScope: true },
  { event: 'PreToolUse', script: 'redirect-webfetch-walled-hosts.sh', source: 'plugin' , himmelScope: true },
  { event: 'PreToolUse', script: 'steer-t3-tool-calls.sh', source: 'plugin' , himmelScope: true },
  { event: 'PreToolUse', script: 'block-token-shaped-web-query.sh', source: 'plugin' , himmelScope: true },
  { event: 'PreToolUse', script: 'guard-readiness-tools.sh', failClosedWhen: 'HIMMEL_READINESS=1' , himmelScope: true },
  { event: 'PreToolUse', script: 'peer-taint-gate.sh', source: 'plugin' , himmelScope: false },
  { event: 'SessionStart', script: 'inject-where-are-we.sh' , himmelScope: true },
  { event: 'SessionStart', script: 'inject-doc-freshness.sh' , himmelScope: true },
  { event: 'SessionStart', script: 'inject-worktree-nudge.sh' , himmelScope: true },
  { event: 'SessionStart', script: 'record-hook-integrity.sh' , himmelScope: true },
  { event: 'SessionStart', script: 'record-primary-baseline.sh' , himmelScope: true },
  { event: 'SessionStart', script: 'peer-taint-resume.sh', source: 'plugin' , himmelScope: false },
  { event: 'SessionStart', script: 'readiness-session.sh', args: ['startup'], failClosedWhen: 'HIMMEL_READINESS=1' , himmelScope: true },
  { event: 'SessionEnd', script: 'refresh-where-are-we-on-end.sh' , himmelScope: true },
  { event: 'SessionEnd', script: 'jira-nudge-on-end.sh' , himmelScope: true },
  { event: 'SessionEnd', script: 'telegram-session-end.sh' , himmelScope: true },
  { event: 'SessionEnd', script: 'readiness-session.sh', args: ['cleanup'], failClosedWhen: 'HIMMEL_READINESS=1' , himmelScope: true },
  { event: 'Notification', script: 'telegram-notification.sh' , himmelScope: true },
  { event: 'PostToolUse', script: 'peer-taint-mark.sh', source: 'plugin' , himmelScope: false },
  { event: 'PostToolUse', script: 'phi-read-mark.sh', source: 'plugin' , himmelScope: false },
  { event: 'PostToolUse', script: 'guard-retask-channel.sh' , himmelScope: true },
  { event: 'PostToolUseFailure', script: 'peer-taint-mark.sh', source: 'plugin' , himmelScope: false },
  { event: 'PostToolUseFailure', script: 'phi-read-mark.sh', source: 'plugin' , himmelScope: false },
  { event: 'PostToolUseFailure', script: 'suggest-missing-path.sh', source: 'plugin' , himmelScope: true },
]);
const GUARD_DIR = '${CLAUDE_PLUGIN_ROOT}/hooks';
const guardFence = (script) => ({
  matcherFrom: script,
  command: `bash "${GUARD_DIR}/translate-tool-call.sh" --himmel-skip "${GUARD_DIR}/fences/hooks/${script}"`,
});
export const GUARD_HOOKS = Object.freeze([
  {
    matcherFrom: 'block-docker-privesc.sh',
    command: `if node "${GUARD_DIR}/lib/chain-launchers.cjs" "$CLAUDE_PROJECT_DIR/.claude/settings.json" 2>/dev/null | grep -F 'block-destructive-commands.sh' >/dev/null; then exit 0; fi; bash "${GUARD_DIR}/translate-tool-call.sh" "${GUARD_DIR}/block-destructive-commands.sh"`,
  },
  guardFence('block-docker-privesc.sh'),
  guardFence('block-infra-destroy.sh'),
  guardFence('block-busy-loop.sh'),
  guardFence('block-token-shaped-web-query.sh'),
]);
const OPS_HOOKS_PATH = join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'hooks.json');

function opsMatcher(ops, script) {
  const found = (ops.hooks?.PreToolUse ?? []).filter((group) =>
    group.hooks?.some((hook) => String(hook.command).includes(`/${script}"`)));
  const matcher = found.length === 1 ? found[0].matcher : undefined;
  if (typeof matcher !== 'string' || matcher === '') {
    fail(`himmel-ops hooks.json gives no single matcher for ${script}`);
  }
  return matcher;
}

export function assertGuardHooks(text, opsText = readFileSync(OPS_HOOKS_PATH, 'utf8')) {
  const actual = parseJson(text, 'himmel-guard hooks').hooks;
  const ops = parseJson(opsText, 'himmel-ops hooks');
  const expected = {
    PreToolUse: GUARD_HOOKS.map(({ matcherFrom, command }) => ({
      matcher: opsMatcher(ops, matcherFrom),
      hooks: [{ type: 'command', command, timeout: 15 }],
    })),
  };
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    fail('himmel-guard hook inventory mismatch: hooks.json differs from GUARD_HOOKS');
  }
}

const COMMAND_FIELD = /("command")(\s*:\s*)("(?:\\.|[^"\\])*")/g;
const COMMAND_SENTINEL = '__WIRE_PLUGIN_HOOK_BASH_COMMAND__';

function fail(message) {
  throw new Error(message);
}

function parseJson(text, label) {
  try {
    return JSON.parse(text);
  } catch (error) {
    fail(`${label} is not valid JSON: ${error.message}`);
  }
}

function hookEntries(pluginHooks) {
  const hooks = pluginHooks?.hooks;
  if (!hooks || typeof hooks !== 'object' || Array.isArray(hooks)) {
    fail('hooks must be an object');
  }

  const unexpectedEvents = Object.keys(hooks).filter((name) => !(name in EXPECTED_COUNTS));
  if (unexpectedEvents.length > 0) {
    fail(`hook inventory has unexpected event(s): ${unexpectedEvents.join(', ')}`);
  }

  const entries = [];
  for (const [event, expected] of Object.entries(EXPECTED_COUNTS)) {
    const groups = hooks[event];
    if (!Array.isArray(groups)) fail(`hooks.${event} must be an array`);

    let count = 0;
    groups.forEach((group, groupIndex) => {
      if (!group || !Array.isArray(group.hooks)) {
        fail(`hooks.${event}[${groupIndex}].hooks must be an array`);
      }
      group.hooks.forEach((hook, hookIndex) => {
        entries.push({
          event,
          path: `hooks.${event}[${groupIndex}].hooks[${hookIndex}]`,
          hook,
        });
        count += 1;
      });
    });
    if (count !== expected) {
      fail(`hook inventory mismatch for ${event}: expected ${expected}, found ${count}`);
    }
  }

  if (entries.length !== EXPECTED_HOOKS.length) {
    fail(`hook inventory total mismatch: expected ${EXPECTED_HOOKS.length}, found ${entries.length}`);
  }
  return entries;
}

export function assertInventoryStructure(rows) {
  for (const row of rows) {
    if (row.source !== 'plugin' && row.himmelScope !== true) {
      fail(`inventory row ${row.event} ${row.script} is project-relative and must set himmelScope: true`);
    }
  }
}

function argTail(expected) {
  return (expected.args ?? []).map((word) => ` ${word}`).join('');
}

function unwiredCommand(expected) {
  if (expected.source === 'plugin') {
    return `bash "\${CLAUDE_PLUGIN_ROOT}/hooks/${expected.script}"`;
  }
  if (expected.failClosedWhen) {
    const eq = expected.failClosedWhen.indexOf('=');
    const name = expected.failClosedWhen.slice(0, eq);
    const value = expected.failClosedWhen.slice(eq + 1);
    const hookName = expected.script.replace(/\.sh$/, '');
    return `bash -c 'h="$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"; if [ -f "$h" ]; then exec bash "$h"${argTail(expected)}; elif [ "\${${name}:-0}" = "${value}" ]; then echo "${hookName}: hook script missing while ${expected.failClosedWhen} (stale checkout?) - failing closed" >&2; exit 2; fi'`;
  }
  return `bash -c 'h="$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"; if [ -f "$h" ]; then exec bash "$h"${argTail(expected)}; fi'`;
}

const LAUNCHER = 'command -p sh "${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"';
const SCOPE_LIB = '"${CLAUDE_PLUGIN_ROOT}/hooks/lib/himmel-scope.sh"';

function ungatedWiredCommand(expected) {
  if (expected.source === 'plugin') {
    return `${LAUNCHER} "\${CLAUDE_PLUGIN_ROOT}/hooks/${expected.script}"`;
  }
  const failClosed = expected.failClosedWhen
    ? ` --fail-closed-when "${expected.failClosedWhen}"`
    : '';
  return `${LAUNCHER} --optional${failClosed} "$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"${argTail(expected)}`;
}

export function wiredCommand(expected) {
  if (!expected.himmelScope) return ungatedWiredCommand(expected);
  const skipArg = expected.failClosedWhen ? ` ${expected.failClosedWhen}` : '';
  const gate = `if command -p sh ${SCOPE_LIB} skip${skipArg}; then exit 0; fi; `;
  const scoped = ungatedWiredCommand(expected).replace(`${LAUNCHER} `, `${LAUNCHER} --himmel-scope `);
  return `${gate}${scoped}`;
}

function legacyWiredCommand(expected) {
  const launcher = 'node "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"';
  if (expected.source === 'plugin') {
    return `${launcher} "\${CLAUDE_PLUGIN_ROOT}/hooks/${expected.script}"`;
  }
  const failClosed = expected.failClosedWhen
    ? ` --fail-closed-when "${expected.failClosedWhen}"`
    : '';
  return `${launcher} --optional${failClosed} "$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"${argTail(expected)}`;
}

function legacySourcedLauncher(token) {
  return `${token} "\${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "\${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"`;
}

function legacyDotWiredCommand(expected, token = '.') {
  const launcher = legacySourcedLauncher(token);
  if (expected.source === 'plugin') {
    return `${launcher} "\${CLAUDE_PLUGIN_ROOT}/hooks/${expected.script}"`;
  }
  const failClosed = expected.failClosedWhen
    ? ` --fail-closed-when "${expected.failClosedWhen}"`
    : '';
  return `${launcher} --optional${failClosed} "$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"${argTail(expected)}`;
}

function scrubHookCommands(pluginHooks) {
  const copy = parseJson(JSON.stringify(pluginHooks), 'plugin hooks clone');
  for (const { hook } of hookEntries(copy)) hook.command = COMMAND_SENTINEL;
  return copy;
}

export function assertOnlyPluginHookCommandsChanged(before, after) {
  if (JSON.stringify(scrubHookCommands(before)) !== JSON.stringify(scrubHookCommands(after))) {
    fail('a parsed field outside hook commands changed; refusing to write');
  }
}

export function rewritePluginHooksText(text) {
  const before = parseJson(text, 'plugin hooks input');
  const entries = hookEntries(before);
  const recognised = entries.map((entry, index) => {
    const expected = EXPECTED_HOOKS[index];
    if (!entry.hook || entry.hook.type !== 'command') {
      fail(`${entry.path} is not a recognised command hook`);
    }
    if (entry.event !== expected.event) {
      fail(`${entry.path} event inventory mismatch: expected ${expected.event}, found ${entry.event}`);
    }
    if (entry.hook.command === wiredCommand(expected)) return { expected, wired: true };
    if (entry.hook.command === ungatedWiredCommand(expected)) return { expected, wired: false };
    if (entry.hook.command === unwiredCommand(expected)) return { expected, wired: false };
    if (entry.hook.command === legacyWiredCommand(expected)) return { expected, wired: false };
    if (entry.hook.command === legacyDotWiredCommand(expected, '.')) return { expected, wired: false };
    if (entry.hook.command === legacyDotWiredCommand(expected, 'sh')) return { expected, wired: false };
    return fail(`${entry.path} command inventory mismatch: expected ${expected.script}, found ${entry.hook.command}`);
  });

  let commandIndex = 0;
  let changed = 0;
  const output = text.replace(COMMAND_FIELD, (whole, key, separator, literal) => {
    if (commandIndex >= recognised.length) {
      fail('found a command field outside the asserted hook inventory');
    }
    const sourceValue = parseJson(literal, `command field ${commandIndex + 1}`);
    const entry = entries[commandIndex];
    if (sourceValue !== entry.hook.command) {
      fail(`text command order does not match ${entry.path}`);
    }

    const known = recognised[commandIndex];
    commandIndex += 1;
    if (known.wired) return whole;
    changed += 1;
    return `${key}${separator}${JSON.stringify(wiredCommand(known.expected))}`;
  });

  if (commandIndex !== entries.length) {
    fail(`expected ${entries.length} textual command fields, found ${commandIndex}`);
  }

  const after = parseJson(output, 'rewritten plugin hooks');
  assertOnlyPluginHookCommandsChanged(before, after);
  return { output, changed };
}

function parseArgs(argv) {
  let check = false;
  const paths = [];
  for (const arg of argv) {
    if (arg === '--check') check = true;
    else if (arg.startsWith('-')) fail(`unknown option: ${arg}`);
    else paths.push(arg);
  }
  if (paths.length > 1) fail('only one plugin hooks path may be supplied');
  return { check, hooksPath: paths[0] };
}

function defaultHooksPath(plugin) {
  const projectDir = process.env.CLAUDE_PROJECT_DIR || resolve(HERE, '..', '..');
  return join(projectDir, 'marketplace', 'plugins', plugin, 'hooks', 'hooks.json');
}

function main() {
  try {
    assertInventoryStructure(EXPECTED_HOOKS);
    const args = parseArgs(process.argv.slice(2));
    const hooksPath = resolve(args.hooksPath || defaultHooksPath('himmel-ops'));
    const guardNamed = basename(dirname(dirname(hooksPath))) === 'himmel-guard';
    if (guardNamed || !args.hooksPath) {
      assertGuardHooks(readFileSync(guardNamed ? hooksPath : defaultHooksPath('himmel-guard'), 'utf8'));
    }
    if (guardNamed) {
      process.stdout.write(`wire-plugin-hook-bash: check passed for ${hooksPath} — himmel-guard inventory matches; wrote nothing\n`);
      return;
    }
    const input = readFileSync(hooksPath, 'utf8');
    const { output, changed } = rewritePluginHooksText(input);

    if (args.check) {
      if (changed !== 0) fail(`would rewrite ${changed} hook command(s) in ${hooksPath}; --check wrote nothing`);
      process.stdout.write(`wire-plugin-hook-bash: check passed for ${hooksPath} — already wired; no change needed; wrote nothing\n`);
      return;
    }

    if (changed === 0) {
      process.stdout.write(`wire-plugin-hook-bash: ${hooksPath} is already wired; no change made\n`);
      return;
    }

    writeFileSync(hooksPath, output, 'utf8');
    process.stdout.write(`wire-plugin-hook-bash: rewrote ${changed} hook command(s) in ${hooksPath}; other fields unchanged\n`);
  } catch (error) {
    process.stderr.write(`wire-plugin-hook-bash: REFUSED — ${error.message}\n`);
    process.exitCode = 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main();
