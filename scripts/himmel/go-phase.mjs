#!/usr/bin/env node
/**
# standalone-cli: chief — makes the hook table and the pin file in the maintainer's sitting
*/
// Makes the project's hook table with the entries of a phase list wrapped, and one index per listed entry.
// Every other byte of the table stays. Writes only where it is told to; it changes no live table.
// CLI: go-phase.mjs [--settings <table.json>] [--registry <guards.json>] [--list <file>] [--index-dir <dir>] [--hooks-out <file>] [--table-out <file>] [--with-chain]; no arguments renew phase 1's stored files, --with-chain those of the chain.
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { BEFORE_CALL, declaredSeconds, shareSeconds } from './phase-share.mjs';
import { readChains } from '../codex/hook-chains.mjs';
import { effective, loadRegistry, REGISTRY } from './registry-effective.mjs';

export { declaredSeconds };

const DIR = String.raw`\$CLAUDE_PROJECT_DIR/scripts`;
const RUNNER = String.raw`"${DIR}/hooks/run-hook-with-bash\.js"`;
const NODE_SH = String.raw`"${DIR}/lib/run-node\.sh"`;
export const SINGLE = new RegExp(`^if \\[ -f ${NODE_SH} \\]; then command -p sh ${NODE_SH} ${RUNNER} "${DIR}/hooks/([\\w.-]+)\\.sh"; else node ${RUNNER} "${DIR}/hooks/\\1\\.sh"; fi$`);
const FIRST_WRAPPER = 'command -p sh -c \'exec bash -p "$0" "$@"\' "$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh"';
const WRAPPER = "command -p sh -c 'b=$(p=$CLAUDE_PROJECT_DIR; cd -P -- \"$p\" 2>/dev/null && p=$PWD; case $p in (\"\") p=/ ;; (//*) p=${p#/} ;; esac; case \"$HOME/\" in (\"$p\"/*) p=/ ;; esac; IFS=:; set -f; for d in $PATH /bin /usr/bin; do case $d in (/*) cd -P -- \"$d\" 2>/dev/null || continue ;; (*) continue ;; esac; d=$PWD; case $d in (//*) d=${d#/} ;; esac; case $d/ in (\"$p\"/*) continue ;; esac; [ -f \"$d/bash\" ] && [ -x \"$d/bash\" ] && { printf %s \"$d/bash\"; exit; }; done); [ -n \"$b\" ] || { echo \"himmel: found no bash outside the project, so the checks were not run\" >&2; exit 127; }; exec \"$b\" -p \"$0\" \"$@\"' \"$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh\"";

export const CHAIN = new RegExp(`^if \\[ -f ${NODE_SH} \\]; then command -p sh ${NODE_SH} ${RUNNER}( --chain --entry-timeout-s=\\d+(?: "${DIR}/hooks/[\\w.-]+\\.sh")+); else node ${RUNNER}\\1; fi$`);
export const CHAINS = { 'PreToolUse Bash': 'shell-chain', 'PreToolUse Read|Grep': 'read-checks' };
const literal = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const wrapped = () => new RegExp(`^(?:${literal(ENTRY_VERDICT)})?(?:${literal(WRAPPER)}|${literal(FIRST_WRAPPER)}) \\w+ ([\\w.-]+) (\\d+) '([\\s\\S]*)'(?:${literal(REFUSE_UNKNOWN_END)}|${literal(EARLIER_END)}| \\|\\| exit 2)?$`);
export const ENTRY_VERDICT = 'HIMMEL_ENTRY_VERDICT=1 ';
export const REFUSE_UNKNOWN_END = String.raw`; c=$?; case $c in 90) exit 0 ;; 2) ;; 127) echo "himmel: this call is refused. If the line above says that no bash was found, install it outside the project, in your own terminal; otherwise the lines above name the command that was not found" >&2 ;; *) echo "himmel: the hook entry ended (code $c) without saying the checks ran, so this call is refused; restore it in your own terminal (this drops your own changes to it): git checkout HEAD -- scripts/himmel/phase-entry.sh" >&2 ;; esac; exit 2`;
const EARLIER_END = String.raw`; c=$?; case $c in 90) exit 0 ;; 2) ;; *) echo "himmel: the hook entry ended (code $c) without saying the checks ran, so this call is refused; restore it in your own terminal: git checkout -- scripts/himmel/phase-entry.sh" >&2 ;; esac; exit 2`;
export const MISSING_WRAPPER = String.raw`[ -f "$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh" ] || { echo "himmel: scripts/himmel/phase-entry.sh is missing, so this call is refused; restore it in your own terminal: git checkout HEAD -- scripts/himmel/phase-entry.sh" >&2; exit 2; }; `;
const EARLIER_MISSING = MISSING_WRAPPER.replace('checkout HEAD', 'checkout');

const CHAIN_NAMES = new Set(Object.values(CHAINS));
const APPROVAL_CHECK = 'approval-grant-check.sh';

const isSingleBeforeCall = (event, name) => BEFORE_CALL.has(event) && !CHAIN_NAMES.has(name);

export function entryKey(event, name) {
  return isSingleBeforeCall(event, name) ? `${event}.${name}` : name;
}

export function unwrap(text) {
  return text.replace(/("(?:[^"\\\n]|\\.)*")(?:(,\s*"timeout":\s*)(\d+))?/g, (all, s, key, declared) => {
    const command = JSON.parse(s);
    const before = [MISSING_WRAPPER, EARLIER_MISSING].find((b) => command.startsWith(b)) ?? '';
    const m = command.slice(before.length).match(wrapped());
    if (!m) return all;
    const [, name, limit, body] = m;
    return JSON.stringify(body.replaceAll("'\\''", "'")) + (key ? key + (name.includes('.') || CHAIN_NAMES.has(name) ? limit : declared) : '');
  });
}

export function wrap(event, name, timeout, today) {
  const call = `${BEFORE_CALL.has(event) ? WRAPPER : FIRST_WRAPPER} ${event} ${name} ${timeout} '${today.replaceAll("'", "'\\''")}'`;
  return BEFORE_CALL.has(event) ? `${MISSING_WRAPPER}${ENTRY_VERDICT}${call}${REFUSE_UNKNOWN_END}` : call;
}

export function parseList(text) {
  return text.split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#')).map((l) => l.split(/\s+/));
}

export function checkTimeMs(event, name, limit) {
  return shareSeconds(event, name, limit) * 1000 - 500;
}

export function build(source, registry, list, later = [], speaksOnce = new Set()) {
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
        const key = entryKey(event, name);
        if (indexes[key]) throw new Error(`go-phase: two entries are named ${key}`);
        const group = registry.groups.find((g) => g.id === id);
        const inTable = [...hook.command.split('; else ')[0].matchAll(/\/scripts\/hooks\/([\w.-]+)\.sh"/g)].map((m) => m[1]);
        const members = effective(registry, { harness: 'claude', event, table: 'claude' }).filter((r) => r.group === id)
          .map((r) => ({ guard: registry.guards.find((g) => g.id === r.guard), order: r.order }));
        const listed = members.map((m) => basename(m.guard.script, '.sh'));
        if (!group || group.matcher !== (entry.matcher ?? null) || listed.join() !== inTable.join()) {
          throw new Error(`go-phase: ${id} differs from the registry: table ${entry.matcher ?? '*'} [${inTable}], registry ${group?.matcher ?? '*'} [${listed}]`);
        }
        if (!Number.isInteger(hook.timeout)) throw new Error(`go-phase: ${id} has no time limit`);
        indexes[key] = {
          format: 1,
          groups: [{
            id, event, ...(entry.matcher ? { matcher: entry.matcher } : {}), harnesses: ['claude'],
            members: members.map((m) => ({ script: `scripts/hooks/${m.guard.script}`, guard: m.guard.id, order: m.order, timeout_ms: checkTimeMs(event, name, hook.timeout), ...(m.guard.script === APPROVAL_CHECK ? { look_for_approval: true } : {}), ...(speaksOnce.has(basename(m.guard.script, '.sh')) ? { go_only: true } : {}) })),
          }],
        };
        const wrapped = wanted.has(`${event} ${name}`);
        out += text.slice(cursor, at) + (wrapped ? JSON.stringify(wrap(event, key, hook.timeout, hook.command)) : raw);
        cursor = at + raw.length;
        const declared = declaredSeconds(event, name, hook.timeout);
        if (wrapped && declared !== hook.timeout) {
          const limit = text.slice(cursor).match(/^,\s*"timeout":\s*/);
          if (!limit) throw new Error(`go-phase: ${id} does not state its time limit right after its command`);
          out += `${limit[0]}${declared}`;
          cursor += limit[0].length + String(hook.timeout).length;
        }
      }
    }
  }
  const missing = [...list, ...later].filter(([event, name]) => indexes[entryKey(event, name)]?.groups[0].event !== event);
  if (missing.length) throw new Error(`go-phase: listed but not in the table: ${missing.map((m) => m.join(' ')).join(', ')}`);
  return { table: out + text.slice(cursor), indexes };
}

const ASKED = /^command -p sh "\$\{CLAUDE_PLUGIN_ROOT\}\/hooks\/ask-program\.sh" (\w+) ([\w-]+) ([1-9]\d*) '([^']+)'$/;

export const pluginToday = (command) => command.match(ASKED)?.[4] ?? command;

export function buildPlugin(table, registry, list, speaksOnce = new Set()) {
  const indexes = {};
  for (const [event, entries] of Object.entries(JSON.parse(table).hooks)) {
    let n = 0;
    for (const entry of entries) {
      for (const hook of entry.hooks) {
        const id = `himmel-ops:${event}:${n}`;
        n += 1;
        const [, asked, name, limit] = (hook.command ?? '').match(ASKED) ?? [];
        if (!name) continue;
        if (asked !== event || indexes[name] || !list.some(([e, l]) => e === event && l === name)) throw new Error(`go-phase: ${id} asks for ${asked} ${name}, which is not its line in the plugin's list`);
        const group = registry.groups.find((g) => g.id === id);
        const members = effective(registry, { harness: 'claude', event, table: 'himmel-ops' }).filter((r) => r.group === id)
          .map((r) => ({ guard: registry.guards.find((g) => g.id === r.guard), order: r.order }));
        const missing = members.filter((m) => !hook.command.includes(`/hooks/${m.guard.script}"`));
        if (!group || group.matcher !== (entry.matcher ?? null) || !members.length || missing.length) throw new Error(`go-phase: ${id} differs from the registry`);
        indexes[name] = {
          format: 1,
          groups: [{
            id, event, ...(entry.matcher ? { matcher: entry.matcher } : {}), harnesses: ['claude'],
            members: members.map((m) => ({ script: `scripts/hooks/${m.guard.script}`, guard: m.guard.id, order: m.order, timeout_ms: checkTimeMs(event, name, Number(limit)), ...(hook.command.includes(`\${CLAUDE_PLUGIN_ROOT}/hooks/${m.guard.script}"`) || speaksOnce.has(basename(m.guard.script, '.sh')) ? { go_only: true } : {}) })),
          }],
        };
      }
    }
  }
  const absent = list.filter(([, name]) => !indexes[name]);
  if (absent.length) throw new Error(`go-phase: listed for the plugin but not in its table: ${absent.map((l) => l.join(' ')).join(', ')}`);
  return indexes;
}

export function buildCodex(rows, registry, list) {
  return Object.fromEntries(list.map(([event, name, limit, tool]) => {
    const moment = name.replace(/^codex-/, '');
    const scripts = rows.filter((row) => row.moment === moment).flatMap((row) => {
      if (!tool && row.matcher !== '.*') throw new Error(`go-phase: ${name} holds a line for some tools only, which its index does not tell apart`);
      const fits = !tool || row.matcher === '.*' || (/^[\w|]+$/.test(row.matcher) ? row.matcher.split('|').includes(tool) : new RegExp(row.matcher).test(tool));
      return fits ? row.members.split('+') : [];
    });
    if (!scripts.length) throw new Error(`go-phase: ${name} has no line in the list of Codex`);
    const members = scripts.map((script, order) => {
      const guard = registry.guards.find((g) => g.script === script);
      if (!guard) throw new Error(`go-phase: ${name} starts ${script}, which the registry does not hold`);
      return { script: `scripts/hooks/${script}`, guard: guard.id, order, timeout_ms: checkTimeMs(event, name, Number(limit)), ...(BEFORE_CALL.has(event) ? {} : { go_only: true }) };
    });
    return [name, { format: 1, groups: [{ id: name, event, ...(tool ? { matcher: tool } : {}), harnesses: ['codex'], members }] }];
  }));
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const here = dirname(fileURLToPath(import.meta.url));
  const args = {
    settings: join(here, '..', '..', '.claude', 'settings.json'),
    registry: REGISTRY,
    list: join(here, 'phase', 'list'),
    later: join(here, 'phase', 'later'),
    plugin: join(here, '..', '..', 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'hooks.json'),
    codex: join(here, '..', '..', '.codex', 'hook-chains.conf'),
    indexDir: join(here, 'phase'),
    pluginDir: null,
    hooks: null,
    table: null,
  };
  const keys = { '--settings': 'settings', '--registry': 'registry', '--list': 'list', '--later': 'later','--index-dir': 'indexDir', '--hooks-out': 'hooks', '--table-out': 'table', '--pin-out': 'pin', '--program-sha256': 'program', '--wrapper': 'wrapper', '--plugin': 'plugin', '--plugin-dir': 'pluginDir', '--codex': 'codex', '--live': 'live', '--live-out': 'liveOut', '--single-from': 'singleFrom' };
  const usage = () => {
    process.stderr.write('usage: go-phase.mjs [--settings <table.json>] [--registry <guards.json>] [--list <file>] [--plugin <hooks.json> [--plugin-dir <dir>]] [--codex <hook-chains.conf>] [--index-dir <dir>] [--hooks-out <file>] [--table-out <file>] [--with-chain] [--program-sha256 <64 hex> [--pin-out <file> [--wrapper <file>] [--single-from <40 hex program head>] [--program-line <system>_<machine>=<64 hex>]...] [--live-out <file> [--live <file>]]]\n');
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
  if (Boolean(args.pin || args.liveOut) !== Boolean(args.program) || (args.program && !/^[0-9a-f]{64}$/.test(args.program))) usage();
  if (args.singleFrom && (!args.pin || !/^[0-9a-f]{40}$/.test(args.singleFrom))) usage();
  if (perComputer.length && (!args.pin || new Set(perComputer.map((m) => m[1])).size !== perComputer.length || !perComputer.some((m) => m[2] === args.program))) usage();
  args.wrapper ??= join(here, 'phase-entry.sh');
  args.live ??= join(here, 'phase', 'live');
  args.hooks ??= join(here, 'fixtures', 'go-phase', withChain ? 'hooks.chain.expected.json' : 'hooks.expected.json');
  const once = new Set(parseList(readFileSync(join(here, 'phase', 'speaks-once'), 'utf8')).map(([name]) => name));
  if (args.liveOut) {
    const named = parseList(readFileSync(args.live, 'utf8')).map(([, name]) => name).filter((name) => once.has(name));
    if (named.length) {
      process.stderr.write(`go-phase: a check that says or delivers something once may not be on the placed list: ${named.join(', ')}\n`);
      process.exit(64);
    }
  }
  const list = parseList(readFileSync(args.list, 'utf8')).concat(withChain ? parseList(readFileSync(join(here, 'phase', 'chain'), 'utf8')) : []);
  const out = build(readFileSync(args.settings, 'utf8'), loadRegistry(args.registry), list, parseList(readFileSync(args.later, 'utf8')), once);
  const plugin = withChain ? buildPlugin(readFileSync(args.plugin, 'utf8'), loadRegistry(args.registry), parseList(readFileSync(join(here, 'phase', 'plugin'), 'utf8')), once) : {};
  const codex = withChain ? buildCodex(readChains(args.codex), loadRegistry(args.registry), parseList(readFileSync(join(here, 'phase', 'codex'), 'utf8'))) : {};
  Object.assign(out.indexes, plugin, codex);
  mkdirSync(args.indexDir, { recursive: true });
  if (args.pluginDir) mkdirSync(args.pluginDir, { recursive: true });
  for (const [name, index] of Object.entries(out.indexes)) {
    for (const dir of [args.indexDir, ...(args.pluginDir && Object.hasOwn(plugin, name) ? [args.pluginDir] : [])]) {
      writeFileSync(join(dir, `${name}.json`), `${JSON.stringify(index, null, 2)}\n`);
      writeFileSync(join(dir, `${name}.checks`), index.groups[0].members.map((m) => `${basename(m.script)}\n`).join(''));
    }
  }
  writeFileSync(args.hooks, `${JSON.stringify({ hooks: JSON.parse(out.table).hooks }, null, 2)}\n`);
  if (args.table) writeFileSync(args.table, out.table);
  const sha = (file) => createHash('sha256').update(readFileSync(file)).digest('hex');
  if (args.liveOut) {
    const blob = (file) => {
      const bytes = readFileSync(file);
      return createHash('sha1').update(`blob ${bytes.length}\0`).update(bytes).digest('hex');
    };
    writeFileSync(args.liveOut, parseList(readFileSync(args.live, 'utf8')).map(([event, name]) =>
      `${event} ${name} ${args.program} ${sha(join(args.indexDir, `${entryKey(event, name)}.json`))} ${blob(join(here, '..', 'hooks', `${name}.sh`))}\n`).join(''));
  }
  if (args.pin) {
    const entries = Object.entries(out.indexes).filter(([name, index]) => Object.hasOwn(plugin, name) || Object.hasOwn(codex, name) || (BEFORE_CALL.has(index.groups[0].event) && (args.singleFrom || name === 'shell-chain'))).map(([name]) => name).sort()
      .map((name) => `export PHASE_PIN_ENTRY='${name} ${sha(join(args.indexDir, `${name}.json`))} ${sha(join(args.indexDir, `${name}.checks`))}'\n`);
    const computers = perComputer.map((m) => `export PHASE_PIN_PROGRAM_${m[1]}=${m[2]}\n`).sort().join('');
    writeFileSync(args.pin, `# shellcheck shell=bash\nexport PHASE_PIN_PROGRAM=${args.program}\n${computers}export PHASE_PIN_WRAPPER=${sha(args.wrapper)}\n${entries.join('')}`);
  }
}
