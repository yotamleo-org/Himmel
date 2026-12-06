#!/usr/bin/env node
// wire-session-telemetry-hooks.mjs — install/remove the
// session-telemetry writer's four hook entries in
// `.claude/settings.json` -- plus a fifth, the queue lock's
// self-heartbeat.
//
// WHY THIS EXISTS
// session-run-hook.ts shipped with its wiring documented in README.md's
// "Wiring the writer" section as four JSON blocks to paste by hand. The
// trust ledger shipped the same way first and paid for it:
// three chain workers measured zero rows because nothing ever pasted the
// blocks in. A capability that ships behind a manual paste is a capability
// that does not ship. This makes the wiring reviewable in a PR, versioned,
// idempotent, and reversible — modeled directly on
// scripts/trust/wire-trust-hooks.mjs.
//
// WHY A SCRIPT IS ALLOWED TO WRITE A DENY-LISTED FILE
// `Edit(**/.claude/settings.json)` is deny-listed so nothing edits it ad hoc.
// A reviewed script with a narrow, asserted mutation is the sanctioned path;
// an agent's free-form Edit is not. That distinction only holds while the
// assertions below hold, so they are unconditional.
//
// WHY A FIFTH ENTRY
// scripts/handover/queue-lock.sh's `self-heartbeat` verb keeps a long worker's
// queue lock alive (and records its transcript as a liveness marker) from a
// PostToolUse hook, so a worker that acquires at step 0 and releases at wrap no
// longer goes silently STALE after one TTL. It rides this sanctioned writer
// rather than a new one: same shared settings lock, same reviewable
// assertions, same install/--off/--check reversibility. It is the one entry
// whose command is NOT the bun session-run-hook.ts writer, so each spec may
// carry its own `runner` and `script` (defaults: bun + session-run-hook.ts);
// writer recognition and the install-time "script exists" precondition are
// per-script. Its matcher is null (no matcher key) so it fires after EVERY
// tool call -- the throttle lives in queue-lock.sh, not here.
//
// COEXISTENCE WITH OTHER SANCTIONED WRITERS
// wire-hook-bash.mjs owns PreToolUse/PostToolUse/
// SessionStart, but only commands matching its own `scripts/hooks/*.sh`
// routing pattern — a `bun .../session-run-hook.ts` command (and the
// queue-lock.sh one, whose script is not under scripts/hooks/ either) never
// matches that pattern, so there is no ownership
// collision and both stay invisible to wire-hook-bash's owned-inventory count
// and the two writers never
// disagree about it. wire-trust-hooks.mjs owns its own `shadow-ledger.mjs`
// commands the same way. All three hold the SAME shared lock
// (scripts/lib/settings-lock.mjs) across their read -> transform -> write,
// so they serialise rather than race.
//
// The PostToolUse "Agent" matcher group already carries
// auto-arm-on-subagent-cap.sh's hook (wired by wire-hook-bash). This script
// APPENDS its own hook into that existing group rather than creating a
// second "Agent" group — ownership below is tracked per HOOK OBJECT, not
// per group (the wire-hook-bash model), specifically so two independent
// writers can share one matcher group without either refusing the other's
// hook or disturbing it.
//
// USAGE
//   node wire-session-telemetry-hooks.mjs            # install (idempotent)
//   node wire-session-telemetry-hooks.mjs --off      # remove (idempotent)
//   node wire-session-telemetry-hooks.mjs --check    # report, write nothing
//   node wire-session-telemetry-hooks.mjs [--...] <settings-path>

import {
  existsSync, readFileSync, renameSync, unlinkSync, writeFileSync,
} from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from '../lib/is-main.mjs';

import { acquireLock } from '../lib/settings-lock.mjs';
import configAudit from '../lib/config-audit.cjs';

const HERE = dirname(fileURLToPath(import.meta.url));

const TIMEOUT = 10;

const DEFAULT_RUNNER = 'bun';
const DEFAULT_SCRIPT = 'scripts/observability/session-run-hook.ts';

export const ENTRIES = [
  { event: 'SessionStart', matcher: null, verb: 'session-start' },
  {
    event: 'SessionEnd',
    matcher: null,
    verb: 'session-end',
    alsoCanonical: [
      'node "$CLAUDE_PROJECT_DIR/scripts/hooks/stop-queue.mjs" enqueue --key session-run-end -- bun "$CLAUDE_PROJECT_DIR/scripts/observability/session-run-hook.ts" session-end',
    ],
  },
  { event: 'PreToolUse', matcher: 'Agent', verb: 'subagent-start' },
  { event: 'PostToolUse', matcher: 'Agent', verb: 'subagent-end' },
  {
    event: 'PostToolUse', matcher: null, verb: 'self-heartbeat', routed: true, script: 'scripts/handover/queue-lock.sh',
  },
];

const runnerOf = (spec) => spec.runner ?? DEFAULT_RUNNER;
const scriptOf = (spec) => spec.script ?? DEFAULT_SCRIPT;

const RUN_NODE = '$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh';
const BASH_LAUNCHER = '$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js';

function commandFor(spec) {
  const script = `"$CLAUDE_PROJECT_DIR/${scriptOf(spec)}" ${spec.verb}`;
  if (!spec.routed) return `${runnerOf(spec)} ${script}`;
  const args = `"${BASH_LAUNCHER}" ${script}`;
  return `if [ -f "${RUN_NODE}" ]; then command -p sh "${RUN_NODE}" ${args}; else node ${args}; fi`;
}

function hookFor(spec) {
  return { type: 'command', command: commandFor(spec), timeout: TIMEOUT };
}

const isWriterCommand = (cmd, spec) => typeof cmd === 'string' && cmd.includes(`/${scriptOf(spec)}`);

function isOurs(hook, spec) {
  if (!hook || !isWriterCommand(hook.command, spec)) return false;
  return hook.command.trim().split(/\s+/).map((token) => token.replace(/;$/, '')).includes(spec.verb);
}

function matchesCanonical(hook, spec) {
  const shapes = [hookFor(spec), ...(spec.alsoCanonical ?? []).map((command) => ({ type: 'command', command, timeout: TIMEOUT }))];
  return shapes.some((shape) => JSON.stringify(hook) === JSON.stringify(shape));
}

function matcherMatches(group, spec) {
  const groupMatcher = group && Object.prototype.hasOwnProperty.call(group, 'matcher')
    ? group.matcher
    : null;
  return groupMatcher === spec.matcher;
}

function fail(message) {
  throw new Error(message);
}

function parseJson(text, label) {
  try {
    return JSON.parse(text);
  } catch (e) {
    fail(`${label} is not valid JSON: ${e.message}`);
  }
}

function assertHooksContainer(settings) {
  if (settings === null || typeof settings !== 'object' || Array.isArray(settings)) {
    fail('settings root is not a JSON object — refusing to overwrite an unrecognised shape');
  }
  const h = settings.hooks;
  if (h === undefined) return;
  if (h === null || typeof h !== 'object' || Array.isArray(h)) {
    fail('hooks is not an object — refusing to overwrite an unrecognised shape');
  }
}

function assertEventShape(settings, event) {
  const list = settings.hooks?.[event];
  if (list !== undefined && !Array.isArray(list)) {
    fail(`hooks.${event} is not an array — refusing to overwrite an unrecognised shape`);
  }
}

function assertGroupShape(settings, event) {
  const list = settings.hooks?.[event];
  if (!Array.isArray(list)) return;
  list.forEach((group, i) => {
    if (!group || !Array.isArray(group.hooks)) {
      fail(`hooks.${event}[${i}].hooks must be an array — refusing to overwrite an unrecognised shape`);
    }
  });
}

function assertPermissionsUnchanged(before, after) {
  const a = JSON.stringify(before?.permissions ?? null);
  const b = JSON.stringify(after?.permissions ?? null);
  if (a !== b) fail('permissions changed — refusing to write');
}

function assertOnlyHooksChanged(before, after) {
  const strip = (o) => {
    const copy = { ...o };
    delete copy.hooks;
    return JSON.stringify(copy);
  };
  if (strip(before) !== strip(after)) fail('a non-hook section changed — refusing to write');
}

function findOurs(settings, spec) {
  const list = settings.hooks?.[spec.event];
  if (!Array.isArray(list)) return [];
  const found = [];
  list.forEach((group, groupIndex) => {
    if (!matcherMatches(group, spec)) return;
    const hooks = Array.isArray(group.hooks) ? group.hooks : [];
    hooks.forEach((hook, hookIndex) => {
      if (isOurs(hook, spec)) found.push({ groupIndex, hookIndex });
    });
  });
  return found;
}

export function install(settings) {
  assertHooksContainer(settings);
  for (const spec of ENTRIES) assertEventShape(settings, spec.event);
  for (const spec of ENTRIES) assertGroupShape(settings, spec.event);
  const next = structuredClone(settings);
  next.hooks = next.hooks ? { ...next.hooks } : {};
  let changed = 0;

  for (const spec of ENTRIES) {
    const matches = findOurs(next, spec);
    const list = Array.isArray(next.hooks[spec.event]) ? [...next.hooks[spec.event]] : [];
    next.hooks[spec.event] = list;

    if (matches.length === 0) {
      const targetGroupIndex = spec.matcher !== null
        ? list.findIndex((g) => matcherMatches(g, spec))
        : -1;
      if (targetGroupIndex === -1) {
        const group = spec.matcher === null ? { hooks: [hookFor(spec)] } : { matcher: spec.matcher, hooks: [hookFor(spec)] };
        list.push(group);
      } else {
        const group = { ...list[targetGroupIndex] };
        group.hooks = [...group.hooks, hookFor(spec)];
        list[targetGroupIndex] = group;
      }
      changed += 1;
      continue;
    }

    const [first, ...extras] = matches;
    const firstGroup = { ...list[first.groupIndex] };
    const firstHooks = [...firstGroup.hooks];
    if (!matchesCanonical(firstHooks[first.hookIndex], spec)) {
      firstHooks[first.hookIndex] = hookFor(spec);
      changed += 1;
    }
    firstGroup.hooks = firstHooks;
    list[first.groupIndex] = firstGroup;

    const sameGroupExtraIdx = extras
      .filter((e) => e.groupIndex === first.groupIndex)
      .map((e) => e.hookIndex);
    if (sameGroupExtraIdx.length > 0) {
      const kept = list[first.groupIndex].hooks.filter(
        (_, i) => i === first.hookIndex || !sameGroupExtraIdx.includes(i),
      );
      list[first.groupIndex] = { ...list[first.groupIndex], hooks: kept };
      changed += sameGroupExtraIdx.length;
    }

    const extrasByGroup = new Map();
    for (const e of extras) {
      if (e.groupIndex === first.groupIndex) continue;
      if (!extrasByGroup.has(e.groupIndex)) extrasByGroup.set(e.groupIndex, []);
      extrasByGroup.get(e.groupIndex).push(e.hookIndex);
    }
    for (const [groupIndex, hookIndices] of extrasByGroup) {
      const g = list[groupIndex];
      const kept = g.hooks.filter((_, i) => !hookIndices.includes(i));
      changed += hookIndices.length;
      list[groupIndex] = kept.length === 0 ? null : { ...g, hooks: kept };
    }
    next.hooks[spec.event] = list.filter((g) => g !== null);
  }

  return { settings: next, changed };
}

export function remove(settings) {
  assertHooksContainer(settings);
  for (const spec of ENTRIES) assertEventShape(settings, spec.event);
  for (const spec of ENTRIES) assertGroupShape(settings, spec.event);
  const next = structuredClone(settings);
  if (!next.hooks) return { settings: next, changed: 0 };
  next.hooks = { ...next.hooks };
  let removed = 0;

  for (const spec of ENTRIES) {
    const list = next.hooks[spec.event];
    if (!Array.isArray(list)) continue;
    const nextList = [];
    let removedFromEvent = 0;
    for (const group of list) {
      if (!matcherMatches(group, spec)) {
        nextList.push(group);
        continue;
      }
      const hooks = Array.isArray(group.hooks) ? group.hooks : [];
      const removedHere = hooks.filter((h) => isOurs(h, spec)).length;
      if (removedHere === 0) {
        nextList.push(group);
        continue;
      }
      removedFromEvent += removedHere;
      removed += removedHere;
      const kept = hooks.filter((h) => !isOurs(h, spec));
      if (kept.length > 0) {
        nextList.push({ ...group, hooks: kept });
      }
    }
    if (removedFromEvent > 0 && nextList.length === 0) {
      delete next.hooks[spec.event];
    } else {
      next.hooks[spec.event] = nextList;
    }
  }

  if (removed > 0 && Object.keys(next.hooks).length === 0) delete next.hooks;
  return { settings: next, changed: removed };
}

export function statusOf(settings) {
  let duplicates = 0;
  const present = ENTRIES.filter((spec) => {
    const matches = findOurs(settings, spec);
    if (matches.length > 1) duplicates += matches.length - 1;
    return matches.some((m) => {
      const group = settings.hooks[spec.event][m.groupIndex];
      return matchesCanonical(group.hooks[m.hookIndex], spec);
    });
  });
  return { wired: present.length, total: ENTRIES.length, duplicates };
}

const serialize = (obj) => `${JSON.stringify(obj, null, 2)}\n`;

function parseArgs(argv) {
  let off = false;
  let check = false;
  const paths = [];
  for (const arg of argv) {
    if (arg === '--off') off = true;
    else if (arg === '--check') check = true;
    else if (arg.startsWith('-')) fail(`unknown option: ${arg}`);
    else paths.push(arg);
  }
  if (paths.length > 1) fail('only one settings path may be supplied');
  return { off, check, settingsPath: paths[0] };
}

function defaultSettingsPath() {
  const fromEnv = process.env.CLAUDE_PROJECT_DIR;
  if (fromEnv) return join(fromEnv, '.claude', 'settings.json');
  const own = resolve(HERE, '..', '..');
  const cwdProject = resolve(process.cwd());
  if (cwdProject !== own && existsSync(join(cwdProject, '.claude'))) {
    fail(
      `ambiguous target: you are in ${cwdProject}, which has its own .claude/, but this `
      + `script lives in ${own}. Refusing to guess which one you meant — pass the settings `
      + 'path explicitly, or set CLAUDE_PROJECT_DIR.',
    );
  }
  return join(own, '.claude', 'settings.json');
}

const distinctScripts = () => [...new Set(ENTRIES.map(scriptOf))];
const scriptPathFor = (settingsPath, script) => join(dirname(dirname(settingsPath)), ...script.split('/'));
const missingScripts = (settingsPath) => distinctScripts()
  .map((script) => scriptPathFor(settingsPath, script))
  .filter((path) => !existsSync(path));

function assertWriterPresent(settingsPath) {
  const missing = missingScripts(settingsPath);
  if (missing.length > 0) {
    fail(
      `no writer at ${missing[0]} — these hooks would resolve to a file this project `
      + 'does not have, and would record nothing while reporting as wired. '
      + `Run this from a checkout with ${distinctScripts().join(' and ')}, `
      + 'or pass that checkout\'s settings path.',
    );
  }
}

export function writeAtomic(settingsPath, expectedBytes, output) {
  const current = readFileSync(settingsPath, 'utf8');
  if (current !== expectedBytes) {
    fail(`${settingsPath} changed while this ran — refusing to overwrite another writer`);
  }
  const tmp = `${settingsPath}.wire-session-telemetry.${process.pid}.tmp`;
  const auditId = configAudit.pre(settingsPath, 'wire-session-telemetry-hooks.mjs');
  try {
    writeFileSync(tmp, output, 'utf8');
    renameSync(tmp, settingsPath);
  } catch (e) {
    try { unlinkSync(tmp); } catch { }
    throw e;
  }
  configAudit.post(auditId, settingsPath, 'write', 'wire-session-telemetry-hooks.mjs');
}

async function main() {
  let releaseLock;
  try {
    const args = parseArgs(process.argv.slice(2));
    const settingsPath = resolve(args.settingsPath || defaultSettingsPath());
    releaseLock = await acquireLock(settingsPath);
    const input = readFileSync(settingsPath, 'utf8');
    const before = parseJson(input, settingsPath);

    if (!args.off && !args.check) {
      assertWriterPresent(settingsPath);
    }

    if (!args.check && serialize(before) !== input) {
      const crlf = input.includes('\r\n');
      fail(
        `${settingsPath} is formatted differently from how this script serializes JSON `
        + `(${crlf ? 'CRLF line endings; this script writes LF' : '2-space indent, trailing newline'}), `
        + 'so writing it would reformat the whole file and `--off` could not restore it '
        + 'byte-for-byte. Refusing: the reversibility guarantee is the point. '
        + (crlf
          ? 'Convert it to LF line endings first, or wire by hand.'
          : 'Reformat the file to 2-space indent first, or wire by hand.'),
      );
    }

    const status = statusOf(before);
    const { wired, total } = status;
    const { settings: after, changed } = args.off ? remove(before) : install(before);

    assertPermissionsUnchanged(before, after);
    assertOnlyHooksChanged(before, after);

    const verb = args.off ? 'removed' : 'added';
    if (args.check) {
      const dupes = status.duplicates;
      process.stdout.write(
        `wire-session-telemetry-hooks: ${wired}/${total} entries wired in ${settingsPath}; `
        + `would have ${verb} ${changed}; wrote nothing\n`
        + (dupes > 0
          ? `  ⚠ ${dupes} DUPLICATE owned entr${dupes === 1 ? 'y' : 'ies'} — each records the same `
            + 'event twice. Run `install` to converge.\n'
          : '')
        + (!args.off && missingScripts(settingsPath).length > 0
          ? `  ⚠ no writer at ${missingScripts(settingsPath)[0]} — install would REFUSE here; `
            + 'these hooks would record nothing while reporting as wired.\n'
          : ''),
      );
      return;
    }
    if (changed === 0) {
      process.stdout.write(
        `wire-session-telemetry-hooks: ${settingsPath} already ${args.off ? 'unwired' : 'wired'} `
        + `(${wired}/${total}); no change made\n`,
      );
      return;
    }

    writeAtomic(settingsPath, input, serialize(after));
    process.stdout.write(
      `wire-session-telemetry-hooks: ${verb} ${changed} entr${changed === 1 ? 'y' : 'ies'} in ${settingsPath}; `
      + 'permissions unchanged.\n',
    );
    if (!args.off) {
      process.stdout.write(
        '  Hooks take effect on the next matching event — no restart needed. The ledger fills\n'
        + '  at ~/.himmel/session-runs.jsonl (override: HIMMEL_SESSION_RUNS_LEDGER); check for\n'
        + '  non-zero rows after your next session/subagent activity.\n',
      );
    }
  } catch (error) {
    process.stderr.write(`wire-session-telemetry-hooks: REFUSED — ${error.message}\n`);
    process.exitCode = 1;
  } finally {
    if (releaseLock) releaseLock();
  }
}

if (isMain(import.meta.url)) main();
