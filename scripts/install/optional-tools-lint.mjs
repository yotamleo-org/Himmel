#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

export const REGISTRY = 'scripts/install/optional-tools.json';
const KINDS = ['plugins', 'skills', 'mcp'];

export function namedByRegistries({ claude, codex, agy }) {
  const names = { plugins: new Set(), skills: new Set(), mcp: new Set() };
  const add = (kind, list) => {
    for (const name of Array.isArray(list) ? list : Object.keys(list ?? {})) names[kind].add(name);
  };
  add('plugins', claude.catalog);
  add('plugins', claude.floor);
  add('plugins', claude.base);
  add('mcp', claude.mcpCatalog);
  add('mcp', agy.laneMcpServers);
  for (const p of Object.values(claude.profiles).filter(Boolean)) {
    for (const key of ['enable', 'drop', 'nativeDrop']) add('plugins', p[key]);
    add('mcp', p.mcpServers);
  }
  for (const p of [...Object.values(codex.profiles), ...Object.values(agy.profiles)]) {
    for (const key of ['mcpServers', 'optionalMcpServers', 'catalogMcpServers']) add('mcp', p[key]);
    for (const key of ['requireSkills', 'dropSkills', 'excludeSkills', 'skillAllow']) add('skills', p[key]);
    for (const key of ['localSkills', 'pinnedSkills']) {
      for (const unit of p[key] ?? []) add('skills', unit.include);
    }
    add('skills', (p.rootPinnedSkills ?? []).map((unit) => unit.name));
    add('plugins', p.excludePlugins);
  }
  return names;
}

function shapeErrors(registry) {
  const errors = [];
  const strings = (v) => Array.isArray(v) && v.every((s) => typeof s === 'string' && s !== '');
  const lists = (o) => o && KINDS.every((kind) => strings(o[kind]));
  if (registry?.schema !== 1) errors.push('bad-shape: schema must be 1');
  if (!lists(registry?.core)) errors.push('bad-shape: core needs plugins, skills and mcp lists');
  if (!strings(registry?.retiredCopies)) errors.push('bad-shape: retiredCopies must be a list');
  if (!Array.isArray(registry?.tools)) return [...errors, 'bad-shape: tools must be a list'];
  const ids = new Set();
  for (const tool of registry.tools) {
    const ok = tool && ['id', 'title', 'plain', 'category'].every((k) => typeof tool[k] === 'string' && tool[k] !== '')
      && strings(tool.detect?.path) && lists(tool.provides) && ['on', 'off'].includes(tool.default)
      && typeof tool.sendsDataOffMachine === 'boolean' && typeof tool.install?.kind === 'string';
    if (!ok) errors.push(`bad-shape: tool row ${tool?.id ?? '?'}`);
    else if (ids.has(tool.id) || tool.id === 'core') errors.push(`bad-shape: tool id ${tool.id} is used twice or reserved`);
    ids.add(tool?.id);
  }
  return errors;
}

function owners(registry) {
  const map = new Map();
  for (const [owner, provides] of [['core', registry.core], ...registry.tools.map((t) => [t.id, t.provides])]) {
    for (const kind of KINDS) {
      for (const name of provides[kind]) {
        const id = `${kind}:${name}`;
        map.set(id, [...(map.get(id) ?? []), owner]);
      }
    }
  }
  return map;
}

export function lintRegistry({ registry, base = null, named, marketplace = [], neededBy = [] }) {
  const errors = shapeErrors(registry);
  if (errors.length) return errors;
  const owned = owners(registry);
  const retired = new Set(registry.retiredCopies);

  for (const [id, who] of owned) {
    if (who.length > 1) errors.push(`duplicate-owner: ${id} is claimed by ${who.join(' and ')}`);
    if (retired.has(id)) errors.push(`retired-resurrected: ${id} is in retiredCopies and may never return`);
    const [kind, name] = [id.slice(0, id.indexOf(':')), id.slice(id.indexOf(':') + 1)];
    const inMarketplace = kind === 'plugins' && marketplace.some((m) => `${m}@himmel` === name);
    if (!named[kind].has(name) && !inMarketplace) errors.push(`unknown-name: ${id} is in no profile registry or marketplace entry`);
  }
  for (const kind of KINDS) {
    for (const name of named[kind]) {
      if (!owned.has(`${kind}:${name}`)) errors.push(`unclaimed: ${kind}:${name} is in no core list or tool row`);
    }
  }
  for (const name of neededBy) {
    if (!owned.has(`plugins:${name}`)) errors.push(`needed-by-unclaimed: plugins:${name} has neededBy in the settings template and no owner`);
  }

  if (!base) return errors;
  for (const [id, who] of owners(base)) {
    const now = owned.get(id);
    if (!now) {
      if (!retired.has(id)) errors.push(`removed-not-retired: ${id} left the registry and is not in retiredCopies`);
    } else if (!now.includes(who[0])) {
      errors.push(`owner-changed: ${id} moved from ${who[0]} to ${now.join(' and ')}; it needs a new copy id`);
    }
  }
  for (const id of base.retiredCopies ?? []) {
    if (!retired.has(id)) errors.push(`retired-shrunk: ${id} was dropped from retiredCopies`);
  }
  return errors;
}

function git(root, args) {
  return execFileSync('git', ['-C', root, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
}

export function baseRegistry(root, rev) {
  const commit = git(root, ['rev-parse', '--verify', `${rev}^{commit}`]).trim();
  if (!git(root, ['ls-tree', '--name-only', commit, '--', REGISTRY]).trim()) return null;
  return JSON.parse(git(root, ['show', `${commit}:${REGISTRY}`]));
}

export function autoBase(root) {
  const ok = (...args) => {
    try {
      git(root, args);
      return true;
    } catch {
      return false;
    }
  };
  if (ok('rev-parse', '--verify', 'origin/main^{commit}')) {
    return ok('merge-base', 'HEAD', 'origin/main') ? undefined : 'origin/main';
  }
  return ok('rev-parse', '--verify', 'HEAD^{commit}') ? 'HEAD' : null;
}

export function lintCheckout(root, baseRev) {
  const load = (path) => JSON.parse(readFileSync(join(root, path), 'utf8'));
  const rev = baseRev === undefined ? git(root, ['merge-base', 'HEAD', 'origin/main']).trim() : baseRev;
  return lintRegistry({
    registry: load(REGISTRY),
    base: rev === null ? null : baseRegistry(root, rev),
    named: namedByRegistries({
      claude: load('scripts/lanes/plugin-profiles.json'),
      codex: load('scripts/codex/codex-profiles.json'),
      agy: load('scripts/t3/antigravity-profiles.json'),
    }),
    marketplace: load('marketplace/.claude-plugin/marketplace.json').plugins.map((p) => p.name),
    neededBy: Object.entries(load('docs/setup/settings-template.json').onDemandPlugins ?? {})
      .filter(([, v]) => v?.neededBy)
      .map(([k]) => k),
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const args = process.argv.slice(2);
  const opts = { '--root': join(dirname(fileURLToPath(import.meta.url)), '..', '..'), '--base-rev': undefined };
  const auto = args[0] === '--auto-base';
  if (auto) args.shift();
  for (let i = 0; i < args.length; i += 2) {
    if (!Object.hasOwn(opts, args[i]) || args[i + 1] === undefined) {
      console.error('usage: optional-tools-lint.mjs [--auto-base] [--root <checkout>] [--base-rev <rev>]');
      process.exit(2);
    }
    opts[args[i]] = args[i + 1];
  }
  let errors;
  try {
    const root = resolve(opts['--root']);
    let rev = opts['--base-rev'];
    if (auto && rev === undefined) {
      rev = autoBase(root);
      if (rev !== undefined) console.error(`optional-tools-lint: no merge-base with origin/main; base is ${rev ?? 'none'}`);
    }
    errors = lintCheckout(root, rev);
  } catch (e) {
    console.error(`optional-tools-lint: cannot run: ${e.message}`);
    process.exit(2);
  }
  for (const error of errors) console.error(error);
  if (errors.length) process.exit(1);
  console.log('optional-tools-lint: ok');
}
