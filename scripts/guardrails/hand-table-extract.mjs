#!/usr/bin/env node
// Reads the six hand-kept hook wiring tables into groups, one per table entry, members in chain order.
// guards.json `groups` and each guard's `group`/`order` were derived from this; test-effective-equals-hand.sh compares them.
// Deleted in A2's cutover PR with the hand tables (scripts/release/deletion-schedule.json).
import { readFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { unwrap } from '../himmel/go-phase.mjs';
import { readPhaseEntry } from '../hooks/wire-hook-bash.mjs';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');

export const TABLES = [
  { id: 'claude', harness: 'claude', file: '.claude/settings.json' },
  { id: 'codex', harness: 'codex', file: '.codex/hooks.json' },
  { id: 'antigravity', harness: 'antigravity', file: '.agents/hooks.json' },
  { id: 'himmel-ops', harness: 'claude', file: 'marketplace/plugins/himmel-ops/hooks/hooks.json' },
  { id: 'himmel-guard', harness: 'claude', file: 'marketplace/plugins/himmel-guard/hooks/hooks.json' },
  { id: 'v1-adopter', harness: 'claude', file: 'scripts/lib/wire-pretooluse-hooks.sh' },
];

function words(command) {
  const out = [];
  let cur = '';
  let quote = null;
  let started = false;
  for (let i = 0; i < command.length; i += 1) {
    const c = command[i];
    if (quote === "'") {
      if (c === "'") quote = null; else cur += c;
    } else if (quote === '"') {
      if (c === '"') quote = null;
      else if (c === '\\' && i + 1 < command.length) cur += command[++i];
      else cur += c;
    } else if (c === "'" || c === '"') {
      quote = c; started = true;
    } else if (c === '\\' && i + 1 < command.length) {
      cur += command[++i]; started = true;
    } else if (c === ';' || /\s/.test(c)) {
      if (started) out.push(cur);
      if (c === ';') out.push(';');
      cur = ''; started = false;
    } else {
      cur += c; started = true;
    }
  }
  if (started) out.push(cur);
  return out;
}

function eachForm(words, options) {
  const members = [];
  const memberOptions = [[]];
  for (let i = 0; i < words.length; i += 1) {
    if (words[i].startsWith('--')) {
      memberOptions.at(-1).push(words[i]);
      if (words[i] === '--fail-closed-when') memberOptions.at(-1).push(words[++i]);
    } else {
      members.push(basename(words[i]));
      memberOptions.push([]);
    }
  }
  return { options, members, memberOptions: memberOptions.slice(0, -1) };
}

function engineForm(ws) {
  const at = ws.findIndex((w) => w.endsWith('/run-hook-with-bash.js'));
  if (at < 0) return null;
  const options = [];
  let i = at + 1;
  while (i < ws.length && ws[i].startsWith('--')) {
    options.push(ws[i]);
    if (ws[i] === '--fail-closed-when') options.push(ws[++i]);
    i += 1;
  }
  const rest = [];
  while (i < ws.length && ws[i] !== ';') rest.push(ws[i++]);
  if (options.includes('--each')) return eachForm([...options.splice(options.indexOf('--each') + 1), ...rest], options);
  if (rest.length === 0) return null;
  if (options.includes('--chain') || rest.length === 1) return { options, members: rest.map((w) => basename(w)) };
  return { options, members: [basename(rest[0])], args: rest.slice(1) };
}

function scopeSkip(ws) {
  const at = ws.findIndex((w) => w.endsWith('/himmel-scope.sh'));
  if (at < 0 || ws[at + 1] !== 'skip') return null;
  const cond = [];
  for (let i = at + 2; i < ws.length && ws[i] !== ';'; i += 1) cond.push(ws[i]);
  return cond.join(' ');
}

const DIRECT = [
  [/\/scripts\/trust\/shadow-ledger\.mjs" (\w+)$/, (m) => `shadow-ledger-${m[1]}`],
  [/stop-queue\.mjs" enqueue --key [\w-]+ -- bun "[^"]*\/session-run-hook\.ts" ([\w-]+)$/, (m) => `session-run-${m[1]}`],
  [/^bun "[^"]*\/scripts\/observability\/session-run-hook\.ts" ([\w-]+)$/, (m) => `session-run-${m[1]}`],
  [/^command -v graphify >\/dev\/null 2>&1 && exec graphify hook-guard (\w+); exit 0$/, (m) => `graphify-hook-guard-${m[1]}`],
];

function claudeEntry(command) {
  const ws = words(command);
  const engine = engineForm(ws);
  if (engine) {
    const skip = scopeSkip(ws);
    return skip === null ? engine : { ...engine, scopeSkip: skip };
  }
  const translate = ws.findIndex((w) => w.endsWith('/translate-tool-call.sh'));
  if (translate >= 0) {
    const rest = ws.slice(translate + 1);
    const g = { options: rest.filter((w) => w.startsWith('--')), members: rest.filter((w) => !w.startsWith('--')).map((w) => basename(w)) };
    const dedupe = command.match(/^if grep -qs '([^']+)' "\$CLAUDE_PROJECT_DIR\/\.claude\/settings\.json"; then exit 0; fi;/);
    return dedupe ? { ...g, dedupeOn: dedupe[1] } : g;
  }
  for (const [re, name] of DIRECT) {
    const m = command.match(re);
    if (m) return { command, members: [name(m)] };
  }
  throw new Error(`hand-table-extract: unknown command shape: ${command.slice(0, 160)}`);
}

function codexEntry(command) {
  const ws = words(command);
  const at = ws.indexOf('run-hook.sh');
  if (at < 0) throw new Error(`hand-table-extract: unknown codex command: ${command.slice(0, 160)}`);
  const options = [];
  let i = at + 1;
  while (i < ws.length && ws[i].startsWith('--')) options.push(ws[i++]);
  if (i !== ws.length - 1) throw new Error(`hand-table-extract: codex entry has ${ws.length - i} member words`);
  return { options, members: ws[i].split('+') };
}

function antigravityEntry(command) {
  const m = command.match(/\/scripts\/hooks\/(antigravity-hook-adapter\.sh)" (--event \w+)'$/);
  if (!m) throw new Error(`hand-table-extract: unknown antigravity command: ${command.slice(0, 160)}`);
  return { options: m[2].split(' '), members: [m[1]] };
}

function settingsGroups(table, hooks, parse) {
  const groups = [];
  for (const [event, entries] of Object.entries(hooks)) {
    let n = 0;
    for (const entry of entries) {
      for (const hook of entry.hooks ?? [entry]) {
        if (hook.type !== 'command') throw new Error(`hand-table-extract: ${table.id} ${event}: hook type ${hook.type}`);
        groups.push({
          id: `${table.id}:${event}:${n}`,
          table: table.id,
          harness: table.harness,
          event,
          matcher: entry.hooks ? (entry.matcher ?? null) : null,
          timeoutS: hook.timeout ?? null,
          ...parse(hook.command),
        });
        n += 1;
      }
    }
  }
  return groups;
}

function v1Groups(table, text) {
  const set = text.match(/^WIRE_HOOK_SET_JSON='(\[[\s\S]*?\])'$/m);
  const gate = text.match(/^WIRE_MERGE_GATE_NAME=([\w-]+)$/m);
  if (!set || !gate) throw new Error('hand-table-extract: WIRE_HOOK_SET_JSON or WIRE_MERGE_GATE_NAME not found');
  if (!/if \$e\.name == \$gate then \{ timeout: 120 \}/.test(text)) throw new Error('hand-table-extract: v1 gate timeout rule changed');
  return JSON.parse(set[1]).map((e, n) => ({
    id: `${table.id}:PreToolUse:${n}`,
    table: table.id,
    harness: table.harness,
    event: 'PreToolUse',
    matcher: e.matcher,
    timeoutS: e.name === gate[1] ? 120 : null,
    options: [],
    members: [basename(e.script)],
  }));
}

const DROPPED = new RegExp(readFileSync(join(ROOT, 'scripts/handover/chief-kit/platform-dropped.re'), 'utf8')
  .split('\n').find((l) => l && !l.startsWith('#')).replace('(?-i:', '(?:'), 'i');

function supported(groups) {
  return groups.flatMap((g) => {
    if (!g.matcher) return [g];
    const matcher = g.matcher.split('|').filter((tool) => !DROPPED.test(tool)).join('|');
    return matcher ? [{ ...g, matcher }] : [];
  });
}

function checkPhaseEntries(hooks) {
  for (const [event, entries] of Object.entries(hooks)) {
    for (const { command } of entries.flatMap((entry) => entry.hooks ?? [entry])) {
      if (!command?.includes('/scripts/himmel/phase-entry.sh')) continue;
      if (readPhaseEntry(command)?.event !== event) throw new Error(`hand-table-extract: ${event}: a phase entry the wirer calls malformed: ${command.slice(-160)}`);
    }
  }
}

export function extract(root = ROOT) {
  const out = [];
  for (const table of TABLES) {
    const text = readFileSync(join(root, table.file), 'utf8');
    if (table.id === 'v1-adopter') {
      out.push(...v1Groups(table, text));
    } else if (table.id === 'antigravity') {
      out.push(...settingsGroups(table, JSON.parse(text)['himmel-antigravity-backstop'], antigravityEntry));
    } else {
      if (table.id === 'claude') checkPhaseEntries(JSON.parse(text).hooks);
      const hooks = JSON.parse(table.id === 'claude' ? unwrap(text) : text).hooks;
      out.push(...settingsGroups(table, hooks, table.id === 'codex' ? codexEntry : claudeEntry));
    }
  }
  return supported(out);
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  process.stdout.write(`${JSON.stringify(extract(), null, 2)}\n`);
}
