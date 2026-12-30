#!/usr/bin/env node
// compose-profile.mjs --parts <a,b,...> --reason <why>
import { appendFileSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadRegistry, NON_ADDITIVE_PROFILES } from './plugin-profiles.mjs';
import { reasonProblem } from './route.mjs';
import { isMain } from '../lib/is-main.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
export const NEVER_PARTS = [...NON_ADDITIVE_PROFILES, 'signer', 'auditor', 'user', 't3-relay', 'telegram'];
const LISTING_ONLY = new Set(['skillListingBudgetFraction', 'skillOverrides']);

export function renderProfile(name) {
  const run = (...args) => execFileSync(process.execPath, [join(HERE, 'plugin-profiles.mjs'), name, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  const mcp = run('--mcp-config');
  return { settings: JSON.parse(run()), servers: mcp ? JSON.parse(mcp).mcpServers : null };
}

export function rightsOf({ settings, servers }) {
  const has = [];
  const keeps = [];
  for (const [key, value] of Object.entries(settings)) {
    if (LISTING_ONLY.has(key)) continue;
    if (key === 'enabledPlugins') has.push(...Object.entries(value).filter(([, on]) => on).map(([id]) => `plugin ${id}`));
    else if (key === 'disableWorkflows' && value === true) keeps.push('disableWorkflows');
    else if (key === 'permissions' && Object.keys(value).every((k) => k === 'allow' || k === 'deny')) {
      has.push(...(value.allow ?? []).map((r) => `allow ${r}`));
      keeps.push(...(value.deny ?? []).map((r) => `deny ${r}`));
    } else if (key === 'autoMode') {
      for (const [k, rows] of Object.entries(value)) has.push(...rows.map((r) => `autoMode.${k} ${r}`));
    } else throw new Error(`a setting this program does not know: ${key}`);
  }
  if (servers === null) has.push("the user's own tool servers");
  else has.push(...Object.entries(servers).map(([n, def]) => `server ${n} ${JSON.stringify(def)}`));
  return { has, keeps };
}

export function widerThanParts(made, parts) {
  const out = rightsOf(made);
  const each = parts.map(rightsOf);
  const has = new Set(each.flatMap((r) => r.has));
  const keeps = new Set(out.keeps);
  return [
    ...out.has.filter((x) => !has.has(x)),
    ...[...new Set(each.flatMap((r) => r.keeps))].filter((x) => !keeps.has(x)).map((x) => `loses ${x}`),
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

function write(file, value) {
  writeFileSync(`${file}.new`, `${JSON.stringify(value)}\n`, { mode: 0o600 });
  renameSync(`${file}.new`, file);
}

export function compose({ parts, reason, render = renderProfile, home = homedir(), by = process.env.CLAUDE_CODE_SESSION_ID ?? 'outside a session' }) {
  const log = join(home, '.himmel', 'log', 'composed-profiles.jsonl');
  const record = (row) => {
    mkdirSync(dirname(log), { recursive: true });
    appendFileSync(log, `${JSON.stringify({ at: new Date().toISOString(), by, parts, reason, ...row })}\n`);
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
  const hash = createHash('sha256').update(JSON.stringify(made)).digest('hex').slice(0, 12);
  const dir = join(home, '.himmel', 'launch-profiles', hash);
  mkdirSync(dir, { recursive: true });
  const joined = parts.join('-').replace(/[^A-Za-z0-9_-]/g, '-');
  const name = `x-${joined.length <= 50 ? joined : hash}`;
  const settings = join(dir, `${name}.json`);
  write(settings, made.settings);
  const mcp = made.servers === null ? null : join(dir, `${name}.mcp.json`);
  if (mcp) write(mcp, { mcpServers: made.servers });
  record({ settings, mcp, rights: rightsOf(made) });
  return { name, settings, mcp, profile: parts.join(',') };
}

if (isMain(import.meta.url)) {
  const argv = process.argv.slice(2);
  if (argv.length !== 4 || argv[0] !== '--parts' || argv[2] !== '--reason') {
    process.stderr.write('usage: compose-profile.mjs --parts <a,b,...> --reason <why>\n');
    process.exit(2);
  }
  const done = compose({ parts: argv[1].split(','), reason: argv[3] });
  if (done.refused) {
    process.stderr.write(`compose-profile: refused: ${done.refused}\n`);
    process.exit(1);
  }
  process.stdout.write(`settings ${done.settings}\nmcp ${done.mcp ?? '-'}\nprofile ${done.profile}\nname ${done.name}\n`);
}
