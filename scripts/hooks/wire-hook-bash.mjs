#!/usr/bin/env node
// hooks/wire-hook-bash.mjs — sanctioned settings wiring chokepoint.
//
// `.claude/settings.json` is deliberately deny-listed for direct agent edits.
// This script performs one narrow transformation: route the hook commands it
// OWNS through run-hook-with-bash.js. It IGNORES every event and entry it does
// not own (foreign event keys, and foreign entries inside owned events such as
// the trust ledger), so a second sanctioned writer may add its own hooks
// without this one refusing. It still FAILS LOUDLY on an impostor — a
// scripts/hooks/*.sh invocation, under an owned event, naming a script not in
// the owned inventory — because that is a command this tool would otherwise
// route and execute. It proves the parsed permissions.allow/deny/ask values are
// unchanged and that no parsed field except its OWN owned hook commands changed
// (own-only validation, so the two settings.json writers coexist).

import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

import chains from '../../marketplace/plugins/himmel-guard/hooks/lib/chain-launchers.cjs';
import { withSettingsLock } from '../lib/settings-lock.mjs';
import configAudit from '../lib/config-audit.cjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const { CHAIN_LAUNCHERS, LAUNCHER_COMMAND_RE, launcherSuffix, launcherSuffixScripts, wrapWithFallback, readExpandedSettings, renderLauncher } = chains;
export { CHAIN_LAUNCHERS, readExpandedSettings, renderLauncher };
export function expandSettingsText(text, hooksDir = HERE) {
  return chains.expandSettingsText(text, hooksDir);
}

const OWNED_EVENTS = Object.freeze(new Set(['PreToolUse', 'PostToolUse', 'SessionStart', 'PostToolUseFailure', 'PermissionRequest']));
export const EXPECTED_SCRIPT_ORDER = Object.freeze([
  'guard-identical-denied-retry.sh',
  'guard-merge-compound.sh',
  'auto-approve-safe-bash.sh',
  'check-cr-marker-on-pr-create.sh',
  'block-fork-sync-pr.sh',
  'block-jira-compound-write.sh',
  'block-tail-pipe-on-gates.sh',
  'block-read-secrets.sh',
  'read-clamp.sh',
  'block-destructive-commands.sh',
  'block-git-stash.sh',
  'block-bare-qmd-query.sh',
  'block-rogue-claude-schedule.sh',
  'block-chokepoint-env-prefix.sh',
  'require-quiet-run.sh',
  'block-edit-live-settings.sh',
  'block-write-into-main-checkout.sh',
  'block-bank-lift-writes.sh',
  'block-himmel-config-writes.sh',
  'guard-relay-writes.sh',
  'guard-bus-store.sh',
  'block-subagent-release-operator.sh',
  'block-station-load-test.sh',
  'block-unbounded-tmp-walk.sh',
  'guard-pr-check-literal.sh',
  'guard-chief-ctl-role.sh',
  'guard-outside-issue-create.sh',
  'allow-thread-resolve.sh',
  'approval-grant-check.sh',
  'block-read-secrets.sh',
  'block-destructive-commands.sh',
  'block-git-stash.sh',
  'block-rogue-claude-schedule.sh',
  'block-chokepoint-env-prefix.sh',
  'block-edit-live-settings.sh',
  'block-unexpanded-file-path.sh',
  'block-read-secrets.sh',
  'read-clamp.sh',
  'block-unexpanded-file-path.sh',
  'guard-judge-write-scope.sh',
  'block-edit-on-main.sh',
  'block-edit-live-settings.sh',
  'guard-memory-capture.sh',
  'block-bank-lift-writes.sh',
  'block-himmel-config-writes.sh',
  'guard-relay-writes.sh',
  'guard-bus-store.sh',
  'guard-decision-number.sh',
  'block-new-comment-edit.sh',
  'check-write-hold.sh',
  'orchestrator-inline-guard.sh',
  'block-worker-askuserquestion.sh',
  'guard-worker-wakeup.sh',
  'guard-worker-milestone-message.sh',
  'guard-agent-model.sh',
  'record-subagent-state.sh',
  'redirect-webfetch-walled-hosts.sh',
  'block-t3code-unwatch-open-pr.sh',
  'guard-t3-thread-tools.sh',
  'guard-t3-route.sh',
  'block-backend-tier.sh',
  'mcp-policy.sh',
  'auto-arm-on-cap.sh',
  'guard-worker-context-handoff.sh',
  'block-subagent-park.sh',
  'auto-arm-on-subagent-cap.sh',
  'record-subagent-state.sh',
  'trigger-cr-on-pr-create.sh',
  'trigger-cr-on-push.sh',
  'detect-dirty-primary.sh',
  'memory-bash-line-check.sh',
  'inject-search-tools-note.sh',
  'check-hook-file-parse.sh',
  'record-read-clamp.sh',
  'detect-token-in-output.sh',
  'claudex-inbox-hook.sh',
  'bus-deliver-hook.sh',
  'check-update-available.sh',
  'inject-initiative.sh',
  'qmd-staleness-notice.sh',
  'graphify-freshness-advisory.sh',
  'memory-index-state-notice.sh',
  'claudex-inbox-sessionstart.sh',
  'bus-deliver-sessionstart.sh',
  'chief-compact-reinject.sh',
  'record-subagent-state.sh',
  'detect-token-in-output.sh',
  'read-clamp-failure.sh',
  'record-subagent-state.sh',
  'permission-allow-gate-shapes.sh',
  'afk-prompt-to-request.sh',
]);
const KNOWN_HOOK_SCRIPTS = new Set(EXPECTED_SCRIPT_ORDER);
const COMMAND_FIELD = /("command")(\s*:\s*)("(?:\\.|[^"\\])*")/g;
const COMMAND_SENTINEL = '__WIRE_HOOK_BASH_COMMAND__';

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

function hookEntries(settings, hooksDir = HERE) {
  const hooks = settings?.hooks;
  if (!hooks || typeof hooks !== 'object' || Array.isArray(hooks)) {
    fail('hooks must be an object');
  }

  const entries = [];
  for (const event of Object.keys(hooks)) {
    if (!OWNED_EVENTS.has(event)) continue;
    const groups = hooks[event];
    if (!Array.isArray(groups)) fail(`hooks.${event} must be an array`);

    groups.forEach((group, groupIndex) => {
      if (!group || !Array.isArray(group.hooks)) {
        fail(`hooks.${event}[${groupIndex}].hooks must be an array`);
      }
      group.hooks.forEach((hook, hookIndex) => {
        const entryPath = `hooks.${event}[${groupIndex}].hooks[${hookIndex}]`;
        const c = classifyCommand(hook && hook.command, hooksDir);
        if (c.kind === 'impostor') {
          fail(`${entryPath} invokes unrecognised hook script: ${c.script}`);
        }
        if (c.kind === 'malformed-ceiling') {
          fail(`${entryPath} carries --entry-timeout-s outside its one form: --chain --entry-timeout-s=<61..600> right before the members`);
        }
        if (c.kind === 'malformed-launcher') {
          fail(`${entryPath} runs ${c.script}, which ${c.reason}`);
        }
        const launcher = event === 'PreToolUse' ? CHAIN_LAUNCHERS[group.matcher] : undefined;
        if (c.launcher && c.launcher !== launcher) {
          fail(`${entryPath} runs ${c.launcher} under matcher ${JSON.stringify(group.matcher)}, which is not its chain`);
        }
        if (c.kind === 'owned') {
          entries.push({ path: entryPath, hook, classified: c });
        }
      });
    });
  }
  return entries;
}

const LEGACY_LAUNCHER = 'node "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js"';

const WIRED_RE = new RegExp(
  '^if \\[ -f "\\$CLAUDE_PROJECT_DIR/scripts/lib/run-node\\.sh" \\]; then command -p sh '
  + '"\\$CLAUDE_PROJECT_DIR/scripts/lib/run-node\\.sh" "\\$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash\\.js"( .+); '
  + 'else node "\\$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash\\.js"\\1; fi$'
);

const LEGACY_WIRED_RE = new RegExp(
  '^if \\[ -f "\\$CLAUDE_PROJECT_DIR/scripts/lib/run-node\\.sh" \\]; then (?:\\.|sh) '
  + '"\\$CLAUDE_PROJECT_DIR/scripts/lib/run-node\\.sh" "\\$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash\\.js"( .+); '
  + 'else node "\\$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash\\.js"\\1; fi$'
);

export function classifyCommand(command, hooksDir = HERE) {
  if (typeof command !== 'string') return { kind: 'foreign' };

  const launcherMatch = command.match(LAUNCHER_COMMAND_RE);
  if (launcherMatch) {
    const name = launcherMatch[1];
    if (!Object.values(CHAIN_LAUNCHERS).includes(name)) return { kind: 'impostor', script: name };
    const { suffix, reason } = launcherSuffix(name, hooksDir);
    if (reason) return { kind: 'malformed-launcher', script: name, reason };
    const c = classifyCommand(wrapWithFallback(` ${suffix}`));
    return c.kind === 'owned' ? { ...c, launcher: name } : c;
  }

  let match = command.match(/^bash \$CLAUDE_PROJECT_DIR\/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)$/);
  if (!match) {
    match = command.match(/^bash "\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)"$/);
  }
  if (match) {
    return KNOWN_HOOK_SCRIPTS.has(match[1])
      ? { kind: 'owned', scripts: [match[1]], wired: false }
      : { kind: 'impostor', script: match[1] };
  }

  let argsSuffix = null;
  let wired = false;
  const wiredMatch = command.match(WIRED_RE);
  const legacyWiredMatch = command.match(LEGACY_WIRED_RE);
  if (wiredMatch) {
    argsSuffix = wiredMatch[1];
    wired = true;
  } else if (legacyWiredMatch) {
    argsSuffix = legacyWiredMatch[1];
  } else if (command.startsWith(`${LEGACY_LAUNCHER} `)) {
    argsSuffix = ` ${command.slice(LEGACY_LAUNCHER.length + 1)}`;
  }
  if (argsSuffix !== null) {
    const parsed = launcherSuffixScripts(argsSuffix.slice(1));
    if (parsed) {
      const { scripts, declaredS } = parsed;
      const unknown = scripts.find((s) => !KNOWN_HOOK_SCRIPTS.has(s));
      return unknown ? { kind: 'impostor', script: unknown } : { kind: 'owned', scripts, wired, declaredS };
    }
    if (argsSuffix.includes('--entry-timeout')) return { kind: 'malformed-ceiling' };
  }

  return { kind: 'foreign' };
}

function wiredCommand(script) {
  return wrapWithFallback(` "$CLAUDE_PROJECT_DIR/scripts/hooks/${script}"`);
}

function bareCommand(script) {
  return `bash "$CLAUDE_PROJECT_DIR/scripts/hooks/${script}"`;
}

const INSTALL_EVENT = Object.freeze({
  'inject-search-tools-note.sh': 'PostToolUse',
  'bus-deliver-hook.sh': 'PostToolUse',
  'record-read-clamp.sh': 'PostToolUse',
  'read-clamp-failure.sh': 'PostToolUseFailure',
  'permission-allow-gate-shapes.sh': 'PermissionRequest',
  'afk-prompt-to-request.sh': 'PermissionRequest',
});

const INSTALL_MATCHER = Object.freeze({
  'inject-search-tools-note.sh': 'Bash',
  'record-read-clamp.sh': 'Read',
  'read-clamp-failure.sh': 'Read',
});

function missingOwnedScripts(entries) {
  const present = new Set(entries.flatMap((e) => e.classified.scripts));
  return [...new Set(EXPECTED_SCRIPT_ORDER)].filter((s) => !present.has(s));
}

function flatOwnedScripts(entries) {
  return entries.flatMap((e) => e.classified.scripts.map((script) => ({ path: e.path, script })));
}

function assertInventory(entries, missing, label) {
  const found = flatOwnedScripts(entries);
  const expected = EXPECTED_SCRIPT_ORDER.filter((s) => !missing.includes(s));
  if (found.length !== expected.length) {
    fail(`${label}owned hook inventory size mismatch: expected ${expected.length}, found ${found.length}`);
  }
  found.forEach((row, i) => {
    if (row.script !== expected[i]) {
      fail(`${row.path} script inventory mismatch: expected ${expected[i]}, found ${row.script}`);
    }
  });
}

function matchingBracket(text, openIdx) {
  const open = text[openIdx];
  const close = open === '[' ? ']' : '}';
  let depth = 0;
  let inString = false;
  for (let i = openIdx; i < text.length; i++) {
    const ch = text[i];
    if (inString) {
      if (ch === '\\') { i++; continue; }
      if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') { inString = true; continue; }
    if (ch === open) depth++;
    else if (ch === close) {
      depth--;
      if (depth === 0) return i;
    }
  }
  return -1;
}

function installMissingEntries(text, missing, event, hooksDir) {
  const keyMatch = text.match(new RegExp(`"${event}"\\s*:\\s*\\[`));
  if (!keyMatch) fail(`cannot install: hooks.${event} array not found in settings text`);
  const openIdx = keyMatch.index + keyMatch[0].length - 1;
  const closeIdx = matchingBracket(text, openIdx);
  if (closeIdx === -1) fail(`cannot install: hooks.${event} array is not balanced`);

  const lineStart = text.lastIndexOf('\n', keyMatch.index) + 1;
  const baseIndent = text.slice(lineStart, keyMatch.index).match(/^\s*/)[0];

  const groups = parseJson(text.slice(openIdx, closeIdx + 1), `hooks.${event} array`);

  const scoped = [];
  groups.forEach((group) => {
    (group.hooks || []).forEach((hook, hookIndex) => {
      const c = classifyCommand(hook && hook.command, hooksDir);
      if (c.kind === 'owned') for (const script of c.scripts) scoped.push({ group, hookIndex, script });
    });
  });

  for (const script of missing) {
    const pos = EXPECTED_SCRIPT_ORDER.indexOf(script);
    let anchor = null;
    for (let i = pos - 1; i >= 0; i--) {
      const candidate = scoped.find((e) => e.script === EXPECTED_SCRIPT_ORDER[i]);
      if (candidate) { anchor = candidate; break; }
    }
    if (!anchor) {
      fail(`cannot install ${script}: no preceding EXPECTED_SCRIPT_ORDER script is present in hooks.${event} to anchor after`);
    }
    const entry = { type: 'command', command: bareCommand(script), timeout: 30 };
    if (INSTALL_MATCHER[script]) {
      const group = { matcher: INSTALL_MATCHER[script], hooks: [entry] };
      groups.splice(groups.indexOf(anchor.group) + 1, 0, group);
      scoped.push({ group, hookIndex: 0, script });
      continue;
    }
    anchor.group.hooks.splice(anchor.hookIndex + 1, 0, entry);
    scoped.forEach((e) => { if (e.group === anchor.group && e.hookIndex > anchor.hookIndex) e.hookIndex += 1; });
    scoped.push({ group: anchor.group, hookIndex: anchor.hookIndex + 1, script });
  }

  const reindented = JSON.stringify(groups, null, 2)
    .split('\n')
    .map((line, i) => (i === 0 ? line : baseIndent + line))
    .join('\n');
  return text.slice(0, openIdx) + reindented + text.slice(closeIdx + 1);
}

function serialized(value) {
  return JSON.stringify(value);
}

export function assertPermissionsUnchanged(before, after) {
  for (const field of ['allow', 'deny', 'ask']) {
    const beforeValue = before?.permissions?.[field];
    const afterValue = after?.permissions?.[field];
    if (serialized(beforeValue) !== serialized(afterValue)) {
      fail(`permissions.${field} changed; refusing to write`);
    }
  }
}

function scrubHookCommands(settings, hooksDir) {
  const copy = parseJson(JSON.stringify(settings), 'settings clone');
  for (const { hook } of hookEntries(copy, hooksDir)) hook.command = COMMAND_SENTINEL;
  return copy;
}

function pruneInsertedEntries(settings, insertedScripts, hooksDir) {
  const copy = parseJson(JSON.stringify(settings), 'settings clone (prune)');
  const toPrune = new Set(insertedScripts);
  for (const event of Object.keys(copy.hooks || {})) {
    if (!OWNED_EVENTS.has(event)) continue;
    copy.hooks[event] = copy.hooks[event].filter((group) => {
      if (!Array.isArray(group.hooks)) return true;
      const had = group.hooks.length;
      group.hooks = group.hooks.filter((hook) => {
        const c = classifyCommand(hook && hook.command, hooksDir);
        return !(c.kind === 'owned' && c.scripts.length === 1 && toPrune.has(c.scripts[0]));
      });
      return !(had > 0 && group.hooks.length === 0);
    });
  }
  return copy;
}

export function assertOnlyHookCommandsChanged(before, after, insertedScripts = [], hooksDir = HERE) {
  const comparableAfter = insertedScripts.length > 0 ? pruneInsertedEntries(after, insertedScripts, hooksDir) : after;
  const scrubbedBefore = scrubHookCommands(before, hooksDir);
  const scrubbedAfter = scrubHookCommands(comparableAfter, hooksDir);
  if (serialized(scrubbedBefore) !== serialized(scrubbedAfter)) {
    fail('a parsed field outside hook commands changed; refusing to write');
  }
}

function assertDeclaredCeilings(entries) {
  for (const { path: where, hook, classified } of entries) {
    const declared = classified.declaredS;
    if (!declared) continue;
    if (declared < 61 || declared > 600 || hook.timeout !== declared) {
      fail(`${where}: --entry-timeout-s=${declared} must equal its timeout ${hook.timeout}, from 61 to 600`);
    }
  }
}

export function assertNoDuplicateInChain(entries) {
  for (const { path: where, classified } of entries) {
    const seen = new Set();
    for (const script of classified.scripts) {
      if (seen.has(script)) fail(`${where} lists ${script} twice in one chain`);
      seen.add(script);
    }
  }
}

export function assertNoRepeatedRun(order = EXPECTED_SCRIPT_ORDER) {
  for (let len = 2; len <= order.length / 2; len++) {
    for (let i = 0; i + 2 * len <= order.length; i++) {
      const first = order.slice(i, i + len);
      if (first.every((s, k) => s === order[i + len + k])) {
        fail(`EXPECTED_SCRIPT_ORDER repeats ${first.join(' ')} at ${i} and ${i + len}`);
      }
    }
  }
}

export function rewriteSettingsText(text, { hooksDir = HERE } = {}) {
  const originalBefore = parseJson(text, 'settings input');
  const originalEntries = hookEntries(originalBefore, hooksDir);
  assertDeclaredCeilings(originalEntries);
  assertNoDuplicateInChain(originalEntries);
  assertNoRepeatedRun();

  const missing = missingOwnedScripts(originalEntries);
  assertInventory(originalEntries, missing, '');

  let workingText = text;
  for (const event of ['PostToolUse', 'SessionStart', 'PostToolUseFailure', 'PermissionRequest']) {
    const forEvent = missing.filter((s) => (INSTALL_EVENT[s] || 'SessionStart') === event);
    if (forEvent.length > 0) workingText = installMissingEntries(workingText, forEvent, event, hooksDir);
  }
  const before = parseJson(workingText, 'settings input (post-install)');
  const entries = hookEntries(before, hooksDir);
  assertInventory(entries, [], 'post-install ');

  const ownedByObject = new Map();
  for (const entry of entries) ownedByObject.set(entry.hook, entry);
  const commandSlots = [];
  const walkCommands = (value) => {
    if (Array.isArray(value)) {
      for (const item of value) walkCommands(item);
    } else if (value && typeof value === 'object') {
      for (const key of Object.keys(value)) {
        if (key === 'command' && typeof value[key] === 'string') {
          commandSlots.push(ownedByObject.get(value) ?? null);
        } else {
          walkCommands(value[key]);
        }
      }
    }
  };
  walkCommands(before);

  let slotIndex = 0;
  let changed = 0;
  const output = workingText.replace(COMMAND_FIELD, (whole, key, separator, literal) => {
    if (slotIndex >= commandSlots.length) {
      fail('textual command field count exceeds the parsed command inventory');
    }
    const sourceValue = parseJson(literal, `command field ${slotIndex + 1}`);
    const entry = commandSlots[slotIndex];
    slotIndex += 1;
    if (!entry) {
      return whole;
    }
    if (sourceValue !== entry.hook.command) {
      fail(`text command order does not match ${entry.path}`);
    }
    const c = entry.classified;
    if (c.wired) return whole;
    changed += 1;
    const legacyWiredMatch = entry.hook.command.match(LEGACY_WIRED_RE);
    const newCommand = entry.hook.command.startsWith(`${LEGACY_LAUNCHER} `)
      ? wrapWithFallback(` ${entry.hook.command.slice(LEGACY_LAUNCHER.length + 1)}`)
      : legacyWiredMatch
        ? wrapWithFallback(legacyWiredMatch[1])
        : wiredCommand(c.scripts[0]);
    return `${key}${separator}${JSON.stringify(newCommand)}`;
  });

  if (slotIndex !== commandSlots.length) {
    fail(`command field count mismatch: parsed ${commandSlots.length} command field(s), visited ${slotIndex}`);
  }

  const after = parseJson(output, 'rewritten settings');

  assertPermissionsUnchanged(originalBefore, after);
  assertOnlyHookCommandsChanged(originalBefore, after, missing, hooksDir);

  return { output, changed };
}

function parseArgs(argv) {
  let check = false;
  let expand = false;
  const paths = [];
  for (const arg of argv) {
    if (arg === '--check') check = true;
    else if (arg === '--expand') expand = true;
    else if (arg.startsWith('-')) fail(`unknown option: ${arg}`);
    else paths.push(arg);
  }
  if (paths.length > 1) fail('only one settings path may be supplied');
  if (check && expand) fail('--check and --expand are exclusive');
  return { check, expand, settingsPath: paths[0] };
}

function defaultSettingsPath() {
  const projectDir = process.env.CLAUDE_PROJECT_DIR || resolve(HERE, '..', '..');
  return join(projectDir, '.claude', 'settings.json');
}

async function main() {
  try {
    const args = parseArgs(process.argv.slice(2));
    const settingsPath = resolve(args.settingsPath || defaultSettingsPath());
    const hooksDir = resolve(dirname(settingsPath), '..', 'scripts', 'hooks');
    if (args.expand) {
      process.stdout.write(readExpandedSettings(settingsPath));
      return;
    }
    await withSettingsLock(settingsPath, () => {
      const input = readFileSync(settingsPath, 'utf8');
      const { output, changed } = rewriteSettingsText(input, { hooksDir });

      if (args.check) {
        const action = changed === 0 ? 'already wired; no change needed' : `would rewrite ${changed} hook command(s)`;
        process.stdout.write(`wire-hook-bash: check passed for ${settingsPath} — ${action}; wrote nothing\n`);
        return;
      }

      if (changed === 0) {
        process.stdout.write(`wire-hook-bash: ${settingsPath} is already wired; no change made\n`);
        return;
      }

      const auditId = configAudit.pre(settingsPath, 'wire-hook-bash.mjs');
      writeFileSync(settingsPath, output, 'utf8');
      configAudit.post(auditId, settingsPath, 'write', 'wire-hook-bash.mjs');
      process.stdout.write(`wire-hook-bash: rewrote ${changed} hook command(s) in ${settingsPath}; permissions unchanged\n`);
    });
  } catch (error) {
    process.stderr.write(`wire-hook-bash: REFUSED — ${error.message}\n`);
    process.exitCode = 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main();
