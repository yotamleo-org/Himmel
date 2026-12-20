import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { loadRegistry, resolveProfile } from '../plugin-profiles.mjs';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const REG_PATH = join(ROOT, 'scripts', 'lanes', 'plugin-profiles.json');
const REG = JSON.parse(readFileSync(REG_PATH, 'utf8'));
const MP = JSON.parse(readFileSync(join(ROOT, 'marketplace', '.claude-plugin', 'marketplace.json'), 'utf8'));
const AGY = JSON.parse(readFileSync(join(ROOT, 'scripts', 't3', 'antigravity-profiles.json'), 'utf8'));
const CODEX = JSON.parse(readFileSync(join(ROOT, 'scripts', 'codex', 'codex-profiles.json'), 'utf8'));
const PLUGIN = join(ROOT, 'marketplace', 'plugins', 'higgsfield-prompting');
const SKILL_DIR = join(PLUGIN, 'skills', 'higgsfield-prompting');
const ID = 'higgsfield-prompting@himmel';

test('higgsfield-prompting@himmel is enabled by design-imagegen and creative and no other profile, base or floor', () => {
  assert.ok(!REG.base.includes(ID), 'base would put it in every worker');
  assert.ok(!REG.floor.includes(ID), 'floor would put it in every worker');
  const on = Object.entries(REG.profiles).filter(([, p]) => (p?.enable ?? []).includes(ID)).map(([n]) => n);
  assert.deepEqual(on, ['design-imagegen', 'creative']);
  assert.ok(REG.catalog.includes(ID), 'catalog must list it so other profiles resolve it false');
});

test('resolver output lists it on for design-imagegen and creative and off for every other profile', () => {
  const registry = loadRegistry(REG_PATH);
  for (const name of Object.keys(REG.profiles).filter((n) => REG.profiles[n])) {
    const enabled = resolveProfile(registry, name, { installed: [] }).enabledPlugins[ID];
    assert.equal(enabled === true, ['design-imagegen', 'creative'].includes(name), `${name}: ${ID} = ${enabled}`);
  }
});

test('marketplace entry is a local MIT plugin with manifest and README', () => {
  const e = MP.plugins.find((x) => x.name === 'higgsfield-prompting');
  assert.ok(e, 'higgsfield-prompting missing from marketplace.json');
  assert.equal(e.source, './plugins/higgsfield-prompting');
  assert.equal(e.license, 'MIT');
  assert.ok(existsSync(PLUGIN), 'plugin dir missing');
  const pj = JSON.parse(readFileSync(join(PLUGIN, '.claude-plugin', 'plugin.json'), 'utf8'));
  assert.equal(pj.name, 'higgsfield-prompting');
  assert.equal(pj.version, '0.1.1');
  const readme = readFileSync(join(PLUGIN, 'README.md'), 'utf8');
  assert.match(readme, /plugin disable higgsfield-prompting@himmel/);
  assert.match(readme, /plugin uninstall higgsfield-prompting@himmel/);
});

test('SKILL.md and all per-model reference guides exist and link cleanly', () => {
  const skill = readFileSync(join(SKILL_DIR, 'SKILL.md'), 'utf8');
  assert.match(skill, /^name: higgsfield-prompting$/m);
  assert.ok(skill.includes('how-do-i-write-a-good-prompt'), 'cites Higgsfield Creator Hub guide');
  const refs = [
    'seedance.md',
    'kling.md',
    'magi-2.md',
    'happywan-wan.md',
    'cinema-studio-soul.md',
    'nano-banana.md',
    'other-models.md',
  ];
  for (const ref of refs) {
    assert.ok(skill.includes(`references/${ref}`), `SKILL.md links references/${ref}`);
    assert.ok(existsSync(join(SKILL_DIR, 'references', ref)), `references/${ref} exists`);
  }
});

test('Antigravity and Codex design/creative profiles wire higgsfield-prompting without duplicates', () => {
  for (const p of ['design', 'creative']) {
    const agy = AGY.profiles[p];
    assert.ok((agy.excludePlugins ?? []).includes(ID), `antigravity ${p} excludes ${ID} from plugin scan`);
    const local = (agy.localSkills ?? []).find((x) => x.path === 'marketplace/plugins/higgsfield-prompting/skills');
    assert.ok(local && local.include.includes('higgsfield-prompting'), `antigravity ${p} loads local skill`);
    assert.ok(CODEX.profiles[p].requireSkills.includes('higgsfield-prompting'), `codex ${p} requires higgsfield-prompting`);
  }
});

test('every profile that activates Higgsfield pairs it with higgsfield-prompting and its lane prompting skill', () => {
  for (const [name, p] of Object.entries(REG.profiles)) {
    if (!p) continue;
    const enabled = p.enable ?? [];
    if (enabled.includes('higgsfield-skills@himmel')) {
      assert.ok(enabled.includes(ID), `claude profile ${name} enables higgsfield-skills@himmel without ${ID}`);
    }
  }
  for (const [name, p] of Object.entries(AGY.profiles)) {
    if (!(p.fromProfiles ?? []).includes('design-imagegen')) continue;
    assert.ok((p.excludePlugins ?? []).includes(ID), `antigravity ${name} excludes ${ID} from plugin scan`);
    const locals = (p.localSkills ?? []).flatMap((x) => x.include ?? []);
    assert.ok(locals.includes('higgsfield-prompting'), `antigravity ${name} must load higgsfield-prompting`);
    assert.ok(locals.includes('gemini-prompting'), `antigravity ${name} must load gemini-prompting`);
  }
  for (const [name, p] of Object.entries(CODEX.profiles)) {
    const req = p.requireSkills ?? [];
    if (req.some((s) => s.startsWith('higgsfield-'))) {
      assert.ok(req.includes('higgsfield-prompting'), `codex ${name} requires higgsfield-* without higgsfield-prompting`);
      assert.ok(req.includes('gpt-prompting'), `codex ${name} must require gpt-prompting`);
      assert.ok((p.dropSkills ?? []).includes('gemini-prompting'), `codex ${name} must drop gemini-prompting`);
    }
  }
});

test('versioned Higgsfield model catalog stays in sync with plugin version and reference guides', () => {
  const cat = JSON.parse(readFileSync(join(ROOT, 'scripts', 'models', 'higgsfield-models.json'), 'utf8'));
  const pj = JSON.parse(readFileSync(join(PLUGIN, '.claude-plugin', 'plugin.json'), 'utf8'));
  assert.equal(cat.version, 1);
  assert.equal(cat.plugin_version, pj.version);
  assert.match(cat.synced_at, /^\d{4}-\d{2}-\d{2}$/);
  assert.match(cat.cli_version, /^\d+\.\d+\.\d+/);
  assert.ok(cat.models.length >= 50);
  const skillText = readFileSync(join(SKILL_DIR, 'SKILL.md'), 'utf8');
  for (const m of cat.models) {
    const refPath = join(SKILL_DIR, m.guide_ref);
    assert.ok(existsSync(refPath), `missing guide_ref ${m.guide_ref} for ${m.job_type}`);
    const refText = readFileSync(refPath, 'utf8');
    assert.ok(refText.includes(m.job_type) || skillText.includes(m.job_type), `${m.job_type} missing from ${m.guide_ref}`);
  }
});

test('the plugin ships no hooks, agents, commands, MCP servers or scripts', () => {
  for (const d of ['hooks', 'agents', 'commands', '.mcp.json', 'scripts']) {
    assert.ok(!existsSync(join(PLUGIN, d)), `${d} must not exist`);
  }
});
