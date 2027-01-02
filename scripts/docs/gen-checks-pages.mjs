#!/usr/bin/env node
// Writes the marked blocks of docs/what-holds-for-your-agent.md and docs/every-guardrail.md from scripts/guardrails/checks.json.
// Usage: node scripts/docs/gen-checks-pages.mjs [--check] [--root <dir>]; exit 0 written or fresh, 1 stale or not usable.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const LIST = 'scripts/guardrails/checks.json';
const PAGES = [
  { file: 'docs/what-holds-for-your-agent.md', mark: 'checks-by-agent', make: checksByAgent },
  { file: 'docs/every-guardrail.md', mark: 'every-guardrail', make: everyGuardrail },
];
const AGENTS = { claude: 'Claude', codex: 'Codex', antigravity: 'Gemini', grok: 'Grok' };
const WORDS = {
  yes: 'yes',
  partly: 'partly',
  'with-full-access': 'with full access',
  'if-switched-on': 'if switched on',
  no: 'no',
};
const MOMENTS = {
  'session-start': 'at the start of a session',
  'before-call': 'before a tool call',
  'after-call': 'after a tool call',
  'turn-end': 'at the end of a turn',
  commit: 'on a commit',
  push: 'on a push',
  'pull-request': 'on a pull request',
  merge: 'on a merge',
};
const KNOWN = { default: ['on', 'off'], audience: ['everybody', 'maintainers'] };

const fail = (why) => {
  console.error(`gen-checks-pages: ${why}`);
  process.exit(1);
};
const cell = (text) => text.replace(/</g, '&lt;').replace(/\|/g, '\\|');
const anchor = (name) => name.toLowerCase().replace(/[^\p{L}\p{N} _-]/gu, '').replace(/ /g, '-');
const word = (c, agent) => WORDS[c.agents[agent]] ?? fail(`${LIST}: ${c.id}: unknown word for ${agent}: ${c.agents[agent]}`);
const moment = (c, where) => MOMENTS[where] ?? fail(`${LIST}: ${c.id}: unknown moment: ${where}`);
const forUsers = (checks) => checks.filter((c) => c.audience === 'everybody');

function agentTable(head, checks, name) {
  return [
    `| ${head} | ${Object.values(AGENTS).join(' | ')} |`,
    '|---|---|---|---|---|',
    ...checks.map((c) => `| ${name(c)} | ${Object.keys(AGENTS).map((a) => word(c, a)).join(' | ')} |`),
  ];
}

function checksByAgent(all) {
  const checks = forUsers(all);
  return [
    ...agentTable('What the check gives you', checks, (c) => `**${cell(c.name)}.** ${cell(c.gives)}`),
    '',
    '## What a check does not cover',
    '',
    ...checks.filter((c) => c.limits).map((c) => `- **${cell(c.name)}.** ${cell(c.limits)}`),
  ];
}

function howToChange({ id, switch: s, default: state, audience }) {
  if (!s) return 'It has no switch of its own.';
  if (s.kind === 'env') {
    const keys = s.keys.map((k) => `\`${k}=1\``).join(' and ');
    if (audience === 'maintainers') return `In Himmel's own project, start the agent with ${keys} to switch it off for that session.`;
    return `Start the agent with ${keys} to switch it ${state === 'on' ? 'off' : 'on'} for that session.`;
  }
  if (s.kind === 'plugin') return `In Claude Code, type \`/plugin ${state === 'on' ? 'disable' : 'install'} ${s.key}\`.`;
  if (s.kind !== 'config') return fail(`${LIST}: ${id}: unknown switch: ${s.kind}`);
  if (s.value) return `Add \`${s.value}\` to \`${s.key}\` in \`.himmel/config.json\` of your project.`;
  return `To change it, set \`${s.key}\` in ${s.key.startsWith('policy.') ? '`~/.himmel/config.json`' : '`.himmel/config.json` of your project'}.`;
}

function card(c, level) {
  const says = c.messages.length ? ` The message says ${c.messages.map((m) => `\`${m.trim()}\``).join(' or ')}.` : '';
  const lines = [
    `${level} ${cell(c.name)}`,
    '',
    cell(c.gives),
    '',
    `- **Example:** ${cell(c.example)}`,
    `- **${c.stops ? 'When it stops you' : 'What you do'}:** ${cell(c.whenStopped)}${says}`,
    `- **Without it:** ${cell(c.whenOff)}`,
  ];
  if (c.limits) lines.push(`- **Not covered:** ${cell(c.limits)}`);
  lines.push(`- **Runs:** ${c.where.map((w) => moment(c, w)).join(', ')}`);
  lines.push(`- **Agents:** ${Object.entries(AGENTS).map(([a, name]) => `${name} ${word(c, a)}`).join(', ')}`);
  lines.push(`- **For a new user:** ${c.default}. ${howToChange(c)}`);
  return [...lines, ''];
}

function everyGuardrail(all) {
  const checks = forUsers(all);
  const on = checks.filter((c) => c.default === 'on');
  const first = (c) => moment(c, c.where[0]);
  return [
    ...agentTable('Guardrail', checks, (c) => `[${cell(c.name)}](#${anchor(c.name)})`),
    '',
    ...Object.values(MOMENTS).flatMap((m) => {
      const here = on.filter((c) => first(c) === m);
      return here.length ? [`## ${m[0].toUpperCase()}${m.slice(1)}`, '', ...here.flatMap((c) => card(c, '###'))] : [];
    }),
    '## Off until you switch it on',
    '',
    ...checks.filter((c) => c.default === 'off').flatMap((c) => card(c, '###')),
    "## Only in Himmel's own project",
    '',
    '<details>',
    '<summary>Guardrails for people who change Himmel itself</summary>',
    '',
    `They run in Himmel's own project. The lines "Agents" and "For a new user" are about your own project.`,
    '',
    ...all.filter((c) => c.audience === 'maintainers').flatMap((c) => card(c, '####')),
    '</details>',
  ];
}

const args = process.argv.slice(2);
const at = args.indexOf('--root');
const root = at < 0 ? resolve(dirname(fileURLToPath(import.meta.url)), '../..') : resolve(args[at + 1]);

const { checks } = JSON.parse(readFileSync(join(root, LIST), 'utf8'));
for (const c of checks) {
  for (const [key, values] of Object.entries(KNOWN)) {
    if (!values.includes(c[key])) fail(`${LIST}: ${c.id}: unknown ${key}: ${c[key]}`);
  }
}
const stale = PAGES.filter(({ file, mark, make }) => {
  const start = `<!-- ${mark}:start -->`;
  const end = `<!-- ${mark}:end -->`;
  const page = readFileSync(join(root, file), 'utf8');
  const [before, rest, ...more] = page.split(start);
  const [, after, ...extra] = (rest ?? '').split(end);
  if (after === undefined || more.length || extra.length) fail(`${file} needs one ${start} and after it one ${end}`);
  const wanted = `${before}${start}\n\n${make(checks).join('\n')}\n\n${end}${after}`;
  if (wanted !== page && !args.includes('--check')) writeFileSync(join(root, file), wanted);
  return wanted !== page;
});
if (stale.length && args.includes('--check')) {
  fail(`not what ${LIST} says: ${stale.map((p) => p.file).join(', ')}; run: node scripts/docs/gen-checks-pages.mjs`);
}
