#!/usr/bin/env node
// Makes the project's hook table with the entries of a phase list wrapped, and one index per listed entry.
// Every other byte of the table stays. Writes only where it is told to; it changes no live table.
// CLI: go-phase.mjs [--settings <table.json>] [--registry <guards.json>] [--list <file>] [--index-dir <dir>] [--hooks-out <file>] [--table-out <file>] [--with-chain]; no arguments renew phase 1's stored files, --with-chain those of the chain.
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { effective, loadRegistry, REGISTRY } from './registry-effective.mjs';

const DIR = String.raw`\$CLAUDE_PROJECT_DIR/scripts`;
const RUNNER = String.raw`"${DIR}/hooks/run-hook-with-bash\.js"`;
const NODE_SH = String.raw`"${DIR}/lib/run-node\.sh"`;
const SINGLE = new RegExp(`^if \\[ -f ${NODE_SH} \\]; then command -p sh ${NODE_SH} ${RUNNER} "${DIR}/hooks/([\\w.-]+)\\.sh"; else node ${RUNNER} "${DIR}/hooks/\\1\\.sh"; fi$`);
const WRAPPER = 'command -p sh -c \'exec bash -p "$0" "$@"\' "$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh"';

const CHAIN = new RegExp(`^if \\[ -f ${NODE_SH} \\]; then command -p sh ${NODE_SH} ${RUNNER}( --chain --entry-timeout-s=\\d+(?: "${DIR}/hooks/[\\w.-]+\\.sh")+); else node ${RUNNER}\\1; fi$`);
const CHAINS = { 'PreToolUse Bash': 'shell-chain' };
const WRAPPED = /^command -p sh -c 'exec bash -p "\$0" "\$@"' "\$CLAUDE_PROJECT_DIR\/scripts\/himmel\/phase-entry\.sh" \w+ [\w-]+ \d+ '([\s\S]*)'(?: \|\| exit 2)?$/;
export const REFUSE_UNKNOWN_END = ' || exit 2';
export const MISSING_WRAPPER = String.raw`[ -f "$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh" ] || { echo "himmel: scripts/himmel/phase-entry.sh is missing, so this call is refused; restore it in your own terminal: git checkout -- scripts/himmel/phase-entry.sh" >&2; exit 2; }; `;

export function unwrap(text) {
  return text.replace(/"(?:[^"\\\n]|\\.)*"/g, (s) => {
    const command = JSON.parse(s);
    const m = (command.startsWith(MISSING_WRAPPER) ? command.slice(MISSING_WRAPPER.length) : command).match(WRAPPED);
    return m ? JSON.stringify(m[1].replaceAll("'\\''", "'")) : s;
  });
}

export function wrap(event, name, timeout, today) {
  const call = `${WRAPPER} ${event} ${name} ${timeout} '${today.replaceAll("'", "'\\''")}'`;
  return event === 'PreToolUse' ? `${MISSING_WRAPPER}${call}${REFUSE_UNKNOWN_END}` : call;
}

export function parseList(text) {
  return text.split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#')).map((l) => l.split(/\s+/));
}

export function checkTimeMs(name, limit) {
  const share = name === 'record-subagent-state' ? 1 : Math.min(10, Math.max(2, Math.floor(limit / 3)));
  return share * 1000 - 500;
}

export function build(source, registry, list, later = []) {
  const text = unwrap(source);
  const settings = JSON.parse(text);
  const indexes = {};
  const wanted = new Set(list.map(([event, name]) => `${event} ${name}`));
  const indexed = new Set([...list, ...later].map(([event, name]) => `${event} ${name}`));
  let out = '';
  let cursor = 0;
  for (const [event, entries] of Object.entries(settings.hooks)) {
    let n = 0;
    for (const entry of entries) {
      for (const hook of entry.hooks) {
        const id = `claude:${event}:${n}`;
        n += 1;
        if (typeof hook.command !== 'string') continue;
        const raw = JSON.stringify(hook.command);
        const at = text.indexOf(raw, cursor);
        if (at < 0) throw new Error(`go-phase: ${id} is not written the way JSON writes it, so it cannot be replaced byte for byte`);
        const name = (hook.command.match(SINGLE) ?? [])[1] ?? (CHAIN.test(hook.command) ? CHAINS[`${event} ${entry.matcher}`] : undefined);
        if (!name || !indexed.has(`${event} ${name}`)) {
          out += text.slice(cursor, at + raw.length);
          cursor = at + raw.length;
          continue;
        }
        if (indexes[name]) throw new Error(`go-phase: two entries are named ${name}`);
        const group = registry.groups.find((g) => g.id === id);
        const members = effective(registry, { harness: 'claude', event, table: 'claude' }).filter((r) => r.group === id)
          .map((r) => ({ guard: registry.guards.find((g) => g.id === r.guard), order: r.order }));
        const listed = members.map((m) => basename(m.guard.script, '.sh'));
        const inTable = [...hook.command.split('; else ')[0].matchAll(/\/scripts\/hooks\/([\w.-]+)\.sh"/g)].map((m) => m[1]);
        if (!group || group.matcher !== (entry.matcher ?? null) || listed.join() !== inTable.join()) {
          throw new Error(`go-phase: ${id} differs from the registry: table ${entry.matcher ?? '*'} [${inTable}], registry ${group?.matcher ?? '*'} [${listed}]`);
        }
        if (!Number.isInteger(hook.timeout)) throw new Error(`go-phase: ${id} has no time limit`);
        indexes[name] = {
          format: 1,
          groups: [{
            id, event, ...(entry.matcher ? { matcher: entry.matcher } : {}), harnesses: ['claude'],
            members: members.map((m) => ({ script: `scripts/hooks/${m.guard.script}`, guard: m.guard.id, order: m.order, timeout_ms: checkTimeMs(name, hook.timeout) })),
          }],
        };
        out += text.slice(cursor, at) + (wanted.has(`${event} ${name}`) ? JSON.stringify(wrap(event, name, hook.timeout, hook.command)) : raw);
        cursor = at + raw.length;
      }
    }
  }
  const missing = [...list, ...later].filter(([event, name]) => indexes[name]?.groups[0].event !== event);
  if (missing.length) throw new Error(`go-phase: listed but not in the table: ${missing.map((m) => m.join(' ')).join(', ')}`);
  return { table: out + text.slice(cursor), indexes };
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const here = dirname(fileURLToPath(import.meta.url));
  const args = {
    settings: join(here, '..', '..', '.claude', 'settings.json'),
    registry: REGISTRY,
    list: join(here, 'phase', 'list'),
    later: join(here, 'phase', 'later'),
    indexDir: join(here, 'phase'),
    hooks: null,
    table: null,
  };
  const keys = { '--settings': 'settings', '--registry': 'registry', '--list': 'list', '--later': 'later','--index-dir': 'indexDir', '--hooks-out': 'hooks', '--table-out': 'table', '--pin-out': 'pin', '--program-sha256': 'program', '--wrapper': 'wrapper' };
  const usage = () => {
    process.stderr.write('usage: go-phase.mjs [--settings <table.json>] [--registry <guards.json>] [--list <file>] [--index-dir <dir>] [--hooks-out <file>] [--table-out <file>] [--with-chain] [--pin-out <file> --program-sha256 <64 hex> [--wrapper <file>] [--program-line <system>_<machine>=<64 hex>]...]\n');
    process.exit(64);
  };
  const withChain = process.argv.includes('--with-chain');
  const argv = process.argv.slice(2).filter((a) => a !== '--with-chain');
  const perComputer = [];
  for (let i = 0; i < argv.length; i += 2) {
    if (argv[i + 1] === undefined) usage();
    if (argv[i] === '--program-line') {
      perComputer.push(argv[i + 1].match(/^([a-z0-9]+_[a-z0-9_]+)=([0-9a-f]{64})$/) ?? usage());
      continue;
    }
    if (!Object.hasOwn(keys, argv[i])) usage();
    args[keys[argv[i]]] = argv[i + 1];
  }
  if (Boolean(args.pin) !== Boolean(args.program) || (args.program && !/^[0-9a-f]{64}$/.test(args.program))) usage();
  if (perComputer.length && (!args.pin || new Set(perComputer.map((m) => m[1])).size !== perComputer.length || !perComputer.some((m) => m[2] === args.program))) usage();
  args.wrapper ??= join(here, 'phase-entry.sh');
  args.hooks ??= join(here, 'fixtures', 'go-phase', withChain ? 'hooks.chain.expected.json' : 'hooks.expected.json');
  const list = parseList(readFileSync(args.list, 'utf8')).concat(withChain ? parseList(readFileSync(join(here, 'phase', 'chain'), 'utf8')) : []);
  const out = build(readFileSync(args.settings, 'utf8'), loadRegistry(args.registry), list, parseList(readFileSync(args.later, 'utf8')));
  mkdirSync(args.indexDir, { recursive: true });
  for (const [name, index] of Object.entries(out.indexes)) {
    writeFileSync(join(args.indexDir, `${name}.json`), `${JSON.stringify(index, null, 2)}\n`);
    writeFileSync(join(args.indexDir, `${name}.checks`), index.groups[0].members.map((m) => `${basename(m.script)}\n`).join(''));
  }
  writeFileSync(args.hooks, `${JSON.stringify({ hooks: JSON.parse(out.table).hooks }, null, 2)}\n`);
  if (args.table) writeFileSync(args.table, out.table);
  if (args.pin) {
    const sha = (file) => createHash('sha256').update(readFileSync(file)).digest('hex');
    const entries = Object.entries(out.indexes).filter(([, index]) => index.groups[0].event === 'PreToolUse').map(([name]) => name).sort()
      .map((name) => `PHASE_PIN_ENTRY='${name} ${sha(join(args.indexDir, `${name}.json`))} ${sha(join(args.indexDir, `${name}.checks`))}'\n`);
    const computers = perComputer.map((m) => `PHASE_PIN_PROGRAM_${m[1]}=${m[2]}\n`).sort().join('');
    writeFileSync(args.pin, `PHASE_PIN_PROGRAM=${args.program}\n${computers}PHASE_PIN_WRAPPER=${sha(args.wrapper)}\n${entries.join('')}`);
  }
}
