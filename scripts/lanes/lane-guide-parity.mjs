#!/usr/bin/env node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const START = '<!-- lane-facts:start -->';
const END = '<!-- lane-facts:end -->';
const HEADER = ['Lane', 'Models', 'Default model', 'Quota pool', 'Status'];
const CRITIC_PIN_LANES = ['hermes-critics', 'codex', 'codex-exec'];

const args = process.argv.slice(2);
const at = args.indexOf('--root');
const root = at >= 0 ? args[at + 1] : join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const read = (rel) => {
  try {
    return readFileSync(join(root, rel), 'utf8').replace(/\r\n/g, '\n');
  } catch (e) {
    process.stderr.write(`lane-guide-parity: cannot read ${rel}: ${e.message}\n`);
    process.exit(2);
  }
};

const lanes = JSON.parse(read('scripts/lanes/lanes.json')).lanes;
const criticPin = JSON.parse(read('scripts/cr/critics.json')).panel.find((c) => c.slug === 'codex')?.model;
const launcherDefault = read('scripts/claude-openrouter').match(/^OPENROUTER_MODEL="\$\{OPENROUTER_MODEL:-([^}]+)\}"/m)?.[1];

const code = (values) => values.map((v) => `\`${v}\``).join(', ');
const defaultOf = (l) => (CRITIC_PIN_LANES.includes(l.id) ? criticPin : l.defaultModel ?? l.profileDefaultModel);
const facts = (l) => {
  const banks = [...new Set([l.quota, ...(l.models ?? []).map((m) => m.quota)].map((q) => q?.bank).filter(Boolean))];
  const def = defaultOf(l);
  return [
    `\`${l.id}\``,
    code((l.models ?? []).map((m) => m.id)) || '—',
    def ? code([def]) : '—',
    code(banks) || '—',
    l.dormant ? `dormant (\`${l.dormant.optInEnv}=1\`)` : 'live',
  ];
};
const row = (cells) => `| ${cells.join(' | ')} |`;

if (args.includes('--print')) {
  process.stdout.write([row(HEADER), row(HEADER.map(() => '---')), ...lanes.map((l) => row(facts(l)))].join('\n') + '\n');
  process.exit(0);
}

const problems = [];
const guide = read('docs/internals/lane-calibration.md');
const cellsOf = (line) => line.split('|').slice(1, -1).map((c) => c.trim());

const openrouter = lanes.find((l) => l.id === 'openrouter-claude');
if (openrouter && openrouter.defaultModel !== launcherDefault) {
  problems.push(`openrouter-claude default model: the list says ${openrouter.defaultModel}, scripts/claude-openrouter says ${launcherDefault}`);
}

const block = guide.split(START)[1]?.split(END)[0];
if (block === undefined) {
  problems.push(`the guide has no ${START} ... ${END} block`);
} else {
  if (guide.split(START).length !== 2 || guide.split(END).length !== 2) {
    problems.push(`the guide must hold exactly one ${START} and one ${END}`);
  }
  const [head = '', separator = '', ...rows] = block.trim().split('\n');
  if (head !== row(HEADER)) problems.push(`the lane facts table header is not ${row(HEADER)}`);
  if (!new RegExp(`^\\|(?: *:?-+:? *\\|){${HEADER.length}}$`).test(separator.trimEnd())) {
    problems.push(`the lane facts table separator row does not have ${HEADER.length} cells of dashes`);
  }
  const held = new Map();
  for (const cells of rows.map(cellsOf)) {
    if (held.has(cells[0])) problems.push(`${cells[0]}: more than one row in the guide's lane facts table`);
    held.set(cells[0], cells);
  }
  for (const lane of lanes) {
    const want = facts(lane);
    const got = held.get(want[0]);
    held.delete(want[0]);
    if (!got) {
      problems.push(`${lane.id}: no row in the guide's lane facts table`);
      continue;
    }
    HEADER.forEach((name, i) => {
      if (got[i] !== want[i]) problems.push(`${lane.id} ${name.toLowerCase()}: the list says ${want[i]}, the guide says ${got[i]}`);
    });
  }
  for (const id of held.keys()) problems.push(`${id}: the guide's lane facts table has a lane the list does not`);
}

const prose = new Map();
const table = guide.split('\n| Lane (`lanes.json` id) |')[1]?.split('\n\n')[0] ?? '';
if (!table) problems.push('the guide has no lane table headed "Lane (`lanes.json` id)"');
for (const line of table.split('\n')) {
  const id = line.match(/^\| `([^`]+)`/)?.[1];
  if (id) prose.set(id, line);
}
for (const lane of lanes) {
  const line = prose.get(lane.id);
  if (!line) continue;
  const known = new Set([...(lane.models ?? []).map((m) => m.id), defaultOf(lane)]);
  const words = line.replace(/\]\([^)]*\)/g, ']');
  for (const [word] of words.matchAll(/(?<![a-z0-9-])(?:[A-Za-z0-9_.-]+\/)*(?:claude|gpt|gemini|grok)-[a-z0-9.-]*[a-z0-9]/g)) {
    if (/\d/.test(word) && !known.has(word)) problems.push(`${lane.id} models: the guide's lane table names ${word}, the list does not`);
  }
}

if (problems.length) {
  process.stderr.write(problems.map((p) => `lane-guide-parity: ${p}`).join('\n') + '\n');
  process.stderr.write('lane-guide-parity: fix the wrong side; regenerate the facts table with --print\n');
  process.exit(1);
}
process.stdout.write(`lane-guide-parity: OK (${lanes.length} lanes)\n`);
