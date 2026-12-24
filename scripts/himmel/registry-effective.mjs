#!/usr/bin/env node
// The effective-list function: which guards run for one (harness, event, tool), in which group, in what order, under what timeout.
// One pure function over scripts/guardrails/guards.json; the wiring generators (A2) and test-effective-equals-hand.sh read it.
// CLI: registry-effective.mjs --harness <h> --event <e> [--tool <name>] [--table <id>] [--registry <path>]
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const REGISTRY = join(dirname(fileURLToPath(import.meta.url)), '..', 'guardrails', 'guards.json');

export function loadRegistry(path = REGISTRY) {
  return JSON.parse(readFileSync(path, 'utf8'));
}

export function matcherMatches(matcher, tool) {
  if (tool == null || matcher == null || matcher === '' || matcher === '*') return true;
  return new RegExp(`^(?:${matcher})$`).test(tool);
}

export function effective(registry, { harness, event, tool = null, table = null }) {
  if (harness === 'git') {
    return registry.guards
      .filter((g) => g.events.includes(event) && g.harnesses.includes('git'))
      .map((g, order) => ({ guard: g.id, group: null, table: null, matcher: null, order, timeoutS: g.timeoutS }));
  }
  const out = [];
  for (const group of registry.groups) {
    if (group.harness !== harness || group.event !== event) continue;
    if (table !== null && group.table !== table) continue;
    if (!matcherMatches(group.matcher, tool)) continue;
    registry.guards
      .filter((g) => (g.group[group.table] ?? []).includes(group.id))
      .sort((a, b) => a.order[group.id] - b.order[group.id])
      .forEach((g) => out.push({
        guard: g.id, group: group.id, table: group.table, matcher: group.matcher, order: g.order[group.id], timeoutS: group.timeoutS,
      }));
  }
  return out;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const args = { tool: null, table: null, registry: REGISTRY };
  const argv = process.argv.slice(2);
  for (let i = 0; i < argv.length; i += 2) {
    const key = { '--harness': 'harness', '--event': 'event', '--tool': 'tool', '--table': 'table', '--registry': 'registry' }[argv[i]];
    if (!key || argv[i + 1] === undefined) {
      process.stderr.write('usage: registry-effective.mjs --harness <h> --event <e> [--tool <name>] [--table <id>] [--registry <path>]\n');
      process.exit(64);
    }
    args[key] = argv[i + 1];
  }
  if (!args.harness || !args.event) {
    process.stderr.write('registry-effective: --harness and --event are required\n');
    process.exit(64);
  }
  process.stdout.write(`${JSON.stringify(effective(loadRegistry(args.registry), args), null, 2)}\n`);
}
