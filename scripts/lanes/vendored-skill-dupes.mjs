#!/usr/bin/env node
// vendored-skill-dupes.mjs — detect a lean-skills@himmel / upstream-plugin overlap.

import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join, dirname, resolve } from 'node:path';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { isMain } from '../lib/is-main.mjs';

const LOCAL = 'lean-skills@himmel';

const LOCAL_ONLY = ['context7-mcp'];

const SOURCES = [
  { id: 'superpowers@claude-plugins-official', repo: 'obra/superpowers', skills: null },
  { id: 'mattpocock-skills@claude-plugins-official', repo: 'mattpocock/skills', skills: ['grilling'] },
];

function settingsLayers(home, cwd, configDir) {
  const files = [join(configDir || join(home, '.claude'), 'settings.json')];
  const dirs = [];
  if (cwd) {
    let d = resolve(cwd);
    for (;;) {
      dirs.push(d);
      const parent = dirname(d);
      if (parent === d) break;
      d = parent;
    }
  }
  for (const d of dirs.reverse()) {
    files.push(join(d, '.claude', 'settings.json'), join(d, '.claude', 'settings.local.json'));
  }
  return files;
}

function effectiveEnabled(home, cwd, configDir) {
  const merged = new Map();
  for (const f of settingsLayers(home, cwd, configDir)) {
    if (!existsSync(f)) continue;
    let j;
    try { j = JSON.parse(readFileSync(f, 'utf8')); }
    catch (e) {
      const err = new Error(`vendored-skill-dupes: ${f} is unreadable/unparseable (${e?.message ?? e})`);
      err.code = 2;
      throw err;
    }
    const m = j?.enabledPlugins;
    if (m && typeof m === 'object' && !Array.isArray(m)) {
      for (const [k, v] of Object.entries(m)) merged.set(k, v === true);
    }
  }
  return merged;
}

function vendoredSkills(repoRoot) {
  const dir = join(repoRoot, 'marketplace', 'plugins', 'lean-skills', 'skills');
  if (!existsSync(dir)) return [];
  return readdirSync(dir, { withFileTypes: true })
    .filter((e) => e.isDirectory())
    .map((e) => e.name)
    .filter((name) => !LOCAL_ONLY.includes(name));
}

export function findOverlap({ home, cwd, configDir, repoRoot }) {
  const enabled = effectiveEnabled(home, cwd, configDir);
  if (enabled.get(LOCAL) !== true) return [];
  const local = new Set(vendoredSkills(repoRoot));
  const out = [];
  for (const src of SOURCES) {
    if (enabled.get(src.id) !== true) continue;
    const claimed = SOURCES.filter((s) => s !== src && s.skills).flatMap((s) => s.skills);
    const shared = [...local].filter((s) => (src.skills ? src.skills.includes(s) : !claimed.includes(s))).sort();
    if (shared.length) out.push({ plugin: src.id, repo: src.repo, skills: shared });
  }
  return out;
}

const thisFile = fileURLToPath(import.meta.url);
if (isMain(import.meta.url)) {
  if (['-h', '--help'].includes(process.argv[2])) {
    process.stdout.write(`vendored-skill-dupes.mjs - is an upstream plugin on beside the local copy of its skills?

usage: node vendored-skill-dupes.mjs [--json]

Both copies are then listed and cost context twice: keep the upstream plugin, it is the current one.
It reads the user settings and every .claude folder from the root down to the current directory; the
last one decides.

exit: 0 no overlap; 10 overlap; 1 the folder with the local skills cannot be listed;
      2 a settings file is unreadable (this help too, so it never reads as no overlap)
`);
    process.exit(2);
  }
  const home = process.env.VENDORED_DUPES_HOME !== undefined ? process.env.VENDORED_DUPES_HOME : homedir();
  const cwd = process.env.VENDORED_DUPES_CWD !== undefined ? process.env.VENDORED_DUPES_CWD : process.cwd();
  const configDir = process.env.VENDORED_DUPES_CONFIG_DIR !== undefined ? process.env.VENDORED_DUPES_CONFIG_DIR
    : (process.env.CLAUDE_CONFIG_DIR || '');
  const repoRoot = resolve(dirname(thisFile), '..', '..');
  let overlap;
  try {
    overlap = findOverlap({ home, cwd, configDir, repoRoot });
  } catch (e) {
    process.stderr.write(`${e.message}\n`);
    process.exit(e.code === 2 ? 2 : 1);
  }
  if (process.argv.includes('--json')) {
    process.stdout.write(`${JSON.stringify(overlap)}\n`);
  } else {
    for (const o of overlap) {
      process.stdout.write(
        `${o.plugin} is enabled alongside ${LOCAL}, which vendors ${o.skills.length} of its skills ` +
        `(${o.skills.join(', ')}) — both copies are listed. Prefer the upstream plugin (it is the ` +
        `live ${o.repo}; our copies are a frozen release snapshot) and drop those skills from the ` +
        `local vendor, or disable ${o.plugin}.\n`,
      );
    }
  }
  process.exit(overlap.length ? 10 : 0);
}
