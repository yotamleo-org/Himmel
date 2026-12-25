import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const WIRER = join(HERE, 'wire-plugin-hook-bash.mjs');
const WIRER_URL = pathToFileURL(WIRER).href;
const PLUGIN_HOOKS = join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'hooks.json');

const WIRED_PREFIX = 'command -p sh "${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js" ';
const SCOPE_LIB = '${CLAUDE_PLUGIN_ROOT}/hooks/lib/himmel-scope.sh';
const gate = (flag) => `if command -p sh "${SCOPE_LIB}" skip${flag ? ` ${flag}` : ''}; then exit 0; fi; `;
const SCOPED_PREFIX = `${WIRED_PREFIX}--himmel-scope `;
const stripGate = (command) => command.replace(/^if command -p sh "[^"]*himmel-scope\.sh" skip[^;]*; then exit 0; fi; /, '');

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
      const group = pluginHooks.hooks.PreToolUse[2];
      group.hooks[0].command = legacyDotWiredCommand('block-docker-privesc.sh', token);
      writeFileSync(fixture, `${JSON.stringify(pluginHooks, null, 2)}\n`);

      const result = invoke(fixture);
      assert.equal(result.status, 0, result.stderr);
      assert.match(result.stdout, new RegExp(`rewrote ${LONE_COUNT} hook command\\(s\\)`));

      const after = JSON.parse(readFileSync(fixture, 'utf8'));
      const rewritten = after.hooks.PreToolUse[2].hooks[0].command;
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
    [hooks[2].hooks[0].command, hooks[3].hooks[0].command] = [hooks[3].hooks[0].command, hooks[2].hooks[0].command];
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

test('guard-rm-writes.sh keeps its own entry for every tool but Bash, plugin-sourced, right after guard-judge-writes.sh', () => {
  const pre = JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8')).hooks.PreToolUse;
  const scripts = pre.flatMap((g) => g.hooks.map((h) => h.command.match(/([A-Za-z0-9._-]+\.sh)"$/)[1]));
  assert.equal(scripts.indexOf('guard-rm-writes.sh'), 16);
  assert.equal(scripts.indexOf('guard-rm-writes.sh'), scripts.indexOf('guard-judge-writes.sh') + 1);
  const entry = pre.find((g) => g.hooks.some((h) => h.command.endsWith('/hooks/guard-rm-writes.sh"')));
  assert.equal(entry.matcher, '.*Bash.+|.+Bash.*|Edit|Write|MultiEdit|NotebookEdit|mcp__.*');
  assert.equal(entry.hooks[0].command, `${WIRED_PREFIX}"\${CLAUDE_PLUGIN_ROOT}/hooks/guard-rm-writes.sh"`);
});

test('block-busy-loop.sh is a plugin-sourced member of the Bash chain, never a $CLAUDE_PROJECT_DIR one', () => {
  const pre = JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8')).hooks.PreToolUse;
  const entries = pre.filter((g) => g.hooks.some((h) => h.command.includes('block-busy-loop.sh')));
  assert.equal(entries.length, 1);
  assert.equal(entries[0].matcher, 'Bash');
  assert.ok(entries[0].hooks[0].command.startsWith(`${WIRED_PREFIX}--chain --entry-timeout-s=400 --each `));
  assert.ok(entries[0].hooks[0].command.includes(' --himmel-scope "${CLAUDE_PLUGIN_ROOT}/hooks/block-busy-loop.sh" '));
});

test('redirect-webfetch-walled-hosts.sh is a plugin-sourced WebFetch entry, never a $CLAUDE_PROJECT_DIR one', () => {
  const pre = JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8')).hooks.PreToolUse;
  const entries = pre.filter((g) => g.hooks.some((h) => h.command.includes('redirect-webfetch-walled-hosts.sh')));
  assert.equal(entries.length, 1);
  assert.equal(entries[0].matcher, 'WebFetch');
  assert.equal(entries[0].hooks[0].command, `${gate('')}${SCOPED_PREFIX}"\${CLAUDE_PLUGIN_ROOT}/hooks/redirect-webfetch-walled-hosts.sh"`);
});

const REPO_ROOT = join(HERE, '..', '..');
const PLUGIN_ROOT = join(REPO_ROOT, 'marketplace', 'plugins', 'himmel-ops');
const GUARD = 'guard-readiness-tools.sh';
const GUARD_COMMAND = `${gate('HIMMEL_READINESS=1')}${SCOPED_PREFIX}--optional --fail-closed-when "HIMMEL_READINESS=1" "$CLAUDE_PROJECT_DIR/scripts/hooks/${GUARD}"`;

function groupsWith(event, script) {
  return JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8')).hooks[event].filter((g) => g.hooks.some((h) => h.command.includes(`/${script}"`)));
}

test('the readiness guard is first in the Bash chain and has ONE more PreToolUse entry for every other tool: project-delivered, fail-closed on exactly HIMMEL_READINESS=1, just before the last peer-taint group', () => {
  const [chain, ...entries] = groupsWith('PreToolUse', GUARD);
  assert.equal(chain.matcher, 'Bash');
  assert.ok(chain.hooks[0].command.startsWith(`${WIRED_PREFIX}--chain --entry-timeout-s=400 --each --himmel-scope --optional --fail-closed-when "HIMMEL_READINESS=1" "$CLAUDE_PROJECT_DIR/scripts/hooks/${GUARD}" `));
  assert.equal(entries.length, 1);
  for (const tool of ['', 'B', 'Ba', 'Bas', 'BashOutput', 'Read', 'Monitor', 'mcp__x__y', 'Batch', 'Bart']) assert.match(tool, new RegExp(entries[0].matcher));
  assert.doesNotMatch('Bash', new RegExp(entries[0].matcher));
  assert.equal(entries[0].hooks.length, 1);
  assert.equal(entries[0].hooks[0].command, GUARD_COMMAND);
  assert.equal(entries[0].hooks[0].timeout, 15);
  const pre = JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8')).hooks.PreToolUse;
  const index = pre.indexOf(pre.findLast((g) => g.hooks[0].command.includes(GUARD)));
  assert.equal(pre[index + 1].hooks[0].command.includes('peer-taint-gate.sh'), true, 'the peer taint gate stays the last PreToolUse group');
  assert.equal(index, pre.length - 2);
  for (const event of Object.keys(JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8')).hooks)) {
    if (event !== 'PreToolUse') assert.equal(groupsWith(event, GUARD).length, 0, `${event} must not register the guard`);
  }
});

test('no project-lane double registration, no second copy location, and the plugin policy copy equals the source', () => {
  const project = readFileSync(join(REPO_ROOT, '.claude', 'settings.json'), 'utf8');
  const projectWirer = readFileSync(join(HERE, 'wire-hook-bash.mjs'), 'utf8');
  assert.ok(!project.includes(GUARD), 'the guard is not in the project settings');
  assert.ok(!projectWirer.includes(GUARD), 'the guard is not in the project wirer inventory');
  assert.equal(existsSync(join(PLUGIN_ROOT, 'hooks', GUARD)), false, 'the guard has no new plugin hooks/ copy');
  assert.equal(readFileSync(join(HERE, GUARD), 'utf8'), readFileSync(join(PLUGIN_ROOT, 'scripts', GUARD), 'utf8'), 'the plugin policy copy is byte-identical');
  assert.equal(statSync(join(HERE, GUARD)).mode & 0o777, statSync(join(PLUGIN_ROOT, 'scripts', GUARD)).mode & 0o777, 'same mode');
});

function runGuard({ marker, project, payload, pluginRoot = PLUGIN_ROOT, himmelRepo }) {
  const command = groupsWith('PreToolUse', GUARD).at(JSON.parse(payload).tool_name === 'Bash' ? 0 : -1).hooks[0].command;
  const env = { PATH: process.env.PATH, HOME: project, CLAUDE_PLUGIN_ROOT: pluginRoot, CLAUDE_PROJECT_DIR: project };
  if (himmelRepo !== undefined) env.HIMMEL_REPO = himmelRepo;
  if (marker !== undefined) env.HIMMEL_READINESS = marker;
  return spawnSync('sh', ['-c', command], { env, input: payload, encoding: 'utf8', timeout: 30000 });
}
const toolCall = (tool_name) => JSON.stringify({ session_id: 's', hook_event_name: 'PreToolUse', tool_name, tool_input: {} });

test('the registered guard command, through the real runner: marker 1 allows only the two readiness tools; any other marker value is the silent generic context', () => {
  for (const tool of ['mcp__readiness__inspect', 'mcp__readiness__act']) {
    const r = runGuard({ marker: '1', project: REPO_ROOT, payload: toolCall(tool) });
    assert.equal(r.status, 0, `${tool}: ${r.stderr}`);
    assert.equal(r.stdout, '');
  }
  for (const tool of ['Bash', 'Read', 'Write', 'Edit', 'mcp__readiness__finish', 'mcp__readiness__act ', 'mcp__other__inspect', 'Agent']) {
    const r = runGuard({ marker: '1', project: REPO_ROOT, payload: toolCall(tool) });
    assert.equal(r.status, 2, `${tool} must be denied`);
    assert.match(r.stdout + r.stderr, /readiness tool-deny/);
  }
  for (const marker of [undefined, '', '0', 'yes', '01', '1 ', 'true']) {
    const r = runGuard({ marker, project: REPO_ROOT, payload: toolCall('Bash') });
    assert.equal(r.status, 0, `marker ${JSON.stringify(marker)} is the generic context`);
    assert.equal(r.stdout, '');
  }
});

test('the registered guard command fails CLOSED when its script is missing under the marker, and is silent without it', () => {
  const empty = makeTmpDir('wire-readiness-empty-');
  const bare = makeTmpDir('wire-readiness-bare-plugin-');
  mkdirSync(join(bare, 'scripts'));
  symlinkSync(join(PLUGIN_ROOT, 'hooks'), join(bare, 'hooks'));
  const closed = runGuard({ marker: '1', project: empty, pluginRoot: bare, himmelRepo: empty, payload: toolCall('mcp__readiness__inspect') });
  assert.equal(closed.status, 2);
  assert.match(closed.stderr, /failing closed/);
  for (const marker of [undefined, '', '0', 'yes']) {
    const open = runGuard({ marker, project: empty, pluginRoot: bare, himmelRepo: empty, payload: toolCall('Bash') });
    assert.equal(open.status, 0, `marker ${JSON.stringify(marker)} with no script is a plain skip`);
  }
  rmSync(bare, { recursive: true, force: true });
  rmSync(empty, { recursive: true, force: true });
});

test('the registered guard command runs the plugin-local copy when the project ships none', () => {
  const empty = makeTmpDir('wire-readiness-local-');
  const allowed = runGuard({ marker: '1', project: empty, payload: toolCall('mcp__readiness__inspect') });
  assert.equal(allowed.status, 0, allowed.stderr);
  const denied = runGuard({ marker: '1', project: empty, payload: toolCall('Bash') });
  assert.equal(denied.status, 2);
  assert.match(denied.stdout + denied.stderr, /readiness tool-deny/);
  rmSync(empty, { recursive: true, force: true });
});

const SESSION = 'readiness-session.sh';
const sessionCommand = (verb) => `${gate('HIMMEL_READINESS=1')}${SCOPED_PREFIX}--optional --fail-closed-when "HIMMEL_READINESS=1" "$CLAUDE_PROJECT_DIR/scripts/hooks/${SESSION}" ${verb}`;

test('the readiness session script is registered once per verb: startup at SessionStart, cleanup at SessionEnd, each project-delivered with its fixed argument, last in its event', () => {
  const doc = JSON.parse(readFileSync(PLUGIN_HOOKS, 'utf8'));
  for (const [event, verb, timeout] of [['SessionStart', 'startup', 15], ['SessionEnd', 'cleanup', 3]]) {
    const entries = groupsWith(event, SESSION);
    assert.equal(entries.length, 1, `${event} registers the session script once`);
    assert.equal(entries[0].hooks.length, 1);
    assert.equal(entries[0].hooks[0].command, sessionCommand(verb));
    assert.equal(entries[0].hooks[0].timeout, timeout);
    assert.deepEqual(doc.hooks[event].at(-1), entries[0], `${event}: the session group is the last, after every existing hook`);
  }
  for (const event of Object.keys(doc.hooks)) {
    if (event !== 'SessionStart' && event !== 'SessionEnd') assert.equal(groupsWith(event, SESSION).length, 0, `${event} must not register the session script`);
  }
});

test('the session script has no project-lane registration, no plugin hooks/ copy, and its plugin copy equals the source', () => {
  const project = readFileSync(join(REPO_ROOT, '.claude', 'settings.json'), 'utf8');
  const projectWirer = readFileSync(join(HERE, 'wire-hook-bash.mjs'), 'utf8');
  assert.ok(!project.includes(SESSION), 'the session script is not in the project settings');
  assert.ok(!projectWirer.includes(SESSION), 'the session script is not in the project wirer inventory');
  assert.equal(existsSync(join(PLUGIN_ROOT, 'hooks', SESSION)), false, 'the session script has no new plugin hooks/ copy');
  assert.equal(readFileSync(join(HERE, SESSION), 'utf8'), readFileSync(join(PLUGIN_ROOT, 'scripts', SESSION), 'utf8'), 'the plugin copy is byte-identical');
  assert.equal(statSync(join(HERE, SESSION)).mode & 0o777, statSync(join(PLUGIN_ROOT, 'scripts', SESSION)).mode & 0o777, 'same mode');
});

test('the wirer refuses a session entry with the wrong verb, a swapped verb, no verb, an extra word, another marker or a plugin-directory source, without writing', () => {
  const mutations = [
    ['SessionStart', 'a startup entry carrying the cleanup verb', (c) => c.replace(/ startup$/, ' cleanup')],
    ['SessionEnd', 'a cleanup entry carrying the startup verb', (c) => c.replace(/ cleanup$/, ' startup')],
    ['SessionStart', 'a startup entry with no verb', (c) => c.replace(/ startup$/, '')],
    ['SessionStart', 'a startup entry with an extra word', (c) => `${c} verify`],
    ['SessionEnd', 'a cleanup entry that drops the marker flag', (c) => c.replace(' --fail-closed-when "HIMMEL_READINESS=1"', '')],
    ['SessionStart', 'a startup entry with another marker', (c) => c.replace('HIMMEL_READINESS=1', 'HIMMEL_WORKER=1')],
    ['SessionEnd', 'a cleanup entry registered from the plugin hooks directory', () => `${WIRED_PREFIX}"\${CLAUDE_PLUGIN_ROOT}/hooks/${SESSION}" cleanup`],
  ];
  for (const [event, label, change] of mutations) {
    withFixture((fixture) => {
      const doc = JSON.parse(readFileSync(fixture, 'utf8'));
      const hook = doc.hooks[event].flatMap((g) => g.hooks).find((h) => h.command.includes(SESSION));
      assert.ok(hook, label);
      hook.command = change(hook.command);
      writeFileSync(fixture, `${JSON.stringify(doc, null, 2)}\n`);
      const before = readFileSync(fixture, 'utf8');
      const result = invoke(fixture);
      assert.equal(result.status, 1, label);
      assert.match(result.stderr, /command inventory mismatch/, label);
      assert.equal(readFileSync(fixture, 'utf8'), before, label);
    }, { wired: true });
  }
});

test('the wirer migrates an unwired session entry to the wired command with its verb kept', () => {
  withFixture((fixture) => {
    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    const doc = JSON.parse(readFileSync(fixture, 'utf8'));
    const verbs = ['SessionStart', 'SessionEnd'].map((e) => doc.hooks[e].flatMap((g) => g.hooks).find((h) => h.command.includes(SESSION))?.command);
    assert.deepEqual(verbs, [sessionCommand('startup'), sessionCommand('cleanup')]);
  });
});

test('the wirer refuses a guard entry that drops its marker flag, uses another marker or moves to the plugin hooks directory, without writing', () => {
  const mutations = [
    ['a guard without the fail-closed flag', (c) => c.replace(' --fail-closed-when "HIMMEL_READINESS=1"', '')],
    ['a guard with another marker', (c) => c.replace('HIMMEL_READINESS=1', 'HIMMEL_WORKER=1')],
    ['a guard registered from the plugin hooks directory', () => `${WIRED_PREFIX}"\${CLAUDE_PLUGIN_ROOT}/hooks/${GUARD}"`],
  ];
  for (const [label, change, which] of mutations.flatMap(([l, c]) => [[`${l}, in the chain`, c, 0], [`${l}, in its own entry`, c, -1]])) {
    withFixture((fixture) => {
      const doc = JSON.parse(readFileSync(fixture, 'utf8'));
      const hook = Object.values(doc.hooks).flatMap((groups) => groups.flatMap((g) => g.hooks)).filter((h) => h.command.includes(GUARD)).at(which);
      assert.ok(hook, label);
      hook.command = change(hook.command);
      writeFileSync(fixture, `${JSON.stringify(doc, null, 2)}\n`);
      const before = readFileSync(fixture, 'utf8');
      const result = invoke(fixture);
      assert.equal(result.status, 1, label);
      assert.match(result.stderr, /command inventory mismatch/, label);
      assert.equal(readFileSync(fixture, 'utf8'), before, label);
    }, { wired: true });
  }
});

const wirer = await import(WIRER_URL);
const PROJECT_HOOK = 'block-merged-pr-commit.sh';

function entryOf(doc, script) {
  return Object.values(doc.hooks).flatMap((groups) => groups.flatMap((g) => g.hooks)).find((h) => h.command.includes(`/${script}"`) && !h.command.includes(' --each '));
}

for (const [label, change] of [
  ['a member is dropped', (h) => { h.command = h.command.replace(' --himmel-scope "${CLAUDE_PLUGIN_ROOT}/hooks/block-busy-loop.sh"', ''); }],
  ['a member loses its scope flag', (h) => { h.command = h.command.replace(' --himmel-scope "${CLAUDE_PLUGIN_ROOT}/hooks/block-busy-loop.sh"', ' "${CLAUDE_PLUGIN_ROOT}/hooks/block-busy-loop.sh"'); }],
  ['a member gets a shorter window', (h) => { h.command = h.command.replace('--window-s=60', '--window-s=15'); }],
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
  'inject-minerva-critic.sh', 'block-docker-privesc.sh', 'block-infra-destroy.sh', 'block-merged-pr-commit.sh',
  'block-unresolved-cr-merge.sh', 'block-worker-write-fence.sh', 'block-graphify-egress.sh', 'block-rogue-codex-exec.sh',
  'block-lesson-enforcement-writes.sh', 'guard-implementor-dispatch.sh', 'guard-chief-dispatch.sh', 'guard-subagent-model.sh',
  'guard-retask-channel.sh', 'guard-chief-foreground.sh', 'guard-chief-kill.sh',
  'block-vault-sweep.sh', 'redirect-webfetch-walled-hosts.sh', 'steer-t3-tool-calls.sh', 'guard-readiness-tools.sh',
  'inject-where-are-we.sh', 'inject-doc-freshness.sh', 'inject-worktree-nudge.sh', 'record-hook-integrity.sh',
  'record-primary-baseline.sh', 'readiness-session.sh', 'refresh-where-are-we-on-end.sh', 'jira-nudge-on-end.sh',
  'telegram-session-end.sh', 'telegram-notification.sh', 'suggest-missing-path.sh',
  'block-busy-loop.sh', 'block-token-shaped-web-query.sh',
];

const INVENTORY = wirer.EXPECTED_HOOKS.flatMap((row) => row.each ?? [row]);

test('the slice A inventory marks exactly the spec 2.5 slice A rows himmelScope true; the slice B rows stay false', () => {
  const scoped = new Set(INVENTORY.filter((row) => row.himmelScope === true).map((row) => row.script));
  assert.deepEqual([...scoped].sort(), [...new Set(SLICE_A_SCOPED)].sort());
  const unscoped = INVENTORY.filter((row) => row.himmelScope !== true).map((row) => row.script);
  assert.deepEqual([...new Set(unscoped)].sort(), [
    'block-agent-native-egress.sh',
    'guard-judge-writes.sh', 'guard-rm-writes.sh',
    'peer-taint-gate.sh', 'peer-taint-mark.sh', 'peer-taint-resume.sh', 'phi-read-mark.sh',
  ]);
});

test('the structural rule refuses a project-relative row without himmelScope and accepts the inventory', () => {
  assert.doesNotThrow(() => wirer.assertInventoryStructure(wirer.EXPECTED_HOOKS));
  const mutated = wirer.EXPECTED_HOOKS.map((row) => (row.script === PROJECT_HOOK ? { ...row, himmelScope: false } : row));
  assert.throws(() => wirer.assertInventoryStructure(mutated), /project-relative.*himmelScope/);
  const member = wirer.EXPECTED_HOOKS.map((row) => (row.each ? { ...row, each: row.each.map((m) => ({ ...m, himmelScope: false })) } : row));
  assert.throws(() => wirer.assertInventoryStructure(member), /project-relative.*himmelScope/);
  const tight = wirer.EXPECTED_HOOKS.map((row) => (row.each ? { ...row, entryTimeoutS: 370 } : row));
  assert.throws(() => wirer.assertInventoryStructure(tight), /need an entry timeout/);
});

const GUARD_HOOKS_PATH = join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-guard', 'hooks', 'hooks.json');

test('the live himmel-guard hooks.json matches GUARD_HOOKS: the five universal fences and nothing else', () => {
  assert.doesNotThrow(() => wirer.assertGuardHooks(readFileSync(GUARD_HOOKS_PATH, 'utf8')));
  assert.equal(wirer.GUARD_HOOKS.length, 5);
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
