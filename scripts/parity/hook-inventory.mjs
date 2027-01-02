#!/usr/bin/env node
// Reads which hooks each harness really runs and compares them with the public hook list and, where it exists, the private mapping.
// Usage: node hook-inventory.mjs [--root <dir>] [--mapping <file>] [--show-open]; exit 0 agree, 1 differ, 2 usage or unreadable input.

import { createHash } from 'node:crypto';
import { existsSync, readFileSync, readdirSync, realpathSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

import { expandHooks, listBeside } from '../codex/hook-chains.mjs';
import { EXPECTED_SCRIPT_ORDER } from '../hooks/wire-hook-bash.mjs';
import { EXPECTED_HOOKS } from '../hooks/wire-plugin-hook-bash.mjs';

const REPO = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
const INVENTORY = 'scripts/parity/fixtures/hook-inventory.tsv';
const SETTINGS = '.claude/settings.json';
const OPS_HOOKS = 'marketplace/plugins/himmel-ops/hooks/hooks.json';
const KEY_COLUMNS = ['name', 'event', 'matcher'];
const TOOL_EVENTS = new Set(['PreToolUse', 'PostToolUse', 'PostToolUseFailure', 'PermissionRequest', 'PermissionDenied']);
const REFUSING_EVENTS = new Set(['PreToolUse', 'PermissionRequest', 'UserPromptSubmit', 'Stop', 'SubagentStop']);
const LAUNCHERS = new Set(['session-entry.mjs', 'run-node.sh', 'run-hook-with-bash.js', 'himmel-scope.sh', 'translate-tool-call.sh', 'stop-queue.mjs', 'phase-entry.sh', 'ask-program.sh']);
const ADAPTER_PARTS = new Set(['antigravity-hook-adapter', 'run-node', 'hook-jq', 'himmel-scope', 'workflow-guards']);
const MODE = /^(open|closed|closed-when:[A-Za-z_][A-Za-z0-9_]*=\S+)$/;
const SWALLOWED = /(?:;|\|\|)\s*(?:exit 0|true|:|(?:echo|printf)\b(?:"[^"]*"|'[^']*'|>&\d|[^"'|&;])*)\s*;?\s*$/;
const NAME = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const TICKET = '[A-Z][A-Z0-9]*-[0-9]+';
const STATUS = {
  wired: /^wired$/,
  compensated: new RegExp(`^compensated: ${TICKET} \\S+$`),
  exempt: /^exempt: [A-Za-z0-9][A-Za-z0-9._-]*$/,
  'proposed-exempt': /^proposed-exempt: \S.*$/,
  missing: new RegExp(`^missing: (${TICKET}|none)$`),
};

const fail = (message) => { throw new Error(message); };
const keyOf = (row) => KEY_COLUMNS.map((column) => row[column]).join('\t');
const strictness = (mode) => (mode === 'closed' ? 2 : mode === 'open' ? 0 : 1);
const matches = (matcher, tool) => matcher === '*' || new RegExp(`^(?:${matcher})$`).test(tool);

function readJson(path) {
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch (error) {
    throw new Error(`cannot read ${path}: ${error.message}`);
  }
}

function* hookEntries(hooks) {
  for (const [event, groups] of Object.entries(hooks ?? {})) {
    for (const group of groups) {
      for (const hook of group.hooks ?? []) {
        yield { event, matcher: group.matcher || '*', command: String(hook.command ?? ''), hook };
      }
    }
  }
}

function claudeNames(command) {
  const files = [...command.matchAll(/\/([A-Za-z0-9_.-]+\.(?:sh|js|mjs|cjs|ts|py))(?=["'\s;)]|$)/g)].map((m) => m[1]);
  const names = [...new Set(files.filter((file) => !LAUNCHERS.has(file)).map((file) => file.replace(/\.[a-z]+$/, '')))];
  if (names.length === 0) {
    const program = command.match(/\bexec ([A-Za-z0-9._ -]+)/);
    if (program) names.push(program[1].trim().replace(/ +/g, '-'));
  }
  if (names.length === 0 || (names.length > 1 && !/ --chain |\/session-entry\.mjs" /.test(command))) {
    fail(`cannot tell which hook this command runs: ${command.slice(0, 200)}`);
  }
  return names;
}

function textHookName(hook) {
  return `${hook.type}-hook-${createHash('sha1').update(String(hook.prompt ?? hook.url ?? JSON.stringify(hook))).digest('hex').slice(0, 8)}`;
}

function ownWords(command, name) {
  const [, each] = command.split(' --each ');
  return each === undefined ? command : each.split(/(?<=\.sh") /).find((words) => words.includes(`/${name}.sh"`)) ?? command;
}

function claudeMode(event, command, name, hook) {
  if (!REFUSING_EVENTS.has(event) || SWALLOWED.test(command)) return 'open';
  const condition = ownWords(command, name).match(/--fail-closed-when "([^"]+)"/);
  if (condition) return `closed-when:${condition[1]}`;
  if (command.includes(' --each ')) return 'open';
  if (hook.onFailure === 'block') return 'closed';
  return command.includes(' --chain ') && !command.includes(' --lifecycle ') ? 'closed' : 'open';
}

export function claudeHooks(root) {
  const plugins = join(root, 'marketplace', 'plugins');
  const sources = [SETTINGS];
  for (const plugin of existsSync(plugins) ? readdirSync(plugins).sort() : []) {
    const file = `marketplace/plugins/${plugin}/hooks/hooks.json`;
    if (existsSync(join(root, file))) sources.push(file);
  }
  const rows = new Map();
  const seen = new Set();
  for (const source of sources) {
    for (const { event, matcher, command, hook } of hookEntries(readJson(join(root, source)).hooks)) {
      for (const name of (hook.type ?? 'command') === 'command' ? claudeNames(command) : [textHookName(hook)]) {
        const row = { name, event, matcher, fail: claudeMode(event, command, name, hook) };
        const known = rows.get(keyOf(row));
        if (!known || strictness(row.fail) > strictness(known.fail)) rows.set(keyOf(row), row);
        seen.add(`${source}\t${event}\t${name}`);
        seen.add(`${source}\t${name}`);
      }
    }
  }
  return { rows, seen };
}

function overlooked(seen) {
  const stem = (script) => script.replace(/\.sh$/, '');
  return [
    ...EXPECTED_SCRIPT_ORDER.filter((script) => !seen.has(`${SETTINGS}\t${stem(script)}`)),
    ...EXPECTED_HOOKS.flatMap((row) => row.each?.map(({ script }) => ({ event: row.event, script })) ?? [row]).filter(({ event, script }) => !seen.has(`${OPS_HOOKS}\t${event}\t${stem(script)}`)).map(({ script }) => script),
  ];
}

function chainWiring(root, harness) {
  const wiring = [];
  const file = join(root, harness.hook_config);
  for (const { event, matcher, command } of hookEntries(expandHooks(readJson(file), listBeside(file)).hooks)) {
    const call = command.match(/run-hook\.sh((?: --[a-z-]+)*) ([A-Za-z0-9_.+-]+)\s*$/) ?? fail(`cannot tell which hooks a ${event} command in ${harness.hook_config} runs`);
    const refuses = REFUSING_EVENTS.has(event) && !call[1].includes('--lifecycle');
    for (const file of call[2].split('+')) {
      wiring.push({ name: file.replace(/\.sh$/, ''), event, covers: (tool) => matches(matcher, tool), tools: matcher.split('|'), fail: refuses ? 'closed' : 'open' });
    }
  }
  return wiring;
}

function adapterWiring(root, harness) {
  const text = readFileSync(join(root, harness.adapter), 'utf8').replace(/(^|[\s;])#.*$/gm, '$1').replace(/\\\n\s*/g, '');
  const stems = (part) => [...part.matchAll(/\b([a-z][a-z0-9-]*)\.sh\b/g)].map((m) => m[1]).filter((name) => !ADAPTER_PARTS.has(name));
  if (/^run_mcp_gate\(\) \{/m.test(text) && !/^[^"'\r\n]*\brun_mcp_gate[ \t]+["']/m.test(text)) fail(`${harness.adapter} defines run_mcp_gate and never calls it`);
  const placed = new Map();
  let inside = null;
  let arm = null;
  const place = (event, tool, names, mode) => placed.set(`${event}\t${tool}\t${mode}`, { event, tool, names, mode });
  const add = (event, tool, names, mode) => place(event, tool, [...(placed.get(`${event}\t${tool}\t${mode}`)?.names ?? []), ...names], mode);
  for (const line of text.split('\n')) {
    const opened = line.match(/^([a-z_]+)\(\) \{/);
    if (opened) inside = opened[1];
    if (line === '}') inside = null;
    const label = line.match(/^ {4}([A-Za-z_*|]+)\)$/);
    if (label && !inside) arm = label[1];
    if (inside === 'run_mcp_gate') add('PreToolUse', 'mcp', stems(line), 'closed');
    const call = line.match(/\brun_chain_with_payload (gate|post|lifecycle) "[^"]*"(.*)$/);
    if (!call || inside === 'run_mcp_gate') continue;
    if (call[1] === 'post') add('PostToolUse', '*', stems(call[2]), 'open');
    else if (call[1] === 'lifecycle') place(arm, '*', stems(call[2]), 'open');
    else for (const tool of arm.split('|')) place('PreToolUse', tool, stems(call[2]), 'closed');
  }
  const found = new Set([...placed.values()].flatMap(({ names }) => names));
  const lost = [...new Set(stems(text))].filter((name) => !found.has(name));
  if (lost.length) fail(`${harness.adapter} names ${lost.length} hooks outside a chain this reader knows`);
  const live = new Set();
  for (const spec of Object.values(readJson(join(root, harness.hook_config)))) {
    for (const [event, entries] of Object.entries(spec)) {
      const calls = entries.filter(({ matcher = '*' }) => matcher === '*').flatMap((entry) => entry.hooks ?? [entry]);
      if (calls.some(({ command }) => command.includes(`/${basename(harness.adapter)}" --event ${event}'`))) live.add(event);
    }
  }
  return [...placed.values()].filter(({ event }) => live.has(event)).flatMap(({ event, tool, names, mode }) => [...new Set(names)].map((name) => ({
    name, event, tools: [], covers: (wanted) => tool === '*' || tool === wanted || (tool === 'mcp' && wanted.startsWith('mcp__')), fail: mode,
  })));
}

const WIRING_READERS = {
  'codex-hook-adapter.sh': chainWiring,
  'antigravity-hook-adapter.sh': adapterWiring,
};

export function harnesses(root) {
  const dir = join(root, 'scripts', 'harnesses');
  return readdirSync(dir).filter((file) => file.endsWith('.json') && file !== 'harness.schema.json').sort().map((file) => {
    const harness = readJson(join(dir, file));
    if (harness.id !== basename(file, '.json')) fail(`${file} does not describe the harness it is named after`);
    if (harness.hook_config === SETTINGS) return { ...harness, native: true };
    if (!harness.hook_config) return { ...harness, wiring: [] };
    const reader = WIRING_READERS[basename(harness.adapter ?? '')] ?? fail(`no reader for the hook wiring described in ${file}`);
    return { ...harness, wiring: reader(root, harness) };
  });
}

function wantedTools(matcher, harness) {
  const mapped = Object.entries(harness.tool_map?.tools ?? {}).map(([own, { claude }]) => ({ own, claude }));
  const spelled = harness.wiring.flatMap(({ tools }) => tools).filter((tool) => /^[A-Za-z_]+$/.test(tool) && !mapped.some(({ own }) => own === tool));
  const tools = [...mapped, ...[...new Set(spelled)].map((tool) => ({ own: tool, claude: tool }))].filter(({ claude }) => matches(matcher, claude));
  const mcp = !harness.tool_map?.mcp_prefix ? [] : [
    ...(matches(matcher, 'mcp__any__any') ? ['mcp__any__any'] : []),
    ...matcher.split('|').filter((part) => part.startsWith('mcp__')).map((part) => part.replace(/\[(.)[^\]]*\]/g, '$1').replace(/\.\*/g, 'any')),
  ];
  return [...tools, ...mcp.map((tool) => ({ own: tool, claude: tool }))];
}

export function reach(row, harness, claudeRows) {
  if (harness.native) {
    const hook = claudeRows.get(keyOf(row));
    return hook ? { state: 'full', fail: hook.fail } : { state: 'none' };
  }
  const own = harness.wiring.filter(({ name }) => name === row.name);
  const weakest = (used) => used.map(({ fail: mode }) => mode).sort((a, b) => strictness(a) - strictness(b))[0];
  if (row.event === '-') return own.length ? { state: 'full', fail: weakest(own) } : { state: 'none' };
  const claudeEvents = new Set([...claudeRows.values()].filter(({ name }) => name === row.name).map(({ event }) => event));
  const claudeEvent = (event) => Object.entries(harness.event_map ?? {}).find(([, mapped]) => mapped === event)?.[0];
  const same = own.filter(({ event }) => claudeEvent(event) === row.event);
  if (!same.length) {
    if (TOOL_EVENTS.has(row.event)) return { state: 'none' };
    const moved = own.filter(({ event }) => !claudeEvents.has(claudeEvent(event)));
    return moved.length ? { state: 'full', fail: weakest(moved) } : { state: 'none' };
  }
  const wanted = TOOL_EVENTS.has(row.event) ? wantedTools(row.matcher, harness) : row.matcher.split('|').map((part) => ({ own: part.replace(/^\^?(\((\?:)?)?|\)?\$?$/g, '') }));
  const carriers = wanted.map(({ own: tool }) => same.filter(({ covers }) => covers(tool)));
  if (!wanted.length || carriers.every((used) => !used.length)) return { state: 'none' };
  return { state: carriers.every((used) => used.length) ? 'full' : 'part', fail: weakest(carriers.flat()) };
}

export function readList(path, valueColumns) {
  const lines = readFileSync(path, 'utf8').split(/\r?\n/).filter((line) => line !== '' && !line.startsWith('#'));
  const header = (lines.shift() ?? '').split('\t');
  if (new Set(header).size !== header.length) fail(`${path} names a column twice`);
  const wanted = [...KEY_COLUMNS, ...valueColumns];
  const rows = lines.map((line) => {
    const cells = line.split('\t');
    const row = Object.fromEntries(wanted.map((column) => [column, cells[header.indexOf(column)] ?? '']));
    const none = row.event === '-' && row.matcher === '-';
    return { ...row, malformed: cells.length !== header.length || !NAME.test(row.name) || !row.event || !row.matcher || (!none && (row.event === '-' || row.matcher === '-')) };
  });
  const seen = new Set();
  for (const row of rows) {
    if (seen.has(keyOf(row))) row.malformed = true;
    seen.add(keyOf(row));
  }
  return { rows, extra: header.filter((column) => !wanted.includes(column)) };
}

function publicProblems(root, claudeRows) {
  const path = join(root, INVENTORY);
  if (!existsSync(path)) return [`${INVENTORY} is missing`];
  const { rows, extra } = readList(path, ['fail']);
  const problems = extra.map((column) => `unknown column in ${INVENTORY}: ${column}`);
  const listed = new Set(rows.map(keyOf));
  for (const row of rows) {
    const hook = claudeRows.get(keyOf(row));
    const at = `${row.name} (${row.event}, ${row.matcher})`;
    if (row.malformed || !MODE.test(row.fail)) problems.push(`malformed row: ${at}`);
    else if (!hook) problems.push(`row without a hook: ${at}`);
    else if (hook.fail !== row.fail) problems.push(`wrong fail mode: ${at} is ${hook.fail}, the list says ${row.fail}`);
  }
  for (const [key, hook] of claudeRows) {
    if (!listed.has(key)) problems.push(`hook without a row: ${hook.name} (${hook.event}, ${hook.matcher}); add this line to ${INVENTORY}: ${key}\t${hook.fail}`);
  }
  return problems;
}

function decisionExists(root, mapping, id) {
  const named = new RegExp(`(^|[^A-Za-z0-9])${id.replace(/[.]/g, '\\.')}([^A-Za-z0-9]|$)`);
  return [resolve(dirname(mapping), '..', 'decisions'), join(root, 'docs', 'decisions')]
    .some((dir) => existsSync(dir) && readdirSync(dir, { withFileTypes: true }).some((entry) => entry.isFile() && named.test(entry.name)));
}

function cellProblem(row, harness, context) {
  const status = row[harness.id];
  const mode = row[`${harness.id}_fail`];
  const kind = Object.keys(STATUS).find((name) => STATUS[name].test(status));
  if (!status) return 'no status';
  if (!kind || (kind === 'wired' ? !MODE.test(mode) : mode !== '-')) return 'malformed row';
  const real = reach(row, harness, context.claudeRows);
  if (kind !== 'wired') {
    if (real.state === 'full') return 'wired, but not marked wired';
    return kind === 'exempt' && !decisionExists(context.root, context.mapping, status.slice('exempt: '.length)) ? 'exempt without a decision file' : null;
  }
  if (real.state !== 'full') return 'marked wired, but not wired';
  const claude = context.claudeRows.get(keyOf(row));
  if (claude && strictness(real.fail) < strictness(claude.fail)) return 'refuses in Claude, fails open here';
  return mode === real.fail ? null : 'wrong fail mode';
}

function privateProblems(root, mapping, claudeRows) {
  if (!existsSync(mapping)) fail(`no private list at ${mapping}`);
  const all = harnesses(root);
  const { rows, extra } = readList(mapping, all.flatMap(({ id }) => [id, `${id}_fail`]));
  const problems = extra.map((column) => ({ at: column, reason: 'unknown column' }));
  const context = { root, mapping, claudeRows };
  const listed = new Set(rows.map(keyOf));
  const claudeNamesSeen = new Set([...claudeRows.values()].map(({ name }) => name));
  const names = new Set(rows.map(({ name }) => name));
  for (const row of rows) {
    const at = keyOf(row).replace(/\t/g, ' ');
    const orphan = row.event === '-' ? !all.some(({ wiring }) => wiring?.some(({ name }) => name === row.name)) : !claudeRows.has(keyOf(row));
    if (row.malformed || (row.event === '-' && claudeNamesSeen.has(row.name))) problems.push({ at, reason: 'malformed row' });
    else if (orphan) problems.push({ at, reason: 'row without a hook' });
    else {
      for (const harness of all) {
        const reason = cellProblem(row, harness, context);
        if (reason) problems.push({ at: `${at} [${harness.id}]`, row: at, reason });
      }
    }
  }
  for (const key of claudeRows.keys()) if (!listed.has(key)) problems.push({ at: key.replace(/\t/g, ' '), reason: 'hook without a row' });
  for (const { id, wiring = [] } of all) {
    for (const name of new Set(wiring.map((entry) => entry.name))) if (!names.has(name) && !claudeNamesSeen.has(name)) problems.push({ at: `${name} [${id}]`, reason: 'hook without a row' });
  }
  const open = rows.flatMap((row) => all.filter(({ id }) => row[id].startsWith('proposed-exempt: '))
    .map(({ id }) => `${keyOf(row).replace(/\t/g, ' ')} [${id}] ${row[id]}`));
  return { problems, open, count: rows.length };
}

function parseArgs(argv) {
  const args = { root: REPO, mapping: null, showOpen: false };
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--show-open') args.showOpen = true;
    else if ((argv[i] === '--root' || argv[i] === '--mapping') && argv[i + 1]) {
      args[argv[i].slice(2)] = resolve(argv[i + 1]);
      i += 1;
    } else fail(`unknown option or missing value: ${argv[i]}`);
  }
  return args;
}

function checkPrivate(args, claudeRows) {
  if (!args.mapping) {
    console.log('NOT CHECKED: the state per harness was not checked here, because the private list is not on this computer.');
    return true;
  }
  const { problems, open, count } = privateProblems(args.root, args.mapping, claudeRows);
  if (args.showOpen) {
    for (const { at, reason } of problems) console.log(`private: ${reason}: ${at}`);
    console.log(`${open.length} proposed exemptions wait for a decision:`);
    for (const line of open) console.log(`open: ${line}`);
  }
  const failed = new Set(problems.map(({ at, row }) => row ?? at)).size;
  if (failed) console.log(`FAIL: ${failed} ${failed === 1 ? 'row fails' : 'rows fail'} the private check; run with --show-open on a computer with the list.`);
  else console.log(`ok: ${count} rows of the private list agree with the wiring.`);
  return failed === 0;
}

function main() {
  try {
    const args = parseArgs(process.argv.slice(2));
    if (args.showOpen && process.env.CI !== undefined) fail('--show-open is refused where CI is set');
    const { rows, seen } = claudeHooks(args.root);
    const problems = publicProblems(args.root, rows);
    if (args.root === REPO) problems.push(...overlooked(seen).map((script) => `the reader overlooked ${script}`));
    for (const problem of problems) console.log(`FAIL: ${problem}`);
    if (!problems.length) console.log(`ok: ${rows.size} Claude hooks agree with ${INVENTORY}.`);
    process.exitCode = checkPrivate(args, rows) && !problems.length ? 0 : 1;
  } catch (error) {
    console.error(`hook-inventory: ${error.message}`);
    process.exitCode = 2;
  }
}

if (process.argv[1] && existsSync(process.argv[1]) && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) main();
