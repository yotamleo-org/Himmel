#!/usr/bin/env node
// Writes the marked block of docs/what-holds-for-your-agent.md from scripts/guardrails/checks.json.
// Usage: node scripts/docs/gen-checks-pages.mjs [--check] [--root <dir>]; exit 0 written or fresh, 1 stale or not usable.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const LIST = 'scripts/guardrails/checks.json';
const PAGE = 'docs/what-holds-for-your-agent.md';
const START = '<!-- checks-by-agent:start -->';
const END = '<!-- checks-by-agent:end -->';
const AGENTS = { claude: 'Claude', codex: 'Codex', antigravity: 'Gemini', grok: 'Grok' };
const WORDS = {
  yes: 'yes',
  partly: 'partly',
  'with-full-access': 'with full access',
  'if-switched-on': 'if switched on',
  no: 'no',
};

const fail = (why) => {
  console.error(`gen-checks-pages: ${why}`);
  process.exit(1);
};
const cell = (text) => text.replace(/</g, '&lt;').replace(/\|/g, '\\|');

function checksByAgent(checks) {
  const word = (c, agent) => WORDS[c.agents[agent]] ?? fail(`${LIST}: ${c.id}: unknown word for ${agent}: ${c.agents[agent]}`);
  return [
    `| What the check gives you | ${Object.values(AGENTS).join(' | ')} |`,
    '|---|---|---|---|---|',
    ...checks.map((c) => `| **${cell(c.name)}.** ${cell(c.gives)} | ${Object.keys(AGENTS).map((a) => word(c, a)).join(' | ')} |`),
    '',
    '## What a check does not cover',
    '',
    ...checks.filter((c) => c.limits).map((c) => `- **${cell(c.name)}.** ${cell(c.limits)}`),
  ].join('\n');
}

const args = process.argv.slice(2);
const at = args.indexOf('--root');
const root = at < 0 ? resolve(dirname(fileURLToPath(import.meta.url)), '../..') : resolve(args[at + 1]);

const checks = JSON.parse(readFileSync(join(root, LIST), 'utf8')).checks.filter((c) => c.audience === 'everybody');
const page = readFileSync(join(root, PAGE), 'utf8');
const [before, rest, ...more] = page.split(START);
const [, after, ...extra] = (rest ?? '').split(END);
if (after === undefined || more.length || extra.length) fail(`${PAGE} needs one ${START} and after it one ${END}`);
const wanted = `${before}${START}\n\n${checksByAgent(checks)}\n\n${END}${after}`;

if (wanted !== page) {
  if (args.includes('--check')) fail(`${PAGE} is not what ${LIST} says; run: node scripts/docs/gen-checks-pages.mjs`);
  writeFileSync(join(root, PAGE), wanted);
}
