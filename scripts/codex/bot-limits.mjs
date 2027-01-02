#!/usr/bin/env node
// Turns the limits of one Telegram bot run into a Codex home of its own, for dispatch-codex-exec.sh --bot-limits.
// Usage: bot-limits.mjs cwd <limits.json> | home <limits.json> <the user's Codex home> <new empty home> <Codex's program folder> [<more closed path>]...
// limits.json: {"cwd": folder, "closed": [paths], "write": [paths], "hosts": [names]}. "home" prints each closed path.
import { existsSync, readFileSync, realpathSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const KEYS = ['closed', 'cwd', 'hosts', 'write'];
const OFF = ['apps', 'browser_use', 'browser_use_external', 'browser_use_full_cdp_access', 'browser_annotation_api', 'in_app_browser', 'in_app_local_automation', 'computer_use',
  'image_generation', 'multi_agent', 'plugins', 'remote_plugin', 'plugin_sharing', 'tool_suggest', 'code_mode_host', 'skill_mcp_dependency_install', 'workspace_dependencies'];
const HOST = /^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*$/;
const q = JSON.stringify;

const refuse = (why) => {
  console.error(`bot-limits: ${why}`);
  process.exit(2);
};
const inside = (path, folder) => path === folder || path.startsWith(`${folder}/`);

function real(path) {
  if (typeof path !== 'string' || !/^\/[^"\\*?[\]{}\p{Cc}]+$/u.test(path) || path.split('/').includes('..')) refuse('a path of the limits is not a plain full path');
  if (!existsSync(path)) refuse(`a path of the limits does not exist: ${path}`);
  return realpathSync(path);
}

function readLimits(file) {
  let limits;
  try {
    limits = JSON.parse(readFileSync(file, 'utf8'));
  } catch (e) {
    refuse(`the limits cannot be read (${e.code ?? 'not JSON'})`);
  }
  if (limits === null || typeof limits !== 'object' || Object.keys(limits).sort().join() !== KEYS.join()) refuse(`the limits need exactly ${KEYS.join(', ')}`);
  for (const name of ['closed', 'hosts', 'write']) if (!Array.isArray(limits[name])) refuse(`${name} is not a list`);
  if (!limits.hosts.every((h) => typeof h === 'string' && HOST.test(h))) refuse('a host is not a plain name');
  const cwd = real(limits.cwd);
  if (!statSync(cwd).isDirectory()) refuse('cwd is not a folder');
  return { cwd, closed: limits.closed.map(real), write: limits.write.map(real), hosts: [...new Set(limits.hosts)] };
}

function refuseOverlap({ cwd, closed, write }) {
  for (const p of write) {
    if (closed.some((c) => inside(p, c) || inside(c, p))) refuse(`a path is closed and writable at once: ${p}`);
    if (inside(cwd, p)) refuse(`the folder the bot runs in would be writable: ${p}`);
  }
  if (closed.some((c) => inside(cwd, c))) refuse('the folder the bot runs in is closed');
}

function approvals(config) {
  const states = new Map();
  let at = null;
  for (const line of config.split(/\r?\n/)) {
    if (/^\s*\[/.test(line)) {
      const m = /^\s*\[hooks\.state\.(?:("(?:[^"\\]|\\.)*")|'([^']*)')\]\s*(?:#.*)?$/.exec(line);
      at = m ? (m[2] ?? JSON.parse(m[1])) : null;
      if (at !== null) states.set(at, {});
    } else if (at !== null) {
      const hash = /^\s*trusted_hash\s*=\s*"(sha256:[0-9a-f]{64})"/.exec(line);
      if (hash) states.get(at).hash = hash[1];
      if (/^\s*enabled\s*=\s*false\b/.test(line)) states.get(at).off = true;
    }
  }
  return states;
}

/** The user's own checks, with exactly the approvals the user gave; Codex compares each hash again. */
function carryChecks(userHome, home) {
  const own = join(userHome, 'hooks.json');
  const config = existsSync(join(userHome, 'config.toml')) ? readFileSync(join(userHome, 'config.toml'), 'utf8') : '';
  if (/^\s*\[\[?\s*hooks\s*(?:\.\s*(?!state\b)|\])/m.test(config)) refuse('your Codex has checks in config.toml, which the bot cannot take over; move them to hooks.json in the same folder');
  if (!existsSync(own)) return [];
  const text = readFileSync(own, 'utf8');
  let events;
  try {
    events = Object.entries(JSON.parse(text).hooks ?? {});
  } catch {
    refuse('the checks of your Codex (hooks.json) cannot be read');
  }
  const states = approvals(config);
  const names = [own, join(realpathSync(userHome), 'hooks.json')];
  const lines = [];
  for (const [event, groups] of events) {
    const label = event.replace(/([a-z])([A-Z])/g, '$1_$2').toLowerCase();
    groups.forEach((group, g) => (group.hooks ?? []).forEach((_, h) => {
      const state = names.map((n) => states.get(`${n}:${label}:${g}:${h}`)).find(Boolean) ?? {};
      if (!state.hash && !state.off) refuse('a check of your Codex is not approved yet; open Codex once and approve it');
      lines.push('', `[hooks.state.${q(`${join(home, 'hooks.json')}:${label}:${g}:${h}`)}]`, ...(state.hash ? [`trusted_hash = ${q(state.hash)}`] : []), ...(state.off ? ['enabled = false'] : []));
    }));
  }
  writeFileSync(join(home, 'hooks.json'), text, { mode: 0o600 });
  return lines;
}

const [verb, file, userHome, home, program, ...more] = process.argv.slice(2);
if (!file || !(verb === 'cwd' || (verb === 'home' && program))) refuse('usage: bot-limits.mjs cwd <limits.json> | home <limits.json> <user home> <new home> <program folder> [<closed path>]...');
const limits = readLimits(file);
if (verb === 'cwd') {
  console.log(limits.cwd);
} else {
  limits.closed = [...new Set([...limits.closed, ...[userHome, home, ...more].filter((p) => existsSync(p)).map(real)])];
  refuseOverlap(limits);
  const programs = real(program);
  const net = limits.hosts.length > 0;
  const lines = [
    'approval_policy = "never"', 'web_search = "disabled"', 'default_permissions = "himmel-bot"', '',
    '[features]', 'hooks = true', `network_proxy = ${net}`, ...OFF.map((f) => `${f} = false`), '',
    `[projects.${q(limits.cwd)}]`, 'trust_level = "untrusted"', '',
    '[shell_environment_policy]', 'inherit = "core"', '',
    '[permissions.himmel-bot.filesystem]', '":root" = "read"', ...limits.closed.map((p) => `${q(p)} = "deny"`), ...limits.write.map((p) => `${q(p)} = "write"`), ...(limits.closed.some((c) => inside(programs, c)) ? [`${q(programs)} = "read"`] : []), '',
    '[permissions.himmel-bot.network]', `enabled = ${net}`,
    ...(net ? ['', '[permissions.himmel-bot.network.domains]', ...limits.hosts.map((h) => `${q(h)} = "allow"`)] : []),
    ...carryChecks(userHome, home),
  ];
  writeFileSync(join(home, 'config.toml'), `${lines.join('\n')}\n`, { mode: 0o600 });
  console.log(limits.closed.join('\n'));
}
