// scripts/lanes/tests/resolve.test.mjs
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { delimiter } from 'node:path';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { BASH_BIN } from './lib/resolve-bash.mjs';
import { resolveLanes, resolveLaneInventory, formatCodexHealth, buildCtx, fmtCtx, formatContextAnnotation, formatQuotaAnnotation, mergeLocalOverlay, unknownOverlayKeys } from '../resolve.mjs';
import { applyLaneOverride, applyProfileAllowlist, writeProfileAllowlist } from '../set-lane-override.mjs';

const TEST_DIR = dirname(fileURLToPath(import.meta.url));
const policyHome = makeTmpDir('lanes-policy-home-');
process.env.HOME = policyHome;
process.env.HIMMEL_POLICY_FOLLOWS_HOME = '1';
process.env.HIMMEL_LANE_POLICY_PATH = join(policyHome, 'lane-policy.json');
const RESOLVER = join(TEST_DIR, '..', 'resolve.mjs');
const REG = JSON.parse(readFileSync(join(TEST_DIR, '..', 'lanes.json'), 'utf8'));
const ctx = (o = {}) => ({ env: o.env ?? {}, pathHas: (c) => (o.paths ?? []).includes(c), installed: o.installed ?? {} });

test('bare machine (no keys, no optional CLIs) → only the 4 Claude tiers', () => {
  const ids = resolveLanes(REG, ctx()).map((l) => l.id);
  assert.deepEqual(ids, ['haiku', 'sonnet', 'opus', 'fable']);
});
test('dropped glm lane never resolves, even with ZAI_API_KEY set', () => {
  assert.ok(!resolveLanes(REG, ctx({ env: { ZAI_API_KEY: 'k' } })).some((l) => l.id === 'glm'));
});
test('retired glm-subagent wrapper lane is absent from the registry', () => {
  assert.ok(!REG.lanes.some((l) => l.id === 'glm-subagent'));
});
test('paid Codex lane describes the default panel model and effort', () => {
  const panel = JSON.parse(readFileSync(join(TEST_DIR, '../../cr/critics.json'), 'utf8')).panel;
  const critic = panel.find(member => member.slug === 'codex');
  const lane = resolveLanes(REG, ctx({ env: { CR_PROFILE: 'paid' } })).find(l => l.id === 'codex');
  assert.ok(lane.bestFor.includes(`${critic.model} at effort ${critic.effort}`), lane.bestFor);
});

test('codex lane keys off CR_PROFILE=paid', () => {
  assert.ok(resolveLanes(REG, ctx({ env: { CR_PROFILE: 'free,paid' } })).some((l) => l.id === 'codex'));
  assert.ok(!resolveLanes(REG, ctx({ env: { CR_PROFILE: 'free' } })).some((l) => l.id === 'codex'));
});
test('gemini lane is DE-LISTED (deprecated + out of budget, 2026-07-06) — never resolves even with the CLI on PATH', () => {
  assert.ok(!resolveLanes(REG, ctx({ paths: ['gemini'] })).some((l) => l.id === 'gemini'));
});
test('codex-exec lane keys off the codex CLI on PATH', () => {
  assert.ok(resolveLanes(REG, ctx({ paths: ['codex'] })).some((l) => l.id === 'codex-exec'));
  assert.ok(!resolveLanes(REG, ctx()).some((l) => l.id === 'codex-exec'));
});
test('hermes-critics lane keys off the resolved install', () => {
  assert.ok(resolveLanes(REG, ctx({ installed: { hermes: true } })).some((l) => l.id === 'hermes-critics'));
  assert.ok(!resolveLanes(REG, ctx()).some((l) => l.id === 'hermes-critics'));
});
test('free-bank CLI lanes (copilot/agy/ollama) resolve via PATH', () => {
  const onPath = resolveLanes(REG, ctx({ paths: ['copilot', 'agy', 'ollama'] })).map((l) => l.id);
  for (const id of ['copilot-cli', 'antigravity-t3', 'ollama-local', 'ollama-cloud']) {
    assert.ok(onPath.includes(id), `${id} should resolve with its CLI on PATH`);
    assert.ok(!resolveLanes(REG, ctx()).some((l) => l.id === id), `${id} should not resolve on a bare machine`);
  }
});
test('T3 thread lanes resolve without headless dispatch recipes', () => {
  const lanes = resolveLanes(REG, ctx({ paths: ['agy', 'codex'] }));
  for (const id of ['antigravity-t3', 'codex-t3']) {
    const lane = lanes.find((l) => l.id === id);
    assert.ok(lane, `${id} resolves`);
    assert.equal(lane.class, 't3-thread');
    assert.equal(lane.dispatch, undefined);
  }
  assert.ok(!REG.lanes.some((l) => l.id === 'antigravity-cli'));
  const gemini = REG.lanes.find((l) => l.id === 'antigravity-t3');
  const models = Object.fromEntries(gemini.models.map((m) => [m.id, m]));
  assert.equal(models['gemini-4-neon'].model_class, 'deep');
  assert.equal(models['gemini-4-carbon'].model_class, 'deep');
  assert.equal(models['gemini-helium'].model_class, 'standard');
  assert.equal(models['gemini-4-hydrogen'].model_class, 'none', 'superseded by gemini-helium');
  for (const id of ['gemini-4-argon', 'gemini-3.8-flash']) {
    assert.equal(models[id], undefined, `${id} is retired from consumer Antigravity/T3`);
  }
  const orchestratorIds = ['gemini-pro-orchestrator-neon', 'gemini-pro-orchestrator', 'gemini-pro-orchestrator-argon'];
  const geminiIds = ['gemini-4-neon', 'gemini-4-carbon', 'gemini-helium', ...orchestratorIds];
  const claudeIds = ['claude-opus-5-5', 'claude-sonnet-5-5'];
  for (const id of [...geminiIds, ...claudeIds]) assert.ok(models[id], `${id} is on the antigravity-t3 lane`);
  for (const id of [...geminiIds, ...claudeIds]) {
    if (!['gemini-4-neon', 'gemini-4-carbon', 'gemini-helium', ...claudeIds].includes(id)) assert.equal(models[id].model_class, 'none', `${id} tier stays unmeasured`);
    assert.deepEqual(models[id].quota.accessPaths, [{ kind: 'subscription', windows: ['5h', 'weekly'] }], `${id} names its measured windows`);
  }
  for (const id of orchestratorIds) assert.equal(models[id].efforts, undefined, `${id} has a fixed effort: no efforts list`);
  const bankOf = (id) => models[id].quota.bank;
  assert.equal(new Set(geminiIds.map(bankOf)).size, 1, 'every Gemini model draws the one Gemini group');
  assert.equal(new Set(claudeIds.map(bankOf)).size, 1, 'both Claude models draw the one Claude and GPT group');
  assert.notEqual(bankOf('gemini-4-neon'), bankOf('claude-opus-5-5'), 'the Claude pool is not the Gemini pool');
  assert.deepEqual(models['claude-opus-5-5'].efforts, ['low', 'medium', 'high']);
  assert.deepEqual(gemini.effort_map, { knob: 'thought_level', values: { low: 'low', medium: 'medium', high: 'high', xhigh: 'xhigh' } });
  assert.equal(gemini.thought_level, undefined, 'the effort map is the one home of the thought levels');
  assert.equal(gemini.provider, 'google-antigravity');
  assert.doesNotMatch(gemini.bestFor, /matrix-DENIED for vault corpora/);
  assert.match(gemini.bestFor, /lane-calibration\.md#gemini-4-on-the-t3-antigravity-lane/);
  assert.deepEqual(REG.lanes.find((l) => l.id === 'codex-t3').models.map(({ id }) => id), [
    'gpt-6.3-astra', 'gpt-6.2-sol', 'gpt-6.2-astra',
    'gpt-6.1-sol', 'gpt-6.1-terra',
    'gpt-6-sol', 'gpt-6-astra', 'gpt-6-luna',
  ]);
});
test('LN1 antigravity-t3-design row: t3-thread, no models/quota/dispatch, instance from antigravity-profiles.sh --list', () => {
  for (const laneId of ['antigravity-t3-design', 'antigravity-t3-creative']) {
    assert.ok(resolveLanes(REG, ctx({ paths: ['agy'] })).some((l) => l.id === laneId), `${laneId} resolves with agy on PATH`);
    assert.ok(!resolveLanes(REG, ctx()).some((l) => l.id === laneId), `${laneId} does not resolve without agy`);
    const row = REG.lanes.find((l) => l.id === laneId);
    assert.equal(row.class, 't3-thread');
    for (const key of ['models', 'quota', 'dispatch', 'effort_map', 'provider', 'laneOf']) {
      assert.equal(row[key], undefined, `${laneId} carries no ${key}`);
    }
  }
  const row = REG.lanes.find((l) => l.id === 'antigravity-t3-design');
  const creativeRow = REG.lanes.find((l) => l.id === 'antigravity-t3-creative');
  const bin = makeTmpDir('lanes-ln1-bin-');
  writeFileSync(join(bin, 'agy'), '#!/bin/sh\n');
  chmodSync(join(bin, 'agy'), 0o755);
  const text = execFileSync(process.execPath, [RESOLVER], {
    encoding: 'utf8',
    env: { ...process.env, LANES_REGISTRY: join(TEST_DIR, '..', 'lanes.json'), PATH: `${bin}${delimiter}${process.env.PATH}` },
  });
  const line = text.split('\n').find((l) => l.startsWith(`- ${row.label} `));
  assert.ok(line, 'the designer row renders in /lanes text');
  assert.ok(line.includes('[t3 instance: antigravity_design]'), line);
  const creativeLine = text.split('\n').find((l) => l.startsWith(`- ${creativeRow.label} `));
  assert.ok(creativeLine && creativeLine.includes('[t3 instance: antigravity_creative]'), creativeLine);
  const home = makeTmpDir('lanes-ln1-home-');
  const listed = spawnSync(BASH_BIN, [join(TEST_DIR, '..', '..', 't3', 'antigravity-profiles.sh'), '--list'], {
    encoding: 'utf8',
    env: { PATH: process.env.PATH, HOME: home },
  });
  assert.equal(listed.status, 0, listed.stderr);
  for (const r of [row, creativeRow]) {
    const m = /^antigravity_(.+)$/.exec(r.t3Instance ?? '');
    assert.ok(m, `t3Instance is antigravity_<p>: ${r.t3Instance}`);
    assert.ok(listed.stdout.split('\n').includes(m[1]), `--list prints ${m[1]}`);
  }
});
test('LN1b codex-t3-design / codex-t3-creative rows: t3-thread, no models/quota/dispatch, listed with their t3 instance', () => {
  for (const [laneId, instance] of [['codex-t3-design', 'codex_design'], ['codex-t3-creative', 'codex_creative']]) {
    assert.ok(resolveLanes(REG, ctx({ paths: ['codex'] })).some((l) => l.id === laneId), `${laneId} resolves with codex on PATH`);
    assert.ok(!resolveLanes(REG, ctx()).some((l) => l.id === laneId), `${laneId} does not resolve without codex`);
    const row = REG.lanes.find((l) => l.id === laneId);
    assert.equal(row.class, 't3-thread');
    assert.equal(row.t3Instance, instance);
    assert.match(row.bestFor, /GPT-6\.3 Astra/);
    for (const key of ['models', 'quota', 'dispatch', 'effort_map', 'provider', 'laneOf']) {
      assert.equal(row[key], undefined, `${laneId} carries no ${key}`);
    }
  }
  const bin = makeTmpDir('lanes-ln1b-bin-');
  writeFileSync(join(bin, 'codex'), '#!/bin/sh\n');
  chmodSync(join(bin, 'codex'), 0o755);
  const text = execFileSync(process.execPath, [RESOLVER], {
    encoding: 'utf8',
    env: { ...process.env, LANES_REGISTRY: join(TEST_DIR, '..', 'lanes.json'), PATH: `${bin}${delimiter}${process.env.PATH}` },
  });
  for (const instance of ['codex_design', 'codex_creative']) {
    assert.ok(text.split('\n').some((l) => l.includes(`[t3 instance: ${instance}]`)), `/lanes text lists ${instance}`);
  }
});
test('buildCtx pathHas does a real PATH lookup (follow-through)', () => {
  const bin = makeTmpDir('lanes-bin-');
  writeFileSync(join(bin, 'copilot.cmd'), '@echo off\n');
  writeFileSync(join(bin, 'agy'), '#!/bin/sh\n');
  const repo = makeTmpDir('lanes-repo-');
  const { pathHas } = buildCtx(repo, { HOME: repo, PATH: bin });
  assert.equal(pathHas('agy'), true, 'bare name should resolve');
  assert.equal(pathHas('copilot'), false, 'the bare name only, not .cmd');
  assert.equal(pathHas('missing-cli'), false);
});
test('buildCtx reads a behaviour key from himmel.conf: process env > himmel.conf.local > himmel.conf > .env', () => {
  const repo = makeTmpDir('lanes-repo-');
  const home = makeTmpDir('lanes-home-');
  mkdirSync(join(home, '.himmel'));
  const conf = join(home, '.himmel', 'himmel.conf');
  writeFileSync(join(repo, '.env'), 'CR_PROFILE=from-dotenv\nZAI_API_KEY=k\n');
  assert.equal(buildCtx(repo, { HOME: home }).env.CR_PROFILE, 'from-dotenv', 'legacy .env still read');
  writeFileSync(conf, 'CR_PROFILE=from-conf\n');
  assert.equal(buildCtx(repo, { HOME: home }).env.CR_PROFILE, 'from-conf', 'himmel.conf over .env');
  assert.equal(buildCtx(repo, { HOME: home }).env.ZAI_API_KEY, 'k', 'a .env-only key is untouched');
  writeFileSync(`${conf}.local`, 'CR_PROFILE=from-local\n');
  assert.equal(buildCtx(repo, { HOME: home }).env.CR_PROFILE, 'from-local', 'himmel.conf.local over himmel.conf');
  assert.equal(buildCtx(repo, { HOME: home, CR_PROFILE: 'from-proc' }).env.CR_PROFILE, 'from-proc', 'process env wins');
  writeFileSync(`${conf}.local`, 'CR_PROFILE=\n');
  assert.equal(buildCtx(repo, { HOME: home }).env.CR_PROFILE, 'from-conf', 'an empty conf line reads as unset');
  assert.equal(buildCtx(repo, { HOME: home, CR_PROFILE: '' }).env.CR_PROFILE, 'from-conf', 'an empty process value reads as unset, as in load_dotenv');
});
test('buildCtx preserves the Jira URL across config migration without serving a config token', () => {
  const repo = makeTmpDir('lanes-jira-repo-');
  const home = makeTmpDir('lanes-jira-home-');
  mkdirSync(join(home, '.himmel'));
  const conf = join(home, '.himmel', 'himmel.conf');
  writeFileSync(join(repo, '.env'), 'JIRA_BASE_URL=https://legacy.example.invalid\nJIRA_API_TOKEN=fixture-token\n');
  assert.equal(buildCtx(repo, { HOME: home }).env.JIRA_BASE_URL, 'https://legacy.example.invalid');
  writeFileSync(conf, 'JIRA_BASE_URL=https://config.example.invalid\nJIRA_API_TOKEN=planted\n');
  assert.equal(buildCtx(repo, { HOME: home }).env.JIRA_BASE_URL, 'https://config.example.invalid');
  assert.equal(buildCtx(repo, { HOME: home }).env.JIRA_API_TOKEN, 'fixture-token');
  writeFileSync(join(repo, '.env'), '');
  assert.equal(buildCtx(repo, { HOME: home }).env.JIRA_BASE_URL, 'https://config.example.invalid', 'URL survives removal of legacy line');
  assert.equal(buildCtx(repo, { HOME: home }).env.JIRA_API_TOKEN, undefined, 'config token is ignored');
  writeFileSync(`${conf}.local`, 'JIRA_BASE_URL=https://local.example.invalid\n');
  assert.equal(buildCtx(repo, { HOME: home }).env.JIRA_BASE_URL, 'https://local.example.invalid');
  assert.equal(buildCtx(repo, { HOME: home, JIRA_BASE_URL: 'https://process.example.invalid' }).env.JIRA_BASE_URL,
    'https://process.example.invalid');
});
test('buildCtx reads only the behaviour keys from himmel.conf, as load_dotenv does', () => {
  const repo = makeTmpDir('lanes-repo-');
  const home = makeTmpDir('lanes-home-');
  mkdirSync(join(home, '.himmel'));
  writeFileSync(join(home, '.himmel', 'himmel.conf'), 'ZAI_API_KEY=leaked\nCR_REQUIRE_CROSS_MODEL=0\nCR_PROFILE=from-conf\n');
  const { env } = buildCtx(repo, { HOME: home });
  assert.equal(env.ZAI_API_KEY, undefined, 'a secret key in himmel.conf is not read');
  assert.equal(env.CR_REQUIRE_CROSS_MODEL, undefined, 'a policy key in himmel.conf is not read');
  assert.equal(env.CR_PROFILE, 'from-conf', 'a behaviour key is read');
});
test('buildCtx reads every config key of the shared key list from himmel.conf, not only a short copy', () => {
  const repo = makeTmpDir('lanes-repo-');
  const home = makeTmpDir('lanes-home-');
  mkdirSync(join(home, '.himmel'));
  writeFileSync(join(home, '.himmel', 'himmel.conf'), 'JIRA_EMAIL=ops@example.invalid\nSNYK_ORG_ID=org-1\nFIRECRAWL_BASE_URL=https://fc.example.invalid\n');
  const { env } = buildCtx(repo, { HOME: home });
  assert.equal(env.JIRA_EMAIL, 'ops@example.invalid', 'a config key outside the old short list is read');
  assert.equal(env.SNYK_ORG_ID, 'org-1');
  assert.equal(env.FIRECRAWL_BASE_URL, undefined, 'an env-only key in himmel.conf is not read');
});
test('buildCtx installed.hermes accepts only a real interpreter, matching resolve-hermes-py.sh', () => {
  const repo = makeTmpDir('lanes-repo-');
  const home = makeTmpDir('lanes-hermes-');
  const dir = join(home, 'a-directory');
  mkdirSync(dir);
  assert.equal(buildCtx(repo, { HOME: home, HERMES_PY: dir, HERMES_HOME: home }).installed.hermes, false,
    'a directory is not an interpreter');

  const plain = join(home, 'not-executable');
  writeFileSync(plain, 'x');
  chmodSync(plain, 0o644);
  assert.equal(buildCtx(repo, { HOME: home, HERMES_PY: plain, HERMES_HOME: home }).installed.hermes, false,
    'a non-executable file is not an interpreter');

  const real = join(home, 'python');
  writeFileSync(real, '#!/bin/sh');
  chmodSync(real, 0o755);
  assert.equal(buildCtx(repo, { HOME: home, HERMES_PY: real, HERMES_HOME: home }).installed.hermes, true,
    'an executable regular file is an interpreter');

  assert.equal(buildCtx(repo, { HOME: home, HERMES_HOME: home }).installed.hermes, false,
    'no HERMES_PY and no venv under HERMES_HOME means the lane is unavailable');

  const bin = makeTmpDir('lanes-shim-');
  for (const nm of ['hermes', 'hermes-agent']) {
    writeFileSync(join(bin, nm), 'shim');
    chmodSync(join(bin, nm), 0o755);
  }
  const shimEnv = { HOME: home, PATH: bin, HERMES_HOME: makeTmpDir('lanes-empty-') };
  const shimCtx = buildCtx(repo, shimEnv);
  assert.equal(shimCtx.pathHas('hermes'), true, 'fixture must really put a shim on PATH');
  assert.equal(shimCtx.installed.hermes, false, 'a PATH shim is not an interpreter');
});
test('buildCtx installed.hermes accepts a PM-managed install (.hermes/bin/hermes launcher, no venv)', () => {
  const repo = makeTmpDir('lanes-repo-');
  const home = makeTmpDir('lanes-hermes-pm-');
  const bin = join(home, 'hermes-agent', '.hermes', 'bin');
  mkdirSync(bin, { recursive: true });
  assert.equal(buildCtx(repo, { HOME: home, HERMES_HOME: home }).installed.hermes, false, 'no launcher yet');
  const launcher = join(bin, 'hermes');
  writeFileSync(launcher, `#!/bin/sh\necho '${JSON.stringify([process.execPath, 'run'])}'\n`);
  chmodSync(launcher, 0o755);
  assert.equal(buildCtx(repo, { HOME: home, HERMES_HOME: home }).installed.hermes, true,
    'resolve-hermes-py.sh resolves through the launcher, so the lane is available');
  writeFileSync(launcher, `#!/bin/sh\necho '${JSON.stringify([join(home, 'gone', 'python3'), 'run'])}'\n`);
  assert.equal(buildCtx(repo, { HOME: home, HERMES_HOME: home }).installed.hermes, false,
    'a launcher whose runtime interpreter is gone, with no venv, is not installed (resolver would exit 1)');
});
test('every "installed" probe names a tool buildCtx actually populates (lockstep guard)', () => {
  const ctxDir = makeTmpDir('lanes-ctx-');
  const populated = Object.keys(buildCtx(ctxDir, { HOME: ctxDir }).installed);
  for (const l of REG.lanes) {
    if (l.probe?.kind !== 'installed') continue;
    assert.ok(populated.includes(l.probe.tool),
      `${l.id}: probe tool "${l.probe.tool}" is not populated by buildCtx (${populated.join(', ')}) — it can never resolve; use kind "path" or extend buildCtx`);
  }
});
test('registry is valid JSON with the required per-lane keys', () => {
  for (const l of REG.lanes) for (const k of ['id', 'label', 'class', 'probe']) assert.ok(k in l, `${l.id ?? '?'} missing ${k}`);
});
test('malformed/empty registry → [] (the ?? [] guard, no throw)', () => {
  assert.deepEqual(resolveLanes({}, ctx()), []);
  assert.deepEqual(resolveLanes({ lanes: [] }, ctx()), []);
});

test('profile allowlist narrows optional lanes but keeps Claude tiers and real probes', () => {
  const registry = {
    profileAllowlist: ['selected'],
    lanes: [
      { id: 'core', class: 'claude-tier', probe: { kind: 'always' } },
      { id: 'selected', class: 'impl', probe: { kind: 'path', cli: 'selected' } },
      { id: 'declined', class: 'impl', probe: { kind: 'path', cli: 'declined' } },
      { id: 'selected-but-absent', class: 'impl', probe: { kind: 'path', cli: 'missing' } },
    ],
  };
  const c = ctx({ paths: ['selected', 'declined'] });
  assert.deepEqual(resolveLanes(registry, c).map((l) => l.id), ['core', 'selected']);
  assert.deepEqual(
    resolveLaneInventory(registry, c)
      .filter((row) => row.suppressedByProfile)
      .map((row) => row.lane.id),
    ['declined'],
  );
  assert.ok(!resolveLaneInventory(registry, c).some((row) => row.lane.id === 'selected-but-absent'),
    'allowlisting an absent lane must never force it present');
});

test('profile allowlist scope leaves lanes outside the wizard-owned subset on their real probes', () => {
  const registry = {
    profileAllowlist: ['selected'],
    profileAllowlistScope: ['selected', 'declined'],
    lanes: [
      { id: 'selected', class: 'impl', probe: { kind: 'always' } },
      { id: 'declined', class: 'impl', probe: { kind: 'always' } },
      { id: 'outside-wizard', class: 'impl', probe: { kind: 'always' } },
    ],
  };
  assert.deepEqual(resolveLanes(registry, ctx()).map((l) => l.id), ['selected', 'outside-wizard']);
  assert.deepEqual(
    resolveLaneInventory(registry, ctx())
      .filter((row) => row.suppressedByProfile)
      .map((row) => row.lane.id),
    ['declined'],
  );
});

const noneInstall = (lanes) => ({
  profileAllowlist: [],
  profileAllowlistScope: ['codex-exec', 'hermes-oneshot'],
  lanes,
});
const suppressedIds = (registry) => resolveLaneInventory(registry, ctx())
  .filter((row) => row.suppressedByProfile).map((row) => row.lane.id);

test('(a): a NEW profile-managed lane added after install stays suppressed', () => {
  const registry = noneInstall([
    { id: 'codex-exec', class: 'impl', profileManaged: true, probe: { kind: 'always' } },
    { id: 'brand-new-lane', class: 'impl', profileManaged: true, probe: { kind: 'always' } },
  ]);
  assert.deepEqual(resolveLanes(registry, ctx()).map((l) => l.id), []);
  assert.deepEqual(suppressedIds(registry), ['codex-exec', 'brand-new-lane']);
});
test('(b): a RENAMED profile-managed lane stays suppressed', () => {
  const registry = noneInstall([
    { id: 'codex-exec-v2', class: 'impl', profileManaged: true, probe: { kind: 'always' } },
  ]);
  assert.deepEqual(resolveLanes(registry, ctx()).map((l) => l.id), []);
});
test('(c): an allowlisted profile-managed lane stays routable', () => {
  const registry = {
    ...noneInstall([
      { id: 'codex-exec', class: 'impl', profileManaged: true, probe: { kind: 'always' } },
      { id: 'brand-new-lane', class: 'impl', profileManaged: true, probe: { kind: 'always' } },
    ]),
    profileAllowlist: ['codex-exec'],
  };
  assert.deepEqual(resolveLanes(registry, ctx()).map((l) => l.id), ['codex-exec']);
});
test('(d): an unmarked lane outside the scope is unaffected', () => {
  const registry = noneInstall([
    { id: 'unmarked', class: 'impl', probe: { kind: 'always' } },
    { id: 'explicit-false', class: 'impl', profileManaged: false, probe: { kind: 'always' } },
  ]);
  assert.deepEqual(resolveLanes(registry, ctx()).map((l) => l.id), ['unmarked', 'explicit-false']);
});
test('a malformed marker fails CLOSED; unmarked Claude tiers are never constrained', () => {
  const registry = noneInstall([
    { id: 'str', class: 'impl', profileManaged: 'false', probe: { kind: 'always' } },
    { id: 'num', class: 'impl', profileManaged: 0, probe: { kind: 'always' } },
    { id: 'nul', class: 'impl', profileManaged: null, probe: { kind: 'always' } },
    { id: 'tier', class: 'claude-tier', probe: { kind: 'always' } },
  ]);
  assert.deepEqual(resolveLanes(registry, ctx()).map((l) => l.id), ['tier']);
});
test('every lane the wizard offers carries the profileManaged marker in lanes.json', () => {
  const { V1_LANES } = createRequire(import.meta.url)('../../himmelctl/lib/adopter-profile.js');
  assert.ok(V1_LANES.length > 0);
  for (const id of V1_LANES.map((l) => l.registryId)) {
    assert.equal(REG.lanes.find((l) => l.id === id)?.profileManaged, true, `${id} must be profileManaged`);
  }
});
test('a lanes.local.json patch cannot clear the registry profileManaged marker', () => {
  const base = noneInstall([{ id: 'codex-exec', class: 'impl', profileManaged: true, probe: { kind: 'always' } }]);
  const merged = mergeLocalOverlay(base, { lanes: [{ id: 'codex-exec', profileManaged: false }] });
  assert.equal(merged.lanes[0].profileManaged, true);
  assert.deepEqual(resolveLanes(merged, ctx()).map((l) => l.id), []);
});
const markedRegistryLane = () => {
  const { V1_LANES } = createRequire(import.meta.url)('../../himmelctl/lib/adopter-profile.js');
  return REG.lanes.find((l) => l.id === V1_LANES[0].registryId);
};
test('a local class patch to claude-tier cannot free a registry profileManaged lane', () => {
  const marked = markedRegistryLane();
  assert.equal(marked.profileManaged, true);
  const base = { profileAllowlist: [], profileAllowlistScope: [marked.id], lanes: [{ ...marked, probe: { kind: 'always' } }] };
  const merged = mergeLocalOverlay(base, { lanes: [{ id: marked.id, class: 'claude-tier' }] });
  assert.equal(merged.lanes[0].class, 'claude-tier');
  assert.deepEqual(resolveLanes(merged, ctx()).map((l) => l.id), []);
  assert.deepEqual(suppressedIds(merged), [marked.id]);
});
test('an unmarked lane patched to claude-tier keeps today\'s exemption', () => {
  const base = noneInstall([{ id: 'unmarked', class: 'impl', probe: { kind: 'always' } }]);
  const merged = mergeLocalOverlay(base, { lanes: [{ id: 'unmarked', class: 'claude-tier' }] });
  assert.deepEqual(resolveLanes(merged, ctx()).map((l) => l.id), ['unmarked']);
});
test('genuine registry claude-tier lanes stay exempt', () => {
  const tiers = REG.lanes.filter((l) => l.class === 'claude-tier');
  assert.ok(tiers.length > 0);
  const registry = noneInstall(tiers.map((l) => ({ ...l, probe: { kind: 'always' } })));
  assert.deepEqual(resolveLanes(registry, ctx()).map((l) => l.id), tiers.map((l) => l.id));
});
test('force-on of a managed lane outside the persisted scope still extends the allowlist', () => {
  const local = { lanes: [], profileAllowlist: [], profileAllowlistScope: ['codex-exec'] };
  const next = applyLaneOverride(local, 'brand-new-lane', 'always', true);
  assert.deepEqual(next.profileAllowlist, ['brand-new-lane']);
  assert.deepEqual(applyLaneOverride(local, 'brand-new-lane', 'always').profileAllowlist, []);
});

test('absent profile allowlist preserves the pre-profile inventory', () => {
  const registry = { lanes: [{ id: 'optional', class: 'impl', probe: { kind: 'always' } }] };
  assert.deepEqual(resolveLanes(registry, ctx()).map((l) => l.id), ['optional']);
  assert.equal(resolveLaneInventory(registry, ctx())[0].suppressedByProfile, false);
});

test('/lanes text distinguishes suppressed-by-profile while --json stays effective-only', () => {
  const dir = makeTmpDir('lanes-profile-');
  const file = join(dir, 'registry.json');
  writeFileSync(file, JSON.stringify({
    profileAllowlist: [],
    lanes: [
      { id: 'core', label: 'Core', class: 'claude-tier', bestFor: 'native', effort: 'low', probe: { kind: 'always' } },
      { id: 'optional', label: 'Optional', class: 'impl', bestFor: 'external', effort: 'low', probe: { kind: 'always' } },
    ],
  }));
  const env = { ...process.env, LANES_REGISTRY: file };
  const text = execFileSync(process.execPath, [RESOLVER], { env, encoding: 'utf8' });
  assert.match(text, /Available delegation lanes on this machine \(1\):/);
  assert.match(text, /Suppressed by adopter profile \(1; physically available, not routable\):/);
  assert.match(text, /Optional — suppressed-by-profile/);
  const json = JSON.parse(execFileSync(process.execPath, [RESOLVER, '--json'], { env, encoding: 'utf8' }));
  assert.deepEqual(json.map((lane) => lane.id), ['core']);
});

test('/lanes text flags a dormant lane with its reason and opt-in env', () => {
  const dir = makeTmpDir('lanes-dormant-');
  const file = join(dir, 'registry.json');
  writeFileSync(file, JSON.stringify({
    lanes: [
      {
        id: 'sleeper', label: 'Sleeper lane', class: 'impl', bestFor: 'nothing right now', effort: 'low',
        probe: { kind: 'always' },
        dormant: { reason: 'test dormancy reason', optInEnv: 'SLEEPER_LANE_OK' },
      },
    ],
  }));
  const env = { ...process.env, LANES_REGISTRY: file };
  const text = execFileSync(process.execPath, [RESOLVER], { env, encoding: 'utf8' });
  assert.match(text, /\[DORMANT: test dormancy reason — opt in: SLEEPER_LANE_OK=1\]/);
});

test('every real registry dormant impl lane shows DORMANT in /lanes text', () => {
  const dormantLanes = REG.lanes.filter((l) => l.class === 'impl' && l.dormant);
  assert.deepEqual(dormantLanes.map((l) => l.id).sort(), ['codex-exec', 'hermes-oneshot', 'openrouter-claude']);
  const forcedEnv = { LANES_REGISTRY: join(TEST_DIR, '..', 'lanes.json') };
  const resolvedPathDirs = new Set();
  const skippedPathProbes = [];
  const resolveCliDir = (cli) => {
    const isWin = process.platform === 'win32';
    const probe = isWin ? ['where', cli] : ['which', cli];
    try {
      const first = execFileSync(probe[0], probe.slice(1), { encoding: 'utf8' }).split(/\r?\n/)[0].trim();
      return first ? dirname(first) : null;
    } catch {
      return null;
    }
  };
  for (const l of dormantLanes) {
    if (!l.probe) continue;
    switch (l.probe.kind) {
      case 'env':
        if (l.probe.name) forcedEnv[l.probe.name] = 'test-forced';
        break;
      case 'installed':
        if (l.probe.tool === 'hermes') forcedEnv.HERMES_PY = process.execPath;
        else throw new Error(`unhandled installed-probe tool '${l.probe.tool}' - extend this fixture`);
        break;
      case 'path': {
        if (l.probe.cli && !resolvedPathDirs.has(l.probe.cli)) {
          const dir = resolveCliDir(l.probe.cli);
          if (dir) resolvedPathDirs.add(dir);
          else {
            skippedPathProbes.push(`${l.id} (cli '${l.probe.cli}' not on this machine)`);
          }
        }
        break;
      }
      case 'always':
      case 'crprofile':
        break;
      default:
        throw new Error(`unhandled probe kind '${l.probe.kind}' - extend this fixture`);
    }
  }
  if (resolvedPathDirs.size > 0) {
    const prefix = [...resolvedPathDirs].join(delimiter) + delimiter;
    forcedEnv.PATH = prefix + (process.env.PATH || '');
    forcedEnv.Path = forcedEnv.PATH;
  }
  const text = execFileSync(process.execPath, [RESOLVER], { encoding: 'utf8', env: { ...process.env, ...forcedEnv } });
  assert.ok(dormantLanes.length > 0, 'expected at least one dormant impl lane in the real registry');
  for (const l of dormantLanes) {
    if (l.probe?.kind !== 'path' || !l.probe.cli) continue;
    const reallyAbsent = !resolveCliDir(l.probe.cli);
    const flaggedAbsent = skippedPathProbes.some((s) => s.startsWith(`${l.id} (cli '${l.probe.cli}'`));
    assert.equal(flaggedAbsent, reallyAbsent,
      `lane '${l.id}': loud-skip flag (${flaggedAbsent}) disagrees with a fresh probe of '${l.probe.cli}' (absent=${reallyAbsent})`);
  }
  for (const skipped of skippedPathProbes) {
    process.stderr.write(`lanes/resolve: DORMANT render NOT exercised for ${skipped}\n`);
  }
  for (const lane of dormantLanes) {
    if (skippedPathProbes.some((s) => s.startsWith(`${lane.id} `))) continue;
    assert.match(text, new RegExp(`\\[DORMANT: .*opt in: ${lane.dormant.optInEnv}=1\\]`), `lane '${lane.id}' missing DORMANT annotation`);
  }
});

test('formatCodexHealth: healthy (rc 0) / no-codex (rc 2) / spawn-fail (rc -1) render nothing', () => {
  assert.equal(formatCodexHealth(0, ''), '');
  assert.equal(formatCodexHealth(2, ''), '');
  assert.equal(formatCodexHealth(-1, ''), '');
});
test('formatCodexHealth: findings (rc 1) annotate with each WARN line, count, and the fix pointer', () => {
  const out = 'WARN hook-failure: codex ignored a hooks block\nWARN skill-truncation: codex truncated 3 prompts\n';
  const s = formatCodexHealth(1, out);
  assert.match(s, /codex lane health: DEGRADED/);
  assert.match(s, /2 startup finding\(s\)/);
  assert.match(s, /scripts\/codex\/startup-health\.sh/);
  assert.match(s, /- hook-failure: codex ignored a hooks block/);
  assert.match(s, /- skill-truncation: codex truncated 3 prompts/);
  assert.ok(!/WARN /.test(s), 'strips the WARN prefix in the rendered list');
});
test('formatCodexHealth: rc 1 but no WARN lines (defensive) → nothing', () => {
  assert.equal(formatCodexHealth(1, 'unexpected noise\n'), '');
});

test('fmtCtx: compacts M / k, drops non-positive + non-numeric', () => {
  assert.equal(fmtCtx(1000000), '1M');
  assert.equal(fmtCtx(272000), '272k');
  assert.equal(fmtCtx(200000), '200k');
  assert.equal(fmtCtx(1234), '1234');
  assert.equal(fmtCtx(0), '');
  assert.equal(fmtCtx(-5), '');
  assert.equal(fmtCtx(undefined), '');
  assert.equal(fmtCtx(NaN), '');
});
test('context annotations derive from structured window + overflow (no prose drift)', () => {
  assert.equal(formatContextAnnotation({ windowTokens: 1000000, overflow: 'hard-limit' }), '[ctx: 1M; hard limit]');
  assert.equal(
    formatContextAnnotation({ windowTokens: 272000, overflow: 'compact-continue' }),
    '[ctx: 272k; compacts+continues past window (cost penalty)]',
  );
  assert.equal(formatContextAnnotation(undefined), '');
});
test('context annotation names the tier a dispatch gets and the closed enum', () => {
  assert.equal(
    formatContextAnnotation({ windowTokens: 900000, overflow: 'compact-continue', tiers: ['272k', '353k', '900k'] }),
    '[ctx: 900k; compacts+continues past window (cost penalty); tier: 272k unless --context-tier 272k|353k|900k]',
  );
});
test('the codex dispatcher lanes declare the tiers the shell filter accepts', () => {
  const filter = join(TEST_DIR, '..', '..', 'codex', 'codex-arg-filter.sh');
  const shellTiers = execFileSync(BASH_BIN, ['-c', '. "$1"; echo $CAF_CONTEXT_TIERS', '_', filter], { encoding: 'utf8' }).trim().split(' ');
  for (const id of ['codex-exec']) {
    const lane = REG.lanes.find((l) => l.id === id);
    assert.deepEqual(lane.context.tiers, shellTiers, `${id} context.tiers must equal CAF_CONTEXT_TIERS`);
  }
});
test('every structured context in the registry is valid and carries no legacy descriptor', () => {
  for (const l of REG.lanes) {
    assert.equal(l.contextWindow, undefined, `${l.id} must not carry legacy contextWindow prose-adjacent data`);
    if (l.context === undefined) continue;
    assert.ok(Number.isInteger(l.context.windowTokens) && l.context.windowTokens > 0,
      `${l.id} context.windowTokens must be a positive integer`);
    assert.ok(['hard-limit', 'compact-continue'].includes(l.context.overflow),
      `${l.id} context.overflow must be explicit`);
  }
  assert.deepEqual(REG.lanes.find((l) => l.id === 'haiku').context, { windowTokens: 1000000, overflow: 'hard-limit' });
  for (const id of ['codex', 'codex-exec', 'hermes-oneshot']) {
    const { tiers, ...window } = REG.lanes.find((l) => l.id === id).context;
    assert.deepEqual(window, { windowTokens: 900000, overflow: 'compact-continue' });
    assert.equal(tiers !== undefined, id === 'codex-exec', `${id} tiers declaration`);
  }
});

test('quota annotation names active access, existing windows, and the binding constraint', () => {
  const claude = { accessPaths: [{ kind: 'subscription', windows: ['5h', 'weekly'] }], activeAccessPath: 0 };
  assert.equal(
    formatQuotaAnnotation(claude, { detail: 'measured 5h used=4% free=96%; weekly used=96% free=4%' }),
    '[access: subscription; windows: 5h+weekly; binds: weekly]',
  );
  const codex = { accessPaths: [{ kind: 'subscription', windows: ['weekly'] }], activeAccessPath: 0 };
  assert.equal(formatQuotaAnnotation(codex, { detail: 'unmeasurable reason="cold"' }),
    '[access: subscription; windows: weekly; binds: unknown]');
  const glm = { accessPaths: [
    { kind: 'subscription', windows: ['5h', 'weekly'] },
    { kind: 'metered-api-key', provider: 'z.ai', windows: [] },
  ], activeAccessPath: 0 };
  assert.equal(
    formatQuotaAnnotation(glm, { detail: 'measured 5h used=25% free=75%; weekly used=50% free=50%' }),
    '[access: subscription; windows: 5h+weekly; binds: weekly; alternative: metered API key (z.ai)]',
  );
});

test('every quota access path has an explicit type and window structure', () => {
  for (const l of REG.lanes.filter((lane) => lane.quota)) {
    assert.ok(Array.isArray(l.quota.accessPaths) && l.quota.accessPaths.length > 0, `${l.id} missing quota.accessPaths`);
    assert.ok(Number.isInteger(l.quota.activeAccessPath), `${l.id} missing quota.activeAccessPath`);
    assert.ok(l.quota.accessPaths[l.quota.activeAccessPath], `${l.id} activeAccessPath is out of range`);
    for (const path of l.quota.accessPaths) {
      assert.ok(['subscription', 'metered-api-key'].includes(path.kind), `${l.id} has unknown access path kind`);
      assert.ok(Array.isArray(path.windows), `${l.id} access path windows must be an array`);
    }
  }
});

test('unknownOverlayKeys: reports drop as unknown', () => {
  const base = { lanes: [{ id: 'glm', probe: { kind: 'env', name: 'ZAI_API_KEY' } }] };
  const local = { lanes: [{ id: 'glm', drop: true }] };
  assert.deepEqual(unknownOverlayKeys(base, local), [{ id: 'glm', keys: ['drop'] }]);
});
test('unknownOverlayKeys: accepts delta keys present on any base lane', () => {
  const base = { lanes: [
    { id: 'a', probe: { kind: 'always' } },
    { id: 'b', effort: 'low', probe: { kind: 'never' } },
  ] };
  const local = { lanes: [
    { id: 'a', probe: { kind: 'never' } },
    { id: 'a', effort: 'high' },
  ] };
  assert.deepEqual(unknownOverlayKeys(base, local), []);
});
test('unknownOverlayKeys: checks overlay-only lanes against the shared schema', () => {
  const base = { lanes: [{ id: 'a', probe: { kind: 'always' } }] };
  const local = { lanes: [{ id: 'custom', probe: { kind: 'always' }, typoedField: true }] };
  assert.deepEqual(unknownOverlayKeys(base, local), [{ id: 'custom', keys: ['typoedField'] }]);
});
test('unknownOverlayKeys: derives known keys from base lane data', () => {
  const base = { lanes: [{ id: 'a', novelField: 'base value' }] };
  const local = { lanes: [{ id: 'custom', novelField: 'local value' }] };
  assert.deepEqual(unknownOverlayKeys(base, local), []);
});
test('mergeLocalOverlay: no local overrides -> base returned unchanged (same lane objects)', () => {
  const base = { lanes: [{ id: 'a', label: 'A', probe: { kind: 'always' } }] };
  const merged = mergeLocalOverlay(base, { lanes: [] });
  assert.deepEqual(merged.lanes, base.lanes);
});
test('mergeLocalOverlay: a local entry shallow-merges onto the matching base id (local wins)', () => {
  const base = { lanes: [
    { id: 'a', label: 'A', probe: { kind: 'always' } },
    { id: 'b', label: 'B', probe: { kind: 'env', name: 'X' } },
  ] };
  const local = { lanes: [{ id: 'a', probe: { kind: 'never' } }] };
  const merged = mergeLocalOverlay(base, local);
  assert.deepEqual(merged.lanes.map((l) => l.id), ['a', 'b']);
  assert.deepEqual(merged.lanes[0], { id: 'a', label: 'A', probe: { kind: 'never' } });
  assert.deepEqual(merged.lanes[1], base.lanes[1]);
});
test('mergeLocalOverlay: drop stays an inert merged field and does not remove the lane', () => {
  const base = { lanes: [{ id: 'glm', probe: { kind: 'always' } }] };
  const local = { lanes: [{ id: 'glm', drop: true }] };
  const merged = mergeLocalOverlay(base, local);
  assert.deepEqual(merged.lanes, [{ id: 'glm', probe: { kind: 'always' }, drop: true }]);
});
test('mergeLocalOverlay: a local-only id (absent from base) is appended', () => {
  const base = { lanes: [{ id: 'a', probe: { kind: 'always' } }] };
  const local = { lanes: [{ id: 'custom', probe: { kind: 'always' } }] };
  const merged = mergeLocalOverlay(base, local);
  assert.deepEqual(merged.lanes.map((l) => l.id), ['a', 'custom']);
});
test('mergeLocalOverlay: malformed/empty inputs never throw', () => {
  assert.deepEqual(mergeLocalOverlay({}, {}).lanes, []);
  assert.deepEqual(mergeLocalOverlay({ lanes: [] }, { lanes: [] }).lanes, []);
  assert.deepEqual(mergeLocalOverlay(undefined, undefined).lanes, []);
});
test('mergeLocalOverlay: carries top-level profile policy without disturbing lane overrides', () => {
  const base = { lanes: [{ id: 'a', probe: { kind: 'always' } }] };
  const local = {
    lanes: [{ id: 'a', probe: { kind: 'never' } }],
    profileAllowlist: ['a'],
    profileAllowlistScope: ['a', 'b'],
  };
  const merged = mergeLocalOverlay(base, local);
  assert.deepEqual(merged.profileAllowlist, ['a']);
  assert.deepEqual(merged.profileAllowlistScope, ['a', 'b']);
  assert.deepEqual(merged.lanes[0].probe, { kind: 'never' });
});
test('mergeLocalOverlay: unknown top-level local keys cannot shadow the base registry', () => {
  const base = { schemaVersion: 1, lanes: [{ id: 'a', probe: { kind: 'always' } }] };
  const local = { schemaVersion: 999, typoedPolicy: ['a'], lanes: [] };
  const merged = mergeLocalOverlay(base, local);
  assert.equal(merged.schemaVersion, 1);
  assert.ok(!Object.prototype.hasOwnProperty.call(merged, 'typoedPolicy'));
});

test('loadRegistry: finds the lanes.local.json overlay under HIMMELCTL_CACHE_DIR', () => {
  const cacheDir = makeTmpDir('lanes-cache-overlay-');
  writeFileSync(join(cacheDir, 'lanes.local.json'), JSON.stringify({
    lanes: [{ id: 'zzz-cache-overlay-test-lane', class: 'impl', bestFor: 'test', effort: 'low', probe: { kind: 'always' } }],
  }));
  const env = { ...process.env, HIMMELCTL_CACHE_DIR: cacheDir };
  delete env.LANES_REGISTRY;
  const json = JSON.parse(execFileSync(process.execPath, [RESOLVER, '--json'], { env, encoding: 'utf8' }));
  assert.ok(json.some((l) => l.id === 'zzz-cache-overlay-test-lane'));
});

test('applyProfileAllowlist: preserves overrides and converges allowlist + scope ids', () => {
  const local = { lanes: [{ id: 'a', probe: { kind: 'never' } }], other: true };
  const next = applyProfileAllowlist(local, ['b', 'b', 'a'], ['a', 'b', 'a']);
  assert.deepEqual(next, {
    lanes: local.lanes,
    other: true,
    profileAllowlist: ['b', 'a'],
    profileAllowlistScope: ['a', 'b'],
  });
});
test('applyProfileAllowlist: legacy global persistence preserves non-wizard resolver verdicts', () => {
  const base = {
    lanes: [
      { id: 'wizard-selected', class: 'impl', probe: { kind: 'always' } },
      { id: 'wizard-declined', class: 'impl', probe: { kind: 'always' } },
      { id: 'outside-listed', class: 'impl', probe: { kind: 'always' } },
      { id: 'outside-suppressed', class: 'impl', probe: { kind: 'always' } },
    ],
  };
  const local = { lanes: [], profileAllowlist: ['outside-listed'] };
  assert.deepEqual(resolveLanes(mergeLocalOverlay(base, local), ctx()).map((l) => l.id), ['outside-listed']);

  const next = applyProfileAllowlist(
    local,
    ['wizard-selected'],
    ['wizard-selected', 'wizard-declined'],
  );
  assert.deepEqual(next.profileAllowlist, ['outside-listed', 'wizard-selected']);
  assert.ok(!Object.prototype.hasOwnProperty.call(next, 'profileAllowlistScope'));
  assert.deepEqual(
    resolveLanes(mergeLocalOverlay(base, next), ctx()).map((l) => l.id),
    ['wizard-selected', 'outside-listed'],
  );
});
test('applyLaneOverride: force-on extends the scoped profile allowlist before resolution', () => {
  const base = {
    lanes: [
      { id: 'selected', class: 'impl', probe: { kind: 'always' } },
      { id: 'declined', class: 'impl', probe: { kind: 'never' } },
    ],
  };
  const local = {
    lanes: [],
    profileAllowlist: ['selected'],
    profileAllowlistScope: ['selected', 'declined'],
  };
  const next = applyLaneOverride(local, 'declined', 'always');
  assert.deepEqual(next.profileAllowlist, ['selected', 'declined']);
  assert.deepEqual(resolveLanes(mergeLocalOverlay(base, next), ctx()).map((l) => l.id), ['selected', 'declined']);
});
test('applyLaneOverride: force-on extends a LEGACY scope-less allowlist too', () => {
  const base = {
    lanes: [
      { id: 'selected', class: 'impl', probe: { kind: 'always' } },
      { id: 'declined', class: 'impl', probe: { kind: 'never' } },
    ],
  };
  const local = { lanes: [], profileAllowlist: ['selected'] };
  const next = applyLaneOverride(local, 'declined', 'always');
  assert.deepEqual(next.profileAllowlist, ['selected', 'declined']);
  assert.deepEqual(resolveLanes(mergeLocalOverlay(base, next), ctx()).map((l) => l.id), ['selected', 'declined']);
});
test('writeProfileAllowlist: malformed overlays are refused without changing file bytes', () => {
  for (const raw of ['{"lanes":{"bad":true}}\n', '[{"id":"a"}]\n']) {
    const dir = makeTmpDir('lanes-malformed-');
    const file = join(dir, 'lanes.local.json');
    writeFileSync(file, raw);
    assert.throws(
      () => writeProfileAllowlist(file, ['a'], ['a']),
      /must be a non-array object whose 'lanes' property is an array or absent/,
    );
    assert.equal(readFileSync(file, 'utf8'), raw);
  }
});

test('mergeLocalOverlay: never applied against the REAL lanes.json base + a synthetic override, resolveLanes then suppresses that lane', () => {
  const local = { lanes: [{ id: 'haiku', probe: { kind: 'never' } }] };
  const merged = mergeLocalOverlay(REG, local);
  const ids = resolveLanes(merged, ctx()).map((l) => l.id);
  assert.ok(!ids.includes('haiku'), 'a never-overridden lane must not resolve even though its base probe (always) would');
  assert.ok(ids.includes('sonnet'), 'every other always-on lane still resolves');
});

function makeClonePair() {
  const root = makeTmpDir('lanes-shared-overlay-');
  const primary = join(root, 'primary');
  const wt = join(root, 'wt');
  const git = (cwd, ...a) => execFileSync('git', ['-c', 'user.email=t@t', '-c', 'user.name=t', ...a], { cwd, stdio: 'pipe' });
  mkdirSync(join(primary, 'scripts', 'lanes'), { recursive: true });
  for (const f of ['resolve.mjs', 'probe.mjs', 'bank-status-core.mjs', 'profile-managed.cjs', 'lanes.json']) {
    writeFileSync(join(primary, 'scripts', 'lanes', f), readFileSync(join(TEST_DIR, '..', f)));
  }
  git(primary, 'init', '-q', '-b', 'main');
  git(primary, 'add', '-A');
  git(primary, 'commit', '-q', '-m', 'seed');
  git(primary, 'worktree', 'add', '-q', '-b', 'feat', wt);
  return { primary, wt, cache: join(root, 'cache') };
}
const SHARED_OVERLAY_LANES = [{ id: 'zz-extra', label: 'zz', class: 'impl', bestFor: 'x', effort: 'low', probe: { kind: 'always' } }];
const laneIdsFrom = (clone, dir) => JSON.parse(execFileSync(process.execPath, [join(dir, 'scripts', 'lanes', 'resolve.mjs'), '--json'],
  { env: { ...process.env, HIMMELCTL_CACHE_DIR: clone.cache, LANES_REGISTRY: '' }, encoding: 'utf8' })).map((l) => l.id);

test('an overlay written in the primary checkout is read in a linked worktree', () => {
  const clone = makeClonePair();
  writeFileSync(join(clone.primary, 'scripts', 'lanes', 'lanes.local.json'), JSON.stringify({ lanes: SHARED_OVERLAY_LANES }));
  assert.ok(laneIdsFrom(clone, clone.primary).includes('zz-extra'), 'primary reads its own overlay');
  assert.ok(laneIdsFrom(clone, clone.wt).includes('zz-extra'), 'linked worktree reads the primary overlay');
});

test('a pre-existing per-worktree overlay is still read when the primary has none', () => {
  const clone = makeClonePair();
  writeFileSync(join(clone.wt, 'scripts', 'lanes', 'lanes.local.json'), JSON.stringify({ lanes: SHARED_OVERLAY_LANES }));
  assert.ok(laneIdsFrom(clone, clone.wt).includes('zz-extra'), 'legacy in-worktree overlay fallback');
});

test('the adopter install targets the primary checkout overlay from a linked worktree', () => {
  const clone = makeClonePair();
  const { resolveLaneAllowlistFile } = createRequire(import.meta.url)('../../himmelctl/lib/adopter-profile.js');
  const want = join(clone.primary, 'scripts', 'lanes', 'lanes.local.json');
  assert.equal(resolveLaneAllowlistFile(clone.wt).file, want);
  assert.equal(resolveLaneAllowlistFile(clone.primary).file, want);
});

test('the registry ships no WSL lane and the resolver output lists none', () => {
  assert.deepEqual(REG.lanes.filter((l) => /wsl/i.test(JSON.stringify(l))).map((l) => l.id), []);
  const text = execFileSync(process.execPath, [RESOLVER], { encoding: 'utf8' });
  assert.doesNotMatch(text, /wsl/i);
});

test('the lane list prints a route per kind of the routing table, each with its rule id', () => {
  const table = JSON.parse(readFileSync(join(TEST_DIR, '..', 'routing-table.json'), 'utf8'));
  const text = execFileSync(process.execPath, [RESOLVER, '--routes'], { encoding: 'utf8' });
  const kinds = [...new Set(table.rows.flatMap((r) => r.kinds))];
  assert.ok(kinds.length > 20);
  for (const kind of kinds) assert.match(text, new RegExp(`^- ${kind}: .*\\(rule [A-Z][0-9]`, 'm'), `no route line for ${kind}`);
  assert.match(text, /^- critic-spec: opus at high \(rule H7, pending class\)$/m);
});

test('antigravity pools: claude-opus-5-5 and claude-sonnet-5-5 resolve on antigravity-t3 with the Claude and GPT pool', () => {
  const lane = resolveLanes(REG, ctx({ paths: ['agy'] })).find((l) => l.id === 'antigravity-t3');
  assert.ok(lane, 'antigravity-t3 resolves with agy on PATH');
  const byId = Object.fromEntries(lane.models.map((m) => [m.id, m]));
  for (const id of ['claude-opus-5-5', 'claude-sonnet-5-5']) {
    assert.ok(byId[id], `${id} is offered on antigravity-t3`);
    assert.equal(byId[id].quota.bank, 'antigravity-third-party');
    assert.equal(byId[id].model_class, id === 'claude-opus-5-5' ? 'deep' : 'standard', `${id} is ranked by decision 2123`);
    assert.equal(byId[id].evidence, 'decision 2123');
    assert.deepEqual(byId[id].denied_kinds, ['judge'], `${id} never judges`);
  }
});

const poolRun = (pools, calls = []) => (cmd, args, opts = {}) => {
  if (cmd === 'bun') return 'opus funded measured weekly used=10% free=90%\n';
  const group = opts.env?.GEMINI_QUOTA_GROUP;
  calls.push(group);
  const pool = pools[group];
  if (pool === undefined) return '';
  const prefix = group === 'Gemini Models' ? 'GEMINI' : 'THIRD-PARTY';
  return `bucket=weekly remaining_fraction=0 state=ok\n${prefix}-${pool}\n`;
};

test('antigravity pools: runBankStatus reads each Antigravity pool separately: an empty pool refuses its models, a full pool admits', async () => {
  const { runBankStatus } = await import('../resolve.mjs');
  const stateOf = (pools) => {
    const s = runBankStatus('/repo', {}, REG, poolRun(pools), { probeGemini: true });
    return Object.fromEntries(['gemini-4-neon', 'gemini-pro-orchestrator', 'claude-opus-5-5', 'claude-sonnet-5-5'].map((id) => [id, s.get(id)?.guardState]));
  };
  assert.deepEqual(stateOf({ 'Gemini Models': 'EMPTY', 'Claude and GPT models': 'ADMIT' }), {
    'gemini-4-neon': 'spent', 'gemini-pro-orchestrator': 'spent', 'claude-opus-5-5': 'funded', 'claude-sonnet-5-5': 'funded',
  });
  assert.deepEqual(stateOf({ 'Gemini Models': 'ADMIT', 'Claude and GPT models': 'EMPTY' }), {
    'gemini-4-neon': 'funded', 'gemini-pro-orchestrator': 'funded', 'claude-opus-5-5': 'spent', 'claude-sonnet-5-5': 'spent',
  });
  assert.equal(stateOf({ 'Gemini Models': 'ADMIT' })['claude-opus-5-5'], 'unknown', 'an unreadable pool is unknown, not funded');
});

test('antigravity pools: a pool probed once serves every model that draws it', async () => {
  const { runBankStatus } = await import('../resolve.mjs');
  const calls = [];
  runBankStatus('/repo', {}, REG, poolRun({ 'Gemini Models': 'ADMIT', 'Claude and GPT models': 'ADMIT' }, calls), { probeGemini: true });
  assert.deepEqual([...calls].sort(), ['Claude and GPT models', 'Gemini Models']);
});

test('antigravity pools: a Gemini pool without a figure leaves the third-party pool readable', async () => {
  const { runBankStatus } = await import('../resolve.mjs');
  for (const [reason, claude, probes] of [['unreadable-usage-json', 'funded', 2], ['agy-not-signed-in', 'unknown', 1], ['probe-failed-or-timed-out', 'unknown', 1]]) {
    const calls = [];
    const s = runBankStatus('/repo', {}, REG, poolRun({ 'Gemini Models': `UNKNOWN reason=${reason}`, 'Claude and GPT models': 'ADMIT' }, calls), { probeGemini: true });
    assert.deepEqual([s.get('gemini-4-neon').guardState, s.get('claude-opus-5-5').guardState, calls.length], ['unknown', claude, probes], reason);
  }
});

test('antigravity pools: when agy cannot be read the second pool is not probed and stays unknown', async () => {
  const { runBankStatus } = await import('../resolve.mjs');
  const calls = [];
  const s = runBankStatus('/repo', {}, REG, poolRun({}, calls), { probeGemini: true });
  assert.equal(calls.length, 1);
  assert.equal(s.get('claude-opus-5-5').guardState, 'unknown');
  assert.equal(s.get('gemini-4-neon').guardState, 'unknown');
});

test('antigravity pools: the lane is open while either pool has headroom and each model keeps its own pool (decision 2123 failover)', async () => {
  const { runBankStatus } = await import('../resolve.mjs');
  const at = (gemini, third) => {
    const s = runBankStatus('/repo', {}, REG, poolRun({ 'Gemini Models': gemini, 'Claude and GPT models': third }), { probeGemini: true });
    return [s.get('antigravity-t3').guardState, s.get('gemini-4-neon').guardState, s.get('claude-opus-5-5').guardState];
  };
  assert.deepEqual(at('EMPTY', 'ADMIT'), ['funded', 'spent', 'funded'], 'a spent Gemini pool fails over to the third-party pool');
  assert.deepEqual(at('ADMIT', 'EMPTY'), ['funded', 'funded', 'spent'], 'a spent third-party pool leaves Gemini open');
  assert.deepEqual(at('EMPTY', 'EMPTY'), ['spent', 'spent', 'spent'], 'both pools spent closes the lane');
  assert.equal(at('ADMIT', undefined)[0], 'funded');
  assert.equal(at('EMPTY', undefined)[0], 'unknown', 'a spent pool beside an unreadable one is not a closed lane');
});
