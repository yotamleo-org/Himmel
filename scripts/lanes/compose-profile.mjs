#!/usr/bin/env node
// compose-profile.mjs --parts <a,b,...> --reason <why> | --again <settings>
import { appendFileSync, chmodSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadRegistry, NON_ADDITIVE_PROFILES } from './plugin-profiles.mjs';
import { reasonProblem } from './route.mjs';
import { isMain } from '../lib/is-main.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
export const NEVER_PARTS = [...NON_ADDITIVE_PROFILES, 'signer', 'auditor', 'user', 't3-relay', 'telegram', 'worker-vm'];
const LISTING_ONLY = new Set(['skillListingBudgetFraction', 'skillOverrides']);

export function renderProfile(name) {
  const run = (...args) => execFileSync(process.execPath, [join(HERE, 'plugin-profiles.mjs'), name, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  const servers = run('--mcp-servers') === 'null' ? null : JSON.parse(run('--mcp-config')).mcpServers;
  return { settings: JSON.parse(run()), servers };
}

export function rightsOf({ settings, servers }) {
  const has = [];
  const keeps = [];
  for (const [key, value] of Object.entries(settings)) {
    if (LISTING_ONLY.has(key)) continue;
    if (key === 'enabledPlugins') for (const [id, on] of Object.entries(value)) (on ? has : keeps).push(`${on ? 'plugin' : 'plugin off'} ${id}`);
    else if (key === 'disableWorkflows' && value === true) keeps.push('disableWorkflows');
    else if (key === 'syncClaudeAiSkills' && value === false) keeps.push("the account's skills off");
    else if (key === 'permissions' && Object.keys(value).every((k) => k === 'allow' || k === 'deny')) {
      has.push(...(value.allow ?? []).map((r) => `allow ${r}`));
      keeps.push(...(value.deny ?? []).map((r) => `deny ${r}`));
    } else if (key === 'autoMode') {
      for (const [k, rows] of Object.entries(value)) has.push(...rows.map((r) => `autoMode.${k} ${r}`));
    } else throw new Error(`a setting this program does not know: ${key}`);
  }
  if (servers === null) has.push("the user's own tool servers");
  else has.push(...Object.entries(servers).map(([n, def]) => `server ${n} ${sum(JSON.stringify(def))}`));
  return { has, keeps };
}

export function widerThanParts(made, parts) {
  const out = rightsOf(made);
  const each = parts.map(rightsOf);
  const has = new Set(each.flatMap((r) => r.has));
  const keeps = new Set(out.keeps);
  return [
    ...out.has.filter((x) => !has.has(x)),
    ...[...new Set(each.flatMap((r) => r.keeps))].filter((x) => !keeps.has(x) && !has.has(x.replace(/^plugin off /, 'plugin '))).map((x) => `loses ${x}`),
  ];
}

function refusal(parts, reason, registry, rules) {
  if (parts.length < 2 || new Set(parts).size !== parts.length) return 'name at least two different parts';
  for (const p of parts) {
    if (!Object.hasOwn(registry.profiles, p)) return `no profile named ${p}`;
    if (NEVER_PARTS.includes(p)) return `${p} is never a part`;
  }
  const bad = reasonProblem(rules, reason);
  return bad ? `the reason is not one: ${bad}` : null;
}

const sum = (text) => createHash('sha256').update(text).digest('hex');
const sum12 = (text) => sum(text).slice(0, 12);
const logFile = (home) => join(home, '.himmel', 'log', 'composed-profiles.jsonl');

function write(home, prefix, file, value) {
  const text = `${JSON.stringify(value)}\n`;
  const dir = join(home, '.himmel', 'launch-profiles', `${prefix}${sum12(text)}`);
  mkdirSync(dir, { recursive: true });
  if (prefix) chmodSync(dir, 0o700);
  const out = join(dir, file);
  const tmp = `${out}.${process.pid}.new`;
  writeFileSync(tmp, text, { mode: 0o600 });
  renameSync(tmp, out);
  return out;
}

export function madeBefore(settings, home = homedir()) {
  const rows = readFileSync(logFile(home), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
  return rows.findLast((r) => r.settings === settings);
}

export function compose({ parts, reason, render = renderProfile, home = homedir(), by = process.env.CLAUDE_CODE_SESSION_ID ?? 'outside a session' }) {
  const log = logFile(home);
  const record = (row) => {
    mkdirSync(dirname(log), { recursive: true });
    appendFileSync(log, `${JSON.stringify({ at: new Date().toISOString(), by, parts, reason, ...row })}\n`, { mode: 0o600 });
  };
  const refuse = (why) => {
    record({ refused: why });
    return { refused: why };
  };
  const rules = JSON.parse(readFileSync(join(HERE, 'routing-table.json'), 'utf8')).reason_rules;
  const no = refusal(parts, reason, loadRegistry(), rules);
  if (no) return refuse(no);
  let made;
  try {
    made = render(parts.join(','));
    const wider = widerThanParts(made, parts.map((p) => render(p)));
    if (wider.length) return refuse(`more rights than its parts: ${wider.join('; ').slice(0, 400)}`);
  } catch (e) {
    return refuse(`cannot compose: ${String(e.stderr || e.message).trim().slice(0, 400)}`);
  }
  const joined = parts.join('-').replace(/[^A-Za-z0-9_-]/g, '-');
  const name = `x-${joined.length <= 50 ? joined : sum12(joined)}`;
  const settings = write(home, '', `${name}.json`, made.settings);
  const mcp = made.servers === null ? null : write(home, 'mcp-', `${name}.mcp.json`, { mcpServers: made.servers });
  record({ settings, mcp, rights: rightsOf(made) });
  return { name, settings, mcp, profile: parts.join(',') };
}

if (isMain(import.meta.url)) {
  const argv = process.argv.slice(2);
  const again = argv.length === 2 && argv[0] === '--again';
  if (!again && (argv.length !== 4 || argv[0] !== '--parts' || argv[2] !== '--reason')) {
    process.stderr.write('usage: compose-profile.mjs --parts <a,b,...> --reason <why> | --again <settings>\n');
    process.exit(2);
  }
  const asked = again ? madeBefore(argv[1]) : { parts: argv[1].split(','), reason: argv[3] };
  if (!asked) {
    process.stderr.write(`compose-profile: refused: no record of who made ${argv[1]}\n`);
    process.exit(1);
  }
  const done = compose({ parts: asked.parts, reason: asked.reason });
  if (done.refused) {
    process.stderr.write(`compose-profile: refused: ${done.refused}\n`);
    process.exit(1);
  }
  process.stdout.write(`settings ${done.settings}\nmcp ${done.mcp ?? '-'}\nprofile ${done.profile}\nname ${done.name}\n`);
}
