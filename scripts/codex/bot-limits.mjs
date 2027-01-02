#!/usr/bin/env node
// Turns the limits of one Telegram bot run into a Codex home of its own, for dispatch-codex-exec.sh --bot-limits.
// Usage: bot-limits.mjs cwd <limits.json> | home <limits.json> <the user's Codex home> <new empty home> <Codex's program folder> [<more closed path>]...
// limits.json: {"cwd": folder, "closed": [paths], "write": [paths], "hosts": [names]}. "home" prints each closed path
// and reads the approved checks ("<check> <hash>" per line) from its input.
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

function plain(path) {
  if (typeof path !== 'string' || !/^\/[^"\\*?[\]{}\p{Cc}]+$/u.test(path) || path.split('/').includes('..')) refuse('a path of the limits is not a plain full path');
  return path;
}

function real(path) {
  if (!existsSync(plain(path))) refuse(`a path of the limits does not exist: ${path}`);
  const target = realpathSync(path);
  if (target === '/') refuse('a path of the limits is the whole disk');
  return plain(target);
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
  return { cwd, closed: limits.closed.map(real), write: [...new Set(limits.write.map(real))], hosts: [...new Set(limits.hosts)] };
}

function refuseOverlap({ cwd, closed, write }) {
  for (const p of write) {
    if (closed.some((c) => inside(p, c) || inside(c, p))) refuse(`a path is closed and writable at once: ${p}`);
    if (inside(cwd, p)) refuse(`the folder the bot runs in would be writable: ${p}`);
  }
  if (closed.some((c) => inside(cwd, c))) refuse('the folder the bot runs in is closed');
}

/** The approvals of the user's checks, which dispatch-codex-exec.sh compared with the checks, for the place the copy stands at. */
function carryChecks(userHome, home) {
  const config = existsSync(join(userHome, 'config.toml')) ? readFileSync(join(userHome, 'config.toml'), 'utf8') : '';
  if (/^\s*(?:\[\[?\s*["']?hooks["']?\s*(?:\.\s*(?!["']?state\b)|\])|["']?hooks["']?\s*(?:\.|=\s*\{))/m.test(config)) {
    refuse('your Codex has checks in config.toml, which the bot cannot take over; move them to hooks.json in the same folder');
  }
  const own = join(realpathSync(home), 'hooks.json');
  return readFileSync(0, 'utf8').split('\n').filter(Boolean).flatMap((line) => {
    const [id, hash] = line.split(' ');
    return ['', `[hooks.state.${q(`${own}:${id}`)}]`, `trusted_hash = ${q(hash)}`];
  });
}

const [verb, file, userHome, home, program, ...more] = process.argv.slice(2);
if (!file || !(verb === 'cwd' || (verb === 'home' && program))) refuse('usage: bot-limits.mjs cwd <limits.json> | home <limits.json> <user home> <new home> <program folder> [<closed path>]...');
const limits = readLimits(file);
if (verb === 'cwd') {
  console.log(limits.cwd);
} else {
  const programs = real(program);
  const userFolder = existsSync(userHome) ? realpathSync(userHome) : userHome;
  if (programs === userFolder || limits.closed.some((c) => c !== userFolder && inside(programs, c))) refuse('the program of Codex lies in a closed folder');
  limits.closed = [...new Set([...limits.closed, ...[userHome, home, ...more].filter((p) => existsSync(p)).map(real)])];
  refuseOverlap(limits);
  const net = limits.hosts.length > 0;
  const lines = [
    'approval_policy = "never"', 'web_search = "disabled"', 'default_permissions = "himmel-bot"', '',
    '[features]', 'hooks = true', `network_proxy = ${net}`, ...OFF.map((f) => `${f} = false`), '',
    `[projects.${q(limits.cwd)}]`, 'trust_level = "untrusted"', '',
    '[shell_environment_policy]', 'inherit = "core"', '',
    '[permissions.himmel-bot.filesystem]', '":root" = "read"', ...limits.closed.map((p) => `${q(p)} = "deny"`), ...limits.write.map((p) => `${q(p)} = "write"`), ...(inside(programs, userFolder) ? [`${q(programs)} = "read"`] : []), '',
    '[permissions.himmel-bot.network]', `enabled = ${net}`,
    ...(net ? ['', '[permissions.himmel-bot.network.domains]', ...limits.hosts.map((h) => `${q(h)} = "allow"`)] : []),
    ...carryChecks(userHome, home),
  ];
  writeFileSync(join(home, 'config.toml'), `${lines.join('\n')}\n`, { mode: 0o600 });
  console.log(limits.closed.join('\n'));
}
