// scripts/lanes/tests/plugin-profiles.test.mjs
// Resolver invariants for the named plugin-profile registry.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync, mkdirSync, realpathSync, existsSync, cpSync, readdirSync, symlinkSync } from 'node:fs';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { homedir } from 'node:os';
import { resolveProfile, validateRegistry, parseAddPlugins, loadRegistry, readEnabledPluginIds, resolveProfileByName, mcpServersForProfile, collectMcpServerDefs } from '../plugin-profiles.mjs';
import * as PP from '../plugin-profiles.mjs';
import { ROLE_REQUIRES } from '../role-requires.mjs';

const REG = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.json'), 'utf8'));
const FLOOR = REG.floor;

test('T3 role limits are positive integers and independent of profile resolution', () => {
  const registry = loadRegistry();
  assert.deepEqual(registry.t3RoleLimits, {
    chief: 450000, coordinator: 300000, design: 400000, claude_worker: 400000,
    claude_standard: 400000, codex_worker: 258400, antigravity_worker: 500000,
    grok_worker: 180000, default: 200000,
  });
  for (const invalid of [0, -1, 1.5, '200000']) {
    const bad = { ...registry, t3RoleLimits: { ...registry.t3RoleLimits, default: invalid } };
    assert.ok(validateRegistry(bad).some((error) => error.includes('t3RoleLimits')));
  }
  const original = { ...registry };
  delete original.t3RoleLimits;
  assert.ok(validateRegistry(original, { requireT3RoleLimits: true })
    .some((error) => error.includes('t3RoleLimits')));
  assert.deepEqual(resolveProfile(registry, 'chief'), resolveProfile(original, 'chief'));
  assert.deepEqual(PP.contextForProfile(registry, 'chief'), PP.contextForProfile(original, 'chief'));
});

const MINI = {
  floor: ['handover@himmel', 'qmd@himmel'],
  catalog: ['handover@himmel', 'qmd@himmel', 'obsidian@x', 'skill-creator@y', 'coderabbit@y'],
  profiles: {
    operator: null,
    lean: { enable: ['coderabbit@y'] },
  },
};

const WORKER_SESSION_PROFILES = ['lane-impl', 'worker-impl', 'worker-bus', 'lane-review', 'lane-content', 'chief-relay'];
const GATE_RULES = [
  'Bash(bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh":*)',
  'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh")',
  'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh")',
  'Bash(bash scripts/handover/queue-lock.sh:*)',
  'Bash(bash scripts/handover/worker-start.sh:*)',
  'Bash(bash scripts/handover/chief-kit/inbox-send.sh:*)',
  'Bash(bash scripts/cr/write-verdicts.sh:*)',
  'Bash(bash scripts/cr/clear-review-marker.sh:*)',
  'Bash(bash scripts/cr/panel-first-pass.sh:*)',
  'Bash(bash scripts/cr/docs-audit-panel.sh:*)',
  'Bash(bash scripts/cr/doc-freshness-advisory.sh)',
  'Bash(bash scripts/cr/known-findings.sh --diff)',
  'Bash(bash scripts/cr/pr-check-context.sh)',
  'Bash(bash scripts/cr/pr-check-env.sh CR_CLAUDE_AGENTS)',
  'Bash(bash scripts/cr/ledger-append.sh:*)',
  'Bash(bash scripts/cr/impacted-suites.sh:*)',
  'Bash(bash scripts/cr/orphan-check.sh:*)',
  'Bash(bash scripts/cr/review-round.sh:*)',
  'Bash(bash scripts/cr/cr-scores.sh:*)',
  'Bash(bash scripts/handover/resolve-active-item.sh)',
  'Bash(bash scripts/check-ci.sh:*)',
];
const SUITE_TAILS = [
  'bash scripts/test-*.sh',
  'bash scripts/git/test-*.sh',
  'bash scripts/cr/test-*.sh',
  'bash scripts/handover/test-*.sh',
  'bash scripts/handover/chief-kit/test-*.sh',
  'bash scripts/hooks/test-*.sh',
  'bash scripts/guardrails/test-*.sh',
  'bash scripts/lib/test-*.sh',
  'bash scripts/luna/test-*.sh',
  'bash scripts/ci/test-*.sh',
  'bash templates/luna-second-brain/scripts/test-*.sh',
];
const SUITE_RULES = ['', 'SUITE_LOCK_WAIT=60 '].flatMap((prefix) =>
  SUITE_TAILS.map((tail) => `Bash(${prefix}bash scripts/quiet-run.sh suite -- ${tail})`));

for (const tail of SUITE_TAILS) {
  test(`suite allowance names a directory with tracked suites: ${tail}`, () => {
    const files = spawnSync('git', ['ls-files', tail.slice('bash '.length)], { encoding: 'utf8' });
    assert.equal(files.status, 0, files.stderr);
    assert.ok(files.stdout.trim(), 'do not preapprove an empty suite directory');
  });
}

const BUS_PROFILES = ['worker-impl', 'maintainer-hooks', 'worker-eval', 'worker-docs', 'worker-bus', 'worker-vm', 'worker-e2e', 'worker-gcp'];
const BUS_TOOL_ALLOW = ['mcp__himmel-bus__send', 'mcp__plugin_himmel-bus_himmel-bus__send', 'mcp__himmel-bus__read', 'mcp__plugin_himmel-bus_himmel-bus__read'];
const busAllow = (name) => (BUS_PROFILES.includes(name) ? BUS_TOOL_ALLOW : []);
const expectedAllow = (name) => [...REG.gateAllow, ...busAllow(name)];

const sessionDeny = (name) => (name === 'lane-review' ? ['Write', 'Edit', 'NotebookEdit', 'Artifact'] : ['Artifact']);

for (const name of WORKER_SESSION_PROFILES) {
  test(`${name} emits every registry gateAllow rule`, () => {
    const settings = resolveProfile(REG, name);
    assert.ok(Array.isArray(settings.permissions?.allow), 'missing permissions.allow');
    assert.ok(settings.permissions.allow.length > 0);
    assert.deepEqual(settings.permissions, { allow: expectedAllow(name), deny: BUS_PROFILES.includes(name) ? REG.profiles[name].denyTools : sessionDeny(name) });
    assert.notEqual(settings.permissions.allow, REG.gateAllow, 'callers must not mutate the registry');
  });
}
for (const rule of [...GATE_RULES, ...SUITE_RULES]) {
  test(`each worker emits the literal gate rule: ${rule}`, () => {
    for (const name of WORKER_SESSION_PROFILES) {
      assert.ok(resolveProfile(REG, name).permissions?.allow.includes(rule), `${name}: missing ${rule}`);
    }
  });
}

for (const name of ['operator', 'user', 'bare']) {
  test(`${name} output stays byte-identical to its pre-gateAllow shape`, () => {
    const on = name === 'bare' ? ['handover@himmel', 'himmel-ops@himmel', 'qmd@himmel'] : [
      'handover@himmel', 'himmel-ops@himmel', 'qmd@himmel',
      'lean-skills@himmel',
      'find-docs@himmel',
      'graphify@himmel',
    ];
    const expected = name === 'operator' ? null : {
      enabledPlugins: Object.fromEntries(REG.catalog.map((id) => [id, on.includes(id) || (name === 'user' && id === 'pstack@himmel')])),
      ...(name === 'bare' ? { permissions: { deny: ['Artifact'] } } : {}),
    };
    const settings = resolveProfile(REG, name);
    assert.equal(JSON.stringify(settings), JSON.stringify(expected));
    assert.ok(settings === null || name === 'bare' || !Object.hasOwn(settings, 'permissions'));
  });
}

test('worker settings leave pushes on the classifier path', () => {
  for (const name of WORKER_SESSION_PROFILES) {
    assert.ok(!resolveProfile(REG, name).permissions.allow.some((rule) => rule.startsWith('Bash(git push')));
  }
});

test('absent/false gateAllow does not inject permissions into a worker', () => {
  for (const value of [undefined, false]) {
    const registry = structuredClone(REG);
    registry.profiles['lane-impl'].gateAllow = value;
    assert.deepEqual(resolveProfile(registry, 'lane-impl').permissions, { deny: ['Artifact'] }, 'no gate rule: only the default Artifact deny');
    registry.profiles['worker-impl'].gateAllow = value;
    assert.deepEqual(resolveProfile(registry, 'worker-impl').permissions, { allow: BUS_TOOL_ALLOW, deny: REG.profiles['worker-impl'].denyTools }, 'only the bus tools, no gate rule');
  }
});

const BAD_GATE_RULES = [
  ['non-Bash', 'Read(scripts/*)'],
  ['--force', 'Bash(git push -u origin feat/* --force)'],
  ['--no-verify', 'Bash(git push -u origin feat/* --no-verify)'],
  ['--amend', 'Bash(bash scripts/cr/ledger-append.sh --amend)'],
  ['reset --hard', 'Bash(git reset --hard)'],
  ['origin main', 'Bash(git push -u origin main)'],
  ['absolute path', 'Bash(bash /tmp/test-suite.sh:*)'],
  ['dollar', 'Bash(bash scripts/check-ci.sh $PR)'],
  ['bare push', 'Bash(git push:*)'],
  ['feat push wildcard absorbs hook-skipping options', 'Bash(git push -u origin feat/*)'],
  ['fix push wildcard absorbs hook-skipping options', 'Bash(git push -u origin fix/*)'],
  ['chore push wildcard absorbs hook-skipping options', 'Bash(git push -u origin chore/*)'],
  ['docs push wildcard absorbs hook-skipping options', 'Bash(git push -u origin docs/*)'],
  ['refactor push wildcard absorbs hook-skipping options', 'Bash(git push -u origin refactor/*)'],
  ['test push wildcard absorbs hook-skipping options', 'Bash(git push -u origin test/*)'],
  ['worker-written GO', 'Bash(bash scripts/handover/chief-kit/go.sh:*)'],
  ['unlisted script', 'Bash(bash scripts/uninstall.sh:*)'],
  ['retired relative merge-on-green rule', 'Bash(bash scripts/handover/merge-on-green.sh:*)'],
  ['anchor literal with a different var', 'Bash(bash "$FOO/scripts/handover/merge-on-green.sh":*)'],
  ['anchor literal with a different path under the anchor', 'Bash(bash "$HIMMEL_REPO/scripts/handover/queue-lock.sh":*)'],
  ['pr-check-context anchor literal with a different var', 'Bash(bash "$FOO/scripts/cr/pr-check-context.sh")'],
  ['pr-check-context anchor literal with a different script under the anchor', 'Bash(bash "$HIMMEL_REPO/scripts/cr/write-verdicts.sh")'],
  ['pr-check-context anchor literal gains a wildcard tail', 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh":*)'],
  ['pr-check-context anchor literal with an appended command', 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh"; rm -rf /)'],
  ['pr-check-step0 anchor literal with a different var', 'Bash(bash "$FOO/scripts/cr/pr-check-step0.sh")'],
  ['pr-check-step0 anchor literal gains an argument', 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh" --head)'],
  ['pr-check-step0 anchor literal gains a wildcard tail', 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh":*)'],
  ['pr-check-step0 anchor literal with an appended command', 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh"; rm -rf /)'],
  ['pr-check-step0 at a different path under the anchor', 'Bash(bash "$HIMMEL_REPO/scripts/pr-check-step0.sh")'],
  ['pr-check-step0 relative spelling', 'Bash(bash scripts/cr/pr-check-step0.sh)'],
  ['resolve-active-item gains a wildcard', 'Bash(bash scripts/handover/resolve-active-item.sh:*)'],
  ['resolve-active-item gains an argument', 'Bash(bash scripts/handover/resolve-active-item.sh --foo)'],
  ['exact-literal advisory gains a wildcard', 'Bash(bash scripts/cr/doc-freshness-advisory.sh:*)'],
  ['exact-literal doc-freshness gains a wildcard', 'Bash(bash scripts/cr/doc-freshness-advisory.sh:*)'],
  ['known-findings without --diff', 'Bash(bash scripts/cr/known-findings.sh)'],
  ['known-findings gains a wildcard', 'Bash(bash scripts/cr/known-findings.sh --diff:*)'],
  ['known-findings blanket prefix', 'Bash(bash scripts/cr/known-findings.sh:*)'],
  ['pr-check-env gains a wildcard', 'Bash(bash scripts/cr/pr-check-env.sh:*)'],
  ['pr-check-env no-arg (the full default set)', 'Bash(bash scripts/cr/pr-check-env.sh)'],
  ['pr-check-env widened var set', 'Bash(bash scripts/cr/pr-check-env.sh CR_CLAUDE_AGENTS CR_PROFILE)'],
  ['pr-check-env wildcard var tail', 'Bash(bash scripts/cr/pr-check-env.sh CR_CLAUDE_AGENTS:*)'],
  ['pr-check-env other var', 'Bash(bash scripts/cr/pr-check-env.sh CR_PROFILE)'],
  ['claude-floor-review stays out', 'Bash(bash scripts/cr/claude-floor-review.sh:*)'],
  ['handover-bridge stays out', 'Bash(bash scripts/cr/handover-bridge.sh:*)'],
  ['file-deferred-issues stays out', 'Bash(bash scripts/cr/file-deferred-issues.sh:*)'],
  ['pr-check-context gains a wildcard', 'Bash(bash scripts/cr/pr-check-context.sh:*)'],
  ['pr-check-context gains an argument', 'Bash(bash scripts/cr/pr-check-context.sh --head)'],
  ['absolute-path critic rule', 'Bash(bash /home/x/scripts/cr/doc-freshness-advisory.sh)'],
  ['blanket quiet-run', 'Bash(bash scripts/quiet-run.sh:*)'],
  ['wildcard before --', 'Bash(bash scripts/quiet-run.sh * -- bash scripts/test-*.sh)'],
  ['other label', 'Bash(bash scripts/quiet-run.sh other -- bash scripts/test-*.sh)'],
  ['missing separator', 'Bash(bash scripts/quiet-run.sh suite bash scripts/test-*.sh)'],
  ['non-suite command', 'Bash(bash scripts/quiet-run.sh suite -- printf:*)'],
  ['non-suite shell file', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/check-ci.sh)'],
  ['non-suite node file', 'Bash(bash scripts/quiet-run.sh suite -- node scripts/check-ci.mjs)'],
  ['broad node files', 'Bash(bash scripts/quiet-run.sh suite -- node --test scripts/*)'],
  ['node suites remain classifier-only', 'Bash(bash scripts/quiet-run.sh suite -- node --test scripts/lanes/tests/*.test.mjs)'],
  ['double dot anywhere', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/test-..*.sh)'],
  ['directory wildcard', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/*/test-*.sh)'],
  ['nested directory wildcard', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/*/*/test-*.sh)'],
  ['template wildcard', 'Bash(bash scripts/quiet-run.sh suite -- bash templates/*/scripts/test-*.sh)'],
  ['path traversal', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/../test-*.sh)'],
  ['env override', 'Bash(SUITE_LOCK_WAIT=0 bash scripts/quiet-run.sh suite -- bash scripts/test-*.sh)'],
  ['semicolon', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/test-*.sh; printf bad)'],
  ['and segment', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/test-*.sh && printf bad)'],
  ['pipe', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/test-*.sh | bash)'],
  ['substitution', 'Bash(bash scripts/quiet-run.sh suite -- bash scripts/test-$(printf bad).sh)'],
];
for (const [shape, rule] of BAD_GATE_RULES) {
  test(`gateAllow rejects ${shape}`, () => {
    const registry = structuredClone(REG);
    registry.gateAllow = [rule];
    assert.ok(validateRegistry(registry).some((e) => e.includes('gateAllow')), rule);
  });
}

test('wildcard-before-separator RED control retains the non-suite execution repro', () => {
  const command = 'bash scripts/quiet-run.sh n195-rule-shape -- printf NON_SUITE_EXECUTED -- bash scripts/test-permission-shape.sh';
  assert.match(command, /^bash scripts\/quiet-run\.sh .* -- bash scripts\/test-.*\.sh$/);
  const registry = structuredClone(REG);
  registry.gateAllow = ['Bash(bash scripts/quiet-run.sh * -- bash scripts/test-*.sh)'];
  assert.ok(validateRegistry(registry).some((e) => e.includes('gateAllow')));
});

test('directory-wildcard RED control rejects a different program before the suite suffix', () => {
  const command = 'bash scripts/quiet-run.sh suite -- bash scripts/check-ci.sh placeholder/test-x.sh';
  assert.match(command, /^bash scripts\/quiet-run\.sh suite -- bash scripts\/.*\/test-.*\.sh$/);
  const registry = structuredClone(REG);
  registry.gateAllow = ['Bash(bash scripts/quiet-run.sh suite -- bash scripts/*/test-*.sh)'];
  assert.ok(validateRegistry(registry).some((e) => e.includes('gateAllow')));
});

for (const bad of [null, 'Bash(bash scripts/check-ci.sh:*)', [null], [42], []]) {
  test(`gateAllow rejects malformed list ${JSON.stringify(bad)}`, () => {
    const registry = structuredClone(REG);
    registry.gateAllow = bad;
    assert.ok(validateRegistry(registry).some((e) => e.includes('gateAllow')));
  });
}
for (const [name, value] of [['worker-impl', 'true'], ['user', true], ['bare', true]]) {
  test(`gateAllow rejects invalid opt-in ${name}=${JSON.stringify(value)}`, () => {
    const registry = structuredClone(REG);
    registry.profiles[name].gateAllow = value;
    assert.ok(validateRegistry(registry).some((e) => e.includes('gateAllow')));
  });
}

test('an opted-in profile requires the registry gateAllow list', () => {
  const registry = structuredClone(REG);
  registry.profiles['worker-impl'].gateAllow = true;
  delete registry.gateAllow;
  assert.ok(validateRegistry(registry).some((e) => e.includes('gateAllow')));
});

test('operator profile resolves to null (never injected)', () => {
  assert.equal(resolveProfile(REG, 'operator'), null);
  assert.equal(resolveProfile(MINI, 'operator'), null);
});

test('floor is always true — even when no profile enables it', () => {
  for (const name of Object.keys(REG.profiles)) {
    const r = resolveProfile(REG, name);
    if (r === null) continue;
    for (const id of FLOOR) assert.equal(r.enabledPlugins[id], true, `${name}: floor ${id} must be true`);
  }
});

test('resolved map is COMPLETE — every catalog id is present', () => {
  const r = resolveProfile(REG, 'lane-impl');
  for (const id of REG.catalog) assert.ok(id in r.enabledPlugins, `catalog ${id} missing from resolved map`);
  assert.equal(Object.keys(r.enabledPlugins).length, new Set(REG.catalog).size);
});

test('lane-impl keeps its base surface (now including lean-skills) and disables operator always-tier extras', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'lane-impl');
  assert.equal(p['lean-skills@himmel'], true);
  assert.equal(p['plannotator-effective-html@himmel'], false);
  assert.ok(!('claude-obsidian@himmel' in p), 'claude-obsidian is retired');
  assert.equal(p['obsidian-triage@himmel'], false);
  assert.equal(p['skill-creator@claude-plugins-official'], false);
  assert.equal(p['hookify@claude-plugins-official'], false);
  assert.ok(!('superpowers@claude-plugins-official' in p), 'superpowers dropped from catalog entirely');
  assert.ok(!('mattpocock-skills@claude-plugins-official' in p), 'mattpocock-skills dropped from catalog entirely');
});

test('lane-content adds obsidian-triage on top of the impl floor', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'lane-content');
  assert.ok(!('claude-obsidian@himmel' in p), 'claude-obsidian is retired');
  assert.equal(p['obsidian-triage@himmel'], true);
  assert.equal(p['skill-creator@claude-plugins-official'], false);
});

test('telegram keeps the plugins the bridge actually calls', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'telegram');
  assert.ok(!('claude-obsidian@himmel' in p), 'claude-obsidian is retired');
  assert.equal(p['obsidian-triage@himmel'], true);
  assert.equal(p['telegram-himmel@himmel'], false);
});

test('per-dispatch overlay enables a plugin over the base profile', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'lane-impl', { addPlugins: ['luna-correlate@himmel'] });
  assert.equal(p['luna-correlate@himmel'], true);
});

test('overlay can never drop the floor (floor forced last)', () => {
  const { enabledPlugins: p } = resolveProfile(MINI, 'lean', { addPlugins: ['obsidian@x'] });
  for (const id of MINI.floor) assert.equal(p[id], true);
  assert.equal(p['obsidian@x'], true);
});

test('unknown profile throws', () => {
  assert.throws(() => resolveProfile(REG, 'nope'), /unknown profile/);
});

test('a profile name colliding with Object.prototype still throws (own-property test, not `in`)', () => {
  for (const evil of ['constructor', 'toString', 'hasOwnProperty', 'valueOf', '__proto__']) {
    assert.throws(() => resolveProfile(REG, evil), /unknown profile/, `${evil} must be rejected, not silently resolved`);
  }
});

test('malformed overlay id throws', () => {
  assert.throws(() => resolveProfile(REG, 'lane-impl', { addPlugins: ['no-marketplace'] }), /not a valid plugin@marketplace/);
});

test('overlay ids carrying shell metacharacters are rejected (no injection into the respawn command)', () => {
  for (const evil of ['a@m;rm', 'a@m$(id)', 'a@m`id`', 'a@m|x', 'a@m>f', 'a@m&b']) {
    assert.throws(() => resolveProfile(REG, 'lane-impl', { addPlugins: [evil] }), /not a valid plugin@marketplace/, `${evil} must be rejected`);
  }
});

test('overlay id that is shape-valid but not in the catalog is rejected (typo protection)', () => {
  assert.throws(() => resolveProfile(REG, 'lane-impl', { addPlugins: ['valid-looking@marketplace'] }), /missing from catalog/);
  const { enabledPlugins: p } = resolveProfile(REG, 'lane-impl', { addPlugins: ['luna-correlate@himmel'] });
  assert.equal(p['luna-correlate@himmel'], true);
});

test('CLI arg parsing: unknown/dangling args die instead of being silently ignored', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const env = { ...process.env, PLUGIN_PROFILES_ADAPTERS: join(dirname(cli), '..', 'guardrails', 'himmel-adapters.json') };
  const run = (args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8', env });
  const unknown = run(['lane-impl', '--bogus']);
  assert.equal(unknown.status, 2);
  assert.match(unknown.stderr, /unknown argument "--bogus"/);
  const dangling = run(['lane-impl', '--add-plugins']);
  assert.equal(dangling.status, 2);
  assert.match(dangling.stderr, /--add-plugins requires a value/);
  const ok = run(['lane-impl', '--add-plugins', 'luna-correlate@himmel', '--add-plugins', 'obsidian-triage@himmel']);
  assert.equal(ok.status, 0);
  const p = JSON.parse(ok.stdout).enabledPlugins;
  assert.equal(p['luna-correlate@himmel'], true);
  assert.equal(p['obsidian-triage@himmel'], true);
});

const LEAN = 'lean-skills@himmel';
const NATIVE_DROP_PROFILES = ['worker-impl', 'maintainer-hooks', 'worker-eval','worker-bus', 'worker-vm', 'worker-e2e', 'worker-gcp', 'code', 'code-ui'];

test('a native worker drops lean-skills, an openrouter worker keeps it', () => {
  for (const name of NATIVE_DROP_PROFILES) {
    assert.deepEqual(REG.profiles[name].nativeDrop, [LEAN], `${name} declares nativeDrop`);
    assert.equal(resolveProfile(REG, name, { installed: [] }).enabledPlugins[LEAN], false, `${name}: no lane means native`);
    assert.equal(resolveProfile(REG, name, { installed: [], lane: 'native' }).enabledPlugins[LEAN], false, `${name}: native drops`);
    for (const lane of ['openrouter', 'deepseek']) {
      assert.equal(resolveProfile(REG, name, { installed: [], lane }).enabledPlugins[LEAN], true, `${name}: ${lane} keeps`);
    }
  }
});

test('spec workers (worker-docs) and every other profile keep lean-skills on both lanes', () => {
  assert.equal(REG.profiles['worker-docs'].nativeDrop, undefined);
  for (const [name, spec] of Object.entries(REG.profiles)) {
    if (spec === null || NATIVE_DROP_PROFILES.includes(name)) continue;
    for (const lane of [undefined, 'native', 'openrouter']) {
      const base = resolveProfile(REG, name, { installed: [] }).enabledPlugins[LEAN];
      assert.equal(resolveProfile(REG, name, { installed: [], lane }).enabledPlugins[LEAN], base, `${name}: lane ${lane} changes nothing`);
    }
  }
  for (const name of ['worker-docs', 'lane-impl', 'user', 'telegram']) {
    assert.equal(resolveProfile(REG, name, { installed: [] }).enabledPlugins[LEAN], true, `${name} keeps ${LEAN}`);
  }
});

test('a profile list drops lean-skills on native only when every member does', () => {
  for (const list of ['worker-impl,code', 'worker-impl,code-ui', 'worker-impl,code,code-ui', 'worker-impl,worker-bus']) {
    assert.equal(resolveProfile(REG, list, { installed: [] }).enabledPlugins[LEAN], false, `${list} drops on native`);
  }
  assert.equal(resolveProfile(REG, 'worker-impl,worker-docs', { installed: [] }).enabledPlugins[LEAN], true, 'a member that keeps it wins');
  assert.equal(resolveProfile(REG, 'worker-impl,code', { installed: [], lane: 'openrouter' }).enabledPlugins[LEAN], true);
});

test('validateRegistry holds the nativeDrop contract', () => {
  const errs = (spec, name = 'worker-impl') => {
    const reg = structuredClone(REG);
    reg.profiles[name] = { ...reg.profiles[name], ...spec };
    return validateRegistry(reg);
  };
  assert.deepEqual(errs({ nativeDrop: [LEAN] }), []);
  assert.ok(errs({ nativeDrop: LEAN }).some((e) => /nativeDrop must be an array/.test(e)));
  assert.ok(errs({ nativeDrop: ['nope@nowhere'] }).some((e) => /nativeDrop id "nope@nowhere" is missing from catalog/.test(e)));
  assert.ok(errs({ nativeDrop: ['qmd@himmel'] }).some((e) => /nativeDrop id "qmd@himmel" is a floor id/.test(e)));
  assert.ok(errs({ nativeDrop: [LEAN], enable: [LEAN] }).some((e) => /nativeDrop id .* is also in enable/.test(e)));
});

test('the CLI takes --lane and defaults to native', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const env = { ...process.env, PLUGIN_PROFILES_ADAPTERS: join(dirname(cli), '..', 'guardrails', 'himmel-adapters.json') };
  const run = (args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8', env });
  const lean = (args) => JSON.parse(run(args).stdout).enabledPlugins[LEAN];
  assert.equal(lean(['worker-impl']), false, 'no flag: native');
  assert.equal(lean(['worker-impl', '--lane', 'native']), false);
  assert.equal(lean(['worker-impl', '--lane', 'openrouter']), true);
  const dangling = run(['worker-impl', '--lane']);
  assert.equal(dangling.status, 2);
  assert.match(dangling.stderr, /--lane requires a value/);
  const bad = run(['worker-impl', '--lane', 'Not A Lane']);
  assert.equal(bad.status, 2);
  assert.match(bad.stderr, /--lane/);
});

test('parseAddPlugins splits, trims, drops empties', () => {
  assert.deepEqual(parseAddPlugins('a@m, b@m ,,c@m'), ['a@m', 'b@m', 'c@m']);
  assert.deepEqual(parseAddPlugins(''), []);
  assert.deepEqual(parseAddPlugins(undefined), []);
});

test('opts.installed widens the deny-by-default baseline beyond the static catalog', () => {
  const skew = 'brand-new@somewhere';
  const bare = resolveProfile(REG, 'lane-impl');
  assert.ok(!(skew in bare.enabledPlugins), 'precondition: unknown to the catalog');
  const { enabledPlugins: p } = resolveProfile(REG, 'lane-impl', { installed: [skew] });
  assert.equal(p[skew], false, 'installed-but-uncatalogued plugin must be explicitly disabled');
  for (const id of FLOOR) assert.equal(p[id], true);
});

test('opts.installed cannot disable the floor or an enabled profile plugin', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'lane-content', { installed: [...FLOOR, 'obsidian-triage@himmel'] });
  for (const id of FLOOR) assert.equal(p[id], true);
  assert.equal(p['obsidian-triage@himmel'], true);
});

test('readEnabledPluginIds unions USER + PROJECT + LOCAL settings layers', () => {
  const home = makeTmpDir('pp-home-');
  const cwd = makeTmpDir('pp-cwd-');
  mkdirSync(join(home, '.claude'), { recursive: true });
  mkdirSync(join(cwd, '.claude'), { recursive: true });
  writeFileSync(join(home, '.claude', 'settings.json'), JSON.stringify({ enabledPlugins: { 'user@m': true } }));
  writeFileSync(join(cwd, '.claude', 'settings.json'), JSON.stringify({ enabledPlugins: { 'proj@m': true } }));
  writeFileSync(join(cwd, '.claude', 'settings.local.json'), JSON.stringify({ enabledPlugins: { 'local@m': false } }));
  const ids = readEnabledPluginIds(home, cwd);
  for (const id of ['user@m', 'proj@m', 'local@m']) assert.ok(ids.includes(id), `${id} must be in the universe`);
  assert.deepEqual(readEnabledPluginIds(home).sort(), ['user@m']);
});

test('readEnabledPluginIds honours an explicit configDir (the child\'s effective CLAUDE_CONFIG_DIR)', () => {
  const home = makeTmpDir('pp-home4-');
  const alt = makeTmpDir('pp-altcfg-');
  mkdirSync(join(home, '.claude'), { recursive: true });
  writeFileSync(join(home, '.claude', 'settings.json'), JSON.stringify({ enabledPlugins: { 'home-only@m': true } }));
  writeFileSync(join(alt, 'settings.json'), JSON.stringify({ enabledPlugins: { 'altcfg-only@m': true } }));
  const ids = readEnabledPluginIds(home, undefined, alt);
  assert.ok(ids.includes('altcfg-only@m'), 'the ACTIVE config dir must be scanned');
  assert.ok(!ids.includes('home-only@m'), 'the overridden <home>/.claude must NOT be scanned');
});

test('readEnabledPluginIds walks ANCESTORS (a worktree inherits the main checkout layers)', () => {
  const home = makeTmpDir('pp-home3-');
  const root = makeTmpDir('pp-root-');
  const leaf = join(root, '.claude', 'worktrees', 'glm+x');
  mkdirSync(join(root, '.claude'), { recursive: true });
  mkdirSync(leaf, { recursive: true });
  writeFileSync(join(root, '.claude', 'settings.local.json'), JSON.stringify({ enabledPlugins: { 'ancestor-local@m': true } }));
  const ids = readEnabledPluginIds(home, leaf);
  assert.ok(ids.includes('ancestor-local@m'), 'an ANCESTOR local layer must reach the universe');
});

test('readEnabledPluginIds: an ABSENT layer is no-opinion; an UNPARSEABLE layer FAILS CLOSED', () => {
  const home = makeTmpDir('pp-home2-');
  const cwd = makeTmpDir('pp-cwd2-');
  assert.doesNotThrow(() => readEnabledPluginIds(home, cwd));
  mkdirSync(join(cwd, '.claude'), { recursive: true });
  writeFileSync(join(cwd, '.claude', 'settings.local.json'), 'not json');
  assert.throws(() => readEnabledPluginIds(home, cwd), /cannot determine the active plugin universe/);
  writeFileSync(join(cwd, '.claude', 'settings.local.json'), JSON.stringify({ enabledPlugins: [] }));
  assert.doesNotThrow(() => readEnabledPluginIds(home, cwd));
  assert.ok(!readEnabledPluginIds(home, cwd).includes('nothing@m'));
});

test('resolveProfileByName FAILS CLOSED on an invalid registry (guard, not just --validate)', () => {
  const dir = makeTmpDir('pp-reg-');
  const bad = join(dir, 'bad.json');
  writeFileSync(bad, JSON.stringify({ floor: ['a@m', 'b@m'], catalog: ['a@m'], profiles: { operator: null, 'lane-impl': { enable: [] } } }));
  assert.throws(() => resolveProfileByName('lane-impl', {}, bad), /registry invalid/);
  const good = join(dir, 'good.json');
  writeFileSync(good, JSON.stringify({ floor: ['a@m'], catalog: ['a@m', 'b@m'], profiles: { operator: null, bare: { enable: [], contextBudget: 5000 }, 'lane-impl': { enable: ['b@m'], contextBudget: 5000 } } }));
  assert.equal(resolveProfileByName('lane-impl', {}, good).enabledPlugins['a@m'], true);
});

test('the shipped registry passes validateRegistry', () => {
  assert.deepEqual(validateRegistry(REG), []);
  assert.deepEqual(validateRegistry(loadRegistry()), []);
});

test('validateRegistry catches a floor id missing from catalog', () => {
  const bad = { floor: ['a@m', 'b@m'], catalog: ['a@m'], profiles: { operator: null } };
  assert.ok(validateRegistry(bad).some((e) => /floor id "b@m" is missing from catalog/.test(e)));
});

test('validateRegistry requires the operator null sentinel', () => {
  const bad = { floor: ['a@m'], catalog: ['a@m'], profiles: { lane: { enable: [] } } };
  assert.ok(validateRegistry(bad).some((e) => /operator.*must be present and null/.test(e)));
});

test('only "operator" may be null — a null on another profile is rejected + never masquerades as operator', () => {
  const bad = { floor: ['a@m'], catalog: ['a@m'], profiles: { operator: null, 'lane-impl': null } };
  assert.ok(validateRegistry(bad).some((e) => /lane-impl.*only "operator" may be null/.test(e)));
  assert.equal(resolveProfile(bad, 'operator'), null);
  const r = resolveProfile(bad, 'lane-impl');
  assert.notEqual(r, null);
  assert.equal(r.enabledPlugins['a@m'], true);
});

test('operator resolves to null even if the registry mistakenly gave it a spec', () => {
  const reg = { floor: ['a@m'], catalog: ['a@m', 'b@m'], profiles: { operator: { enable: ['b@m'] } } };
  assert.equal(resolveProfile(reg, 'operator'), null);
});

test('operator + --add-plugins is REFUSED, and a malformed overlay still throws under operator', () => {
  assert.throws(() => resolveProfile(REG, 'operator', { addPlugins: ['luna-correlate@himmel'] }), /incompatible with --add-plugins/);
  assert.throws(() => resolveProfile(REG, 'operator', { addPlugins: ['garbage'] }), /not a valid plugin@marketplace/);
  assert.throws(() => resolveProfile(REG, 'operator', { addPlugins: ['a@m;rm'] }), /not a valid plugin@marketplace/);
  assert.equal(resolveProfile(REG, 'operator', { addPlugins: [] }), null);
});

test('validateRegistry collects errors (never throws) on malformed shapes', () => {
  for (const bad of [{}, { floor: 5, catalog: 'x', profiles: null }, { floor: {}, catalog: {}, profiles: 7 }, null, undefined]) {
    const out = validateRegistry(bad);
    assert.ok(Array.isArray(out) && out.length > 0, `expected collected errors for ${JSON.stringify(bad)}`);
  }
});

test('user profile matches the installer always tier and leaves on-demand plugins disabled', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'user');
  for (const id of [
    'lean-skills@himmel',
    'handover@himmel',
    'himmel-ops@himmel',
    'qmd@himmel',
  ]) assert.equal(p[id], true, `${id} must stay in the always tier`);
  for (const id of [
    'context7@claude-plugins-official',
    'playwright@claude-plugins-official',
    'typescript-lsp@claude-plugins-official',
    'luna-correlate@himmel',
    'obsidian-triage@himmel',
    'telegram-himmel@himmel',
    'codex@openai-codex',
    'plannotator-effective-html@himmel',
  ]) assert.equal(p[id], false, `${id} must stay on demand`);
  assert.ok(!('superpowers@claude-plugins-official' in p), 'superpowers dropped from catalog entirely');
  assert.ok(!('mattpocock-skills@claude-plugins-official' in p), 'mattpocock-skills dropped from catalog entirely');
});

test('design profile enables plannotator-effective-html on top of the base floor, and stays out of user', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'design');
  assert.equal(p['plannotator-effective-html@himmel'], true);
  assert.equal(p['lean-skills@himmel'], true, 'base still applies to design');
  assert.equal(REG.profiles.design.contextBudget, 50000);
});

test('design profile enables the full design pack', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'design', { installed: [] });
  for (const id of ['frontend-design@claude-plugins-official', 'ui-ux-pro-max@himmel', 'impeccable@himmel']) {
    assert.equal(p[id], true, `${id} must be enabled for design`);
  }
  for (const name of ['user', 'worker-impl', 'lane-impl']) {
    const q = resolveProfile(REG, name, { installed: [] }).enabledPlugins;
    assert.notEqual(q['impeccable@himmel'], true, `${name} must not enable impeccable`);
  }
});

test('no profile and no catalog entry names obsidian-second-brain', () => {
  const id = 'obsidian-second-brain@himmel';
  assert.ok(!REG.catalog.includes(id), `${id} must not be in the catalog`);
  for (const [name, def] of Object.entries(REG.profiles)) {
    if (def === null) continue;
    assert.ok(!JSON.stringify(def).includes('obsidian-second-brain'), `${name} must not name obsidian-second-brain`);
    assert.equal(resolveProfile(REG, name, { installed: [] }).enabledPlugins[id], undefined, `${name} must not resolve ${id}`);
  }
});

test('find-docs@himmel is enabled only in the user profile', () => {
  const id = 'find-docs@himmel';
  assert.ok(REG.catalog.includes(id));
  for (const [name, def] of Object.entries(REG.profiles)) {
    if (def === null) continue;
    const p = resolveProfile(REG, name, { installed: [] }).enabledPlugins;
    assert.equal(p[id], name === 'user', `${name}: ${id} enabled must be ${name === 'user'}`);
  }
});

const DESIGN_CORE = ['plannotator-effective-html@himmel', 'frontend-design@claude-plugins-official',
  'ui-ux-pro-max@himmel', 'cook@himmel', 'impeccable@himmel', 'taste-skill-core@himmel', 'shadcn-mcp@himmel', 'builder-visual@himmel',
  'context7@claude-plugins-official', 'domain-modeling@himmel', 'unslop-ui@himmel'];
const DESIGN_ADDONS = {
  'design-motion': ['emilkowalski-skills@himmel', 'animejs-skills@himmel', 'gsap-skills@himmel',
    'lottie-motion-design@himmel', 'motion-lexicon@himmel', 'playground@claude-plugins-official'],
  'design-3d': ['threejs-skills@himmel'],
  'design-imagegen': ['taste-skill-core@himmel', 'ai-image-prompts@himmel', 'higgsfield-skills@himmel', 'higgsfield-prompting@himmel'],
  'design-a11y': ['platform-design-skills@himmel'],
  'design-diagram': ['diagram-design@himmel', 'archify@himmel', 'builder-visual@himmel'],
  'design-slides': ['frontend-slides@himmel'],
  'design-reference': ['taste-skill-core@himmel', 'design-dna@himmel', 'anydesign@himmel', 'anthropic-design-skills@himmel',
    'popular-web-designs@himmel', 'design-md@himmel', 'hermes-artifact-design@himmel'],
  'design-trial': ['hallmark@himmel'],
};

test('design profile enables exactly the 11-member core on top of base (PR2b)', () => {
  assert.deepEqual([...REG.profiles.design.enable].sort(), [...DESIGN_CORE].sort());
});

test('each design add-on profile enables its set on base, never the design core (PR2b)', () => {
  for (const [name, ids] of Object.entries(DESIGN_ADDONS)) {
    assert.ok(REG.profiles[name], `profile ${name} missing`);
    assert.deepEqual([...REG.profiles[name].enable].sort(), [...ids].sort(), `${name} members`);
    const { enabledPlugins: p } = resolveProfile(REG, name, { installed: [] });
    for (const id of ids) assert.equal(p[id], true, `${name} must enable ${id}`);
    for (const id of DESIGN_CORE.filter((c) => !ids.includes(c))) assert.notEqual(p[id], true, `${name} must not stack the design core (${id})`);
    assert.equal(p['lean-skills@himmel'], true, `${name} inherits base`);
  }
});

test('creative is the design core plus the imagegen, motion, 3d, diagram and slides add-ons: 28 plugins, a T3 instance', () => {
  const kit = ['design-imagegen', 'design-motion', 'design-3d', 'design-diagram', 'design-slides'];
  const spec = REG.profiles.creative;
  assert.ok(spec, 'profile creative missing');
  assert.equal(spec.uiProfile, true);
  assert.equal(spec.artifact, true);
  const want = [...new Set([...DESIGN_CORE, ...kit.flatMap((k) => DESIGN_ADDONS[k])])];
  assert.deepEqual([...spec.enable].sort(), [...want].sort());
  assert.equal(new Set(spec.enable).size, spec.enable.length, 'no duplicate enable ids');
  const on = Object.entries(resolveProfile(REG, 'creative', { installed: [] }).enabledPlugins).filter(([, v]) => v).map(([id]) => id);
  assert.equal(on.length, 28, on.join(' '));
  for (const id of [...want, ...REG.base]) assert.ok(on.includes(id), `creative must enable ${id}`);
  const list = spawnSync(process.execPath, [join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs'), '--list'], { encoding: 'utf8' });
  assert.ok(list.stdout.split('\n').includes('creative'), 'provider-instances.sh derives claudeAgent_creative from --list');
});

test('no add-on id leaks into the design core and the superseded ui-ux-pro-max id is gone (PR2b)', () => {
  const addonIds = Object.values(DESIGN_ADDONS).flat().filter((i) => i !== 'playground@claude-plugins-official' && i !== 'taste-skill-core@himmel' && i !== 'builder-visual@himmel');
  for (const id of addonIds) assert.ok(!REG.profiles.design.enable.includes(id), `${id} must stay out of the design core`);
  assert.ok(!REG.catalog.includes('ui-ux-pro-max@ui-ux-pro-max-skill'), 'old ui-ux-pro-max id replaced by the pinned himmel entry');
});

test('every design kit himmel id is in the catalog, enabledPlugins:false and onDemandPlugins of the template (PR2b)', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const tmpl = JSON.parse(readFileSync(join(REPO_ROOT, 'docs', 'setup', 'settings-template.json'), 'utf8'));
  const ids = [...DESIGN_CORE, ...Object.values(DESIGN_ADDONS).flat()].filter((i) => i.endsWith('@himmel'));
  for (const id of ids) {
    assert.ok(REG.catalog.includes(id), `${id} missing from catalog`);
    assert.equal(tmpl.enabledPlugins[id], false, `${id} must be enabledPlugins:false in the template`);
    assert.ok(Object.hasOwn(tmpl.onDemandPlugins, id), `${id} must be an onDemandPlugins key (install-plugins installs from it)`);
  }
});

test('ui-ux-pro-max and taste-skill-core are strict:true with no skills list; the taste split entries are gone', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const mp = JSON.parse(readFileSync(join(REPO_ROOT, 'marketplace', '.claude-plugin', 'marketplace.json'), 'utf8'));
  const byName = new Map(mp.plugins.map((x) => [x.name, x]));
  for (const name of ['ui-ux-pro-max', 'taste-skill-core']) {
    assert.equal(byName.get(name)?.strict, true, `${name}: strict:true`);
    assert.ok(!('skills' in byName.get(name)), `${name}: no marketplace skills list beside an upstream plugin.json`);
  }
  for (const name of ['taste-skill-imagegen', 'taste-skill-styles']) assert.ok(!byName.has(name), `${name} dropped`);
  assert.ok(!JSON.stringify(REG).includes('taste-skill-imagegen') && !JSON.stringify(REG).includes('taste-skill-styles'), 'no profile references a dropped taste entry');
});

test('marketplace kit entries are pinned; a skills list is only the root-skill form ./ (PR2b)', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const mp = JSON.parse(readFileSync(join(REPO_ROOT, 'marketplace', '.claude-plugin', 'marketplace.json'), 'utf8'));
  const byName = new Map(mp.plugins.map((x) => [x.name, x]));
  const kit = [...DESIGN_CORE, ...Object.values(DESIGN_ADDONS).flat()].filter((i) => i.endsWith('@himmel')).map((i) => i.split('@')[0]);
  for (const name of kit) {
    const e = byName.get(name);
    assert.ok(e, `${name} missing from marketplace.json`);
    if (typeof e.source === 'string') continue;
    assert.match(e.source.url, /^https:\/\/github\.com\/[^/]+\/[^/]+\.git$/, `${name}: explicit HTTPS git url`);
    assert.ok(/^[0-9a-f]{40}$/.test(e.source.sha ?? '') || typeof e.source.ref === 'string', `${name}: pinned by full sha or release tag`);
    if (name === 'higgsfield-skills') continue;
    if ('skills' in e) {
      assert.equal(e.strict, false, `${name}: a skills list beside strict:true is meaningless`);
      assert.deepEqual(e.skills, ['./'], `${name}: a skills subset list is a no-op or a manifest conflict; only the root-skill ./ form works`);
    }
  }
  for (const name of ['gsap-skills', 'builder-visual']) {
    assert.equal(byName.get(name)?.strict, true, `${name}: upstream ships a plugin.json, so strict:true`);
  }
});

test('higgsfield-skills@himmel vendors the Higgsfield skills, in the imagegen add-on only', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const mp = JSON.parse(readFileSync(join(REPO_ROOT, 'marketplace', '.claude-plugin', 'marketplace.json'), 'utf8'));
  const entry = mp.plugins.find((x) => x.name === 'higgsfield-skills');
  assert.equal(entry?.source?.source, 'url');
  assert.equal(entry.source.url, 'https://github.com/higgsfield-ai/skills.git');
  assert.match(entry.source.sha, /^[0-9a-f]{40}$/, 'pinned to a full sha');
  assert.equal(entry.strict, true, 'upstream ships a plugin.json with no components, and its own marketplace entry is strict');
  assert.equal(entry.skills.length, 8, 'upstream keeps its skills at the repo root, so they are listed; the website deployer is left out');
  assert.ok(entry.skills.includes('./higgsfield-faceless-video'), 'the faceless-video skill upstream ships is listed');
  assert.ok(!entry.skills.includes('./higgsfield-websites'), 'no skill that deploys a public site');
  assert.match(entry.description, /never be run/, 'the description forbids the skills\' own curl-pipe-sh bootstrap');
  assert.ok(entry.skills.every((s) => /^\.\/higgsfield-[a-z-]+$/.test(s)), 'skill dirs');
  assert.ok(!existsSync(join(REPO_ROOT, 'marketplace', 'plugins', 'higgsfield-skills')), 'no himmel-owned wrapper dir');
  assert.ok(!REG.profiles.design.enable.includes('higgsfield-skills@himmel'), 'not in the design core');
  assert.equal(resolveProfile(REG, 'design', { installed: [] }).enabledPlugins['higgsfield-skills@himmel'] === true, false, 'design core leaves it off');
  assert.equal(resolveProfile(REG, 'design-imagegen', { installed: [] }).enabledPlugins['higgsfield-skills@himmel'], true);
  const policy = JSON.parse(readFileSync(join(REPO_ROOT, 'scripts', 'guardrails', 'mcp-policy.json'), 'utf8'));
  assert.ok(!Object.keys(policy.servers ?? policy).some((k) => /higgsfield/i.test(k)), 'no MCP policy row: the skills use no MCP');
  const matrix = JSON.parse(readFileSync(join(REPO_ROOT, 'scripts', 'guardrails', 'egress-matrix.json'), 'utf8'));
  assert.ok(matrix.providers?.higgsfield, 'egress-matrix provider row higgsfield');
  assert.ok(matrix.rules.some((r) => r.corpus === 'salus' && r.provider === 'higgsfield' && r.purpose === '*' && r.verdict === 'deny' && r.hard === true), 'hard salus x higgsfield deny');
});

test('every shipped profile declares its role requirements and resolves them', () => {
  const shipped = Object.keys(REG.profiles).filter((n) => REG.profiles[n] !== null);
  assert.deepEqual([...shipped].sort(), Object.keys(ROLE_REQUIRES).sort(), 'a profile with no ROLE_REQUIRES row is untested');
  for (const name of shipped) {
    const { enabledPlugins: p } = resolveProfile(REG, name, { installed: [] });
    for (const id of ROLE_REQUIRES[name]) assert.equal(p[id], true, `${name} must enable ${id}`);
  }
});

test('no role requires a himmel plugin whose skills are all disable-model-invocation', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const hidden = (plugin) => {
    const dir = join(REPO_ROOT, 'marketplace', 'plugins', plugin, 'skills');
    if (!existsSync(dir)) return false;
    const skills = readdirSync(dir).map((s) => join(dir, s, 'SKILL.md')).filter((f) => existsSync(f));
    return skills.length > 0 && skills.every((f) => /^disable-model-invocation:\s*["']?true["']?\s*$/m.test(readFileSync(f, 'utf8').split(/^---\s*$/m)[1] ?? ''));
  };
  assert.ok(hidden('pstack'), 'positive control: the matcher must fire on the plugin that motivated this test');
  for (const [name, ids] of Object.entries(ROLE_REQUIRES)) {
    for (const id of ids) {
      const [plugin, marketplace] = id.split('@');
      assert.ok(!(marketplace === 'himmel' && hidden(plugin)), `${name} requires ${id}, whose skills are all hidden from the model listing`);
    }
  }
});

test('every himmel-marketplace catalog id exists in the himmel marketplace', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const mp = JSON.parse(readFileSync(join(REPO_ROOT, 'marketplace', '.claude-plugin', 'marketplace.json'), 'utf8'));
  const names = new Set(mp.plugins.map((x) => x.name));
  for (const id of REG.catalog.filter((i) => i.endsWith('@himmel'))) {
    assert.ok(names.has(id.split('@')[0]), `${id} is not in marketplace/.claude-plugin/marketplace.json`);
  }
});

test('every official catalog id is installable: local-path sourced in the live marketplace snapshot', (t) => {
  const snap = join(homedir(), '.claude', 'plugins', 'marketplaces', 'claude-plugins-official', '.claude-plugin', 'marketplace.json');
  if (!existsSync(snap)) return t.skip('no claude-plugins-official snapshot on this machine');
  const byName = new Map(JSON.parse(readFileSync(snap, 'utf8')).plugins.map((x) => [x.name, x]));
  for (const id of REG.catalog.filter((i) => i.endsWith('@claude-plugins-official'))) {
    const entry = byName.get(id.split('@')[0]);
    assert.ok(entry, `${id} is not in the official marketplace`);
    assert.equal(typeof entry.source, 'string', `${id} is url-sourced upstream (no install path - /plugin lists it as failed to load)`);
  }
});

test('catalog carries no url-sourced official id that has no install path', () => {
  for (const id of ['atlassian', 'atomic-agents', 'chrome-devtools-mcp', 'firecrawl', 'huggingface-skills', 'vercel']) {
    assert.ok(!REG.catalog.includes(`${id}@claude-plugins-official`), `${id} dropped from catalog (failed to load)`);
  }
});

test('settings-template enabledPlugins mirrors the registry `user` profile (wiring)', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const tmpl = JSON.parse(readFileSync(join(REPO_ROOT, 'docs', 'setup', 'settings-template.json'), 'utf8'));
  const user = resolveProfile(REG, 'user').enabledPlugins;
  for (const [id, on] of Object.entries(tmpl.enabledPlugins)) {
    assert.ok(Object.hasOwn(user, id), `template plugin ${id} is missing from the registry catalog`);
    assert.equal(on, user[id], `template/registry drift on ${id}: template=${on} registry-user=${user[id]}`);
  }
  const tmplTrue = new Set(Object.entries(tmpl.enabledPlugins).filter(([, v]) => v).map(([k]) => k));
  for (const id of Object.keys(user).filter((k) => user[k])) {
    assert.ok(tmplTrue.has(id), `registry user enables ${id} but the adopter template does not — drift`);
  }
});

const SCHEMA_REG = {
  floor: ['floor@m'],
  base: ['floor@m', 'base-only@m'],
  mcpCatalog: {},
  catalog: ['floor@m', 'base-only@m', 'dropped@m', 'enabled@m', 'overlay@m'],
  profiles: {
    operator: null,
    bare: { enable: [], contextBudget: 5000 },
    schema: { enable: ['enabled@m'], drop: ['base-only@m'], contextBudget: 5000 },
  },
};

test('resolution order: base -> drop -> enable -> overlay -> floor (last)', () => {
  const { enabledPlugins: p } = resolveProfile(SCHEMA_REG, 'schema', { addPlugins: ['overlay@m'] });
  assert.equal(p['base-only@m'], false, 'an id in base AND drop must end false — drop must apply after base');
  assert.equal(p['enabled@m'], true, 'profile.enable must apply');
  assert.equal(p['overlay@m'], true, 'the dispatch overlay must apply');
  assert.equal(p['floor@m'], true, 'the floor must be on');
  assert.equal(p['dropped@m'], false, 'an untouched catalog id stays denied by default');
});

test('the dispatch overlay overrides a profile drop — overlay applies AFTER drop', () => {
  const { enabledPlugins: p } = resolveProfile(SCHEMA_REG, 'schema', { addPlugins: ['base-only@m'] });
  assert.equal(p['base-only@m'], true, 'an explicit --add-plugins ask must win over a profile drop');
});

test('the floor survives a drop naming a floor id — floor is forced true LAST regardless of validity', () => {
  const evil = { ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, evil: { enable: [], drop: ['floor@m'] } } };
  const { enabledPlugins: p } = resolveProfile(evil, 'evil');
  assert.equal(p['floor@m'], true);
});

test('"bare" skips base and resolves to floor-only, but still honours --add-plugins', () => {
  const { enabledPlugins: p } = resolveProfile(SCHEMA_REG, 'bare');
  assert.equal(p['floor@m'], true);
  assert.equal(p['base-only@m'], false, 'bare must NOT inherit base');
  const overlaid = resolveProfile(SCHEMA_REG, 'bare', { addPlugins: ['overlay@m'] });
  assert.equal(overlaid.enabledPlugins['overlay@m'], true, 'bare still honours the dispatch overlay — that is its purpose');
});

test('CLI: node plugin-profiles.mjs bare prints exactly the three shipped floor ids as true', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const home = makeTmpDir('pp-cli-bare-home-');
  const configDir = join(home, '.claude');
  const cwd = makeTmpDir('pp-cli-bare-cwd-');
  const run = spawnSync(process.execPath, [cli, 'bare'], {
    encoding: 'utf8',
    cwd,
    env: { ...process.env, HOME: home, USERPROFILE: home, CLAUDE_CONFIG_DIR: configDir },
  });
  assert.equal(run.status, 0, run.stderr);
  const p = JSON.parse(run.stdout).enabledPlugins;
  const trueKeys = Object.keys(p).filter((k) => p[k]).sort();
  assert.deepEqual(trueKeys, [...FLOOR].sort());
});

test('an old leg-* profile id is an unknown profile', () => {
  for (const id of ['impl', 'bus', 'vm', 'e2e']) {
    assert.throws(() => resolveProfile(REG, `leg-${id}`), new RegExp(`unknown profile "leg-${id}"`));
  }
  assert.throws(() => resolveProfile(REG, 'worker-bogus'), /unknown profile "worker-bogus"/);
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const run = (name) => spawnSync(process.execPath, [cli, name, '--mcp-servers'], { encoding: 'utf8' });
  assert.equal(run('worker-vm').status, 0);
  assert.notEqual(run('leg-vm').status, 0);
});

test('CLI: --list includes bare', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const run = spawnSync(process.execPath, [cli, '--list'], { encoding: 'utf8' });
  assert.equal(run.status, 0);
  assert.ok(run.stdout.split('\n').includes('bare'));
});

test('CLI: --validate exits 0 on the shipped registry', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const run = spawnSync(process.execPath, [cli, '--validate'], { encoding: 'utf8' });
  assert.equal(run.status, 0, run.stderr);
});

test('lane-review and auditor carry disallowedTools; every other shipped profile does not', () => {
  assert.deepEqual(REG.profiles['lane-review'].disallowedTools, ['Write', 'Edit', 'NotebookEdit']);
  assert.deepEqual(REG.profiles.auditor.disallowedTools, ['Write', 'Edit', 'NotebookEdit']);
  for (const name of ['user', 'lane-impl', 'lane-content', 'bare']) {
    assert.equal(REG.profiles[name]?.disallowedTools, undefined, `${name} must not carry disallowedTools`);
  }
});

test('auditor resolves with Write, Edit and NotebookEdit denied in permissions.deny; worker-impl keeps no Write deny', () => {
  const registry = loadRegistry(REGISTRY_PATH);
  const auditor = resolveProfile(registry, 'auditor', { installed: [] }).permissions.deny;
  for (const tool of ['Write', 'Edit', 'NotebookEdit', 'Artifact']) assert.ok(auditor.includes(tool), `auditor deny must include ${tool}`);
  const worker = resolveProfile(registry, 'worker-impl', { installed: [] }).permissions?.deny ?? [];
  for (const tool of ['Write', 'Edit']) assert.ok(!worker.includes(tool), `worker-impl deny must not include ${tool}`);
});

const declaredDeny = (name) => [...(REG.profiles[name]?.denyTools ?? []), ...(REG.profiles[name]?.disallowedTools ?? [])];
const undenied = (names, settings) => names.flatMap(declaredDeny).filter((tool) => !(settings?.permissions?.deny ?? []).includes(tool));

test('every profile denies each tool it names in denyTools or disallowedTools (settings)', () => {
  const gaps = Object.keys(REG.profiles).map((name) => [name, undenied([name], resolveProfile(REG, name, { installed: [] }))]);
  assert.deepEqual(gaps.filter(([, missing]) => missing.length), []);
});

test('every profile denies each tool it names in denyTools or disallowedTools (combined profile)', () => {
  const names = Object.keys(REG.profiles).filter((name) => !PP.NON_ADDITIVE_PROFILES.includes(name));
  assert.ok(names.includes('lane-review') && names.includes('worker-impl'));
  const gaps = names.flatMap((a) => names.filter((b) => b !== a)
    .map((b) => [`${a},${b}`, undenied([a, b], resolveProfile(REG, `${a},${b}`, { installed: [] }))]));
  assert.deepEqual(gaps.filter(([, missing]) => missing.length), []);
});

test('every profile denies each tool it names in denyTools or disallowedTools (T3 instance)', () => {
  const home = makeTmpDir('pp-t3-deny-');
  const file = join(home, 'settings.json');
  writeFileSync(file, '{"providerInstances":{}}');
  const names = Object.keys(REG.profiles).filter((name) => declaredDeny(name).length && !name.startsWith('maintainer-'));
  assert.ok(names.includes('lane-review') && names.includes('worker-impl'));
  const script = join(dirname(fileURLToPath(import.meta.url)), '..', '..', 't3', 'provider-instances.sh');
  const run = spawnSync('bash', [script, '--dry-run', ...names.flatMap((name) => ['--only', `claudeAgent_${name}`]), '--settings-file', file], {
    encoding: 'utf8',
    env: { PATH: process.env.PATH, HOME: home, HIMMEL_TEST_FIXTURE: '1' },
  });
  assert.equal(run.status, 0, run.stderr);
  const paths = [...run.stdout.matchAll(/"launchArgs": "--settings ([^ "]+)/g)].map((m) => m[1]);
  const gaps = names.map((name) => {
    const path = paths.find((p) => p.endsWith(`/${name}.json`));
    assert.ok(path, `${name}: no T3 instance settings file\n${run.stdout}\n${run.stderr}`);
    return [name, undenied([name], JSON.parse(readFileSync(path, 'utf8')))];
  });
  assert.deepEqual(gaps.filter(([, missing]) => missing.length), []);
});

test('validateRegistry: base, when present, must be an array of valid, cataloged ids', () => {
  assert.ok(validateRegistry({ ...SCHEMA_REG, base: 'not-an-array' }).some((e) => /base must be an array/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, base: ['not-an-id'] }).some((e) => /base id "not-an-id" is not a valid/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, base: ['missing@m'] }).some((e) => /base id "missing@m" is missing from catalog/.test(e)));
});

test('validateRegistry: mcpCatalog shape + $VAR-reference rule (a literal is a credential leak)', () => {
  assert.ok(validateRegistry({ ...SCHEMA_REG, mcpCatalog: null }).some((e) => /mcpCatalog must be a non-null object/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, mcpCatalog: { x: 'nope' } }).some((e) => /mcpCatalog entry "x" must be an object/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, mcpCatalog: { x: { env: { TOKEN: 'sk-literal-secret' } } } }).some((e) => /mcpCatalog entry "x" env\.TOKEN must be a \$VAR reference/.test(e)));
  assert.deepEqual(validateRegistry({ ...SCHEMA_REG, mcpCatalog: { x: { env: { TOKEN: '$TOKEN' }, headers: { Authorization: '$AUTH_HEADER' } } } }), []);
});

test('validateRegistry: mcpServers must be an array of non-empty strings, or absent', () => {
  assert.ok(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, bad: { enable: [], mcpServers: 'qmd', contextBudget: 5000 } } }).some((e) => /"bad" mcpServers must be an array of non-empty strings/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, bad: { enable: [], mcpServers: [''], contextBudget: 5000 } } }).some((e) => /"bad" mcpServers must be an array of non-empty strings/.test(e)));
  assert.deepEqual(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, ok: { enable: [], mcpServers: ['qmd'], contextBudget: 5000 } } }), []);
  assert.deepEqual(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, ok: { enable: [], mcpServers: [], contextBudget: 5000 } } }), []);
});

test('mcpServersForProfile: absent field or operator -> undefined; present field -> the array (even empty)', () => {
  assert.equal(mcpServersForProfile(SCHEMA_REG, 'operator'), undefined);
  assert.equal(mcpServersForProfile(SCHEMA_REG, 'schema'), undefined, 'schema declares no mcpServers');
  const withField = { ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, m: { enable: [], mcpServers: ['qmd'], contextBudget: 5000 }, e: { enable: [], mcpServers: [], contextBudget: 5000 } } };
  assert.deepEqual(mcpServersForProfile(withField, 'm'), ['qmd']);
  assert.deepEqual(mcpServersForProfile(withField, 'e'), []);
  assert.throws(() => mcpServersForProfile(SCHEMA_REG, 'no-such-profile'), /unknown profile/);
});

const MCP_COMPOSE_REG = { ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles,
  a: { enable: [], mcpServers: ['qmd'], contextBudget: 5000 },
  a2: { enable: [], mcpServers: ['qmd'], contextBudget: 5000 },
  b: { enable: [], mcpServers: ['qmd', 'playwright'], contextBudget: 5000 },
  none1: { enable: [], contextBudget: 5000 },
  none2: { enable: [], contextBudget: 5000 },
} };

test('mcpServersForProfile: composing members with different allowlists refuses, naming members and lists', () => {
  assert.throws(() => mcpServersForProfile(MCP_COMPOSE_REG, 'a,b'), /plugin-profiles:.*\ba\b.*\bb\b.*qmd.*playwright/s);
});

test('mcpServersForProfile: a composed result never contains an unlisted server, and a member without a list never widens one that has it', () => {
  assert.deepEqual(mcpServersForProfile(MCP_COMPOSE_REG, 'a,none1'), ['qmd']);
  assert.deepEqual(mcpServersForProfile(MCP_COMPOSE_REG, 'none1,b'), ['qmd', 'playwright']);
});

test('mcpServersForProfile: composing identical allowlists, or no allowlists, still composes', () => {
  assert.deepEqual(mcpServersForProfile(MCP_COMPOSE_REG, 'a,a2'), ['qmd']);
  assert.equal(mcpServersForProfile(MCP_COMPOSE_REG, 'none1,none2'), undefined);
});

test('collectMcpServerDefs: empty names -> {mcpServers:{}} without touching any file', () => {
  assert.deepEqual(collectMcpServerDefs([], { homeConfigPath: '/no/such/home.json', repoMcpPath: '/no/such/.mcp.json', marketplaceDir: '/no/such/marketplace' }), { mcpServers: {} });
});

test('collectMcpServerDefs: copies a definition byte-for-byte, home before repo before the per-plugin manifest', () => {
  const dir = makeTmpDir('pp-mcp-defs-');
  const home = join(dir, 'home.json');
  const repo = join(dir, '.mcp.json');
  const marketplaceDir = join(dir, 'marketplace', 'plugins');
  writeFileSync(home, JSON.stringify({ mcpServers: { fromHome: { type: 'http', url: 'http://home' } } }));
  writeFileSync(repo, JSON.stringify({ mcpServers: { fromRepo: { type: 'http', url: 'http://repo' }, fromHome: { type: 'http', url: 'http://repo-shadow' } } }));
  mkdirSync(join(marketplaceDir, 'qmd'), { recursive: true });
  writeFileSync(join(marketplaceDir, 'qmd', '.mcp.json'), JSON.stringify({ mcpServers: { qmd: { type: 'http', url: 'http://localhost:8181/mcp' } } }));

  const cfg = collectMcpServerDefs(['fromHome', 'fromRepo', 'qmd'], { homeConfigPath: home, repoMcpPath: repo, marketplaceDir });
  assert.deepEqual(cfg, {
    mcpServers: {
      fromHome: { type: 'http', url: 'http://home' },
      fromRepo: { type: 'http', url: 'http://repo' },
      qmd: { type: 'http', url: 'http://localhost:8181/mcp' },
    },
  });
});

test('collectMcpServerDefs: a name found nowhere refuses rather than hand-writing a definition', () => {
  const dir = makeTmpDir('pp-mcp-defs-missing-');
  assert.throws(
    () => collectMcpServerDefs(['no-such-server'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'marketplace', 'plugins') }),
    /mcpServers entry "no-such-server" is not defined/,
  );
});

test('collectMcpServerDefs: refuses to copy a definition whose args reference ${CLAUDE_PLUGIN_ROOT}', () => {
  const dir = makeTmpDir('pp-mcp-defs-pluginroot-args-');
  const marketplaceDir = join(dir, 'marketplace', 'plugins');
  mkdirSync(join(marketplaceDir, 'telegram-himmel'), { recursive: true });
  writeFileSync(join(marketplaceDir, 'telegram-himmel', '.mcp.json'), JSON.stringify({
    mcpServers: { 'telegram-himmel': { type: 'stdio', command: 'node', args: ['${CLAUDE_PLUGIN_ROOT}/server.js'] } },
  }));
  assert.throws(
    () => collectMcpServerDefs(['telegram-himmel'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir }),
    /plugin-profiles:.*"telegram-himmel".*args.*CLAUDE_PLUGIN_ROOT/s,
  );
});

test('collectMcpServerDefs: refuses a ${CLAUDE_PLUGIN_ROOT} reference in command or env too', () => {
  const dir = makeTmpDir('pp-mcp-defs-pluginroot-cmdenv-');
  const marketplaceDir = join(dir, 'marketplace', 'plugins');
  mkdirSync(join(marketplaceDir, 'cmd-ref'), { recursive: true });
  writeFileSync(join(marketplaceDir, 'cmd-ref', '.mcp.json'), JSON.stringify({
    mcpServers: { 'cmd-ref': { type: 'stdio', command: '${CLAUDE_PLUGIN_ROOT}/bin/run', args: [] } },
  }));
  assert.throws(
    () => collectMcpServerDefs(['cmd-ref'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir }),
    /plugin-profiles:.*"cmd-ref".*command.*CLAUDE_PLUGIN_ROOT/s,
  );

  mkdirSync(join(marketplaceDir, 'env-ref'), { recursive: true });
  writeFileSync(join(marketplaceDir, 'env-ref', '.mcp.json'), JSON.stringify({
    mcpServers: { 'env-ref': { type: 'stdio', command: 'node', args: ['server.js'], env: { FOO: '${CLAUDE_PLUGIN_ROOT}/data' } } },
  }));
  assert.throws(
    () => collectMcpServerDefs(['env-ref'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir }),
    /plugin-profiles:.*"env-ref".*env.*CLAUDE_PLUGIN_ROOT/s,
  );
});

test('collectMcpServerDefs: a command-based def with no ${CLAUDE_PLUGIN_ROOT} reference, and an http def, still copy through unchanged', () => {
  const dir = makeTmpDir('pp-mcp-defs-control-');
  const marketplaceDir = join(dir, 'marketplace', 'plugins');
  mkdirSync(join(marketplaceDir, 'plain-cmd'), { recursive: true });
  writeFileSync(join(marketplaceDir, 'plain-cmd', '.mcp.json'), JSON.stringify({
    mcpServers: { 'plain-cmd': { type: 'stdio', command: 'node', args: ['/abs/server.js'], env: { FOO: 'bar' } } },
  }));
  mkdirSync(join(marketplaceDir, 'plain-http'), { recursive: true });
  writeFileSync(join(marketplaceDir, 'plain-http', '.mcp.json'), JSON.stringify({
    mcpServers: { 'plain-http': { type: 'http', url: 'http://localhost:9/mcp' } },
  }));
  const cfg = collectMcpServerDefs(['plain-cmd', 'plain-http'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir });
  assert.deepEqual(cfg, {
    mcpServers: {
      'plain-cmd': { type: 'stdio', command: 'node', args: ['/abs/server.js'], env: { FOO: 'bar' } },
      'plain-http': { type: 'http', url: 'http://localhost:9/mcp' },
    },
  });
});

test('CLI: --mcp-servers prints the profile\'s allowlist, or null when the field is absent', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const okRun = spawnSync(process.execPath, [cli, 'worker-impl', '--mcp-servers'], { encoding: 'utf8' });
  assert.equal(okRun.status, 0, okRun.stderr);
  assert.deepEqual(JSON.parse(okRun.stdout), ['qmd', 'himmel-bus']);
  const bareRun = spawnSync(process.execPath, [cli, 'bare', '--mcp-servers'], { encoding: 'utf8' });
  assert.equal(bareRun.status, 0, bareRun.stderr);
  assert.equal(JSON.parse(bareRun.stdout), null);
});

test('CLI: --mcp-config resolves worker-impl\'s qmd definition from the marketplace plugin manifest', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const cwd = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const home = makeTmpDir('pp-cli-mcp-home-');
  const run = spawnSync(process.execPath, [cli, 'worker-impl', '--mcp-config'], { encoding: 'utf8', cwd, env: { ...process.env, HOME: home, USERPROFILE: home } });
  assert.equal(run.status, 0, run.stderr);
  const qmd = JSON.parse(run.stdout).mcpServers.qmd;
  assert.deepEqual({ ...qmd, headersHelper: undefined }, { type: 'http', url: 'http://localhost:8181/mcp', headersHelper: undefined });
  assert.equal(qmd.headersHelper, `bash "${join(cwd, 'marketplace', 'plugins', 'qmd')}/scripts/qmd-auth-headers.sh"`);
});

test('CLI: --mcp-servers / --mcp-config reject trailing argv instead of silently ignoring it', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const home = makeTmpDir('pp-cli-mcp-trailing-home-');
  const env = { ...process.env, HOME: home, USERPROFILE: home };
  const mcpConfigRun = spawnSync(process.execPath, [cli, 'worker-impl', '--mcp-config', '--add-plugins', 'x@y'], { encoding: 'utf8', env });
  assert.equal(mcpConfigRun.status, 2);
  assert.match(mcpConfigRun.stderr, /unknown argument/);
  const mcpServersRun = spawnSync(process.execPath, [cli, 'worker-impl', '--mcp-servers', 'extra'], { encoding: 'utf8', env });
  assert.equal(mcpServersRun.status, 2);
  assert.match(mcpServersRun.stderr, /unknown argument/);
});

test('CLI: --mcp-config alone (no trailing argv) still succeeds', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const cwd = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const home = makeTmpDir('pp-cli-mcp-trailing-ok-home-');
  const run = spawnSync(process.execPath, [cli, 'worker-impl', '--mcp-config'], { encoding: 'utf8', cwd, env: { ...process.env, HOME: home, USERPROFILE: home } });
  assert.equal(run.status, 0, run.stderr);
  assert.ok(JSON.parse(run.stdout).mcpServers);
});

test('CLI: --mcp-config resolves the repo placeholder from a non-git copy with HIMMEL_REPO unset', () => {
  const here = dirname(fileURLToPath(import.meta.url));
  const copy = makeTmpDir('pp-cli-nongit-copy-');
  mkdirSync(join(copy, 'scripts'), { recursive: true });
  cpSync(join(here, '..'), join(copy, 'scripts', 'lanes'), { recursive: true });
  cpSync(join(here, '..', '..', 'lib'), join(copy, 'scripts', 'lib'), { recursive: true });
  cpSync(join(here, '..', '..', '..', 'marketplace', 'plugins', 'qmd'), join(copy, 'marketplace', 'plugins', 'qmd'), { recursive: true });
  const home = makeTmpDir('pp-cli-nongit-home-');
  const env = { ...process.env, HOME: home, USERPROFILE: home };
  delete env.HIMMEL_REPO;
  const run = spawnSync(process.execPath, [join(copy, 'scripts', 'lanes', 'plugin-profiles.mjs'), 'chief', '--mcp-config'], { encoding: 'utf8', cwd: copy, env });
  assert.equal(run.status, 0, run.stderr);
  const bus = JSON.parse(run.stdout).mcpServers['himmel-bus'];
  assert.ok(bus.args.some((a) => a.startsWith(realpathSync(copy)) || a.startsWith(copy)), JSON.stringify(bus));
  assert.ok(!JSON.stringify(bus).includes('${'), JSON.stringify(bus));
});

test('validateRegistry: a profile naming an id in both drop and enable is an error', () => {
  const bad = { ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, both: { enable: ['enabled@m'], drop: ['enabled@m'] } } };
  assert.ok(validateRegistry(bad).some((e) => /"both" drop id "enabled@m" is also in enable/.test(e)));
});

test('validateRegistry: a profile naming a floor id in drop is an error', () => {
  const bad = { ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, evil: { enable: [], drop: ['floor@m'] } } };
  assert.ok(validateRegistry(bad).some((e) => /"evil" drop id "floor@m" is a floor id/.test(e)));
});

test('validateRegistry: every drop id must be valid per ID_RE and present in catalog', () => {
  assert.ok(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, bad1: { enable: [], drop: ['not-an-id'] } } }).some((e) => /"bad1" drop id "not-an-id" is not a valid/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, bad2: { enable: [], drop: ['missing@m'] } } }).some((e) => /"bad2" drop id "missing@m" is missing from catalog/.test(e)));
});

test('validateRegistry: disallowedTools must be an array of non-empty strings', () => {
  assert.ok(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, bad: { enable: [], disallowedTools: 'Write' } } }).some((e) => /"bad" disallowedTools must be an array of non-empty strings/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, bad: { enable: [], disallowedTools: [''] } } }).some((e) => /"bad" disallowedTools must be an array of non-empty strings/.test(e)));
  assert.deepEqual(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, ok: { enable: [], disallowedTools: ['Write'], contextBudget: 5000 } } }), []);
});

test('validateRegistry: contextBudget is required on every non-operator profile and must be a positive integer', () => {
  const { contextBudget, ...noBudget } = SCHEMA_REG.profiles.schema;
  assert.ok(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, schema: noBudget } }).some((e) => /"schema" contextBudget must be a positive integer/.test(e)), 'missing contextBudget must error');
  for (const bad of [0, -1, 1.5, '5000', null]) {
    assert.ok(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, schema: { ...noBudget, contextBudget: bad } } }).some((e) => /"schema" contextBudget must be a positive integer/.test(e)), `contextBudget ${JSON.stringify(bad)} must error`);
  }
  assert.deepEqual(validateRegistry({ ...SCHEMA_REG, profiles: { ...SCHEMA_REG.profiles, schema: { ...noBudget, contextBudget: 5000 } } }), []);
});

test('validateRegistry: the shipped registry\'s non-operator profiles all carry a positive-integer contextBudget', () => {
  for (const [name, spec] of Object.entries(REG.profiles)) {
    if (spec === null) continue;
    assert.ok(Number.isInteger(spec.contextBudget) && spec.contextBudget > 0, `${name} must carry a positive-integer contextBudget`);
  }
});

test('absent drop/disallowedTools on an existing profile is a clean no-op', () => {
  assert.deepEqual(validateRegistry(SCHEMA_REG), []);
  const p = resolveProfile(SCHEMA_REG, 'schema');
  assert.equal(p.enabledPlugins['enabled@m'], true);
  assert.equal(p.enabledPlugins['floor@m'], true);
});

test('base is OPTIONAL (absent -> clean; a custom pre-upgrade registry must not hard-fail)', () => {
  const { base, ...noBase } = SCHEMA_REG;
  assert.deepEqual(validateRegistry(noBase), []);
  const p = resolveProfile(noBase, 'schema');
  assert.equal(p.enabledPlugins['base-only@m'], false);
});

test('mcpCatalog is OPTIONAL (absent -> clean); a present-but-malformed one still errors', () => {
  const { mcpCatalog, ...noMcp } = SCHEMA_REG;
  assert.deepEqual(validateRegistry(noMcp), []);
  assert.ok(validateRegistry({ ...noMcp, mcpCatalog: 'nope' }).some((e) => /mcpCatalog must be a non-null object/.test(e)));
});

test('validateRegistry: base contains duplicate ids is an error', () => {
  assert.ok(validateRegistry({ ...SCHEMA_REG, base: ['floor@m', 'floor@m'] }).some((e) => /base contains duplicate ids/.test(e)));
});

test('validateRegistry: mcpCatalog url/command/args reject malformed $-interpolation and obvious secret shapes; plain literals are fine', () => {
  assert.deepEqual(validateRegistry({ ...SCHEMA_REG, mcpCatalog: { x: { command: 'npx', args: ['-y', '@foo/bar'], url: 'http://localhost:8181/mcp' } } }), []);
  assert.deepEqual(validateRegistry({ ...SCHEMA_REG, mcpCatalog: { x: { url: 'https://$HOST:$PORT/mcp' } } }), []);
  assert.ok(validateRegistry({ ...SCHEMA_REG, mcpCatalog: { x: { command: '${TOKEN}' } } }).some((e) => /mcpCatalog entry "x" command contains a malformed \$-interpolation/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, mcpCatalog: { x: { args: ['--token', 'sk-abcdefghijklmnop'] } } }).some((e) => /mcpCatalog entry "x" args\[1\] looks like it contains an embedded credential literal/.test(e)));
  assert.ok(validateRegistry({ ...SCHEMA_REG, mcpCatalog: { x: { args: 'nope' } } }).some((e) => /mcpCatalog entry "x" args must be an array of strings/.test(e)));
});

test('validateRegistry: mcpCatalog url/command/args — ordinary filesystem paths validate clean (regression: the generic base64/hex-blob heuristic false-positived on POSIX paths, dropped)', () => {
  assert.deepEqual(validateRegistry({
    ...SCHEMA_REG,
    mcpCatalog: {
      x: {
        command: '/usr/local/lib/nodemodules/someserver/dist/index.js',
        args: ['/home/user/documents/mcpservers/server.js', 'C:/Users/user/Documents/github/himmel/scripts/x.js'],
      },
    },
  }), []);
});

test('regression (finding 1, codex-adv-1): CLI uses the child effective CLAUDE_CONFIG_DIR for its installed-plugin baseline', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const home = makeTmpDir('pp-cli-home-');
  const configDir = makeTmpDir('pp-cli-config-');
  const cwd = makeTmpDir('pp-cli-cwd-');
  mkdirSync(join(home, '.claude'), { recursive: true });
  writeFileSync(join(home, '.claude', 'settings.json'), JSON.stringify({ enabledPlugins: { 'wrong-user-config@somewhere': true } }));
  writeFileSync(join(configDir, 'settings.json'), JSON.stringify({ enabledPlugins: { 'sneaky@somewhere': true } }));
  const run = spawnSync(process.execPath, [cli, 'bare'], {
    encoding: 'utf8',
    cwd,
    env: { ...process.env, HOME: home, USERPROFILE: home, CLAUDE_CONFIG_DIR: configDir },
  });
  assert.equal(run.status, 0, run.stderr);
  const p = JSON.parse(run.stdout).enabledPlugins;
  assert.equal(p['sneaky@somewhere'], false, 'an uncatalogued plugin enabled in the child config must not leak into bare');
  assert.equal(p['wrong-user-config@somewhere'], undefined, 'the default HOME config must not be scanned when CLAUDE_CONFIG_DIR overrides it');
});

test('regression (finding 2, codex-adv-2): validateRegistry rejects a non-empty bare.enable — the floor-only invariant is enforced, not just asserted', () => {
  const bad = { ...REG, profiles: { ...REG.profiles, bare: { enable: ['playwright@claude-plugins-official'] } } };
  const errs = validateRegistry(bad);
  assert.ok(errs.some((e) => /"bare" enable must be empty/.test(e)));
  const leaked = resolveProfile(bad, 'bare');
  assert.equal(leaked.enabledPlugins['playwright@claude-plugins-official'], true);
});

test('validateRegistry: "bare" is OPTIONAL — a registry with no bare key validates clean (glm-1: presence must not hard-fail a pre-existing custom registry)', () => {
  const { bare, ...noBare } = REG.profiles;
  assert.deepEqual(validateRegistry({ ...REG, profiles: noBare }), []);
});

test('validateRegistry: "bare", when present, must not declare a non-empty enable, drop, or disallowedTools', () => {
  assert.ok(validateRegistry({ ...REG, profiles: { ...REG.profiles, bare: { enable: [], drop: [] } } }).some((e) => /"bare" must not declare drop/.test(e)));
  assert.ok(validateRegistry({ ...REG, profiles: { ...REG.profiles, bare: { enable: [], disallowedTools: ['Write'] } } }).some((e) => /"bare" must not declare disallowedTools/.test(e)));
});

const REGISTRY_PATH = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.json');
const GOLDEN_PROFILES = ['operator', 'user', 'lane-impl', 'lane-review', 'lane-content', 'bare'];
const GOLDEN_FIXTURE = join(dirname(fileURLToPath(import.meta.url)), 'fixtures', 'golden-profiles.json');

test('golden baseline — resolveProfile output for shipped profiles is pinned (T2.1a)', () => {
  const registry = loadRegistry(REGISTRY_PATH);
  const actual = {};
  for (const name of GOLDEN_PROFILES) {
    actual[name] = resolveProfile(registry, name, { installed: [] });
    if (WORKER_SESSION_PROFILES.includes(name)) {
      assert.deepEqual(actual[name].permissions, { allow: actual[name].permissions.allow, deny: sessionDeny(name) });
      assert.deepEqual([...actual[name].permissions.allow].sort(), [...GATE_RULES, ...SUITE_RULES].sort());
      delete actual[name].permissions;
    }
  }

  if (process.env.PLUGIN_PROFILES_UPDATE_GOLDEN) {
    writeFileSync(GOLDEN_FIXTURE, JSON.stringify(actual, null, 2) + '\n');
  }

  const expected = JSON.parse(readFileSync(GOLDEN_FIXTURE, 'utf8'));
  assert.deepEqual(actual, expected);
});

test('chief-relay resolves via resolveProfileByName/resolveProfile to the floor only, no mcp servers', () => {
  const settings = resolveProfileByName('chief-relay', {}, REGISTRY_PATH);
  const enabled = Object.entries(settings.enabledPlugins).filter(([, v]) => v).map(([id]) => id);
  assert.deepEqual(enabled.sort(), [...REG.floor].sort());
  assert.deepEqual(resolveProfile(REG, 'chief-relay').enabledPlugins, settings.enabledPlugins);
  assert.deepEqual(REG.profiles['chief-relay'].enable, []);
  assert.deepEqual(mcpServersForProfile(REG, 'chief-relay'), []);
});

test('console-judge resolves via resolveProfileByName/resolveProfile to the floor plus qmd, no gateAllow', () => {
  const settings = resolveProfileByName('console-judge', {}, REGISTRY_PATH);
  const enabled = Object.entries(settings.enabledPlugins).filter(([, v]) => v).map(([id]) => id);
  assert.deepEqual(enabled.sort(), [...REG.floor].sort());
  assert.deepEqual(resolveProfile(REG, 'console-judge').enabledPlugins, settings.enabledPlugins);
  assert.deepEqual(REG.profiles['console-judge'].enable, []);
  assert.deepEqual(mcpServersForProfile(REG, 'console-judge'), ['qmd']);
  assert.equal(settings.permissions?.allow, undefined, 'console-judge must not emit gateAllow permissions');
  assert.ok(!REG.profiles['console-judge'].gateAllow, 'console-judge must not set gateAllow');
});

test('signer resolves to the floor only: no MCP server, no lean-skills, no allow rules, the listed deny tools', () => {
  const settings = resolveProfileByName('signer', {}, REGISTRY_PATH);
  const enabled = Object.entries(settings.enabledPlugins).filter(([, v]) => v).map(([id]) => id);
  assert.deepEqual(enabled.sort(), [...REG.floor].sort());
  assert.ok(!enabled.includes('lean-skills@himmel'));
  assert.deepEqual(mcpServersForProfile(REG, 'signer'), []);
  assert.equal(settings.permissions?.allow, undefined, 'signer must not emit gateAllow or chiefAllow permissions');
  assert.deepEqual(settings.permissions.deny, REG.profiles.signer.denyTools);
  for (const t of ['Edit', 'Agent']) assert.ok(!settings.permissions.deny.includes(t), `${t} is trimmed on the argv, not here`);
  assert.equal(settings.disableWorkflows, true);
});

test('release-manager resolves to the floor plus qmd, no gateAllow, and requires himmel-ops', () => {
  const settings = resolveProfileByName('release-manager', {}, REGISTRY_PATH);
  const enabled = Object.entries(settings.enabledPlugins).filter(([, v]) => v).map(([id]) => id);
  assert.deepEqual(enabled.sort(), [...REG.floor].sort());
  assert.deepEqual(mcpServersForProfile(REG, 'release-manager'), ['qmd']);
  assert.equal(settings.permissions?.allow, undefined, 'release-manager must not emit gateAllow permissions');
  assert.ok(PP.NON_ADDITIVE_PROFILES.includes('release-manager'));
  assert.ok(enabled.includes('himmel-ops@himmel'), 'the guard ships in himmel-ops');
});

for (const list of ['release-manager,design', 'worker-impl,release-manager']) {
  test(`release-manager refuses to compose in a profile list (${list})`, () => {
    assert.throws(() => resolveProfile(REG, list), /cannot be composed/);
  });
}

test('validateRegistry: the shipped registry (chief-relay included) validates clean', () => {
  assert.deepEqual(validateRegistry(REG), []);
});

const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const EXTERNAL_CRITICS = ['panel-first-pass', 'docs-audit-panel', 'doc-freshness-advisory', 'known-findings'];
const CRITIC_LINE_RE = new RegExp(`scripts/cr/(?:${EXTERNAL_CRITICS.join('|')})\\.sh`);

function allowRuleMatches(rules, command) {
  return rules.some((rule) => {
    const body = /^Bash\((.*)\)$/.exec(rule)?.[1];
    if (body === undefined) return false;
    if (body.endsWith(':*')) {
      const prefix = body.slice(0, -2);
      return command === prefix || command.startsWith(`${prefix} `);
    }
    return command === body;
  });
}

function runbookCodeLines(text) {
  const lines = text.split('\n');
  if (!lines.some((l) => /^\s*```/.test(l))) return lines.filter((l) => l.startsWith('    '));
  const out = [];
  let inBash = false;
  for (const l of lines) {
    if (/^\s*```bash\s*$/.test(l)) inBash = true;
    else if (/^\s*```/.test(l)) inBash = false;
    else if (inBash) out.push(l);
  }
  return out;
}

const REF_DIR = join(REPO_ROOT, 'scripts', 'cr', 'pr-check-ref');
const readRunbook = (relPath) => {
  const text = readFileSync(join(REPO_ROOT, relPath), 'utf8');
  if (relPath !== '.claude/commands/pr-check.md') return text;
  const refs = readdirSync(REF_DIR).filter((f) => f.endsWith('.md')).sort();
  return text + refs.map((f) => readFileSync(join(REF_DIR, f), 'utf8')).join('');
};

const criticCalls = (relPath) => runbookCodeLines(readRunbook(relPath))
  .map((l) => l.trim())
  .filter((l) => !l.startsWith('#') && CRITIC_LINE_RE.test(l));
const HIMMEL_LANE = (line) => line.replace(/^bash "<himmel_dir>\/(scripts\/[^"\s]+)"/, 'bash $1');

test('/pr-check (Claude twin): every external-critic call matches a worker-impl allow rule on the himmel lane', () => {
  const calls = criticCalls('.claude/commands/pr-check.md');
  const seen = new Set(calls.map((l) => EXTERNAL_CRITICS.find((n) => l.includes(`/${n}.sh`))));
  assert.deepEqual([...seen].sort(), [...EXTERNAL_CRITICS].sort(), 'anti-vacuity: every external critic must have a call line');
  for (const line of calls) {
    const command = HIMMEL_LANE(line);
    assert.match(command, /^bash scripts\/cr\//, `substitution did not yield a relative literal: ${line}`);
    assert.ok(allowRuleMatches(REG.gateAllow, command), `no worker-impl rule matches: ${command}`);
  }
});

test('/pr-check (Codex twin): its external-critic calls name only scripts that have a worker-impl rule', () => {
  const calls = criticCalls('.agents/skills/pr-check/SKILL.md');
  assert.ok(calls.length > 0, 'anti-vacuity: expected at least the panel-first-pass call');
  for (const line of calls) {
    const name = EXTERNAL_CRITICS.find((n) => line.includes(`/${n}.sh`));
    assert.ok(REG.gateAllow.some((r) => r.includes(`scripts/cr/${name}.sh`)), `no worker-impl rule names ${name}`);
  }
});

for (const file of ['.claude/commands/pr-check.md', '.agents/skills/pr-check/SKILL.md']) {
  test(`${file} documents the himmel-lane relative spelling and the operator ruling`, () => {
    const text = readRunbook(file);
    assert.match(text, /`himmel_dir=` equals `repo=`/, 'missing the himmel-lane substitution condition');
    assert.match(text, /bash scripts\/cr\/<script>\.sh/, 'missing the relative spelling');
    assert.match(text, /authoris(?:es|ed)\s+sending\s+review\s+diffs\s+to\s+Codex/, 'missing the operator ruling note');
  });
}

const ANCHOR = '/home/u/himmel';
const ANCHOR_RULE = 'Bash(bash /home/u/himmel/scripts/handover/merge-on-green.sh:*)';

const MARKER_ANCHOR_RULE = 'Bash(bash /home/u/himmel/scripts/cr/clear-review-marker.sh:*)';

const SHIP_STEP_ANCHOR_RULES = [
  'Bash(bash /home/u/himmel/scripts/handover/queue-lock.sh:*)',
  'Bash(bash /home/u/himmel/scripts/handover/worker-start.sh:*)',
  'Bash(bash /home/u/himmel/scripts/handover/chief-kit/inbox-send.sh:*)',
  'Bash(bash /home/u/himmel/scripts/cr/write-verdicts.sh:*)',
  MARKER_ANCHOR_RULE,
  'Bash(bash /home/u/himmel/scripts/cr/panel-first-pass.sh:*)',
  'Bash(bash /home/u/himmel/scripts/cr/docs-audit-panel.sh:*)',
  'Bash(bash /home/u/himmel/scripts/cr/ledger-append.sh:*)',
  'Bash(bash /home/u/himmel/scripts/cr/impacted-suites.sh:*)',
  'Bash(bash /home/u/himmel/scripts/cr/orphan-check.sh:*)',
  'Bash(bash /home/u/himmel/scripts/cr/review-round.sh:*)',
  'Bash(bash /home/u/himmel/scripts/cr/cr-scores.sh:*)',
  'Bash(bash /home/u/himmel/scripts/check-ci.sh:*)',
  ANCHOR_RULE,
  'Bash(bash /home/u/himmel/scripts/lanes/worker-pr-open.sh:*)',
];

for (const name of WORKER_SESSION_PROFILES) {
  test(`${name} with an anchor adds exactly every ship-step anchor twin, nothing more`, () => {
    const { permissions } = resolveProfile(REG, name, { anchor: ANCHOR, installed: [] });
    assert.deepEqual(permissions.allow, [...REG.gateAllow, ...SHIP_STEP_ANCHOR_RULES, ...busAllow(name)]);
  });

  for (const rule of SHIP_STEP_ANCHOR_RULES) {
    test(`${name} with an anchor includes ${rule}`, () => {
      const { permissions } = resolveProfile(REG, name, { anchor: ANCHOR, installed: [] });
      assert.ok(permissions.allow.includes(rule), permissions.allow.join('\n'));
    });
  }
}

for (const name of ['operator', 'user', 'bare']) {
  test(`${name} gets no allow rules even with an anchor`, () => {
    const out = resolveProfile(REG, name, { anchor: ANCHOR, installed: [] });
    assert.equal(out?.permissions?.allow, undefined);
    assert.deepEqual(out?.permissions, name === 'bare' ? { deny: ['Artifact'] } : undefined);
  });

  test(`${name} gets no clear-cr-marker literal even with an anchor (no allow rules at all)`, () => {
    const out = resolveProfile(REG, name, { anchor: ANCHOR, installed: [] });
    assert.equal(out?.permissions?.allow, undefined);
  });
}

for (const bad of ['/home/u/himmel/.claude/worktrees/fix+x', '/home/u/himmel/.claude/worktrees/fix+x/', 'home/u/himmel', '/home/u/x/../himmel']) {
  test(`anchor ${JSON.stringify(bad)} is refused, never emitted`, () => {
    assert.throws(() => resolveProfile(REG, 'worker-impl', { anchor: bad, installed: [] }), /anchor/);
  });
}

for (const odd of ['/home/u/him mel', '/home/u/*', '/home/u/a)b', '/home/u/$X']) {
  test(`anchor ${JSON.stringify(odd)} with a matcher-unsafe character adds no rule`, () => {
    const { permissions } = resolveProfile(REG, 'worker-impl', { anchor: odd, installed: [] });
    assert.deepEqual(permissions.allow, expectedAllow('worker-impl'));
  });
}

function primaryWithWorktree() {
  const root = realpathSync(makeTmpDir('pp-anchor-'));
  const repo = join(root, 'himmel');
  const wt = join(repo, '.claude', 'worktrees', 'fix+x');
  const git = (...args) => {
    const r = spawnSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'init.defaultBranch=main', ...args], { encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
  };
  mkdirSync(repo);
  git('-C', repo, 'init', '-q');
  git('-C', repo, 'commit', '-q', '--allow-empty', '-m', 'init');
  git('-C', repo, 'worktree', 'add', '-q', '-b', 'fix/x', wt);
  return { root, repo, wt };
}

test('primaryCheckout resolves a worktree to its primary checkout', () => {
  const { root, repo, wt } = primaryWithWorktree();
  assert.equal(PP.primaryCheckout(wt), repo);
  assert.equal(PP.primaryCheckout(repo), repo);
  assert.equal(PP.primaryCheckout(root), null);
});

for (const key of ['GIT_DIR', 'GIT_COMMON_DIR']) {
  test(`primaryCheckout ignores an inherited ${key} pointing at another repo`, () => {
    const { repo, wt } = primaryWithWorktree();
    const { repo: evil } = primaryWithWorktree();
    const saved = process.env[key];
    process.env[key] = join(evil, '.git');
    try {
      assert.equal(PP.primaryCheckout(repo), repo);
      assert.equal(PP.primaryCheckout(wt), repo);
    } finally {
      if (saved === undefined) delete process.env[key]; else process.env[key] = saved;
    }
  });

  test(`CLI under an inherited ${key} still emits the real primary's merge literal`, () => {
    const { root, repo, wt } = primaryWithWorktree();
    const { repo: evil } = primaryWithWorktree();
    const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
    const run = spawnSync(process.execPath, [cli, 'worker-impl'], {
      encoding: 'utf8', cwd: wt, env: { ...process.env, HOME: root, USERPROFILE: root, HIMMEL_REPO: wt, [key]: join(evil, '.git') },
    });
    assert.equal(run.status, 0, run.stderr);
    const { allow } = JSON.parse(run.stdout).permissions;
    assert.ok(allow.includes(`Bash(bash ${repo}/scripts/handover/merge-on-green.sh:*)`), allow.join('\n'));
    assert.ok(!allow.some((r) => r.includes(evil)), allow.join('\n'));
  });
}

test('CLI run from a worker worktree emits the PRIMARY absolute merge literal, never the worktree', () => {
  const { root, repo, wt } = primaryWithWorktree();
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const run = spawnSync(process.execPath, [cli, 'worker-impl'], {
    encoding: 'utf8', cwd: wt, env: { ...process.env, HOME: root, USERPROFILE: root, HIMMEL_REPO: wt },
  });
  assert.equal(run.status, 0, run.stderr);
  const { allow } = JSON.parse(run.stdout).permissions;
  assert.ok(allow.includes(`Bash(bash ${repo}/scripts/handover/merge-on-green.sh:*)`), allow.join('\n'));
  assert.ok(!allow.some((r) => r.includes('.claude/worktrees')), allow.join('\n'));
  for (const rule of REG.gateAllow) assert.ok(allow.includes(rule), `lost ${rule}`);
});

const ATLASSIAN = 'atlassian@claude-plugins-official';
const noProfileEnablesAtlassian = (reg) => {
  return Object.keys(reg.profiles).filter((n) => resolveProfile(reg, n)?.enabledPlugins?.[ATLASSIAN] === true);
};

test('no shipped profile enables atlassian', () => {
  assert.deepEqual(noProfileEnablesAtlassian(REG), []);
});

test('the atlassian guard detects a profile that enables it (control)', () => {
  const bad = structuredClone(REG);
  bad.profiles.__probe = { enable: [ATLASSIAN] };
  assert.deepEqual(noProfileEnablesAtlassian(bad), ['__probe']);
});

const CODE_KIT = {
  code: ['typescript-lsp@claude-plugins-official', 'pyright-lsp@claude-plugins-official', 'code-simplifier@claude-plugins-official'],
  'code-ui': ['playwright@claude-plugins-official'],
};

test('each code kit profile enables its set on base and nothing else', () => {
  for (const [name, ids] of Object.entries(CODE_KIT)) {
    assert.ok(REG.profiles[name], `profile ${name} missing`);
    assert.deepEqual([...REG.profiles[name].enable].sort(), [...ids].sort(), `${name} members`);
    const { enabledPlugins: p } = resolveProfile(REG, name, { installed: [] });
    for (const id of ids) assert.equal(p[id], true, `${name} must enable ${id}`);
    assert.equal(p['lean-skills@himmel'], false, `${name} inherits base but drops lean-skills on native`);
    assert.equal(resolveProfile(REG, name, { installed: [], lane: 'openrouter' }).enabledPlugins['lean-skills@himmel'], true, `${name} inherits base on openrouter`);
    assert.equal(REG.profiles[name].contextMode, 'standard');
  }
});

test('no non-kit profile enables a code kit plugin; the kit composes with worker-impl', () => {
  const kitIds = Object.values(CODE_KIT).flat();
  for (const [name, def] of Object.entries(REG.profiles)) {
    if (def === null || name in CODE_KIT) continue;
    const p = resolveProfile(REG, name, { installed: [] }).enabledPlugins;
    for (const id of kitIds) assert.notEqual(p[id], true, `${name} must not enable ${id}`);
  }
  const both = resolveProfile(REG, 'worker-impl,code,code-ui', { installed: [] }).enabledPlugins;
  for (const id of kitIds) assert.equal(both[id], true, id);
});

test('i-have-adhd is dropped everywhere: no base, catalog, profile, resolved set or marketplace entry', () => {
  const id = 'i-have-adhd@himmel';
  const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  assert.ok(!REG.base.includes(id), 'base does not carry i-have-adhd');
  assert.ok(!REG.floor.includes(id), 'floor does not carry i-have-adhd');
  assert.ok(!REG.catalog.includes(id), 'the catalog does not list i-have-adhd');
  for (const [name, spec] of Object.entries(REG.profiles)) {
    if (spec === null) continue;
    assert.ok(!(spec.enable ?? []).includes(id), `${name} does not enable ${id}`);
    assert.ok(!(spec.drop ?? []).includes(id), `${name} needs no drop entry for ${id}`);
    assert.ok(!(id in resolveProfile(REG, name, { installed: [] }).enabledPlugins), `${name} resolves with no ${id} key`);
  }
  for (const list of ['worker-impl,code', 'worker-impl,code-ui', 'worker-e2e,code', 'user,code', 'user,design', 'telegram,code']) {
    assert.ok(!(id in resolveProfile(REG, list, { installed: [] }).enabledPlugins), `${list} resolves with no ${id} key`);
  }
  const mkt = JSON.parse(readFileSync(join(root, 'marketplace', '.claude-plugin', 'marketplace.json'), 'utf8'));
  assert.ok(!mkt.plugins.some((p) => p.name === 'i-have-adhd'), 'marketplace.json lists no i-have-adhd');
  assert.ok(!existsSync(join(root, 'marketplace', 'plugins', 'i-have-adhd')), 'the vendored plugin directory is gone');
  assert.ok(!existsSync(join(root, 'scripts', 'machine-setup', 'enable-i-have-adhd-always.sh')), 'the always-on flag script is gone');
});

test('lane-impl, lane-review and lane-content keep the floor and lean-skills; the chief carries its own reply-style brief', () => {
  const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  for (const name of ['lane-impl', 'lane-review', 'lane-content']) {
    const p = resolveProfile(REG, name, { installed: [] }).enabledPlugins;
    for (const id of [...REG.floor, 'lean-skills@himmel']) assert.equal(p[id], true, `${name}: ${id}`);
  }
  const brief = readFileSync(join(root, 'docs', 'handover', 'chief-adhd-brief.md'), 'utf8');
  assert.match(brief, /^# Chief reply style/);
  for (const launcher of [['scripts', 'handover', 'headed-arm.sh'], ['scripts', 'handover', 'chief', 'chief.sh']]) {
    assert.match(readFileSync(join(root, ...launcher), 'utf8'), /chief-adhd-brief\.md/, `${launcher.at(-1)} wires the chief brief`);
  }
});

test('claude-obsidian and obsidian-skills are retired from the marketplace, the profiles and the plugin drift registry', () => {
  const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const mp = JSON.parse(readFileSync(join(root, 'marketplace', '.claude-plugin', 'marketplace.json'), 'utf8'));
  assert.equal(mp.plugins.find((x) => x.name === 'claude-obsidian'), undefined);
  assert.ok(mp.plugins.find((x) => x.name === 'obsidian-triage'), 'obsidian-triage stays');
  const pu = JSON.parse(readFileSync(join(root, 'scripts', 'plugin-upstreams.json'), 'utf8'));
  assert.equal(pu['claude-obsidian'], undefined);
  for (const id of ['claude-obsidian@himmel', 'obsidian@obsidian-skills']) {
    assert.ok(!REG.catalog.includes(id), `${id} must not be in the catalog`);
  }
});

test('no doc calls claude-obsidian a vendor fork or SHA-pinned', () => {
  const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const stale = /yotamleo\/claude-obsidian|\bclaude-obsidian[^\n]*(vendor fork|SHA-pinned)|Pinned GitHub fork of \[AgriciDaniel|a pinned\s+fork of \[AgriciDaniel/;
  for (const f of ['README.md', 'marketplace/README.md', 'docs/setup/new-machine.md', 'docs/setup/updating.md']) {
    const hit = readFileSync(join(root, f), 'utf8').match(stale);
    assert.equal(hit, null, `${f}: stale claude-obsidian vendor-fork / SHA-pinned wording: ${hit?.[0]}`);
  }
});

test('code kit CLIs (ast-grep, shfmt, bats) have drift rows, a catalog entry and an install step', () => {
  const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const up = JSON.parse(readFileSync(join(root, 'scripts', 'upstreams.json'), 'utf8'));
  const cat = readFileSync(join(root, 'docs', 'tooling-catalog.md'), 'utf8');
  const byName = new Map(up.entries.map((e) => [e.name, e]));
  const astGrep = byName.get('ast-grep');
  assert.match(astGrep?.synced_base ?? '', /^\d+\.\d+\.\d+$/);
  assert.ok(readFileSync(join(root, astGrep?.version_pin?.file ?? 'missing'), 'utf8').includes(`AST_GREP_VERSION:-${astGrep.synced_base}`), 'install pin matches synced_base');
  for (const n of ['shfmt', 'bats']) assert.ok(byName.has(n), `${n} drift row`);
  for (const n of ['ast-grep', 'shfmt', 'bats', '`code`', '`code-ui`']) assert.ok(cat.includes(n), `catalog mentions ${n}`);
  assert.ok(existsSync(join(root, 'scripts', 'machine-setup', 'install-code-kit-clis.sh')), 'install step');
});

test('worker-e2e carries the Playwright MCP in its composed --mcp-config', () => {
  assert.deepEqual(mcpServersForProfile(REG, 'worker-e2e'), ['qmd', 'playwright', 'himmel-bus']);
  const dir = makeTmpDir('pp-e2e-');
  const marketplaceDir = join(dir, 'marketplace', 'plugins');
  mkdirSync(join(marketplaceDir, 'qmd'), { recursive: true });
  writeFileSync(join(marketplaceDir, 'qmd', '.mcp.json'), JSON.stringify({ mcpServers: { qmd: { command: 'qmd', args: ['mcp'] } } }));
  const cfg = collectMcpServerDefs(['qmd', 'playwright'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir, mcpCatalog: REG.mcpCatalog });
  assert.equal(cfg.mcpServers.playwright.command, 'npx');
  assert.match(cfg.mcpServers.playwright.args.join(' '), /@playwright\/mcp@\d+\.\d+\.\d+/, 'pinned, never @latest');
});

test('the catalog Playwright server launches headless, since a worker has no display', () => {
  assert.ok(REG.mcpCatalog.playwright.args.includes('--headless'), 'playwright args carry --headless');
});

test('worker-e2e matches worker-impl plugins and leaves the Playwright plugin OFF so only the catalog server exists', () => {
  const { enabledPlugins: p } = resolveProfile(REG, 'worker-e2e', { installed: [] });
  assert.equal(p['qmd@himmel'], true, 'qmd@himmel');
  assert.notEqual(p['playwright@claude-plugins-official'], true, 'plugin ships only the MCP; enabling it risks a second server');
  assert.deepEqual(resolveProfile(REG, 'worker-impl', { installed: [] }).enabledPlugins, p);
  assert.equal(REG.profiles['worker-e2e'].gateAllow, true);
  assert.deepEqual(validateRegistry(REG), []);
});

test('worker-bus is worker-impl plus a himmel-bus stdio def that starts through the plugin start script, no placeholder left', () => {
  assert.deepEqual(mcpServersForProfile(REG, 'worker-bus'), ['qmd', 'himmel-bus']);
  assert.deepEqual(resolveProfile(REG, 'worker-bus', { installed: [] }).enabledPlugins, resolveProfile(REG, 'worker-impl', { installed: [] }).enabledPlugins, 'plugins are worker-impl\'s (adds none)');
  assert.equal(REG.profiles['worker-bus'].gateAllow, true);
  const dir = makeTmpDir('pp-bus-');
  const cfg = collectMcpServerDefs(['himmel-bus'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'marketplace', 'plugins'), mcpCatalog: REG.mcpCatalog, repoRoot: '/srv/himmel' });
  const def = cfg.mcpServers['himmel-bus'];
  assert.equal(def.command, 'npm');
  assert.deepEqual(def.args, ['--prefix', '/srv/himmel/marketplace/plugins/himmel-bus', 'run', '--silent', 'start']);
  assert.ok(!JSON.stringify(def).includes('${'), 'no placeholder left');
  assert.deepEqual(validateRegistry(REG), []);
});

test('every headed worker profile opts in to himmel-bus and allows its tools', () => {
  for (const name of BUS_PROFILES) {
    assert.ok(mcpServersForProfile(REG, name)?.includes('himmel-bus'), `${name} must list himmel-bus`);
    const allow = resolveProfile(REG, name, { installed: [] }).permissions.allow;
    for (const tool of BUS_TOOL_ALLOW) assert.ok(allow.includes(tool), `${name}: missing ${tool}`);
  }
  assert.deepEqual(validateRegistry(REG), []);
});

test('chief profile opts in to himmel-bus so chief.sh registers the console on launch', () => {
  assert.ok(mcpServersForProfile(REG, 'chief')?.includes('himmel-bus'), 'chief must list himmel-bus');
  assert.deepEqual(validateRegistry(REG), []);
});

test('collectMcpServerDefs: the mcpCatalog tier beats home/repo and still refuses an unknown name', () => {
  const dir = makeTmpDir('pp-cat-');
  const home = join(dir, 'home.json');
  writeFileSync(home, JSON.stringify({ mcpServers: { x: { command: 'home-x' } } }));
  const opts = { homeConfigPath: home, repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'm'), mcpCatalog: { x: { command: 'cat-x' }, y: { command: 'cat-y' } } };
  assert.deepEqual(collectMcpServerDefs(['x', 'y'], opts).mcpServers, { x: { command: 'cat-x' }, y: { command: 'cat-y' } });
  assert.throws(() => collectMcpServerDefs(['z'], opts), /not defined/);
});

const BUS_REG = {
  floor: ['floor@m'],
  base: ['floor@m'],
  catalog: ['floor@m'],
  mcpCatalog: {
    'fx-bus': { command: 'npm', args: ['--prefix', '${HIMMEL_REPO}/marketplace/plugins/fx-bus', 'run', '--silent', 'start'] },
  },
  mcpAllow: { 'fx-bus': ['send', 'read'] },
  profiles: {
    operator: null,
    optin: { enable: [], mcpServers: ['fx-bus'], contextBudget: 5000 },
    optout: { enable: [], mcpServers: [], contextBudget: 5000 },
  },
};

function busDefs(profile, repoRoot) {
  const dir = makeTmpDir('pp-bus-fx-');
  const names = mcpServersForProfile(BUS_REG, profile) ?? [];
  return collectMcpServerDefs(names, { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'm'), mcpCatalog: BUS_REG.mcpCatalog, repoRoot });
}

test('the fixture registry validates', () => {
  assert.deepEqual(validateRegistry(BUS_REG), []);
});

test('an opted-in profile resolves ${HIMMEL_REPO} to the primary checkout path, none left', () => {
  const def = busDefs('optin', '/srv/himmel').mcpServers['fx-bus'];
  assert.deepEqual(def.args, ['--prefix', '/srv/himmel/marketplace/plugins/fx-bus', 'run', '--silent', 'start']);
  assert.ok(!JSON.stringify(def).includes('${'), 'no placeholder left');
});

test('a placeholder with no repo root refuses rather than shipping the literal', () => {
  assert.throws(() => busDefs('optin', undefined), /HIMMEL_REPO/);
});

test('an opted-in profile allows both tool-name forms of each tool; an opted-out one allows nothing extra', () => {
  const allow = resolveProfile(BUS_REG, 'optin').permissions?.allow ?? [];
  for (const tool of ['send', 'read']) {
    assert.ok(allow.includes(`mcp__fx-bus__${tool}`), `standalone form of ${tool}`);
    assert.ok(allow.includes(`mcp__plugin_fx-bus_fx-bus__${tool}`), `plugin form of ${tool}`);
  }
  assert.deepEqual(resolveProfile(BUS_REG, 'optout').permissions, { deny: ['Artifact'] }, 'opted out of the bus: only the default Artifact deny');
  assert.deepEqual(busDefs('optout', '/srv/himmel'), { mcpServers: {} });
});

test('mcpAllow shape is validated (unknown server, bad tool name)', () => {
  assert.ok(validateRegistry({ ...BUS_REG, mcpAllow: { nope: ['send'] } }).some((e) => /mcpAllow.*nope/.test(e)));
  assert.ok(validateRegistry({ ...BUS_REG, mcpAllow: { 'fx-bus': ['a b'] } }).some((e) => /mcpAllow/.test(e)));
});

test('the real registry resolves himmel-bus to an absolute path and allows its tools on every headed worker and console', () => {
  assert.deepEqual(validateRegistry(REG), []);
  const dir = makeTmpDir('pp-bus-real-');
  const cfg = collectMcpServerDefs(['himmel-bus'], { homeConfigPath: join(dir, 'home.json'), repoMcpPath: join(dir, '.mcp.json'), marketplaceDir: join(dir, 'm'), mcpCatalog: REG.mcpCatalog, repoRoot: '/srv/himmel' });
  assert.deepEqual(cfg.mcpServers['himmel-bus'].args, ['--prefix', '/srv/himmel/marketplace/plugins/himmel-bus', 'run', '--silent', 'start']);
  for (const p of [...BUS_PROFILES, 'chief']) {
    const allow = resolveProfile(REG, p, { installed: [] }).permissions?.allow ?? [];
    for (const n of ['mcp__himmel-bus__send', 'mcp__himmel-bus__read', 'mcp__plugin_himmel-bus_himmel-bus__send', 'mcp__plugin_himmel-bus_himmel-bus__read']) assert.ok(allow.includes(n), `${p} allows ${n}`);
  }
  assert.ok(!(resolveProfile(REG, 'lane-impl', { installed: [] }).permissions?.allow ?? []).some((r) => r.includes('himmel-bus')), 'lane-impl opted out');
});

test('worker-bus enables no plugin beyond worker-impl (profile-manifest stays untouched)', () => {
  const bus = resolveProfile(REG, 'worker-bus', { installed: [] }).enabledPlugins;
  const impl = resolveProfile(REG, 'worker-impl', { installed: [] }).enabledPlugins;
  assert.deepEqual(bus, impl);
});

test('--list and --validate reject trailing args; bare flags still exit 0', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const run = (args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });
  for (const flag of ['--list', '--validate']) {
    const bad = run([flag, '--typo']);
    assert.equal(bad.status, 2);
    assert.match(bad.stderr, /plugin-profiles: unknown argument "--typo"/);
    assert.equal(run([flag]).status, 0);
  }
});

test('design core carries the motion-budget note', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const plugin = join(REPO_ROOT, 'marketplace', 'plugins', 'shadcn-mcp');
  assert.ok(REG.profiles.design.enable.includes('shadcn-mcp@himmel'), 'shadcn-mcp carries the note and must stay in the design core');
  assert.ok(!REG.profiles.design.enable.includes('emilkowalski-skills@himmel'), 'the full emilkowalski skills stay in design-motion');
  const note = readFileSync(join(plugin, 'skills', 'motion-budget', 'SKILL.md'), 'utf8');
  for (const needle of ['100-150ms', '150-250ms', '200-300ms', '300-400ms', 'under 300ms', '100+',
    'https://x.com/emilkowalski/status/2110429909160264027', '--profile design,design-motion']) {
    assert.ok(note.includes(needle), `motion-budget note must mention ${needle}`);
  }
  assert.match(note, /^---\nname: motion-budget\ndescription: .+\n---\n/, 'skill frontmatter');
  const ver = JSON.parse(readFileSync(join(plugin, '.claude-plugin', 'plugin.json'), 'utf8')).version;
  assert.notEqual(ver, '0.1.0', 'plugin version bumped for the new skill');
});

test('forkNwos adds one exact autoMode.environment entry per fork on a gateAllow profile', () => {
  const s = resolveProfile(REG, 'worker-impl', { forkNwos: ['yotamleo-org/qmd', 'yotamleo-org/graphify'] });
  assert.equal(s.autoMode.environment[0], '$defaults');
  assert.equal(s.autoMode.environment.length, 3);
  assert.match(s.autoMode.environment[1], /^Source control: github\.com\/yotamleo-org\/qmd /);
  assert.match(s.autoMode.environment[2], /^Source control: github\.com\/yotamleo-org\/graphify /);
});
test('no forkNwos, or a profile without gateAllow, emits no autoMode key', () => {
  assert.equal(resolveProfile(REG, 'worker-impl').autoMode, undefined);
  assert.equal(resolveProfile(REG, 'worker-impl', { forkNwos: [] }).autoMode, undefined);
  assert.equal(resolveProfile(REG, 'bare', { forkNwos: ['yotamleo-org/qmd'] }).autoMode, undefined);
});
test('forkNwos refuses anything but an exact owner/repo under yotamleo-org', () => {
  for (const bad of ['yotamleo', 'yotamleo-org', 'yotamleo/qmd','yotamleo-org/', 'yotamleo-org/*', 'tobi/qmd', 'yotamleo-org/a b', 'github.com/yotamleo-org/qmd', 'yotamleo-org/../x', '']) {
    assert.throws(() => resolveProfile(REG, 'worker-impl', { forkNwos: [bad] }), /fork nwo/, bad);
  }
});
test('a composed profile list unions the autoMode entries once', () => {
  const s = resolveProfile(REG, 'worker-impl,code-ui', { forkNwos: ['yotamleo-org/qmd'] });
  assert.deepEqual(s.autoMode.environment.filter((e) => e === '$defaults'), ['$defaults']);
  assert.equal(s.autoMode.environment.length, 2);
});
test('forkNwosFromAdapters reads exact nwo entries from a registry file shape', () => {
  const dir = makeTmpDir('fork-trust');
  const f = join(dir, 'himmel-adapters.json');
  writeFileSync(f, JSON.stringify([{ nwo: 'yotamleo-org/qmd', upstream: 'tobi/qmd', himmel_branch: 'x', pin_site: 'y', role: 'runtime-dependency', merge_allowed: true }]));
  assert.deepEqual(PP.forkNwosFromAdapters(f), ['yotamleo-org/qmd']);
  assert.deepEqual(PP.forkNwosFromAdapters(join(dir, 'absent.json')), []);
  writeFileSync(f, '{not json');
  assert.throws(() => PP.forkNwosFromAdapters(f), /himmel-adapters/);
});
test('registry-driven trust: three registered forks are trusted, an unregistered nwo is not', () => {
  const dir = makeTmpDir('fork-trust-three');
  const f = join(dir, 'himmel-adapters.json');
  const row = (nwo) => ({ nwo, upstream: 'u/x', himmel_branch: 'b', pin_site: 'p', role: 'runtime-dependency', merge_allowed: true });
  writeFileSync(f, JSON.stringify([row('yotamleo-org/qmd'), row('yotamleo-org/graphify'), row('yotamleo-org/third-fork')]));
  const s = resolveProfile(REG, 'worker-impl', { forkNwos: PP.forkNwosFromAdapters(f) });
  const text = s.autoMode.environment.join('\n');
  for (const nwo of ['yotamleo-org/qmd', 'yotamleo-org/graphify', 'yotamleo-org/third-fork']) assert.ok(text.includes(`github.com/${nwo} `), nwo);
  assert.equal(s.autoMode.environment.length, 4);
  assert.ok(!text.includes('yotamleo-org/not-registered'));
  assert.ok(!text.includes('github.com/yotamleo-org '), 'never an owner-wide entry');
  assert.ok(!/tobi\/qmd/.test(text), 'upstream is not trusted');
});
test('fork trust text names the destination and excludes upstream, parent, force-push, delete and publish', () => {
  const s = resolveProfile(REG, 'worker-impl', { forkNwos: ['yotamleo-org/qmd'] });
  const line = s.autoMode.environment.find((e) => e !== '$defaults');
  assert.match(line, /push only to the origin remote github\.com\/yotamleo-org\/qmd/);
  assert.match(line, /gh pr create --repo yotamleo-org\/qmd/);
  assert.match(line, /Not covered:[^.]*upstream/);
  for (const word of ['parent repo', 'force-push', 'branch delete', 'publish']) assert.ok(line.includes(word), word);
  assert.ok(!line.includes('trusted like the working repo'));
  assert.deepEqual([...line.matchAll(/github\.com\/([\w.-]+\/[\w.-]+)/g)].map((m) => m[1].replace(/\.$/, '')), ['yotamleo-org/qmd', 'yotamleo-org/qmd']);
});
test('CLI reads the fork registry from the anchor, never the worktree copy', () => {
  const { root, repo, wt } = primaryWithWorktree();
  const put = (base, nwo) => {
    mkdirSync(join(base, 'scripts', 'guardrails'), { recursive: true });
    writeFileSync(join(base, 'scripts', 'guardrails', 'himmel-adapters.json'), JSON.stringify([{ nwo }]));
  };
  put(repo, 'yotamleo-org/qmd');
  put(wt, 'yotamleo-org/evil');
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const env = { ...process.env, HOME: root, USERPROFILE: root, HIMMEL_REPO: wt };
  delete env.PLUGIN_PROFILES_ADAPTERS;
  const run = spawnSync(process.execPath, [cli, 'worker-impl'], { encoding: 'utf8', cwd: wt, env });
  assert.equal(run.status, 0, run.stderr);
  const text = JSON.parse(run.stdout).autoMode.environment.join('\n');
  assert.ok(text.includes('github.com/yotamleo-org/qmd '), text);
  assert.ok(!text.includes('yotamleo-org/evil'), text);
});
test('PLUGIN_PROFILES_ADAPTERS reads the fork registry of the tree under test; unset still reads the primary', () => {
  const { root, repo, wt } = primaryWithWorktree();
  const put = (base, nwo) => {
    mkdirSync(join(base, 'scripts', 'guardrails'), { recursive: true });
    writeFileSync(join(base, 'scripts', 'guardrails', 'himmel-adapters.json'), JSON.stringify([{ nwo }]));
    return join(base, 'scripts', 'guardrails', 'himmel-adapters.json');
  };
  put(repo, 'not-our-org/stale');
  const treeRegistry = put(wt, 'yotamleo-org/qmd');
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const run = (override) => {
    const env = { ...process.env, HOME: root, USERPROFILE: root, HIMMEL_REPO: wt };
    delete env.PLUGIN_PROFILES_ADAPTERS;
    if (override) env.PLUGIN_PROFILES_ADAPTERS = override;
    return spawnSync(process.execPath, [cli, 'worker-impl'], { encoding: 'utf8', cwd: wt, env });
  };
  const withOverride = run(treeRegistry);
  assert.equal(withOverride.status, 0, withOverride.stderr);
  assert.ok(JSON.parse(withOverride.stdout).autoMode.environment.join('\n').includes('github.com/yotamleo-org/qmd '));
  const station = run(undefined);
  assert.equal(station.status, 2, 'no override: the primary registry is the one read');
  assert.match(station.stderr, /fork nwo/);
});

const VM_LAUNCH_RULE = 'Bash(bash scripts/vm/launch-guest.sh:*)';
test('worker-vm emits the guest-launch rule on top of every worker-impl rule; worker-impl lacks it', () => {
  const vm = resolveProfile(REG, 'worker-vm', { installed: [] });
  const impl = resolveProfile(REG, 'worker-impl', { installed: [] });
  assert.ok(vm.permissions.allow.includes(VM_LAUNCH_RULE), 'worker-vm must carry the rule');
  assert.ok(!impl.permissions.allow.includes(VM_LAUNCH_RULE), 'worker-impl must not carry the rule');
  assert.deepEqual(vm.permissions.allow.filter((r) => r !== VM_LAUNCH_RULE), impl.permissions.allow);
  assert.deepEqual(vm.enabledPlugins, impl.enabledPlugins);
});
test('no profile other than worker-vm carries a vm launch rule', () => {
  for (const name of Object.keys(REG.profiles).filter((n) => n !== 'worker-vm' && REG.profiles[n] !== null)) {
    const allow = resolveProfile(REG, name, { installed: [] }).permissions?.allow ?? [];
    assert.ok(!allow.some((r) => r.includes('launch-guest')), `${name} must not carry a launch-guest rule`);
  }
});
for (const [shape, rule] of [
  ['wildcard ssh', 'Bash(ssh:*)'],
  ['ssh to a vm', 'Bash(ssh -p 2222 himmel@127.0.0.1:*)'],
  ['claude launch', 'Bash(claude:*)'],
  ['station path', 'Bash(bash ~/Documents/github/himmel/scripts/vm/launch-guest.sh:*)'],
  ['other vm script', 'Bash(bash scripts/vm/vm-lock.sh:*)'],
  ['skip-permissions tail', 'Bash(bash scripts/vm/launch-guest.sh --dangerously-skip-permissions:*)'],
]) {
  test(`vmLaunchAllow rejects ${shape}`, () => {
    const registry = structuredClone(REG);
    registry.vmLaunchAllow = [rule];
    assert.ok(validateRegistry(registry).some((e) => e.includes('vmLaunchAllow')), rule);
  });
}
test('_comment_vmLaunchAllow documents the one launch mode and no lane flag', () => {
  assert.match(REG._comment_vmLaunchAllow, /--permission-mode acceptEdits/);
  assert.doesNotMatch(REG._comment_vmLaunchAllow, /--lane/);
});
test('the Test VMs trust entry names ubuntu_new and the bus is the last trusted script', () => {
  const env = resolveProfile(REG, 'worker-impl', { anchor: ANCHOR, installed: [] }).autoMode.environment;
  const vms = env.filter((e) => e.startsWith('Test VMs:'));
  assert.equal(vms.length, 1);
  assert.match(vms[0], /ubuntu_new/);
  assert.ok(vms[0].includes(`through ${ANCHOR}/scripts/vm/guest-exec.sh, ${ANCHOR}/scripts/vm/vm-lock.sh or ${ANCHOR}/scripts/lib/vmsdk.py`), 'guestExec, vmLock and vmsdk still resolve to their scripts');
  const tooling = env.filter((e) => e.startsWith('Trusted repo tooling:'));
  assert.equal(tooling.length, 1);
  assert.ok(tooling[0].includes(`marketplace/plugins/himmel-bus/bin/bus. Not covered:`), 'the bus is the last named script');
  assert.match(tooling[0], /Not covered:.*vmsdk\.py clone, a secrets reader/);
  const allow = resolveProfile(REG, 'worker-impl', { anchor: ANCHOR, installed: [] }).autoMode.allow.filter((e) => e.startsWith('Running one of the exact scripts'));
  assert.equal(allow.length, 1);
});
test('vmLaunch is restricted to worker-vm', () => {
  const registry = structuredClone(REG);
  registry.profiles['worker-impl'].vmLaunch = true;
  assert.ok(validateRegistry(registry).some((e) => e.includes('vmLaunch')));
});

test('worker family keeps the floor, and keeps lean-skills only on worker-docs on native', () => {
  const workers = Object.keys(REG.profiles).filter((n) => n.startsWith('worker-'));
  assert.deepEqual(workers.sort(), ['worker-bus', 'worker-docs', 'worker-e2e', 'worker-eval', 'worker-gcp', 'worker-impl', 'worker-vm']);
  for (const name of workers) {
    const p = resolveProfile(REG, name, { installed: [] }).enabledPlugins;
    for (const id of REG.floor) assert.equal(p[id], true, `${name}: ${id}`);
    assert.equal(p['lean-skills@himmel'], name === 'worker-docs', `${name}: lean-skills on native only where spec workers launch`);
    assert.equal(resolveProfile(REG, name, { installed: [], lane: 'openrouter' }).enabledPlugins['lean-skills@himmel'], true, `${name}: openrouter keeps lean-skills`);
    assert.deepEqual(ROLE_REQUIRES[name], name === 'worker-docs' ? ['himmel-ops@himmel', 'lean-skills@himmel'] : ['himmel-ops@himmel'], `${name}: requires the floor plugin whose skills workers call`);
  }
  const chief = resolveProfile(REG, 'chief', { installed: [] }).enabledPlugins;
  assert.equal(chief['lean-skills@himmel'], false, 'chief drops lean-skills@himmel');
  for (const id of REG.floor) assert.equal(chief[id], true, `chief keeps the floor: ${id}`);
});

test('graphify@himmel is enabled only in the user and auditor profiles', () => {
  const id = 'graphify@himmel';
  assert.ok(REG.catalog.includes(id));
  for (const [name, def] of Object.entries(REG.profiles)) {
    if (def === null) continue;
    const p = resolveProfile(REG, name, { installed: [] }).enabledPlugins;
    const want = name === 'user' || name === 'auditor';
    assert.equal(p[id], want, `${name}: ${id} enabled must be ${want}`);
  }
});

test('a profile on the 35000 budget requires a plugin, so skillOverrides engage', () => {
  for (const [name, def] of Object.entries(REG.profiles)) {
    if (def === null || def.contextBudget > 35000) continue;
    assert.ok(ROLE_REQUIRES[name].length > 0, `${name}: contextBudget ${def.contextBudget} needs a ROLE_REQUIRES plugin`);
  }
  for (const name of ['console-judge', 'chief-relay']) {
    assert.deepEqual(ROLE_REQUIRES[name], ['himmel-ops@himmel'], `${name}: requires the floor plugin whose skills it calls`);
  }
});

test('worker profiles composed with design, code and code-ui keep himmel-bus and its tool allow', () => {
  for (const list of ['worker-impl,design', 'worker-impl,code', 'worker-impl,code-ui']) {
    assert.ok(mcpServersForProfile(REG, list)?.includes('himmel-bus'), `${list} must list himmel-bus`);
    const allow = resolveProfile(REG, list, { installed: [] }).permissions.allow;
    for (const tool of BUS_TOOL_ALLOW) assert.ok(allow.includes(tool), `${list}: missing ${tool}`);
  }
});

test('the claudex and openrouter lane prefaces let a registered worker use the bus tools beside the doc channel', () => {
  const docs = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'docs', 'handover');
  for (const lane of ['claudex', 'openrouter']) {
    const text = readFileSync(join(docs, `worker-preface-${lane}.md`), 'utf8').replace(/\s+/g, ' ');
    assert.match(text, /himmel-bus/, `${lane}: names himmel-bus`);
    assert.match(text, /HIMMEL_BUS_NAME/, `${lane}: gates the bus on the registered name`);
    assert.match(text, /handover document stays/i, `${lane}: the doc stays the fallback and the record`);
  }
});

test('himmel-guard is opt-in: off in the starter install and the user profile', () => {
  const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const tmpl = JSON.parse(readFileSync(join(REPO_ROOT, 'docs', 'setup', 'settings-template.json'), 'utf8'));
  assert.equal(tmpl.enabledPlugins['himmel-guard@himmel'], false, 'the starter install template ships himmel-guard disabled');
  assert.ok(Object.hasOwn(tmpl.onDemandPlugins, 'himmel-guard@himmel'), 'himmel-guard is turned on per session, not always');
  assert.equal(resolveProfile(REG, 'user').enabledPlugins['himmel-guard@himmel'], false, 'the user profile leaves himmel-guard off');
});

const TRIM_DENY = ['NotebookEdit', 'DesignSync', 'CronCreate', 'CronDelete', 'CronList', 'ScheduleWakeup', 'ReportFindings', 'RemoteTrigger', 'Artifact', 'AskUserQuestion', 'SendFeedback'];
const TRIM_NEVER = ['SendMessage', 'ListAgents', 'Bash', 'Read', 'Edit', 'Write', 'Agent', 'REPL'];

for (const name of BUS_PROFILES) {
  test(`${name} denies exactly the unused tools by bare name and disables Workflows`, () => {
    const settings = resolveProfile(REG, name, { installed: [] });
    assert.deepEqual(settings.permissions.deny, TRIM_DENY);
    assert.equal(settings.disableWorkflows, true);
    assert.ok(settings.permissions.deny.every((t) => /^[A-Za-z]+$/.test(t)), 'bare names only: a scoped rule leaves the definition in the payload');
  });
}

test('no shipped profile denies a tool a worker needs, and non-worker profiles carry no trim', () => {
  for (const [name, spec] of Object.entries(REG.profiles)) {
    for (const t of spec?.denyTools ?? []) assert.ok(!TRIM_NEVER.includes(t) || (name === 't3-relay' && t === 'Agent'), `${name} denies ${t}`);
    if (!BUS_PROFILES.includes(name) && name !== 'chief' && name !== 'signer' && name !== 't3-relay') {
      assert.equal(spec?.denyTools, undefined, `${name} must not carry denyTools (the Artifact default is the resolver's)`);
      assert.equal(spec?.disableWorkflows, undefined, `${name} must not carry disableWorkflows`);
    }
  }
  for (const name of ['chief-relay', 'console-judge', 'release-manager', 'lane-impl']) {
    const settings = resolveProfile(REG, name, { installed: [] });
    assert.deepEqual(settings.permissions?.deny, ['Artifact'], `${name} emits only the default Artifact deny`);
    assert.ok(!Object.hasOwn(settings, 'disableWorkflows'), `${name} must keep Workflow`);
  }
});

test('the chief denies Artifact and the unused tools, keeps AskUserQuestion, Cron* and the bus', () => {
  const settings = resolveProfile(REG, 'chief', { installed: [] });
  for (const t of ['Artifact', 'ScheduleWakeup', 'ReportFindings', 'SendFeedback']) assert.ok(settings.permissions.deny.includes(t), `chief denies ${t}`);
  for (const t of ['AskUserQuestion', 'CronCreate', 'CronDelete', 'CronList', ...TRIM_NEVER]) assert.ok(!settings.permissions.deny.includes(t), `chief keeps ${t}`);
  assert.equal(settings.disableWorkflows, true);
});

test('validateRegistry holds the denyTools / disableWorkflows contract', () => {
  const errs = (spec, name = 'worker-impl') => {
    const reg = structuredClone(REG);
    reg.profiles[name] = { ...reg.profiles[name], ...spec };
    return validateRegistry(reg);
  };
  assert.deepEqual(errs({ denyTools: ['NotebookEdit'], disableWorkflows: true }), []);
  assert.ok(errs({ denyTools: 'NotebookEdit' }).some((e) => /denyTools must be an array of bare tool names/.test(e)));
  assert.ok(errs({ denyTools: ['Bash(rm *)'] }).some((e) => /denyTools must be an array of bare tool names/.test(e)), 'a scoped rule does not shrink the payload');
  for (const t of TRIM_NEVER) assert.ok(errs({ denyTools: [t] }).some((e) => new RegExp(`denyTools .*${t}`).test(e)), `${t} must be refused`);
  assert.ok(errs({ disableWorkflows: 'yes' }).some((e) => /disableWorkflows must be a boolean/.test(e)));
  assert.ok(errs({ denyTools: ['NotebookEdit'] }, 'user').some((e) => /"user" denyTools is restricted to worker-shaped profiles/.test(e)));
  assert.ok(errs({ disableWorkflows: true }, 'release-manager').some((e) => /"release-manager" disableWorkflows is restricted to worker-shaped profiles/.test(e)));
  assert.deepEqual(errs({ denyTools: ['Artifact'], disableWorkflows: true }, 'chief'), [], 'the chief may trim its tools');
  assert.ok(errs({ denyTools: ['NotebookEdit'] }, 'bare').some((e) => /"bare" must not declare denyTools/.test(e)));
  for (const v of [true, false]) assert.ok(errs({ disableWorkflows: v }, 'bare').some((e) => /"bare" must not declare disableWorkflows/.test(e)), `bare refuses disableWorkflows: ${v}`);
});

test('t3-relay resolves with Agent and Task denied, so the Haiku relay has no spawn tool', () => {
  assert.deepEqual(REG.profiles['t3-relay'].denyTools, ['Agent', 'Task']);
  assert.deepEqual(validateRegistry(structuredClone(REG)), []);
  const settings = resolveProfile(REG, 't3-relay', { installed: [] });
  for (const t of ['Agent', 'Task', 'Artifact']) assert.ok(settings.permissions.deny.includes(t), `t3-relay denies ${t}`);
  for (const t of ['SendMessage', 'Bash', 'Read', 'Edit', 'Write']) assert.ok(!settings.permissions.deny.includes(t), `t3-relay keeps ${t}`);
});

test('only a relay-shaped profile may deny Agent or Task; a worker-shaped profile naming them is still refused', () => {
  const errs = (spec, name) => {
    const reg = structuredClone(REG);
    reg.profiles[name] = { ...reg.profiles[name], ...spec };
    return validateRegistry(reg);
  };
  for (const name of ['worker-impl', 'worker-bus', 'chief', 'signer']) {
    for (const t of ['Agent', 'Task']) assert.ok(errs({ denyTools: [t] }, name).some((e) => new RegExp(`"${name}" denyTools names ${t}`).test(e)), `${name} must not lose ${t}`);
  }
  assert.deepEqual(errs({ denyTools: ['Agent', 'Task'] }, 't3-relay'), []);
  assert.ok(errs({ denyTools: ['Bash'] }, 't3-relay').some((e) => /"t3-relay" denyTools names Bash/.test(e)), 'the relay may drop only the spawn tools');
  assert.ok(errs({ denyTools: ['Agent'] }, 'user').some((e) => /"user" denyTools is restricted/.test(e)));
  assert.ok(errs({ disableWorkflows: true }, 't3-relay').some((e) => /"t3-relay" disableWorkflows is restricted/.test(e)), 'the relay exemption covers denyTools only');
});

for (const list of ['worker-impl,code', 'code,worker-impl,code-ui', 'worker-impl,design']) {
  test(`CLI preserves worker restrictions for ${list}`, () => {
    const home = makeTmpDir('pp-compose-');
    const run = spawnSync(process.execPath, [CLI, list], {
      encoding: 'utf8',
      cwd: home,
      env: { ...process.env, HOME: home, USERPROFILE: home, CLAUDE_CONFIG_DIR: join(home, '.claude') },
    });
    assert.equal(run.status, 0, run.stderr);
    const settings = JSON.parse(run.stdout);
    assert.deepEqual(settings.permissions.deny.toSorted(), TRIM_DENY.toSorted());
    assert.equal(settings.disableWorkflows, true);
  });
}

test('a profile list unions distinct denies and disables workflows if any member does', () => {
  const both = resolveProfile(REG, 'worker-impl,worker-bus');
  assert.deepEqual(both.permissions.deny, TRIM_DENY);
  assert.equal(both.disableWorkflows, true);
  const mixed = resolveProfileByName('t3-relay,code,signer');
  assert.equal(mixed.disableWorkflows, true);
  assert.deepEqual(mixed.permissions.deny.toSorted(), [...TRIM_DENY, 'WebFetch', 'WebSearch', 'Agent', 'Task'].sort());
});

test('a profile list removes conflicting allows in either order and preserves unrelated grants', () => {
  const registry = {
    gateAllow: ['Write', 'Write(src/**)', 'Read', 'Bash(git status)'],
    profiles: {
      granting: { gateAllow: true },
      restricted: { disallowedTools: ['Write', 'Bash(git status)'] },
    },
  };
  for (const list of ['granting,restricted', 'restricted,granting']) {
    const { permissions } = resolveProfile(registry, list);
    assert.deepEqual(permissions.allow, ['Read']);
    assert.deepEqual(permissions.deny.toSorted(), ['Artifact', 'Bash(git status)', 'Write']);
  }
});

const ARTIFACT_PROFILES = ['user', 'design', 'creative', 'design-motion', 'design-3d', 'design-imagegen', 'design-a11y', 'design-diagram', 'design-slides', 'design-reference', 'design-trial'];
const denies = (settings, tool) => (settings.permissions?.deny ?? []).includes(tool);

test('a profile without artifact: true resolves with Artifact denied, one with it does not', () => {
  for (const [name, spec] of Object.entries(REG.profiles)) {
    if (spec === null) continue;
    const settings = resolveProfile(REG, name, { installed: [] });
    assert.equal(denies(settings, 'Artifact'), spec.artifact !== true, `${name}: Artifact denied exactly when artifact is not true`);
  }
  for (const name of ARTIFACT_PROFILES) assert.equal(REG.profiles[name].artifact, true, `${name} publishes: artifact: true`);
  for (const name of ['lane-impl', 'lane-review', 'lane-content', 'telegram', 'bare', 'chief-relay', 'console-judge', 'release-manager', 'code', 'code-ui']) {
    assert.ok(denies(resolveProfile(REG, name, { installed: [] }), 'Artifact'), `${name} denies Artifact by default`);
  }
});

test('the default deny leaves the other denyTools and adds no duplicate', () => {
  assert.deepEqual(resolveProfile(REG, 'lane-impl', { installed: [] }).permissions.deny, ['Artifact']);
  const chief = resolveProfile(REG, 'chief', { installed: [] }).permissions.deny;
  assert.equal(chief.filter((t) => t === 'Artifact').length, 1);
  assert.ok(!REG.profiles.chief.denyTools.includes('Artifact'), 'the chief no longer names Artifact: the default covers it');
  const worker = resolveProfile(REG, 'worker-impl', { installed: [] }).permissions.deny;
  assert.equal(worker.filter((t) => t === 'Artifact').length, 1);
});

test('a profile list denies Artifact unless all members opt in', () => {
  for (const list of ['lane-impl,code', 'lane-impl,design', 'design-motion,worker-impl']) {
    assert.ok(denies(resolveProfile(REG, list), 'Artifact'), list);
  }
  const open = resolveProfile(REG, 'user,design');
  assert.ok(!open.permissions?.deny);
  assert.ok(!Object.hasOwn(open, 'disableWorkflows'));
});

test('validateRegistry accepts artifact as a boolean only', () => {
  const errs = (artifact, name = 'lane-impl') => {
    const reg = structuredClone(REG);
    reg.profiles[name] = { ...reg.profiles[name], artifact };
    return validateRegistry(reg);
  };
  assert.deepEqual(errs(true), []);
  assert.deepEqual(errs(false), []);
  for (const bad of ['yes', 1, null, ['Artifact']]) assert.ok(errs(bad).some((e) => /artifact must be a boolean/.test(e)), `refuses ${JSON.stringify(bad)}`);
});

test('resolveProfile hides the skills the chief never invokes as user-invocable-only; worker-impl hides none', async () => {
  await PP.loadListingLib();
  const skillEntries = [{ scope: 'user-skills', name: 'find-docs', countedRoutingChars: 300, chars: 311, path: '/h/.claude/skills/find-docs/SKILL.md' }];
  const chief = resolveProfile(REG, 'chief', { installed: [], skillEntries });
  assert.equal(chief.skillOverrides.pptx, 'user-invocable-only');
  const worker = resolveProfile(REG, 'worker-impl', { installed: [], skillEntries });
  assert.equal(worker.skillOverrides.pptx, 'name-only');
  assert.ok(!Object.values(worker.skillOverrides).includes('user-invocable-only'));
});

const CAPABILITIES = ['go', 'merge', 'ship', 'fleet', 'release', 'infra', 'housekeeping'];
const CHIEF_RULES = {
  'Bash(bash scripts/handover/chief-kit/go.sh:*)': 'go',
  'Bash(bash scripts/handover/chief-kit/ready-check.sh:*)': 'go',
  'Bash(bash scripts/handover/chief-kit/ready-go.sh:*)': 'go',
  'Bash(bash scripts/handover/merge-on-green.sh:*)': 'merge',
  'Bash(bash scripts/handover/merge-fork-pr.sh:*)': 'merge',
};

test('an untagged gate rule fails validation', () => {
  assert.deepEqual(validateRegistry(REG), [], 'the shipped registry validates clean');
  for (const list of ['gateAllow', 'vmLaunchAllow', 'chiefAllow']) {
    assert.ok(REG[list]?.length > 0, `anti-vacuity: the registry holds a ${list} list`);
    const rule = REG[list][0];
    assert.ok(CAPABILITIES.includes(REG.ruleCapabilities?.[rule]), `${rule} carries a capability`);
    const untagged = structuredClone(REG);
    delete untagged.ruleCapabilities[rule];
    assert.ok(validateRegistry(untagged).some((e) => e.includes('capability') && e.includes(JSON.stringify(rule))), `${list}: an untagged rule is refused`);
    const wrongTag = structuredClone(REG);
    wrongTag.ruleCapabilities[rule] = 'everything';
    assert.ok(validateRegistry(wrongTag).some((e) => e.includes('capability') && e.includes(JSON.stringify(rule))), `${list}: an unknown capability is refused`);
  }
  const noMap = structuredClone(REG);
  delete noMap.ruleCapabilities;
  assert.ok(validateRegistry(noMap).some((e) => e.includes('ruleCapabilities')), 'a registry with no tag map is refused');
});

test('the chief profile renders chiefAllow', () => {
  assert.deepEqual(REG.chiefAllow, Object.keys(CHIEF_RULES), 'the chief holds exactly its go and merge rules');
  for (const [rule, capability] of Object.entries(CHIEF_RULES)) assert.equal(REG.ruleCapabilities[rule], capability, rule);
  for (const name of ['chief']) {
    assert.deepEqual(resolveProfile(REG, name, { installed: [] }).permissions.allow, [...REG.chiefAllow, ...BUS_TOOL_ALLOW], name);
  }
  for (const name of [...WORKER_SESSION_PROFILES, 'console-judge', 'release-manager', 'bare']) {
    const allow = resolveProfile(REG, name, { installed: [] }).permissions?.allow ?? [];
    assert.deepEqual(allow.filter((r) => REG.chiefAllow.includes(r)), [], `${name} gets no chief rule`);
  }
  const stripped = structuredClone(REG);
  delete stripped.chiefAllow;
  assert.ok(validateRegistry(stripped).some((e) => e.includes('chiefAllow')), 'the chief profile opt-in requires the list');
});

for (const [shape, rule] of [
  ['a directory glob', 'Bash(bash scripts/handover/chief-kit/*)'],
  ['a different chief-kit script', 'Bash(bash scripts/handover/chief-kit/auto-go.sh:*)'],
  ['an absolute go path', 'Bash(bash /home/u/himmel/scripts/handover/chief-kit/go.sh:*)'],
  ['the anchor variable form', 'Bash(bash "$HIMMEL_REPO/scripts/handover/chief-kit/go.sh":*)'],
  ['a timeout wrapper', 'Bash(timeout 90 bash scripts/handover/chief-kit/ready-check.sh:*)'],
  ['a gh merge', 'Bash(gh pr merge:*)'],
  ['a traversal', 'Bash(bash scripts/handover/chief-kit/../merge-on-green.sh:*)'],
]) {
  test(`chiefAllow rejects ${shape}`, () => {
    const registry = structuredClone(REG);
    registry.chiefAllow = [rule];
    registry.ruleCapabilities[rule] = 'go';
    assert.ok(validateRegistry(registry).some((e) => e.includes('chiefAllow')), rule);
  });
}

test('chiefAllow is restricted to the chief profile', () => {
  const registry = structuredClone(REG);
  registry.profiles['worker-impl'].chiefAllow = true;
  assert.ok(validateRegistry(registry).some((e) => e.includes('chiefAllow')));
  registry.profiles['worker-impl'].chiefAllow = 'yes';
  assert.ok(validateRegistry(registry).some((e) => e.includes('chiefAllow')));
});

const READINESS_GRANTS = ['mcp__readiness__inspect', 'mcp__readiness__act'];
const READINESS_NATIVE_DENY = ['Agent', 'Artifact', 'Bash', 'Edit', 'Glob', 'Grep', 'NotebookEdit', 'Read', 'WebFetch', 'WebSearch', 'Write'];

test('readiness resolves to the floor only, with exactly the two role tools and every native tool denied', () => {
  const settings = resolveProfile(REG, 'readiness', { installed: [] });
  const enabled = Object.entries(settings.enabledPlugins).filter(([, v]) => v).map(([id]) => id);
  assert.deepEqual(enabled.sort(), [...REG.floor].sort());
  assert.deepEqual(settings.permissions.allow, READINESS_GRANTS, 'exactly the two grants, in this order, nothing else');
  assert.deepEqual([...settings.permissions.deny].sort(), READINESS_NATIVE_DENY);
  assert.ok(!settings.permissions.allow.some((r) => r.startsWith('Bash(') || r.startsWith('mcp__plugin_')), 'no Bash rule and no plugin-prefixed MCP grant');
  assert.equal(settings.autoMode, undefined, 'no fork or tooling trust for a role with no shell');
  assert.equal(settings.disableWorkflows, undefined);
});

test('readiness declares an empty MCP allowlist and the strict adapter config is launcher-generated', () => {
  assert.deepEqual(mcpServersForProfile(REG, 'readiness'), []);
  assert.equal(REG.mcpCatalog.readiness, undefined, 'no static readiness server definition: the adapter binds a per-attempt private configuration');
  assert.equal(REG.mcpAllow?.readiness, undefined);
});

test('no other profile carries a readiness grant, and readiness is not additive', () => {
  for (const [name, spec] of Object.entries(REG.profiles)) {
    if (spec === null || name === 'readiness') continue;
    const allow = resolveProfile(REG, name, { installed: [] }).permissions?.allow ?? [];
    assert.ok(!allow.some((r) => r.includes('mcp__readiness__')), `${name} must not carry a readiness grant`);
  }
  assert.ok(PP.NON_ADDITIVE_PROFILES.includes('readiness'));
});

for (const list of ['readiness,design', 'worker-impl,readiness', 'readiness,release-manager', 'chief,readiness', 'readiness,readiness']) {
  test(`readiness refuses to compose in a profile list (${list})`, () => {
    assert.throws(() => resolveProfile(REG, list, { installed: [] }), /cannot be composed|malformed profile list/);
    assert.throws(() => mcpServersForProfile(REG, list), /cannot be composed|malformed profile list/);
  });
}

test('readiness takes no --add-plugins overlay (a one-off plugin must not widen the role)', () => {
  assert.throws(() => resolveProfile(REG, 'readiness', { installed: [], addPlugins: ['code-simplifier@claude-plugins-official'] }), /readiness/);
  assert.doesNotThrow(() => resolveProfile(REG, 'readiness', { installed: [], addPlugins: [] }), 'positive control: an empty overlay is fine');
});

test('the shipped registry validates with the readiness profile, and every widening of it is refused', () => {
  assert.deepEqual(validateRegistry(REG), []);
  const widen = [
    ['gateAllow', (p) => { p.gateAllow = true; }],
    ['chiefAllow', (p) => { p.chiefAllow = true; }],
    ['vmLaunch', (p) => { p.vmLaunch = true; }],
    ['denyTools', (p) => { p.denyTools = ['SendFeedback']; }],
    ['disableWorkflows', (p) => { p.disableWorkflows = true; }],
    ['nativeDrop', (p) => { p.nativeDrop = ['lean-skills@himmel']; }],
    ['disallowedTools', (p) => { p.disallowedTools = ['Bash']; }],
    ['artifact', (p) => { p.artifact = true; }],
    ['a non-empty enable', (p) => { p.enable = ['code-simplifier@claude-plugins-official']; }],
    ['a named MCP server', (p) => { p.mcpServers = ['qmd']; }],
    ['an absent MCP allowlist', (p) => { delete p.mcpServers; }],
    ['a false readiness flag', (p) => { p.readiness = false; }],
    ['a missing readiness flag', (p) => { delete p.readiness; }],
  ];
  for (const [what, mutate] of widen) {
    const registry = structuredClone(REG);
    mutate(registry.profiles.readiness);
    const errors = validateRegistry(registry);
    assert.ok(errors.some((e) => e.includes('readiness')), `${what}: ${JSON.stringify(errors)}`);
  }
  const elsewhere = structuredClone(REG);
  elsewhere.profiles['worker-impl'].readiness = true;
  assert.ok(validateRegistry(elsewhere).some((e) => e.includes('readiness')), 'the flag is restricted to the profile named readiness');
});

test('readiness leaves the existing role resolutions untouched', () => {
  for (const name of ['release-manager', 'console-judge', 'chief-relay', 'lane-impl']) {
    assert.deepEqual(resolveProfile(REG, name, { installed: [] }).permissions?.deny, ['Artifact'], `${name} still emits only the default Artifact deny`);
  }
  assert.ok(resolveProfile(REG, 'worker-impl', { installed: [] }).permissions.allow.length > 0, 'worker-impl keeps its gate rules');
});

const PREVIEW_TOOLS = ['preview_act', 'preview_close', 'preview_dialog', 'preview_evaluate', 'preview_list', 'preview_navigate', 'preview_open',
  'preview_recording_start', 'preview_recording_stop', 'preview_resize', 'preview_set_appearance', 'preview_snapshot', 'preview_status', 'preview_wait_for'];
const PREVIEW_REG = {
  floor: ['floor@m'],
  base: ['floor@m'],
  catalog: ['floor@m'],
  previewBrowserTools: ['preview_open', 'preview_act'],
  profiles: {
    operator: null,
    'lane-content': { enable: [], previewBrowser: true, contextBudget: 5000 },
    'lane-review': { enable: [], contextBudget: 5000 },
  },
};
const previewRules = (reg, profile) => (resolveProfile(reg, profile).permissions?.allow ?? []).filter((r) => r.startsWith('mcp__t3-code__preview_'));

test('a profile with previewBrowser on is allowed each preview tool; one without is allowed none', () => {
  assert.deepEqual(validateRegistry(PREVIEW_REG), []);
  assert.deepEqual(previewRules(PREVIEW_REG, 'lane-content'), ['mcp__t3-code__preview_open', 'mcp__t3-code__preview_act']);
  assert.deepEqual(previewRules(PREVIEW_REG, 'lane-review'), []);
});

test('previewBrowser reaches a composed profile list only through the member that sets it', () => {
  assert.deepEqual(previewRules(PREVIEW_REG, 'lane-content,lane-review'), ['mcp__t3-code__preview_open', 'mcp__t3-code__preview_act']);
  const off = { ...PREVIEW_REG, profiles: { ...PREVIEW_REG.profiles, 'lane-content': { enable: [], contextBudget: 5000 } } };
  assert.deepEqual(previewRules(off, 'lane-content,lane-review'), []);
});

test('previewBrowser validation: boolean, worker-shaped profiles only, needs the tool list, tool names well formed', () => {
  const withSpec = (name, spec) => ({ ...PREVIEW_REG, profiles: { ...PREVIEW_REG.profiles, [name]: spec } });
  assert.ok(validateRegistry(withSpec('lane-content', { enable: [], previewBrowser: 'yes', contextBudget: 5000 })).some((e) => /previewBrowser must be a boolean/.test(e)));
  assert.ok(validateRegistry(withSpec('chief', { enable: [], previewBrowser: true, contextBudget: 5000 })).some((e) => /previewBrowser is restricted to worker-shaped profiles/.test(e)));
  const { previewBrowserTools: _dropped, ...noList } = PREVIEW_REG;
  assert.ok(validateRegistry(noList).some((e) => /previewBrowser requires the registry previewBrowserTools list/.test(e)));
  assert.ok(validateRegistry({ ...PREVIEW_REG, previewBrowserTools: ['open'] }).some((e) => /previewBrowserTools/.test(e)));
  assert.ok(validateRegistry({ ...PREVIEW_REG, previewBrowserTools: [] }).some((e) => /previewBrowserTools/.test(e)));
});

test('bare and the readiness role refuse previewBrowser', () => {
  const bare = { ...PREVIEW_REG, profiles: { ...PREVIEW_REG.profiles, bare: { enable: [], previewBrowser: true } } };
  assert.ok(validateRegistry(bare).some((e) => /"bare" must not declare previewBrowser/.test(e)));
  const readiness = structuredClone(REG);
  readiness.profiles.readiness.previewBrowser = true;
  assert.ok(validateRegistry(readiness).some((e) => /readiness.*previewBrowser|previewBrowser.*readiness/.test(e)));
});

test('the shipped registry lists the 14 T3 preview tools and turns previewBrowser on for no profile (default off)', () => {
  assert.deepEqual(validateRegistry(REG), []);
  assert.deepEqual([...REG.previewBrowserTools].sort(), [...PREVIEW_TOOLS].sort());
  for (const [name, spec] of Object.entries(REG.profiles)) {
    assert.notEqual(spec?.previewBrowser, true, `${name} must not ship with previewBrowser on`);
    if (name !== 'operator') assert.deepEqual(previewRules(REG, name), [], `${name} resolves with no preview allow rule`);
  }
});

test('turning previewBrowser on for a shipped worker profile adds exactly the 14 preview allow rules', () => {
  const reg = { ...REG, profiles: { ...REG.profiles, 'worker-e2e': { ...REG.profiles['worker-e2e'], previewBrowser: true } } };
  assert.deepEqual(validateRegistry(reg), []);
  assert.deepEqual(previewRules(reg, 'worker-e2e').sort(), PREVIEW_TOOLS.map((t) => `mcp__t3-code__${t}`).sort());
  assert.deepEqual(previewRules(reg, 'worker-impl'), []);
});

const MAINTAINER_ENV_WANT = { HIMMEL_MAINTAINER_ACTION: 'hook-edit', HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '1' };

test('maintainer-hooks resolves to settings whose env holds exactly the marker and the hook bypass', () => {
  assert.deepEqual(validateRegistry(REG), []);
  assert.deepEqual(resolveProfile(REG, 'maintainer-hooks', { installed: [] }).env, MAINTAINER_ENV_WANT);
});

test('maintainer-hooks carries the grant on the native lane only', () => {
  assert.deepEqual(resolveProfile(REG, 'maintainer-hooks', { installed: [], lane: 'native' }).env, MAINTAINER_ENV_WANT);
  for (const lane of ['openrouter', 'deepseek']) {
    assert.equal(Object.hasOwn(resolveProfile(REG, 'maintainer-hooks', { installed: [], lane }), 'env'), false, `${lane} must carry no env block`);
  }
});

test('worker-impl and every other profile resolve with no env block', () => {
  for (const name of Object.keys(REG.profiles)) {
    if (name === 'operator' || name === 'maintainer-hooks') continue;
    assert.equal(Object.hasOwn(resolveProfile(REG, name, { installed: [] }), 'env'), false, `${name} must carry no env block`);
  }
  assert.equal(Object.hasOwn(resolveProfile(REG, 'worker-impl,code', { installed: [] }), 'env'), false);
});

test('a hand-written env is refused on every profile entry, the maintainer one included', () => {
  for (const name of ['worker-impl', 'user', 'maintainer-hooks']) {
    const reg = structuredClone(REG);
    reg.profiles[name] = { ...reg.profiles[name], env: { HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '1' } };
    assert.ok(validateRegistry(reg).some((e) => e.includes(`profile "${name}" must not declare env`)), `${name}: hand-written env accepted`);
  }
});

test('maintainer-hooks keeps the worker-impl fields: only env differs', () => {
  const fields = (spec) => Object.fromEntries(Object.entries(spec).filter(([k]) => !k.startsWith('_comment')));
  assert.ok(Object.hasOwn(REG.profiles, 'maintainer-hooks'), 'maintainer-hooks entry exists');
  assert.deepEqual(fields(REG.profiles['maintainer-hooks']), { ...fields(REG.profiles['worker-impl']), purpose: 'maintainer-hooks, operator only' });
  for (const lane of ['native', 'openrouter']) {
    const { env: _env, ...got } = resolveProfile(REG, 'maintainer-hooks', { installed: [], lane });
    assert.deepEqual(got, resolveProfile(REG, 'worker-impl', { installed: [], lane }), `${lane}: plugins, permissions and drops match`);
  }
  assert.deepEqual(mcpServersForProfile(REG, 'maintainer-hooks'), mcpServersForProfile(REG, 'worker-impl'));
});

test('maintainer-hooks refuses to compose in a profile list', () => {
  for (const list of ['maintainer-hooks,code', 'worker-impl,maintainer-hooks']) {
    assert.throws(() => resolveProfile(REG, list), /cannot be composed/, list);
  }
});

const localFixture = (body) => {
  const dir = makeTmpDir('pp-local-');
  const localPath = join(dir, 'plugin-profiles.local.json');
  if (body !== undefined) writeFileSync(localPath, typeof body === 'string' ? body : JSON.stringify(body));
  return { dir, localPath };
};
const COMMITTED_PATH = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.json');
test('local override: absent file uses the committed 400000 / 70 defaults', () => {
  const { localPath } = localFixture();
  const reg = PP.loadEffectiveRegistry({ localPath });
  assert.deepEqual(reg, loadRegistry());
  const ctx = PP.contextForProfile(reg, 'worker-impl');
  assert.equal(ctx.sonnetAutocompact, 400000);
  assert.equal(ctx.opusAutocompact, 400000);
  assert.equal(ctx.sonnetContextShare, 70);
  assert.equal(ctx.opusContextShare, 70);
});
test('local override: HIMMEL_CONFIG_DIR picks the file, else ~/.himmel', () => {
  assert.equal(PP.localOverridePath({ HIMMEL_CONFIG_DIR: '/x/cfg' }), '/x/cfg/plugin-profiles.local.json');
  assert.equal(PP.localOverridePath({}), join(homedir(), '.himmel', 'plugin-profiles.local.json'));
});
test('local override: a valid file overrides context fields and t3RoleLimits, the committed file is untouched', () => {
  const { localPath } = localFixture({
    profiles: { 'worker-impl': { sonnetAutocompact: 300000, opusAutocompact: 350000, opusContextShare: 60, sonnetContextGuard: 'handoff' } },
    t3RoleLimits: { claude_worker: 300000 },
  });
  const before = readFileSync(COMMITTED_PATH, 'utf8');
  const reg = PP.loadEffectiveRegistry({ localPath });
  const ctx = PP.contextForProfile(reg, 'worker-impl');
  assert.equal(ctx.sonnetAutocompact, 300000);
  assert.equal(ctx.opusAutocompact, 350000);
  assert.equal(ctx.opusContextShare, 60);
  assert.equal(ctx.sonnetContextGuard, 'handoff');
  assert.equal(ctx.sonnetContextShare, 70, 'a field the file does not name keeps its committed value');
  assert.equal(reg.t3RoleLimits.claude_worker, 300000);
  assert.equal(reg.t3RoleLimits.chief, 450000);
  assert.equal(PP.contextForProfile(reg, 'worker-eval').sonnetAutocompact, 400000, 'other profiles are unchanged');
  assert.equal(readFileSync(COMMITTED_PATH, 'utf8'), before);
  assert.deepEqual(resolveProfile(reg, 'worker-impl'), resolveProfile(loadRegistry(), 'worker-impl'), 'plugins and tools do not move');
});
test('local override: fails closed on malformed JSON, a symlink, an out-of-range value or a disallowed key', () => {
  const bad = (body, re, label) => {
    const { localPath } = localFixture(body);
    assert.throws(() => PP.loadEffectiveRegistry({ localPath }), re, label);
  };
  bad('{ not json', /invalid JSON/, 'malformed JSON');
  bad('[]', /must be a JSON object/, 'not an object');
  bad({ profiles: { 'worker-impl': { sonnetAutocompact: 900000 } } }, /out-of-bounds value[\s\S]*sonnetAutocompact/, 'ceiling above 850000');
  bad({ profiles: { 'worker-impl': { opusContextShare: 0 } } }, /out-of-bounds value[\s\S]*opusContextShare/, 'share 0');
  bad({ profiles: { 'worker-impl': { opusContextGuard: 'none' } } }, /out-of-bounds value[\s\S]*opusContextGuard/, 'guard value');
  bad({ profiles: { 'worker-impl': { autocompact: 400000 } } }, /out-of-bounds value/, 'a standard profile cannot raise autocompact');
  bad({ t3RoleLimits: { claude_worker: -1 } }, /out-of-bounds value[\s\S]*claude_worker/, 'negative role limit');
  bad({ t3RoleLimits: { made_up_role: 5 } }, /role "made_up_role" is not in the registry/, 'unknown role');
  bad({ profiles: { 'worker-impl': { denyTools: ['Bash'] } } }, /key "denyTools" is not a context-tuning field/, 'denyTools');
  bad({ profiles: { 'worker-impl': { enable: [] } } }, /key "enable" is not a context-tuning field/, 'enable');
  bad({ profiles: { 'no-such-profile': { autocompact: 200000 } } }, /not in the registry/, 'unknown profile');
  bad({ gateAllow: [] }, /key "gateAllow" is not allowed/, 'top-level key');
  bad({ profiles: { 'worker-docs': { sonnetAutocompact: 200000 } } }, /does not carry "sonnetAutocompact" in the committed registry/, 'a model field the profile does not carry');
  const { dir, localPath } = localFixture();
  const target = join(dir, 'real.json');
  writeFileSync(target, '{}');
  symlinkSync(target, localPath);
  assert.throws(() => PP.loadEffectiveRegistry({ localPath }), /is a symlink/, 'symlink');
});
test('local override: a named pipe is refused without blocking', () => {
  const { localPath } = localFixture();
  assert.equal(spawnSync('mkfifo', [localPath]).status, 0);
  const href = new URL('../plugin-profiles.mjs', import.meta.url).href;
  const code = `import { loadEffectiveRegistry } from ${JSON.stringify(href)}; try { loadEffectiveRegistry({ localPath: process.argv[1] }); } catch (e) { console.log(e.message); }`;
  const run = spawnSync(process.execPath, ['--input-type=module', '-e', code, localPath], { encoding: 'utf8', timeout: 10000 });
  assert.equal(run.status, 0, 'the loader returned instead of blocking');
  assert.match(run.stdout, /not a regular file/);
});
test('local override: the CLI --context reads it, and a bad file refuses with exit 2', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const { dir, localPath } = localFixture({ profiles: { 'worker-impl': { opusAutocompact: 300000 } } });
  const run = () => spawnSync(process.execPath, [cli, 'worker-impl', '--context'], { encoding: 'utf8', env: { ...process.env, HIMMEL_CONFIG_DIR: dir } });
  const ok = run();
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(JSON.parse(ok.stdout).opusAutocompact, 300000);
  writeFileSync(localPath, '{ nope');
  const refused = run();
  assert.equal(refused.status, 2);
  assert.match(refused.stderr, /local override .* invalid JSON/);
});
test('local override: an inherited profile name such as __proto__ is refused and pollutes nothing', () => {
  for (const name of ['__proto__', 'constructor', 'toString']) {
    const { localPath } = localFixture(`{ "profiles": { "${name}": { "autocompact": 200000 } } }`);
    assert.throws(() => PP.loadEffectiveRegistry({ localPath }), /not in the registry/, name);
  }
  assert.equal({}.autocompact, undefined);
});
test('local override: 200000 on both models keeps the off-switch block, so the rollback still restores 850000', () => {
  const { localPath } = localFixture({ profiles: { 'worker-impl': { sonnetAutocompact: 200000, opusAutocompact: 200000 } } });
  const ctx = PP.contextForProfile(PP.loadEffectiveRegistry({ localPath }), 'worker-impl');
  assert.equal(ctx.sonnetAutocompact, 200000);
  assert.equal(ctx.defaultsOff.sonnetAutocompact, 850000);
  assert.equal(ctx.defaultsOff.opusAutocompact, 850000);
});
test('local override: the CLI --t3-role-limits prints the effective per-role limits', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');
  const { dir } = localFixture({ t3RoleLimits: { claude_worker: 300000 } });
  const run = () => spawnSync(process.execPath, [cli, '--t3-role-limits'], { encoding: 'utf8', env: { ...process.env, HIMMEL_CONFIG_DIR: dir } });
  const out = run();
  assert.equal(out.status, 0, out.stderr);
  assert.equal(JSON.parse(out.stdout).claude_worker, 300000);
  assert.equal(JSON.parse(out.stdout).chief, 450000);
});

test('every committed profile carries a purpose; uiProfile marks exactly the design* and creative profiles', () => {
  for (const [name, spec] of Object.entries(REG.profiles)) {
    if (spec === null) continue;
    assert.ok(typeof spec.purpose === 'string' && spec.purpose.trim().length > 0, `${name} purpose`);
    assert.equal(spec.uiProfile === true, name === 'design' || name.startsWith('design-') || name === 'creative', `${name} uiProfile`);
  }
  assert.deepEqual(validateRegistry(REG), []);
});

test('validateRegistry: purpose and uiProfile shapes', () => {
  const reg = (extra, name = 'x') => ({ ...MINI, profiles: { ...MINI.profiles, [name]: { enable: [], contextBudget: 1000, ...extra } } });
  assert.deepEqual(validateRegistry(reg({})), validateRegistry(MINI));
  for (const purpose of ['', '   ', 'a'.repeat(141), 'a\tb', 'a|b', 7]) {
    assert.ok(validateRegistry(reg({ purpose })).some((e) => e.includes('purpose')), JSON.stringify(purpose));
  }
  assert.ok(validateRegistry(reg({ uiProfile: 'yes' })).some((e) => e.includes('uiProfile')));
  assert.ok(validateRegistry(reg({ uiProfile: true }, 'bare')).some((e) => e.includes('uiProfile')));
  const ready = structuredClone(loadRegistry());
  ready.profiles.readiness.uiProfile = false;
  assert.ok(validateRegistry(ready).some((e) => e.includes('uiProfile')));
});

const CLI = join(dirname(fileURLToPath(import.meta.url)), '..', 'plugin-profiles.mjs');

test('--purposes prints the committed map, tolerates an unvalidated clone, refuses extra args and bad files', (t) => {
  const real = spawnSync(process.execPath, [CLI, '--purposes'], { encoding: 'utf8' });
  assert.equal(real.status, 0, real.stderr);
  assert.deepEqual(JSON.parse(real.stdout), Object.fromEntries(Object.entries(REG.profiles).filter(([, s]) => s).map(([n, s]) => [n, s.purpose])));
  assert.equal(spawnSync(process.execPath, [CLI, '--purposes', 'x'], { encoding: 'utf8' }).status, 2);
  const dir = makeTmpDir('purposes-');
  cpSync(dirname(CLI), join(dir, 'lanes'), { recursive: true });
  cpSync(join(dirname(CLI), '..', 'lib'), join(dir, 'lib'), { recursive: true });
  const run = (body) => {
    writeFileSync(join(dir, 'lanes', 'plugin-profiles.json'), body);
    return spawnSync(process.execPath, [join(dir, 'lanes', 'plugin-profiles.mjs'), '--purposes'], { encoding: 'utf8' });
  };
  const clone = run('{"profiles":{"alpha":{},"beta":{}}}');
  assert.equal(clone.status, 0, clone.stderr);
  assert.deepEqual(JSON.parse(clone.stdout), {});
  assert.equal(run('{nope').status, 2);
  assert.equal(run('{}').status, 2);
});

test('--t3-effective-limits: local overrides, deprecation warning, fail-closed invalid files', () => {
  const dir = makeTmpDir('t3limits-');
  const run = (body) => {
    writeFileSync(join(dir, 'plugin-profiles.local.json'), body);
    return spawnSync(process.execPath, [CLI, '--t3-effective-limits'], { encoding: 'utf8', env: { ...process.env, HIMMEL_CONFIG_DIR: dir } });
  };
  const local = '{"profiles":{"design":{"contextMode":"1m","autocompact":1000000}},"t3RoleLimits":{"design":900000}}';
  const up = run(local);
  assert.equal(up.status, 0, up.stderr);
  const out = JSON.parse(up.stdout);
  assert.deepEqual(out.profiles.design, { contextMode: '1m', autocompact: 1000000, localContextOverride: true });
  assert.equal(out.profiles['worker-docs'].localContextOverride, false);
  assert.equal(out.profiles.operator, null);
  assert.equal(out.t3RoleLimits.claude_standard, 400000);
  assert.match(up.stderr, /t3RoleLimits\.design in plugin-profiles\.local\.json is deprecated/);
  const effective = spawnSync(process.execPath, [CLI, 'design', '--context'], { encoding: 'utf8', env: { ...process.env, HIMMEL_CONFIG_DIR: dir } });
  const resolved = JSON.parse(effective.stdout);
  assert.deepEqual([resolved.contextMode, resolved.autocompact], ['1m', 1000000]);
  assert.equal(effective.stderr, '');
  const bare = JSON.parse(run('{"profiles":{"design":{"contextMode":"1m"}}}').stdout);
  assert.deepEqual(bare.profiles.design, { contextMode: '1m', autocompact: 1000000, localContextOverride: true });
  for (const body of ['{bad', '{"t3RoleLimits":{"claude_standard":0}}']) {
    const r = run(body);
    assert.equal(r.status, 2, body);
    assert.match(r.stderr, /plugin-profiles: local override /, body);
  }
  assert.equal(spawnSync(process.execPath, [CLI, '--t3-effective-limits', 'x'], { encoding: 'utf8' }).status, 2);
});
