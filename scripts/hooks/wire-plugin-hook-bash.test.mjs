import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import { resolveBash } from './run-hook-with-bash.js';

const HERE = dirname(fileURLToPath(import.meta.url));
const WIRER = join(HERE, 'wire-plugin-hook-bash.mjs');
const WIRER_URL = pathToFileURL(WIRER).href;
const PLUGIN_HOOKS = join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'hooks.json');

const WIRED_PREFIX = 'command -p sh "${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js" ';
const SCOPE_LIB = '${CLAUDE_PLUGIN_ROOT}/hooks/lib/himmel-scope.sh';
const gate = (flag) => `if command -p sh "${SCOPE_LIB}" skip${flag ? ` ${flag}` : ''}; then exit 0; fi; `;
const SCOPED_PREFIX = `${WIRED_PREFIX}--himmel-scope `;
const PEER_GATE = '[ -d "${HOME:-}/.himmel/peer-bridge" ] || exit 0; ';
const stripGate = (command) => command.replace(PEER_GATE, '').replace(/^if command -p sh "[^"]*himmel-scope\.sh" skip[^;]*; then exit 0; fi; /, '');

const LEGACY_LAUNCHER_TOKENS = ['.', 'sh'];
function legacyPrefix(token) {
  return `${token} "\${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "\${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js" `;
}

function legacyDotWiredCommand(script, token = '.') {
  return `${legacyPrefix(token)}--optional "$CLAUDE_PROJECT_DIR/scripts/hooks/${script}"`;
}

function commands(pluginHooks) {
  return Object.values(pluginHooks.hooks).flatMap((groups) =>
    groups.flatMap((group) => group.hooks.map((hook) => hook.command))
  );
}

function unwire(text) {
  const pluginHooks = JSON.parse(text);
  for (const commandHook of Object.values(pluginHooks.hooks).flatMap((groups) =>
    groups.flatMap((group) => group.hooks)
  )) {
    const command = commandHook.command;
    if (command.includes(' --each ')) continue;
    if (command.includes('/hooks/inject-minerva-critic.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/inject-minerva-critic.sh"';
      continue;
    }
    if (command.includes('/hooks/block-agent-native-egress.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/block-agent-native-egress.sh"';
      continue;
    }
    if (command.includes('/hooks/guard-judge-writes.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/guard-judge-writes.sh"';
      continue;
    }
    if (command.includes('/hooks/guard-rm-writes.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/guard-rm-writes.sh"';
      continue;
    }
    if (command.includes('/hooks/block-busy-loop.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/block-busy-loop.sh"';
      continue;
    }
    if (command.includes('/hooks/block-vault-sweep.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/block-vault-sweep.sh"';
      continue;
    }
    if (command.includes('/hooks/redirect-webfetch-walled-hosts.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/redirect-webfetch-walled-hosts.sh"';
      continue;
    }
    if (command.includes('/hooks/steer-t3-tool-calls.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/steer-t3-tool-calls.sh"';
      continue;
    }
    if (command.includes('/hooks/block-token-shaped-web-query.sh')) {
      commandHook.command = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/block-token-shaped-web-query.sh"';
      continue;
    }
    const peer = command.match(/\/hooks\/(peer-taint-(?:gate|mark|resume)\.sh|phi-read-mark\.sh|suggest-missing-path\.sh)"$/);
    if (peer) {
      commandHook.command = `bash "\${CLAUDE_PLUGIN_ROOT}/hooks/${peer[1]}"`;
      continue;
    }
    const match = command.match(/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)"/);
    assert.ok(match, `could not extract project hook script from ${command}`);
    const script = match[1];
    if (script === 'block-lesson-enforcement-writes.sh') {
      commandHook.command = 'bash -c \'h="$CLAUDE_PROJECT_DIR/scripts/hooks/block-lesson-enforcement-writes.sh"; if [ -f "$h" ]; then exec bash "$h"; elif [ "${HIMMEL_LESSON_LOOP:-0}" = "1" ]; then echo "block-lesson-enforcement-writes: hook script missing while HIMMEL_LESSON_LOOP=1 (stale checkout?) - failing closed" >&2; exit 2; fi\'';
    } else if (script === 'block-worker-write-fence.sh') {
      commandHook.command = 'bash -c \'h="$CLAUDE_PROJECT_DIR/scripts/hooks/block-worker-write-fence.sh"; if [ -f "$h" ]; then exec bash "$h"; elif [ "${HIMMEL_WORKER:-0}" = "1" ]; then echo "block-worker-write-fence: hook script missing while HIMMEL_WORKER=1 (stale checkout?) - failing closed" >&2; exit 2; fi\'';
    } else if (script === 'guard-readiness-tools.sh' || script === 'readiness-session.sh') {
      const hookName = script.replace(/\.sh$/, '');
      const verb = command.match(/"\s+(startup|cleanup)$/)?.[1];
      const tail = verb ? ` ${verb}` : '';
      commandHook.command = `bash -c 'h="$CLAUDE_PROJECT_DIR/scripts/hooks/${script}"; if [ -f "$h" ]; then exec bash "$h"${tail}; elif [ "\${HIMMEL_READINESS:-0}" = "1" ]; then echo "${hookName}: hook script missing while HIMMEL_READINESS=1 (stale checkout?) - failing closed" >&2; exit 2; fi'`;
    } else if (script === 'guard-chief-dispatch.sh' || script === 'guard-chief-foreground.sh' || script === 'guard-chief-kill.sh') {
      const hookName = script.replace(/\.sh$/, '');
      commandHook.command = `bash -c 'h="$CLAUDE_PROJECT_DIR/scripts/hooks/${script}"; if [ -f "$h" ]; then exec bash "$h"; elif [ "\${HIMMEL_CONSOLE:-0}" = "1" ]; then echo "${hookName}: hook script missing while HIMMEL_CONSOLE=1 (stale checkout?) - failing closed" >&2; exit 2; fi'`;
    } else {
      commandHook.command = `bash -c 'h="$CLAUDE_PROJECT_DIR/scripts/hooks/${script}"; if [ -f "$h" ]; then exec bash "$h"; fi'`;
    }
  }
  return `${JSON.stringify(pluginHooks, null, 2)}\n`;
}

const LIVE_COMMANDS = commands(JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8')));
const LIVE_COUNT = LIVE_COMMANDS.length;
const LONE_COUNT = LIVE_COMMANDS.filter((command) => !command.includes(' --each ')).length;

function withFixture(run, { wired = false } = {}) {
  const dir = makeTmpDir('wire-plugin-hook-bash-');
  const fixture = join(dir, 'hooks.json');
  try {
    const source = readFileSync(PLUGIN_HOOKS, 'utf8');
    writeFileSync(fixture, wired ? source : unwire(source));
    return run(fixture);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function invoke(...args) {
  return spawnSync(process.execPath, [WIRER, ...args], { encoding: 'utf8' });
}

test('rewrites the exact plugin inventory through the installed launcher', () => {
  withFixture((fixture) => {
    const before = JSON.parse(readFileSync(fixture, 'utf8'));
    const result = invoke(fixture);
    const after = JSON.parse(readFileSync(fixture, 'utf8'));

    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, new RegExp(`rewrote ${LONE_COUNT} hook command\\(s\\)`));
    assert.equal(commands(after).length, LIVE_COUNT);
    for (const command of commands(after)) {
      assert.ok(stripGate(command).startsWith(WIRED_PREFIX));
      assert.doesNotMatch(command, /(^|\s)bash(\s|$)/);
    }

    const scrub = (value) => {
      const copy = structuredClone(value);
      for (const hook of Object.values(copy.hooks).flatMap((groups) => groups.flatMap((group) => group.hooks))) {
        hook.command = '__COMMAND__';
      }
      return copy;
    };
    assert.deepEqual(scrub(after), scrub(before));
  });
});

for (const token of LEGACY_LAUNCHER_TOKENS) {
  test(`migrates a superseded \`${token}\`-wired plugin command to the command -p sh form`, () => {
    withFixture((fixture) => {
      const pluginHooks = JSON.parse(readFileSync(fixture, 'utf8'));
      const group = pluginHooks.hooks.PreToolUse[1];
      group.hooks[0].command = legacyDotWiredCommand('block-docker-privesc.sh', token);
      writeFileSync(fixture, `${JSON.stringify(pluginHooks, null, 2)}\n`);

      const result = invoke(fixture);
      assert.equal(result.status, 0, result.stderr);
      assert.match(result.stdout, new RegExp(`rewrote ${LONE_COUNT} hook command\\(s\\)`));

      const after = JSON.parse(readFileSync(fixture, 'utf8'));
      const rewritten = after.hooks.PreToolUse[1].hooks[0].command;
      assert.ok(stripGate(rewritten).startsWith(WIRED_PREFIX), `\`${token}\`-wired plugin entry migrated to the command -p sh form`);
      assert.ok(rewritten.startsWith(gate('')), 'the migrated project entry carries the scope gate');
      assert.ok(rewritten.includes('block-docker-privesc.sh'));
    });
  });
}

test('no hook command in the live plugin hooks.json matches a superseded launcher prefix', () => {
  const live = JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8'));
  for (const token of LEGACY_LAUNCHER_TOKENS) {
    const stale = commands(live).filter((c) => c.startsWith(legacyPrefix(token)));
    assert.deepEqual(stale, [], `every run-node.sh launch must use \`command -p sh\`, not \`${token}\` (ACME-2758)`);
  }
});

test('is idempotent after the first plugin rewrite', () => {
  withFixture((fixture) => {
    const first = invoke(fixture);
    assert.equal(first.status, 0, first.stderr);
    const afterFirst = readFileSync(fixture, 'utf8');

    const second = invoke(fixture);
    assert.equal(second.status, 0, second.stderr);
    assert.match(second.stdout, /already wired; no change made/);
    assert.equal(readFileSync(fixture, 'utf8'), afterFirst);
  });
});

test('refuses an added plugin hook without writing', () => {
  withFixture((fixture) => {
    const pluginHooks = JSON.parse(readFileSync(fixture, 'utf8'));
    pluginHooks.hooks.Notification.push({
      hooks: [{ type: 'command', command: 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/new-guard.sh"' }],
    });
    writeFileSync(fixture, `${JSON.stringify(pluginHooks, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');

    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /inventory mismatch for Notification: expected 1, found 2/);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

test('refuses a command in the wrong inventory slot without writing', () => {
  withFixture((fixture) => {
    const pluginHooks = JSON.parse(readFileSync(fixture, 'utf8'));
    const hooks = pluginHooks.hooks.PreToolUse;
    [hooks[1].hooks[0].command, hooks[2].hooks[0].command] = [hooks[2].hooks[0].command, hooks[1].hooks[0].command];
    writeFileSync(fixture, `${JSON.stringify(pluginHooks, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');

    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /command inventory mismatch: expected block-docker-privesc\.sh/);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

test('--check validates the live plugin inventory and writes nothing', () => {
  const before = readFileSync(PLUGIN_HOOKS, 'utf8');
  const result = invoke('--check', PLUGIN_HOOKS);

  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /already wired; no change needed.*wrote nothing/);
  assert.equal(readFileSync(PLUGIN_HOOKS, 'utf8'), before);
});

const wirer = await import(WIRER_URL);
const PROJECT_HOOK = 'record-hook-integrity.sh';

function entryOf(doc, script) {
  return Object.values(doc.hooks).flatMap((groups) => groups.flatMap((g) => g.hooks)).find((h) => h.command.includes(`/${script}"`) && !h.command.includes(' --each '));
}

for (const [label, change] of [
  ['a member is dropped', (h) => { h.command = h.command.replace(' --himmel-scope --optional "$CLAUDE_PROJECT_DIR/scripts/hooks/block-infra-destroy.sh"', ''); }],
  ['a member loses its scope flag', (h) => { h.command = h.command.replace(' --himmel-scope --optional "$CLAUDE_PROJECT_DIR/scripts/hooks/block-infra-destroy.sh"', ' --optional "$CLAUDE_PROJECT_DIR/scripts/hooks/block-infra-destroy.sh"'); }],
  ['a member gets a shorter window', (h) => { h.command = h.command.replace('--window-s=10', '--window-s=5'); }],
  ['the entry timeout is shorter', (h) => { h.timeout = 60; }],
  ['a failed entry is not refused', (h) => { delete h.onFailure; }],
  ['a failed entry lets the call run', (h) => { h.onFailure = 'continue'; }],
]) {
  test(`the Bash chain fails --check when ${label}`, () => {
    withFixture((fixture) => {
      const doc = JSON.parse(readFileSync(fixture, 'utf8'));
      const [hook] = doc.hooks.PreToolUse.flatMap((g) => g.hooks).filter((h) => h.command.includes(' --each '));
      const was = JSON.stringify(hook);
      change(hook);
      assert.notEqual(JSON.stringify(hook), was);
      writeFileSync(fixture, `${JSON.stringify(doc, null, 2)}\n`);
      const result = invoke('--check', fixture);
      assert.equal(result.status, 1);
      assert.match(result.stderr, /command inventory mismatch|timeout must be 400|onFailure must be block/);
    }, { wired: true });
  });
}

test('W1: dropping --himmel-scope from a project-relative entry fails --check without writing', () => {
  withFixture((fixture) => {
    const doc = JSON.parse(readFileSync(fixture, 'utf8'));
    const hook = entryOf(doc, PROJECT_HOOK);
    assert.ok(hook.command.includes(' --himmel-scope'), 'the live entry carries the flag');
    hook.command = hook.command.replace(' --himmel-scope', '');
    writeFileSync(fixture, `${JSON.stringify(doc, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');
    const result = invoke('--check', fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /command inventory mismatch/);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  }, { wired: true });
});

test('W4: an entry in the unwired form fails --check, and the writer rewrites it to the gated form', () => {
  withFixture((fixture) => {
    const live = JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8'));
    const expected = entryOf(live, PROJECT_HOOK).command;
    const doc = JSON.parse(readFileSync(fixture, 'utf8'));
    entryOf(doc, PROJECT_HOOK).command = `bash -c 'h="$CLAUDE_PROJECT_DIR/scripts/hooks/${PROJECT_HOOK}"; if [ -f "$h" ]; then exec bash "$h"; fi'`;
    writeFileSync(fixture, `${JSON.stringify(doc, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');
    const check = invoke('--check', fixture);
    assert.notEqual(check.status, 0, 'a rewritable form is not a passing --check');
    assert.match(check.stderr, /would rewrite/);
    assert.equal(readFileSync(fixture, 'utf8'), before, '--check writes nothing');
    const write = invoke(fixture);
    assert.equal(write.status, 0, write.stderr);
    assert.equal(entryOf(JSON.parse(readFileSync(fixture, 'utf8')), PROJECT_HOOK).command, expected);
  }, { wired: true });
});

test('W4b: a pre-gate wired entry (today\'s form) is rewritable, so --check fails on it', () => {
  withFixture((fixture) => {
    const doc = JSON.parse(readFileSync(fixture, 'utf8'));
    const hook = entryOf(doc, PROJECT_HOOK);
    hook.command = stripGate(hook.command).replace(' --himmel-scope', '');
    writeFileSync(fixture, `${JSON.stringify(doc, null, 2)}\n`);
    const check = invoke('--check', fixture);
    assert.notEqual(check.status, 0);
    assert.match(check.stderr, /would rewrite 1 hook command/);
  }, { wired: true });
});

test('wiredCommand emits the slice A interface shape for a himmelScope row with failClosedWhen', () => {
  const row = { event: 'PreToolUse', script: 'guard-chief-foreground.sh', failClosedWhen: 'HIMMEL_CONSOLE=1', himmelScope: true };
  assert.equal(
    wirer.wiredCommand(row),
    `if command -p sh "\${CLAUDE_PLUGIN_ROOT}/hooks/lib/himmel-scope.sh" skip HIMMEL_CONSOLE=1; then exit 0; fi; ${WIRED_PREFIX}--himmel-scope --optional --fail-closed-when "HIMMEL_CONSOLE=1" "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-chief-foreground.sh"`,
  );
  assert.equal(
    wirer.wiredCommand({ event: 'PreToolUse', script: 'block-vault-sweep.sh', source: 'plugin', himmelScope: true }),
    `${gate('')}${SCOPED_PREFIX}"\${CLAUDE_PLUGIN_ROOT}/hooks/block-vault-sweep.sh"`,
  );
  assert.equal(
    wirer.wiredCommand({ event: 'SessionStart', script: 'readiness-session.sh', args: ['startup'], failClosedWhen: 'HIMMEL_READINESS=1', himmelScope: true }),
    `${gate('HIMMEL_READINESS=1')}${SCOPED_PREFIX}--optional --fail-closed-when "HIMMEL_READINESS=1" "$CLAUDE_PROJECT_DIR/scripts/hooks/readiness-session.sh" startup`,
  );
  assert.equal(
    wirer.wiredCommand({ event: 'PreToolUse', script: 'block-busy-loop.sh', source: 'plugin', himmelScope: false }),
    `${WIRED_PREFIX}"\${CLAUDE_PLUGIN_ROOT}/hooks/block-busy-loop.sh"`,
  );
});

const SLICE_A_SCOPED = [
  'block-docker-privesc.sh', 'block-infra-destroy.sh', 'block-graphify-egress.sh', 'block-token-shaped-web-query.sh',
  'inject-worktree-nudge.sh', 'record-hook-integrity.sh', 'telegram-session-end.sh', 'telegram-notification.sh',
];

const INVENTORY = wirer.EXPECTED_HOOKS.flatMap((row) => row.each ?? [row]);

test('the slice A inventory marks exactly the spec 2.5 slice A rows himmelScope true; the slice B rows stay false', () => {
  const scoped = new Set(INVENTORY.filter((row) => row.himmelScope === true).map((row) => row.script));
  assert.deepEqual([...scoped].sort(), [...new Set(SLICE_A_SCOPED)].sort());
  const unscoped = INVENTORY.filter((row) => row.himmelScope !== true).map((row) => row.script);
  assert.deepEqual([...new Set(unscoped)].sort(), [
    'block-agent-native-egress.sh',
    'peer-taint-gate.sh', 'peer-taint-mark.sh', 'peer-taint-resume.sh', 'phi-read-mark.sh',
  ]);
});

test('the structural rule refuses a project-relative row without himmelScope and accepts the inventory', () => {
  assert.doesNotThrow(() => wirer.assertInventoryStructure(wirer.EXPECTED_HOOKS));
  const mutated = wirer.EXPECTED_HOOKS.map((row) => (row.script === PROJECT_HOOK ? { ...row, himmelScope: false } : row));
  assert.throws(() => wirer.assertInventoryStructure(mutated), /project-relative.*himmelScope/);
  const member = wirer.EXPECTED_HOOKS.map((row) => (row.each ? { ...row, each: row.each.map((m) => ({ ...m, himmelScope: false })) } : row));
  assert.throws(() => wirer.assertInventoryStructure(member), /project-relative.*himmelScope/);
  const tight = wirer.EXPECTED_HOOKS.map((row) => (row.each ? { ...row, entryTimeoutS: 90 } : row));
  assert.throws(() => wirer.assertInventoryStructure(tight), /need an entry timeout/);
});

const GUARD_HOOKS_PATH = join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-guard', 'hooks', 'hooks.json');

test('the live himmel-guard hooks.json matches GUARD_HOOKS: the four universal fences, the refused tools and nothing else', () => {
  assert.doesNotThrow(() => wirer.assertGuardHooks(readFileSync(GUARD_HOOKS_PATH, 'utf8')));
  assert.equal(wirer.GUARD_HOOKS.length, 5);
});

test('himmel-guard refuses each tool the project settings refuse as a whole', () => {
  const guard = readFileSync(GUARD_HOOKS_PATH, 'utf8');
  const settings = JSON.parse(readFileSync(join(HERE, '..', '..', '.claude', 'settings.json'), 'utf8'));
  assert.ok(settings.permissions.deny.includes('PowerShell'));
  settings.permissions.deny.push('Monitor');
  assert.throws(() => wirer.assertGuardHooks(guard, undefined, JSON.stringify(settings)), /inventory mismatch/);
  settings.permissions.deny = ['mcp__*'];
  assert.throws(() => wirer.assertGuardHooks(guard, undefined, JSON.stringify(settings)), /not a plain name/);
  settings.permissions.deny = ['Bash(rm -r *)'];
  assert.throws(() => wirer.assertGuardHooks(guard, undefined, JSON.stringify(settings)), /refuse no tool as a whole/);
});

test('himmel-guard matchers come from himmel-ops and an unreadable lookup fails closed', () => {
  const guard = readFileSync(GUARD_HOOKS_PATH, 'utf8');
  const ops = JSON.parse(readFileSync(join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'hooks.json'), 'utf8'));
  const privesc = ops.hooks.PreToolUse.findLast((group) => group.hooks[0].command.includes('/block-docker-privesc.sh"'));
  privesc.matcher = '';
  assert.throws(() => wirer.assertGuardHooks(guard, JSON.stringify(ops)), /no plain matcher/);
  privesc.matcher = 'Bash';
  assert.throws(() => wirer.assertGuardHooks(guard, JSON.stringify(ops)), /inventory mismatch/);
  assert.throws(() => wirer.assertGuardHooks(guard, '{"hooks":{}}'), /no plain matcher/);
});

test('a drifted himmel-guard hooks.json fails --check without writing', () => {
  const root = makeTmpDir('wire-guard-');
  const dir = join(root, 'himmel-guard', 'hooks');
  mkdirSync(dir, { recursive: true });
  const path = join(dir, 'hooks.json');
  const text = readFileSync(GUARD_HOOKS_PATH, 'utf8').replace(' --himmel-skip', '');
  writeFileSync(path, text);
  const run = spawnSync(process.execPath, [WIRER, '--check', path], { encoding: 'utf8' });
  assert.equal(run.status, 1);
  assert.match(run.stderr, /himmel-guard hook inventory mismatch/);
  assert.equal(readFileSync(path, 'utf8'), text);
  rmSync(root, { recursive: true, force: true });
});

test('the peer mark after a tool call starts nothing without a peer bridge, and starts with one', () => {
  const hooks = JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8')).hooks;
  const script = join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'peer-taint-mark.sh');
  for (const event of ['PostToolUse', 'PostToolUseFailure']) {
    const { command } = hooks[event].flatMap((g) => g.hooks).find((h) => h.command.includes('/peer-taint-mark.sh'));
    const dir = makeTmpDir('peer-gate-');
    try {
      mkdirSync(join(dir, 'hooks'));
      writeFileSync(join(dir, 'hooks', 'run-node.sh'), 'printf "%s\\n" "$*" >> "$HOME/started"\n');
      const env = { PATH: process.env.PATH, HOME: dir, CLAUDE_PLUGIN_ROOT: dir };
      const started = () => {
        rmSync(join(dir, 'started'), { force: true });
        const run = spawnSync('sh', ['-c', command], { encoding: 'utf8', input: '{}', env });
        assert.equal(run.status, 0, run.stderr);
        return existsSync(join(dir, 'started'));
      };
      const scriptStatus = () => spawnSync(resolveBash(), [script], { encoding: 'utf8', input: '<<<PEER-UNTRUSTED', env }).status;
      assert.equal(started(), false, event);
      assert.equal(scriptStatus(), 0);
      mkdirSync(join(dir, '.himmel'));
      writeFileSync(join(dir, '.himmel', 'peer-bridge'), '');
      assert.equal(started(), false, event);
      assert.equal(scriptStatus(), 0);
      rmSync(join(dir, '.himmel', 'peer-bridge'));
      mkdirSync(join(dir, '.himmel', 'peer-bridge'));
      assert.equal(started(), true, event);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }
});
