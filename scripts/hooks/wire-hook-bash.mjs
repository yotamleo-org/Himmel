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

import { withSettingsLock } from '../lib/settings-lock.mjs';
import configAudit from '../lib/config-audit.cjs';

const HERE = dirname(fileURLToPath(import.meta.url));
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
  'block-docker-privesc.sh',
  'block-infra-destroy.sh',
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
  'remarks-hook.sh',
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

function hookEntries(settings) {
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
        const c = classifyCommand(hook && hook.command);
        if (c.kind === 'impostor') {
          fail(`${entryPath} invokes unrecognised hook script: ${c.script}`);
        }
        if (c.kind === 'malformed-ceiling') {
          fail(`${entryPath} carries --entry-timeout-s outside its one form: --chain --entry-timeout-s=<61..600> right before the members`);
        }
        if (c.kind === 'malformed-phase') {
          fail(`${entryPath} calls the phase wrapper outside its one form for an entry of the phase list`);
        }
        if (c.phase &&(c.phase.event !== event || c.phase.declared !== hook.timeout)) {
          fail(`${entryPath} wraps a phase entry under another event or time limit`);
        }
        if (c.kind === 'owned') {
          entries.push({ path: entryPath, hook, classified: c });
        }
      });
    });
  }
  return entries;
}

const RUN_NODE = '$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh';
const LEGACY_LAUNCHER = 'node "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js"';

function wrapWithFallback(argsSuffix) {
  const target = '$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js';
  return `if [ -f "${RUN_NODE}" ]; then command -p sh "${RUN_NODE}" "${target}"${argsSuffix}; else node "${target}"${argsSuffix}; fi`;
}

function launcherSuffixScripts(rest) {
  let m = rest.match(/^"\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)"$/);
  if (m) return { scripts: [m[1]], declaredS: null };
  m = rest.match(/^--chain (?:--lifecycle |--entry-timeout-s=([1-9][0-9]*) )?((?:"\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/[A-Za-z0-9._-]+\.sh" )*"\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/[A-Za-z0-9._-]+\.sh")$/);
  if (m) {
    const scripts = [...m[2].matchAll(/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)/g)].map((x) => x[1]);
    return { scripts, declaredS: m[1] === undefined ? null : Number(m[1]) };
  }
  return null;
}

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

const PHASE_DIR = join(HERE, '..', 'himmel', 'phase');
const FIRST_PHASE_RE = /^command -p sh -c 'exec bash -p "\$0" "\$@"' "\$CLAUDE_PROJECT_DIR\/scripts\/himmel\/phase-entry\.sh" (\w+) ([\w.-]+) ([1-9][0-9]*) '([\s\S]*)'$/;
const PHASE_WRAPPER = "command -p sh -c 'b=$(p=$CLAUDE_PROJECT_DIR; cd -P -- \"$p\" 2>/dev/null && p=$PWD; case $p in (\"\") p=/ ;; (//*) p=${p#/} ;; esac; case \"$HOME/\" in (\"$p\"/*) p=/ ;; esac; IFS=:; set -f; for d in $PATH /bin /usr/bin; do case $d in (/*) cd -P -- \"$d\" 2>/dev/null || continue ;; (*) continue ;; esac; d=$PWD; case $d in (//*) d=${d#/} ;; esac; case $d/ in (\"$p\"/*) continue ;; esac; [ -f \"$d/bash\" ] && [ -x \"$d/bash\" ] && { printf %s \"$d/bash\"; exit; }; done); [ -n \"$b\" ] || { echo \"himmel: found no bash outside the project, so the checks were not run\" >&2; exit 127; }; exec \"$b\" -p \"$0\" \"$@\"' \"$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh\"";
const PHASE_END = String.raw`; c=$?; case $c in 90) exit 0 ;; 2) ;; *) echo "himmel: the hook entry ended (code $c) without saying the checks ran, so this call is refused; restore it in your own terminal: git checkout -- scripts/himmel/phase-entry.sh" >&2 ;; esac; exit 2`;
const PHASE_FORMS = [
  { head: 'HIMMEL_ENTRY_VERDICT=1 ', end: PHASE_END, re: new RegExp(`^${PHASE_WRAPPER.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')} (\\w+) ([\\w.-]+) ([1-9][0-9]*) '([\\s\\S]*)'$`) },
  { head: '', end: ' || exit 2', re: FIRST_PHASE_RE },
];

function phaseLines(file) {
  try {
    return readFileSync(join(PHASE_DIR, file), 'utf8').split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
  } catch (error) {
    if (error.code === 'ENOENT') return [];
    throw error;
  }
}

const MISSING_WRAPPER = String.raw`[ -f "$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh" ] || { echo "himmel: scripts/himmel/phase-entry.sh is missing, so this call is refused; restore it in your own terminal: git checkout -- scripts/himmel/phase-entry.sh" >&2; exit 2; }; `;

export function readPhaseEntry(command) {
  if (typeof command !== 'string') return null;
  const refused = command.startsWith(MISSING_WRAPPER);
  const rest = refused ? command.slice(MISSING_WRAPPER.length) : command;
  let m = null;
  let refusing = false;
  for (const form of PHASE_FORMS) {
    const head = refused ? form.head : '';
    const end = refused ? form.end : '';
    if (!rest.startsWith(head) || !rest.endsWith(end)) continue;
    m = rest.slice(head.length, rest.length - end.length).match(form.re);
    refusing = refused;
    if (m) break;
  }
  if (!m) return null;
  const [, event, key, limit, body] = m;
  const before = event === 'PreToolUse' || event === 'PermissionRequest';
  if (refusing !== before) return null;
  const single = before && !phaseLines('chain').includes(`${event} ${key}`);
  if (single && !key.startsWith(`${event}.`)) return null;
  const name = single ? key.slice(event.length + 1) : key;
  const parts = body.split("'\\''");
  if (![...phaseLines('list'), ...phaseLines('chain')].includes(`${event} ${name}`) || parts.some((p) => p.includes("'"))) return null;
  const today = parts.join("'");
  const wired = today.match(WIRED_RE);
  const checks = phaseLines(`${key}.checks`).join();
  if (!wired || !checks || launcherSuffixScripts(wired[1].slice(1))?.scripts.join() !== checks) return null;
  const share = name === 'record-subagent-state' ? 1 : Math.max(1, Math.min(5, Math.floor(Number(limit) / 3)));
  return { event, name, limit: Number(limit), declared: single ? Number(limit) + share + 2 : Number(limit), today };
}

export function classifyCommand(command) {
  if (typeof command !== 'string') return { kind: 'foreign' };

  const phase = readPhaseEntry(command);
  if (phase) return { ...classifyCommand(phase.today), phase };
  if (command.includes('/scripts/himmel/phase-entry.sh')) return { kind: 'malformed-phase' };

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
  'remarks-hook.sh': 'startup|resume|compact',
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

function installMissingEntries(text, missing, event = 'SessionStart') {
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
      const c = classifyCommand(hook && hook.command);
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

function scrubHookCommands(settings) {
  const copy = parseJson(JSON.stringify(settings), 'settings clone');
  for (const { hook } of hookEntries(copy)) hook.command = COMMAND_SENTINEL;
  return copy;
}

function pruneInsertedEntries(settings, insertedScripts) {
  const copy = parseJson(JSON.stringify(settings), 'settings clone (prune)');
  const toPrune = new Set(insertedScripts);
  for (const event of Object.keys(copy.hooks || {})) {
    if (!OWNED_EVENTS.has(event)) continue;
    copy.hooks[event] = copy.hooks[event].filter((group) => {
      if (!Array.isArray(group.hooks)) return true;
      const had = group.hooks.length;
      group.hooks = group.hooks.filter((hook) => {
        const c = classifyCommand(hook && hook.command);
        return !(c.kind === 'owned' && c.scripts.length === 1 && toPrune.has(c.scripts[0]));
      });
      return !(had > 0 && group.hooks.length === 0);
    });
  }
  return copy;
}

export function assertOnlyHookCommandsChanged(before, after, insertedScripts = []) {
  const comparableAfter = insertedScripts.length > 0 ? pruneInsertedEntries(after, insertedScripts) : after;
  const scrubbedBefore = scrubHookCommands(before);
  const scrubbedAfter = scrubHookCommands(comparableAfter);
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

export function rewriteSettingsText(text) {
  const originalBefore = parseJson(text, 'settings input');
  const originalEntries = hookEntries(originalBefore);
  assertDeclaredCeilings(originalEntries);
  assertNoDuplicateInChain(originalEntries);
  assertNoRepeatedRun();

  const missing = missingOwnedScripts(originalEntries);
  assertInventory(originalEntries, missing, '');

  let workingText = text;
  for (const event of ['PostToolUse', 'SessionStart', 'PostToolUseFailure', 'PermissionRequest']) {
    const forEvent = missing.filter((s) => (INSTALL_EVENT[s] || 'SessionStart') === event);
    if (forEvent.length > 0) workingText = installMissingEntries(workingText, forEvent, event);
  }
  const before = parseJson(workingText, 'settings input (post-install)');
  const entries = hookEntries(before);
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
  assertOnlyHookCommandsChanged(originalBefore, after, missing);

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
  if (paths.length > 1) fail('only one settings path may be supplied');
  return { check, settingsPath: paths[0] };
}

function defaultSettingsPath() {
  const projectDir = process.env.CLAUDE_PROJECT_DIR || resolve(HERE, '..', '..');
  return join(projectDir, '.claude', 'settings.json');
}

async function main() {
  try {
    const args = parseArgs(process.argv.slice(2));
    const settingsPath = resolve(args.settingsPath || defaultSettingsPath());
    await withSettingsLock(settingsPath, () => {
      const input = readFileSync(settingsPath, 'utf8');
      const { output, changed } = rewriteSettingsText(input);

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
