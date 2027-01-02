#!/usr/bin/env node
// rights-compare.mjs [--registry <f>] [--before <f>] [--antigravity <f>] [--plugins <dir>]
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadRegistry, resolveProfile, mcpServersForProfile } from './plugin-profiles.mjs';
import { isMain } from '../lib/is-main.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const INERT = new Set(['$schema', 'name', 'version', 'description', 'author', 'homepage', 'repository', 'license', 'keywords', 'displayName', 'category', 'tags', 'source', 'strict', 'skills', 'commands', 'agents', 'outputStyles']);
const SERVER_KEYS = { mcpServers: '.mcp.json', lspServers: '.lsp.json' };
const SETTINGS_KEYS = new Set(['enabledPlugins', 'permissions', 'disableWorkflows', 'syncClaudeAiSkills', 'autoMode', 'env', 'hooks']);
const AGY_KEYS = new Set(['purpose', 'uiProfile', 'generated', 'resolve', 'fromProfiles', 'allowPluginSkills', 'excludePlugins', 'excludeSkills', 'localSkills', 'pinnedSkills', 'rootPinnedSkills', 'skillAllow', 'mcpServers', 'optionalMcpServers', 'catalogMcpServers', 'mcpEnv', 't3Entry', 'replacedBy']);
const AGY_GUARDED = new Set(['chief', 'worker']);

const sorted = (v) => (Array.isArray(v) ? v.map(sorted)
  : v !== null && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sorted(v[k])])) : v);
const canon = (v) => JSON.stringify(sorted(v));
const readJson = (f) => JSON.parse(readFileSync(f, 'utf8'));

function hookRights(add, label, doc) {
  for (const [event, groups] of Object.entries(doc?.hooks ?? doc ?? {})) {
    if (!Array.isArray(groups)) throw new Error(`${label}: hooks event ${event} is not a list`);
    for (const group of groups) add(`hook ${label} ${event} ${canon(group)}`);
  }
}

function declared(root, value) {
  return [value].flat().map((v) => (typeof v === 'string' ? readJson(join(root, v)) : v));
}

function serverRights(add, id, key, doc) {
  for (const [name, def] of Object.entries(doc[key] ?? doc)) add(`server ${id} ${name} ${canon(def)}`);
}

function headerRights(add, id, root) {
  for (const e of readdirSync(root, { recursive: true, withFileTypes: true })) {
    if (!e.isFile() || !e.name.endsWith('.md')) continue;
    const file = join(e.parentPath ?? e.path, e.name);
    const head = /^---\r?\n([\s\S]*?)\r?\n---/.exec(readFileSync(file, 'utf8'));
    if (!head) continue;
    const lines = head[1].split(/\r?\n/);
    lines.forEach((line, i) => {
      const key = /^(["']?)(allowed-tools|hooks)\1\s*:/.exec(line)?.[2];
      if (!key) return;
      let end = i + 1;
      while (end < lines.length && /^(\s|-|$)/.test(lines[end])) end++;
      add(`${key === 'hooks' ? 'hook' : 'grant'} ${id} ${relative(root, file)} ${lines.slice(i, end).map((l) => l.trim()).join(' ')}`);
    });
  }
}

export function pluginRights(id, plugins) {
  const rows = readJson(join(plugins, 'installed_plugins.json')).plugins?.[id];
  const root = (rows?.find((r) => r.scope === 'user') ?? rows?.[0])?.installPath;
  if (!root || !existsSync(root)) throw new Error(`plugin ${id} is not installed, so what it brings cannot be read`);
  const [name, market] = id.split('@');
  const markets = join(plugins, 'known_marketplaces.json');
  const location = existsSync(markets) ? readJson(markets)[market]?.installLocation : undefined;
  const listed = location ? readJson(join(location, '.claude-plugin', 'marketplace.json')).plugins.find((p) => p.name === name) : undefined;
  const manifestFile = join(root, '.claude-plugin', 'plugin.json');
  const manifest = existsSync(manifestFile) ? readJson(manifestFile) : {};
  const out = new Set();
  const add = (r) => out.add(r);
  for (const source of [manifest, listed ?? {}]) {
    for (const [key, value] of Object.entries(source)) {
      if (INERT.has(key)) continue;
      if (key === 'hooks') declared(root, value).forEach((d) => hookRights(add, id, d));
      else if (key in SERVER_KEYS) declared(root, value).forEach((d) => serverRights(add, id, key, d));
      else if (key === 'monitors' || key === 'settings') add(`${key} ${id} ${canon(value)}`);
      else throw new Error(`plugin ${id} has a manifest field this program does not know: ${key}`);
    }
  }
  for (const [key, file] of Object.entries(SERVER_KEYS)) {
    if (existsSync(join(root, file))) serverRights(add, id, key, readJson(join(root, file)));
  }
  if (existsSync(join(root, 'hooks', 'hooks.json'))) hookRights(add, id, readJson(join(root, 'hooks', 'hooks.json')));
  if (existsSync(join(root, 'settings.json'))) add(`settings ${id} ${canon(readJson(join(root, 'settings.json')))}`);
  if (existsSync(join(root, 'monitors'))) add(`monitors ${id}`);
  headerRights(add, id, root);
  return out;
}

export function workerExempt(script = join(HERE, '..', 't3', 'provider-instances.sh')) {
  const list = /^MARK_EXEMPT='(\[[^']*\])'$/m.exec(readFileSync(script, 'utf8'))?.[1];
  if (!list) throw new Error(`no MARK_EXEMPT list in ${script}`);
  return new Set(JSON.parse(list));
}

function claudeRights(registry, name, ctx) {
  const settings = resolveProfile(registry, name, { lane: 'native' }) ?? { enabledPlugins: {} };
  const has = new Set();
  const limits = new Set();
  const hooks = new Set();
  for (const key of Object.keys(settings)) if (!SETTINGS_KEYS.has(key)) throw new Error(`profile ${name} renders a setting this program does not know: ${key}`);
  for (const [key, rules] of Object.entries(settings.permissions ?? {})) {
    if (key !== 'allow' && key !== 'deny') throw new Error(`profile ${name} renders permissions.${key}, which this program does not know`);
    for (const rule of rules) (key === 'allow' ? has : limits).add(`${key} ${rule}`);
  }
  if (settings.disableWorkflows) limits.add('disableWorkflows');
  if (settings.syncClaudeAiSkills === false) limits.add("the account's skills off");
  if (!ctx.exempt.has(name)) limits.add('worker mark');
  for (const [key, rows] of Object.entries(settings.autoMode ?? {})) for (const row of rows) has.add(`autoMode.${key} ${row}`);
  for (const [key, value] of Object.entries(settings.env ?? {})) has.add(`env ${key}=${value}`);
  hookRights((r) => hooks.add(r), 'settings', settings.hooks);
  for (const [id, on] of Object.entries(settings.enabledPlugins)) {
    if (!on) continue;
    if (!ctx.cache.has(id)) ctx.cache.set(id, pluginRights(id, ctx.plugins));
    for (const r of ctx.cache.get(id)) (r.startsWith('hook ') ? hooks : has).add(r);
  }
  const servers = mcpServersForProfile(registry, name);
  if (servers === undefined) has.add("the user's own tool servers (no strict list)");
  for (const s of servers ?? []) has.add(`server list ${s} ${canon(registry.mcpCatalog?.[s] ?? null)}`);
  return { has, limits, hooks };
}

export function claudeWider(from, fromName, to, toName, ctx) {
  const r = claudeRights(from, fromName, ctx);
  const t = claudeRights(to, toName, ctx);
  return [
    ...[...t.has].filter((x) => !r.has.has(x)),
    ...[...r.limits].filter((x) => !t.limits.has(x)).map((x) => `loses ${x}`),
    ...[...t.hooks].filter((x) => !r.hooks.has(x)),
    ...[...r.hooks].filter((x) => !t.hooks.has(x)).map((x) => `loses ${x}`),
  ];
}

export function agyWider(registry, fromName, toName) {
  const rights = (name) => {
    const p = registry.profiles[name];
    for (const key of Object.keys(p)) if (!AGY_KEYS.has(key)) throw new Error(`Antigravity profile ${name} has a field this program does not know: ${key}`);
    return new Set([
      ...Object.entries(p.mcpServers ?? {}).map(([n, def]) => `server ${n} ${canon(def)}`),
      ...[...(p.catalogMcpServers ?? []), ...(p.optionalMcpServers ?? [])].map((n) => `server ${n}`),
      ...Object.entries(p.mcpEnv ?? {}).map(([n, env]) => `server env ${n} ${canon(env)}`),
    ]);
  };
  const r = rights(fromName);
  const out = [...rights(toName)].filter((x) => !r.has(x));
  if (AGY_GUARDED.has(fromName) && !AGY_GUARDED.has(toName)) out.push('loses the workflow guards in every folder');
  if (fromName !== 'chief' && toName === 'chief') out.push('the chief environment');
  return out;
}

export function compare({ registry, before, antigravity, plugins, exempt = workerExempt() }) {
  const ctx = { plugins, exempt, cache: new Map() };
  const rows = [];
  const target = (profiles, name) => {
    const to = profiles[name].replacedBy;
    if (!profiles[to] || profiles[to].t3Entry === false) throw new Error(`${name}: replacedBy ${to} names no entry`);
    return to;
  };
  for (const [name, spec] of Object.entries(registry.profiles)) {
    if (!spec?.replacedBy) continue;
    const to = target(registry.profiles, name);
    const from = before?.profiles[name] ? before : registry;
    rows.push({ from: name, to, wider: claudeWider(from, name, registry, to, ctx) });
  }
  for (const [name, spec] of Object.entries(before?.profiles ?? {})) {
    if (!spec || !registry.profiles[name] || registry.profiles[name].t3Entry === false) continue;
    rows.push({ from: `${name} (before)`, to: name, wider: claudeWider(before, name, registry, name, ctx) });
  }
  for (const [name, spec] of Object.entries(antigravity?.profiles ?? {})) {
    if (!spec.replacedBy) continue;
    const to = target(antigravity.profiles, name);
    rows.push({ from: `antigravity ${name}`, to, wider: agyWider(antigravity, name, to) });
  }
  return rows;
}

if (isMain(import.meta.url)) {
  try {
    const opts = { registry: join(HERE, 'plugin-profiles.json'), antigravity: join(HERE, '..', 't3', 'antigravity-profiles.json'), plugins: join(process.env.CLAUDE_CONFIG_DIR || join(homedir(), '.claude'), 'plugins') };
    const argv = process.argv.slice(2);
    for (let i = 0; i < argv.length; i += 2) {
      const key = argv[i].slice(2);
      if (!['registry', 'before', 'antigravity', 'plugins'].includes(key) || argv[i + 1] === undefined) throw new Error(`usage: rights-compare.mjs [--registry <f>] [--before <f>] [--antigravity <f>] [--plugins <dir>] (got '${argv[i]}')`);
      opts[key] = argv[i + 1];
    }
    const rows = compare({
      registry: loadRegistry(opts.registry),
      before: opts.before ? loadRegistry(opts.before) : undefined,
      antigravity: readJson(opts.antigravity),
      plugins: opts.plugins,
    });
    for (const { from, to, wider } of rows) {
      process.stdout.write(`${wider.length ? 'WIDER' : 'OK'} ${from} -> ${to}\n`);
      for (const right of wider) process.stdout.write(`  + ${right.slice(0, 200)}\n`);
    }
    const bad = rows.filter((r) => r.wider.length).length;
    process.stdout.write(`rights-compare: ${rows.length} compared, ${bad} wider\n`);
    process.exit(bad ? 1 : 0);
  } catch (e) {
    process.stderr.write(`rights-compare: cannot tell: ${e?.message ?? e}\n`);
    process.exit(2);
  }
}
