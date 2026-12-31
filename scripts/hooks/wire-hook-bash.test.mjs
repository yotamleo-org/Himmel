import { test as baseTest } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import { assertNoDuplicateInChain, assertNoRepeatedRun, assertOnlyHookCommandsChanged, assertPermissionsUnchanged, ENTRY_GATES, EXPECTED_SCRIPT_ORDER, readPhaseEntry } from './wire-hook-bash.mjs';
import { ENTRY_GATES as PHASE_GATES, wrap } from '../himmel/go-phase.mjs';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import { resolveBash } from './run-hook-with-bash.js';

const SANDBOX_HOME = makeTmpDir('wire-hook-bash-home-');
Object.assign(process.env, { HOME: SANDBOX_HOME, XDG_CONFIG_HOME: join(SANDBOX_HOME, '.config'), HIMMEL_CONFIG_DIR: join(SANDBOX_HOME, '.himmel'), CLAUDE_CONFIG_DIR: join(SANDBOX_HOME, '.claude'), CLAUDE_USER_SETTINGS: join(SANDBOX_HOME, '.claude', 'settings.json'), GIT_CONFIG_GLOBAL: join(SANDBOX_HOME, '.gitconfig') });

const HERE = dirname(fileURLToPath(import.meta.url));
const WIRER = join(HERE, 'wire-hook-bash.mjs');
const SETTINGS = join(HERE, '..', '..', '.claude', 'settings.json');

const SCRIPT_COUNT = EXPECTED_SCRIPT_ORDER.length;
const REWROTE_RE = new RegExp(`rewrote ${SCRIPT_COUNT} hook command\\(s\\)`);
const WOULD_REWRITE_RE = new RegExp(`would rewrite ${SCRIPT_COUNT} hook command\\(s\\).*wrote nothing`);

const WIRED_LAUNCHER = 'if [ -f "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" ]; then command -p sh "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js"';

const LEGACY_LAUNCHER_TOKENS = ['.', 'sh'];
function legacyLauncher(token) {
  return `if [ -f "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" ]; then ${token} "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js"`;
}

function legacyDotWiredCommand(script, token = '.') {
  const target = '$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js';
  const argsSuffix = ` "$CLAUDE_PROJECT_DIR/scripts/hooks/${script}"`;
  return `${legacyLauncher(token)}${argsSuffix}; else node "${target}"${argsSuffix}; fi`;
}

const SETTINGS_SKIP = existsSync(SETTINGS)
  ? undefined
  : '.claude/settings.json (PRIVATE_PATHS) is absent — public mirror / adopter checkout lacks the private fixture this suite is the spec for';
const test = (name, fn) => baseTest(name, SETTINGS_SKIP ? { skip: SETTINGS_SKIP } : {}, fn);

const ungate = (command) => Object.values(ENTRY_GATES).reduce((text, gate) => text.replace(gate, ''), command);

function unwire(text) {
  const settings = JSON.parse(text);
  for (const groups of Object.values(settings.hooks)) {
    for (const group of groups) {
      group.hooks = group.hooks.flatMap((hook) => {
        const whole = readPhaseEntry(hook.command)?.today ?? String(hook.command || '');
        const command = ungate(whole);
        if (!command.startsWith(WIRED_LAUNCHER)) return [hook];
        const scripts = [...new Set(
          [...command.matchAll(/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)/g)].map((m) => m[1])
        )];
        return scripts.map((script) => ({ ...hook, command: `bash $CLAUDE_PROJECT_DIR/scripts/hooks/${script}` }));
      });
    }
  }
  return `${JSON.stringify(settings, null, 2)}\n`;
}

function withFixture(run, { wired = false } = {}) {
  const dir = makeTmpDir('wire-hook-bash-');
  const fixture = join(dir, 'settings.json');
  try {
    const source = readFileSync(SETTINGS, 'utf8');
    writeFileSync(fixture, wired ? source : unwire(source));
    return run(fixture);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function invoke(...args) {
  return spawnSync(process.execPath, [WIRER, ...args], { encoding: 'utf8' });
}

function commands(settings) {
  return Object.values(settings.hooks).flatMap((groups) =>
    groups.flatMap((group) => group.hooks.map((hook) => hook.command))
  );
}

test('rewrites the known hook inventory through the Bash resolver', () => {
  withFixture((fixture) => {
    const before = JSON.parse(readFileSync(fixture, 'utf8'));
    const result = invoke(fixture);
    const after = JSON.parse(readFileSync(fixture, 'utf8'));

    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, REWROTE_RE);

    const all = commands(after).map(ungate);
    const wired = all.filter((c) => c.startsWith(WIRED_LAUNCHER));
    assert.equal(wired.length, SCRIPT_COUNT);
    for (const command of wired) {
      assert.ok(command.startsWith(`${WIRED_LAUNCHER} `));
    }
    const foreign = all.filter((c) => !c.startsWith(WIRED_LAUNCHER));
    assert.ok(foreign.length > 0, 'foreign hook commands coexist with the owned inventory');
    assert.deepEqual(after.permissions, before.permissions);
  });
});

const PHASED = 'detect-token-in-output';
const TODAY = `${WIRED_LAUNCHER} "$CLAUDE_PROJECT_DIR/scripts/hooks/${PHASED}.sh"; else node "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js" "$CLAUDE_PROJECT_DIR/scripts/hooks/${PHASED}.sh"; fi`;

function checkPhased(change) {
  return withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const hook = settings.hooks.PostToolUse.flatMap((g) => g.hooks).find((h) => (readPhaseEntry(h.command)?.today ?? h.command) === TODAY);
    hook.command = change(wrap('PostToolUse', PHASED, hook.timeout, TODAY), hook);
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    return invoke('--check', fixture);
  }, { wired: true });
}

test('a wrapped entry of the phase list is read as today\'s entry', () => {
  const result = checkPhased((command) => command);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /already wired/);
});

for (const [name, change] of [
  ['a name outside the list', (c) => wrap('PostToolUse', 'record-read-clamp', 60, TODAY.replaceAll(PHASED, 'record-read-clamp'))],
  ['another event', (c) => c.replace(' PostToolUse ', ' Stop ')],
  ['another limit', (c, hook) => wrap('PostToolUse', PHASED, hook.timeout + 1, TODAY)],
  ['another script inside', (c, hook) => wrap('PostToolUse', PHASED, hook.timeout, TODAY.replaceAll(PHASED, 'read-clamp'))],
  ['text after the quoted command', (c) => `${c} ; true`],
  ['a second quoted word', (c) => `${c} 'true'`],
]) {
  test(`a wrapped entry with ${name} is refused`, () => {
    const result = checkPhased(change);
    assert.equal(result.status, 1, result.stdout);
    assert.match(result.stderr, /REFUSED/);
  });
}

test('another wrapper path is not read as today\'s entry', () => {
  const result = checkPhased((c) => c.replace('phase-entry.sh', 'other-entry.sh'));
  assert.doesNotMatch(result.stdout, /already wired/);
});

test('no hook command in the live settings.json invokes bash by bare name', () => {
  const live = JSON.parse(readFileSync(SETTINGS, 'utf8'));
  const bare = commands(live).map((command) => readPhaseEntry(command)?.today ?? command).filter((command) => /(^|\s)bash(\s|$)/.test(command));
  assert.deepEqual(bare, [], 'every hook command must route through run-hook-with-bash.js');
});

for (const token of LEGACY_LAUNCHER_TOKENS) {
  test(`migrates a superseded \`${token}\`-wired command to the command -p sh form`, () => {
    withFixture((fixture) => {
      const settings = JSON.parse(readFileSync(fixture, 'utf8'));
      const hooks = settings.hooks.PreToolUse[0].hooks;
      const script = hooks[0].command.match(/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)/)[1];
      hooks[0].command = legacyDotWiredCommand(script, token);
      writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);

      const result = invoke(fixture);
      assert.equal(result.status, 0, result.stderr);
      assert.match(result.stdout, REWROTE_RE);

      const after = JSON.parse(readFileSync(fixture, 'utf8'));
      const rewritten = after.hooks.PreToolUse[0].hooks[0].command;
      assert.ok(rewritten.startsWith(`${WIRED_LAUNCHER} `), `\`${token}\`-wired entry migrated to the command -p sh form`);
      assert.ok(rewritten.includes(script), 'the script argument survived the migration');
      assert.ok(!rewritten.startsWith(`${legacyLauncher(token)} `), 'no residual superseded launcher remains');
    });
  });
}

test('no hook command in the live settings.json matches a superseded launcher shape', () => {
  const live = JSON.parse(readFileSync(SETTINGS, 'utf8'));
  for (const token of LEGACY_LAUNCHER_TOKENS) {
    const stale = commands(live).filter((c) => c.startsWith(`${legacyLauncher(token)} `));
    assert.deepEqual(stale, [], `every run-node.sh launch must use \`command -p sh\`, not \`${token}\` (ACME-2758)`);
  }
});

test('the retired retrieval nudge is gone from the inventory, settings.json and disk', () => {
  assert.ok(!EXPECTED_SCRIPT_ORDER.includes('retrieval-nudge.sh'));
  assert.ok(!readFileSync(SETTINGS, 'utf8').includes('retrieval-nudge'));
  assert.ok(!existsSync(join(HERE, 'retrieval-nudge.sh')));
});

test('is idempotent after the first rewrite', () => {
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

test('refuses an unrecognised hook entry without writing', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    settings.hooks.PreToolUse[0].hooks[0].command =
      'bash $CLAUDE_PROJECT_DIR/scripts/hooks/not-in-the-inventory.sh';
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');

    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /unrecognised hook script: not-in-the-inventory\.sh/);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

test('refuses a known hook script in the wrong inventory entry', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const hooks = settings.hooks.PreToolUse[0].hooks;
    [hooks[0].command, hooks[1].command] = [hooks[1].command, hooks[0].command];
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');

    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /script inventory mismatch: expected auto-approve-safe-bash\.sh, found block-read-secrets\.sh/);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

test('refuses a missing owned hook script without writing', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const hooks = settings.hooks.PostToolUse[0].hooks;
    const ownedIndex = hooks.findIndex((h) => (h.command ?? '').includes('/scripts/hooks/'));
    assert.ok(ownedIndex >= 0, 'expected an OWNED scripts/hooks/*.sh entry to splice out');
    hooks.splice(ownedIndex, 1);
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');

    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, new RegExp(`inventory size mismatch: expected ${SCRIPT_COUNT}, found ${SCRIPT_COUNT - 1}`));
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

function withoutScript(source, script) {
  const settings = JSON.parse(source);
  for (const group of settings.hooks.SessionStart) {
    const idx = group.hooks.findIndex((h) => (h.command ?? '').includes(`/scripts/hooks/${script}`));
    if (idx !== -1) {
      group.hooks.splice(idx, 1);
      return settings;
    }
  }
  throw new Error(`fixture setup: ${script} not found in hooks.SessionStart to remove`);
}

test('installs a missing owned SessionStart entry back into place', () => {
  withFixture((fixture) => {
    const settings = withoutScript(readFileSync(fixture, 'utf8'), 'qmd-staleness-notice.sh');
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const beforePermissions = settings.permissions;

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, REWROTE_RE);

    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    assert.deepEqual(after.permissions, beforePermissions);

    const sessionHooks = after.hooks.SessionStart[0].hooks;
    const idx = sessionHooks.findIndex((h) => (h.command ?? '').includes('qmd-staleness-notice.sh'));
    assert.ok(idx > 0, 'qmd-staleness-notice.sh entry was reinstalled');
    assert.ok(sessionHooks[idx].command.startsWith(`${WIRED_LAUNCHER} `));
    assert.match(sessionHooks[idx - 1].command, /inject-initiative\.sh/);
    assert.equal(sessionHooks[idx].timeout, 30, 'installed entry carries a bounded 30s timeout');
  });
});

test('installs the bus delivery hooks into PostToolUse and SessionStart, dark and idempotent', () => {
  withFixture((fixture) => {
    const strip = JSON.parse(readFileSync(fixture, 'utf8'));
    for (const event of ['PostToolUse', 'SessionStart']) {
      for (const group of strip.hooks[event]) {
        group.hooks = group.hooks.filter((h) => !/bus-deliver-(hook|sessionstart)\.sh/.test(h.command ?? ''));
      }
    }
    writeFileSync(fixture, `${JSON.stringify(strip, null, 2)}\n`);

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    const find = (event, name) => {
      for (const group of after.hooks[event]) {
        const idx = group.hooks.findIndex((h) => (h.command ?? '').includes(name));
        if (idx !== -1) return { hooks: group.hooks, idx };
      }
      return null;
    };
    const post = find('PostToolUse', 'bus-deliver-hook.sh');
    assert.ok(post, 'bus-deliver-hook.sh installed under PostToolUse');
    assert.equal(after.hooks.PostToolUse.find((g) => g.hooks === post.hooks).matcher, '*');
    assert.equal(post.hooks[post.idx].timeout, 30);
    const start = find('SessionStart', 'bus-deliver-sessionstart.sh');
    assert.ok(start, 'bus-deliver-sessionstart.sh installed under SessionStart');
    assert.match(start.hooks[start.idx - 1].command, /qmd-staleness-notice\.sh/);
    assert.ok(!find('SessionStart', 'bus-deliver-hook.sh'), 'the PostToolUse script is not installed under SessionStart');

    const again = invoke(fixture);
    assert.equal(again.status, 0, again.stderr);
    assert.match(again.stdout, /already wired; no change made/);
  });
});

test('owns PostToolUseFailure: an impostor scripts/hooks/*.sh script there is refused', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    settings.hooks.PostToolUseFailure.push({ matcher: 'Read', hooks: [{ type: 'command', command: 'bash $CLAUDE_PROJECT_DIR/scripts/hooks/totally-rogue.sh' }] });
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');
    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /PostToolUseFailure.*unrecognised hook script: totally-rogue\.sh/);
    assert.equal(readFileSync(fixture, 'utf8'), before, 'nothing written');
  });
});

test('installs the AFK prompt hook under PermissionRequest after gate-shapes, wired', () => {
  withFixture((fixture) => {
    const strip = JSON.parse(readFileSync(fixture, 'utf8'));
    for (const groups of Object.values(strip.hooks)) {
      for (const group of groups) group.hooks = group.hooks.filter((h) => !/afk-prompt-to-request\.sh/.test(h.command ?? ''));
    }
    strip.hooks.PermissionRequest = strip.hooks.PermissionRequest.filter((group) => group.hooks.length > 0);
    writeFileSync(fixture, `${JSON.stringify(strip, null, 2)}\n`);

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    const where = Object.entries(after.hooks).flatMap(([event, groups]) =>
      groups.flatMap((group) => group.hooks.map((h, idx) => ({ event, hooks: group.hooks, idx, command: h.command ?? '' }))))
      .filter((e) => e.command.includes('afk-prompt-to-request.sh'));
    assert.deepEqual(where.map((e) => e.event), ['PermissionRequest']);
    assert.match(where[0].hooks[where[0].idx - 1].command, /permission-allow-gate-shapes\.sh/);
    assert.ok(where[0].command.startsWith(`${WIRED_LAUNCHER} `), 'the installed entry is routed through the launcher');
  });
});

test('refuses an impostor scripts/hooks/*.sh script under PermissionRequest', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    settings.hooks.PermissionRequest.push({ hooks: [{ type: 'command', command: 'bash $CLAUDE_PROJECT_DIR/scripts/hooks/totally-rogue.sh' }] });
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');

    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /invokes unrecognised hook script: totally-rogue\.sh/);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

test('installs a missing entry without disturbing an unrelated foreign SessionStart hook', () => {
  withFixture((fixture) => {
    const settings = withoutScript(readFileSync(fixture, 'utf8'), 'qmd-staleness-notice.sh');
    const planted = 'node "$CLAUDE_PROJECT_DIR/scripts/some-other-tool.mjs" hello';
    settings.hooks.SessionStart[0].hooks.push({ type: 'command', command: planted });
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);

    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    const sessionCommands = after.hooks.SessionStart[0].hooks.map((h) => h.command);
    assert.ok(sessionCommands.includes(planted), 'the unrelated foreign SessionStart hook was left untouched');
    assert.ok(sessionCommands.some((c) => c.includes('qmd-staleness-notice.sh')), 'the missing entry was reinstalled');
  });
});

test('still refuses the whole write when an impostor accompanies a legitimately-missing script', () => {
  withFixture((fixture) => {
    const settings = withoutScript(readFileSync(fixture, 'utf8'), 'qmd-staleness-notice.sh');
    settings.hooks.SessionStart[0].hooks.push({
      type: 'command',
      command: 'bash $CLAUDE_PROJECT_DIR/scripts/hooks/totally-rogue.sh',
    });
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');

    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /invokes unrecognised hook script: totally-rogue\.sh/);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

baseTest('assertOnlyHookCommandsChanged tolerates ONLY the declared inserted scripts', () => {
  const before = {
    permissions: { allow: [], deny: [], ask: [] },
    hooks: {
      SessionStart: [{ hooks: [
        { type: 'command', command: 'bash $CLAUDE_PROJECT_DIR/scripts/hooks/inject-initiative.sh' },
      ] }],
    },
  };
  const afterLegit = structuredClone(before);
  afterLegit.hooks.SessionStart[0].hooks.push({
    type: 'command', command: 'bash $CLAUDE_PROJECT_DIR/scripts/hooks/qmd-staleness-notice.sh',
  });
  assert.doesNotThrow(() => assertOnlyHookCommandsChanged(before, afterLegit, ['qmd-staleness-notice.sh']));

  const afterExtra = structuredClone(afterLegit);
  afterExtra.hooks.SessionStart[0].hooks.push({
    type: 'command', command: 'bash $CLAUDE_PROJECT_DIR/scripts/hooks/check-update-available.sh',
  });
  assert.throws(
    () => assertOnlyHookCommandsChanged(before, afterExtra, ['qmd-staleness-notice.sh']),
    /a parsed field outside hook commands changed; refusing to write/
  );
});

baseTest('permission gate refuses an injected permissions mutation', () => {
  const before = { permissions: { allow: ['Bash(git *)'], deny: [], ask: ['Read(*)'] } };
  const after = structuredClone(before);
  after.permissions.allow.push('Bash(everything *)');

  assert.throws(
    () => assertPermissionsUnchanged(before, after),
    /permissions\.allow changed; refusing to write/
  );
});

test('--check reports the rewrite and writes nothing', () => {
  withFixture((fixture) => {
    const before = readFileSync(fixture, 'utf8');
    const result = invoke('--check', fixture);

    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, WOULD_REWRITE_RE);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

test('accepts the live repo settings shape (foreign event keys + interleaved foreign entries)', () => {
  const live = JSON.parse(unwire(readFileSync(SETTINGS, 'utf8')));
  const eventKeys = Object.keys(live.hooks);
  assert.ok(eventKeys.includes('Stop') && eventKeys.includes('Notification'),
    'live file carries foreign event keys');
  assert.ok(
    live.hooks.SessionStart.some((g) => g.hooks.some((h) => h.command.includes('/scripts/observability/session-run-hook.ts'))),
    'an owned event carries a foreign entry',
  );

  withFixture((fixture) => {
    const result = invoke('--check', fixture);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, WOULD_REWRITE_RE);
  });
});

test('still refuses an impostor scripts/hooks/*.sh script under an owned event', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    settings.hooks.PreToolUse[0].hooks[0].command =
      'bash $CLAUDE_PROJECT_DIR/scripts/hooks/totally-rogue.sh';
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const before = readFileSync(fixture, 'utf8');

    const result = invoke(fixture);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /invokes unrecognised hook script: totally-rogue\.sh/);
    assert.equal(readFileSync(fixture, 'utf8'), before);
  });
});

test('rewrites the correct slots when a foreign event key precedes an owned one', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const hooks = settings.hooks;
    const reordered = { Stop: hooks.Stop };
    for (const k of Object.keys(hooks)) if (k !== 'Stop') reordered[k] = hooks[k];
    settings.hooks = reordered;
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);

    const stopBefore = settings.hooks.Stop[0].hooks[0].command;

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, REWROTE_RE);

    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    const preCommands = after.hooks.PreToolUse.flatMap((g) => g.hooks).map((h) => h.command);
    assert.ok(preCommands[0].includes('/scripts/hooks/run-hook-with-bash.js'),
      'the first OWNED command was rewritten to its resolver');
    const stopCommand = after.hooks.Stop[0].hooks[0].command;
    assert.match(stopCommand, /stop-chief-idle-guard\.sh/);
    assert.equal(stopCommand, stopBefore, 'the foreign Stop command was left untouched');
  });
});

test('accepts a known hook script under a foreign event key (appended)', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const planted = 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/auto-approve-safe-bash.sh"';
    settings.hooks.Stop = settings.hooks.Stop || [];
    settings.hooks.Stop.push({
      hooks: [{ type: 'command', command: planted }],
    });
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, REWROTE_RE);

    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    const wired = commands(after).filter((c) =>
      ungate(c).startsWith(WIRED_LAUNCHER));
    assert.equal(wired.length, SCRIPT_COUNT);
    const stopCommands = after.hooks.Stop.flatMap((g) => g.hooks).map((h) => h.command);
    assert.ok(stopCommands.includes(planted),
      'the known script under the foreign Stop key was left byte-identical');
  });
});

test('accepts a known hook script under a foreign event key ordered first', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const planted = 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/auto-approve-safe-bash.sh"';
    const hooks = settings.hooks;
    const stopGroup = { hooks: [{ type: 'command', command: planted }] };
    const reordered = { Stop: hooks.Stop ? [stopGroup, ...hooks.Stop] : [stopGroup] };
    for (const k of Object.keys(hooks)) if (k !== 'Stop') reordered[k] = hooks[k];
    settings.hooks = reordered;
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, REWROTE_RE);

    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    const preCommands = after.hooks.PreToolUse.flatMap((g) => g.hooks).map((h) => h.command);
    assert.ok(preCommands[0].includes('/scripts/hooks/run-hook-with-bash.js'),
      'the first OWNED command was rewritten to its resolver');
    const stopCommands = after.hooks.Stop.flatMap((g) => g.hooks).map((h) => h.command);
    assert.ok(stopCommands.includes(planted),
      'the known script under the foreign Stop key was left byte-identical');
  });
});

test('an unrecognised .sh under a foreign event key is left untouched (isolation)', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const planted = 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/not-ours-at-all.sh"';
    settings.hooks.Stop = settings.hooks.Stop || [];
    settings.hooks.Stop.push({
      hooks: [{ type: 'command', command: planted }],
    });
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, REWROTE_RE);

    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    const stopCommands = after.hooks.Stop.flatMap((g) => g.hooks).map((h) => h.command);
    assert.ok(stopCommands.includes(planted),
      'the unrecognised .sh under the foreign Stop key was left byte-identical');
  });
});

function withDeclaredBashChain(edit, check) {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const chainWord = /--chain (?:--entry-timeout-s=[0-9]+ )?"/;
    const group = settings.hooks.PreToolUse.find((g) => g.matcher === 'Bash' && g.hooks.some((h) => chainWord.test(String(h.command))));
    const hook = group.hooks.find((h) => chainWord.test(String(h.command)));
    hook.command = (readPhaseEntry(hook.command)?.today ?? hook.command).replaceAll(/--chain --entry-timeout-s=[0-9]+ "/g, '--chain "');
    edit(hook);
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    check(invoke('--check', fixture));
  }, { wired: true });
}

const declare = (value) => (hook) => { hook.command = hook.command.replaceAll('--chain "', `--chain --entry-timeout-s=${value} "`); };

test('R5-N: a declared ceiling that differs from its entry timeout is refused by --check', () => {
  withDeclaredBashChain((hook) => { declare('180')(hook); hook.timeout = 60; }, (result) => {
    assert.notEqual(result.status, 0, result.stdout);
    assert.match(result.stderr, /--entry-timeout-s=180/);
    assert.match(result.stderr, /timeout 60/);
  });
});

test('R5-N control: a declared ceiling equal to its entry timeout is accepted', () => {
  withDeclaredBashChain((hook) => { declare('180')(hook); hook.timeout = 180; }, (result) => {
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /already wired; no change needed/);
  });
});

const DUP_TARGET = 'block-read-secrets.sh';
const duplicateInChain = (hook) => {
  const quoted = `"$CLAUDE_PROJECT_DIR/scripts/hooks/${DUP_TARGET}"`;
  hook.command = hook.command.replaceAll(quoted, `${quoted} ${quoted}`);
};

test('duplicate-entry: a hook listed twice in one --chain command is refused by --check, naming the hook', () => {
  withDeclaredBashChain(duplicateInChain, (result) => {
    assert.notEqual(result.status, 0, result.stdout);
    assert.match(result.stderr, /block-read-secrets\.sh twice in one chain/);
  });
});

test('duplicate-entry control:the unmodified chain, and a script in two different chains, pass --check', () => {
  withDeclaredBashChain(() => {}, (result) => {
    assert.equal(result.status, 0, result.stderr);
  });
  assert.ok(EXPECTED_SCRIPT_ORDER.filter((s) => s === 'block-read-secrets.sh').length >= 2);
  assert.doesNotThrow(() => assertNoRepeatedRun());
});

test('duplicate-entry: the inventory refuses an adjacent run of two or more hooks listed twice', () => {
  assert.doesNotThrow(() => assertNoRepeatedRun(['a.sh', 'b.sh', 'b.sh', 'c.sh']));
  assert.throws(() => assertNoRepeatedRun(['x.sh', 'a.sh', 'b.sh', 'a.sh', 'b.sh']), /repeats a\.sh b\.sh/);
  assert.doesNotThrow(() => assertNoRepeatedRun(['a.sh', 'b.sh', 'a.sh', 'c.sh', 'a.sh']));
});

test('duplicate-entry: assertNoDuplicateInChain accepts one script per chain, refuses a repeat', () => {
  const entry = (scripts) => ({ path: 'hooks.PreToolUse[0].hooks[0]', classified: { scripts } });
  assert.doesNotThrow(() => assertNoDuplicateInChain([entry(['a.sh', 'b.sh']), entry(['a.sh'])]));
  assert.throws(() => assertNoDuplicateInChain([entry(['a.sh', 'b.sh', 'a.sh'])]), /a\.sh twice in one chain/);
});

test('R5-N: a ceiling outside the one grammar is refused by --check', () => {
  withDeclaredBashChain((hook) => { declare('0180')(hook); hook.timeout = 180; }, (result) => {
    assert.notEqual(result.status, 0, result.stdout);
    assert.match(result.stderr, /entry-timeout-s/);
  });
  withDeclaredBashChain((hook) => {
    hook.command = hook.command.replace(/(--chain "[^"]+") /g, '$1 --entry-timeout-s=180 ');
    hook.timeout = 180;
  }, (result) => {
    assert.notEqual(result.status, 0, result.stdout);
    assert.match(result.stderr, /entry-timeout-s/);
  });
});

function entryStarts(command, env) {
  const dir = makeTmpDir('entry-starts-');
  try {
    mkdirSync(join(dir, 'scripts', 'lib'), { recursive: true });
    writeFileSync(join(dir, 'scripts', 'lib', 'run-node.sh'), 'printf "%s\\n" "$*" >> "$CLAUDE_PROJECT_DIR/started"\n');
    const run = spawnSync('sh', ['-c', command], { encoding: 'utf8', input: '{}', env: { PATH: process.env.PATH, HOME: dir, CLAUDE_PROJECT_DIR: dir, ...env } });
    assert.equal(run.status, 0, run.stderr);
    return existsSync(join(dir, 'started')) ? readFileSync(join(dir, 'started'), 'utf8') : '';
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const postEntry = (settings, script) => settings.hooks.PostToolUse.flatMap((g) => g.hooks).find((h) => h.command.includes(`/${script}`));

test('the bus check after a tool call starts nothing without a bus name, and starts with one', () => {
  const { command } = postEntry(JSON.parse(readFileSync(SETTINGS, 'utf8')), 'bus-deliver-hook.sh');
  assert.equal(entryStarts(command, {}), '');
  assert.equal(entryStarts(command, { HIMMEL_BUS_NAME: '' }), '');
  assert.match(entryStarts(command, { HIMMEL_BUS_NAME: 'peer' }), /bus-deliver-hook\.sh/);
  const script = spawnSync(resolveBash(), [join(HERE, 'bus-deliver-hook.sh')], { encoding: 'utf8', input: '{}', env: { PATH: process.env.PATH, HOME: SANDBOX_HOME } });
  assert.deepEqual([script.status, script.stdout, script.stderr], [0, '', '']);
});

test('the entry test is read only on the check it belongs to, the same by the wirer and the table maker', () => {
  assert.deepEqual(Object.keys(ENTRY_GATES), Object.keys(PHASE_GATES).map((n) => `${n}.sh`));
  assert.deepEqual(Object.values(ENTRY_GATES), Object.values(PHASE_GATES));
  const settings = JSON.parse(readFileSync(SETTINGS, 'utf8'));
  const other = postEntry(settings, 'detect-token-in-output.sh');
  other.command = `${ENTRY_GATES['bus-deliver-hook.sh']}${other.command}`;
  const dir = makeTmpDir('wire-hook-bash-gate-');
  try {
    const path = join(dir, 'settings.json');
    writeFileSync(path, JSON.stringify(settings, null, 2));
    const run = spawnSync('node', [WIRER, '--check', path], { encoding: 'utf8' });
    assert.notEqual(run.status, 0, run.stdout);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
