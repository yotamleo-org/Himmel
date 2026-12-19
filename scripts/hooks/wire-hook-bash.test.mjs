import { test as baseTest } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import { readExpandedSettings, assertNoDuplicateInChain, assertNoRepeatedRun, assertOnlyHookCommandsChanged, assertPermissionsUnchanged, EXPECTED_SCRIPT_ORDER } from './wire-hook-bash.mjs';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';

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

function unwire(text) {
  const settings = JSON.parse(text);
  for (const groups of Object.values(settings.hooks)) {
    for (const group of groups) {
      group.hooks = group.hooks.flatMap((hook) => {
        const command = String(hook.command || '');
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
    const source = readExpandedSettings(SETTINGS);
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

test('backend routing dispatches both Jira connector prefixes, not unrelated MCP tools', () => {
  const settings = JSON.parse(readExpandedSettings(SETTINGS));
  const backendGroups = settings.hooks.PreToolUse.filter((group) =>
    group.hooks.some((hook) => hook.command.includes('/block-backend-tier.sh'))
  );
  for (const name of [
    'mcp__plugin_atlassian_atlassian__createJiraIssue',
    'mcp__claude_ai_Atlassian_MCP__createJiraIssue',
    'mcp__claude_ai_Atlassian_MCP__lookupJiraAccountId',
  ]) {
    assert.equal(backendGroups.filter((group) => new RegExp(group.matcher).test(name)).length, 1, name);
  }
  assert.equal(backendGroups.filter((group) => new RegExp(group.matcher).test('mcp__qmd__query')).length, 0);
});

test('rewrites the known hook inventory through the Bash resolver', () => {
  withFixture((fixture) => {
    const before = JSON.parse(readFileSync(fixture, 'utf8'));
    const result = invoke(fixture);
    const after = JSON.parse(readFileSync(fixture, 'utf8'));

    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, REWROTE_RE);

    const all = commands(after);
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

test('no hook command in the live settings.json invokes bash by bare name', () => {
  const live = JSON.parse(readExpandedSettings(SETTINGS));
  const bare = commands(live).filter((command) => /(^|\s)bash(\s|$)/.test(command));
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
  const live = JSON.parse(readExpandedSettings(SETTINGS));
  for (const token of LEGACY_LAUNCHER_TOKENS) {
    const stale = commands(live).filter((c) => c.startsWith(`${legacyLauncher(token)} `));
    assert.deepEqual(stale, [], `every run-node.sh launch must use \`command -p sh\`, not \`${token}\` (ACME-2758)`);
  }
});

test('the retired retrieval nudge is gone from the inventory, settings.json and disk', () => {
  assert.ok(!EXPECTED_SCRIPT_ORDER.includes('retrieval-nudge.sh'));
  assert.ok(!readExpandedSettings(SETTINGS).includes('retrieval-nudge'));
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
    assert.match(result.stderr, /script inventory mismatch: expected guard-identical-denied-retry\.sh, found guard-merge-compound\.sh/);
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
    assert.match(result.stderr, /script inventory mismatch: expected auto-arm-on-subagent-cap\.sh, found record-subagent-state\.sh/);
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
    assert.match(post.hooks[post.idx - 1].command, /claudex-inbox-hook\.sh/);
    assert.equal(post.hooks[post.idx].timeout, 30);
    const start = find('SessionStart', 'bus-deliver-sessionstart.sh');
    assert.ok(start, 'bus-deliver-sessionstart.sh installed under SessionStart');
    assert.match(start.hooks[start.idx - 1].command, /claudex-inbox-sessionstart\.sh/);
    assert.ok(!find('SessionStart', 'bus-deliver-hook.sh'), 'the PostToolUse script is not installed under SessionStart');

    const again = invoke(fixture);
    assert.equal(again.status, 0, again.stderr);
    assert.match(again.stdout, /already wired; no change made/);
  });
});

test('installs the Read lifecycle hooks into their own Read groups, wired and idempotent', () => {
  withFixture((fixture) => {
    const strip = JSON.parse(readFileSync(fixture, 'utf8'));
    for (const event of ['PostToolUse', 'PostToolUseFailure']) {
      strip.hooks[event] = strip.hooks[event]
        .map((group) => ({ ...group, hooks: group.hooks.filter((h) => !/(record-read-clamp|read-clamp-failure)\.sh/.test(h.command ?? '')) }))
        .filter((group) => group.hooks.length > 0);
    }
    writeFileSync(fixture, `${JSON.stringify(strip, null, 2)}\n`);

    const result = invoke(fixture);
    assert.equal(result.status, 0, result.stderr);
    const after = JSON.parse(readFileSync(fixture, 'utf8'));
    const groupOf = (event, name) => after.hooks[event].findIndex((g) => g.hooks.some((h) => (h.command ?? '').includes(name)));
    const post = groupOf('PostToolUse', 'record-read-clamp.sh');
    assert.notEqual(post, -1, 'record-read-clamp.sh installed under PostToolUse');
    assert.equal(after.hooks.PostToolUse[post].matcher, 'Read', 'the recorder fires on Read only');
    assert.equal(after.hooks.PostToolUse[post].hooks.length, 1, 'the recorder has a group of its own');
    assert.equal(post - 1, groupOf('PostToolUse', 'check-hook-file-parse.sh'), 'right after the check-hook-file-parse group');
    const failure = groupOf('PostToolUseFailure', 'read-clamp-failure.sh');
    assert.notEqual(failure, -1, 'read-clamp-failure.sh installed under PostToolUseFailure');
    assert.equal(after.hooks.PostToolUseFailure[failure].matcher, 'Read');
    assert.equal(failure - 1, groupOf('PostToolUseFailure', 'detect-token-in-output.sh'), 'right after the detect-token group');
    for (const [event, idx] of [['PostToolUse', post], ['PostToolUseFailure', failure]]) {
      assert.ok(after.hooks[event][idx].hooks[0].command.startsWith(`${WIRED_LAUNCHER} `), `${event} entry is routed through the launcher`);
    }
    const everywhere = commands(after).filter((c) => /(record-read-clamp|read-clamp-failure)\.sh/.test(c ?? ''));
    assert.equal(everywhere.length, 2, 'each lifecycle hook is installed exactly once');
    const ledger = (s) => JSON.stringify(s.hooks.PostToolUseFailure.filter((g) => g.hooks.some((h) => /shadow-ledger/.test(h.command ?? ''))));
    assert.equal(ledger(after), ledger(strip), 'the foreign shadow-ledger PostToolUseFailure entry is untouched');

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
  const live = JSON.parse(unwire(readExpandedSettings(SETTINGS)));
  const eventKeys = Object.keys(live.hooks);
  assert.ok(eventKeys.includes('Stop') && eventKeys.includes('Notification'),
    'live file carries foreign event keys');
  assert.ok(
    live.hooks.PreToolUse.some((g) => g.hooks.some((h) => h.command.includes('/scripts/trust/shadow-ledger.mjs'))),
    'an owned event carries a foreign (trust-ledger) entry',
  );

  withFixture((fixture) => {
    const result = invoke('--check', fixture);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, WOULD_REWRITE_RE);
  });
});

const WRITE_HOLD = 'check-write-hold.sh';
const chainMembers = (command) => [...command.matchAll(/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)/g)].map((m) => m[1]);

test('check-write-hold.sh is wired only for the write tools, last in its chain', () => {
  const groups = JSON.parse(readExpandedSettings(SETTINGS)).hooks.PreToolUse
    .filter((g) => g.hooks.some((h) => String(h.command).includes(WRITE_HOLD)));
  assert.equal(groups.length, 1);
  assert.equal(groups[0].matcher, 'Edit|Write|MultiEdit|NotebookEdit');
  const command = groups[0].hooks.find((h) => h.command.includes(WRITE_HOLD)).command;
  const [first, second] = command.split('; else ').map(chainMembers);
  assert.equal(first.at(-1), WRITE_HOLD);
  assert.equal(second.at(-1), WRITE_HOLD);
  assert.equal(first.filter((s) => s === WRITE_HOLD).length, 1);
});

test('a chain that moves check-write-hold.sh off the last place is refused', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const group = settings.hooks.PreToolUse.find((g) => g.hooks.some((h) => String(h.command).includes(WRITE_HOLD)));
    const at = group.hooks.findIndex((h) => h.command.includes(WRITE_HOLD));
    [group.hooks[at - 1], group.hooks[at]] = [group.hooks[at], group.hooks[at - 1]];
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const result = invoke('--check', fixture);
    assert.notEqual(result.status, 0, 'the swapped order must be refused');
  });
});

const UNEXPANDED = 'block-unexpanded-file-path.sh';
const FILE_CHAINS = ['Edit|Write|MultiEdit|NotebookEdit', 'Read|Grep'];

test('block-unexpanded-file-path.sh is the first member of both file-tool chains, in both halves, exactly once', () => {
  const groups = JSON.parse(readExpandedSettings(SETTINGS)).hooks.PreToolUse
    .filter((g) => g.hooks.some((h) => String(h.command).includes(UNEXPANDED)));
  assert.deepEqual(groups.map((g) => g.matcher).sort(), [...FILE_CHAINS].sort());
  for (const g of groups) {
    const commands = g.hooks.filter((h) => String(h.command).includes(UNEXPANDED));
    assert.equal(commands.length, 1, `${g.matcher}: one command names the guard`);
    const halves = commands[0].command.split('; else ').map(chainMembers);
    assert.equal(halves.length, 2, `${g.matcher}: the command has an if and an else half`);
    for (const half of halves) {
      assert.equal(half[0], UNEXPANDED, `${g.matcher}: the guard runs first`);
      assert.equal(half.filter((s) => s === UNEXPANDED).length, 1, `${g.matcher}: the guard appears once per half`);
    }
  }
});

test('a chain that moves block-unexpanded-file-path.sh to second place is refused', () => {
  withFixture((fixture) => {
    const settings = JSON.parse(readFileSync(fixture, 'utf8'));
    const group = settings.hooks.PreToolUse.find((g) => g.matcher === FILE_CHAINS[0]);
    const hook = group.hooks.find((h) => String(h.command).includes(UNEXPANDED));
    const second = chainMembers(hook.command.split('; else ')[0])[1];
    assert.ok(second, 'the chain has a member after the guard');
    hook.command = hook.command
      .replaceAll(`scripts/hooks/${UNEXPANDED}`, '@@FIRST@@')
      .replaceAll(`scripts/hooks/${second}`, `scripts/hooks/${UNEXPANDED}`)
      .replaceAll('@@FIRST@@', `scripts/hooks/${second}`);
    writeFileSync(fixture, `${JSON.stringify(settings, null, 2)}\n`);
    const result = invoke('--check', fixture);
    assert.notEqual(result.status, 0, 'the guard in second place must be refused');
    assert.match(result.stderr, /script inventory mismatch: expected block-unexpanded-file-path\.sh, found /);
  }, { wired: true });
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
      c.startsWith(WIRED_LAUNCHER));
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
    hook.command = hook.command.replaceAll(/--chain --entry-timeout-s=[0-9]+ "/g, '--chain "');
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

const DUP_TARGET = 'block-git-stash.sh';
const duplicateInChain = (hook) => {
  const quoted = `"$CLAUDE_PROJECT_DIR/scripts/hooks/${DUP_TARGET}"`;
  hook.command = hook.command.replaceAll(quoted, `${quoted} ${quoted}`);
};

test('duplicate-entry: a hook listed twice in one --chain command is refused by --check, naming the hook', () => {
  withDeclaredBashChain(duplicateInChain, (result) => {
    assert.notEqual(result.status, 0, result.stdout);
    assert.match(result.stderr, /block-git-stash\.sh twice in one chain/);
  });
});

test('duplicate-entry control:the unmodified chain, and a script in two different chains, pass --check', () => {
  withDeclaredBashChain(() => {}, (result) => {
    assert.equal(result.status, 0, result.stderr);
  });
  assert.ok(EXPECTED_SCRIPT_ORDER.filter((s) => s === 'record-subagent-state.sh').length >= 2);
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

test('direct and launcher settings expose the same commands to project readers', async () => {
  const { launcherFixture } = await import('./fixtures/chain-settings.mjs');
  const { labelFor } = await import('./bench-hook-stack.mjs');
  const { runUnwire } = await import('../himmelctl/lib/install-engine.js');
  const { wiringRows } = await import('../himmelctl/lib/wiring-rows.js');
  const project = makeTmpDir('chain-readers-');
  const file = join(project, '.claude', 'settings.json');
  const bash = createRequire(import.meta.url)('./run-hook-with-bash.js').resolveBash();
  const plugin = join(HERE, '../../marketplace/plugins/himmel-guard');
  const guard = JSON.parse(readFileSync(join(plugin, 'hooks/hooks.json'), 'utf8')).hooks.PreToolUse[0].hooks[0].command;
  const env = { ...process.env, CLAUDE_DIR: join(SANDBOX_HOME, '.claude'), CLAUDE_PROJECT_DIR: project, CLAUDE_PLUGIN_ROOT: plugin };
  const direct = readExpandedSettings(SETTINGS);
  const run = (bin, ...args) => {
    const r = spawnSync(bin, args, { env, encoding: 'utf8', input: '{"tool_name":"Bash","tool_input":{"command":"rm -rf /"}}' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout;
  };
  try {
    mkdirSync(dirname(file), { recursive: true });
    const hookDir = join(project, 'scripts/hooks');
    mkdirSync(hookDir, { recursive: true });
    writeFileSync(join(hookDir, 'block-read-secrets.sh'), 'exit 0\n');
    writeFileSync(file, direct);
    run(bash, join(HERE, '../testing/check-unwired-hooks.sh'), project);
    const launcher = launcherFixture(project, direct);
    writeFileSync(file, launcher);
    run(bash, join(HERE, '../testing/check-unwired-hooks.sh'), project);
    mkdirSync(join(SANDBOX_HOME, '.claude'), { recursive: true });
    writeFileSync(join(SANDBOX_HOME, '.claude/settings.json'), JSON.stringify({
      hooks: { PreToolUse: [{ matcher: 'Bash', hooks: [{ command: 'bash /x/scripts/hooks/auto-approve-safe-bash.sh' }] }] },
    }));
    assert.notEqual(launcher, direct);
    const inventory = () => wiringRows({ root: project }).map((r) => r.id).filter((id) => id.startsWith('claude-hook:PreToolUse:'));
    let expected;
    for (const input of [direct, launcher]) {
      writeFileSync(file, input);
      assert.equal(run(process.execPath, WIRER, '--expand', file), direct);
      assert.match(run(process.execPath, WIRER, '--check', file), /already wired/);
      run(process.execPath, join(HERE, '../lib/launch-guard-p.mjs'), join(HERE, '../..'), file);
      run(process.execPath, join(HERE, 'guardrail-skip-in-himmel.js'), join(project, 'block-read-secrets.sh'));
      run(bash, '-c', guard);
      run(bash, join(plugin, 'hooks/translate-tool-call.sh'), '--himmel-skip', join(project, 'block-read-secrets.sh'));
      const residue = runUnwire({ repoRoot: join(HERE, '../..'), projectPath: project, refs: [], worktrees: [] }, { list: true });
      assert.ok(residue.some((r) => r.key === 'auto-approve-safe-bash' && !r.station));
      assert.match(run(bash, join(HERE, '../install/scan-duplicates.sh'), project), /auto-approve-safe-bash.sh on PreToolUse is wired 2 times/);
      assert.match(run(bash, join(HERE, '../himmel-doctor.sh'), '--root', project, '--only', 'C81', '--no-color'), /auto-approve-safe-bash.sh on PreToolUse \(user\+project\)/);
      const scripts = inventory();
      assert.ok(scripts.includes('claude-hook:PreToolUse:block-read-secrets.sh'));
      const rules = run(bash, join(HERE, '../lint/list-enforced-rules.sh'), '--settings', file);
      assert.match(rules, /guard-judge-write-scope/);
      expected ??= { scripts, rules, residue };
      assert.deepEqual({ scripts, rules, residue }, expected);
      assert.equal(readFileSync(file, 'utf8'), input);
    }
    const bashCommand = JSON.parse(direct).hooks.PreToolUse.find((g) => g.matcher === 'Bash').hooks.find((h) => h.command.includes(' --chain ')).command;
    const bashMembers = chainMembers(bashCommand.split('; else node ')[0]);
    for (const input of [direct, launcher]) {
      const fixture = JSON.parse(input);
      const bashGroup = fixture.hooks.PreToolUse.find((g) => g.matcher === 'Bash');
      writeFileSync(file, JSON.stringify({ hooks: { PreToolUse: [bashGroup] } }));
      writeFileSync(join(hookDir, 'run-hook-with-bash.js'), 'process.exit(0);');
      for (const script of EXPECTED_SCRIPT_ORDER) writeFileSync(join(hookDir, script), 'exit 0\n');
      const report = run(process.execPath, join(HERE, 'bench-hook-stack.mjs'), '--runs', '1', '--settings', file);
      assert.ok(report.includes(labelFor(bashCommand)), report);
      const probe = run(process.execPath, join(HERE, '../guardrails/hook-probe.mjs'), '--tool', 'Bash', '--command', 'echo ok', '--settings', file, '--json');
      assert.deepEqual(JSON.parse(probe).hooks.map((h) => h.hook), bashMembers);
    }
    writeFileSync(file, launcher);
    const path = join(project, 'scripts/hooks/chain-pre-bash.sh');
    const original = readFileSync(path, 'utf8');
    for (const bad of [original + 'exit 0\n', original.replace('guard-merge-compound.sh', 'unowned.sh'), original.replace(/--entry-timeout-s=\d+/, '--entry-timeout-s=61')]) {
      writeFileSync(path, bad);
      assert.equal(invoke('--check', file).status, 1);
    }
    writeFileSync(path, original);
    writeFileSync(file, launcher.replace('chain-pre-bash.sh', 'chain-pre-edit.sh'));
    assert.equal(invoke('--expand', file).status, 1);
    writeFileSync(file, launcher);
    rmSync(path);
    assert.equal(invoke('--expand', file).status, 1);
  } finally {
    rmSync(project, { recursive: true, force: true });
  }
});
