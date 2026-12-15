// scripts/lanes/tests/skill-listing.test.mjs
// Per-profile skillOverrides (non-plugin skills name-only) and a
// computed skillListingBudgetFraction. Pure functions + the resolver hook; no
// live claude spawn (the measured half lives in profile-context-probe.mjs).
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync, symlinkSync } from 'node:fs';
import { scanCommandTrees } from '../skill-cost.mjs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  skillListingSettings, DEFAULT_FRACTION, MAX_FRACTION, BUILTIN_SKILL_NAMES, hiddenSkillsFor,
} from '../skill-listing.mjs';
import { resolveProfile, loadListingLib, loadRegistry } from '../plugin-profiles.mjs';

await loadListingLib();

const plugin = (name, routing, p = name) => ({
  scope: 'plugin-skills', name, countedRoutingChars: routing, chars: name.length + 2 + routing,
  path: `/h/.claude/plugins/cache/himmel/${p}/1.0/skills/${name}/SKILL.md`,
});
const user = (name, routing = 300) => ({ scope: 'user-skills', name, countedRoutingChars: routing, chars: name.length + 2 + routing, path: `/h/.claude/skills/${name}/SKILL.md` });
const cmd = (name) => ({ scope: 'project-commands', name, countedRoutingChars: 80, chars: name.length + 82, path: `/r/.claude/commands/${name}.md` });

test('skillOverrides: every non-plugin skill and command is name-only, plugin skills are not listed', () => {
  const s = skillListingSettings({
    entries: [user('find-docs'), cmd('worktree'), plugin('impeccable', 400)],
    enabledIds: ['impeccable@himmel'], requiredIds: ['impeccable@himmel'],
  });
  assert.equal(s.skillOverrides['find-docs'], 'name-only');
  assert.equal(s.skillOverrides.worktree, 'name-only');
  assert.equal(Object.hasOwn(s.skillOverrides, 'impeccable'), false);
  assert.equal(s.skillOverrides['update-config'], 'name-only');
  assert.ok(BUILTIN_SKILL_NAMES.includes('update-config'));
});

test('fraction: sized on the UNSHRUNK enabled plugin skills (overrides do not help plugin skills), floor 0.01, 3 decimals', () => {
  const big = [plugin('a', 4000, 'p1'), plugin('b', 4000, 'p1'), plugin('c', 4000, 'p2')];
  const s = skillListingSettings({ entries: big, enabledIds: ['p1@himmel', 'p2@himmel'], requiredIds: ['p1@himmel'] });
  assert.ok(s.skillListingBudgetFraction > 0.015 && s.skillListingBudgetFraction < 0.03, String(s.skillListingBudgetFraction));
  assert.equal(s.skillListingBudgetFraction, Math.ceil(s.skillListingBudgetFraction * 1000) / 1000);
  const small = skillListingSettings({ entries: [plugin('a', 10, 'p1')], enabledIds: ['p1@himmel'], requiredIds: ['p1@himmel'] });
  assert.ok(small.skillListingBudgetFraction >= DEFAULT_FRACTION && small.skillListingBudgetFraction < 0.02);
});

test('fraction: skills of a plugin that is NOT enabled in the profile do not count', () => {
  const entries = [plugin('a', 4000, 'p1'), plugin('z', 40000, 'other')];
  const s = skillListingSettings({ entries, enabledIds: ['p1@himmel'], requiredIds: ['p1@himmel'] });
  assert.ok(s.skillListingBudgetFraction < 0.03, String(s.skillListingBudgetFraction));
});

test('fraction above the 0.05 sanity cap is refused, not emitted', () => {
  const entries = Array.from({ length: 20 }, (_, i) => plugin(`s${i}`, 1500, 'p1'));
  assert.equal(MAX_FRACTION, 0.05);
  assert.throws(() => skillListingSettings({ entries, enabledIds: ['p1@himmel'], requiredIds: ['p1@himmel'], window: 200000 / 2 }), /exceeds the 0\.05 sanity cap/);
});

test('fraction: a skill DIRECTORY named like an enabled plugin does not count toward that plugin', () => {
  const decoy = { ...plugin('p1', 40000, 'other'), path: '/h/.claude/plugins/cache/himmel/other/1.0/skills/p1/SKILL.md' };
  const s = skillListingSettings({ entries: [plugin('a', 10, 'p1'), decoy], enabledIds: ['p1@himmel'], requiredIds: ['p1@himmel'] });
  assert.ok(s.skillListingBudgetFraction < 0.02, String(s.skillListingBudgetFraction));
});

const tmpDirs = [];
after(() => { for (const d of tmpDirs) rmSync(d, { recursive: true, force: true }); });
const mkConfigDir = (trees) => {
  const dir = mkdtempSync(join(tmpdir(), 'skill-listing-'));
  tmpDirs.push(dir);
  mkdirSync(join(dir, 'skills'), { recursive: true });
  for (const [tree, files] of Object.entries(trees)) {
    mkdirSync(join(dir, 'skills', tree, 'commands'), { recursive: true });
    for (const [f, body] of Object.entries(files)) writeFileSync(join(dir, 'skills', tree, 'commands', f), body);
  }
  return dir;
};
const bigCmds = Object.fromEntries(Array.from({ length: 40 }, (_, i) => [`c${i}.md`, `---\ndescription: ${'x'.repeat(600)}\n---\nbody\n`]));
const base = { entries: [plugin('a', 10, 'p1')], enabledIds: ['p1@himmel'], requiredIds: ['p1@himmel'] };

test('reserve: scanned command trees raise the fraction above the fixed-constant result', () => {
  const scanned = skillListingSettings({ ...base, configDir: mkConfigDir({ big: bigCmds }) });
  const fixed = skillListingSettings(base);
  assert.ok(scanned.skillListingBudgetFraction > fixed.skillListingBudgetFraction, `${scanned.skillListingBudgetFraction} vs ${fixed.skillListingBudgetFraction}`);
});

test('reserve: an empty skills dir shrinks the reserve below the fixed constant', () => {
  const none = skillListingSettings({ ...base, configDir: mkConfigDir({}) });
  assert.ok(none.skillListingBudgetFraction < skillListingSettings(base).skillListingBudgetFraction);
});

test('reserve: an unscannable configDir falls back to the fixed constant', () => {
  assert.deepEqual(skillListingSettings({ ...base, configDir: '/nonexistent/claude-config-4060' }), skillListingSettings(base));
});

const selfLoop = (t, dir) => {
  try {
    if (process.env.SKILL_LISTING_FORCE_EPERM) throw Object.assign(new Error('forced'), { code: 'EPERM' });
    symlinkSync('loop.md', join(dir, 'skills', 't', 'commands', 'loop.md'));
    return true;
  } catch (e) {
    if (e.code !== 'EPERM') throw e;
    t.skip('symlinkSync EPERM (no symlink privilege on this host)');
    return false;
  }
};

test('scanCommandTrees: a skipped (ELOOP) command path lands in the caller\'s skipped array, entries still returned', (t) => {
  const dir = mkConfigDir({ t: { 'ok.md': '---\ndescription: d\n---\nbody\n' } });
  if (!selfLoop(t, dir)) return;
  const skipped = [];
  const entries = scanCommandTrees(dir, skipped);
  assert.deepEqual(entries.map((e) => e.name), ['ok']);
  assert.equal(skipped.length, 1);
  assert.equal(skipped[0].code, 'ELOOP');
});

test('reserve: a skipped command path is warned about on stderr, not silently dropped', (t) => {
  const dir = mkConfigDir({ t: { 'ok.md': 'x\n' } });
  if (!selfLoop(t, dir)) return;
  const lines = [];
  const orig = process.stderr.write;
  process.stderr.write = (s) => { lines.push(String(s)); return true; };
  try { skillListingSettings({ ...base, configDir: dir }); } finally { process.stderr.write = orig; }
  assert.match(lines.join(''), /skill-listing: .*ELOOP.*loop\.md/);
});

test('no required plugins: nothing emitted', () => {
  assert.deepEqual(skillListingSettings({ entries: [user('x')], enabledIds: [], requiredIds: [] }), {});
});

const registry = {
  floor: [], base: [], catalog: ['lean-skills@himmel', 'frontend-design@claude-plugins-official'], gateAllow: [],
  profiles: { user: { enable: ['lean-skills@himmel'] }, bare: { enable: [] } },
};

test('hiddenSkills: the chief hides the skills it never invokes as user-invocable-only, other roles hide none', () => {
  const s = skillListingSettings({
    entries: [user('find-docs')], enabledIds: ['impeccable@himmel'], requiredIds: ['impeccable@himmel'],
    hiddenSkills: hiddenSkillsFor('chief'),
  });
  for (const name of ['artifact-design', 'pptx', 'simplify']) assert.equal(s.skillOverrides[name], 'user-invocable-only', name);
  assert.equal(s.skillOverrides['find-docs'], 'name-only');
  assert.deepEqual(hiddenSkillsFor('worker-impl'), []);
});

test('resolveProfile: opts.skillEntries adds skillOverrides + budget fraction to a profile with required plugins', () => {
  const r = resolveProfile(registry, 'user', { skillEntries: [user('find-docs'), plugin('brainstorming', 200, 'lean-skills')] });
  assert.equal(r.skillOverrides['find-docs'], 'name-only');
  assert.equal(typeof r.skillListingBudgetFraction, 'number');
  assert.equal(r.enabledPlugins['lean-skills@himmel'], true);
});

test('resolveProfile: without opts.skillEntries the output is unchanged (goldens stay byte-identical)', () => {
  const r = resolveProfile(registry, 'user', {});
  assert.deepEqual(Object.keys(r), ['enabledPlugins', 'permissions']);
});

test('resolveProfile: a profile with no required plugins (bare) gets no overrides', () => {
  const r = resolveProfile(registry, 'bare', { skillEntries: [user('find-docs')] });
  assert.deepEqual(Object.keys(r), ['enabledPlugins', 'permissions'], 'no skillOverrides; permissions is the default Artifact deny');
});

const scopedListingFixture = () => {
  const configDir = mkConfigDir({});
  const cwd = join(configDir, 'checkout');
  mkdirSync(cwd);
  const plugins = {};
  for (const [id, scope, projectPath, name] of [
    ['p1@himmel', 'user', undefined, 'user-runtime'],
    ['lean-skills@himmel', 'project', cwd, 'x'.repeat(300)],
    ['foreign@himmel', 'project', join(configDir, 'other-checkout'), 'y'.repeat(1500)],
  ]) {
    const installPath = join(configDir, 'plugins', id);
    mkdirSync(join(installPath, '.claude-plugin'), { recursive: true });
    writeFileSync(join(installPath, '.claude-plugin', 'plugin.json'), JSON.stringify({ name }));
    plugins[id] = [{ scope, projectPath, installPath }];
  }
  writeFileSync(join(configDir, 'plugins', 'installed_plugins.json'), JSON.stringify({ plugins }));
  const entries = ['p1', 'lean-skills', 'foreign'].flatMap((p) =>
    Array.from({ length: 8 }, (_, i) => plugin(`s${i}`, 1000, p)));
  return { configDir, cwd, entries };
};

test('fraction: cwd includes the matching project runtime name but excludes foreign installs', () => {
  const fixture = scopedListingFixture();
  const args = { ...fixture, enabledIds: ['p1@himmel', 'lean-skills@himmel', 'foreign@himmel'], requiredIds: ['lean-skills@himmel'] };
  const current = skillListingSettings(args).skillListingBudgetFraction;
  const userOnly = skillListingSettings({ ...args, cwd: undefined }).skillListingBudgetFraction;
  assert.ok(current > userOnly, `${current} vs ${userOnly}`);
  assert.equal(skillListingSettings({ ...args, cwd: join(fixture.configDir, 'unrelated') }).skillListingBudgetFraction, userOnly);
});

test('resolveProfile: forwards cwd to the project-scoped listing calculation', () => {
  const fixture = scopedListingFixture();
  const args = { configDir: fixture.configDir, cwd: fixture.cwd, skillEntries: fixture.entries };
  const current = resolveProfile(registry, 'user', args).skillListingBudgetFraction;
  const userOnly = resolveProfile(registry, 'user', { ...args, cwd: undefined }).skillListingBudgetFraction;
  assert.ok(current > userOnly, `${current} vs ${userOnly}`);
});

test('fraction: a plugin listed under a longer manifest name costs more than under its entry name', () => {
  const entries = Array.from({ length: 4 }, (_, i) => plugin(`s${i}`, 1000, 'p1'));
  const base = { entries, enabledIds: ['p1@himmel'], requiredIds: ['p1@himmel'] };
  const same = skillListingSettings(base).skillListingBudgetFraction;
  const longer = skillListingSettings({ ...base, runtimeNames: new Map([['p1@himmel', 'x'.repeat(300)]]) }).skillListingBudgetFraction;
  assert.ok(longer > same, `${longer} vs ${same}`);
});

const bigEntries = Array.from({ length: 20 }, (_, i) => plugin(`s${i}`, 2500, 'lean-skills'));
const regWindow = (contextMode) => ({ ...registry, profiles: { ...registry.profiles, user: { enable: ['lean-skills@himmel'], contextMode, ...(contextMode === '1m' ? { autocompact: 1000000 } : {}) } } });

test('resolveProfile: a 1m contextMode profile sizes the fraction against 1_000_000', () => {
  const r = resolveProfile(regWindow('1m'), 'user', { skillEntries: bigEntries });
  assert.ok(r.skillListingBudgetFraction > 0.01 && r.skillListingBudgetFraction < 0.02, String(r.skillListingBudgetFraction));
});

test('resolveProfile: the same listing on a standard profile still trips the 0.05 cap', () => {
  assert.throws(() => resolveProfile(regWindow('standard'), 'user', { skillEntries: bigEntries }), /exceeds the 0\.05 sanity cap/);
});

test('skillListingSettings: no window passed defaults to 200k', () => {
  assert.throws(() => skillListingSettings({ entries: bigEntries, enabledIds: ['lean-skills@himmel'], requiredIds: ['lean-skills@himmel'] }), /exceeds the 0\.05 sanity cap/);
});

const uiWindow = (uiProfile) => ({ ...registry, profiles: { ...registry.profiles, user: { enable: ['lean-skills@himmel'], contextMode: 'standard', contextBudget: 55000, autocompact: 200000, ...(uiProfile ? { uiProfile } : {}) } } });

test('resolveProfile: a standard uiProfile sizes the fraction against the 1_000_000 model window, which autocompact 200000 does not shrink', () => {
  const r = resolveProfile(uiWindow(true), 'user', { skillEntries: bigEntries });
  assert.ok(r.skillListingBudgetFraction > 0.01 && r.skillListingBudgetFraction < 0.02, String(r.skillListingBudgetFraction));
  assert.throws(() => resolveProfile(uiWindow(false), 'user', { skillEntries: bigEntries }), /exceeds the 0\.05 sanity cap/);
});

test('real registry: UI profiles size on 1m, non-UI profiles keep the 200k denominator', () => {
  const reg = loadRegistry();
  const configDir = mkConfigDir({});
  const entries = [];
  for (const id of reg.catalog) {
    const [name, market] = id.split('@');
    for (const i of [0, 1]) {
      const skill = `${name}-s${i}`;
      const dir = join(configDir, 'plugins', 'cache', market, name, '1.0.0', 'skills', skill);
      mkdirSync(dir, { recursive: true });
      const path = join(dir, 'SKILL.md');
      writeFileSync(path, `---\nname: ${skill}\n---\n`);
      entries.push({ scope: 'plugin-skills', name: skill, countedRoutingChars: 1500, chars: skill.length + 1502, path });
    }
  }
  const fraction = (name) => resolveProfile(reg, name, { skillEntries: entries, configDir }).skillListingBudgetFraction;
  for (const [name, want] of [['design', 0.012], ['design,design-motion', 0.017], ['design,design-reference', 0.017]]) {
    assert.equal(fraction(name), want, name);
    const enabledIds = Object.entries(resolveProfile(reg, name).enabledPlugins).filter(([, on]) => on).map(([id]) => id);
    assert.throws(() => skillListingSettings({ entries, configDir, enabledIds, requiredIds: enabledIds }), /exceeds the 0\.05 sanity cap/, name);
  }
  for (const [name, want] of [['user', 0.029], ['chief', 0.013], ['worker-impl', 0.014], ['worker-docs', 0.018], ['worker-eval', 0.014], ['worker-bus', 0.014], ['maintainer-hooks', 0.014], ['console-judge', 0.014]]) {
    assert.equal(fraction(name), want, name);
  }
});
