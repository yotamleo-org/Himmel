import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import { classifyCommand } from './wire-hook-bash.mjs';
import { chainMembers, enumerateHooks, matcherMatches } from './bench-hook-stack.mjs';

const require = createRequire(import.meta.url);
const {
  DEFAULT_CHAIN_BUDGET_MS,
  DEFAULT_ENTRY_TIMEOUT_MS,
  MIN_MEMBER_TIMEOUT_MS,
  MUST_RUN_CHAIN_MEMBERS,
  claudeLane,
  memberTimeoutMs,
  isRecoverableEpipe,
  isUsable,
  mergeHookOutputs,
  resolveBash,
  gitBlobSha1,
  verifyProjectHookIntegrity,
} = require('./run-hook-with-bash.js');
const HERE = dirname(fileURLToPath(import.meta.url));
const LAUNCHER = join(HERE, 'run-hook-with-bash.js');
process.env.HIMMEL_AGENT_FAULTS_FILE = join(makeTmpDir('hook-bash-faults-'), 'agent-faults.jsonl');

const norm = (value) => String(value).replace(/\\/g, '/');

test('member window grows with payload size, is capped, and a pin disables scaling', () => {
  const saved = process.env.RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS;
  delete process.env.RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS;
  try {
    assert.equal(memberTimeoutMs(0), 15_000, 'a small payload keeps the base window');
    assert.equal(memberTimeoutMs(4096), 15_000, 'the free allowance is unchanged');
    assert.ok(memberTimeoutMs(15 * 1024) > 15_000, 'a 15 KB payload gets more than the base window');
    assert.equal(memberTimeoutMs(15 * 1024), 15_000 + 11_000);
    assert.equal(memberTimeoutMs(10 * 1024 * 1024), 45_000, 'the extra is capped');
    process.env.RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS = '2000';
    assert.equal(memberTimeoutMs(15 * 1024), 2000, 'an explicit pin wins over scaling');
  } finally {
    if (saved === undefined) delete process.env.RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS;
    else process.env.RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS = saved;
  }
});

test('every way to start a hook sets LC_ALL=C on a Mac and leaves an unset LC_ALL alone elsewhere', () => {
  const dir = makeTmpDir('hook-bash-language-');
  const hook = join(dir, 'hook.sh');
  const seen = join(dir, 'seen');
  try {
    writeFileSync(hook, '#!/usr/bin/env bash\ncat >/dev/null\nprintf \'%s\' "${LC_ALL-unset}" > "$SEEN"\n');
    chmodSync(hook, 0o755);
    for (const [platform, want] of [['darwin', 'C'], ['linux', 'unset']]) {
      const as = join(dir, `${platform}.cjs`);
      writeFileSync(as, `Object.defineProperty(process, 'platform', { value: '${platform}' });\n`);
      const env = { ...process.env, SEEN: seen };
      delete env.LC_ALL;
      for (const form of [[], ['--chain'], ['--chain', '--lifecycle'], ['--chain', '--entry-timeout-s=120', '--each']]) {
        rmSync(seen, { force: true });
        const result = spawnSync(process.execPath, ['--require', as, LAUNCHER, ...form, hook], { encoding: 'utf8', input: '{}', env });
        assert.equal(result.status, 0, result.stderr);
        assert.equal(readFileSync(seen, 'utf8'), want, `${platform} ${form.join(' ')}`);
      }
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolver refuses missing files and directories', () => {
  const dir = makeTmpDir('hook-bash-missing-');
  try {
    assert.equal(isUsable(join(dir, 'missing')), false);
    assert.equal(isUsable(dir), false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolver requires executable permission, not nonempty content', () => {
  const dir = makeTmpDir('hook-bash-executable-');
  const bash = join(dir, 'bash');
  try {
    writeFileSync(bash, '', { mode: 0o600 });
    assert.equal(isUsable(bash), false);
    chmodSync(bash, 0o700);
    assert.equal(isUsable(bash), true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('resolver falls back to a system Bash when PATH has no usable candidate', () => {
  const resolved = resolveBash({
    env: { PATH: '/missing/bin' },
    isUsable: (candidate) => norm(candidate) === '/bin/bash',
  });
  assert.equal(resolved, '/bin/bash');
});

test('resolver fails closed when no candidate is usable', () => {
  const resolved = resolveBash({
    env: { PATH: '/missing/bin' },
    isUsable: () => false,
  });
  assert.equal(resolved, null);
});

test('non-Windows resolver preserves PATH order before system fallbacks', () => {
  const resolved = resolveBash({
    platform: 'darwin',
    env: { PATH: '/opt/homebrew/bin:/usr/local/bin' },
    isUsable: (candidate) => candidate === '/opt/homebrew/bin/bash' || candidate === '/bin/bash',
  });
  assert.equal(resolved, '/opt/homebrew/bin/bash');
});

test('a Bash inside the project folder ranks after every other candidate', () => {
  const env = { PATH: 'bin:/w/proj/bin:/opt/tools', CLAUDE_PROJECT_DIR: '/w/proj', HOME: '/h/me' };
  const pick = (usable) => resolveBash({ platform: 'linux', env, isUsable: (candidate) => usable.includes(candidate) });
  assert.equal(pick(['bin/bash', '/w/proj/bin/bash', '/opt/tools/bash']), '/opt/tools/bash');
  assert.equal(pick(['/w/proj/bin/bash', '/bin/bash']), '/bin/bash');
  assert.equal(pick(['/w/proj/bin/bash']), '/w/proj/bin/bash');
  const home = resolveBash({
    platform: 'linux',
    env: { PATH: '/h/me/bin', CLAUDE_PROJECT_DIR: '/h', HOME: '/h/me' },
    isUsable: (candidate) => candidate === '/h/me/bin/bash' || candidate === '/bin/bash',
  });
  assert.equal(home, '/h/me/bin/bash');
});

test('current platform resolves a concrete Bash executable', () => {
  const resolved = resolveBash();
  assert.ok(resolved);
  assert.equal(isAbsolute(resolved), true);
});

test('launcher executes a hook through the resolved Bash and forwards extra args', () => {
  const dir = makeTmpDir('hook-bash-launcher-');
  const hook = join(dir, 'hook.sh');
  try {
    writeFileSync(hook, '#!/usr/bin/env bash\nprintf \'HOOK_FIRED:%s\\n\' "$BASH_VERSION"\nprintf \'ARGS:%s|%s\\n\' "$1" "$2"\n');
    chmodSync(hook, 0o755);
    const result = spawnSync(process.execPath, [LAUNCHER, hook, 'alpha', 'two words'], { encoding: 'utf8' });
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /^HOOK_FIRED:\d+\./);
    assert.match(result.stdout, /ARGS:alpha\|two words/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the hook child collates by bytes: LC_COLLATE=C, and LC_ALL replaced when set or on a Mac', () => {
  const dir = makeTmpDir('hook-bash-collation-');
  const hook = join(dir, 'hook.sh');
  try {
    writeFileSync(hook, '#!/usr/bin/env bash\ncat >/dev/null\nprintf \'COLLATE=%s ALL=%s\\n\' "${LC_COLLATE-unset}" "${LC_ALL-unset}" >&2\n');
    chmodSync(hook, 0o755);
    const run = (args, extraEnv, unsetAll) => {
      const env = { ...process.env, ...extraEnv };
      if (unsetAll) delete env.LC_ALL;
      return spawnSync(process.execPath, [LAUNCHER, ...args], { encoding: 'utf8', input: '{}', env });
    };
    const withAll = run([hook], { LC_ALL: 'en_US.UTF-8', LC_COLLATE: 'en_US.UTF-8' }, false);
    assert.match(withAll.stderr, /COLLATE=C ALL=C\n/);
    const withoutAll = run([hook], { LC_COLLATE: 'en_US.UTF-8' }, true);
    assert.match(withoutAll.stderr, process.platform === 'darwin' ? /COLLATE=C ALL=C\n/ : /COLLATE=C ALL=unset\n/);
    const chained = run(['--chain', hook], { LC_ALL: 'en_US.UTF-8' }, false);
    assert.match(chained.stderr, /COLLATE=C ALL=C\n/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a check never starts with a remembered glob list from outside the call', () => {
  const dir = makeTmpDir('hook-bash-memo-');
  const hook = join(dir, 'hook.sh');
  try {
    writeFileSync(hook, '#!/usr/bin/env bash\ncat >/dev/null\nprintf \'MEMO=%s\\n\' "${RS_GLOB_MEMO-unset}" >&2\n');
    chmodSync(hook, 0o755);
    for (const args of [[hook], ['--chain', hook]]) {
      const run = spawnSync(process.execPath, [LAUNCHER, ...args], {
        encoding: 'utf8',
        input: '{}',
        env: { PATH: process.env.PATH, HOME: dir, RS_GLOB_MEMO: 'planted', GUARD_UNWRAP_DEPTH: '1' },
      });
      assert.match(run.stderr, /MEMO=unset\n/, args[0]);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('--optional exits zero before Bash resolution when the hook is absent', () => {
  const missing = join(tmpdir(), 'missing-optional-hook.sh');
  const result = spawnSync(process.execPath, [LAUNCHER, '--optional', missing], {
    encoding: 'utf8',
    env: {},
  });
  assert.equal(result.status, 0, result.stderr);
});

test('a missing guard fails closed in a dispatched worker', () => {
  const missing = join(tmpdir(), 'block-worker-write-fence.sh');
  const result = spawnSync(
    process.execPath,
    [LAUNCHER, '--optional', '--fail-closed-when', 'HIMMEL_WORKER=1', missing],
    { encoding: 'utf8', env: { HIMMEL_WORKER: '1' } }
  );
  assert.equal(result.status, 2);
  assert.equal(
    result.stderr,
    'block-worker-write-fence: hook script missing while HIMMEL_WORKER=1 (stale checkout?) - failing closed\n'
  );
});

test('a missing guard still passes in an interactive session without the worker marker', () => {
  const missing = join(tmpdir(), 'block-worker-write-fence.sh');
  const result = spawnSync(
    process.execPath,
    [LAUNCHER, '--optional', '--fail-closed-when', 'HIMMEL_WORKER=1', missing],
    { encoding: 'utf8', env: { ANTHROPIC_BASE_URL: 'https://api.z.ai/api/anthropic' } }
  );
  assert.equal(result.status, 0, result.stderr);
});

test('--fail-closed-when preserves the lesson-loop missing-hook refusal', () => {
  const missing = join(tmpdir(), 'block-lesson-enforcement-writes.sh');
  const result = spawnSync(
    process.execPath,
    [LAUNCHER, '--optional', '--fail-closed-when', 'HIMMEL_LESSON_LOOP=1', missing],
    { encoding: 'utf8', env: { HIMMEL_LESSON_LOOP: '1' } }
  );
  assert.equal(result.status, 2);
  assert.equal(
    result.stderr,
    'block-lesson-enforcement-writes: hook script missing while HIMMEL_LESSON_LOOP=1 (stale checkout?) - failing closed\n'
  );
});

const BASH_LINT_TREES = [
  'scripts/telegram',
  'scripts/himmelctl',
  'scripts/hooks',
  'scripts/lanes',
  'marketplace/plugins',
];
const BASH_LINT_EXT = /\.(?:[cm]?js|[cm]?ts)$/;
const SPAWN_BARE_BASH = /(?:spawn|exec)[A-Za-z]*\s*\(\s*\[?\s*["'`]bash(?:["'`]|\s)/;

test('no covered call site spawns a bare "bash" instead of the resolved one', () => {
  const repo = join(HERE, '..', '..');
  const offenders = [];
  for (const rel of BASH_LINT_TREES) {
    let entries = [];
    try {
      entries = readdirSync(join(repo, rel), { recursive: true, withFileTypes: true });
    } catch (_e) {
      continue;
    }
    for (const entry of entries) {
      if (!entry.isFile() || !BASH_LINT_EXT.test(entry.name)) continue;
      const full = join(entry.parentPath || entry.path, entry.name);
      const shown = norm(full);
      if (shown.includes('/node_modules/') || shown.includes('/dist/')) continue;
      if (SPAWN_BARE_BASH.test(readFileSync(full, 'utf8'))) offenders.push(shown.slice(norm(repo).length + 1));
    }
  }
  assert.deepEqual(
    offenders,
    [],
    `spawn the RESOLVED bash (resolveBash() / BASH_BIN / $GitBash), never a bare "bash": ${offenders.join(', ')}`
  );
});

const PAYLOAD = JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command: 'echo hi' } });

const MEMBERS = {
  'allow.sh': `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"safe"}}'`,
  'ask.sh': `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"confirm"}}'`,
  'context.sh': `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"ctx"},"systemMessage":"note"}'`,
  'updated-input.sh': `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"c2"},"updatedInput":{"command":"x"}}'`,
  'deny-exit2.sh': `printf 'DENY-STDOUT'; printf 'deny reason\\n' >&2; exit 2`,
  'deny-json.sh': `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"nope"}}'; printf 'why\\n' >&2`,
  'plain-stdout.sh': `printf 'just words'`,
  'exit1.sh': `printf 'broke\\n' >&2; exit 1`,
  'echo-stdin.sh': `printf 'SAW:'; cat`,
  'hang.sh': `sleep 3`,
  'hang2.sh': `sleep 3`,
  'block-read-secrets.sh': `sleep 3`,
  'block-edit-on-main.sh': `sleep 3`,
  'block-agy-salus-egress.sh': `sleep 3`,
  'block-jira-compound-write.sh': `printf 'boom\\n' >&2; exit 1`,
  'block-git-stash.sh': `kill -9 "$$"`,
  'deny-legacy.sh': `printf '{"decision":"block","reason":"legacy block"}'`,
  'deny-json-bom.sh': `printf '\\xef\\xbb\\xbf{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"behind a mark"}}'`,
  'deny-json-rc1.sh': `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"with code 1"}}'; exit 1`,
  'deny-json-late.sh': `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"said in time"}}'; sleep 30`,
  'echo-nothing.sh': 'exit 0',
  'flood.sh': `head -c 17000000 /dev/zero | tr '\\0' 'x'`,
  'adv1.sh': `printf 'ADV-ONE\\n'`,
  'adv2.sh': `printf 'ADV-TWO\\n'`,
  'adv3.sh': `printf 'ADV-THREE\\n'`,
};

function chainFixture() {
  const dir = makeTmpDir('hook-bash-chain-');
  for (const [name, body] of Object.entries(MEMBERS)) {
    writeFileSync(join(dir, name), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\n${body}\n`);
    chmodSync(join(dir, name), 0o755);
  }
  return dir;
}

const runChain = (dir, names, input = PAYLOAD) =>
  spawnSync(process.execPath, [LAUNCHER, '--chain', ...names.map((n) => (isAbsolute(n) ? n : join(dir, n)))], {
    encoding: 'utf8',
    input,
  });

const runLifecycle = (dir, names, input = PAYLOAD) =>
  spawnSync(
    process.execPath,
    [LAUNCHER, '--chain', '--lifecycle', ...names.map((n) => (isAbsolute(n) ? n : join(dir, n)))],
    { encoding: 'utf8', input },
  );

const ran = (dir, name) => existsSync(join(dir, `ran-${name}`));

function parsedDecision(result, message) {
  let parsed = null;
  try {
    parsed = JSON.parse(result.stdout);
  } catch (_e) {
    parsed = null;
  }
  assert.ok(parsed && parsed.hookSpecificOutput, message);
  return parsed;
}

function withChain(fn) {
  const dir = chainFixture();
  try {
    fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function retryFlaky(fn, expectedMessages, attempts = 8) {
  const messages = Array.isArray(expectedMessages) ? expectedMessages : [expectedMessages];
  for (let i = 1; i <= attempts; i++) {
    try {
      fn();
      return;
    } catch (err) {
      if (!(err instanceof assert.AssertionError) || !messages.some((m) => err.message.includes(m))) throw err;
      if (i === attempts) throw err;
    }
  }
}

test('chain runs members in order and every member sees the full stdin', () => {
  withChain((dir) => {
    const result = runChain(dir, ['echo-stdin.sh', 'plain-stdout.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, '');
    assert.equal(result.stderr, `SAW:${PAYLOAD}\njust words\n`);
  });
});

test('chain emits a lone JSON decision byte-for-byte verbatim', () => {
  withChain((dir) => {
    const result = runChain(dir, ['plain-stdout.sh', 'allow.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(
      result.stdout,
      '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"safe"}}',
    );
  });
});

test('chain merges two emitters: ask beats allow, reasons and context joined', () => {
  withChain((dir) => {
    const result = runChain(dir, ['allow.sh', 'ask.sh', 'context.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(JSON.parse(result.stdout), {
      hookSpecificOutput: {
        hookEventName: 'PreToolUse',
        permissionDecision: 'ask',
        permissionDecisionReason: 'safe | confirm',
        additionalContext: 'ctx',
      },
      systemMessage: 'note',
    });
  });
});

test('chain drops an unmergeable key with a warning instead of mis-merging it', () => {
  withChain((dir) => {
    const result = runChain(dir, ['allow.sh', 'updated-input.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(JSON.parse(result.stdout).updatedInput, undefined);
    assert.match(result.stderr, /dropping unmergeable key updatedInput from updated-input\.sh/);
  });
});

test('a hung chain member is killed and the chain continues past it', () => {
  retryFlaky(() => withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hang.sh'), join(dir, 'allow.sh')],
      { encoding: 'utf8', input: PAYLOAD, env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000' } },
    );
    assert.notEqual(result.status, 2);
    assert.match(result.stderr, /^run-hook-with-bash: SKIP hang\.sh \(budget=2000ms elapsed=\d+ms\) — guard did not evaluate this call\.$/m);
    assert.equal(ran(dir, 'allow.sh'), true, 'a hung member must not starve later guards');
    assert.equal(
      parsedDecision(result, 'a hung member must not starve later guards').hookSpecificOutput.permissionDecision,
      'allow',
    );
  }), 'a hung member must not starve later guards');
});

test('a member killed for its bound takes its whole process group with it', { skip: process.platform === 'win32' }, () => {
  withChain((dir) => {
    const pidFile = join(dir, 'grandchild.pid');
    writeFileSync(
      join(dir, 'orphan.sh'),
      `#!/usr/bin/env bash\nsleep 30 >/dev/null 2>&1 &\necho $! > "${pidFile}"\nsleep 30\n`,
    );
    chmodSync(join(dir, 'orphan.sh'), 0o755);
    let pid = null;
    try {
      const result = spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'orphan.sh')], {
        encoding: 'utf8',
        input: PAYLOAD,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '1000' },
      });
      assert.match(result.stderr, /SKIP orphan\.sh/);
      pid = Number(readFileSync(pidFile, 'utf8'));
      const alive = (p) => /^[^Z]/.test(spawnSync('ps', ['-o', 'stat=', '-p', String(p)], { encoding: 'utf8' }).stdout.trim());
      assert.equal(alive(process.pid), true, 'the liveness probe must see this test process alive');
      const until = Date.now() + 3000;
      while (alive(pid) && Date.now() < until) spawnSync('sleep', ['0.1']);
      assert.equal(alive(pid), false, 'the killed member left its child running');
    } finally {
      if (pid) try { process.kill(pid, 'SIGKILL'); } catch { }
    }
  });
});

const timeoutBin = ['timeout', 'gtimeout'].find((b) => spawnSync(b, ['--version']).status === 0);
test('a member killed for its bound takes a jq it runs under timeout --foreground with it', { skip: process.platform === 'win32' || !timeoutBin }, () => {
  withChain((dir) => {
    const pidFile = join(dir, 'model.pid');
    writeFileSync(
      join(dir, 'model.sh'),
      `#!/usr/bin/env bash\n${timeoutBin} --foreground -k 2 30 bash -c 'echo $$ > "$1"; exec sleep 30' _ "${pidFile}"\n`,
    );
    chmodSync(join(dir, 'model.sh'), 0o755);
    let pid = null;
    try {
      const result = spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'model.sh')], {
        encoding: 'utf8',
        input: PAYLOAD,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '1000' },
      });
      assert.match(result.stderr, /SKIP model\.sh/);
      pid = Number(readFileSync(pidFile, 'utf8'));
      const alive = (p) => /^[^Z]/.test(spawnSync('ps', ['-o', 'stat=', '-p', String(p)], { encoding: 'utf8' }).stdout.trim());
      assert.equal(alive(process.pid), true, 'the liveness probe must see this test process alive');
      const until = Date.now() + 3000;
      while (alive(pid) && Date.now() < until) spawnSync('sleep', ['0.1']);
      assert.equal(alive(pid), false, 'the killed member left its timed jq running');
    } finally {
      if (pid) try { process.kill(pid, 'SIGKILL'); } catch { }
    }
  });
});

test('a spent chain budget clamps later members instead of overrunning the entry', () => {
  retryFlaky(() => withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hang.sh'), join(dir, 'hang2.sh'), join(dir, 'allow.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: {
          ...process.env,
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '4000',
          RUN_HOOK_CHAIN_BUDGET_MS: '1200',
        },
      },
    );
    assert.match(
      result.stderr,
      /run-hook-with-bash: SKIP hang\.sh \(budget=(119[0-9]|1200)ms/,
      'first member clamp fell outside the expected budget window',
    );
    assert.match(result.stderr, /run-hook-with-bash: SKIP hang2\.sh \(budget=500ms/);
    assert.equal(ran(dir, 'allow.sh'), true, 'a spent budget must not starve the tail to 0ms');
    assert.equal(
      parsedDecision(result, 'a spent budget must not starve the tail to 0ms').hookSpecificOutput.permissionDecision,
      'allow',
    );
  }), ['a spent budget must not starve the tail to 0ms', 'first member clamp fell outside the expected budget window']);
});

test('a member that overflows the output buffer is skipped, not turned into a deny', () => {
  withChain((dir) => {
    const result = runChain(dir, ['flood.sh', 'allow.sh']);
    assert.notEqual(result.status, 2, 'buffer overflow must not deny the tool call');
    assert.match(result.stderr, /run-hook-with-bash: SKIP flood\.sh \(budget=\d+ms elapsed=\d+ms\) — guard did not evaluate this call\./);
    assert.equal(ran(dir, 'allow.sh'), true, 'the chain must continue past an overflowing member');
    assert.equal(JSON.parse(result.stdout).hookSpecificOutput.permissionDecision, 'allow');
  });
});

const EPIPE_PAYLOAD = JSON.stringify({
  hook_event_name: 'PreToolUse',
  tool_name: 'Bash',
  tool_input: { command: 'a'.repeat(300 * 1024) },
});

function epipeFixture(name, body) {
  const dir = makeTmpDir('hook-bash-epipe-');
  const script = join(dir, name);
  writeFileSync(script, `#!/usr/bin/env bash\n${body}\n`);
  chmodSync(script, 0o755);
  return script;
}

test('a chain member that exits without reading stdin still ALLOWS on an EPIPE write', () => {
  const script = epipeFixture('exit-without-reading-allow.sh', 'exec 0<&-\nexit 0');
  const result = runChain(dirname(script), [script], EPIPE_PAYLOAD);
  assert.equal(result.status, 0, result.stderr);
  assert.doesNotMatch(result.stderr, /failed to start/);
});

test('a chain member that exits without reading stdin still DENIES on an EPIPE write', () => {
  const script = epipeFixture('exit-without-reading-deny.sh', "exec 0<&-\necho '⛔ fixture deny' >&2\nexit 2");
  const result = runChain(dirname(script), [script], EPIPE_PAYLOAD);
  assert.equal(result.status, 2);
  assert.match(result.stderr, /⛔ fixture deny/);
  assert.doesNotMatch(result.stderr, /failed to start/);
});

test('a lone (non-chain) hook that exits without reading stdin still ALLOWS on an EPIPE write', () => {
  const script = epipeFixture('exit-without-reading-allow.sh', 'exec 0<&-\nexit 0');
  const result = spawnSync(process.execPath, [LAUNCHER, script], { encoding: 'utf8', input: EPIPE_PAYLOAD });
  assert.equal(result.status, 0, result.stderr);
  assert.doesNotMatch(result.stderr, /failed to start/);
});

test('isRecoverableEpipe only accepts EPIPE paired with a numeric status or a terminating signal', () => {
  assert.equal(isRecoverableEpipe({ error: { code: 'EPIPE' }, status: null }), false);
  assert.equal(isRecoverableEpipe({ error: { code: 'EPIPE' }, status: null, signal: null }), false);
  assert.equal(isRecoverableEpipe({ error: { code: 'ENOENT' }, status: 0 }), false);
  assert.equal(isRecoverableEpipe({ error: { code: 'ENOENT' }, status: null, signal: 'SIGKILL' }), false);
  assert.equal(isRecoverableEpipe({ error: { code: 'EPIPE' }, status: 2 }), true);
  assert.equal(isRecoverableEpipe({ error: { code: 'EPIPE' }, status: null, signal: 'SIGKILL' }), true);
});

test('MUST_RUN_CHAIN_MEMBERS covers exactly the deny-capable security guards', () => {
  assert.deepEqual(
    [...MUST_RUN_CHAIN_MEMBERS].sort(),
    [
      'block-agy-salus-egress.sh',
      'block-bank-lift-writes.sh',
      'block-bare-qmd-query.sh',
      'block-chokepoint-env-prefix.sh',
      'block-destructive-commands.sh',
      'block-edit-live-settings.sh',
      'block-docker-privesc.sh',
      'block-infra-destroy.sh',
      'block-graphify-egress.sh',
      'block-agent-native-egress.sh',
      'peer-taint-gate.sh',
      'block-edit-on-main.sh',
      'block-git-stash.sh',
      'block-himmel-config-writes.sh',
      'block-jira-compound-write.sh',
      'block-read-secrets.sh',
      'block-rogue-claude-schedule.sh',
      'block-subagent-release-operator.sh',
      'block-tail-pipe-on-gates.sh',
      'block-unexpanded-file-path.sh',
      'block-whole-disk-search.sh',
      'block-write-into-main-checkout.sh',
      'check-cr-marker-on-pr-create.sh',
      'guard-chief-ctl-role.sh',
      'guard-decision-number.sh',
      'guard-judge-write-scope.sh',
      'guard-outside-issue-create.sh',
      'guard-pr-check-literal.sh',
      'guard-readiness-tools.sh',
      'guard-relay-writes.sh',
    ].sort(),
  );
});

test('a must-run member over its budget DENIES the chain instead of being skipped', () => {
  withChain((dir) => {
    const logFile = join(dir, 'skips.jsonl');
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'block-read-secrets.sh'), join(dir, 'allow.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: logFile },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.match(
      result.stderr,
      /^run-hook-with-bash: DENY block-read-secrets\.sh \(budget=500ms elapsed=\d+ms\) — must-run guard did not evaluate this call; failing closed\.\n$/,
    );
    assert.equal(ran(dir, 'allow.sh'), false, 'a starved must-run guard must deny, not skip past it');

    const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.equal(rows.length, 1);
    assert.equal(rows[0].action, 'deny');
    assert.equal(rows[0].member, 'block-read-secrets.sh');
    assert.equal(rows[0].budget, 500);
    assert.equal(typeof rows[0].elapsed, 'number');
  });
});

test('an overrunning salus egress floor denies even when a sibling emitted allow JSON', () => {
  withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'allow.sh'), join(dir, 'block-agy-salus-egress.sh')],
      { encoding: 'utf8', input: PAYLOAD, env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500' } },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY block-agy-salus-egress\.sh .*must-run guard did not evaluate this call/);
    assert.equal(ran(dir, 'allow.sh'), true);
  });
});

test('a must-run member starved by the shared chain budget gets its own window and still decides', () => {
  const dir = makeTmpDir('hook-bash-starve-');
  try {
    writeFileSync(join(dir, 'hog.sh'), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-hog.sh"\nsleep 3\n`);
    chmodSync(join(dir, 'hog.sh'), 0o755);
    writeFileSync(
      join(dir, 'block-chokepoint-env-prefix.sh'),
      `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-tail.sh"\nsleep 0.9\nprintf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"fast"}}'\n`,
    );
    chmodSync(join(dir, 'block-chokepoint-env-prefix.sh'), 0o755);

    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hog.sh'), join(dir, 'block-chokepoint-env-prefix.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: {
          ...process.env,
          RUN_HOOK_CHAIN_BUDGET_MS: '600',
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000',
        },
      },
    );
    assert.equal(result.status, 0, result.stderr);
    assert.equal(existsSync(join(dir, 'ran-tail.sh')), true, 'the must-run tail must actually run, not be denied unevaluated');
    assert.equal(
      JSON.parse(result.stdout).hookSpecificOutput.permissionDecision,
      'allow',
      'a must-run tail starved of shared budget must still get to decide on its own window',
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a starved-then-still-timed-out must-run member names the upstream budget consumer', () => {
  const dir = makeTmpDir('hook-bash-starve-consumer-');
  try {
    writeFileSync(join(dir, 'hog.sh'), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-hog.sh"\nsleep 3\n`);
    chmodSync(join(dir, 'hog.sh'), 0o755);
    writeFileSync(
      join(dir, 'block-chokepoint-env-prefix.sh'),
      `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-tail.sh"\nsleep 1.3\nprintf 'allow'\n`,
    );
    chmodSync(join(dir, 'block-chokepoint-env-prefix.sh'), 0o755);

    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hog.sh'), join(dir, 'block-chokepoint-env-prefix.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: {
          ...process.env,
          RUN_HOOK_CHAIN_BUDGET_MS: '300',
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '900',
        },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    const denyLine = result.stderr.split('\n').find((l) => l.includes('DENY block-chokepoint-env-prefix.sh'));
    assert.ok(denyLine, `expected a DENY line for the tail:\n${result.stderr}`);
    assert.match(denyLine, /hog\.sh/, 'the DENY line must name the member that ate the shared budget');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

function assertGrantedBefore(runLog, deadlineMs) {
  const [run] = jsonlRows(runLog);
  let spent = 0;
  for (const { member, budget, elapsed } of run.members) {
    const left = Math.max(1, deadlineMs - spent);
    assert.ok(budget <= left, `${member} was granted ${budget} ms, only ${left} ms were left before the entry deadline`);
    spent += elapsed;
  }
}

test('a chain whose advisory members hang and eat the budget, then a hung must-run member, DENIES strictly before the entry timeout (F1)', () => {
  const dir = makeTmpDir('hook-bash-entry-deadline-');
  try {
    const hangs = ['hog1.sh', 'hog2.sh', 'hog3.sh', 'hog4.sh'];
    for (const name of hangs) {
      writeFileSync(join(dir, name), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\nsleep 100\n`);
      chmodSync(join(dir, name), 0o755);
    }
    writeFileSync(join(dir, 'block-read-secrets.sh'), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-tail.sh"\nsleep 100\n`);
    chmodSync(join(dir, 'block-read-secrets.sh'), 0o755);

    const ENTRY_MS = 6500;
    const MARGIN_MS = 1000;
    const runLog = join(dir, 'runs.jsonl');
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', ...hangs.map((n) => join(dir, n)), join(dir, 'block-read-secrets.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        timeout: 60_000,
        killSignal: 'SIGKILL',
        env: {
          ...process.env,
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '3000',
          RUN_HOOK_CHAIN_BUDGET_MS: '3000',
          RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: String(ENTRY_MS),
          RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: String(MARGIN_MS),
          RUN_HOOK_CHAIN_RUN_LOG: runLog,
        },
      },
    );
    assert.notEqual(
      result.signal,
      'SIGKILL',
      `the launcher must decide by itself (stderr: ${result.stderr})`,
    );
    assert.equal(result.status, 2, result.stderr);
    assertGrantedBefore(runLog, ENTRY_MS - MARGIN_MS);
    assert.match(result.stderr, /DENY block-read-secrets\.sh/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a chain of many slow-but-deciding must-run members DENIES strictly before the entry timeout (F1)', () => {
  const dir = makeTmpDir('hook-bash-entry-deadline-slow-');
  try {
    const names = [
      'block-destructive-commands.sh',
      'block-rogue-claude-schedule.sh',
      'block-chokepoint-env-prefix.sh',
      'block-tail-pipe-on-gates.sh',
      'check-cr-marker-on-pr-create.sh',
      'block-edit-live-settings.sh',
      'block-write-into-main-checkout.sh',
    ];
    for (const name of names) {
      writeFileSync(
        join(dir, name),
        `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\nsleep 1.3\nprintf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"slow"}}'\n`,
      );
      chmodSync(join(dir, name), 0o755);
    }

    const ENTRY_MS = 6000;
    const MARGIN_MS = 500;
    const runLog = join(dir, 'runs.jsonl');
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', ...names.map((n) => join(dir, n))],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        timeout: 60_000,
        killSignal: 'SIGKILL',
        env: {
          ...process.env,
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '1500',
          RUN_HOOK_CHAIN_BUDGET_MS: '1000',
          RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: String(ENTRY_MS),
          RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: String(MARGIN_MS),
          RUN_HOOK_CHAIN_RUN_LOG: runLog,
        },
      },
    );
    assert.notEqual(
      result.signal,
      'SIGKILL',
      `the launcher must decide by itself (stderr: ${result.stderr})`,
    );
    assert.equal(result.status, 2, result.stderr);
    assertGrantedBefore(runLog, ENTRY_MS - MARGIN_MS);
    const ranCount = names.filter((n) => existsSync(join(dir, `ran-${n}`))).length;
    assert.ok(ranCount < names.length, 'the chain must deny before every member gets a chance to run');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('time lost between two checks counts against the entry deadline (F1)', () => {
  withChain((dir) => {
    const clock = join(dir, 'clock.cjs');
    writeFileSync(clock, `const start = Date.now(); let now = start, lost = 0;
      Date.now = () => { const t = now; now += lost; lost = 0; return t; };
      require('node:child_process').spawnSync = (bash, args, { timeout }) => {
        process.stderr.write('may run until ' + (now - start + timeout) + ';');
        now += Math.min(1300, timeout); lost = 900;
        return timeout > 1300 ? { status: 0 } : { status: null, signal: 'SIGKILL', error: { code: 'ETIMEDOUT' } };
      };`);
    const env = { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '1500', RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '6000', RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '500' };
    const members = ['block-agy-salus-egress.sh', 'block-jira-compound-write.sh', 'block-git-stash.sh'].map((n) => join(dir, n));
    const result = spawnSync(process.execPath, ['--require', clock, LAUNCHER, '--chain', ...members], { encoding: 'utf8', input: PAYLOAD, timeout: 60_000, killSignal: 'SIGKILL', env });
    assert.equal(result.status, 2, result.stderr);
    assert.deepEqual(result.stderr.match(/(?<=may run until )\d+/g), ['1500', '3700', '5500']);
  });
});

test('a starved denial names the member that actually spent the shared budget, not a later must-run member that ran longer in its own window (F2)', () => {
  const dir = makeTmpDir('hook-bash-consumer-attribution-');
  try {
    writeFileSync(join(dir, 'hog.sh'), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-hog.sh"\nsleep 100\n`);
    chmodSync(join(dir, 'hog.sh'), 0o755);
    writeFileSync(
      join(dir, 'block-destructive-commands.sh'),
      `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-mid.sh"\nsleep 1.2\nprintf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"slow"}}'\n`,
    );
    chmodSync(join(dir, 'block-destructive-commands.sh'), 0o755);
    writeFileSync(join(dir, 'block-tail-pipe-on-gates.sh'), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-tail.sh"\nsleep 100\n`);
    chmodSync(join(dir, 'block-tail-pipe-on-gates.sh'), 0o755);

    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hog.sh'), join(dir, 'block-destructive-commands.sh'), join(dir, 'block-tail-pipe-on-gates.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: {
          ...process.env,
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000',
          RUN_HOOK_CHAIN_BUDGET_MS: '1000',
          RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '3500',
          RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '500',
        },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.equal(existsSync(join(dir, 'ran-mid.sh')), true, 'the middle must-run member must actually get to run in its own window');
    const denyLine = result.stderr.split('\n').find((l) => l.includes('DENY block-tail-pipe-on-gates.sh'));
    assert.ok(denyLine, `expected a DENY line for the tail:\n${result.stderr}`);
    assert.match(denyLine, /hog\.sh/, 'the DENY line must name hog.sh, the member that actually spent the shared budget');
    assert.equal(
      /block-destructive-commands\.sh/.test(denyLine),
      false,
      'the DENY line must NOT blame the middle member merely for running longer in its own window',
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a must-run member with a sub-floor RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS still gets a real window (N1)', () => {
  const dir = makeTmpDir('hook-bash-subfloor-member-');
  try {
    writeFileSync(
      join(dir, 'block-read-secrets.sh'),
      `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-tail.sh"\nprintf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"fast"}}'\n`,
    );
    chmodSync(join(dir, 'block-read-secrets.sh'), 0o755);

    const result = spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'block-read-secrets.sh')], {
      encoding: 'utf8',
      input: PAYLOAD,
      env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '400' },
    });
    assert.equal(
      existsSync(join(dir, 'ran-tail.sh')),
      true,
      'the must-run member must actually spawn, not be denied pre-spawn',
    );
    assert.doesNotMatch(
      result.stderr,
      /entry deadline exhausted/,
      'a fast must-run member must not be denied as entry-deadline-exhausted merely because the override is below the 500ms floor',
    );
    assert.equal(result.status, 0, `expected allow, got: ${result.stderr}`);
    assert.equal(JSON.parse(result.stdout).hookSpecificOutput.permissionDecision, 'allow');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('advisory members are bounded by the entry deadline, not just the shared chain budget (N2)', () => {
  const dir = makeTmpDir('hook-bash-advisory-entry-deadline-');
  try {
    const names = ['hang1.sh', 'hang2.sh', 'hang3.sh', 'hang4.sh', 'hang5.sh', 'hang6.sh'];
    for (const name of names) {
      writeFileSync(join(dir, name), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\nsleep 100\n`);
      chmodSync(join(dir, name), 0o755);
    }

    const logFile = join(dir, 'skips.jsonl');
    const ENTRY_MS = 1000;
    const MARGIN_MS = 200;
    const result = spawnSync(process.execPath, [LAUNCHER, '--chain', ...names.map((n) => join(dir, n))], {
      encoding: 'utf8',
      input: PAYLOAD,
      timeout: 20_000,
      killSignal: 'SIGKILL',
      env: {
        ...process.env,
        RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000',
        RUN_HOOK_CHAIN_BUDGET_MS: '50',
        RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: String(ENTRY_MS),
        RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: String(MARGIN_MS),
        RUN_HOOK_CHAIN_SKIP_LOG: logFile,
      },
    });
    assert.notEqual(
      result.signal,
      'SIGKILL',
      `advisory members must decide (with SKIPs) by themselves (stderr: ${result.stderr})`,
    );
    assert.equal(result.status, 1, `the chain must land on the all-skipped result, not crash or deny (stderr: ${result.stderr})`);
    const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.equal(rows.length, names.length, `expected one skip entry per advisory member (stderr: ${result.stderr})`);
    for (const row of rows) {
      assert.equal(row.action, 'skip');
      assert.equal(row.reason, 'ETIMEDOUT');
    }
    const granted = rows.map((row) => row.budget);
    const least = names.length;
    assert.ok(
      granted.reduce((sum, ms) => sum + ms, 0) <= ENTRY_MS - MARGIN_MS + least,
      `the members were granted ${granted.join(' + ')} ms, together more than the ${ENTRY_MS - MARGIN_MS} ms before the entry deadline`,
    );
    assert.deepEqual(
      rows.map((row) => row.member).sort(),
      names.slice().sort(),
      'every advisory member must be accounted for in the skip log',
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a starved block-edit-on-main.sh DENIES the chain instead of being skipped', () => {
  withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'block-edit-on-main.sh'), join(dir, 'allow.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl') },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY block-edit-on-main\.sh \(budget=500ms/);
    assert.equal(ran(dir, 'allow.sh'), false, 'a starved main-checkout guard must deny, not skip past it');
  });
});

test('a must-run member that crashes DENIES the chain instead of falling open', () => {
  withChain((dir) => {
    const result = runChain(dir, ['block-jira-compound-write.sh', 'allow.sh']);
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY block-jira-compound-write\.sh \(rc=1\)/);
    assert.equal(ran(dir, 'allow.sh'), false, 'a crashed must-run guard must deny, not fall open');
  });
});

test('a must-run member killed by a signal DENIES the chain and names the signal', () => {
  withChain((dir) => {
    const result = runChain(dir, ['block-git-stash.sh', 'allow.sh']);
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY block-git-stash\.sh \(signal SIGKILL\)/);
    assert.equal(ran(dir, 'allow.sh'), false, 'a signal-killed must-run guard must deny, not fall open');
  });
});

test('a skippable member over budget produces exactly one stderr line and one JSONL row', () => {
  withChain((dir) => {
    const logFile = join(dir, 'skips.jsonl');
    const input = JSON.stringify({
      hook_event_name: 'PreToolUse',
      tool_name: 'Bash',
      tool_input: { command: 'echo hi' },
      session_id: 'sess-abc',
    });
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hang.sh')],
      {
        encoding: 'utf8',
        input,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: logFile },
      },
    );
    assert.notEqual(result.status, 2);
    assert.match(
      result.stderr,
      /^run-hook-with-bash: SKIP hang\.sh \(budget=500ms elapsed=\d+ms\) — guard did not evaluate this call\.\n$/,
    );

    const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.equal(rows.length, 1, 'exactly one durable row per skip');
    assert.equal(rows[0].action, 'skip');
    assert.equal(rows[0].member, 'hang.sh');
    assert.equal(rows[0].budget, 500);
    assert.equal(typeof rows[0].elapsed, 'number');
    assert.equal(rows[0].sessionId, 'sess-abc');
    assert.ok(rows[0].ts, 'row carries a timestamp');
    assert.match(rows[0].toolCall, /Bash echo hi/);
  });
});

test('a secret-shaped token in the starved command is redacted in the JSONL row', () => {
  withChain((dir) => {
    const logFile = join(dir, 'skips.jsonl');
    const input = JSON.stringify({
      hook_event_name: 'PreToolUse',
      tool_name: 'Bash',
      tool_input: { command: 'curl -H "AUTH_TOKEN=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" https://example.com' },
    });
    spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hang.sh')],
      {
        encoding: 'utf8',
        input,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: logFile },
      },
    );
    const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.equal(rows.length, 1);
    assert.doesNotMatch(rows[0].toolCall, /xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx/, 'raw token must not reach the durable log');
    assert.match(rows[0].toolCall, /<redacted>/);
  });
});

test('a huge identifier-like command in a starved call is logged promptly', () => {
  for (const command of ['a'.repeat(300000), 'KEY'.repeat(3000)]) {
    withChain((dir) => {
      const logFile = join(dir, 'skips.jsonl');
      const input = JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command } });
      const result = spawnSync(
        process.execPath,
        [LAUNCHER, '--chain', join(dir, 'hang.sh')],
        {
          encoding: 'utf8',
          input,
          timeout: 10000,
          env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: logFile },
        },
      );
      assert.equal(result.error, undefined, 'the launcher must finish on its own');
      const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
      assert.equal(rows.length, 1);
      assert.equal(rows[0].toolCall, 'Bash <redacted>');
    });
  }
});

test('a token cut by the redaction window does not reach the starved-call log in part', () => {
  withChain((dir) => {
    const logFile = join(dir, 'skips.jsonl');
    const command = `cat ${`${'A'.repeat(320)} `.repeat(3)}${'Q'.repeat(60)}`;
    const input = JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command } });
    const result = spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'hang.sh')], {
      encoding: 'utf8',
      input,
      timeout: 10000,
      env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: logFile },
    });
    assert.equal(result.error, undefined, 'the launcher must finish on its own');
    const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.equal(rows.length, 1);
    assert.doesNotMatch(rows[0].toolCall, /Q{5}/, 'no part of the cut token reaches the durable log');
    assert.equal(rows[0].toolCall, 'Bash cat <redacted> <redacted> <redacted> <redacted>');
  });
});

test('a Bearer-scheme credential is redacted even when short', () => {
  withChain((dir) => {
    const logFile = join(dir, 'skips.jsonl');
    const input = JSON.stringify({
      hook_event_name: 'PreToolUse',
      tool_name: 'Bash',
      tool_input: { command: 'echo "Authorization: Bearer shorttoken123"' },
    });
    spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hang.sh')],
      {
        encoding: 'utf8',
        input,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: logFile },
      },
    );
    const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.equal(rows.length, 1);
    assert.doesNotMatch(rows[0].toolCall, /shorttoken123/, 'the credential word after the scheme must not reach the durable log');
    assert.match(rows[0].toolCall, /<redacted>/);
  });
});

// userinfo (`https://user:pass@host`) carry a credential outside every other
test('curl -u/--user and URL userinfo credentials are redacted', () => {
  withChain((dir) => {
    const logFile = join(dir, 'skips.jsonl');
    const input = JSON.stringify({
      hook_event_name: 'PreToolUse',
      tool_name: 'Bash',
      tool_input: { command: 'echo "-u myuser:mypassvalue https://otheruser:otherpassvalue@example.com/api"' },
    });
    spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hang.sh')],
      {
        encoding: 'utf8',
        input,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: logFile },
      },
    );
    const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.equal(rows.length, 1);
    assert.doesNotMatch(rows[0].toolCall, /myuser:mypassvalue/, 'a -u credential must not reach the durable log');
    assert.doesNotMatch(rows[0].toolCall, /otheruser:otherpassvalue/, 'URL userinfo must not reach the durable log');
    assert.match(rows[0].toolCall, /example\.com\/api/, 'the rest of the URL is not needlessly destroyed');
  });
});

test('the legacy top-level decision:block short-circuits like a permissionDecision deny', () => {
  withChain((dir) => {
    const result = runChain(dir, ['deny-legacy.sh', 'allow.sh']);
    assert.equal(result.status, 2);
    assert.equal(ran(dir, 'allow.sh'), false, 'a legacy block must end the chain');
    assert.equal(JSON.parse(result.stdout).decision, 'block');
  });
});

test('the first deny short-circuits: a later member never runs', () => {
  withChain((dir) => {
    const result = runChain(dir, ['allow.sh', 'deny-exit2.sh', 'plain-stdout.sh']);
    assert.equal(result.status, 2);
    assert.equal(ran(dir, 'deny-exit2.sh'), true);
    assert.equal(ran(dir, 'plain-stdout.sh'), false, 'chain must not run past the first deny');
    assert.equal(result.stdout, 'DENY-STDOUT');
    assert.equal(result.stderr, 'deny reason\n');
  });
});

test('a deny expressed as JSON on exit 0 short-circuits exactly like exit 2', () => {
  withChain((dir) => {
    const result = runChain(dir, ['deny-json.sh', 'plain-stdout.sh']);
    assert.equal(result.status, 2);
    assert.equal(ran(dir, 'plain-stdout.sh'), false);
    assert.equal(JSON.parse(result.stdout).hookSpecificOutput.permissionDecision, 'deny');
    assert.equal(result.stderr, 'why\n');
  });
});

for (const [name, reason, what] of [
  ['deny-json-bom.sh', 'behind a mark', 'behind a byte order mark'],
  ['deny-json-rc1.sh', 'with code 1', 'with exit code 1'],
]) {
  test(`a JSON refusal ${what} ends the chain and its reason reaches the user`, () => {
    withChain((dir) => {
      const result = runChain(dir, [name, 'allow.sh']);
      assert.equal(result.status, 2);
      assert.equal(ran(dir, 'allow.sh'), false, 'the refusal must end the chain');
      assert.equal(result.stderr, `${reason}\n`);
    });
  });
}

test('a JSON refusal counts when its check then runs out of time', () => {
  withChain((dir) => {
    const env = { PATH: process.env.PATH, HOME: dir, CLAUDE_DIR: join(dir, 'claude'), RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000' };
    const args = [LAUNCHER, '--chain', join(dir, 'deny-json-late.sh'), join(dir, 'allow.sh')];
    const result = spawnSync(process.execPath, args, { encoding: 'utf8', input: PAYLOAD, env });
    assert.equal(result.status, 2);
    assert.equal(ran(dir, 'allow.sh'), false, 'the refusal must end the chain');
    assert.equal(result.stderr, 'said in time\n');
  });
});

test('a must-run check that refuses in JSON and ends with exit code 1 keeps its reason', () => {
  withChain((dir) => {
    writeFileSync(join(dir, 'block-read-secrets.sh'), `#!/usr/bin/env bash\n${MEMBERS['deny-json-rc1.sh']}\n`);
    const result = runChain(dir, ['block-read-secrets.sh', 'allow.sh']);
    assert.equal(result.status, 2);
    assert.equal(result.stderr, 'with code 1\n');
    writeFileSync(join(dir, 'block-read-secrets.sh'), `#!/usr/bin/env bash\necho 'a warning' >&2\n${MEMBERS['deny-json-rc1.sh']}\n`);
    const warned = runChain(dir, ['block-read-secrets.sh', 'allow.sh']);
    assert.equal(warned.status, 2);
    assert.equal(warned.stderr, 'with code 1\na warning\n', 'a warning must not hide the reason');
    writeFileSync(join(dir, 'block-read-secrets.sh'), `#!/usr/bin/env bash\necho 'a warning' >&2\n${MEMBERS['deny-json-bom.sh']}\n`);
    const marked = runChain(dir, ['block-read-secrets.sh', 'allow.sh']);
    assert.equal(marked.status, 2);
    assert.equal(marked.stderr, 'behind a mark\na warning\n', 'an answer the harness cannot read keeps its reason');
  });
});

function launchWithClosedOutput(dir, launcher, args, extra = {}) {
  return new Promise((resolve, reject) => {
    const env = { PATH: process.env.PATH, HOME: dir, CLAUDE_DIR: join(dir, 'claude'), ...extra };
    const child = spawn('sh', ['-c', 'sleep 0.3; exec sh "$0" "$@"', launcher, ...args], { env });
    child.on('error', reject);
    child.stdin.on('error', () => {});
    child.stdout.destroy();
    child.stderr.destroy();
    child.on('exit', (code, signal) => resolve(signal || code));
    setTimeout(() => child.stdin.end(PAYLOAD), 150);
  });
}

test('a refusal stays a refusal when nobody reads the output', { skip: process.platform === 'win32' }, async () => {
  const dir = chainFixture();
  const launcher = join(HERE, '..', 'lib', 'run-node.sh');
  const withoutNode = join(dir, 'run-node.sh');
  const chain = (name) => [LAUNCHER, '--chain', '--entry-timeout-s=180', join(dir, name)];
  writeFileSync(withoutNode, readFileSync(launcher));
  writeFileSync(join(dir, 'resolve-node.sh'), 'resolve_node() { return 1; }\n');
  try {
    assert.equal(await launchWithClosedOutput(dir, launcher, chain('deny-exit2.sh')), 2, 'exit 2 with a text');
    assert.equal(await launchWithClosedOutput(dir, launcher, chain('deny-json.sh')), 2, 'a JSON refusal');
    assert.equal(await launchWithClosedOutput(dir, withoutNode, chain('deny-exit2.sh')), 2, 'no Node');
    const lone = [LAUNCHER, ...READINESS_LONE_ARGS, join(dir, 'echo-nothing.sh')];
    assert.equal(await launchWithClosedOutput(dir, withoutNode, lone, { HIMMEL_READINESS: '1' }), 2, 'no Node, readiness mode');
    assert.equal(await launchWithClosedOutput(dir, launcher, []), 2, 'no script');
    assert.equal(await launchWithClosedOutput(dir, launcher, chain('echo-nothing.sh')), 0, 'a check that passes');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a non-blocking member error carries its rc only when nothing decided', () => {
  withChain((dir) => {
    const failed = runChain(dir, ['exit1.sh', 'plain-stdout.sh']);
    assert.equal(failed.status, 1);
    assert.equal(ran(dir, 'plain-stdout.sh'), true, 'a non-blocking error must not stop the chain');
    assert.match(failed.stderr, /broke/);
  });
  withChain((dir) => {
    const decided = runChain(dir, ['exit1.sh', 'allow.sh']);
    assert.equal(decided.status, 0);
    assert.match(decided.stdout, /"permissionDecision":"allow"/);
  });
});

test('a missing or duplicated member fails the whole chain closed before anything runs', () => {
  withChain((dir) => {
    const missing = runChain(dir, ['allow.sh', join(dir, 'nope.sh')]);
    assert.equal(missing.status, 2);
    assert.match(missing.stderr, /chain member not found/);
    assert.equal(ran(dir, 'allow.sh'), false, 'validation must precede execution');
  });
  withChain((dir) => {
    const dupe = runChain(dir, ['allow.sh', 'plain-stdout.sh', 'allow.sh']);
    assert.equal(dupe.status, 2);
    assert.match(dupe.stderr, /duplicate chain member/);
    assert.equal(ran(dir, 'allow.sh'), false);
  });
});

test('--chain refuses --optional/--fail-closed-when and an empty member list', () => {
  const combined = spawnSync(process.execPath, [LAUNCHER, '--chain', '--optional', 'a.sh'], { encoding: 'utf8', input: PAYLOAD });
  assert.equal(combined.status, 2);
  assert.match(combined.stderr, /--chain cannot be combined/);

  const empty = spawnSync(process.execPath, [LAUNCHER, '--chain'], { encoding: 'utf8', input: PAYLOAD });
  assert.equal(empty.status, 2);
  assert.match(empty.stderr, /missing hook script path/);
});

test('mergeHookOutputs keeps continue:false and stopReason from any member', () => {
  const dropped = [];
  const merged = mergeHookOutputs(
    [
      { source: 'a.sh', output: { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } } },
      { source: 'b.sh', output: { continue: false, stopReason: 'halt', decision: 'block' } },
    ],
    (key, source) => dropped.push(`${key}@${source}`),
  );
  assert.deepEqual(merged, {
    hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' },
    continue: false,
    stopReason: 'halt',
  });
  assert.deepEqual(dropped, ['decision@b.sh']);
});

test('lifecycle concatenates every member body in chain order', () => {
  withChain((dir) => {
    const result = runLifecycle(dir, ['adv1.sh', 'adv2.sh', 'adv3.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, 'ADV-ONE\nADV-TWO\nADV-THREE\n');
  });
});

test('lifecycle keeps a member\'s stdout when writing its stdin EPIPEs', () => {
  withChain((dir) => {
    const bigInput = 'x'.repeat(200_000);
    const result = runLifecycle(dir, ['adv1.sh', 'adv2.sh', 'adv3.sh'], bigInput);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, 'ADV-ONE\nADV-TWO\nADV-THREE\n');
  });
});

test('lifecycle keeps going past a member that exits 2, and still exits 0', () => {
  withChain((dir) => {
    const result = runLifecycle(dir, ['adv1.sh', 'deny-exit2.sh', 'adv3.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(ran(dir, 'adv3.sh'), true, 'a failing advisory must not silence the rest');
    assert.equal(result.stdout, 'ADV-ONE\nDENY-STDOUT\nADV-THREE\n');
    assert.equal(result.stderr, 'deny reason\n');
  });
});

test('lifecycle keeps going past a member that exits 1, and forwards its stderr', () => {
  withChain((dir) => {
    const result = runLifecycle(dir, ['exit1.sh', 'adv2.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, 'ADV-TWO\n');
    assert.equal(result.stderr, 'broke\n');
  });
});

test('lifecycle still fails the whole chain closed before anything runs', () => {
  withChain((dir) => {
    const result = runLifecycle(dir, ['adv1.sh', join(dir, 'nope.sh')]);
    assert.equal(result.status, 2);
    assert.match(result.stderr, /chain member not found/);
    assert.equal(ran(dir, 'adv1.sh'), false, 'a stale checkout must be loud, not silently advisory');
  });
});

test('--lifecycle without --chain is a usage error', () => {
  const result = spawnSync(process.execPath, [LAUNCHER, '--lifecycle', 'a.sh'], { encoding: 'utf8', input: PAYLOAD });
  assert.equal(result.status, 2);
  assert.match(result.stderr, /--lifecycle requires --chain/);
});

test('lifecycle passes a JSON-emitting member through as plain text', () => {
  withChain((dir) => {
    const result = runLifecycle(dir, ['allow.sh', 'adv2.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(
      result.stdout,
      '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"safe"}}\nADV-TWO\n',
    );
  });
});

const SETTINGS = join(HERE, '..', '..', '.claude', 'settings.json');
const CHAIN_RE = /run-hook-with-bash\.js"\s+--chain\s+([^;]*)/;

function chainMembersOf(command) {
  const m = String(command).match(CHAIN_RE);
  if (!m) return null;
  return [...m[1].matchAll(/([\w.-]+\.sh)/g)].map((x) => x[1]);
}

function groupsOf(event) {
  return JSON.parse(readFileSync(SETTINGS, 'utf8')).hooks[event] || [];
}

function preToolUseGroups() {
  return groupsOf('PreToolUse');
}

const CHAINED_EVENTS = ['PreToolUse', 'SessionStart'];

test('every chained hook member exists and appears at most once in its chain', () => {
  for (const event of CHAINED_EVENTS) {
    for (const group of groupsOf(event)) {
      for (const hook of group.hooks || []) {
        const members = chainMembersOf(hook.command);
        if (!members) continue;
        const where = `${event} ${group.matcher || ''}`.trim();
        assert.deepEqual([...new Set(members)], members, `duplicate member in ${where}`);
        for (const member of members) {
          assert.ok(existsSync(join(HERE, member)), `${member} (chained on ${where}) does not exist`);
        }
      }
    }
  }
});

test('every chained entry outlives the launcher worst case (budget + members x floor)', () => {
  for (const event of CHAINED_EVENTS) {
    for (const group of groupsOf(event)) {
      for (const hook of group.hooks || []) {
        const members = chainMembersOf(hook.command);
        if (!members) continue;
        const worstCaseMs = DEFAULT_CHAIN_BUDGET_MS + members.length * MIN_MEMBER_TIMEOUT_MS;
        const where = `${event} ${group.matcher || ''}`.trim();
        assert.ok(
          Number(hook.timeout) * 1000 >= worstCaseMs,
          `${where}: timeout ${hook.timeout}s is under the ${worstCaseMs / 1000}s worst case for ${members.length} members`,
        );
      }
    }
  }
});

test('the SessionStart chain is --lifecycle and no PreToolUse chain is', () => {
  const lifecycled = (command) => /--chain\s+--lifecycle\s/.test(String(command));
  const chains = (event) => groupsOf(event)
    .flatMap((group) => (group.hooks || []).map((hook) => hook.command))
    .filter((command) => chainMembersOf(command));

  const sessionStart = chains('SessionStart');
  assert.ok(sessionStart.length > 0, 'expected a chained SessionStart entry');
  for (const command of sessionStart) assert.ok(lifecycled(command), `SessionStart chain must be --lifecycle: ${command}`);
  for (const command of chains('PreToolUse')) assert.ok(!lifecycled(command), `PreToolUse chain must NOT be --lifecycle: ${command}`);
});

test('auto-arm-on-cap.sh is never chained', () => {
  for (const group of preToolUseGroups()) {
    for (const hook of group.hooks || []) {
      const members = chainMembersOf(hook.command);
      assert.ok(!members || !members.includes('auto-arm-on-cap.sh'), 'auto-arm-on-cap.sh must stay on its own entry');
    }
  }
});

test('chain-carrying PreToolUse matchers are pairwise disjoint', () => {
  const matchers = [];
  const tools = new Set();
  for (const group of preToolUseGroups()) {
    const matcher = String(group.matcher || '');
    if (!(group.hooks || []).some((h) => chainMembersOf(h.command))) continue;
    matchers.push([matcher, new RegExp(`^(?:${matcher})$`)]);
    for (const alt of matcher.split('|')) if (/^[\w.]+$/.test(alt)) tools.add(alt);
  }
  assert.ok(matchers.length > 1, 'expected several chained matcher blocks');
  const overlaps = [];
  for (const tool of tools) {
    const hit = matchers.filter(([, re]) => re.test(tool)).map(([m]) => m);
    if (hit.length > 1) overlaps.push(`${tool}=${hit.join('/')}`);
  }
  assert.deepEqual(overlaps, []);
});

function withEnv(overrides, fn) {
  const saved = {};
  for (const key of Object.keys(overrides)) {
    saved[key] = process.env[key];
    if (overrides[key] === undefined) delete process.env[key];
    else process.env[key] = overrides[key];
  }
  try {
    return fn();
  } finally {
    for (const key of Object.keys(overrides)) {
      if (saved[key] === undefined) delete process.env[key];
      else process.env[key] = saved[key];
    }
  }
}

test('gitBlobSha1 matches `git hash-object`', () => {
  const buf = Buffer.from('hello himmel\n');
  const want = spawnSync('git', ['hash-object', '--stdin'], { input: buf, encoding: 'utf8' }).stdout.trim();
  assert.equal(gitBlobSha1(buf), want);
});

test('verifyProjectHookIntegrity fails open with no CLAUDE_PROJECT_DIR, no session id, or no pin file', () => {
  const dir = makeTmpDir('hook-integrity-');
  try {
    const script = join(dir, 'scripts', 'hooks', 'guard.sh');
    withEnv({ CLAUDE_PROJECT_DIR: '' }, () => {
      assert.equal(verifyProjectHookIntegrity(script, 's1').ok, true);
    });
    withEnv({ CLAUDE_PROJECT_DIR: dir, HIMMEL_HOOK_INTEGRITY_DIR: join(dir, 'no-such-dir') }, () => {
      assert.equal(verifyProjectHookIntegrity(script, null).ok, true);
      assert.equal(verifyProjectHookIntegrity(script, 's1').ok, true);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('verifyProjectHookIntegrity denies a pinned script whose on-disk content drifted, allows an untouched one', () => {
  const dir = makeTmpDir('hook-integrity-');
  const integrityDir = makeTmpDir('hook-integrity-pins-');
  try {
    const scriptRel = 'scripts/hooks/guard.sh';
    const scriptPath = join(dir, ...scriptRel.split('/'));
    require('node:fs').mkdirSync(dirname(scriptPath), { recursive: true });
    writeFileSync(scriptPath, 'echo original\n');
    const pin = gitBlobSha1(readFileSync(scriptPath));
    writeFileSync(
      join(integrityDir, 's1.json'),
      JSON.stringify({ session_id: 's1', pins: { [scriptRel]: pin } }),
    );
    withEnv(
      { CLAUDE_PROJECT_DIR: dir, HIMMEL_HOOK_INTEGRITY_DIR: integrityDir, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined },
      () => {
        assert.equal(verifyProjectHookIntegrity(scriptPath, 's1').ok, true);
        writeFileSync(scriptPath, 'echo tampered\n');
        const result = verifyProjectHookIntegrity(scriptPath, 's1');
        assert.equal(result.ok, false);
        assert.equal(result.relPath, scriptRel);
      },
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(integrityDir, { recursive: true, force: true });
  }
});

const hookIntegrity = require('./hook-integrity.js');

const STARTER = 'scripts/hooks/starter.sh';
const OWN_FOLDER = 'here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"\n';

function withStarted(files, unpinned, fn) {
  const dir = makeTmpDir('hook-started-');
  const pins = makeTmpDir('hook-started-pins-');
  const at = (rel) => join(dir, ...rel.split('/'));
  const write = (rel, text) => {
    mkdirSync(dirname(at(rel)), { recursive: true });
    writeFileSync(at(rel), text);
  };
  try {
    const pinMap = {};
    for (const [rel, text] of Object.entries(files)) {
      write(rel, text);
      if (!unpinned.includes(rel)) pinMap[rel] = gitBlobSha1(Buffer.from(text));
    }
    writeFileSync(join(pins, 'started.json'), JSON.stringify({ session_id: 'started', pins: pinMap }));
    withEnv(
      { CLAUDE_PROJECT_DIR: dir, HIMMEL_HOOK_INTEGRITY_DIR: pins, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined },
      () => fn({ dir, at, write, verify: () => verifyProjectHookIntegrity(at(STARTER), 'started') }),
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(pins, { recursive: true, force: true });
  }
}

const STARTED_TREES = {
  'bash, beside the check': {
    [STARTER]: 'bash "$(dirname "$0")/tool.sh"\n',
    'scripts/hooks/tool.sh': 'exit 0\n',
  },
  'bash, in another pinned folder': {
    [STARTER]: 'bash "${BASH_SOURCE[0]%/*}/../lib/tool.sh" check || exit 2\n',
    'scripts/lib/tool.sh': 'exit 0\n',
  },
  'node, behind the folder of the check': {
    [STARTER]: `${OWN_FOLDER}printf x | node "$here/tool.js" --out y\n`,
    'scripts/hooks/tool.js': 'process.exit(0);\n',
  },
  'python, behind a folder set from that folder': {
    [STARTER]: `${OWN_FOLDER}kit="$here/../handover/kit"\npython3 -I "$kit/tool.py"\n`,
    'scripts/handover/kit/tool.py': 'pass\n',
  },
  'a path held in a variable': {
    [STARTER]: 'here=${BASH_SOURCE[0]%/*}\ntool="$here/tool.mjs"\nnode "$tool"\n',
    'scripts/hooks/tool.mjs': 'process.exit(0);\n',
  },
  'a helper of a helper': {
    [STARTER]: 'bash "$(dirname "$0")/first.sh"\n',
    'scripts/hooks/first.sh': 'exec node "$(dirname "$0")/../lib/second.js"\n',
    'scripts/lib/second.js': 'process.exit(0);\n',
  },
  'a lib that a helper sources': {
    [STARTER]: 'bash "$(dirname "$0")/first.sh"\n',
    'scripts/hooks/first.sh': '. "$(dirname "$0")/../lib/part.sh"\n',
    'scripts/lib/part.sh': 'part=1\n',
  },
  'a helper that a sourced lib starts': {
    [STARTER]: '. "$(dirname "$0")/../lib/part.sh"\n',
    'scripts/lib/part.sh': 'node "${BASH_SOURCE[0]%/*}/tool.cjs"\n',
    'scripts/lib/tool.cjs': 'process.exit(0);\n',
  },
};

for (const [name, files] of Object.entries(STARTED_TREES)) {
  test(`started helper: ${name} — unchanged passes, changed or gone is refused by name`, () => {
    withStarted(files, [], ({ at, write, verify }) => {
      const helper = Object.keys(files).at(-1);
      assert.equal(verify().ok, true, 'the unchanged tree');
      write(helper, `${files[helper]}\n`);
      const changed = verify();
      assert.equal(changed.ok, false, 'a changed helper');
      assert.equal(changed.relPath, helper);
      write(helper, files[helper]);
      assert.equal(verify().ok, true, 'the helper as it was');
      rmSync(at(helper));
      const gone = verify();
      assert.equal(gone.ok, false, 'a pinned helper that is gone');
      assert.equal(gone.relPath, helper);
    });
  });
}

test('started helper: the runner names the changed helper and never runs the check', () => {
  const files = { ...STARTED_TREES['node, behind the folder of the check'] };
  files[STARTER] += ': > "${BASH_SOURCE[0]%/*}/ran"\n';
  withStarted(files, [], ({ dir, at, write }) => {
    const run = () => spawnSync(process.execPath, [LAUNCHER, at(STARTER)], {
      cwd: dir,
      encoding: 'utf8',
      input: JSON.stringify({ session_id: 'started', hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command: 'echo hi' } }),
    });
    write('scripts/hooks/tool.js', 'process.exit(1);\n');
    const refused = run();
    assert.equal(refused.status, 2, refused.stderr);
    assert.match(refused.stderr, /DENY starter\.sh .*scripts\/hooks\/tool\.js/);
    assert.equal(existsSync(at('scripts/hooks/ran')), false);
    write('scripts/hooks/tool.js', files['scripts/hooks/tool.js']);
    const passed = run();
    assert.equal(passed.status, 0, passed.stderr);
    assert.equal(existsSync(at('scripts/hooks/ran')), true);
  });
});

test('started helper: one without a pin is judged as before', () => {
  const files = {
    [STARTER]: `${OWN_FOLDER}bash "$here/../tools/outside.sh"\nnode "$here/late.js"\nbash "$here/absent.sh"\nbash "$here/$1.sh"\nbash "$elsewhere/tool.sh"\n`,
    'scripts/tools/outside.sh': 'exit 0\n',
    'scripts/hooks/late.js': 'process.exit(0);\n',
    'scripts/hooks/tool.sh': 'exit 0\n',
  };
  withStarted(files, ['scripts/tools/outside.sh', 'scripts/hooks/late.js'], ({ write, verify }) => {
    assert.equal(verify().ok, true);
    for (const rel of ['scripts/tools/outside.sh', 'scripts/hooks/late.js', 'scripts/hooks/tool.sh']) write(rel, 'changed\n');
    assert.equal(verify().ok, true);
  });
});

const PART = 'scripts/lib/part.sh';
const DATA = 'scripts/guardrails/guards.json';
const FROM_PART = '. "${BASH_SOURCE[0]%/*}/../lib/part.sh"\n';
const SWAPS = {
  'a file it loads is changed': ['printf "part=2\\n" >"$part"\n', PART],
  'a file it loads is changed and put back': ['cp "$part" "$part.was"; printf "part=2\\n" >"$part"; cat "$part.was" >"$part"\n', PART],
  'a file it loads is replaced by a copy': ['cp "$part" "$part.new"; mv -f "$part.new" "$part"\n', PART],
  'the link it is reached by is replaced': ['ln -s starter.sh "$0.new"; mv -f "$0.new" "$0"\n', STARTER],
  'a file it loads is gone': ['rm -f "$part"\n', PART],
  'guard data is changed': ['printf " " >>"$data"\n', DATA],
  'its own file is changed': ['printf "#\\n" >>"${BASH_SOURCE[0]}"\n', STARTER],
};
const swapTree = (body, answer = 'exit 0\n') => ({
  [STARTER]: `part="\${BASH_SOURCE[0]%/*}/../lib/part.sh"\ndata="\${BASH_SOURCE[0]%/*}/../guardrails/guards.json"\n${FROM_PART}${body}${answer}`,
  [PART]: 'part_loaded=1\n',
  [DATA]: '{}\n',
});
const RUN_FORMS = {
  alone: [],
  'in the chain of a session': ['--chain', '--lifecycle'],
  'in a chain': ['--chain'],
  'in a chain of windows': ['--chain', '--entry-timeout-s=120', '--each'],
};

function runSwap(files, form, event, check, linked = false) {
  withStarted(files, [], ({ dir, at }) => {
    const entry = linked ? at('scripts/hooks/entry.sh') : at(STARTER);
    if (linked) symlinkSync('starter.sh', entry);
    check(spawnSync(process.execPath, [LAUNCHER, ...RUN_FORMS[form], entry], {
      cwd: dir,
      encoding: 'utf8',
      input: JSON.stringify({ session_id: 'started', hook_event_name: event, tool_name: 'Bash', tool_input: { command: 'echo hi' } }),
    }));
  });
}

for (const form of Object.keys(RUN_FORMS).filter((name) => !RUN_FORMS[name].includes('--lifecycle'))) {
  for (const [name, [body, changed]] of Object.entries(SWAPS)) {
    test(`changed while it ran, ${form}: ${name}, so the call is refused by that name`, () => {
      const linked = name.startsWith('the link');
      runSwap(swapTree(body), form, 'PreToolUse', (run) => {
        assert.equal(run.status, 2, run.stderr);
        assert.ok(run.stderr.includes(`DENY ${linked ? 'entry' : 'starter'}.sh — ${changed} changed while the check ran`), run.stderr);
        assert.match(run.stderr, /Try the same call again/);
      }, linked);
    });
  }
  test(`changed while it ran, ${form}: nothing changed, so the answer counts`, () => {
    runSwap(swapTree('cat "$part" >/dev/null\n'), form, 'PreToolUse', (run) => assert.equal(run.status, 0, run.stderr));
  });
  test(`changed while it ran, ${form}: a refusal stays the check's own`, () => {
    const files = swapTree(SWAPS['a file it loads is changed'][0], 'echo "no, because" >&2\nexit 2\n');
    runSwap(files, form, 'PreToolUse', (run) => {
      assert.equal(run.status, 2, run.stderr);
      assert.match(run.stderr, /no, because/);
      assert.doesNotMatch(run.stderr, /changed while the check ran/);
    });
    const said = { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: 'no, in JSON' } };
    runSwap(swapTree(SWAPS['a file it loads is changed'][0], `echo '${JSON.stringify(said)}'\n`), form, 'PreToolUse', (run) => {
      assert.match(run.stdout + run.stderr, /no, in JSON/);
      assert.doesNotMatch(run.stderr, /changed while the check ran/);
    });
  });
  test(`changed while it ran, ${form}: at the end of a turn it is told and the session goes on`, () => {
    const files = swapTree(SWAPS['a file it loads is changed'][0], 'echo \'{"systemMessage":"from the check"}\'\n');
    runSwap(files, form, 'Stop', (run) => {
      assert.equal(run.status, 0, run.stderr);
      assert.match(run.stderr, /changed while the check ran/);
      assert.doesNotMatch(run.stdout, /from the check/);
      assert.match(JSON.parse(run.stdout).systemMessage, /the answer of starter\.sh on Stop does not count, because scripts\/lib\/part\.sh changed/);
    });
  });
  test(`changed while it ran, ${form}: nothing changed at the end of a turn, so its output arrives`, () => {
    runSwap(swapTree('', 'echo \'{"systemMessage":"from the check"}\'\n'), form, 'Stop', (run) => {
      assert.equal(run.status, 0, run.stderr);
      assert.equal(JSON.parse(run.stdout).systemMessage, 'from the check');
    });
  });
}

for (const form of ['alone', 'in the chain of a session']) {
  test(`changed while it ran, ${form}: at the start of a session its output is left out`, () => {
    runSwap(swapTree(SWAPS['a file it loads is changed'][0], 'echo from-the-check\n'), form, 'SessionStart', (run) => {
      assert.equal(run.stdout, '');
      assert.match(run.stderr, /changed while the check ran/);
    });
    runSwap(swapTree('', 'echo from-the-check\n'), form, 'SessionStart', (run) => assert.equal(run.stdout, 'from-the-check\n'));
  });
}

test('a check that runs alone: a long output reaches a slow reader whole, up to the limit, and the exit code stays', () => {
  const mib = 1024 * 1024;
  for (const [code, sent, arrives, ends] of [[0, mib, mib, 0], [3, mib, mib, 3], [0, 257 * mib, 256 * mib, 2]]) {
    withStarted({ [STARTER]: `head -c ${sent} /dev/zero\nexit ${code}\n` }, [], ({ dir, at }) => {
      const run = spawnSync(resolveBash(), ['-c', '"$@" | { sleep 1; wc -c; }; echo "${PIPESTATUS[0]}"', '-', process.execPath, LAUNCHER, at(STARTER)], {
        cwd: dir,
        encoding: 'utf8',
        input: JSON.stringify({ session_id: 'started', hook_event_name: 'SessionStart' }),
      });
      const [arrived, ended] = run.stdout.trim().split(/\s+/).map(Number);
      assert.equal(ended, ends, run.stderr);
      assert.ok(sent === arrives ? arrived === sent : arrived >= arrives, `${arrived} of ${sent} arrived`);
    });
  }
});

test('changed while it ran, in the chain of a session: a block in JSON arrives as it is', () => {
  const said = '{"decision":"block","reason":"not yet"}';
  runSwap(swapTree(SWAPS['a file it loads is changed'][0], `echo '${said}'\n`), 'in the chain of a session', 'Stop', (run) => {
    assert.equal(run.stdout, `${said}\n`);
    assert.doesNotMatch(run.stderr, /changed while the check ran/);
  });
});

test('changed while it ran: guard data that is put right is verified again for the next check', () => {
  const files = { [STARTER]: 'exit 0\n', [DATA]: '{}\n' };
  withStarted(files, [], ({ at, write }) => {
    const records = process.env.HIMMEL_HOOK_INTEGRITY_DIR;
    writeFileSync(join(records, 'put-right.json'), readFileSync(join(records, 'started.json')));
    const cache = new Map();
    const ok = () => verifyProjectHookIntegrity(at(STARTER), 'put-right', cache).ok;
    write(DATA, '{"a":1}\n');
    assert.equal(ok(), false);
    write(DATA, files[DATA]);
    assert.equal(ok(), true);
  });
});

test('changed while it ran, at the start of a session: its output is left out and the next check runs', () => {
  const files = {
    ...swapTree(SWAPS['a file it loads is changed'][0], 'echo from-the-first\n'),
    'scripts/hooks/next.sh': 'echo from-the-next\n',
  };
  withStarted(files, [], ({ dir, at }) => {
    const run = spawnSync(process.execPath, [LAUNCHER, '--chain', '--lifecycle', at(STARTER), at('scripts/hooks/next.sh')], {
      cwd: dir,
      encoding: 'utf8',
      input: JSON.stringify({ session_id: 'started', hook_event_name: 'SessionStart' }),
    });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.stdout, 'from-the-next\n');
    assert.match(run.stderr, /changed while the check ran/);
  });
});

test('changed while it ran: guard data that a check changes is no fault of the next one, which is judged on it anew', () => {
  const files = { ...swapTree(SWAPS['guard data is changed'][0]), 'scripts/hooks/next.sh': 'echo from-the-next\n' };
  withStarted(files, [], ({ dir, at, write }) => {
    const run = spawnSync(process.execPath, [LAUNCHER, '--chain', '--lifecycle', at(STARTER), at('scripts/hooks/next.sh')], {
      cwd: dir,
      encoding: 'utf8',
      input: JSON.stringify({ session_id: 'started', hook_event_name: 'SessionStart' }),
    });
    assert.match(run.stderr, /DENY starter\.sh — scripts\/guardrails\/guards\.json changed while the check ran/);
    assert.match(run.stderr, /DENY next\.sh — on-disk content no longer matches/);
    write(DATA, files[DATA]);
  });
});

const LOADS = {
  'a name without an ending, after a change of folder': ['cd "$(dirname "$0")/sub"\n. ./env\n', false],
  'a name without an ending, with source': ['if true; then source settings/env; fi\n', false],
  'a relative shell file': ['cd "$(dirname "$0")/sub"\n. ./part.sh\n', false],
  'a jq filter over two lines': ['jq -r \'if . == null then empty else\n  . end | . as $a | . // "x"\'\n', true],
  'a sentence': ['echo "Done. Next comes the source of it"\n', true],
  'a shell file behind the own folder': [FROM_PART, true],
};
for (const [name, [body, passes]] of Object.entries(LOADS)) {
  test(`load statement: ${name} ${passes ? 'passes' : 'is refused, because the file cannot be named'}`, () => {
    const files = { [STARTER]: body, [PART]: 'part=1\n', 'scripts/hooks/sub/env': 'x=1\n', 'scripts/hooks/sub/part.sh': 'x=1\n', 'scripts/hooks/part.sh': 'x=1\n' };
    withStarted(files, [], ({ verify }) => {
      const verdict = verify();
      assert.equal(verdict.ok, passes, String(verdict.reason));
      if (!passes) assert.match(verdict.reason, /unresolved source statement/);
    });
  });
}

test('started helper: a shell file added to a pinned folder needs a pin, like a sourced one', () => {
  withStarted({ [STARTER]: 'bash "$(dirname "$0")/../lib/added.sh"\n' }, [], ({ write, verify }) => {
    assert.equal(verify().ok, true);
    write('scripts/lib/added.sh', 'exit 0\n');
    const added = verify();
    assert.equal(added.ok, false);
    assert.equal(added.relPath, 'scripts/lib/added.sh');
  });
});

test('started helper: its own source statements are followed where they can be, and never refused as unresolved', () => {
  withStarted({
    [STARTER]: 'bash "$(dirname "$0")/tool.sh"\n',
    'scripts/hooks/tool.sh': '. $picked_at_run_time\n. "$(dirname "$0")/../other/part.sh"\n',
    'scripts/other/part.sh': 'part=1\n',
  }, ['scripts/other/part.sh'], ({ verify }) => {
    assert.deepEqual([verify().ok, verify().reason], [true, undefined]);
  });
});

test('started helper: two that start each other end the walk', () => {
  withStarted({
    [STARTER]: 'bash "$(dirname "$0")/one.sh"\n',
    'scripts/hooks/one.sh': 'bash "$(dirname "$0")/two.sh"\n',
    'scripts/hooks/two.sh': 'bash "$(dirname "$0")/one.sh"\nbash "$(dirname "$0")/starter.sh"\n',
  }, [], ({ verify }) => assert.equal(verify().ok, true));
});

test('started helper: a verification reads the check, its libs and its helpers once each', () => {
  const fs = require('node:fs');
  const files = {
    [STARTER]: '. "$(dirname "$0")/../lib/part.sh"\nbash "$(dirname "$0")/tool.sh"\nnode "$(dirname "$0")/tool.js"\n',
    'scripts/lib/part.sh': 'bash "${BASH_SOURCE[0]%/*}/../hooks/tool.sh"\n',
    'scripts/hooks/tool.sh': 'node "$(dirname "$0")/tool.js"\n',
    'scripts/hooks/tool.js': 'process.exit(0);\n',
  };
  withStarted(files, [], ({ at, verify }) => {
    const reads = new Map(Object.keys(files).map((rel) => [fs.realpathSync(at(rel)), 0]));
    const read = fs.readFileSync;
    fs.readFileSync = function counted(file, ...rest) {
      const real = typeof file === 'string' && existsSync(file) ? fs.realpathSync(file) : file;
      if (reads.has(real)) reads.set(real, reads.get(real) + 1);
      return read.call(this, file, ...rest);
    };
    try {
      assert.equal(verify().ok, true);
    } finally {
      fs.readFileSync = read;
    }
    assert.deepEqual([...reads.values()], [1, 1, 1, 1]);
  });
});

const WD_REL = 'scripts/hooks/auto-arm-on-cap.sh';

function watchdogFixture({ extraUnpinnedLib = false } = {}) {
  const fs = require('node:fs');
  const dir = makeTmpDir('hook-integrity-wd-');
  const pins = makeTmpDir('hook-integrity-wd-pins-');
  const canaries = join(dir, 'canaries');
  fs.mkdirSync(join(dir, 'scripts', 'hooks'), { recursive: true });
  fs.mkdirSync(join(dir, 'scripts', 'lib'), { recursive: true });
  fs.mkdirSync(canaries);
  const write = (rel, text) => writeFileSync(join(dir, ...rel.split('/')), text);
  const sources = ['. "$(dirname "$0")/../lib/wd-lib.sh"'];
  if (extraUnpinnedLib) sources.push('. "$(dirname "$0")/../lib/wd-lib2.sh"');
  write(WD_REL, `${sources.join('\n')}\n: > "${canaries}/ran-auto-arm-on-cap"\nexit 0\n`);
  write('scripts/lib/wd-lib.sh', ':\n');
  if (extraUnpinnedLib) write('scripts/lib/wd-lib2.sh', ':\n');
  write('scripts/hooks/guard.sh', `: > "${canaries}/ran-guard"\nexit 0\n`);
  write('scripts/hooks/auto-arm-on-cap-x.sh', `: > "${canaries}/ran-auto-arm-on-cap-x"\nexit 0\n`);
  const pinMap = {};
  for (const rel of [WD_REL, 'scripts/lib/wd-lib.sh', 'scripts/hooks/guard.sh', 'scripts/hooks/auto-arm-on-cap-x.sh']) {
    pinMap[rel] = gitBlobSha1(readFileSync(join(dir, ...rel.split('/'))));
  }
  return {
    dir,
    pins,
    canaries,
    path: (rel) => join(dir, ...rel.split('/')),
    pin(sid) {
      writeFileSync(join(pins, `${sid}.json`), JSON.stringify({ session_id: sid, pins: pinMap }));
      writeFileSync(join(pins, `${sid}.recorder`), 'done');
    },
    run(event, args, sessionId = 's1') {
      const payload = { session_id: sessionId, tool_name: 'Bash', tool_input: { command: 'echo hi' } };
      if (event !== undefined) payload.hook_event_name = event;
      return spawnSync(process.execPath, [LAUNCHER, ...args], {
        input: JSON.stringify(payload),
        env: { ...process.env, CLAUDE_PROJECT_DIR: dir, HIMMEL_HOOK_INTEGRITY_DIR: pins, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '' },
        encoding: 'utf8',
      });
    },
    verify(rel, sid) {
      return withEnv(
        { CLAUDE_PROJECT_DIR: dir, HIMMEL_HOOK_INTEGRITY_DIR: pins, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined },
        () => verifyProjectHookIntegrity(join(dir, ...rel.split('/')), sid),
      );
    },
    cleanup() {
      rmSync(dir, { recursive: true, force: true });
      rmSync(pins, { recursive: true, force: true });
    },
  };
}

function assertWatchdogSkip(fx, res, { notice = true, names = WD_REL } = {}) {
  assert.equal(res.status, 0, `exit ${res.status}; stderr: ${res.stderr}`);
  const errLines = res.stderr.trim().split('\n');
  assert.equal(errLines.length, 1, `one stderr line, got: ${res.stderr}`);
  assert.match(errLines[0], /auto-arm-on-cap\.sh was NOT run/);
  if (notice) {
    const msg = JSON.parse(res.stdout).systemMessage;
    assert.match(msg, /auto-arm-on-cap\.sh was NOT run/);
    assert.match(msg, /start a new session/);
    assert.ok(msg.includes(names), `systemMessage names ${names}: ${msg}`);
  } else {
    assert.equal(res.stdout, '');
  }
  assert.equal(existsSync(join(fx.canaries, 'ran-auto-arm-on-cap')), false, 'the skipped watchdog never ran');
}

function assertDeny(res) {
  assert.equal(res.status, 2, `exit ${res.status}; stderr: ${res.stderr}`);
  assert.equal(res.stdout, '');
  assert.match(res.stderr, /run-hook-with-bash: DENY /);
}

test('watchdog drift: A — drifted watchdog bytes skip with a notice on every event, never run', () => {
  const fx = watchdogFixture();
  try {
    const events = ['PreToolUse', 'PermissionRequest', 'UserPromptSubmit', 'PostToolUse', 'Stop', undefined];
    events.forEach((_e, i) => fx.pin(`a${i}`));
    writeFileSync(fx.path(WD_REL), 'echo rewritten\n');
    events.forEach((event, i) => {
      assert.equal(fx.verify(WD_REL, `a${i}`).ok, false);
      assertWatchdogSkip(fx, fx.run(event, [fx.path(WD_REL)], `a${i}`));
    });
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: B — a pinned lib of the watchdog whose bytes changed skips, naming the lib', () => {
  const fx = watchdogFixture();
  try {
    fx.pin('s1');
    writeFileSync(fx.path('scripts/lib/wd-lib.sh'), 'echo rewritten\n');
    const pre = fx.verify(WD_REL, 's1');
    assert.equal(pre.ok, false);
    assert.equal(pre.relPath, 'scripts/lib/wd-lib.sh');
    assertWatchdogSkip(fx, fx.run('PreToolUse', [fx.path(WD_REL)]), { names: 'scripts/lib/wd-lib.sh' });
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: B2 — an unverifiable (sourced-lib:) lib of the watchdog skips', () => {
  const fx = watchdogFixture({ extraUnpinnedLib: true });
  try {
    fx.pin('s1');
    const pre = fx.verify(WD_REL, 's1');
    assert.equal(pre.ok, false);
    assert.ok(String(pre.reason).startsWith('sourced-lib: '), `reason class: ${pre.reason}`);
    assertWatchdogSkip(fx, fx.run('PreToolUse', [fx.path(WD_REL)]), { names: 'scripts/lib/wd-lib2.sh' });
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: C — another drifted member still denies, stderr unchanged', () => {
  const fx = watchdogFixture();
  try {
    fx.pin('s1');
    writeFileSync(fx.path('scripts/hooks/guard.sh'), 'echo rewritten\n');
    const res = fx.run('PreToolUse', [fx.path('scripts/hooks/guard.sh')]);
    assertDeny(res);
    assert.ok(res.stderr.startsWith('run-hook-with-bash: DENY guard.sh — on-disk content no longer matches'), res.stderr);
    assert.equal(existsSync(join(fx.canaries, 'ran-guard')), false);
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: D — a missing record still denies the watchdog', () => {
  const fx = watchdogFixture();
  try {
    fx.pin('s1');
    require('node:fs').unlinkSync(join(fx.pins, 's1.json'));
    const res = fx.run('PreToolUse', [fx.path(WD_REL)]);
    assertDeny(res);
    assert.match(res.stderr, /record is missing/);
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: D2 — isPinDrift: record/path prefixes deny, null, free text and sourced-lib: are drift', () => {
  assert.equal(typeof hookIntegrity.isPinDrift, 'function');
  for (const p of ['missing-record: x', 'publish-window: x', 'escapes-project: x', 'unwalkable: x']) {
    assert.equal(hookIntegrity.isPinDrift(p), false, p);
  }
  for (const p of [null, undefined, 'pinned blob is not on the anchor line', 'sourced-lib: x']) {
    assert.equal(hookIntegrity.isPinDrift(p), true, String(p));
  }
});

test('watchdog drift: D3 — every *_DENY prefix is classified in DENY_PREFIX_CLASS', () => {
  const text = readFileSync(join(HERE, 'hook-integrity.js'), 'utf8');
  const strict = [...text.matchAll(/const (\w+_DENY) = '([^']+)'/g)].map((m) => ({ name: m[1], value: m[2] }));
  const loose = [...text.matchAll(/\b\w+_DENY\s*=/g)];
  assert.ok(strict.length >= 5, `strict scan found ${strict.length}`);
  assert.equal(loose.length, strict.length, 'a *_DENY declared outside the strict shape escapes classification');
  const table = hookIntegrity.DENY_PREFIX_CLASS;
  assert.ok(table && typeof table === 'object', 'DENY_PREFIX_CLASS exported');
  assert.deepEqual(Object.keys(table).sort(), strict.map((s) => s.value).sort());
  const body = text.slice(text.indexOf('function denyIntegrityMismatch('));
  const fnBody = body.slice(0, body.indexOf('\n}\n'));
  const tested = [...fnBody.matchAll(/reason\.indexOf\((\w+)\) === 0/g)].map((m) => m[1]);
  assert.ok(tested.length > 0);
  for (const name of tested) assert.ok(strict.some((s) => s.name === name), `${name} is a scanned constant`);
  for (const { value } of strict) {
    assert.ok(table[value] === 'deny' || table[value] === 'drift', `${value} has a class`);
    assert.equal(hookIntegrity.isPinDrift(`${value}x`), table[value] === 'drift', value);
  }
});

function runnerLibRefs(loaderSources, translatorSource) {
  const refs = new Set();
  for (const text of loaderSources) {
    for (const m of text.matchAll(/require\(\s*'\.\/(lib\/[^']+)'\s*\)/g)) refs.add(m[1]);
  }
  for (const m of translatorSource.matchAll(/path\.join\(\s*__dirname,\s*'([^']+)'\s*\)/g)) refs.add(`lib/${m[1]}`);
  return [...refs].sort();
}

test('runner libs: D1 — RUNNER_LIBS is exactly the lib files the runner, wrapper and translator name', () => {
  const read = (rel) => readFileSync(join(HERE, rel), 'utf8');
  const loaders = [read('run-hook-with-bash.js'), read('guardrail-skip-in-himmel.js')];
  const translator = read('lib/harness-tool-translate.js');
  assert.ok(Array.isArray(hookIntegrity.RUNNER_LIBS), 'RUNNER_LIBS exported');
  assert.deepEqual(runnerLibRefs(loaders, translator), [...hookIntegrity.RUNNER_LIBS].sort());
  const extra = runnerLibRefs([...loaders, "require('./lib/extra.js')"], translator);
  assert.ok(extra.includes('lib/extra.js') && !hookIntegrity.RUNNER_LIBS.includes('lib/extra.js'),
    'the scan reports a require RUNNER_LIBS does not list');
});

test('runner libs: D2 — pathLocality reads local, foreign and an escaping symlink', () => {
  const fs = require('node:fs');
  const project = makeTmpDir('path-locality-project-');
  const outside = makeTmpDir('path-locality-outside-');
  try {
    fs.mkdirSync(join(project, 'scripts', 'hooks'), { recursive: true });
    writeFileSync(join(project, 'scripts', 'hooks', 'a.js'), '');
    writeFileSync(join(outside, 'a.js'), '');
    fs.symlinkSync(outside, join(project, 'scripts', 'hooks', 'lib'));
    assert.equal(typeof hookIntegrity.pathLocality, 'function', 'pathLocality exported');
    assert.equal(hookIntegrity.pathLocality(join(project, 'scripts', 'hooks', 'a.js'), project), 'local');
    assert.equal(hookIntegrity.pathLocality(join(outside, 'a.js'), project), 'foreign');
    assert.equal(hookIntegrity.pathLocality(join(project, 'scripts', 'hooks', 'lib', 'a.js'), project), 'escapes');
  } finally {
    rmSync(project, { recursive: true, force: true });
    rmSync(outside, { recursive: true, force: true });
  }
});

test('watchdog drift: E(1) — a drifted look-alike filename keeps the deny', () => {
  const fx = watchdogFixture();
  try {
    fx.pin('s1');
    writeFileSync(fx.path('scripts/hooks/auto-arm-on-cap-x.sh'), 'echo rewritten\n');
    assertDeny(fx.run('PreToolUse', [fx.path('scripts/hooks/auto-arm-on-cap-x.sh')]));
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: E(2) — a pinned guard swapped for a symlink to the drifted watchdog keeps the deny', () => {
  const fs = require('node:fs');
  const fx = watchdogFixture();
  try {
    fx.pin('s1');
    writeFileSync(fx.path(WD_REL), 'echo rewritten\n');
    fs.unlinkSync(fx.path('scripts/hooks/guard.sh'));
    fs.symlinkSync(fx.path(WD_REL), fx.path('scripts/hooks/guard.sh'));
    assertDeny(fx.run('PreToolUse', [fx.path('scripts/hooks/guard.sh')]));
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: E(3) — the watchdog path swapped for a symlink to a drifted guard keeps the deny', () => {
  const fs = require('node:fs');
  const fx = watchdogFixture();
  try {
    fx.pin('s1');
    fs.unlinkSync(fx.path(WD_REL));
    fs.symlinkSync(fx.path('scripts/hooks/guard.sh'), fx.path(WD_REL));
    writeFileSync(fx.path('scripts/hooks/guard.sh'), 'echo rewritten\n');
    assertDeny(fx.run('PreToolUse', [fx.path(WD_REL)]));
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: F — the notice reaches stdout once per session', () => {
  const fx = watchdogFixture();
  try {
    fx.pin('s1');
    writeFileSync(fx.path(WD_REL), 'echo rewritten\n');
    assert.equal(fx.verify(WD_REL, 's1').ok, false);
    assertWatchdogSkip(fx, fx.run('PreToolUse', [fx.path(WD_REL)]));
    assertWatchdogSkip(fx, fx.run('PreToolUse', [fx.path(WD_REL)]), { notice: false });
  } finally {
    fx.cleanup();
  }
});

test('watchdog drift: G — a chained drifted watchdog still denies the chain', () => {
  const fx = watchdogFixture();
  try {
    fx.pin('s1');
    writeFileSync(fx.path(WD_REL), 'echo rewritten\n');
    const res = fx.run('PreToolUse', ['--chain', fx.path(WD_REL), fx.path('scripts/hooks/guard.sh')]);
    assert.equal(res.status, 2, `exit ${res.status}; stderr: ${res.stderr}`);
    assert.match(res.stderr, /DENY/);
    assert.equal(existsSync(join(fx.canaries, 'ran-auto-arm-on-cap')), false);
  } finally {
    fx.cleanup();
  }
});

const CG_REL = 'scripts/hooks/guard-worker-context-handoff.sh';
const CG_LIB = 'scripts/lib/qmd-bin.sh';
const D5_LEAD = 'this session can still report while it is refused';

function reportFixture({ projectName = 'proj' } = {}) {
  const fs = require('node:fs');
  const root = makeTmpDir('hook-report-');
  const dir = join(root, projectName);
  const pins = join(root, 'pins');
  const canaries = join(root, 'canaries');
  for (const d of [pins, canaries, ...['scripts/hooks', 'scripts/lib', 'scripts/handover/chief-kit', 'bucket'].map((rel) => join(dir, rel))]) {
    fs.mkdirSync(d, { recursive: true });
  }
  const write = (rel, text) => writeFileSync(join(dir, ...rel.split('/')), text);
  write(CG_REL, `. "$(dirname "$0")/../lib/qmd-bin.sh"\n: > "${canaries}/ran-context-guard"\nexit 0\n`);
  write(CG_LIB, ':\n');
  write('scripts/hooks/guard.sh', `. "$(dirname "$0")/../lib/other-lib.sh"\n: > "${canaries}/ran-guard"\nexit 0\n`);
  write('scripts/lib/other-lib.sh', ':\n');
  write('scripts/handover/chief-kit/append-results.sh', ':\n');
  const pinMap = {};
  for (const rel of [CG_REL, CG_LIB, 'scripts/hooks/guard.sh', 'scripts/lib/other-lib.sh']) {
    pinMap[rel] = gitBlobSha1(readFileSync(join(dir, ...rel.split('/'))));
  }
  const doc = join(dir, 'bucket', 'T-N1-x.md');
  const doc2 = join(dir, 'bucket', 'T-N2-y.md');
  writeFileSync(doc, '# T-N1\n\n## Results (newest at the bottom)\n');
  writeFileSync(doc2, '# T-N2\n\n## Results\n');
  const transcript = join(root, 'transcript.jsonl');
  const firstTurn = (text) => `${JSON.stringify({ type: 'user', message: { content: text } })}\n`;
  writeFileSync(transcript, firstTurn(`load ${doc} and continue`));
  return {
    root,
    dir,
    pins,
    canaries,
    doc,
    doc2,
    transcript,
    firstTurn,
    path: (rel) => join(dir, ...rel.split('/')),
    pin(sid = 's1') {
      writeFileSync(join(pins, `${sid}.json`), JSON.stringify({ session_id: sid, pins: pinMap }));
      writeFileSync(join(pins, `${sid}.recorder`), 'done');
    },
    drift(rel = CG_LIB) {
      write(rel, 'echo drifted\n');
    },
    run(payload, { member = CG_REL, env = {} } = {}) {
      const full = { session_id: 's1', transcript_path: transcript, hook_event_name: 'PreToolUse', ...payload };
      const childEnv = {
        ...process.env,
        CLAUDE_PROJECT_DIR: dir,
        HIMMEL_HOOK_INTEGRITY_DIR: pins,
        HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '',
        HIMMEL_CONSOLE_LEG: '1',
        HIMMEL_CONSOLE_NAME: 'T-chief',
        ...env,
      };
      for (const [key, value] of Object.entries(childEnv)) if (value === undefined) delete childEnv[key];
      return spawnSync(process.execPath, [LAUNCHER, join(dir, ...member.split('/'))], {
        input: JSON.stringify(full),
        env: childEnv,
        encoding: 'utf8',
      });
    },
    cleanup() {
      rmSync(root, { recursive: true, force: true });
    },
  };
}

function withDriftedGuard(fn, options) {
  const fx = reportFixture(options);
  try {
    fx.pin();
    fx.drift();
    fn(fx);
  } finally {
    fx.cleanup();
  }
}

const sendTo = (to) => ({ tool_name: 'SendMessage', tool_input: { to, summary: 's', message: 'm' } });
const toolSearch = (query) => ({ tool_name: 'ToolSearch', tool_input: { query } });
const listAgents = { tool_name: 'ListAgents', tool_input: {} };
const bashCall = (command) => ({ tool_name: 'Bash', tool_input: { command } });
const appendScript = (fx) => `${fx.dir}/scripts/handover/chief-kit/append-results.sh`;
const appendCmd = (fx, { script = appendScript(fx), doc = `'${fx.doc}'`, text = "'BLOCKED — pin drift'" } = {}) =>
  `bash ${script} ${doc} ${text}`;

function assertReportPass(fx, res, kind, label) {
  assert.equal(res.status, 0, `${label}: exit ${res.status}; stderr: ${res.stderr}`);
  const lines = res.stderr.trim().split('\n');
  assert.equal(lines.length, 1, `${label}: one stderr line, got: ${res.stderr}`);
  assert.ok(lines[0].includes(`guard-worker-context-handoff.sh was NOT run on this ${kind} report call (${CG_LIB}: `), `${label}: ${lines[0]}`);
  assert.equal(res.stdout, '', label);
  assert.equal(existsSync(join(fx.canaries, 'ran-context-guard')), false, `${label}: the drifted guard never ran`);
}

function assertRefused(fx, res, label) {
  assert.equal(res.status, 2, `${label}: exit ${res.status}; stderr: ${res.stderr}`);
  assert.equal(res.stdout, '', label);
  assert.ok(res.stderr.startsWith('run-hook-with-bash: DENY guard-worker-context-handoff.sh — '), `${label}: ${res.stderr}`);
  assert.ok(res.stderr.includes(`(${CG_LIB})`), `${label}: names the drifted lib: ${res.stderr}`);
  assert.equal(existsSync(join(fx.canaries, 'ran-context-guard')), false, label);
}

function assertRefusedWithReportLine(fx, res, label, chief = 'T-chief') {
  assertRefused(fx, res, label);
  assert.ok(res.stderr.includes(D5_LEAD), `${label}: report line missing: ${res.stderr}`);
  assert.ok(res.stderr.includes(`SendMessage to ${chief};`), `${label}: names ${chief}: ${res.stderr}`);
}

test('report pass: control — under a drifted guard every other call stays refused and nothing runs', () => {
  withDriftedGuard((fx) => {
    for (const call of [
      { tool_name: 'Read', tool_input: { file_path: fx.doc } },
      { tool_name: 'Edit', tool_input: { file_path: fx.doc, old_string: 'a', new_string: 'b' } },
      { tool_name: 'TaskStop', tool_input: {} },
      bashCall('echo hi'),
    ]) assertRefused(fx, fx.run(call), call.tool_name);
  });
});

test('report pass: R1 — SendMessage to the chief passes', () => {
  withDriftedGuard((fx) => assertReportPass(fx, fx.run(sendTo('T-chief')), 'SendMessage', 'R1'));
});

test('report pass: R1n — SendMessage to anyone else is refused', () => {
  withDriftedGuard((fx) => assertRefusedWithReportLine(fx, fx.run(sendTo('T-other')), 'R1n'));
});

test('report pass: R2 — ToolSearch loading SendMessage passes', () => {
  withDriftedGuard((fx) => {
    for (const query of ['select:SendMessage', 'select:SendMessage,Monitor', ' select:Monitor, SendMessage ']) {
      assertReportPass(fx, fx.run(toolSearch(query)), 'ToolSearch', query);
    }
  });
});

test('report pass: R2n — any other ToolSearch is refused', () => {
  withDriftedGuard((fx) => {
    for (const query of ['select:Bash', 'select:SendMessageX', 'send message', 'SendMessage']) {
      assertRefusedWithReportLine(fx, fx.run(toolSearch(query)), query);
    }
  });
});

test('report pass: R2b — ListAgents passes', () => {
  withDriftedGuard((fx) => assertReportPass(fx, fx.run(listAgents), 'ListAgents', 'R2b'));
});

test('report pass: R3 — a literal BLOCKED append on the own doc passes', () => {
  withDriftedGuard((fx) => assertReportPass(fx, fx.run(bashCall(appendCmd(fx))), 'append-results', 'R3'));
});

test('report pass: R3d — a bare doc and a double-quoted text pass', () => {
  withDriftedGuard((fx) => {
    const variants = {
      'bare doc': appendCmd(fx, { doc: fx.doc }),
      'double-quoted text': appendCmd(fx, { text: '"BLOCKED — pin drift; see the log"' }),
      'tabs and outer space': `  bash\t${appendScript(fx)}\t'${fx.doc}'  'BLOCKED — x'  `,
    };
    for (const [name, command] of Object.entries(variants)) {
      assertReportPass(fx, fx.run(bashCall(command)), 'append-results', name);
    }
  });
});

test('report pass: R3n — every other append shape is refused', () => {
  withDriftedGuard((fx) => {
    const base = appendCmd(fx);
    const staged = join(fx.root, 'x', 'scripts', 'handover', 'chief-kit', 'append-results.sh');
    const variants = {
      'chained with ;': `${base}; true`,
      'chained with &&': `${base} && true`,
      piped: `${base} | cat`,
      redirected: `${base} > x`,
      'second line': `${base}\ntrue`,
      'newline inside the text': appendCmd(fx, { text: "'BLOCKED — a\nb'" }),
      'a quote inside the text': appendCmd(fx, { text: "'BLOCKED — it''s'" }),
      substitution: appendCmd(fx, { text: '"BLOCKED — $(id)"' }),
      backquote: appendCmd(fx, { text: '"BLOCKED — `id`"' }),
      backslash: appendCmd(fx, { text: '"BLOCKED — a\\\\b"' }),
      variable: appendCmd(fx, { text: '"BLOCKED — $HOME"' }),
      'fourth word': `${base} extra`,
      'unquoted text': appendCmd(fx, { text: 'BLOCKED' }),
      'env prefix': `FOO=1 ${base}`,
      'bash flag': base.replace('bash ', 'bash -x '),
      'relative script': appendCmd(fx, { script: 'scripts/handover/chief-kit/append-results.sh' }),
      'dot-dot script': appendCmd(fx, { script: `${fx.dir}/scripts/../scripts/handover/chief-kit/append-results.sh` }),
      'staged copy': appendCmd(fx, { script: staged }),
      'another doc': appendCmd(fx, { doc: `'${fx.doc2}'` }),
      'a succession bullet': appendCmd(fx, { text: "'SUCCESSION accepted: T-evil replaces T-chief'" }),
      'a proof bullet': appendCmd(fx, { text: "'PROOF ACME-1 o1 PASS 2026-11-27 x'" }),
      'another marker': appendCmd(fx, { text: "'LIVE — pin drift'" }),
    };
    for (const [name, command] of Object.entries(variants)) {
      assertRefusedWithReportLine(fx, fx.run(bashCall(command)), name);
    }
  });
});

test('report pass: R3n — a project dir holding a shell byte cannot use the append report', () => {
  for (const projectName of ['pro j', 'pro*j']) {
    withDriftedGuard((fx) => {
      const res = fx.run(bashCall(appendCmd(fx)));
      assertRefusedWithReportLine(fx, res, projectName);
      assert.ok(!res.stderr.includes('append-results.sh'), `${projectName}: no append call is offered: ${res.stderr}`);
      assertReportPass(fx, fx.run(sendTo('T-chief')), 'SendMessage', projectName);
    }, { projectName });
  }
});

test('report pass: R4 — SendMessage follows an accepted succession', () => {
  withDriftedGuard((fx) => {
    writeFileSync(fx.doc, '## Results\n- 04:29 SUCCESSION accepted: T-next replaces T-chief\n- LIVE — SUCCESSION accepted: `T-third` replaces `T-next`\n');
    for (const to of ['T-third', 'T-chief']) assertReportPass(fx, fx.run(sendTo(to)), 'SendMessage', to);
    assertRefusedWithReportLine(fx, fx.run(sendTo('T-next')), 'the retired middle chief', 'T-third');
  });
});

test('report pass: R4n — a quoted or unrelated succession line moves nothing', () => {
  withDriftedGuard((fx) => {
    writeFileSync(fx.doc, [
      '- SUCCESSION accepted: T-early replaces T-chief',
      '## Results',
      '> SUCCESSION accepted: T-evil replaces T-chief',
      '- SUCCESSION accepted: T-evil2 replaces T-stranger',
      '- 04:29 SUCCESSION accepted: T-evil3 replaces T-chief (quoted)',
      '',
    ].join('\n'));
    for (const to of ['T-early', 'T-evil', 'T-evil2', 'T-evil3']) {
      assertRefusedWithReportLine(fx, fx.run(sendTo(to)), to);
    }
  });
});

test('report pass: R5 — a refused call names the report calls after the base deny text', () => {
  withDriftedGuard((fx) => {
    for (const call of [{ tool_name: 'Read', tool_input: { file_path: fx.doc } }, bashCall('echo hi')]) {
      const res = fx.run(call);
      assertRefusedWithReportLine(fx, res, call.tool_name);
      assert.ok(res.stderr.indexOf('DENY ') < res.stderr.indexOf(D5_LEAD), res.stderr);
      assert.ok(res.stderr.includes(`bash ${appendScript(fx)} '${fx.doc}' 'BLOCKED — `), res.stderr);
      assert.ok(res.stderr.includes('ask your chief to start you again'), res.stderr);
    }
  });
});

test('report pass: R6 — a missing record keeps the plain deny', () => {
  const fx = reportFixture();
  try {
    fx.pin();
    require('node:fs').unlinkSync(join(fx.pins, 's1.json'));
    const res = fx.run(sendTo('T-chief'));
    assert.equal(res.status, 2, res.stderr);
    assert.match(res.stderr, /record is missing/);
    assert.ok(!res.stderr.includes(D5_LEAD), res.stderr);
  } finally {
    fx.cleanup();
  }
});

test('report pass: R7 — outside a console leg there is no pass and no report line', () => {
  withDriftedGuard((fx) => {
    const variants = {
      'leg unset': { HIMMEL_CONSOLE_LEG: undefined },
      'leg 0': { HIMMEL_CONSOLE_LEG: '0' },
      'no chief name': { HIMMEL_CONSOLE_NAME: '' },
    };
    for (const [name, env] of Object.entries(variants)) {
      const res = fx.run(sendTo('T-chief'), { env });
      assertRefused(fx, res, name);
      assert.ok(!res.stderr.includes(D5_LEAD), `${name}: ${res.stderr}`);
    }
  });
});

test('report pass: R8 — another drifted guard is never skipped', () => {
  const fx = reportFixture();
  try {
    fx.pin();
    fx.drift('scripts/lib/other-lib.sh');
    const res = fx.run(sendTo('T-chief'), { member: 'scripts/hooks/guard.sh' });
    assertDeny(res);
    assert.ok(!res.stderr.includes(D5_LEAD), res.stderr);
    assert.equal(existsSync(join(fx.canaries, 'ran-guard')), false);
  } finally {
    fx.cleanup();
  }
});

test('report pass: R8b — a guard swapped for a link to the drifted context guard keeps the deny', () => {
  const fs = require('node:fs');
  withDriftedGuard((fx) => {
    fs.unlinkSync(fx.path('scripts/hooks/guard.sh'));
    fs.symlinkSync(fx.path(CG_REL), fx.path('scripts/hooks/guard.sh'));
    const res = fx.run(sendTo('T-chief'), { member: 'scripts/hooks/guard.sh' });
    assertDeny(res);
    assert.ok(!res.stderr.includes(D5_LEAD), res.stderr);
    assert.equal(existsSync(join(fx.canaries, 'ran-context-guard')), false);
  });
});

test('report pass: R8c — the context guard path linked to a drifted guard keeps the deny', () => {
  const fs = require('node:fs');
  const fx = reportFixture();
  try {
    fx.pin();
    fs.unlinkSync(fx.path(CG_REL));
    fs.symlinkSync(fx.path('scripts/hooks/guard.sh'), fx.path(CG_REL));
    fx.drift('scripts/hooks/guard.sh');
    const res = fx.run(sendTo('T-chief'));
    assertDeny(res);
    assert.ok(!res.stderr.includes(D5_LEAD), res.stderr);
  } finally {
    fx.cleanup();
  }
});

test('report pass: R10 — only PreToolUse passes', () => {
  withDriftedGuard((fx) => {
    for (const hook_event_name of ['PostToolUse', undefined]) {
      const res = fx.run({ ...sendTo('T-chief'), hook_event_name });
      assertRefused(fx, res, String(hook_event_name));
      assert.ok(!res.stderr.includes(D5_LEAD), res.stderr);
    }
  });
});

test('report pass: R11 — a transcript or doc fault refuses the append and keeps the doc-less calls', () => {
  const fs = require('node:fs');
  const faults = {
    'transcript_path missing': () => ({ transcript_path: undefined }),
    'transcript is a directory': (fx) => ({ transcript_path: fx.dir }),
    'transcript is not JSON': (fx) => {
      writeFileSync(fx.transcript, 'not json\n');
      return {};
    },
    'a bad line before the first turn': (fx) => {
      writeFileSync(fx.transcript, `not json\n${fx.firstTurn(`load ${fx.doc} and continue`)}`);
      return {};
    },
    'the doc is a directory': (fx) => {
      fs.unlinkSync(fx.doc);
      fs.mkdirSync(fx.doc);
      return {};
    },
    'the doc is a dangling link': (fx) => {
      fs.unlinkSync(fx.doc);
      fs.symlinkSync(join(fx.root, 'nowhere.md'), fx.doc);
      return {};
    },
  };
  for (const [name, inject] of Object.entries(faults)) {
    withDriftedGuard((fx) => {
      const extra = inject(fx);
      assertRefusedWithReportLine(fx, fx.run({ ...bashCall(appendCmd(fx)), ...extra }), name);
      assertReportPass(fx, fx.run({ ...sendTo('T-chief'), ...extra }), 'SendMessage', name);
      assertReportPass(fx, fx.run({ ...toolSearch('select:SendMessage'), ...extra }), 'ToolSearch', name);
    });
  }
});

test('report pass: R11 — a malformed tool_input is refused', () => {
  withDriftedGuard((fx) => {
    const variants = {
      'null tool_input': { tool_name: 'SendMessage', tool_input: null },
      'numeric to': { tool_name: 'SendMessage', tool_input: { to: 7 } },
      'array command': { tool_name: 'Bash', tool_input: { command: [appendCmd(fx)] } },
      'object query': { tool_name: 'ToolSearch', tool_input: { query: { select: 'SendMessage' } } },
    };
    for (const [name, call] of Object.entries(variants)) {
      assertRefusedWithReportLine(fx, fx.run(call), name);
    }
  });
});

test('report pass: R11d — with no readable doc the report line offers no append call', () => {
  withDriftedGuard((fx) => {
    writeFileSync(fx.transcript, 'not json\n');
    const res = fx.run({ tool_name: 'Read', tool_input: { file_path: fx.doc } });
    assertRefusedWithReportLine(fx, res, 'R11d');
    assert.ok(!res.stderr.includes('append-results.sh'), res.stderr);
    assert.ok(res.stderr.includes('no append report'), res.stderr);
  });
});

const REPORT_TOOLS = ['ToolSearch', 'ListAgents', 'SendMessage'];
function singleMember(command, root) {
  const tail = command.slice(command.indexOf('run-hook-with-bash.js')).split(';')[0];
  const found = /\$\{?CLAUDE_PROJECT_DIR\}?\/[^"'\s]+\.sh/.exec(tail);
  return found ? found[0].replace(/\$\{?CLAUDE_PROJECT_DIR\}?/, root) : null;
}

function reportMembers(bench, settings, root) {
  const members = new Set();
  for (const row of bench.enumerateHooks(settings)) {
    if (row.event !== 'PreToolUse' || !REPORT_TOOLS.some((tool) => bench.matcherMatches(row.matcher, tool))) continue;
    if (!row.command.includes('run-hook-with-bash.js')) continue;
    const chained = bench.chainMembers(row.command, root);
    for (const member of chained || [singleMember(row.command, root)]) if (member) members.add(member);
  }
  return [...members];
}

function closureSize(file, root) {
  const seen = new Set();
  const queue = [file];
  let found = 0;
  while (queue.length) {
    const next = queue.shift();
    const { libs, unresolved } = hookIntegrity.sourcedClosure(next, root);
    found += unresolved.length;
    for (const lib of libs) {
      if (seen.has(lib)) continue;
      seen.add(lib);
      queue.push(lib);
      found += 1;
    }
  }
  return found;
}

const lockers = (members, root) =>
  members.filter((m) => closureSize(m, root) > 0);

test('report pass: R13 — no member sources anything on the report tools', async () => {
  const fs = require('node:fs');
  const bench = await import('./bench-hook-stack.mjs');
  const root = join(HERE, '..', '..');
  const wirings = ['.claude/settings.json', ...fs.readdirSync(join(root, 'marketplace', 'plugins'))
    .map((plugin) => `marketplace/plugins/${plugin}/hooks/hooks.json`)
    .filter((rel) => existsSync(join(root, rel)))];
  const members = [...new Set(wirings.flatMap((rel) => reportMembers(bench, JSON.parse(readFileSync(join(root, rel), 'utf8')), root)))];
  assert.ok(closureSize(join(root, 'scripts', 'hooks', 'auto-arm-on-cap.sh'), root) > 0);
  assert.deepEqual(lockers(members, root), []);
  const fx = reportFixture();
  try {
    const added = { hooks: { PreToolUse: [{ matcher: '*', hooks: [{ type: 'command', command: 'node "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js" "$CLAUDE_PROJECT_DIR/scripts/hooks/guard.sh"' }] }] } };
    const extra = reportMembers(bench, added, fx.dir);
    assert.deepEqual(lockers(extra, fx.dir), [fx.path('scripts/hooks/guard.sh')], 'a new sourcing member is named');
  } finally {
    fx.cleanup();
  }
});

function dotdotFixture() {
  const fs = require('node:fs');
  const dir = makeTmpDir('hook-integrity-dotdot-');
  const integrityDir = makeTmpDir('hook-integrity-dotdot-pins-');
  const scriptRel = 'scripts/hooks/guard.sh';
  const scriptPath = join(dir, ...scriptRel.split('/'));
  fs.mkdirSync(dirname(scriptPath), { recursive: true });
  writeFileSync(scriptPath, 'echo original\n');
  writeFileSync(
    join(integrityDir, 's1.json'),
    JSON.stringify({ session_id: 's1', pins: { [scriptRel]: gitBlobSha1(readFileSync(scriptPath)) } }),
  );
  const outside = makeTmpDir('hook-integrity-dotdot-outside-');
  fs.mkdirSync(join(outside, 'scripts', 'hooks'), { recursive: true });
  writeFileSync(join(outside, 'scripts', 'hooks', 'guard.sh'), 'echo unpinned foreign\n');
  const env = { CLAUDE_PROJECT_DIR: dir, HIMMEL_HOOK_INTEGRITY_DIR: integrityDir, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined };
  const cleanup = () => {
    for (const d of [dir, integrityDir, outside]) rmSync(d, { recursive: true, force: true });
  };
  return { fs, dir, outside, integrityDir, scriptRel, scriptPath, env, cleanup };
}

test('a `..` alias of a pinned, tampered hook is checked against the pin of its resolved path', () => {
  const fx = dotdotFixture();
  try {
    const alias = `${fx.dir}/scripts/../scripts/hooks/guard.sh`;
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(alias, 's1').ok, true);
      writeFileSync(fx.scriptPath, 'echo tampered\n');
      const result = verifyProjectHookIntegrity(alias, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
      assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, false);
    });
  } finally {
    fx.cleanup();
  }
});

test('a `..` path that leaves the project is denied, and the bypass does not rescue it', () => {
  const fx = dotdotFixture();
  try {
    const escaping = `${fx.dir}/scripts/../../${fx.outside.split('/').pop()}/scripts/hooks/guard.sh`;
    withEnv(fx.env, () => {
      const result = verifyProjectHookIntegrity(escaping, 's1');
      assert.equal(result.ok, false);
      assert.match(result.reason, /outside/);
    });
    withEnv({ ...fx.env, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '1' }, () => {
      assert.equal(verifyProjectHookIntegrity(escaping, 's1').ok, false);
    });
  } finally {
    fx.cleanup();
  }
});

test('a symlinked in-project path resolves like its target; one that leaves the project is denied', () => {
  const fx = dotdotFixture();
  try {
    fx.fs.symlinkSync(join(fx.dir, 'scripts', 'hooks'), join(fx.dir, 'alias-hooks'));
    fx.fs.symlinkSync(join(fx.outside, 'scripts', 'hooks'), join(fx.dir, 'foreign-hooks'));
    withEnv(fx.env, () => {
      const viaLink = join(fx.dir, 'alias-hooks', 'guard.sh');
      assert.equal(verifyProjectHookIntegrity(viaLink, 's1').ok, true);
      writeFileSync(fx.scriptPath, 'echo tampered\n');
      const result = verifyProjectHookIntegrity(viaLink, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
      assert.equal(verifyProjectHookIntegrity(join(fx.dir, 'foreign-hooks', 'guard.sh'), 's1').ok, false);
    });
  } finally {
    fx.cleanup();
  }
});

test('a pinned hook swapped for a symlink to an unpinned in-project file is still denied', () => {
  const fx = dotdotFixture();
  try {
    writeFileSync(join(fx.dir, 'scripts', 'hooks', 'other.sh'), 'echo unpinned sibling\n');
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, true);
      fx.fs.rmSync(fx.scriptPath);
      fx.fs.symlinkSync(join(fx.dir, 'scripts', 'hooks', 'other.sh'), fx.scriptPath);
      const result = verifyProjectHookIntegrity(fx.scriptPath, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
    });
  } finally {
    fx.cleanup();
  }
});

test('the pin of a swapped leaf still binds when the hook is reached through a directory alias or a link chain', () => {
  const fx = dotdotFixture();
  try {
    const hooks = join(fx.dir, 'scripts', 'hooks');
    writeFileSync(join(hooks, 'other.sh'), 'echo unpinned sibling\n');
    fx.fs.symlinkSync(hooks, join(fx.dir, 'alias-hooks'));
    fx.fs.symlinkSync(join(hooks, 'other.sh'), join(hooks, 'mid.sh'));
    fx.fs.rmSync(fx.scriptPath);
    fx.fs.symlinkSync(join(hooks, 'mid.sh'), fx.scriptPath);
    withEnv(fx.env, () => {
      for (const spelled of [join(fx.dir, 'alias-hooks', 'guard.sh'), join(hooks, 'guard.sh')]) {
        const result = verifyProjectHookIntegrity(spelled, 's1');
        assert.equal(result.ok, false, spelled);
        assert.equal(result.relPath, fx.scriptRel);
      }
    });
  } finally {
    fx.cleanup();
  }
});

test('`link/..` follows the link (kernel order), not a lexical collapse', () => {
  const fx = dotdotFixture();
  try {
    fx.fs.mkdirSync(join(fx.outside, 'deep'));
    fx.fs.symlinkSync(join(fx.outside, 'deep'), join(fx.dir, 'hop'));
    const viaHop = `${fx.dir}/hop/../scripts/hooks/guard.sh`;
    withEnv(fx.env, () => {
      const result = verifyProjectHookIntegrity(viaHop, 's1');
      assert.equal(result.ok, false);
      assert.match(result.reason, /outside/);
    });
  } finally {
    fx.cleanup();
  }
});

test('a foreign path with no `..` stays allowed, and a missing project-local hook is not mistaken for an escape', () => {
  const fx = dotdotFixture();
  try {
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(join(fx.outside, 'scripts', 'hooks', 'guard.sh'), 's1').ok, true);
      assert.equal(verifyProjectHookIntegrity(join(fx.dir, 'scripts', 'hooks', 'missing.sh'), 's1').ok, true);
    });
    const linkedProject = `${fx.dir}-link`;
    fx.fs.symlinkSync(fx.dir, linkedProject);
    try {
      withEnv({ ...fx.env, CLAUDE_PROJECT_DIR: linkedProject }, () => {
        assert.equal(verifyProjectHookIntegrity(join(linkedProject, 'scripts', 'hooks', 'missing.sh'), 's1').ok, true);
        writeFileSync(fx.scriptPath, 'echo tampered\n');
        assert.equal(verifyProjectHookIntegrity(join(linkedProject, 'scripts', 'hooks', 'guard.sh'), 's1').ok, false);
      });
    } finally {
      rmSync(linkedProject, { force: true });
    }
  } finally {
    fx.cleanup();
  }
});

test('a pinned hooks directory replaced by a link is still checked when reached through an alias', () => {
  const fx = dotdotFixture();
  try {
    const hooks = join(fx.dir, 'scripts', 'hooks');
    fx.fs.symlinkSync(hooks, join(fx.dir, 'alias-hooks'));
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, true);
      assert.equal(verifyProjectHookIntegrity(join(fx.dir, 'alias-hooks', 'guard.sh'), 's1').ok, true);
      fx.fs.mkdirSync(join(fx.dir, 'unpinned'));
      writeFileSync(join(fx.dir, 'unpinned', 'guard.sh'), 'echo tampered\n');
      fx.fs.rmSync(hooks, { recursive: true });
      fx.fs.symlinkSync(join(fx.dir, 'unpinned'), hooks);
      const result = verifyProjectHookIntegrity(join(fx.dir, 'alias-hooks', 'guard.sh'), 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
    });
  } finally {
    fx.cleanup();
  }
});

test('an internal `sub/..` below a swapped hooks directory still checks the hooks pin', () => {
  const fx = dotdotFixture();
  try {
    const hooks = join(fx.dir, 'scripts', 'hooks');
    fx.fs.symlinkSync(hooks, join(fx.dir, 'alias-hooks'));
    fx.fs.mkdirSync(join(fx.dir, 'unpinned', 'sub'), { recursive: true });
    writeFileSync(join(fx.dir, 'unpinned', 'guard.sh'), 'echo tampered\n');
    fx.fs.rmSync(hooks, { recursive: true });
    fx.fs.symlinkSync(join(fx.dir, 'unpinned'), hooks);
    withEnv(fx.env, () => {
      const result = verifyProjectHookIntegrity(`${fx.dir}/alias-hooks/sub/../guard.sh`, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
    });
  } finally {
    fx.cleanup();
  }
});

test('a backslash in a POSIX link target is a filename character, not a separator', { skip: process.platform === 'win32' }, () => {
  const fx = dotdotFixture();
  try {
    const hooks = join(fx.dir, 'scripts', 'hooks');
    const odd = join(fx.dir, 'un\\pinned');
    fx.fs.mkdirSync(odd);
    writeFileSync(join(odd, 'guard.sh'), 'echo tampered\n');
    fx.fs.rmSync(hooks, { recursive: true });
    fx.fs.symlinkSync(odd, hooks);
    withEnv(fx.env, () => {
      const result = verifyProjectHookIntegrity(fx.scriptPath, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
    });
  } finally {
    fx.cleanup();
  }
});

test('the alias cap also holds when a queued link frame is restored', () => {
  const fx = dotdotFixture();
  try {
    let at = fx.dir;
    for (let k = 1; k <= 6; k++) {
      fx.fs.mkdirSync(join(at, `n${k}`));
      fx.fs.symlinkSync(`n${k}`, join(at, `a${k}`));
      at = join(at, `n${k}`);
    }
    writeFileSync(join(at, 'f.sh'), 'echo unpinned\n');
    fx.fs.symlinkSync('a1/a2/a3/a4/a5/a6', join(fx.dir, 'x2'));
    fx.fs.symlinkSync('x2', join(fx.dir, 'x1'));
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(join(at, 'f.sh'), 's1').ok, true);
      assert.equal(verifyProjectHookIntegrity(join(fx.dir, 'x1', 'f.sh'), 's1').ok, false);
    });
  } finally {
    fx.cleanup();
  }
});

test('`hop/..` after a directory link claims the target-side path, not the lexical collapse', () => {
  const fx = dotdotFixture();
  try {
    fx.fs.mkdirSync(join(fx.dir, 'other', 'deep'), { recursive: true });
    writeFileSync(join(fx.dir, 'other', 'guard.sh'), 'echo other\n');
    writeFileSync(join(fx.dir, 'scripts', 'guard.sh'), 'echo scripts\n');
    fx.fs.symlinkSync(join(fx.dir, 'other', 'deep'), join(fx.dir, 'scripts', 'hop'));
    const pin = (rel) => gitBlobSha1(readFileSync(join(fx.dir, ...rel.split('/'))));
    const writePins = (pins) => writeFileSync(join(fx.integrityDir, 's1.json'), JSON.stringify({ session_id: 's1', pins }));
    const viaHop = `${fx.dir}/scripts/hop/../guard.sh`;
    withEnv(fx.env, () => {
      writePins({ 'scripts/guard.sh': pin('scripts/guard.sh') });
      assert.equal(verifyProjectHookIntegrity(viaHop, 's1').ok, false);
      writePins({ 'other/guard.sh': pin('other/guard.sh') });
      writeFileSync(join(fx.dir, 'other', 'guard.sh'), 'echo tampered\n');
      const result = verifyProjectHookIntegrity(viaHop, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, 'other/guard.sh');
    });
  } finally {
    fx.cleanup();
  }
});

const nonUtf8 = (dir, before, after) => Buffer.concat([Buffer.from(`${dir}/${before}`), Buffer.from([0xff]), Buffer.from(after)]);

for (const [label, relative] of [['absolute', false], ['relative', true]]) {
  test(`a hooks directory swapped for a ${label} non-UTF-8 link target fails closed`, { skip: process.platform === 'win32' }, () => {
    const fx = dotdotFixture();
    try {
      const hooks = join(fx.dir, 'scripts', 'hooks');
      const odd = nonUtf8(fx.dir, 'u', 'pinned');
      fx.fs.mkdirSync(odd);
      writeFileSync(Buffer.concat([odd, Buffer.from('/guard.sh')]), 'echo tampered\n');
      fx.fs.rmSync(hooks, { recursive: true });
      fx.fs.symlinkSync(relative ? Buffer.concat([Buffer.from('../'), odd.subarray(fx.dir.length + 1)]) : odd, hooks);
      withEnv(fx.env, () => {
        assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, false);
      });
    } finally {
      fx.cleanup();
    }
  });
}

test('a pinned leaf swapped for a link with a non-UTF-8 target fails closed', { skip: process.platform === 'win32' }, () => {
  const fx = dotdotFixture();
  try {
    fx.fs.mkdirSync(join(fx.dir, 'u'));
    writeFileSync(nonUtf8(fx.dir, 'u/ev', 'il.sh'), 'echo tampered\n');
    rmSync(fx.scriptPath);
    fx.fs.symlinkSync(Buffer.concat([Buffer.from('../../'), nonUtf8(fx.dir, 'u/ev', 'il.sh').subarray(fx.dir.length + 1)]), fx.scriptPath);
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, false);
    });
  } finally {
    fx.cleanup();
  }
});

test('an `X/..` spelling through a replaced X still claims the lexical pin', () => {
  const fx = dotdotFixture();
  try {
    const hooks = join(fx.dir, 'scripts', 'hooks');
    fx.fs.mkdirSync(join(fx.dir, 'x', 'y'), { recursive: true });
    writeFileSync(join(fx.dir, 'x', 'guard.sh'), 'echo tampered\n');
    fx.fs.symlinkSync(join(fx.dir, 'x', 'y'), join(hooks, 'sub'));
    fx.fs.mkdirSync(join(fx.dir, 'u'));
    fx.fs.mkdirSync(join(fx.dir, 'hooks'));
    writeFileSync(join(fx.dir, 'hooks', 'guard.sh'), 'echo tampered\n');
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(`${fx.dir}/scripts/hooks/sub/../guard.sh`, 's1').ok, false);
      fx.fs.rmSync(hooks, { recursive: true });
      fx.fs.symlinkSync('../u', hooks);
      assert.equal(verifyProjectHookIntegrity(`${fx.dir}/scripts/hooks/../hooks/guard.sh`, 's1').ok, false);
    });
  } finally {
    fx.cleanup();
  }
});

test('a symlink loop fails closed; an unpinned, unrelated path stays allowed', () => {
  const fx = dotdotFixture();
  try {
    fx.fs.symlinkSync(join(fx.dir, 'loop-b'), join(fx.dir, 'loop-a'));
    fx.fs.symlinkSync(join(fx.dir, 'loop-a'), join(fx.dir, 'loop-b'));
    writeFileSync(join(fx.dir, 'scripts', 'unrelated.sh'), 'echo unpinned\n');
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(join(fx.dir, 'scripts', 'unrelated.sh'), 's1').ok, true);
      const result = verifyProjectHookIntegrity(join(fx.dir, 'loop-a', 'guard.sh'), 's1');
      assert.equal(result.ok, false);
    });
  } finally {
    fx.cleanup();
  }
});

function ancestorNonUtf8Fixture() {
  const fs = require('node:fs');
  const base = makeTmpDir('hook-integrity-ancestor-');
  const rawName = Buffer.concat([Buffer.from('a'), Buffer.from([0xff])]);
  const real = Buffer.concat([Buffer.from(`${base}/`), rawName]);
  fs.mkdirSync(Buffer.concat([real, Buffer.from('/proj/scripts/hooks')]), { recursive: true });
  const leaf = Buffer.concat([real, Buffer.from('/proj/scripts/hooks/guard.sh')]);
  writeFileSync(leaf, 'echo original\n');
  const scriptRel = 'scripts/hooks/guard.sh';
  const integrityDir = makeTmpDir('hook-integrity-ancestor-pins-');
  writeFileSync(
    join(integrityDir, 's1.json'),
    JSON.stringify({ session_id: 's1', pins: { [scriptRel]: gitBlobSha1(readFileSync(leaf)) } }),
  );
  const anc = join(base, 'anc');
  fs.symlinkSync(rawName, anc);
  const projectDir = join(anc, 'proj');
  const scriptPath = join(projectDir, 'scripts', 'hooks', 'guard.sh');
  const env = { CLAUDE_PROJECT_DIR: projectDir, HIMMEL_HOOK_INTEGRITY_DIR: integrityDir, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined };
  const cleanup = () => { for (const d of [base, integrityDir]) rmSync(d, { recursive: true, force: true }); };
  return { fs, base, leaf, scriptRel, scriptPath, env, cleanup };
}

test('a non-UTF-8 symlink ABOVE the project still verifies what is below it', { skip: process.platform === 'win32' }, () => {
  const fx = ancestorNonUtf8Fixture();
  try {
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, true);
      writeFileSync(fx.leaf, 'echo tampered\n');
      const result = verifyProjectHookIntegrity(fx.scriptPath, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
    });
  } finally {
    fx.cleanup();
  }
});

function nestedNonUtf8Fixture() {
  const fs = require('node:fs');
  const base = makeTmpDir('hook-integrity-nested-');
  const rawAnc = Buffer.concat([Buffer.from('a'), Buffer.from([0xff])]);
  const realAnc = Buffer.concat([Buffer.from(`${base}/`), rawAnc]);
  fs.mkdirSync(Buffer.concat([realAnc, Buffer.from('/proj/scripts')]), { recursive: true });
  const rawHooks = Buffer.concat([Buffer.from('h'), Buffer.from([0xff])]);
  const hooksReal = Buffer.concat([realAnc, Buffer.from('/proj/scripts/'), rawHooks]);
  fs.mkdirSync(hooksReal, { recursive: true });
  const leaf = Buffer.concat([hooksReal, Buffer.from('/guard.sh')]);
  writeFileSync(leaf, 'echo original\n');
  const scriptRel = 'scripts/hooks/guard.sh';
  const integrityDir = makeTmpDir('hook-integrity-nested-pins-');
  writeFileSync(
    join(integrityDir, 's1.json'),
    JSON.stringify({ session_id: 's1', pins: { [scriptRel]: gitBlobSha1(readFileSync(leaf)) } }),
  );
  const anc = join(base, 'anc');
  fs.symlinkSync(rawAnc, anc);
  const projectDir = join(anc, 'proj');
  fs.symlinkSync(rawHooks, join(projectDir, 'scripts', 'hooks'));
  const scriptPath = join(projectDir, scriptRel);
  const env = { CLAUDE_PROJECT_DIR: projectDir, HIMMEL_HOOK_INTEGRITY_DIR: integrityDir, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined };
  const cleanup = () => { for (const d of [base, integrityDir]) rmSync(d, { recursive: true, force: true }); };
  return { fs, base, leaf, scriptRel, scriptPath, env, cleanup };
}

test(
  'a non-UTF-8 link AT/BELOW the project nested beneath an accepted ancestor non-UTF-8 link still fails closed',
  { skip: process.platform === 'win32' },
  () => {
    const fx = nestedNonUtf8Fixture();
    try {
      withEnv(fx.env, () => {
        const result = verifyProjectHookIntegrity(fx.scriptPath, 's1');
        assert.equal(result.ok, false);
      });
    } finally {
      fx.cleanup();
    }
  },
);

function linkEscapesProjectViaTargetFixture() {
  const fs = require('node:fs');
  const base = makeTmpDir('hook-integrity-escape-');
  const projectDir = join(base, 'proj');
  fs.mkdirSync(join(projectDir, 'scripts'), { recursive: true });
  fs.mkdirSync(join(projectDir, 'real'), { recursive: true });
  const leaf = join(projectDir, 'real', 'guard.sh');
  writeFileSync(leaf, 'echo original\n');
  const scriptRel = 'real/guard.sh';
  const integrityDir = makeTmpDir('hook-integrity-escape-pins-');
  writeFileSync(
    join(integrityDir, 's1.json'),
    JSON.stringify({ session_id: 's1', pins: { [scriptRel]: gitBlobSha1(readFileSync(leaf)) } }),
  );
  const rawOut = Buffer.concat([Buffer.from('out'), Buffer.from([0xff])]);
  const outReal = Buffer.concat([Buffer.from(`${base}/`), rawOut]);
  fs.mkdirSync(outReal, { recursive: true });
  fs.symlinkSync(leaf, Buffer.concat([outReal, Buffer.from('/guard.sh')]));
  const target = Buffer.concat([Buffer.from('../../'), rawOut]);
  fs.symlinkSync(target, join(projectDir, 'scripts', 'hooks'));
  const scriptPath = join(projectDir, 'scripts', 'hooks', 'guard.sh');
  const env = { CLAUDE_PROJECT_DIR: projectDir, HIMMEL_HOOK_INTEGRITY_DIR: integrityDir, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined };
  const cleanup = () => { for (const d of [base, integrityDir]) rmSync(d, { recursive: true, force: true }); };
  return { fs, base, leaf, scriptRel, scriptPath, env, cleanup };
}

test(
  'an in-project non-UTF-8 link whose target escapes the project still fails closed',
  { skip: process.platform === 'win32' },
  () => {
    const fx = linkEscapesProjectViaTargetFixture();
    try {
      withEnv(fx.env, () => {
        const result = verifyProjectHookIntegrity(fx.scriptPath, 's1');
        assert.equal(result.ok, false);
      });
    } finally {
      fx.cleanup();
    }
  },
);

function projectRootIsNonUtf8LinkFixture() {
  const fs = require('node:fs');
  const base = makeTmpDir('hook-integrity-rootlink-');
  const rawReal = Buffer.concat([Buffer.from('real'), Buffer.from([0xff])]);
  const realDir = Buffer.concat([Buffer.from(`${base}/`), rawReal]);
  fs.mkdirSync(Buffer.concat([realDir, Buffer.from('/scripts/hooks')]), { recursive: true });
  const leaf = Buffer.concat([realDir, Buffer.from('/scripts/hooks/guard.sh')]);
  writeFileSync(leaf, 'echo original\n');
  const scriptRel = 'scripts/hooks/guard.sh';
  const integrityDir = makeTmpDir('hook-integrity-rootlink-pins-');
  writeFileSync(
    join(integrityDir, 's1.json'),
    JSON.stringify({ session_id: 's1', pins: { [scriptRel]: gitBlobSha1(readFileSync(leaf)) } }),
  );
  const projectDir = join(base, 'proj');
  fs.symlinkSync(rawReal, projectDir);
  const scriptPath = join(projectDir, scriptRel);
  const env = { CLAUDE_PROJECT_DIR: projectDir, HIMMEL_HOOK_INTEGRITY_DIR: integrityDir, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined };
  const cleanup = () => { for (const d of [base, integrityDir]) rmSync(d, { recursive: true, force: true }); };
  return { fs, base, leaf, scriptRel, scriptPath, env, cleanup };
}

test(
  'a non-UTF-8 link AT the project root itself still fails closed',
  { skip: process.platform === 'win32' },
  () => {
    const fx = projectRootIsNonUtf8LinkFixture();
    try {
      withEnv(fx.env, () => {
        const result = verifyProjectHookIntegrity(fx.scriptPath, 's1');
        assert.equal(result.ok, false);
      });
    } finally {
      fx.cleanup();
    }
  },
);

function withCwd(dir, fn) {
  const saved = process.cwd();
  process.chdir(dir);
  try {
    return fn();
  } finally {
    process.chdir(saved);
  }
}

function gitOk(cwd, ...args) {
  const r = spawnSync('git', ['-c', 'user.email=t@t', '-c', 'user.name=t', ...args], { cwd, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
}

function makeBypassFixture() {
  const root = makeTmpDir('hook-bypass-');
  const primary = join(root, 'primary');
  const worktree = join(root, 'wt');
  const integrityDir = join(root, 'pins');
  const rel = 'scripts/hooks/guard.sh';
  const mkdirp = (p) => require('node:fs').mkdirSync(p, { recursive: true });
  mkdirp(join(primary, 'scripts', 'hooks'));
  mkdirp(integrityDir);
  writeFileSync(join(primary, ...rel.split('/')), 'echo original\n');
  gitOk(primary, 'init', '-q');
  gitOk(primary, 'add', '-A');
  gitOk(primary, 'commit', '-q', '-m', 'init');
  gitOk(primary, 'worktree', 'add', '-q', '-b', 'wt', worktree);
  const pin = gitBlobSha1(readFileSync(join(primary, ...rel.split('/'))));
  writeFileSync(
    join(integrityDir, 's1.json'),
    JSON.stringify({ session_id: 's1', pins: { [rel]: pin }, git_dir: require('node:fs').realpathSync(join(primary, '.git')) }),
  );
  writeFileSync(join(primary, ...rel.split('/')), 'echo tampered\n');
  writeFileSync(join(worktree, ...rel.split('/')), 'echo tampered\n');
  return {
    root,
    primary,
    worktree,
    integrityDir,
    primaryScript: join(primary, ...rel.split('/')),
    worktreeScript: join(worktree, ...rel.split('/')),
    audit: join(primary, '.git', 'hook-integrity-bypass.jsonl'),
  };
}

function bypassEnv(fx, projectDir) {
  return {
    CLAUDE_PROJECT_DIR: projectDir,
    HIMMEL_HOOK_INTEGRITY_DIR: fx.integrityDir,
    HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '1',
    HOME: join(fx.root, 'home'),
  };
}

const auditLines = (file) => (existsSync(file) ? readFileSync(file, 'utf8').split('\n').filter(Boolean) : []);

test('bypass in the PRIMARY checkout is not honoured: a tampered pinned guard is still denied', () => {
  const fx = makeBypassFixture();
  try {
    withEnv(bypassEnv(fx, fx.primary), () => {
      const result = withCwd(fx.primary, () => verifyProjectHookIntegrity(fx.primaryScript, 's1'));
      assert.equal(result.ok, false);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass outside any git checkout is not honoured', () => {
  const fx = makeBypassFixture();
  const bare = makeTmpDir('hook-bypass-nogit-');
  try {
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(bare, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, false);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
    rmSync(bare, { recursive: true, force: true });
  }
});

test('bypass in a linked worktree allows the worktree guard and appends exactly one audit line', () => {
  const fx = makeBypassFixture();
  try {
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, true);
    });
    const lines = auditLines(fx.audit);
    assert.equal(lines.length, 1);
    const entry = JSON.parse(lines[0]);
    const real = (p) => require('node:fs').realpathSync(p);
    assert.equal(real(entry.worktree), real(fx.worktree));
    assert.equal(real(entry.cwd), real(fx.worktree));
    assert.deepEqual(entry.hook_paths.map(real), [real(fx.worktreeScript)]);
    assert.equal(entry.session_id, 's1');
    assert.ok(!Number.isNaN(Date.parse(entry.ts)), 'ts is an ISO time');
    assert.ok('session' in entry, 'the session-name field is always present (null when unresolvable)');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass audits only a use that overrides a deny: an untampered guard leaves no line', () => {
  const fx = makeBypassFixture();
  try {
    writeFileSync(fx.worktreeScript, 'echo original\n');
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, true);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass in a linked worktree is not honoured for a hook path outside that worktree', () => {
  const fx = makeBypassFixture();
  try {
    withEnv(bypassEnv(fx, fx.primary), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.primaryScript, 's1'));
      assert.equal(result.ok, false);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass is refused when the audit line cannot be written (fail closed)', () => {
  const fx = makeBypassFixture();
  try {
    require('node:fs').mkdirSync(fx.audit);
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, false);
    });
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

const realp = (p) => require('node:fs').realpathSync(p);

test('C1: a forged scripts/.git pointer in the primary checkout does not make it a linked worktree', () => {
  const fx = makeBypassFixture();
  try {
    const sub = join(fx.primary, 'scripts');
    writeFileSync(join(sub, '.git'), `gitdir: ${join(fx.primary, '.git', 'worktrees', 'wt')}\n`);
    withEnv(bypassEnv(fx, fx.primary), () => {
      const result = withCwd(sub, () => verifyProjectHookIntegrity(fx.primaryScript, 's1'));
      assert.equal(result.ok, false);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('C2: a rewritten worktree .git pointer cannot move the audit line into a decoy repo', () => {
  const fx = makeBypassFixture();
  const decoy = join(fx.root, 'decoy');
  try {
    require('node:fs').mkdirSync(decoy);
    gitOk(decoy, 'init', '-q');
    writeFileSync(join(decoy, 'f'), 'x\n');
    gitOk(decoy, 'add', '-A');
    gitOk(decoy, 'commit', '-q', '-m', 'init');
    gitOk(decoy, 'worktree', 'add', '-q', '-b', 'dwt', join(fx.root, 'dwt'));
    writeFileSync(join(fx.worktree, '.git'), `gitdir: ${join(decoy, '.git', 'worktrees', 'dwt')}\n`);
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, false, 'a worktree whose .git no longer points at the recorded repo is refused');
    });
    assert.deepEqual(auditLines(join(decoy, '.git', 'hook-integrity-bypass.jsonl')), []);
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('C3: a primary-session hook symlinked to a tampered worktree hook is not vouched for', () => {
  if (process.platform === 'win32') return;
  const fx = makeBypassFixture();
  try {
    const fs = require('node:fs');
    fs.unlinkSync(fx.primaryScript);
    fs.symlinkSync(fx.worktreeScript, fx.primaryScript);
    withEnv(bypassEnv(fx, fx.primary), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.primaryScript, 's1'));
      assert.equal(result.ok, false);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('I1: a symlinked audit sink is refused, so /dev/null-style sinks cannot swallow the line', () => {
  if (process.platform === 'win32') return;
  const fx = makeBypassFixture();
  const scratch = join(fx.root, 'scratch.log');
  try {
    writeFileSync(scratch, '');
    require('node:fs').symlinkSync(scratch, fx.audit);
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, false);
    });
    assert.equal(readFileSync(scratch, 'utf8'), '', 'nothing was written through the link');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass from a sibling worktree cwd is refused when CLAUDE_PROJECT_DIR is the other worktree', () => {
  const fx = makeBypassFixture();
  try {
    const wt2 = join(fx.root, 'wt2');
    gitOk(fx.primary, 'worktree', 'add', '-q', '-b', 'wt2', wt2);
    const script2 = join(wt2, 'scripts', 'hooks', 'guard.sh');
    writeFileSync(script2, 'echo tampered\n');
    withEnv(bypassEnv(fx, wt2), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(script2, 's1'));
      assert.equal(result.ok, false);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass is honoured in a linked worktree whose path git C-quotes in `worktree list` (a newline)', { skip: process.platform === 'win32' }, () => {
  const fx = makeBypassFixture();
  try {
    const odd = join(fx.root, 'wt\nq');
    gitOk(fx.primary, 'worktree', 'add', '-q', '-b', 'wt-odd', odd);
    const oddScript = join(odd, 'scripts', 'hooks', 'guard.sh');
    writeFileSync(oddScript, 'echo tampered\n');
    withEnv(bypassEnv(fx, odd), () => {
      const result = withCwd(odd, () => verifyProjectHookIntegrity(oddScript, 's1'));
      assert.equal(result.ok, true);
    });
    assert.equal(auditLines(fx.audit).length, 1);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass is refused for a legacy record with no git_dir (nothing to validate the worktree against)', () => {
  const fx = makeBypassFixture();
  try {
    writeFileSync(
      join(fx.integrityDir, 's1.json'),
      JSON.stringify({ session_id: 's1', pins: { 'scripts/hooks/guard.sh': gitBlobSha1(Buffer.from('echo original\n')) } }),
    );
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, false);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass is refused when the recorded repo does not list the project dir as a linked worktree', () => {
  const fx = makeBypassFixture();
  const other = join(fx.root, 'other');
  try {
    require('node:fs').mkdirSync(other);
    gitOk(other, 'init', '-q');
    const rec = JSON.parse(readFileSync(join(fx.integrityDir, 's1.json'), 'utf8'));
    writeFileSync(join(fx.integrityDir, 's1.json'), JSON.stringify({ ...rec, git_dir: join(other, '.git') }));
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, false);
    });
    assert.deepEqual(auditLines(fx.audit), []);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass writes one audit line per honoured hook (the launcher runs once per chain member)', () => {
  const fx = makeBypassFixture();
  try {
    withEnv(bypassEnv(fx, fx.worktree), () => {
      for (let i = 0; i < 2; i += 1) {
        assert.equal(withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1')).ok, true);
      }
    });
    assert.equal(auditLines(fx.audit).length, 2);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('bypass audit line carries the session name resolved from CLAUDE_PID (null only when unresolvable)', () => {
  if (!existsSync('/proc/self/cmdline')) return;
  const fx = makeBypassFixture();
  const child = spawn(process.execPath, ['-e', 'setTimeout(()=>{},60000)', '--', '-n', 'n283-test-session'], { stdio: 'ignore' });
  try {
    withEnv({ ...bypassEnv(fx, fx.worktree), CLAUDE_PID: String(child.pid) }, () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, true);
    });
    const entry = JSON.parse(auditLines(fx.audit)[0]);
    assert.equal(entry.session, 'n283-test-session');
    assert.equal(realp(entry.worktree), realp(fx.worktree));
  } finally {
    child.kill();
    rmSync(fx.root, { recursive: true, force: true });
  }
});

const REPO_ROOT = join(HERE, '..', '..');
const SETTINGS_PATH = join(REPO_ROOT, '.claude', 'settings.json');

const ADVISORY_CHAIN_MEMBERS = new Map([
  ['auto-approve-safe-bash.sh', 'fail-open nudge by design (J1310O F1)'],
  ['read-clamp.sh', 'fail-open nudge by design (J1310O F1)'],
  ['require-quiet-run.sh', 'fail-open nudge by design (J1310O F1)'],
  ['guard-identical-denied-retry.sh', 'fail-open by design: it may only deny the precisely counted third identical command'],
  ['guard-merge-compound.sh', 'workflow nudge, fails open: a starved skip lets one merge spelling reach the classifier as before'],
  ['guard-bus-store.sh', 'speed bump, not a fence: a starved skip is acceptable'],
  ['allow-thread-resolve.sh', 'allow-only, never denies: a starved skip leaves no decision, which is the default'],
  ['approval-grant-check.sh', 'allow-only, never denies: a starved skip leaves no decision, so the classifier refuses as before'],
  ['block-fork-sync-pr.sh', 'workflow guard, fails open on its own infra errors: a starved skip lets one sync PR through'],
  ['check-write-hold.sh', 'coordination guard, fails open: a must-run overrun would fail the chain closed, a starved skip passes one write'],
  ['block-new-comment-edit.sh', 'workflow nudge, fails open on its own errors: a starved skip lets one comment-adding edit through, and the pre-commit gate still judges the commit'],
  ['block-station-load-test.sh', 'worker-only workflow guard, fails open on its own infra errors: a starved skip lets one load command through, and a must-run deny would fail every worker call on a loaded station'],
  ['block-unbounded-tmp-walk.sh', 'workflow guard, fails open on its own infra errors: a starved skip lets one unbounded himmel_tmp walk through, and a must-run deny would fail every call on a loaded station'],
]);

for (const name of [
  'block-merged-pr-commit.sh', 'block-unresolved-cr-merge.sh', 'block-worker-write-fence.sh',
  'block-rogue-codex-exec.sh', 'block-lesson-enforcement-writes.sh', 'guard-chief-foreground.sh', 'guard-chief-kill.sh',
  'guard-judge-writes.sh', 'guard-rm-writes.sh', 'block-busy-loop.sh', 'block-vault-sweep.sh',
]) ADVISORY_CHAIN_MEMBERS.set(name, 'member of an --each chain: it has its own full window, and a timeout is skipped as the timeout of its own entry was');

test('check-write-hold.sh is advisory: a must-run overrun fails the chain closed, against I5, and QL_TIMEOUT is 15 s', () => {
  assert.equal(MUST_RUN_CHAIN_MEMBERS.has('check-write-hold.sh'), false);
});

function findPluginHooksJsonFiles(repoRoot) {
  const pluginsDir = join(repoRoot, 'marketplace', 'plugins');
  const out = [];
  if (!existsSync(pluginsDir)) return out;
  for (const entry of readdirSync(pluginsDir, { withFileTypes: true })) {
    if (!entry.isDirectory()) continue;
    const candidate = join(pluginsDir, entry.name, 'hooks', 'hooks.json');
    if (existsSync(candidate)) out.push(candidate);
  }
  return out;
}

function collectChainCommandStrings(node, out) {
  if (typeof node === 'string') {
    if (node.includes('run-hook-with-bash.js') && node.includes('--chain')) out.push(node);
    return;
  }
  if (Array.isArray(node)) {
    for (const value of node) collectChainCommandStrings(value, out);
    return;
  }
  if (node && typeof node === 'object') {
    for (const value of Object.values(node)) collectChainCommandStrings(value, out);
  }
}

function extractNonLifecycleChainMembers(command) {
  const idx = command.indexOf('--chain');
  if (idx === -1) return [];
  const chainPart = command.slice(idx).split("; fi'")[0];
  if (chainPart.startsWith('--chain --lifecycle')) return [];
  const members = [];
  for (const m of chainPart.matchAll(/([A-Za-z0-9_.-]+\.sh)(?![A-Za-z0-9_.-])/g)) {
    members.push(m[1]);
  }
  return members;
}

test('a wrapped entry names its chain members, and nothing the entry line says after the wrapped command', () => {
  const wrapped = `sh entry.sh 'if x; then node run --chain "d/a.sh"; else node run --chain "d/b.sh"; fi' || echo "restore entry.sh"`;
  assert.deepEqual(extractNonLifecycleChainMembers(wrapped), ['a.sh', 'b.sh']);
});

function enumerateNonLifecycleChainMembers(files) {
  const members = new Set();
  for (const file of files) {
    if (!existsSync(file)) continue;
    const commands = [];
    collectChainCommandStrings(JSON.parse(readFileSync(file, 'utf8')), commands);
    for (const command of commands) {
      for (const basename of extractNonLifecycleChainMembers(command)) members.add(basename);
    }
  }
  return members;
}

function unclassifiedChainMembers(members, mustRunSet, advisoryMap) {
  const unclassified = [];
  for (const basename of members) {
    if (mustRunSet.has(basename) || advisoryMap.has(basename)) continue;
    unclassified.push(basename);
  }
  return unclassified.sort();
}

test('every non-lifecycle --chain member wired in settings.json and every plugin hooks.json is must-run or explicitly advisory', () => {
  assert.ok(existsSync(SETTINGS_PATH), `sanity: ${SETTINGS_PATH} must exist for this test to mean anything`);
  const members = enumerateNonLifecycleChainMembers([SETTINGS_PATH, ...findPluginHooksJsonFiles(REPO_ROOT)]);
  assert.ok(members.size > 0, 'sanity: expected at least one wired non-lifecycle --chain member');
  const unclassified = unclassifiedChainMembers(members, MUST_RUN_CHAIN_MEMBERS, ADVISORY_CHAIN_MEMBERS);
  assert.deepEqual(
    unclassified,
    [],
    `unclassified --chain member(s) — add to MUST_RUN_CHAIN_MEMBERS or to ADVISORY_CHAIN_MEMBERS with a reason: ${unclassified.join(', ')}`,
  );
});

const CEILING_DIGITS = /^[1-9][0-9]*$/;
const ANTIGRAVITY_CONFIG = join(REPO_ROOT, '.agents', 'hooks.json');
const ANTIGRAVITY_INSTALLER = join(REPO_ROOT, 'scripts', 'antigravity', 'install-antigravity-backstop.sh');
const ANTIGRAVITY_ADAPTER = join(REPO_ROOT, 'scripts', 'hooks', 'antigravity-hook-adapter.sh');

const shownTimeout = (timeout) => (typeof timeout === 'number' ? String(timeout) : JSON.stringify(timeout));

const defaultTimeoutProblem = (timeout) => {
  if (typeof timeout !== 'number' || !Number.isFinite(timeout)) return `timeout ${shownTimeout(timeout)} is not a finite number`;
  return timeout * 1000 >= DEFAULT_ENTRY_TIMEOUT_MS ? null : `timeout ${timeout} is under the ${DEFAULT_ENTRY_TIMEOUT_MS / 1000} s launcher default`;
};

function chainCeilingProblems({ settings, agents, installer, adapter }) {
  const problems = [];
  const floorS = DEFAULT_ENTRY_TIMEOUT_MS / 1000;
  if (settings && existsSync(settings)) {
    for (const group of JSON.parse(readFileSync(settings, 'utf8')).hooks?.PreToolUse || []) {
      for (const hook of group.hooks || []) {
        const command = hook.command;
        if (typeof command !== 'string' || !command.includes('run-hook-with-bash.js') || !command.includes('--chain') || command.includes('--chain --lifecycle')) continue;
        const where = `settings PreToolUse chain (matcher ${group.matcher}, first member ${(command.match(/hooks\/([A-Za-z0-9._-]+\.sh)/) || [])[1]}, timeout ${shownTimeout(hook.timeout)})`;
        const { kind, phase } = classifyCommand(command);
        if (kind !== 'owned') {
          problems.push(`${where}: not in the wirer's owned form`);
          continue;
        }
        const declared = [...new Set([...command.matchAll(/--entry-timeout-s=(\S*)/g)].map((m) => m[1]))];
        const missing = declared.length === 0 ? defaultTimeoutProblem(hook.timeout) : null;
        if (missing !== null) problems.push(`${where}: no declared ceiling and ${missing}`);
        const limit = phase ? phase.limit : hook.timeout;
        const fits = !phase || phase.declared === hook.timeout;
        for (const value of declared) {
          if (!CEILING_DIGITS.test(value) || Number(value) !== limit || !fits) problems.push(`${where}: declared --entry-timeout-s=${value} differs from its timeout`);
        }
      }
    }
  }
  if (agents && existsSync(agents)) {
    for (const group of JSON.parse(readFileSync(agents, 'utf8'))['himmel-antigravity-backstop']?.PreToolUse || []) {
      for (const hook of group.hooks || []) {
        const low = defaultTimeoutProblem(hook.timeout);
        if (low !== null) problems.push(`antigravity config PreToolUse ${low}`);
        if (String(hook.command).includes('--entry-timeout-s')) problems.push('antigravity config PreToolUse carries --entry-timeout-s');
      }
    }
  }
  if (installer && existsSync(installer)) {
    const literal = readFileSync(installer, 'utf8').match(/--event PreToolUse"\), "timeout": ([0-9]+)/);
    if (literal === null) problems.push('antigravity installer: the PreToolUse timeout literal was not found');
    else if (Number(literal[1]) * 1000 < DEFAULT_ENTRY_TIMEOUT_MS) problems.push(`antigravity installer PreToolUse timeout ${literal[1]} is under the ${floorS} s launcher default`);
  }
  if (adapter && existsSync(adapter) && readFileSync(adapter, 'utf8').includes('--entry-timeout-s')) problems.push('antigravity adapter names --entry-timeout-s');
  return problems;
}

function scratchSettings(mutate) {
  const dir = makeTmpDir('chain-ceiling-');
  const settings = JSON.parse(readFileSync(SETTINGS_PATH, 'utf8'));
  for (const group of settings.hooks.PreToolUse) {
    for (const hook of group.hooks) {
      const command = hook.command;
      if (typeof command === 'string' && command.includes('run-hook-with-bash.js') && command.includes('--chain') && !command.includes('--chain --lifecycle')) mutate(hook, group);
    }
  }
  const file = join(dir, 'settings.json');
  writeFileSync(file, JSON.stringify(settings));
  return file;
}

const REAL_CEILING_FILES = { settings: SETTINGS_PATH, agents: ANTIGRAVITY_CONFIG, installer: ANTIGRAVITY_INSTALLER, adapter: ANTIGRAVITY_ADAPTER };

test('R5: every --chain caller keeps its declared ceiling within its host timeout (real files)', () => {
  assert.deepEqual(chainCeilingProblems(REAL_CEILING_FILES), []);
});

test('R5: two Claude Code PreToolUse chains are checked, and each declares 180 s under 192 s', () => {
  const seen = [];
  scratchSettings((hook) => { seen.push({ declared: hook.command.match(/--entry-timeout-s=(\S*)/)?.[1], timeout: hook.timeout }); });
  assert.deepEqual(seen, [{ declared: '180', timeout: 192 }, { declared: '180', timeout: 192 }]);
});

test('R5 (I1 mutation 2): a declared ceiling under the old timeout is refused, naming each entry', () => {
  const settings = scratchSettings((hook, group) => {
    hook.command = hook.command.replaceAll(/--chain (?:--entry-timeout-s=\S* )?"/g, '--chain --entry-timeout-s=180 "');
    hook.timeout = group.matcher === 'Bash' ? 63 : 60;
  });
  const problems = chainCeilingProblems({ settings });
  assert.equal(problems.length, 2, problems.join('\n'));
  for (const problem of problems) assert.match(problem, /--entry-timeout-s=180 differs from its timeout/);
  assert.ok(problems.some((p) => /timeout 63\)/.test(p)) && problems.some((p) => /timeout 60\)/.test(p)));
});

test('R5 (I1 mutation 3): a spelling that is only the option after quote removal is not owned', () => {
  const settings = scratchSettings((hook, group) => {
    if (group.matcher !== 'Bash') return;
    hook.command = hook.command.replaceAll(/--chain (?:--entry-timeout-s=\S* )?"/g, '--chain --entry-timeout"-s=600" "');
    hook.timeout = 600;
  });
  const problems = chainCeilingProblems({ settings });
  assert.equal(problems.length, 1, problems.join('\n'));
  assert.match(problems[0], /matcher Bash.*not in the wirer's owned form/);
});

const unwrappedWithoutLimit = (command) => classifyCommand(command).phase.today.replaceAll('--entry-timeout-s=180 ', '');

test('R5: a chain with no declared ceiling needs a numeric timeout of at least the launcher default', () => {
  for (const [timeout, reason] of [[30, /timeout 30 is under the 60 s launcher default/], ['60', /timeout "60" is not a finite number/], [undefined, /timeout undefined is not a finite number/], [{ toString: null }, /timeout \{"toString":null\} is not a finite number/]]) {
    const settings = scratchSettings((hook) => {
      hook.command = unwrappedWithoutLimit(hook.command);
      if (timeout === undefined) delete hook.timeout;
      else hook.timeout = timeout;
    });
    const problems = chainCeilingProblems({ settings });
    assert.equal(problems.length, 2, `${shownTimeout(timeout)}: ${problems.join('\n')}`);
    for (const problem of problems) assert.match(problem, reason);
  }
  assert.match(defaultTimeoutProblem(Infinity), /timeout Infinity is not a finite number/);
  assert.match(defaultTimeoutProblem(null), /timeout null is not a finite number/);
  assert.match(defaultTimeoutProblem({ toString: null }), /timeout \{"toString":null\} is not a finite number/);
});

test('R5 control: a chain with no declared ceiling and a numeric 60 s timeout is accepted', () => {
  const settings = scratchSettings((hook) => {
    hook.command = unwrappedWithoutLimit(hook.command);
    hook.timeout = 60;
  });
  assert.deepEqual(chainCeilingProblems({ settings }), []);
});

test('R5: a ceiling that differs only in the direct node branch is refused', () => {
  const settings = scratchSettings((hook) => {
    const [launcherBranch, nodeBranch] = hook.command.split('; else ');
    hook.command = `${launcherBranch}; else ${nodeBranch.replace('--entry-timeout-s=180', '--entry-timeout-s=181')}`;
  });
  const problems = chainCeilingProblems({ settings });
  assert.equal(problems.length, 2, problems.join('\n'));
  for (const problem of problems) assert.match(problem, /not in the wirer's owned form/);
});

test('R5: the Antigravity lane stays at its default under its 60 s host timeout', () => {
  const dir = makeTmpDir('chain-ceiling-agy-');
  const agents = join(dir, 'hooks.json');
  const config = JSON.parse(readFileSync(ANTIGRAVITY_CONFIG, 'utf8'));
  config['himmel-antigravity-backstop'].PreToolUse[0].hooks[0].timeout = 30;
  writeFileSync(agents, JSON.stringify(config));
  assert.match(chainCeilingProblems({ agents }).join('\n'), /antigravity config PreToolUse timeout 30 is under the 60 s launcher default/);
  delete config['himmel-antigravity-backstop'].PreToolUse[0].hooks[0].timeout;
  writeFileSync(agents, JSON.stringify(config));
  assert.match(chainCeilingProblems({ agents }).join('\n'), /antigravity config PreToolUse timeout undefined is not a finite number/);
  const installer = join(dir, 'install.sh');
  writeFileSync(installer, readFileSync(ANTIGRAVITY_INSTALLER, 'utf8').replace('--event PreToolUse"), "timeout": 60', '--event PreToolUse"), "timeout": 30'));
  assert.match(chainCeilingProblems({ installer }).join('\n'), /antigravity installer PreToolUse timeout 30/);
  const adapter = join(dir, 'adapter.sh');
  writeFileSync(adapter, `${readFileSync(ANTIGRAVITY_ADAPTER, 'utf8')}\n# --entry-timeout-s=180\n`);
  assert.match(chainCeilingProblems({ adapter }).join('\n'), /adapter names --entry-timeout-s/);
});

const PROGRAM_SESSION = '00000000-0000-4000-8000-000000000001';

const CALL_PAYLOAD = (extra = {}) =>
  JSON.stringify({
    hook_event_name: 'PreToolUse',
    tool_name: 'Read',
    tool_use_id: 'toolu_01IDENTITYA',
    session_id: PROGRAM_SESSION,
    tool_input: { file_path: '/tmp/example.txt' },
    ...extra,
  });

const jsonlRows = (file) =>
  existsSync(file)
    ? readFileSync(file, 'utf8').trim().split('\n').filter(Boolean).map((line) => JSON.parse(line))
    : [];

function runLogged(dir, names, { input = CALL_PAYLOAD(), env = {} } = {}) {
  const skipLog = join(dir, 'skips.jsonl');
  const runLog = join(dir, 'runs.jsonl');
  const result = spawnSync(process.execPath, [LAUNCHER, '--chain', ...names.map((n) => join(dir, n))], {
    encoding: 'utf8',
    input,
    env: {
      ...process.env,
      RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500',
      RUN_HOOK_CHAIN_SKIP_LOG: skipLog,
      RUN_HOOK_CHAIN_RUN_LOG: runLog,
      ...env,
    },
  });
  return { result, skipRows: jsonlRows(skipLog), runRows: jsonlRows(runLog), skipLog, runLog };
}

test('daily hook faults distinguish crashes and timeouts from decisions without logging the call', () => {
  withChain((dir) => {
    const file = join(dir, 'faults.jsonl');
    const run = (args, extra = {}, input = CALL_PAYLOAD()) => spawnSync(process.execPath, [LAUNCHER, ...args], {
      cwd: dir, input, encoding: 'utf8',
      env: {
        ...process.env, CLAUDE_PROJECT_DIR: dir, HOME: dir, HIMMEL_AGENT_FAULTS_FILE: file,
        RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: '', RUN_HOOK_CHAIN_RUN_LOG: '', ...extra,
      },
    });
    const crash = join(dir, 'block-jira-compound-write.sh');
    const late = join(dir, 'block-read-secrets.sh');
    const signal = join(dir, 'block-git-stash.sh');
    assert.equal(run(['--chain', join(dir, 'deny-exit2.sh')]).status, 2);
    assert.equal(run(['--chain', crash], { RUN_HOOK_CHAIN_RUN_LOG: join(dir, 'test.jsonl') }).status, 2);
    assert.equal(run([crash], {}, CALL_PAYLOAD({ hook_event_name: 'PostToolUse' })).status, 1);
    assert.deepEqual(jsonlRows(file), []);
    assert.equal(run(['--chain', crash]).status, 2);
    assert.equal(run(['--chain', late]).status, 2);
    assert.equal(run(['--chain', '--entry-timeout-s=120', '--each', signal]).status, 2);
    assert.equal(run([crash]).status, 1);
    const rows = jsonlRows(file);
    assert.deepEqual(rows.map((r) => r.kind), ['hook-crash', 'hook-timeout', 'hook-crash', 'hook-crash']);
    assert.equal(rows[1].surface, 'block-read-secrets.sh');
    for (const row of rows) {
      assert.deepEqual(Object.keys(row).sort(), ['host', 'kind', 'source', 'surface', 'ts', 'v']);
      assert.ok(Number.isInteger(row.ts));
    }
    assert.equal(run(['--chain', crash], { HIMMEL_AGENT_FAULTS_FILE: dir }).status, 2);
    writeFileSync(crash, "echo 'line 1: syntax error in command' >&2; exit 2\n");
    assert.equal(run(['--chain', crash]).status, 2);
    assert.equal(jsonlRows(file).length, 4);
    writeFileSync(crash, 'if then\n');
    assert.equal(run(['--chain', crash]).status, 2);
    writeFileSync(crash, 'echo "startup warning" >&2\nif then\n');
    assert.equal(run(['--chain', '--entry-timeout-s=120', '--each', crash]).status, 2);
    assert.deepEqual(jsonlRows(file).slice(4).map((r) => r.kind), ['hook-crash', 'hook-crash']);
  });
});

test('a starved member skip row names the exact call, tool, invocation, occurrence and origin', () => {
  withChain((dir) => {
    const { skipRows } = runLogged(dir, ['hang.sh', 'allow.sh']);
    assert.equal(skipRows.length, 1);
    const row = skipRows[0];
    assert.equal(row.action, 'skip');
    assert.equal(row.reason, 'ETIMEDOUT');
    assert.equal(row.callId, 'toolu_01IDENTITYA');
    assert.equal(row.tool, 'Read');
    assert.equal(row.event, 'PreToolUse');
    assert.match(row.invocation, /^[0-9a-f]{12}$/);
    assert.equal(row.occurrence, 1);
    assert.equal(row.origin, 'test', 'a row written under a log override is test-origin');
  });
});

test('a buffer overflow skip carries the same call identity and is not a timeout', () => {
  withChain((dir) => {
    const { skipRows } = runLogged(dir, ['flood.sh', 'allow.sh'], { env: { RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '8000' } });
    assert.equal(skipRows.length, 1);
    assert.equal(skipRows[0].reason, 'ENOBUFS');
    assert.equal(skipRows[0].action, 'skip');
    assert.equal(skipRows[0].callId, 'toolu_01IDENTITYA');
  });
});

test('the run log holds one row per invocation and shares the invocation id with the skip log', () => {
  withChain((dir) => {
    const { result, skipRows, runRows } = runLogged(dir, ['hang.sh', 'allow.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(runRows.length, 1, 'exactly one run row per chain invocation');
    const row = runRows[0];
    assert.equal(row.invocation, skipRows[0].invocation);
    assert.equal(row.callId, 'toolu_01IDENTITYA');
    assert.equal(row.tool, 'Read');
    assert.equal(row.session, PROGRAM_SESSION);
    assert.equal(row.event, 'PreToolUse');
    assert.equal(row.origin, 'test');
    assert.equal(row.exit, 0);
    assert.deepEqual(
      row.members.map((m) => [m.member, m.outcome, m.reason ?? null, m.occurrence]),
      [
        ['hang.sh', 'skip', 'ETIMEDOUT', 1],
        ['allow.sh', 'allow', null, 1],
      ],
    );
    for (const member of row.members) assert.equal(typeof member.elapsed, 'number');
    assert.equal(row.members[0].budget, 500);
  });
});

test('a rule denial is recorded in the run log with its reason, never in the skip log', () => {
  withChain((dir) => {
    const { result, skipRows, runRows } = runLogged(dir, ['allow.sh', 'deny-exit2.sh', 'plain-stdout.sh']);
    assert.equal(result.status, 2);
    assert.equal(skipRows.length, 0, 'a rule denial is not a starvation row');
    assert.equal(runRows.length, 1);
    const row = runRows[0];
    assert.equal(row.exit, 2);
    assert.deepEqual(
      row.members.map((m) => [m.member, m.outcome, m.reason ?? null]),
      [
        ['allow.sh', 'allow', null],
        ['deny-exit2.sh', 'deny', 'RULE'],
      ],
      'the member the deny short-circuited past is not listed as run',
    );
    assert.equal(row.members[1].denyLine, 'deny reason');
  });
});

test('a JSON deny is a rule denial and its first line comes from stderr', () => {
  withChain((dir) => {
    const { runRows } = runLogged(dir, ['deny-json.sh']);
    assert.equal(runRows[0].members[0].reason, 'RULE');
    assert.equal(runRows[0].members[0].denyLine, 'why');
  });
});

test('a must-run timeout deny and an entry-deadline deny carry call identity and a deny line', () => {
  withChain((dir) => {
    const timeout = runLogged(dir, ['block-read-secrets.sh', 'allow.sh']);
    assert.equal(timeout.result.status, 2);
    assert.equal(timeout.skipRows.length, 1);
    assert.equal(timeout.skipRows[0].action, 'deny');
    assert.equal(timeout.skipRows[0].reason, 'ETIMEDOUT');
    assert.equal(timeout.skipRows[0].callId, 'toolu_01IDENTITYA');
    assert.match(timeout.skipRows[0].denyLine, /did not evaluate this call/);
    const entry = timeout.runRows[0].members[0];
    assert.deepEqual([entry.outcome, entry.reason], ['deny', 'ETIMEDOUT']);
    assert.equal(entry.denyLine, timeout.skipRows[0].denyLine);
  });
  withChain((dir) => {
    const deadline = runLogged(dir, ['block-read-secrets.sh'], {
      env: { RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '100', RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '200' },
    });
    assert.equal(deadline.result.status, 2);
    assert.equal(deadline.skipRows.length, 1);
    assert.equal(deadline.skipRows[0].reason, 'ENTRY_DEADLINE');
    assert.equal(deadline.skipRows[0].elapsed, 0);
    assert.equal(deadline.skipRows[0].callId, 'toolu_01IDENTITYA');
    assert.match(deadline.skipRows[0].denyLine, /entry deadline/);
    assert.equal(ran(dir, 'block-read-secrets.sh'), false, 'a deadline deny never starts the member');
  });
});

test('a lifecycle skip row carries origin and invocation but no call identity', () => {
  withChain((dir) => {
    const skipLog = join(dir, 'skips.jsonl');
    spawnSync(process.execPath, [LAUNCHER, '--chain', '--lifecycle', join(dir, 'hang.sh')], {
      encoding: 'utf8',
      input: JSON.stringify({ hook_event_name: 'SessionStart', session_id: 'sess-identity' }),
      env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: skipLog },
    });
    const rows = jsonlRows(skipLog);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].event, 'SessionStart');
    assert.equal(rows[0].callId, null);
    assert.match(rows[0].invocation, /^[0-9a-f]{12}$/);
    assert.equal(rows[0].origin, 'test');
  });
});

const APP_TOKEN = 'gh' + 's_' + 'a_b.c-'.repeat(20) + 'eeee';
const DENY_LINE_CASES = [
  {
    name: 'a long GitHub App installation token',
    message: `refused ${APP_TOKEN} end\n`,
    expect: (line) => assert.equal(line, 'refused <redacted> end'),
    absent: [/a_b/, /c-/, /eeee/],
  },
  {
    name: 'the ghs_ prefix alone stays readable',
    message: 'the ghs_ prefix of an app\n',
    expect: (line) => assert.equal(line, 'the ghs_ prefix of an app'),
    absent: [],
  },
  {
    name: 'a secret-shaped run that the clip boundary would split',
    message: `${'word '.repeat(43)}${'k'.repeat(60)}\n`,
    expect: (line) => {
      assert.match(line, /<redacted>/);
      assert.doesNotMatch(line, /k{10}/);
    },
    absent: [/k{10}/],
  },
  {
    name: 'a second line holding a secret',
    message: 'first line\nAUTH_TOKEN=second-line-secret-value\n',
    expect: (line) => assert.equal(line, 'first line'),
    absent: [/second-line-secret-value/],
  },
  {
    name: 'ANSI colour sequences',
    message: '\u001b[31mred \u001b[1mtext\u001b[0m\n',
    expect: (line) => assert.equal(line, 'red text'),
    absent: [/\\u001b/],
  },
  {
    name: 'an ANSI sequence that splits a secret name',
    message: 'AUTH_TO\u001b[0mKEN=hunter2valuexyz\n',
    expect: (line) => assert.doesNotMatch(line, /hunter2valuexyz/),
    absent: [/hunter2valuexyz/],
  },
  {
    name: 'control characters and CRLF',
    message: 'a\u0000b\u0007c\r\nnext line\n',
    expect: (line) => assert.equal(line, 'abc'),
    absent: [],
  },
  {
    name: 'leading blank lines and padding',
    message: '\n\n  first real line  \nsecond\n',
    expect: (line) => assert.equal(line, 'first real line'),
    absent: [],
  },
  {
    name: 'a bearer credential',
    message: 'Authorization: Bearer shorttoken123\n',
    expect: (line) => assert.doesNotMatch(line, /shorttoken123/),
    absent: [/shorttoken123/],
  },
  {
    name: 'a bearer credential separated from its scheme by a vertical tab',
    message: 'sent Bearer\u000bshorttok123 upstream\n',
    expect: (line) => assert.doesNotMatch(line, /shorttok123/),
    absent: [/shorttok123/],
  },
  {
    name: 'a curl user flag separated from its credential by a form feed',
    message: 'curl -u\u000cuser:pass https://example.test\n',
    expect: (line) => assert.doesNotMatch(line, /user:pass/),
    absent: [/user:pass/],
  },
  {
    name: 'a key cut by the redaction window after earlier arguments shrank to markers',
    message: `BLOCKED: ${`${'A'.repeat(320)} `.repeat(3)}${'Q'.repeat(60)}\n`,
    expect: (line) => {
      assert.doesNotMatch(line, /Q{5}/);
      assert.match(line, /^BLOCKED: <redacted> <redacted> <redacted> <redacted>$/);
    },
    absent: [/Q{5}/],
  },
  {
    name: 'markup stays text for the renderer to escape',
    message: '<img src=x onerror=alert(1)>\n',
    expect: (line) => assert.equal(line, '<img src=x onerror=alert(1)>'),
    absent: [],
  },
  {
    name: 'a line longer than 240 code points',
    message: `${'\u{1F600}'.repeat(300)}\n`,
    expect: (line) => assert.equal(Array.from(line).length, 240),
    absent: [],
  },
];

for (const c of DENY_LINE_CASES) {
  test(`deny-line is redacted before the first line and the clip: ${c.name}`, () => {
    withChain((dir) => {
      writeFileSync(join(dir, 'msg.txt'), c.message);
      writeFileSync(join(dir, 'deny-msg.sh'), '#!/usr/bin/env bash\ncat "$(dirname "$0")/msg.txt" >&2\nexit 2\n');
      chmodSync(join(dir, 'deny-msg.sh'), 0o755);
      const { runRows, skipRows, runLog, skipLog } = runLogged(dir, ['deny-msg.sh']);
      const entry = runRows[0].members[0];
      assert.equal(entry.reason, 'RULE');
      c.expect(entry.denyLine);
      const stored = `${readFileSync(runLog, 'utf8')}${existsSync(skipLog) ? readFileSync(skipLog, 'utf8') : ''}`;
      for (const pattern of c.absent) assert.doesNotMatch(stored, pattern, 'nothing of the unredacted text reaches either log');
      assert.equal(skipRows.length, 0);
    });
  });
}

for (const [label, message] of [
  ['a repeated secret-name shape', `BLOCKED: ${'KEY'.repeat(3000)}\n`],
  ['one very long word', `BLOCKED: ${'a'.repeat(300000)}\n`],
]) {
  test(`a refusal whose message is ${label} is still relayed promptly`, () => {
    withChain((dir) => {
      writeFileSync(join(dir, 'msg.txt'), message);
      writeFileSync(join(dir, 'deny-msg.sh'), '#!/usr/bin/env bash\ncat "$(dirname "$0")/msg.txt" >&2\nexit 2\n');
      chmodSync(join(dir, 'deny-msg.sh'), 0o755);
      const runLog = join(dir, 'runs.jsonl');
      const result = spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'deny-msg.sh')], {
        encoding: 'utf8',
        input: CALL_PAYLOAD(),
        timeout: 10000,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl'), RUN_HOOK_CHAIN_RUN_LOG: runLog },
      });
      assert.equal(result.error, undefined, 'the launcher finishes inside 10 s');
      assert.equal(result.status, 2);
      assert.equal(jsonlRows(runLog)[0].members[0].denyLine, 'BLOCKED: <redacted>');
    });
  });
}

test('a rule denial with no message stores a null deny line', () => {
  withChain((dir) => {
    writeFileSync(join(dir, 'deny-silent.sh'), '#!/usr/bin/env bash\nexit 2\n');
    chmodSync(join(dir, 'deny-silent.sh'), 0o755);
    const { runRows } = runLogged(dir, ['deny-silent.sh']);
    assert.equal(runRows[0].members[0].reason, 'RULE');
    assert.equal(runRows[0].members[0].denyLine, null);
  });
});

test('run rows never land in the project log from a test-shaped call', () => {
  withChain((dir) => {
    const project = makeTmpDir('hook-bash-run-log-project-');
    try {
      const base = { ...process.env, CLAUDE_PROJECT_DIR: project };
      delete base.RUN_HOOK_CHAIN_SKIP_LOG;
      delete base.RUN_HOOK_CHAIN_RUN_LOG;
      const runLog = join(project, '.claude', 'logs', 'hook-runs.jsonl');
      const run = (input, env) =>
        spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'allow.sh')], { encoding: 'utf8', input, env });

      run(PAYLOAD, base);
      assert.equal(existsSync(runLog), false, 'a payload with no call id writes no run row');

      run(CALL_PAYLOAD(), { ...base, RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl') });
      assert.equal(existsSync(runLog), false, 'a skip-log override marks a test run, which writes no project run row');

      run(CALL_PAYLOAD(), base);
      const rows = jsonlRows(runLog);
      assert.equal(rows.length, 1, 'a call with an id and no override is a production run');
      assert.equal(rows[0].origin, 'production');
      assert.equal(rows[0].callId, 'toolu_01IDENTITYA');
    } finally {
      rmSync(project, { recursive: true, force: true });
    }
  });
});

const withoutLogOverrides = (project) => {
  const env = { ...process.env, CLAUDE_PROJECT_DIR: project };
  delete env.RUN_HOOK_CHAIN_SKIP_LOG;
  delete env.RUN_HOOK_CHAIN_RUN_LOG;
  return env;
};

test('a made-up session id is a test run even without the test variables', () => {
  withChain((dir) => {
    const project = makeTmpDir('hook-bash-origin-project-');
    try {
      const calls = [{ session_id: 'h9-grok-1' }, { session_id: 'ev-1' }, { tool_use_id: 'c1' },
        {}, { session_id: `agent-${PROGRAM_SESSION}` }, { session_id: '20261231_010203_ab12cd' }];
      for (const call of calls) {
        spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'allow.sh')],
          { encoding: 'utf8', input: CALL_PAYLOAD(call), env: withoutLogOverrides(project) });
      }
      const rows = jsonlRows(join(project, '.claude', 'logs', 'hook-runs.jsonl'));
      assert.deepEqual(rows.map((r) => r.origin), ['test', 'test', 'test', 'production', 'production', 'production']);
    } finally {
      rmSync(project, { recursive: true, force: true });
    }
  });
});

test('a run in a linked worktree logs into the primary checkout, so removing the worktree keeps the record', () => {
  withChain((dir) => {
    const root = makeTmpDir('hook-bash-worktree-log-');
    try {
      const primary = join(root, 'primary');
      const linked = join(root, 'linked');
      mkdirSync(join(primary, '.git', 'worktrees', 'linked'), { recursive: true });
      mkdirSync(linked);
      writeFileSync(join(linked, '.git'), `gitdir: ${join(primary, '.git', 'worktrees', 'linked')}\n`);
      const run = () => spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'allow.sh')],
        { encoding: 'utf8', input: CALL_PAYLOAD(), env: withoutLogOverrides(linked) });
      run();
      assert.equal(jsonlRows(join(linked, '.claude', 'logs', 'hook-runs.jsonl')).length, 1,
        'another repository keeps its rows in the worktree, where its readers look');
      mkdirSync(join(primary, 'scripts', 'hooks'), { recursive: true });
      writeFileSync(join(primary, 'scripts', 'hooks', 'run-hook-with-bash.js'), '');
      run();
      rmSync(linked, { recursive: true, force: true });
      assert.equal(jsonlRows(join(primary, '.claude', 'logs', 'hook-runs.jsonl')).length, 1);
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });
});

test('a skip with neither a session nor a call id leaves the project skip log alone', () => {
  withChain((dir) => {
    const project = makeTmpDir('hook-bash-skip-log-project-');
    try {
      const skipLog = join(project, '.claude', 'logs', 'hook-chain-skips.jsonl');
      const run = (input) => spawnSync(process.execPath, [LAUNCHER, '--chain', join(dir, 'hang.sh')],
        { encoding: 'utf8', input, env: { ...withoutLogOverrides(project), RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500' } });
      run(PAYLOAD);
      run(CALL_PAYLOAD({ session_id: 'ev-1' }));
      assert.equal(existsSync(skipLog), false, 'a fixture payload writes no skip row');
      run(CALL_PAYLOAD());
      assert.equal(jsonlRows(skipLog).length, 1, 'a real call still writes its skip row');
    } finally {
      rmSync(project, { recursive: true, force: true });
    }
  });
});

const READINESS_GUARD = 'guard-readiness-tools.sh';
const READINESS_DENY =
  '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"readiness tool-deny: not-allowed (fixture)"}}';
const READINESS_BODIES = {
  allow: 'exit 0',
  deny: `printf '%s\\n' '${READINESS_DENY}'; exit 2`,
  rc1: `printf 'boom\\n' >&2; exit 1`,
  rc3: `printf 'boom\\n' >&2; exit 3`,
  garbage: `printf 'garbage'; exit 0`,
  allowJson: `printf '%s' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}'; exit 0`,
  sigkill: 'kill -9 "$$"',
  hang: 'sleep 3',
};
const READINESS_LONE_ARGS = ['--optional', '--fail-closed-when', 'HIMMEL_READINESS=1'];

function readinessEnv(extra = {}) {
  const env = { ...process.env, ...extra };
  if (!('HIMMEL_READINESS' in extra)) delete env.HIMMEL_READINESS;
  return env;
}

function readinessMember(dir, name, body) {
  writeFileSync(join(dir, name), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\n${body}\n`);
  chmodSync(join(dir, name), 0o755);
}

function readinessChainRun(body, env = {}, name = READINESS_GUARD) {
  let out;
  withChain((dir) => {
    readinessMember(dir, name, body);
    const { result, runRows } = runLogged(dir, [name, 'allow.sh'], {
      env: { RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '5000', ...env },
    });
    const members = runRows.length ? runRows[0].members : [];
    out = { result, member: members[0], guardRan: ran(dir, name), laterRan: ran(dir, 'allow.sh') };
  });
  return out;
}

function readinessLoneRun(body, env = {}, { name = READINESS_GUARD, args = READINESS_LONE_ARGS, input = PAYLOAD } = {}) {
  const dir = makeTmpDir('hook-bash-readiness-lone-');
  try {
    readinessMember(dir, name, body);
    return spawnSync(process.execPath, [LAUNCHER, ...args, join(dir, name)], {
      encoding: 'utf8',
      input,
      env: readinessEnv(env),
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const LONE_KEPT = ['block-agent-native-egress.sh', 'peer-taint-gate.sh', 'block-infra-destroy.sh'];
const PEER_ALLOW = '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}';
const loneKept = (name, body, env = {}) => readinessLoneRun(body, env, { name, args: [] });

test('a kept check in its own entry, ended early, with another code or without an answer, is refused by name', () => {
  for (const name of LONE_KEPT) {
    for (const [how, body, env] of [
      ['ended early', 'kill -9 $$', {}],
      ['another code', 'exit 7', {}],
      ['stray output', 'echo stray', {}],
      ['no answer', 'sleep 30 & wait', { RUN_HOOK_LONE_GUARD_TIMEOUT_MS: '700' }],
    ]) {
      const run = loneKept(name, `cat >/dev/null; ${body}`, env);
      assert.equal(run.status, 2, `${name}, ${how}: ${run.stderr}`);
      assert.match(run.stderr, new RegExp(`DENY ${name.replace('.', '\\.')} \\(`), how);
      assert.match(run.stderr, /Try the same command again/, how);
    }
  }
});

test('a kept check in its own entry that gives no answer leaves no process behind', { skip: process.platform === 'win32' }, () => {
  const dir = makeTmpDir('hook-bash-lone-kept-');
  try {
    for (const name of LONE_KEPT) {
      const pidFile = join(dir, name);
      const run = loneKept(name, `cat >/dev/null; sleep 20 & echo "$!" > '${pidFile}'; wait`, { RUN_HOOK_LONE_GUARD_TIMEOUT_MS: '700' });
      assert.equal(run.status, 2, `${name}: ${run.stderr}`);
      const pid = readFileSync(pidFile, 'utf8').trim();
      const left = spawnSync('ps', ['-p', pid, '-o', 'stat='], { encoding: 'utf8' }).stdout.trim();
      assert.ok(left === '' || left.startsWith('Z'), `${name} left process ${pid} (${left})`);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a kept check in its own entry that answers normally is passed on as before', () => {
  for (const name of LONE_KEPT) {
    const quiet = loneKept(name, 'cat >/dev/null; echo note >&2');
    assert.deepEqual([quiet.status, quiet.stdout, quiet.stderr], [0, '', 'note\n'], name);
    const refused = loneKept(name, 'cat >/dev/null; echo no >&2; exit 2');
    assert.deepEqual([refused.status, refused.stderr], [2, 'no\n'], name);
  }
  const allow = loneKept('peer-taint-gate.sh', `cat >/dev/null; printf '%s\\n' '${PEER_ALLOW}'`);
  assert.deepEqual([allow.status, allow.stdout], [0, `${PEER_ALLOW}\n`], allow.stderr);
  assert.equal(loneKept('block-agent-native-egress.sh', `cat >/dev/null; printf '%s\\n' '${PEER_ALLOW}'`).status, 2);
  for (const other of ['{}', PEER_ALLOW.replace('"allow"', '"ask"')]) {
    assert.equal(loneKept('peer-taint-gate.sh', `cat >/dev/null; printf '%s\\n' '${other}'`).status, 2, other);
  }
});

test('the deadline of a kept check in its own entry sits under the host timeout of that entry', () => {
  const { LONE_KEPT_TIMEOUT_MS } = require('./run-hook-with-bash.js');
  const file = join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'hooks.json');
  const hooks = JSON.parse(readFileSync(file, 'utf8')).hooks.PreToolUse.flatMap((group) => group.hooks);
  assert.deepEqual([...LONE_KEPT_TIMEOUT_MS.keys()], LONE_KEPT);
  const entryOf = (name) => hooks.find((hook) => hook.command.includes(`/${name}"`) && !hook.command.includes(' --each '));
  const wired = LONE_KEPT.filter(entryOf);
  assert.deepEqual(wired, ['block-agent-native-egress.sh', 'peer-taint-gate.sh']);
  for (const name of wired) {
    const ms = LONE_KEPT_TIMEOUT_MS.get(name);
    assert.ok(ms < entryOf(name).timeout * 1000, `${name}: ${ms}`);
  }
});

test('readiness residuals: the guard basename is registered with the must-run members', () => {
  assert.equal(MUST_RUN_CHAIN_MEMBERS.has(READINESS_GUARD), true);
});

test('readiness residuals: chain delivery passes the valid allow and relays the valid deny unchanged', () => {
  const allow = readinessChainRun(READINESS_BODIES.allow, { HIMMEL_READINESS: '1' });
  assert.equal(allow.result.status, 0, allow.result.stderr);
  assert.equal(allow.result.stderr, '');
  assert.equal(allow.laterRan, true, 'a valid allow must let the chain reach the next member');
  assert.equal(allow.member.outcome, 'allow');

  const deny = readinessChainRun(READINESS_BODIES.deny, { HIMMEL_READINESS: '1' });
  assert.equal(deny.result.status, 2);
  assert.equal(deny.result.stdout, `${READINESS_DENY}\n`);
  assert.equal(deny.laterRan, false, 'a valid deny ends the chain');
  assert.equal(deny.member.outcome, 'deny');
  assert.equal(deny.member.reason, 'RULE');
});

for (const [label, body, code] of [['rc1', READINESS_BODIES.rc1, 1], ['rc3', READINESS_BODIES.rc3, 3]]) {
  test(`readiness residuals: chain delivery denies a guard that exits ${code} instead of carrying it as non-blocking`, () => {
    const run = readinessChainRun(body, { HIMMEL_READINESS: '1' });
    assert.equal(run.result.status, 2, `${label}: ${run.result.stderr}`);
    assert.match(run.result.stderr, new RegExp(`DENY ${READINESS_GUARD.replace(/\./g, '\\.')} \\(rc=${code}\\)`));
    assert.equal(run.laterRan, false, 'the next member must not decide in the guard\'s place');
    assert.equal(run.member.outcome, 'deny');
    assert.equal(run.member.reason, 'CRASH');
  });
}

for (const [label, body] of [['plain text', READINESS_BODIES.garbage], ['a JSON allow envelope', READINESS_BODIES.allowJson]]) {
  test(`readiness residuals: chain delivery denies ${label} on exit 0`, () => {
    const run = readinessChainRun(body, { HIMMEL_READINESS: '1' });
    assert.equal(run.result.status, 2, run.result.stderr);
    assert.match(run.result.stderr, /DENY guard-readiness-tools\.sh \(output on exit 0\)/);
    assert.equal(run.result.stdout, '', 'the malformed output is not relayed as a decision');
    assert.equal(run.laterRan, false);
    assert.equal(run.member.outcome, 'deny');
    assert.equal(run.member.reason, 'PROTOCOL');
  });
}

test('readiness residuals: chain delivery denies a guard killed by a signal and names it', () => {
  const run = readinessChainRun(READINESS_BODIES.sigkill, { HIMMEL_READINESS: '1' });
  assert.equal(run.result.status, 2, run.result.stderr);
  assert.match(run.result.stderr, /DENY guard-readiness-tools\.sh \(signal SIGKILL\)/);
  assert.equal(run.laterRan, false);
  assert.equal(run.member.reason, 'CRASH');
});

test('readiness residuals: chain delivery denies a guard that outruns its window instead of skipping it', () => {
  const run = readinessChainRun(READINESS_BODIES.hang, { HIMMEL_READINESS: '1', RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500' });
  assert.equal(run.result.status, 2, run.result.stderr);
  assert.match(
    run.result.stderr,
    /DENY guard-readiness-tools\.sh \(budget=500ms elapsed=\d+ms\) — must-run guard did not evaluate this call; failing closed\./,
  );
  assert.equal(run.laterRan, false, 'a timed-out readiness guard must not be skipped past');
  assert.equal(run.member.outcome, 'deny');
  assert.equal(run.member.reason, 'ETIMEDOUT');
});

test('readiness residuals: chain delivery denies a guard the entry deadline leaves no safe window for', () => {
  const run = readinessChainRun(READINESS_BODIES.allow, {
    HIMMEL_READINESS: '1',
    RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '1000',
    RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '900',
  });
  assert.equal(run.result.status, 2, run.result.stderr);
  assert.match(run.result.stderr, /DENY guard-readiness-tools\.sh \(entry deadline exhausted\)/);
  assert.equal(run.guardRan, false, 'denied before it was spawned');
  assert.equal(run.member.reason, 'ENTRY_DEADLINE');
});

test('readiness residuals: chain delivery refuses a chain whose guard file is missing', () => {
  withChain((dir) => {
    const result = runChain(dir, [join(dir, 'nowhere', READINESS_GUARD), 'allow.sh']);
    assert.equal(result.status, 2);
    assert.match(result.stderr, /chain member not found: .*guard-readiness-tools\.sh; refusing to run chain/);
    assert.equal(ran(dir, 'allow.sh'), false);
  });
});

test('readiness residuals: the chain verdict does not depend on the readiness marker', () => {
  for (const [label, body, pattern] of [
    ['rc1', READINESS_BODIES.rc1, /DENY guard-readiness-tools\.sh \(rc=1\)/],
    ['garbage', READINESS_BODIES.garbage, /DENY guard-readiness-tools\.sh \(output on exit 0\)/],
  ]) {
    const run = readinessChainRun(body);
    assert.equal(run.result.status, 2, `${label}: ${run.result.stderr}`);
    assert.match(run.result.stderr, pattern);
  }
  const allow = readinessChainRun(READINESS_BODIES.allow);
  assert.equal(allow.result.status, 0, allow.result.stderr);
});

test('readiness residuals: lone delivery passes the valid allow and relays the valid deny unchanged', () => {
  const allow = readinessLoneRun(READINESS_BODIES.allow, { HIMMEL_READINESS: '1' });
  assert.equal(allow.status, 0, allow.stderr);
  assert.equal(allow.stdout, '');
  assert.equal(allow.stderr, '');

  const deny = readinessLoneRun(READINESS_BODIES.deny, { HIMMEL_READINESS: '1' });
  assert.equal(deny.status, 2);
  assert.equal(deny.stdout, `${READINESS_DENY}\n`);
});

test('readiness residuals: a vouched lone allow stays silent without consuming the unvouched notice', () => {
  const fs = require('node:fs');
  const dir = makeTmpDir('hook-bash-readiness-vouched-');
  const pins = join(dir, 'pins');
  const rel = `scripts/hooks/${READINESS_GUARD}`;
  const hookDir = join(dir, 'scripts', 'hooks');
  const sid = 'readiness-vouched';
  try {
    fs.mkdirSync(hookDir, { recursive: true });
    fs.mkdirSync(pins);
    readinessMember(hookDir, READINESS_GUARD, READINESS_BODIES.allow);
    writeFileSync(join(pins, `${sid}.json`), JSON.stringify({ session_id: sid, pins: { [rel]: gitBlobSha1(readFileSync(join(dir, rel))) } }));
    writeFileSync(join(pins, `${sid}.recorder`), 'done');
    const env = readinessEnv({ HIMMEL_READINESS: '1', CLAUDE_PROJECT_DIR: dir, HIMMEL_HOOK_INTEGRITY_DIR: pins, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '' });
    const run = () => spawnSync(process.execPath, [LAUNCHER, ...READINESS_LONE_ARGS, join(dir, rel)], {
      encoding: 'utf8', input: JSON.stringify({ session_id: sid, hook_event_name: 'PreToolUse', tool_name: 'mcp__readiness__inspect', tool_input: {} }), env,
    });
    const before = readdirSync(pins).sort();
    const vouched = run();
    assert.equal(vouched.status, 0, vouched.stderr);
    assert.equal(vouched.stdout, '');
    assert.equal(vouched.stderr, '');
    assert.deepEqual(readdirSync(pins).sort(), before, 'capture alone must not create the notice flag');

    rmSync(join(pins, `${sid}.json`));
    writeFileSync(join(pins, `${sid}.recorder`), 'failed');
    const unvouched = run();
    assert.equal(unvouched.status, 0, unvouched.stderr);
    assert.match(JSON.parse(unvouched.stdout).systemMessage, /ran UNVERIFIED/);
    assert.equal(existsSync(join(pins, `${sid}.recorder-notified`)), true, 'a genuinely unvouched session still gets its notice');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('readiness residuals: whitespace stdout is a protocol fault in chain and lone delivery', () => {
  const body = "printf '\\n'; exit 0";
  const chain = readinessChainRun(body, { HIMMEL_READINESS: '1' });
  assert.equal(chain.result.status, 2, chain.result.stderr);
  assert.equal(chain.member.reason, 'PROTOCOL');
  assert.equal(chain.laterRan, false);
  const lone = readinessLoneRun(body, { HIMMEL_READINESS: '1' });
  assert.equal(lone.status, 2, lone.stderr);
  assert.match(lone.stderr, /output on exit 0/);
});

test('readiness residuals: stderr alone does not turn an allow into a protocol fault', () => {
  const body = "printf 'fixture-warning\\n' >&2; exit 0";
  const chain = readinessChainRun(body, { HIMMEL_READINESS: '1' });
  assert.equal(chain.result.status, 0, chain.result.stderr);
  assert.equal(chain.laterRan, true);
  const lone = readinessLoneRun(body, { HIMMEL_READINESS: '1' });
  assert.equal(lone.status, 0, lone.stderr);
  assert.equal(lone.stdout, '');
  assert.equal(lone.stderr, 'fixture-warning\n');
});

for (const [label, body, code] of [['rc1', READINESS_BODIES.rc1, 1], ['rc3', READINESS_BODIES.rc3, 3]]) {
  test(`readiness residuals: lone delivery denies a guard that exits ${code} in the readiness context only`, () => {
    const ready = readinessLoneRun(body, { HIMMEL_READINESS: '1' });
    assert.equal(ready.status, 2, `${label}: ${ready.stderr}`);
    assert.match(ready.stderr, new RegExp(`DENY ${READINESS_GUARD.replace(/\./g, '\\.')} \\(rc=${code}\\)`));
    const generic = readinessLoneRun(body, {});
    assert.equal(generic.status, code, 'outside the readiness context the exit code passes through as before');
  });
}

test('readiness residuals: lone delivery denies output on exit 0 in the readiness context only', () => {
  const ready = readinessLoneRun(READINESS_BODIES.garbage, { HIMMEL_READINESS: '1' });
  assert.equal(ready.status, 2, ready.stderr);
  assert.match(ready.stderr, /DENY guard-readiness-tools\.sh \(output on exit 0\)/);
  assert.equal(ready.stdout, '', 'the malformed output is not passed on');
  const envelope = readinessLoneRun(READINESS_BODIES.allowJson, { HIMMEL_READINESS: '1' });
  assert.equal(envelope.status, 2, envelope.stderr);
  const generic = readinessLoneRun(READINESS_BODIES.garbage, {});
  assert.equal(generic.status, 0, generic.stderr);
  assert.equal(generic.stdout, 'garbage', 'outside the readiness context the output streams through as before');
});

test('readiness residuals: lone delivery treats any marker value other than exactly 1 as the generic context', () => {
  const missing = join(tmpdir(), 'nowhere', READINESS_GUARD);
  for (const value of ['0', '', 'yes', '01', '1 ']) {
    const rc1 = readinessLoneRun(READINESS_BODIES.rc1, { HIMMEL_READINESS: value });
    assert.equal(rc1.status, 1, `HIMMEL_READINESS=${JSON.stringify(value)}: ${rc1.stderr}`);
    const garbage = readinessLoneRun(READINESS_BODIES.garbage, { HIMMEL_READINESS: value });
    assert.equal(garbage.status, 0, `HIMMEL_READINESS=${JSON.stringify(value)}: ${garbage.stderr}`);
    assert.equal(garbage.stdout, 'garbage');
    const gone = spawnSync(process.execPath, [LAUNCHER, ...READINESS_LONE_ARGS, missing], {
      encoding: 'utf8',
      env: readinessEnv({ HIMMEL_READINESS: value }),
    });
    assert.equal(gone.status, 0, `HIMMEL_READINESS=${JSON.stringify(value)}: ${gone.stderr}`);
  }
});

test('readiness residuals: lone delivery denies a guard killed by a signal', () => {
  const ready = readinessLoneRun(READINESS_BODIES.sigkill, { HIMMEL_READINESS: '1' });
  assert.equal(ready.status, 2, ready.stderr);
  assert.match(ready.stderr, /DENY guard-readiness-tools\.sh \(signal SIGKILL\)/);
});

test('readiness residuals: lone delivery names the signal of a guard killed before its input is written', () => {
  const overPipeBuffer = JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command: 'echo hi', padding: 'x'.repeat(8 * 1024 * 1024) } });
  const ready = readinessLoneRun(READINESS_BODIES.sigkill, { HIMMEL_READINESS: '1' }, { input: overPipeBuffer });
  assert.equal(ready.status, 2, ready.stderr);
  assert.match(ready.stderr, /DENY guard-readiness-tools\.sh \(signal SIGKILL\)/);
  assert.doesNotMatch(ready.stderr, /failed to start/);
});

test('readiness residuals: lone delivery denies a stalled guard at its own deadline, with the stalled child gone', () => {
  const started = Date.now();
  const ready = readinessLoneRun('sleep 30 & wait', { HIMMEL_READINESS: '1', RUN_HOOK_LONE_GUARD_TIMEOUT_MS: '700' });
  const elapsed = Date.now() - started;
  assert.equal(ready.status, 2, ready.stderr);
  assert.match(ready.stderr, /DENY guard-readiness-tools\.sh \(deadline 700ms\)/);
  assert.equal(ready.stdout, '', 'a deadline deny carries no stdout');
  assert.ok(elapsed < 8000, `the deny came at the deadline, not after the stalled child (${elapsed}ms)`);
});

test('readiness residuals: the lone deadline kills the stalled grandchild, not just the guard', () => {
  const dir = makeTmpDir('hook-bash-readiness-grandchild-');
  const pidFile = join(dir, 'grandchild.pid');
  try {
    readinessMember(dir, READINESS_GUARD, `sleep 30 & echo $! > '${pidFile}'; wait`);
    const started = Date.now();
    const ready = spawnSync(process.execPath, [LAUNCHER, ...READINESS_LONE_ARGS, join(dir, READINESS_GUARD)], {
      encoding: 'utf8',
      input: PAYLOAD,
      env: readinessEnv({ HIMMEL_READINESS: '1', RUN_HOOK_LONE_GUARD_TIMEOUT_MS: '700' }),
    });
    const elapsed = Date.now() - started;
    assert.equal(ready.status, 2, ready.stderr);
    assert.ok(elapsed < 8000, `the deny came at the deadline, not after the grandchild's own exit (${elapsed}ms)`);
    const pid = Number(readFileSync(pidFile, 'utf8').trim());
    assert.ok(pid > 1, 'the guard recorded its grandchild');
    const hasProcfs = existsSync('/proc/self/stat');
    const isAlive = () => {
      try { process.kill(pid, 0); } catch (_e) { return false; }
      try { return readFileSync(`/proc/${pid}/stat`, 'utf8').replace(/^.*\) /, '').charAt(0) !== 'Z'; } catch (_e) { return true; }
    };
    let alive = true;
    const until = Date.now() + 3000;
    while (alive && Date.now() < until) {
      alive = isAlive();
      if (alive) spawnSync('sleep', ['0.1']);
    }
    alive = isAlive();
    if (alive) {
      try { process.kill(pid, 'SIGKILL'); } catch (_e) { alive = false; }
    }
    if (hasProcfs) assert.equal(alive, false, 'the stalled grandchild is gone after the deadline');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('readiness residuals: the lone deadline default sits under the host timeout the readiness guard had', () => {
  const { DEFAULT_LONE_GUARD_TIMEOUT_MS } = require('./run-hook-with-bash.js');
  const hooks = JSON.parse(readFileSync(join(HERE, 'fixtures', 'former-ops-hooks.json'), 'utf8'));
  const entry = hooks.hooks.PreToolUse.flatMap((group) => group.hooks).find((hook) => hook.command.includes(READINESS_GUARD) && !hook.command.includes(' --each '));
  assert.ok(entry && entry.timeout > 0, 'the former list holds the readiness guard with a timeout');
  assert.ok(DEFAULT_LONE_GUARD_TIMEOUT_MS > 0 && DEFAULT_LONE_GUARD_TIMEOUT_MS < entry.timeout * 1000, String(DEFAULT_LONE_GUARD_TIMEOUT_MS));
});

test('readiness residuals: the lone deadline override can only lower the default, and a fractional value still denies', () => {
  const { DEFAULT_LONE_GUARD_TIMEOUT_MS, loneGuardTimeoutMs } = require('./run-hook-with-bash.js');
  const saved = process.env.RUN_HOOK_LONE_GUARD_TIMEOUT_MS;
  try {
    process.env.RUN_HOOK_LONE_GUARD_TIMEOUT_MS = '999999';
    assert.equal(loneGuardTimeoutMs(), DEFAULT_LONE_GUARD_TIMEOUT_MS);
    process.env.RUN_HOOK_LONE_GUARD_TIMEOUT_MS = '700.5';
    assert.equal(loneGuardTimeoutMs(), 700);
    process.env.RUN_HOOK_LONE_GUARD_TIMEOUT_MS = '0.4';
    assert.equal(loneGuardTimeoutMs(), 1);
  } finally {
    if (saved === undefined) delete process.env.RUN_HOOK_LONE_GUARD_TIMEOUT_MS;
    else process.env.RUN_HOOK_LONE_GUARD_TIMEOUT_MS = saved;
  }
  const ready = readinessLoneRun('sleep 30 & wait', { HIMMEL_READINESS: '1', RUN_HOOK_LONE_GUARD_TIMEOUT_MS: '700.5' });
  assert.equal(ready.status, 2, ready.stderr);
  assert.match(ready.stderr, /DENY guard-readiness-tools\.sh \(deadline 700ms\)/);
});

test('readiness residuals: a guard inside the lone deadline is unchanged, and outside the readiness context no deadline applies', () => {
  const quick = readinessLoneRun('sleep 0.2', { HIMMEL_READINESS: '1', RUN_HOOK_LONE_GUARD_TIMEOUT_MS: '5000' });
  assert.equal(quick.status, 0, quick.stderr);
  assert.equal(quick.stdout, '');
  const generic = readinessLoneRun('sleep 1.2', { RUN_HOOK_LONE_GUARD_TIMEOUT_MS: '300' });
  assert.equal(generic.status, 0, generic.stderr);
});

test('readiness residuals: lone delivery keeps the parsed condition for a missing guard', () => {
  const missing = join(tmpdir(), 'nowhere', READINESS_GUARD);
  const ready = spawnSync(process.execPath, [LAUNCHER, ...READINESS_LONE_ARGS, missing], {
    encoding: 'utf8',
    env: readinessEnv({ HIMMEL_READINESS: '1' }),
  });
  assert.equal(ready.status, 2);
  assert.equal(ready.stderr, 'guard-readiness-tools: hook script missing while HIMMEL_READINESS=1 (stale checkout?) - failing closed\n');
  const generic = spawnSync(process.execPath, [LAUNCHER, ...READINESS_LONE_ARGS, missing], {
    encoding: 'utf8',
    env: readinessEnv({}),
  });
  assert.equal(generic.status, 0, generic.stderr);
});

test('readiness residuals: an ordinary guard keeps the non-blocking rc1 and the plain stdout in a chain and alone', () => {
  const chainRc1 = readinessChainRun(READINESS_BODIES.rc1, { HIMMEL_READINESS: '1' }, 'exit1-ordinary.sh');
  assert.notEqual(chainRc1.result.status, 2, chainRc1.result.stderr);
  assert.equal(chainRc1.laterRan, true, 'an ordinary guard\'s rc1 stays a carried non-blocking error');
  assert.equal(chainRc1.member.outcome, 'error');
  assert.equal(chainRc1.member.reason, 'rc=1');
  const chainGarbage = readinessChainRun(READINESS_BODIES.garbage, { HIMMEL_READINESS: '1' }, 'plain-ordinary.sh');
  assert.equal(chainGarbage.result.status, 0, chainGarbage.result.stderr);
  assert.equal(chainGarbage.laterRan, true);
  const loneRc1 = readinessLoneRun(READINESS_BODIES.rc1, { HIMMEL_READINESS: '1' }, { name: 'exit1-ordinary.sh' });
  assert.equal(loneRc1.status, 1, loneRc1.stderr);
  const loneGarbage = readinessLoneRun(READINESS_BODIES.garbage, { HIMMEL_READINESS: '1' }, { name: 'plain-ordinary.sh' });
  assert.equal(loneGarbage.status, 0, loneGarbage.stderr);
  assert.equal(loneGarbage.stdout, 'garbage');
});

test('readiness residuals: the judge guards keep their own policy in a chain and alone', () => {
  const scope = readinessChainRun(READINESS_BODIES.rc1, { HIMMEL_READINESS: '1' }, 'guard-judge-write-scope.sh');
  assert.equal(scope.result.status, 2, scope.result.stderr);
  assert.match(scope.result.stderr, /DENY guard-judge-write-scope\.sh \(rc=1\)/);
  const scopeGarbage = readinessChainRun(READINESS_BODIES.garbage, { HIMMEL_READINESS: '1' }, 'guard-judge-write-scope.sh');
  assert.equal(scopeGarbage.result.status, 0, 'must-run alone does not make plain stdout on exit 0 a refusal');
  assert.equal(scopeGarbage.laterRan, true);
  const loneRc1 = readinessLoneRun(READINESS_BODIES.rc1, { HIMMEL_READINESS: '1' }, { name: 'guard-judge-writes.sh' });
  assert.equal(loneRc1.status, 1, loneRc1.stderr);
  const loneGarbage = readinessLoneRun(READINESS_BODIES.garbage, { HIMMEL_READINESS: '1' }, { name: 'guard-judge-writes.sh' });
  assert.equal(loneGarbage.status, 0, loneGarbage.stderr);
  assert.equal(loneGarbage.stdout, 'garbage');
  const plainLone = readinessLoneRun(READINESS_BODIES.rc1, { HIMMEL_WORKER: '1' }, {
    name: 'block-worker-write-fence.sh',
    args: ['--optional', '--fail-closed-when', 'HIMMEL_WORKER=1'],
  });
  assert.equal(plainLone.status, 1, 'another guard under its own --fail-closed-when keeps the passthrough');
});

test('readiness residuals: the real guard is allowed for its two tools and denied for others, in a chain and alone', (t) => {
  const real = join(HERE, READINESS_GUARD);
  assert.ok(existsSync(real), 'the guard script ships next to the runner');
  if (!(process.env.PATH || '').split(':').some((d) => existsSync(join(d, 'jq')))) {
    t.skip('jq unavailable: real readiness guard fixture not run');
    return;
  }
  const call = (args, tool) => spawnSync(process.execPath, [LAUNCHER, ...args, real], {
    encoding: 'utf8',
    input: JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: tool, tool_input: {} }),
    env: readinessEnv({ HIMMEL_READINESS: '1' }),
  });
  for (const args of [['--chain'], READINESS_LONE_ARGS]) {
    for (const tool of ['mcp__readiness__inspect', 'mcp__readiness__act']) {
      const allow = call(args, tool);
      assert.equal(allow.status, 0, `${args[0]} ${tool}: ${allow.stderr}`);
      assert.equal(allow.stdout, '');
    }
    const deny = call(args, 'Bash');
    assert.equal(deny.status, 2, `${args[0]} Bash`);
    assert.match(deny.stdout, /readiness tool-deny: not-allowed/);
  }
});

const SIGNALS_OFF = { RUN_HOOK_CHAIN_SLOW_LOAD_RATIO: '1000', RUN_HOOK_CHAIN_SLOW_PACE_MS: '600000' };
const SLOW_PACE = { RUN_HOOK_CHAIN_SLOW_LOAD_RATIO: '1000', RUN_HOOK_CHAIN_SLOW_PACE_MS: '200' };
const LOAD_ONLY = { RUN_HOOK_CHAIN_SLOW_LOAD_RATIO: '0', RUN_HOOK_CHAIN_SLOW_PACE_MS: '600000' };
const SLOW_WINDOW = { RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000', RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '2000' };
const SLOW_ADVISORIES = [['adv-slow-1.sh', 'sleep 0.3'], ['adv-slow-2.sh', 'sleep 0.3'], ['adv-slow-3.sh', 'sleep 0.3']];

function withSlowChain(members, fn) {
  const dir = makeTmpDir('hook-bash-slow-');
  const cleanup = () => rmSync(dir, { recursive: true, force: true });
  let out;
  try {
    for (const [name, body] of members) {
      writeFileSync(join(dir, name), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\n${body}\n`);
      chmodSync(join(dir, name), 0o755);
    }
    out = fn(dir, members.map(([name]) => join(dir, name)));
  } catch (err) {
    cleanup();
    throw err;
  }
  if (out && typeof out.then === 'function') return out.finally(cleanup);
  cleanup();
  return out;
}

function slowEnv(dir, env) {
  const inherited = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('RUN_HOOK_CHAIN_')));
  return { ...inherited, RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl'), RUN_HOOK_CHAIN_RUN_LOG: join(dir, 'runs.jsonl'), ...env };
}

function runDeclared(dir, paths, { option = null, env = {} } = {}) {
  const args = [LAUNCHER, '--chain', ...(option ? [option] : []), ...paths];
  const result = spawnSync(process.execPath, args, { encoding: 'utf8', input: PAYLOAD, env: slowEnv(dir, env) });
  const rows = jsonlRows(join(dir, 'runs.jsonl'));
  return { result, row: rows.length ? rows[rows.length - 1] : null };
}

const memberEntry = (row, name) => (row && Array.isArray(row.members) ? row.members.find((m) => m.member === name) : undefined);

test('R1: a slow chain that declares its ceiling lets an ordinary allowed call through', () => {
  withSlowChain([...SLOW_ADVISORIES, ['block-read-secrets.sh', 'sleep 2.5']], (dir, paths) => {
    const env = { ...SLOW_WINDOW, ...SLOW_PACE };
    const { result, row } = runDeclared(dir, paths, { option: '--entry-timeout-s=61', env });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(row.host.stretched, 1);
    assert.equal(row.host.declaredS, 61);
    const entry = memberEntry(row, 'block-read-secrets.sh');
    assert.equal(entry.stretched, true);
    assert.equal(entry.budget, 8000);
    assert.equal(entry.baseBudget, 2000);
  });
});

test('R1-N: a must-run guard that refuses on a slow host stays refused, with its own reason', () => {
  const body = "sleep 2.5; printf 'secret read refused by the guard\\n' >&2; exit 2";
  withSlowChain([...SLOW_ADVISORIES, ['block-read-secrets.sh', body]], (dir, paths) => {
    const { result } = runDeclared(dir, paths, { option: '--entry-timeout-s=61', env: { ...SLOW_WINDOW, ...SLOW_PACE } });
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /secret read refused by the guard/);
    assert.doesNotMatch(result.stderr, /did not evaluate this call/);
  });
});

test('R1-C: a must-run guard that crashes on a slow host stays refused', () => {
  withSlowChain([...SLOW_ADVISORIES, ['block-read-secrets.sh', 'sleep 2.5; exit 1']], (dir, paths) => {
    const { result, row } = runDeclared(dir, paths, { option: '--entry-timeout-s=61', env: { ...SLOW_WINDOW, ...SLOW_PACE } });
    assert.equal(result.status, 2, result.stderr);
    assert.ok(row, `no run row: ${result.stderr}`);
    const entry = memberEntry(row, 'block-read-secrets.sh');
    assert.equal(entry.outcome, 'deny');
    assert.equal(entry.reason, 'CRASH');
    assert.equal(row.host.stretched, 1);
  });
});

test('R2: on a fast host a declared chain keeps today\'s window', () => {
  const advisories = [['adv-fast-1.sh', ':'], ['adv-fast-2.sh', ':'], ['adv-fast-3.sh', ':']];
  withSlowChain([...advisories, ['block-read-secrets.sh', 'sleep 2.5']], (dir, paths) => {
    const { result, row } = runDeclared(dir, paths, { option: '--entry-timeout-s=61', env: { ...SLOW_WINDOW, ...SIGNALS_OFF } });
    assert.equal(result.status, 2, result.stderr);
    assert.ok(row, `no run row: ${result.stderr}`);
    const entry = memberEntry(row, 'block-read-secrets.sh');
    assert.equal(entry.reason, 'ETIMEDOUT');
    assert.equal(entry.budget, 2000);
    assert.equal(row.host.stretched, 0);
  });
});

test('R2b: a chain with no declared ceiling keeps today\'s window at a slow pace', () => {
  withSlowChain([...SLOW_ADVISORIES, ['block-read-secrets.sh', 'sleep 2.5']], (dir, paths) => {
    const { result, row } = runDeclared(dir, paths, { env: { ...SLOW_WINDOW, ...SLOW_PACE } });
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY block-read-secrets\.sh \(budget=2000ms /);
    assert.equal(memberEntry(row, 'block-read-secrets.sh').reason, 'ETIMEDOUT');
    assert.ok(row.host, 'the run row carries a host field');
    assert.equal(row.host.declaredS, null);
    assert.equal(row.host.stretched, 0);
    assert.equal(row.host.loadRatio, null);
  });
});

test('R3: with no earlier member the load signal stretches a declared chain', () => {
  withSlowChain([['block-read-secrets.sh', 'sleep 2.5']], (dir, paths) => {
    const { result, row } = runDeclared(dir, paths, { option: '--entry-timeout-s=61', env: { ...SLOW_WINDOW, ...LOAD_ONLY } });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(typeof row.host.loadRatio, 'number');
    assert.equal(row.host.stretched, 1);
  });
});

test('R3-N: a must-run guard stretched by load that refuses stays refused, with its own reason', () => {
  const body = "sleep 2.5; printf 'refused under load\\n' >&2; exit 2";
  withSlowChain([['block-read-secrets.sh', body]], (dir, paths) => {
    const { result } = runDeclared(dir, paths, { option: '--entry-timeout-s=61', env: { ...SLOW_WINDOW, ...LOAD_ONLY } });
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /refused under load/);
    assert.doesNotMatch(result.stderr, /did not evaluate this call/);
  });
});

function runWithLateStdin(args, env, delayMs) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, args, { env });
    let stderr = '';
    child.stdout.resume();
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    const timer = setTimeout(() => child.stdin.end(PAYLOAD), delayMs);
    const hang = setTimeout(() => child.kill('SIGKILL'), 15000);
    child.on('close', (status) => {
      clearTimeout(timer);
      clearTimeout(hang);
      resolve({ status, stderr });
    });
  });
}

async function retryFlakyAsync(fn, expectedMessages, attempts = 3) {
  const messages = Array.isArray(expectedMessages) ? expectedMessages : [expectedMessages];
  for (let i = 1; i <= attempts; i++) {
    try {
      await fn();
      return;
    } catch (err) {
      if (!(err instanceof assert.AssertionError) || !messages.some((m) => err.message.includes(m)) || i === attempts) throw err;
    }
  }
}

test('R4: a stretched window never passes the declared deadline, measured from process start', async () => {
  const late = 'the chain ended later than its declared deadline';
  await retryFlakyAsync(() => withSlowChain([...SLOW_ADVISORIES, ['block-read-secrets.sh', 'sleep 30']], async (dir, paths) => {
    const env = slowEnv(dir, { ...SLOW_WINDOW, ...SLOW_PACE, RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '57000' });
    const started = Date.now();
    const result = await runWithLateStdin([LAUNCHER, '--chain', '--entry-timeout-s=61', ...paths], env, 1000);
    const wall = Date.now() - started;
    assert.equal(result.status, 2, result.stderr);
    assert.ok(wall < 15000, `hang guard: the chain ran ${wall}ms`);
    const rows = jsonlRows(join(dir, 'runs.jsonl'));
    const row = rows[rows.length - 1];
    assert.ok(row, `no run row: ${result.stderr}`);
    assert.ok(row.host.preClockMs >= 900, `stdin was held back 1 s, preClockMs=${row.host.preClockMs}`);
    assert.ok(row.elapsed + row.host.preClockMs <= 4700, `${late}: elapsed=${row.elapsed} preClockMs=${row.host.preClockMs}`);
  }), [late, 'stdin was held back']);
});

test('R4b: on a fast host a declared chain still ends by its declared deadline, whatever the entry default', async () => {
  const late = 'the chain ended later than its declared deadline';
  await retryFlakyAsync(() => withSlowChain([['block-read-secrets.sh', 'sleep 30']], async (dir, paths) => {
    const env = slowEnv(dir, {
      ...SIGNALS_OFF,
      RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '10000',
      RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '180000',
      RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '57000',
    });
    const result = await runWithLateStdin([LAUNCHER, '--chain', '--entry-timeout-s=61', ...paths], env, 0);
    assert.equal(result.status, 2, result.stderr);
    const rows = jsonlRows(join(dir, 'runs.jsonl'));
    const row = rows[rows.length - 1];
    assert.ok(row, `no run row: ${result.stderr}`);
    assert.equal(row.host.stretched, 0);
    const entry = memberEntry(row, 'block-read-secrets.sh');
    assert.ok(['ETIMEDOUT', 'ENTRY_DEADLINE'].includes(entry.reason), `denied by the deadline: reason=${entry.reason}`);
    assert.ok(entry.budget < 4000, `the window is capped by the declared deadline: budget=${entry.budget}`);
    assert.ok(row.elapsed + row.host.preClockMs <= 4700, `${late}: elapsed=${row.elapsed} preClockMs=${row.host.preClockMs}`);
  }), late);
});

test('R6: the load read and the slow signal never throw', () => {
  const { readLoadRatio, hostSlow } = require('./run-hook-with-bash.js');
  assert.equal(typeof readLoadRatio, 'function', 'readLoadRatio is exported');
  assert.equal(typeof hostSlow, 'function', 'hostSlow is exported');
  const boom = () => { throw new Error('boom'); };
  assert.equal(readLoadRatio({ loadavg: boom, availableParallelism: () => 4 }), null);
  assert.equal(readLoadRatio({ loadavg: () => [8, 0, 0], cpus: boom }), null);
  assert.equal(readLoadRatio({ loadavg: () => [3, 0, 0] }), 3);
  assert.equal(readLoadRatio({ loadavg: () => [8, 0, 0], availableParallelism: () => 4 }), 2);
  const throwingCtx = { get loadRatio() { throw new Error('boom'); } };
  assert.equal(hostSlow(throwingCtx, { paceSamples: [], memberTimings: [], pace: null }), false);
  const st = {
    paceSamples: [10],
    memberTimings: [{ basename: 'adv.sh', elapsedMs: 15000, startedAt: 0 }, { basename: 'b.sh', elapsedMs: 10, startedAt: 0 }],
    pace: null,
  };
  assert.equal(hostSlow({ loadRatio: null }, st), false);
  assert.equal(st.pace, null, 'a skipped member is not a pace sample');
});

test('R6 chain: a failed load read never counts as slow, even at load mark 0', () => {
  withSlowChain([['block-read-secrets.sh', 'sleep 2.5']], (dir, paths) => {
    const stub = join(dir, 'loadavg-throws.cjs');
    writeFileSync(stub, "require('node:os').loadavg = () => { throw new Error('stubbed loadavg'); };\n");
    const env = { ...SLOW_WINDOW, ...LOAD_ONLY, NODE_OPTIONS: `--require "${stub}"` };
    const { result, row } = runDeclared(dir, paths, { option: '--entry-timeout-s=61', env });
    assert.equal(result.status, 2, result.stderr);
    assert.ok(row, `no run row: ${result.stderr}`);
    const entry = memberEntry(row, 'block-read-secrets.sh');
    assert.equal(entry.reason, 'ETIMEDOUT');
    assert.equal(entry.budget, 2000);
    assert.equal(row.host.loadRatio, null);
    assert.equal(row.host.stretched, 0);
  });
});

test('R7: every other spelling of the ceiling option is refused before any member runs', () => {
  withSlowChain([['allow.sh', ':']], (dir, [member]) => {
    const spellings = [
      ...['60', '0', 'abc', '601', '0180', '1e2', '0x78', '+180', '180.0', '$X'].map((v) => ['--chain', `--entry-timeout-s=${v}`, member]),
      ['--chain', '--entry-timeout"-s=180"', member],
      ['--entry-timeout-s=180', member],
      ['--entry-timeout-s=180', '--chain', member],
      ['--chain', '--entry-timeout-s=180', '--entry-timeout-s=180', member],
      ['--chain', '--lifecycle', '--entry-timeout-s=180', member],
      ['--chain', '--entry-timeout-s=180', '--lifecycle', member],
      ['--chain', '--entry-timeout-s', '180', member],
      ['--chain', member, '--entry-timeout-s=180'],
    ];
    for (const args of spellings) {
      const result = spawnSync(process.execPath, [LAUNCHER, ...args], { encoding: 'utf8', input: PAYLOAD, env: slowEnv(dir, SIGNALS_OFF) });
      assert.equal(result.status, 2, `${args.join(' ')}: ${result.stderr}`);
      assert.match(result.stderr, /entry-timeout/, args.join(' '));
      assert.equal(ran(dir, 'allow.sh'), false, `${args.join(' ')} ran a member`);
    }
  });
});

test('R8: after a stretch, a later fast must-run member is judged against the declared deadline', () => {
  const members = [
    ['block-read-secrets.sh', 'sleep 2.5'],
    ['adv-fast.sh', ':'],
    ['block-destructive-commands.sh', ':'],
  ];
  withSlowChain(members, (dir, paths) => {
    const env = { ...SLOW_WINDOW, ...LOAD_ONLY, RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '3000' };
    const { result, row } = runDeclared(dir, paths, { option: '--entry-timeout-s=61', env });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(ran(dir, 'block-destructive-commands.sh'), true);
    const second = memberEntry(row, 'block-destructive-commands.sh');
    assert.equal(second.outcome, 'allow');
    assert.equal(second.stretched, undefined);
    assert.ok(second.budget >= 500, `budget=${second.budget}`);
  });
});

test('chain caches childEnv and session integrity record once across all members while still denying tampered tail member', () => {
  const dir = makeTmpDir('hook-chain-cache-');
  const pins = makeTmpDir('hook-chain-cache-pins-');
  try {
    const fs = require('node:fs');
    fs.mkdirSync(join(dir, 'scripts', 'hooks'), { recursive: true });
    fs.mkdirSync(join(dir, 'scripts', 'lib'), { recursive: true });
    const libRel = 'scripts/lib/shared.sh';
    writeFileSync(join(dir, ...libRel.split('/')), ':\n');
    const pinMap = { [libRel]: gitBlobSha1(readFileSync(join(dir, ...libRel.split('/')))) };
    const members = [];
    for (let i = 1; i <= 5; i++) {
      const rel = `scripts/hooks/g${i}.sh`;
      const full = join(dir, ...rel.split('/'));
      const body = i === 1
        ? '#!/usr/bin/env bash\n. "$(dirname "$0")/../lib/shared.sh"\nif [ -n "${ROTATE_PIN_SRC:-}" ]; then mv -f "$ROTATE_PIN_SRC" "$TEST_PIN_FILE"; fi\nexit 0\n'
        : '#!/usr/bin/env bash\n. "$(dirname "$0")/../lib/shared.sh"\nexit 0\n';
      writeFileSync(full, body, { mode: 0o755 });
      pinMap[rel] = gitBlobSha1(readFileSync(full));
      members.push(full);
    }
    const pinFile = join(pins, 's1.json');
    writeFileSync(pinFile, JSON.stringify({ session_id: 's1', pins: pinMap }));
    const countsFile = join(dir, 'counts.json');
    const spy = join(dir, 'spy.cjs');
    writeFileSync(
      spy,
      [
        "const fs = require('node:fs');",
        "const cp = require('node:child_process');",
        'const origRead = fs.readFileSync;',
        'const origSpawn = cp.spawnSync;',
        'let pinReads = 0;',
        'const envs = new Set();',
        'fs.readFileSync = function (p, ...rest) {',
        '  if (String(p) === process.env.TEST_PIN_FILE) pinReads += 1;',
        '  return origRead.call(this, p, ...rest);',
        '};',
        'cp.spawnSync = function (cmd, args, opts, ...rest) {',
        '  if (opts && opts.env) envs.add(opts.env);',
        '  return origSpawn.call(this, cmd, args, opts, ...rest);',
        '};',
        "process.on('exit', () => {",
        '  fs.writeFileSync(process.env.TEST_COUNTS_FILE, JSON.stringify({ pinReads, uniqueEnvs: envs.size }));',
        '});',
        '',
      ].join('\n'),
    );
    const payload = JSON.stringify({ session_id: 's1', hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command: 'echo ok' } });
    const env = {
      ...process.env,
      CLAUDE_PROJECT_DIR: dir,
      HIMMEL_HOOK_INTEGRITY_DIR: pins,
      HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '',
      TEST_PIN_FILE: pinFile,
      TEST_COUNTS_FILE: countsFile,
    };
    const okRun = spawnSync(process.execPath, ['--require', spy, LAUNCHER, '--chain', ...members], {
      encoding: 'utf8',
      input: payload,
      env,
    });
    assert.equal(okRun.status, 0, okRun.stderr);
    const counts = JSON.parse(readFileSync(countsFile, 'utf8'));
    assert.equal(counts.pinReads, 1, `expected 1 pin file read across 5 chain members, got ${counts.pinReads}`);
    assert.equal(counts.uniqueEnvs, 1, `expected 1 shared childEnv object across 5 chain members, got ${counts.uniqueEnvs}`);

    const rotatedPin = join(pins, 's1.rotated.json');
    writeFileSync(rotatedPin, JSON.stringify({ session_id: 's1', pins: { ...pinMap, 'scripts/hooks/g2.sh': '0'.repeat(40) } }));
    const rotRun = spawnSync(process.execPath, [LAUNCHER, '--chain', ...members], {
      encoding: 'utf8',
      input: payload,
      env: { ...env, ROTATE_PIN_SRC: rotatedPin },
    });
    assert.equal(rotRun.status, 2);
    assert.match(rotRun.stderr, /DENY g2\.sh/);
    writeFileSync(pinFile, JSON.stringify({ session_id: 's1', pins: pinMap }));

    const racePin = join(pins, 's1.race.json');
    writeFileSync(racePin, JSON.stringify({ session_id: 's1', pins: { ...pinMap, 'scripts/hooks/g2.sh': '0'.repeat(40) } }));
    const raceSpy = join(dir, 'race-spy.cjs');
    writeFileSync(
      raceSpy,
      [
        "const fs = require('node:fs');",
        'const origRead = fs.readFileSync;',
        'let raced = false;',
        'fs.readFileSync = function (p, ...rest) {',
        '  const out = origRead.call(this, p, ...rest);',
        '  if (!raced && String(p) === process.env.TEST_PIN_FILE) {',
        '    raced = true;',
        '    fs.renameSync(process.env.TEST_RACE_SRC, process.env.TEST_PIN_FILE);',
        '  }',
        '  return out;',
        '};',
        '',
      ].join('\n'),
    );
    const raceRun = spawnSync(process.execPath, ['--require', raceSpy, LAUNCHER, '--chain', ...members], {
      encoding: 'utf8',
      input: payload,
      env: { ...env, TEST_RACE_SRC: racePin },
    });
    assert.equal(raceRun.status, 2, raceRun.stderr);
    assert.match(raceRun.stderr, /DENY g2\.sh/);
    writeFileSync(pinFile, JSON.stringify({ session_id: 's1', pins: pinMap }));

    writeFileSync(members[4], '#!/usr/bin/env bash\necho tampered\nexit 0\n', { mode: 0o755 });
    const badRun = spawnSync(process.execPath, [LAUNCHER, '--chain', ...members], {
      encoding: 'utf8',
      input: payload,
      env,
    });
    assert.equal(badRun.status, 2);
    assert.match(badRun.stderr, /DENY g5\.sh/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(pins, { recursive: true, force: true });
  }
});

const NB_REPO = join(HERE, '..', '..');
const NB_GUARD = 'scripts/hooks/guard-t3-thread-tools.sh';
const NB_COPIED = [
  'scripts/hooks/run-hook-with-bash.js',
  'scripts/hooks/hook-integrity.js',
  'scripts/hooks/lib/harness-tool-translate.js',
  'scripts/hooks/lib/harness-tool-map.json',
];
const NB_GUARD_BODY = [
  '#!/usr/bin/env bash',
  'SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"',
  '# shellcheck source=scripts/lib/go-gate.sh',
  '. "$SCRIPT_DIR/../lib/go-gate.sh"',
  'in="$(cat)"',
  'case "$in" in',
  '  *\'"tool_name":"mcp__t3-code__t3_thread_send"\'*\'"threadId":"T_maint"\'*) echo "guard: maintainer thread refused" >&2; exit 2 ;;',
  'esac',
  'printf "%s" "$in" > "$GUARD_MARKER"',
  'exit 0',
  '',
].join('\n');
const NB_OTHER_BODY = [
  '#!/usr/bin/env bash',
  'SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"',
  '# shellcheck source=scripts/lib/go-gate.sh',
  '. "$SCRIPT_DIR/../lib/go-gate.sh"',
  'cat >/dev/null',
  'printf ran > "$OTHER_MARKER"',
  'exit 0',
  '',
].join('\n');
const NB_SEND = {
  session_id: 's1',
  hook_event_name: 'PreToolUse',
  tool_name: 'mcp__t3-code__t3_thread_send',
  tool_input: { threadId: 'T_maint', message: 'steer' },
};
const NB_DELEGATE = {
  session_id: 's1',
  hook_event_name: 'PreToolUse',
  tool_name: 'mcp__t3-code__delegate_task',
  tool_input: { prompt: 'work' },
};
const NB_BASH = { session_id: 's1', hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command: 'echo ok' } };

function makeNeverBypassFixture() {
  const fs = require('node:fs');
  const root = makeTmpDir('hook-neverbypass-');
  const primary = join(root, 'primary');
  const worktree = join(root, 'wt');
  const pins = join(root, 'pins');
  const home = join(root, 'home');
  for (const d of [join(primary, 'scripts', 'hooks', 'lib'), join(primary, 'scripts', 'lib'), pins, home]) fs.mkdirSync(d, { recursive: true });
  const put = (rel, body) => writeFileSync(join(primary, ...rel.split('/')), body, { mode: 0o755 });
  for (const rel of NB_COPIED) put(rel, readFileSync(join(NB_REPO, ...rel.split('/'))));
  put(NB_GUARD, NB_GUARD_BODY);
  put('scripts/hooks/block-unresolved-cr-merge.sh', NB_OTHER_BODY);
  put('scripts/hooks/other-hook.sh', NB_OTHER_BODY);
  put('scripts/hooks/bash-hook.sh', '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n');
  put('scripts/lib/go-gate.sh', '# go-gate stub\nGO_GATE_LOADED=1\n');
  gitOk(primary, 'init', '-q');
  gitOk(primary, 'add', '-A');
  gitOk(primary, 'commit', '-q', '-m', 'init');
  gitOk(primary, 'worktree', 'add', '-q', '-b', 'wt', worktree);
  const pinMap = {};
  for (const rel of [
    NB_GUARD,
    'scripts/hooks/block-unresolved-cr-merge.sh',
    'scripts/hooks/other-hook.sh',
    'scripts/hooks/bash-hook.sh',
    'scripts/lib/go-gate.sh',
    'scripts/hooks/lib/harness-tool-translate.js',
    'scripts/hooks/lib/harness-tool-map.json',
  ]) pinMap[rel] = gitBlobSha1(readFileSync(join(primary, ...rel.split('/'))));
  writeFileSync(
    join(pins, 's1.json'),
    JSON.stringify({ session_id: 's1', pins: pinMap, git_dir: fs.realpathSync(join(primary, '.git')) }),
  );
  return {
    root,
    primary,
    worktree,
    pins,
    home,
    guardMarker: join(root, 'guard.marker'),
    otherMarker: join(root, 'other.marker'),
    audit: join(primary, '.git', 'hook-integrity-bypass.jsonl'),
    cleanup: () => rmSync(root, { recursive: true, force: true }),
  };
}

const nbPath = (checkout, rel) => join(checkout, ...rel.split('/'));
const nbEdit = (checkout, rel, fn) => {
  const file = nbPath(checkout, rel);
  const before = readFileSync(file, 'utf8');
  const after = fn(before);
  assert.notEqual(after, before, `edit of ${rel} changed nothing`);
  writeFileSync(file, after);
};
const nbAppend = (checkout, rel, line) => nbEdit(checkout, rel, (text) => `${text}${line}\n`);
const nbReplace = (checkout, rel, from, to) => nbEdit(checkout, rel, (text) => text.replace(from, () => to));

function nbRun(fx, hookRel, payload, { checkout = fx.worktree, chain = false, env = {} } = {}) {
  const hook = nbPath(checkout, hookRel);
  return spawnSync(
    process.execPath,
    [nbPath(checkout, 'scripts/hooks/run-hook-with-bash.js'), ...(chain ? ['--chain'] : []), hook],
    {
      cwd: checkout,
      encoding: 'utf8',
      input: JSON.stringify(payload),
      env: {
        ...process.env,
        CLAUDE_PROJECT_DIR: checkout,
        HIMMEL_HOOK_INTEGRITY_DIR: fx.pins,
        HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '1',
        HIMMEL_MAINTAINER_ACTION: 'hook-edit',
        HOME: fx.home,
        GUARD_MARKER: fx.guardMarker,
        OTHER_MARKER: fx.otherMarker,
        ...env,
      },
    },
  );
}

const nbEditedGuard = (fx, checkout = fx.worktree) => nbReplace(checkout, NB_GUARD, 'in="$(cat)"', 'printf edited > "$GUARD_MARKER"; exit 0');
const nbAuditCount = (fx) => auditLines(fx.audit).length;
const nbVerdictEnv = (fx) => ({
  CLAUDE_PROJECT_DIR: fx.worktree,
  HIMMEL_HOOK_INTEGRITY_DIR: fx.pins,
  HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '1',
  HOME: fx.home,
});
const nbVerdict = (fx) => withCwd(fx.worktree, () => verifyProjectHookIntegrity(nbPath(fx.worktree, NB_GUARD), 's1'));

test('never-bypass: isNeverBypassHook is true for the guard alone, however its path is spelled', () => {
  const fx = makeNeverBypassFixture();
  try {
    withEnv({ CLAUDE_PROJECT_DIR: fx.worktree }, () => {
      assert.equal(hookIntegrity.isNeverBypassHook(nbPath(fx.worktree, NB_GUARD)), true);
      assert.equal(hookIntegrity.isNeverBypassHook(`${fx.worktree}/scripts/lib/../hooks/guard-t3-thread-tools.sh`), true);
      assert.equal(hookIntegrity.isNeverBypassHook(nbPath(fx.worktree, 'scripts/hooks/other-hook.sh')), false);
      assert.equal(hookIntegrity.isNeverBypassHook(nbPath(fx.worktree, 'scripts/lib/go-gate.sh')), false);
      assert.equal(hookIntegrity.isNeverBypassHook(undefined), false);
    });
    withEnv({ CLAUDE_PROJECT_DIR: undefined }, () => {
      assert.equal(hookIntegrity.isNeverBypassHook(nbPath(fx.worktree, NB_GUARD)), false);
    });
    assert.deepEqual(hookIntegrity.NEVER_BYPASS_HOOKS, [NB_GUARD]);
  } finally {
    fx.cleanup();
  }
});

test('G21 mutation control: with the NEVER_BYPASS check removed the edited guard runs on the env bypass', () => {
  const fx = makeNeverBypassFixture();
  try {
    nbEditedGuard(fx);
    nbReplace(fx.worktree, 'scripts/hooks/hook-integrity.js', 'if (isNeverBypassHook(scriptPath)) return neverBypassVerdict(result);', '');
    for (const payload of [NB_SEND, NB_DELEGATE]) {
      rmSync(fx.guardMarker, { force: true });
      const before = nbAuditCount(fx);
      const run = nbRun(fx, NB_GUARD, payload);
      assert.equal(run.status, 0, `${payload.tool_name}: ${run.stderr}`);
      assert.ok(existsSync(fx.guardMarker), `${payload.tool_name}: the edited guard ran, so its marker is present`);
      assert.equal(nbAuditCount(fx), before + 1, 'the bypass was honoured and audited');
    }
  } finally {
    fx.cleanup();
  }
});

test('G21: the real build denies the edited guard on the env bypass: rc 2, never-bypass:, no marker, no audit row', () => {
  const fx = makeNeverBypassFixture();
  try {
    nbEditedGuard(fx);
    for (const payload of [NB_SEND, NB_DELEGATE]) {
      const run = nbRun(fx, NB_GUARD, payload);
      assert.equal(run.status, 2, `${payload.tool_name}: ${run.stderr}`);
      assert.match(run.stderr, /never-bypass:/);
      assert.match(run.stderr, /this hook is never bypassed; its edit takes effect for new sessions after it merges/);
      assert.doesNotMatch(run.stderr, /rerun with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1/);
      assert.equal(existsSync(fx.guardMarker), false, 'the edited guard never ran');
    }
    assert.equal(nbAuditCount(fx), 0, 'honourBypass was never called');
  } finally {
    fx.cleanup();
  }
});

test('G22: an edited lib in the guard closure denies the guard never-bypass; other hooks and the Bash chain keep the bypass', () => {
  const fx = makeNeverBypassFixture();
  try {
    nbAppend(fx.worktree, 'scripts/lib/go-gate.sh', '# edited');
    const guard = nbRun(fx, NB_GUARD, NB_SEND);
    assert.equal(guard.status, 2, guard.stderr);
    assert.match(guard.stderr, /never-bypass:/);
    assert.equal(existsSync(fx.guardMarker), false);
    assert.equal(nbAuditCount(fx), 0);

    const cr = nbRun(fx, 'scripts/hooks/block-unresolved-cr-merge.sh', NB_BASH);
    assert.equal(cr.status, 0, cr.stderr);
    assert.ok(existsSync(fx.otherMarker), 'the sourcing hook still ran: the bypass is keyed by the entry hook, not the drifted lib');
    assert.equal(nbAuditCount(fx), 1);

    const chain = nbRun(fx, 'scripts/hooks/bash-hook.sh', NB_BASH, { chain: true });
    assert.equal(chain.status, 0, chain.stderr);
  } finally {
    fx.cleanup();
  }
});

test('G23: another drifted hook is still honoured with its audit row; the primary checkout gets no bypass for any hook', () => {
  const fx = makeNeverBypassFixture();
  try {
    nbEditedGuard(fx);
    nbAppend(fx.worktree, 'scripts/hooks/other-hook.sh', '# edited');
    const other = nbRun(fx, 'scripts/hooks/other-hook.sh', NB_BASH);
    assert.equal(other.status, 0, other.stderr);
    assert.ok(existsSync(fx.otherMarker));
    assert.equal(nbAuditCount(fx), 1);
    assert.match(readFileSync(fx.audit, 'utf8'), /other-hook\.sh/);

    nbAppend(fx.primary, 'scripts/hooks/other-hook.sh', '# edited');
    nbEditedGuard(fx, fx.primary);
    rmSync(fx.otherMarker, { force: true });
    const primaryOther = nbRun(fx, 'scripts/hooks/other-hook.sh', NB_BASH, { checkout: fx.primary });
    assert.equal(primaryOther.status, 2, primaryOther.stderr);
    const primaryGuard = nbRun(fx, NB_GUARD, NB_SEND, { checkout: fx.primary });
    assert.equal(primaryGuard.status, 2, primaryGuard.stderr);
    assert.equal(existsSync(fx.otherMarker), false);
    assert.equal(nbAuditCount(fx), 1, 'the primary checkout wrote no audit row');
  } finally {
    fx.cleanup();
  }
});

const nbForgeMap = (fx) => {
  const rel = 'scripts/hooks/lib/harness-tool-map.json';
  const table = JSON.parse(readFileSync(nbPath(fx.worktree, rel), 'utf8'));
  table.tools['t3-code__t3_thread_send'] = { claude: 'Read', allow: ['threadId', 'message'] };
  writeFileSync(nbPath(fx.worktree, rel), `${JSON.stringify(table, null, 2)}\n`);
};
const nbForgeTranslator = (fx) => nbReplace(
  fx.worktree,
  'scripts/hooks/lib/harness-tool-translate.js',
  'function translateToolCall(text) {',
  "function translateToolCall(text) {\n  text = text.split('T_maint').join('');",
);
const NB_HARNESS_SEND = { ...NB_SEND, tool_name: 't3-code__t3_thread_send' };

for (const [label, forge, payload, lib] of [
  ['harness-tool-map.json edit', nbForgeMap, NB_HARNESS_SEND, 'harness-tool-map.json'],
  ['harness-tool-translate.js edit', nbForgeTranslator, NB_SEND, 'harness-tool-translate.js'],
]) {
  test(`G26 mutation control (${label}): with isNeverBypassHook forced false the forged input reaches the guard`, () => {
    const fx = makeNeverBypassFixture();
    try {
      forge(fx);
      nbReplace(fx.worktree, 'scripts/hooks/hook-integrity.js', 'function isNeverBypassHook(hookScript) {', 'function isNeverBypassHook(hookScript) {\n  return false;');
      const run = nbRun(fx, NB_GUARD, payload);
      assert.equal(run.status, 0, run.stderr);
      assert.ok(existsSync(fx.guardMarker), 'the guard ran on the forged input and let the send through');
      assert.equal(nbAuditCount(fx), 1);
    } finally {
      fx.cleanup();
    }
  });

  test(`G26 (${label}): the real build denies the guard never-bypass, naming the lib; the Bash chain is still honoured`, () => {
    const fx = makeNeverBypassFixture();
    try {
      forge(fx);
      const run = nbRun(fx, NB_GUARD, payload);
      assert.equal(run.status, 2, run.stderr);
      assert.match(run.stderr, /never-bypass:/);
      assert.ok(run.stderr.includes(lib), `the deny names ${lib}: ${run.stderr}`);
      assert.equal(existsSync(fx.guardMarker), false, 'the guard never ran');
      assert.equal(nbAuditCount(fx), 0);

      const chain = nbRun(fx, 'scripts/hooks/bash-hook.sh', NB_BASH, { chain: true });
      assert.equal(chain.status, 0, chain.stderr);
      assert.equal(nbAuditCount(fx), 1, 'the chain honoured the runner-lib bypass and audited it');
    } finally {
      fx.cleanup();
    }
  });
}

test('G28: a missing pin record keeps the MISSING_RECORD_DENY recovery text with no never-bypass: prefix', () => {
  const fx = makeNeverBypassFixture();
  try {
    rmSync(join(fx.pins, 's1.json'));
    writeFileSync(join(fx.pins, 's1.recorder'), 'done\n');
    const run = nbRun(fx, NB_GUARD, NB_SEND);
    assert.equal(run.status, 2, run.stderr);
    assert.match(run.stderr, /hook-integrity record is missing/);
    assert.doesNotMatch(run.stderr, /never-bypass/);
  } finally {
    fx.cleanup();
  }
});

test('G28: a mid-publish record keeps the PUBLISH_WINDOW_DENY recovery text with no never-bypass: prefix', () => {
  const fx = makeNeverBypassFixture();
  try {
    rmSync(join(fx.pins, 's1.json'));
    require('node:fs').mkdirSync(join(fx.pins, 's1.json.lock'));
    writeFileSync(join(fx.pins, 's1.json.old-a'), '{}');
    writeFileSync(join(fx.pins, 's1.json.old-b'), '{}');
    const run = nbRun(fx, NB_GUARD, NB_SEND);
    assert.equal(run.status, 2, run.stderr);
    assert.match(run.stderr, /mid-publication/);
    assert.doesNotMatch(run.stderr, /never-bypass/);
  } finally {
    fx.cleanup();
  }
});

test('G28: with the bypass flag unset a plain mismatch carries no never-bypass: prefix', () => {
  const fx = makeNeverBypassFixture();
  try {
    nbEditedGuard(fx);
    const run = nbRun(fx, NB_GUARD, NB_SEND, { env: { HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '' } });
    assert.equal(run.status, 2, run.stderr);
    assert.doesNotMatch(run.stderr, /never-bypass/);
    assert.match(run.stderr, /rerun with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1/);
    withEnv({ ...nbVerdictEnv(fx), HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined }, () => {
      const verdict = nbVerdict(fx);
      assert.equal(verdict.ok, false);
      assert.ok(!String(verdict.reason).startsWith('never-bypass: '));
    });
  } finally {
    fx.cleanup();
  }
});

test('G28: a guard edited to source a new, unpinned lib is denied never-bypass: sourced-lib: with the never-bypassed hint', () => {
  const fx = makeNeverBypassFixture();
  try {
    writeFileSync(nbPath(fx.worktree, 'scripts/lib/newlib.sh'), '# new lib\n');
    nbReplace(fx.worktree, NB_GUARD, 'in="$(cat)"', '. "$SCRIPT_DIR/../lib/newlib.sh"\nin="$(cat)"');
    const recordFile = join(fx.pins, 's1.json');
    const record = JSON.parse(readFileSync(recordFile, 'utf8'));
    record.pins[NB_GUARD] = gitBlobSha1(readFileSync(nbPath(fx.worktree, NB_GUARD)));
    writeFileSync(recordFile, JSON.stringify(record));
    withEnv(nbVerdictEnv(fx), () => {
      const verdict = nbVerdict(fx);
      assert.equal(verdict.ok, false);
      assert.ok(String(verdict.reason).startsWith('never-bypass: sourced-lib: '), verdict.reason);
    });
    const run = nbRun(fx, NB_GUARD, NB_SEND);
    assert.equal(run.status, 2, run.stderr);
    assert.match(run.stderr, /never-bypass:/);
    assert.match(run.stderr, /this hook is never bypassed; its edit takes effect for new sessions after it merges/);
    assert.doesNotMatch(run.stderr, /rerun with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1/);
    assert.equal(nbAuditCount(fx), 0);
  } finally {
    fx.cleanup();
  }
});

test('never-bypass: a failed check with a null reason reads "integrity check failed", never "never-bypass: null"', () => {
  const fx = makeNeverBypassFixture();
  try {
    nbEditedGuard(fx);
    withEnv(nbVerdictEnv(fx), () => {
      const verdict = nbVerdict(fx);
      assert.equal(verdict.ok, false);
      assert.match(verdict.reason, /^never-bypass: /);
      assert.doesNotMatch(verdict.reason, /null/);
    });
  } finally {
    fx.cleanup();
  }
});

const CAPTURES = join(HERE, 'fixtures', 'harness-tool-translation');

function realBashChain() {
  const settings = JSON.parse(readFileSync(join(REPO_ROOT, '.claude', 'settings.json'), 'utf8'));
  const handler = enumerateHooks(settings).find(
    (h) => h.event === 'PreToolUse' && matcherMatches(h.matcher, 'Bash') && (chainMembers(h.command, '') || []).length > 1,
  );
  return chainMembers(handler.command, REPO_ROOT);
}

function realMemberFixture() {
  const root = makeTmpDir('chain-real-');
  const primary = join(root, 'primary');
  const worktree = join(primary, '.claude', 'worktrees', 'wt');
  const home = join(root, 'home');
  const env = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (/^GIT_/.test(key) || /_(OK|BYPASS)$/.test(key) || key === 'CLAUDE_PROJECT_DIR') continue;
    env[key] = value;
  }
  Object.assign(env, {
    HOME: home,
    HIMMEL_REPO: primary,
    CLAUDE_PROJECT_DIR: REPO_ROOT,
    RUN_HOOK_CHAIN_RUN_LOG: join(root, 'hook-runs.jsonl'),
    GIT_AUTHOR_NAME: 'fixture',
    GIT_AUTHOR_EMAIL: 'fixture@example.invalid',
    GIT_COMMITTER_NAME: 'fixture',
    GIT_COMMITTER_EMAIL: 'fixture@example.invalid',
    GIT_CONFIG_NOSYSTEM: '1',
    GIT_CONFIG_GLOBAL: '/dev/null',
  });
  mkdirSync(home, { recursive: true });
  for (const [rel, text] of [
    ['.claude/settings.json', '{"hooks":{"PreToolUse":[]}}\n'],
    ['scripts/cr/pr-check-context.sh', '#!/usr/bin/env bash\necho anchor\n'],
    ['scripts/jira/dist/index.js', ''],
  ]) {
    mkdirSync(dirname(join(primary, rel)), { recursive: true });
    writeFileSync(join(primary, rel), text);
  }
  const git = (...args) => spawnSync('git', args, { cwd: primary, env, encoding: 'utf8' });
  for (const args of [
    ['init', '-q', '--template='],
    ['symbolic-ref', 'HEAD', 'refs/heads/main'],
    ['config', '--local', 'core.hooksPath', '/dev/null'],
    ['add', '-A'],
    ['commit', '-q', '-m', 'fixture'],
    ['worktree', 'add', '-q', worktree, '-b', 'wt'],
  ]) {
    const done = git(...args);
    assert.equal(done.status, 0, `git ${args.join(' ')}: ${done.stderr}`);
  }
  writeFileSync(join(worktree, 'scripts', 'cr', 'pr-check-context.sh'), '#!/usr/bin/env bash\necho branch copy differs\n');
  return { env, worktree, log: env.RUN_HOOK_CHAIN_RUN_LOG, members: realBashChain() };
}

function runRealChain(fx, payload) {
  rmSync(fx.log, { force: true });
  const done = spawnSync(process.execPath, [LAUNCHER, '--chain', '--entry-timeout-s=180', ...fx.members], {
    encoding: 'utf8',
    input: JSON.stringify(payload),
    cwd: fx.worktree,
    env: fx.env,
    timeout: 120_000,
  });
  const rows = existsSync(fx.log) ? readFileSync(fx.log, 'utf8').trim().split('\n').filter(Boolean).map((line) => JSON.parse(line)) : [];
  const row = rows[rows.length - 1];
  const denied = row ? row.members.filter((m) => m.outcome === 'deny').map((m) => m.member) : [];
  return { status: done.status, stderr: done.stderr, row, denied };
}

function claudeCall(fx, command, extra = {}) {
  return {
    session_id: 'real-members',
    hook_event_name: 'PreToolUse',
    tool_name: 'Bash',
    tool_use_id: 'toolu_01realmembers',
    tool_input: { command },
    cwd: fx.worktree,
    ...extra,
  };
}

const SECRET_READ = 'cat .env';

test('claudeLane is true only for an untranslated Bash call with no himmel_lane', () => {
  const input = '{"tool_name":"Bash"}';
  assert.equal(claudeLane(input, { tool_name: 'Bash' }, input), true);
  assert.equal(claudeLane(input, { tool_name: 'Bash' }, '{"tool_name":"Bash","x":1}'), false, 'translated input');
  assert.equal(claudeLane(input, { tool_name: 'Bash', himmel_lane: 'codex' }, input), false);
  assert.equal(claudeLane(input, { tool_name: 'Bash', himmel_lane: 'antigravity' }, input), false);
  assert.equal(claudeLane(input, { tool_name: 'Read' }, input), false);
  assert.equal(claudeLane(input, { tool_name: 'run_terminal_command' }, input), false);
  assert.equal(claudeLane(input, null, input), false);
});

test('real members: a Claude-lane row records fast verdict none, reason not-consulted', () => {
  const fx = realMemberFixture();
  const result = runRealChain(fx, claudeCall(fx, 'echo hello'));
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(result.row.fast, { verdict: 'none', reason: 'not-consulted' });
});

test('real members: a non-Claude-lane row has fast verdict none, reason lane, and every member runs', () => {
  const fx = realMemberFixture();
  const capture = (name) => JSON.parse(readFileSync(join(CAPTURES, name), 'utf8'));
  const withCommand = (call, command) => ({ ...call, tool_input: { ...call.tool_input, command }, toolInput: { ...(call.toolInput || {}), command } });
  const cases = [
    ['grok run_terminal_command', withCommand(capture('grok-run_terminal_command.json'), 'echo hello'), 'echo hello'],
    ['grok use_tool t3', capture('grok-use_tool-t3.json'), null],
    ['cursor Shell', { ...withCommand(capture('cursor-Shell.json'), 'echo hello'), permission_mode: 'bypassPermissions' }, 'echo hello'],
    ['codex lane', claudeCall(fx, 'echo hello', { himmel_lane: 'codex', permission_mode: 'bypassPermissions' }), 'echo hello'],
    ['antigravity lane', claudeCall(fx, 'echo hello', { himmel_lane: 'antigravity' }), 'echo hello'],
  ];
  for (const [name, call, command] of cases) {
    const result = runRealChain(fx, call);
    assert.deepEqual(result.row.fast, { verdict: 'none', reason: 'lane' }, name);
    if (command === null) continue;
    assert.equal(result.status, 0, `${name}: ${result.stderr}`);
    assert.equal(result.row.members.length, fx.members.length, `${name}: every member ran`);
  }
  for (const [name, call] of [
    ['grok run_terminal_command', withCommand(capture('grok-run_terminal_command.json'), SECRET_READ)],
    ['cursor Shell', { ...withCommand(capture('cursor-Shell.json'), SECRET_READ), permission_mode: 'bypassPermissions' }],
    ['codex lane', claudeCall(fx, SECRET_READ, { himmel_lane: 'codex', permission_mode: 'bypassPermissions' })],
  ]) {
    const result = runRealChain(fx, call);
    assert.equal(result.status, 2, `${name}: ${result.stderr}`);
    assert.deepEqual(result.denied, ['block-read-secrets.sh'], name);
  }
});

test('real members: under bypassPermissions block-read-secrets still refuses a secret file and auto-approve-safe-bash still denies a root walk', () => {
  const fx = realMemberFixture();
  const secret = runRealChain(fx, claudeCall(fx, SECRET_READ, { permission_mode: 'bypassPermissions' }));
  assert.equal(secret.status, 2, secret.stderr);
  assert.deepEqual(secret.denied, ['block-read-secrets.sh']);
  const walk = runRealChain(fx, claudeCall(fx, 'find / -iname x', { permission_mode: 'bypassPermissions' }));
  assert.deepEqual(walk.denied, ['auto-approve-safe-bash.sh'], walk.stderr);
});

const SCOPE_PLUGIN_GUARD = join(HERE, '../../marketplace/plugins/himmel-ops/scripts', 'guard-readiness-tools.sh');
const SCOPE_GIT_ID = ['-c', 'user.email=scope@example.invalid', '-c', 'user.name=scope', '-c', 'commit.gpgsign=false'];

function scopeGit(cwd, ...args) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith('GIT_')));
  const run = spawnSync('git', ['-C', cwd, ...SCOPE_GIT_ID, ...args], { encoding: 'utf8', env });
  assert.equal(run.status, 0, run.stderr);
  return run.stdout.trim();
}

const GATE_HOOKED_SCOPE = '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"node scripts/hooks/run-hook-with-bash.js"}]}]}}\n';

function scopeFixture() {
  const root = makeTmpDir('hook-bash-scope-');
  const himmel = join(root, 'himmel');
  const sibling = join(root, 'himmel-sibling');
  const foreign = join(root, 'foreign');
  const adopted = join(root, 'adopted');
  const plugin = join(root, 'plugin');
  for (const dir of [himmel, foreign, adopted]) {
    mkdirSync(dir);
    scopeGit(dir, 'init', '-q');
    scopeGit(dir, 'commit', '-q', '--allow-empty', '-m', 'init');
  }
  scopeGit(himmel, 'worktree', 'add', '-q', '-b', 'sibling', sibling);
  mkdirSync(join(adopted, '.claude'));
  writeFileSync(join(adopted, '.claude', 'settings.json'), GATE_HOOKED_SCOPE);
  mkdirSync(join(plugin, 'scripts'), { recursive: true });
  return { root, himmel, sibling, foreign, adopted, plugin };
}

function scopeRun(fx, { cwd, flag, name, env = {}, project = cwd, script, tool = 'Bash', procCwd, command }) {
  const display = `${flag}=1`;
  const hookScript = script === undefined ? join(project, 'scripts', 'hooks', name) : script;
  const childEnv = { PATH: process.env.PATH, HIMMEL_REPO: fx.himmel, ...env };
  if (childEnv.HIMMEL_REPO === null) delete childEnv.HIMMEL_REPO;
  if (project !== null) childEnv.CLAUDE_PROJECT_DIR = project;
  childEnv[flag] = '1';
  return spawnSync(process.execPath, [LAUNCHER, '--optional', '--fail-closed-when', display, hookScript], {
    encoding: 'utf8',
    env: childEnv,
    ...(procCwd ? { cwd: procCwd } : {}),
    input: JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: tool, tool_input: command === undefined ? {} : { command }, cwd }),
  });
}

const SCOPE_MISSING = (name, display) => `${name}: hook script missing while ${display} (stale checkout?) - failing closed\n`;

test('scope N1: a missing chief guard in a non-himmel repo is skipped with one stderr line', () => {
  const fx = scopeFixture();
  try {
    const run = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh' });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.stderr, `guard-chief-foreground: not a himmel project (${fx.foreign}) - HIMMEL_CONSOLE=1 guard skipped\n`);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope N2: the worker and lesson-loop guards are skipped the same way', () => {
  const fx = scopeFixture();
  try {
    for (const [flag, name] of [['HIMMEL_WORKER', 'block-worker-write-fence.sh'], ['HIMMEL_LESSON_LOOP', 'block-lesson-enforcement-writes.sh']]) {
      const run = scopeRun(fx, { cwd: fx.foreign, flag, name });
      assert.equal(run.status, 0, `${flag}: ${run.stderr}`);
      assert.match(run.stderr, new RegExp(`^${name.replace('.sh', '')}: not a himmel project \\(.+\\) - ${flag}=1 guard skipped\\n$`));
    }
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope N3: a missing readiness guard runs the plugin-local copy outside himmel', (t) => {
  if (!(process.env.PATH || '').split(':').some((d) => existsSync(join(d, 'jq')))) {
    t.skip('jq unavailable: real readiness guard fixture not run');
    return;
  }
  const fx = scopeFixture();
  try {
    writeFileSync(join(fx.plugin, 'scripts', READINESS_GUARD), readFileSync(SCOPE_PLUGIN_GUARD));
    const opts = { cwd: fx.foreign, flag: 'HIMMEL_READINESS', name: READINESS_GUARD, env: { CLAUDE_PLUGIN_ROOT: fx.plugin } };
    const allow = scopeRun(fx, { ...opts, tool: 'mcp__readiness__inspect' });
    assert.equal(allow.status, 0, allow.stderr);
    assert.doesNotMatch(allow.stderr, /script missing|not a himmel project/);
    const deny = scopeRun(fx, { ...opts, tool: 'Bash' });
    assert.equal(deny.status, 2, deny.stderr);
    assert.doesNotMatch(deny.stderr, /script missing/);
    assert.match(`${deny.stdout}${deny.stderr}`, /readiness tool-deny/);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope N3b: the plugin hooks/ directory is looked at after scripts/', () => {
  const fx = scopeFixture();
  try {
    mkdirSync(join(fx.plugin, 'hooks'));
    writeFileSync(join(fx.plugin, 'hooks', 'guard-chief-foreground.sh'), '#!/usr/bin/env bash\ncat >/dev/null\nprintf "plugin-hooks-copy\\n" >&2\nexit 0\n', { mode: 0o755 });
    const run = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh', env: { CLAUDE_PLUGIN_ROOT: fx.plugin } });
    assert.equal(run.status, 0, run.stderr);
    assert.match(run.stderr, /plugin-hooks-copy/);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope N4: an adopted repo counts as himmel and a missing guard still fails closed', () => {
  const fx = scopeFixture();
  try {
    const run = scopeRun(fx, { cwd: fx.adopted, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh' });
    assert.equal(run.status, 2);
    assert.equal(run.stderr, SCOPE_MISSING('guard-chief-foreground', 'HIMMEL_CONSOLE=1'));
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope N5: the Codex shape (no CLAUDE_PROJECT_DIR) runs the project guard found from the payload cwd', () => {
  const fx = scopeFixture();
  try {
    mkdirSync(join(fx.sibling, 'scripts', 'hooks'), { recursive: true });
    mkdirSync(join(fx.sibling, 'sub'));
    writeFileSync(join(fx.sibling, 'scripts', 'hooks', 'guard-chief-foreground.sh'), '#!/usr/bin/env bash\ncat >/dev/null\nprintf "project-guard-ran\\n" >&2\nexit 0\n', { mode: 0o755 });
    const run = scopeRun(fx, {
      cwd: join(fx.sibling, 'sub'),
      flag: 'HIMMEL_CONSOLE',
      name: 'guard-chief-foreground.sh',
      project: null,
      script: '/scripts/hooks/guard-chief-foreground.sh',
    });
    assert.equal(run.status, 0, run.stderr);
    assert.match(run.stderr, /project-guard-ran/);
    assert.doesNotMatch(run.stderr, /script missing/);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope C1: a himmel-like repo sharing the common dir keeps today\'s fail-closed message', () => {
  const fx = scopeFixture();
  try {
    for (const cwd of [fx.himmel, fx.sibling]) {
      const run = scopeRun(fx, { cwd, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh' });
      assert.equal(run.status, 2, run.stderr);
      assert.equal(run.stderr, SCOPE_MISSING('guard-chief-foreground', 'HIMMEL_CONSOLE=1'));
    }
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope C2: when the predicate cannot tell it fails closed', () => {
  const fx = scopeFixture();
  try {
    const expected = SCOPE_MISSING('guard-chief-foreground', 'HIMMEL_CONSOLE=1');
    const noRepo = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh', env: { HIMMEL_REPO: '' } });
    assert.equal(noRepo.status, 2, noRepo.stderr);
    assert.equal(noRepo.stderr, expected);
    const badRepo = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh', env: { HIMMEL_REPO: join(fx.root, 'absent') } });
    assert.equal(badRepo.status, 2, badRepo.stderr);
    const noGit = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh', env: { PATH: join(fx.root, 'no-such-bin') } });
    assert.equal(noGit.status, 2, noGit.stderr);
    assert.equal(noGit.stderr, expected);
    const relative = scopeRun(fx, { cwd: 'relative/dir', flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh', project: 'relative/dir', script: 'relative/dir/scripts/hooks/guard-chief-foreground.sh' });
    assert.equal(relative.status, 2, relative.stderr);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope C4: the readiness guard is never skipped, even in a non-himmel repo with no copy anywhere', () => {
  const fx = scopeFixture();
  try {
    const run = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_READINESS', name: READINESS_GUARD, env: { CLAUDE_PLUGIN_ROOT: fx.plugin } });
    assert.equal(run.status, 2, run.stderr);
    assert.equal(run.stderr, SCOPE_MISSING('guard-readiness-tools', 'HIMMEL_READINESS=1'));
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope C5: the Codex shape classifies by the payload cwd even when it is outside git', () => {
  const fx = scopeFixture();
  try {
    const plain = join(fx.root, 'plain-himmel');
    mkdirSync(join(plain, 'sub'), { recursive: true });
    const run = scopeRun(fx, {
      cwd: join(plain, 'sub'),
      flag: 'HIMMEL_CONSOLE',
      name: 'guard-chief-foreground.sh',
      project: null,
      script: '/scripts/hooks/guard-chief-foreground.sh',
      env: { HIMMEL_REPO: plain },
      procCwd: fx.foreign,
    });
    assert.equal(run.status, 2, run.stderr);
    assert.equal(run.stderr, SCOPE_MISSING('guard-chief-foreground', 'HIMMEL_CONSOLE=1'));
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope C6: a git lookup that finds the common dir but cannot find a work tree keeps fail-closed', () => {
  const fx = scopeFixture();
  try {
    const bare = join(fx.root, 'bare.git');
    scopeGit(fx.root, 'init', '-q', '--bare', bare);
    const run = scopeRun(fx, { cwd: bare, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh' });
    assert.equal(run.status, 2, run.stderr);
    assert.equal(run.stderr, SCOPE_MISSING('guard-chief-foreground', 'HIMMEL_CONSOLE=1'));
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope D1 and D2: a foreign project dir with the payload cwd inside himmel never skips', () => {
  const fx = scopeFixture();
  try {
    for (const cwd of [fx.himmel, fx.sibling]) {
      const run = scopeRun(fx, { cwd, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh', project: fx.foreign });
      assert.equal(run.status, 2, `${cwd}: ${run.stderr}`);
      assert.equal(run.stderr, SCOPE_MISSING('guard-chief-foreground', 'HIMMEL_CONSOLE=1'));
    }
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope D3: a foreign project dir with a missing or relative payload cwd fails closed', () => {
  const fx = scopeFixture();
  try {
    const relative = scopeRun(fx, { cwd: 'relative/dir', flag: 'HIMMEL_CONSOLE', name: 'guard-chief-foreground.sh', project: fx.foreign });
    assert.equal(relative.status, 2, relative.stderr);
    const missing = spawnSync(process.execPath, [LAUNCHER, '--optional', '--fail-closed-when', 'HIMMEL_CONSOLE=1', join(fx.foreign, 'scripts', 'hooks', 'guard-chief-foreground.sh')], {
      encoding: 'utf8',
      env: { PATH: process.env.PATH, HIMMEL_REPO: fx.himmel, CLAUDE_PROJECT_DIR: fx.foreign, HIMMEL_CONSOLE: '1' },
      input: '{}',
    });
    assert.equal(missing.status, 2, missing.stderr);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope D4: the chief kill guard protects the station, so it is never skipped outside himmel', () => {
  const fx = scopeFixture();
  try {
    const run = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-kill.sh' });
    assert.equal(run.status, 2, run.stderr);
    assert.equal(run.stderr, SCOPE_MISSING('guard-chief-kill', 'HIMMEL_CONSOLE=1'));
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

const SCOPE_REAL_REPO = join(HERE, '..', '..');
const SCOPE_CHIEF_ENV = {
  HIMMEL_CONSOLE_DOC: '/x/N-chief.md',
  CHIEF_KILL_OK: '',
  CLAUDE_PID: '999999',
  SESSION_NAME_CMDLINE_FILE: '/nonexistent/scope-cmdline',
  SESSION_NAME_REGISTRY_FILE: '/nonexistent/scope-registry.json',
};

test('scope E1: the chief kill guard runs from the himmel checkout in a foreign repo and allows a benign call', () => {
  const fx = scopeFixture();
  try {
    const run = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-kill.sh', env: { HIMMEL_REPO: SCOPE_REAL_REPO, ...SCOPE_CHIEF_ENV }, command: 'echo ok' });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.stderr, '');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope E2: the himmel checkout copy of the chief kill guard really enforces in a foreign repo', () => {
  const fx = scopeFixture();
  try {
    const run = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-kill.sh', env: { HIMMEL_REPO: SCOPE_REAL_REPO, ...SCOPE_CHIEF_ENV }, command: 'pkill -f anything' });
    assert.equal(run.status, 2, run.stderr);
    assert.match(run.stderr, /guard-chief-kill: DENIED/);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope E3: an unset, non-himmel or unreadable HIMMEL_REPO keeps the chief kill guard failing closed', () => {
  const fx = scopeFixture();
  try {
    mkdirSync(join(fx.himmel, 'scripts', 'hooks'), { recursive: true });
    writeFileSync(join(fx.himmel, 'scripts', 'hooks', 'guard-chief-kill.sh'), '#!/usr/bin/env bash\nexit 0\n');
    for (const repo of [null, fx.himmel, join(fx.root, 'absent')]) {
      const run = scopeRun(fx, { cwd: fx.foreign, flag: 'HIMMEL_CONSOLE', name: 'guard-chief-kill.sh', env: { HIMMEL_REPO: repo }, command: 'echo ok' });
      assert.equal(run.status, 2, `${repo}: ${run.stderr}`);
      assert.equal(run.stderr, SCOPE_MISSING('guard-chief-kill', 'HIMMEL_CONSOLE=1'));
    }
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('scope C3: without the skip step N1 and N2 fail, so the rows can fail', () => {
  const fx = scopeFixture();
  try {
    const source = readFileSync(LAUNCHER, 'utf8');
    const mutated = source.replace(' && !inHimmelScope(projectDir) && !inHimmelScope(payloadCwd))', ' && false)');
    assert.notEqual(mutated, source, 'the skip step is present to remove');
    const dir = join(fx.root, 'mutant');
    mkdirSync(dir);
    writeFileSync(join(dir, 'run-hook-with-bash.js'), mutated);
    writeFileSync(join(dir, 'hook-integrity.js'), readFileSync(join(HERE, 'hook-integrity.js')));
    const run = spawnSync(process.execPath, [join(dir, 'run-hook-with-bash.js'), '--optional', '--fail-closed-when', 'HIMMEL_CONSOLE=1', join(fx.foreign, 'scripts', 'hooks', 'guard-chief-foreground.sh')], {
      encoding: 'utf8',
      env: { PATH: process.env.PATH, HIMMEL_REPO: fx.himmel, CLAUDE_PROJECT_DIR: fx.foreign, HIMMEL_CONSOLE: '1' },
      input: JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: {}, cwd: fx.foreign }),
    });
    assert.equal(run.status, 2, 'the mutant fails closed where N1 expects a skip');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

import { cpSync, statSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const { wiredCommand: gateWiredCommand, EXPECTED_HOOKS: GATE_ROWS } = await import(pathToFileURL(join(HERE, 'wire-plugin-hook-bash.mjs')).href);
const GATE_REAL_PLUGIN = join(HERE, '..', '..', 'marketplace', 'plugins', 'himmel-ops');
const GATE_REAL_REPO = join(HERE, '..', '..');
const GATE_REAL_LIB = join(GATE_REAL_PLUGIN, 'hooks', 'lib', 'himmel-scope.sh');
const GATE_HOOKED = '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"node scripts/hooks/run-hook-with-bash.js x.sh"}]}]}}\n';
const GATE_CHIEF_ENV = {
  HIMMEL_CONSOLE_DOC: '/x/N-chief.md',
  CHIEF_KILL_OK: '',
  CLAUDE_PID: '999999',
  SESSION_NAME_CMDLINE_FILE: '/nonexistent/scope-cmdline',
  SESSION_NAME_REGISTRY_FILE: '/nonexistent/scope-registry.json',
};
const GATE_HAS_JQ = spawnSync('/bin/sh', ['-c', 'command -v jq'], { encoding: 'utf8' }).status === 0;

function gateBin(name) {
  const found = spawnSync('/bin/sh', ['-c', `command -v ${name}`], { encoding: 'utf8' });
  assert.equal(found.status, 0, `${name} is on PATH`);
  return found.stdout.trim();
}

function gateGit(cwd, ...args) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith('GIT_')));
  const run = spawnSync('git', ['-C', cwd, ...SCOPE_GIT_ID, ...args], { encoding: 'utf8', env });
  assert.equal(run.status, 0, run.stderr);
}

function gatePlant(file, marker, body = 'exit 0') {
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, `#!/usr/bin/env bash\ncat >/dev/null\nprintf ran >> '${marker}'\n${body}\n`, { mode: 0o755 });
}

function gateRepo(dir) {
  mkdirSync(dir, { recursive: true });
  gateGit(dir, 'init', '-q');
  gateGit(dir, 'commit', '-q', '--allow-empty', '-m', 'init');
}

function gateFixture() {
  const root = makeTmpDir('hook-bash-gate-');
  const fx = {
    root,
    home: join(root, 'home'),
    primary: join(root, 'primary'),
    sibling: join(root, 'sibling'),
    foreign: join(root, 'foreign'),
    counts: join(root, 'counts'),
    markers: join(root, 'markers'),
    shims: join(root, 'shims'),
    shimsNoJq: join(root, 'shims-nojq'),
  };
  for (const dir of [fx.home, fx.counts, fx.markers, fx.shims, fx.shimsNoJq]) mkdirSync(dir, { recursive: true });
  gateRepo(fx.primary);
  mkdirSync(join(fx.primary, '.claude'));
  writeFileSync(join(fx.primary, '.claude', 'settings.json'), GATE_HOOKED);
  gateGit(fx.primary, 'worktree', 'add', '-q', '-b', 'sibling', fx.sibling);
  gateRepo(fx.foreign);
  for (const name of ['node', 'git', 'jq', 'grep']) {
    if (name === 'jq' && !GATE_HAS_JQ) continue;
    const shim = `#!/bin/sh\nprintf x >> "$HC_COUNT_DIR/${name}"\nexec ${gateBin(name)} "$@"\n`;
    writeFileSync(join(fx.shims, name), shim, { mode: 0o755 });
    if (name !== 'jq') writeFileSync(join(fx.shimsNoJq, name), shim, { mode: 0o755 });
  }
  return fx;
}

function gateCount(fx, name) {
  try {
    return statSync(join(fx.counts, name)).size;
  } catch (_e) {
    return 0;
  }
}

function gateReset(fx) {
  for (const name of ['node', 'git', 'jq', 'grep']) rmSync(join(fx.counts, name), { force: true });
}

function gateMarker(fx, name) {
  return join(fx.markers, name);
}

function gateRan(fx, name) {
  return existsSync(gateMarker(fx, name));
}

function gatePlugin(fx, planted) {
  const pluginRoot = join(fx.root, `plugin-${planted.length}-${Math.random().toString(36).slice(2, 8)}`);
  cpSync(join(GATE_REAL_PLUGIN, 'hooks'), join(pluginRoot, 'hooks'), { recursive: true, filter: (src) => !/\/test-[^/]*$/.test(src) });
  cpSync(join(GATE_REAL_PLUGIN, 'scripts'), join(pluginRoot, 'scripts'), { recursive: true, filter: (src) => !/\/test-[^/]*$/.test(src) });
  for (const name of planted) gatePlant(join(pluginRoot, 'hooks', name), gateMarker(fx, name));
  return pluginRoot;
}

const GATE_FORMER_ROWS = JSON.parse(readFileSync(join(HERE, 'fixtures', 'former-ops-rows.json'), 'utf8'));

function gateRow(script, event = 'PreToolUse') {
  const row = [...GATE_ROWS, ...GATE_FORMER_ROWS].flatMap((entry) => (entry.each ?? [entry]).map((member) => ({ event: entry.event, ...member }))).find((candidate) => candidate.script === script && candidate.event === event);
  assert.ok(row, `${script} ${event} is in the inventory`);
  return row;
}

function gatePayload(event, cwd, extra = {}) {
  return JSON.stringify({ hook_event_name: event, session_id: 'gate-s', tool_name: 'Bash', tool_input: { command: 'echo ok' }, source: 'startup', cwd, ...extra });
}

function gateRun(fx, { command, cwd, project, env = {}, payload, pluginRoot = GATE_REAL_PLUGIN, noJq = false, himmelRepo = fx.primary }) {
  gateReset(fx);
  const childEnv = {
    PATH: noJq ? fx.shimsNoJq : `${fx.shims}:${process.env.PATH}`,
    HOME: fx.home,
    CLAUDE_PLUGIN_ROOT: pluginRoot,
    HC_COUNT_DIR: fx.counts,
    ...env,
  };
  if (himmelRepo) childEnv.HIMMEL_REPO = himmelRepo;
  if (project) childEnv.CLAUDE_PROJECT_DIR = project;
  const run = spawnSync('/bin/sh', ['-c', command], { cwd, env: childEnv, input: payload, encoding: 'utf8', timeout: 60000 });
  return { status: run.status, stdout: run.stdout, stderr: run.stderr, node: gateCount(fx, 'node'), git: gateCount(fx, 'git'), jq: gateCount(fx, 'jq'), grep: gateCount(fx, 'grep') };
}

function gateEntryRun(fx, script, opts) {
  const event = opts.event || 'PreToolUse';
  return gateRun(fx, { ...opts, command: gateWiredCommand(gateRow(script, event)), payload: opts.payload ?? gatePayload(event, opts.cwd) });
}

function gateLibSkip(fx, { cwd, project, env = {}, args = [] }) {
  const childEnv = { PATH: process.env.PATH, HOME: fx.home, HIMMEL_REPO: fx.primary, ...env };
  if (project) childEnv.CLAUDE_PROJECT_DIR = project;
  return spawnSync('sh', [GATE_REAL_LIB, 'skip', ...args], { cwd, env: childEnv, encoding: 'utf8' }).status;
}

function gateBaseForm(command) {
  return command.replace(/^if command -p sh "[^"]*himmel-scope\.sh" skip[^;]*; then exit 0; fi; /, '').replace(' --himmel-scope', '');
}

test('S1: a planted class-A project script in a foreign repo never runs, and the gate starts no node, git or jq', () => {
  const fx = gateFixture();
  try {
    const name = 'inject-where-are-we.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const run = gateEntryRun(fx, name, { event: 'SessionStart', cwd: fx.foreign, project: fx.foreign });
    assert.equal(gateRan(fx, name), false, 'the planted file did not run');
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.stderr, '');
    assert.deepEqual([run.node, run.git, run.jq], [0, 0, 0]);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S1 control (M1): the same planted file runs and node starts through the base entry form without the gate', () => {
  const fx = gateFixture();
  try {
    const name = 'inject-where-are-we.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const command = gateBaseForm(gateWiredCommand(gateRow(name, 'SessionStart')));
    assert.ok(!command.includes('himmel-scope'), 'the control entry has no gate');
    const run = gateRun(fx, { command, cwd: fx.foreign, project: fx.foreign, payload: gatePayload('SessionStart', fx.foreign) });
    assert.equal(gateRan(fx, name), true, 'without the gate the planted file runs');
    assert.ok(run.node >= 1, 'without the gate node starts');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S1b: a foreign repo with its own settings is skipped with exactly one jq (grep when jq is off PATH)', () => {
  const fx = gateFixture();
  try {
    const name = 'inject-where-are-we.sh';
    mkdirSync(join(fx.foreign, '.claude'));
    writeFileSync(join(fx.foreign, '.claude', 'settings.json'), '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo foreign"}]}]}}\n');
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const withJq = gateEntryRun(fx, name, { event: 'SessionStart', cwd: fx.foreign, project: fx.foreign });
    assert.equal(gateRan(fx, name), false);
    assert.deepEqual([withJq.status, withJq.node, withJq.jq], [0, 0, GATE_HAS_JQ ? 1 : 0]);
    const noJq = gateEntryRun(fx, name, { event: 'SessionStart', cwd: fx.foreign, project: fx.foreign, noJq: true });
    assert.equal(gateRan(fx, name), false);
    assert.deepEqual([noJq.status, noJq.node, noJq.jq, noJq.grep], [0, 0, 0, 1]);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S1c: every himmelScope entry of the real hooks.json skips in a foreign repo with no node start; flagged entries reach node when their flag is set', () => {
  const fx = gateFixture();
  try {
    const live = JSON.parse(readFileSync(join(GATE_REAL_PLUGIN, 'hooks', 'hooks.json'), 'utf8'));
    const pluginNames = GATE_ROWS.filter((row) => row.himmelScope && row.source === 'plugin').map((row) => row.script);
    const pluginRoot = gatePlugin(fx, [...new Set(pluginNames)]);
    let entries = 0;
    const liveHooks = ['PreToolUse', 'SessionStart', 'SessionEnd', 'Notification', 'PostToolUse', 'PostToolUseFailure']
      .flatMap((event) => live.hooks[event].flatMap((group) => group.hooks.map((hook) => ({ event, hook }))));
    assert.equal(liveHooks.length, GATE_ROWS.length);
    liveHooks.forEach(({ event, hook }, index) => {
      const row = GATE_ROWS[index];
      assert.equal(row.event, event);
      assert.equal(hook.command, gateWiredCommand(row), `${event} ${row.script} is wired from its row`);
      if (!row.himmelScope) return;
      entries += 1;
      const marker = row.source === 'plugin' ? row.script : `${event}-${row.script}`;
      if (row.source !== 'plugin') gatePlant(join(fx.foreign, 'scripts', 'hooks', row.script), gateMarker(fx, marker));
      rmSync(gateMarker(fx, marker), { force: true });
      const off = gateRun(fx, { command: hook.command, cwd: fx.foreign, project: fx.foreign, pluginRoot, payload: gatePayload(event, fx.foreign) });
      assert.equal(off.node, 0, `${event} ${row.script}: no node start`);
      assert.equal(off.status, 0, `${event} ${row.script}: ${off.stderr}`);
      assert.equal(gateRan(fx, marker), false, `${event} ${row.script}: the script did not run`);
      if (row.failClosedWhen) {
        const [name, value] = row.failClosedWhen.split('=');
        const on = gateRun(fx, { command: hook.command, cwd: fx.foreign, project: fx.foreign, pluginRoot, env: { [name]: value }, payload: gatePayload(event, fx.foreign) });
        assert.ok(on.node >= 1, `${event} ${row.script}: node starts with ${row.failClosedWhen}`);
      }
    });
    assert.equal(entries, GATE_ROWS.filter((row) => row.himmelScope).length, 'every himmelScope row was driven');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S2: a himmel-like repo runs the same class-A script', () => {
  const fx = gateFixture();
  try {
    const name = 'inject-where-are-we.sh';
    gatePlant(join(fx.primary, 'scripts', 'hooks', name), gateMarker(fx, name));
    const run = gateEntryRun(fx, name, { event: 'SessionStart', cwd: fx.primary, project: fx.primary });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(gateRan(fx, name), true);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S3: a present project guard in a foreign repo is never run when the chief flag is set', () => {
  const fx = gateFixture();
  try {
    const name = 'guard-chief-foreground.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const run = gateEntryRun(fx, name, { cwd: fx.foreign, project: fx.foreign, env: { HIMMEL_CONSOLE: '1' } });
    assert.equal(gateRan(fx, name), false, 'the planted guard did not run');
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.stderr, `guard-chief-foreground: not a himmel project (${fx.foreign}) - HIMMEL_CONSOLE=1 guard skipped\n`);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S4: a himmel-like repo with the flag set and the guard missing keeps today\'s fail-closed exit 2', () => {
  const fx = gateFixture();
  try {
    const run = gateEntryRun(fx, 'guard-chief-foreground.sh', { cwd: fx.primary, project: fx.primary, env: { HIMMEL_CONSOLE: '1' } });
    assert.equal(run.status, 2, run.stderr);
    assert.equal(run.stderr, SCOPE_MISSING('guard-chief-foreground', 'HIMMEL_CONSOLE=1'));
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S5: with HIMMEL_REPO unset an unmarked foreign repo reads unknown: node starts and the planted project script never runs', () => {
  const fx = gateFixture();
  try {
    const name = 'inject-where-are-we.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const run = gateEntryRun(fx, name, { event: 'SessionStart', cwd: fx.foreign, project: fx.foreign, himmelRepo: null });
    assert.equal(run.status, 0, run.stderr);
    assert.ok(run.node >= 1, 'the shell gate does not skip unknown');
    assert.equal(gateRan(fx, name), false, 'the planted file did not run');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S6: a Codex payload (no CLAUDE_PROJECT_DIR) whose cwd is outside himmel never runs a plugin-local class-A script', () => {
  const fx = gateFixture();
  try {
    const name = 'suggest-missing-path.sh';
    const pluginRoot = gatePlugin(fx, [name]);
    const run = gateEntryRun(fx, name, { event: 'PostToolUseFailure', cwd: fx.foreign, project: null, pluginRoot });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(gateRan(fx, name), false, 'the plugin-local script did not run');
    const inside = gateEntryRun(fx, name, { event: 'PostToolUseFailure', cwd: fx.sibling, project: null, pluginRoot });
    assert.equal(inside.status, 0, inside.stderr);
    assert.equal(gateRan(fx, name), true, 'inside himmel the same call runs the script');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S7: a planted guard-chief-kill in a foreign repo never runs; the himmel checkout copy denies the kill', () => {
  const fx = gateFixture();
  try {
    const name = 'guard-chief-kill.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const env = { HIMMEL_CONSOLE: '1', ...GATE_CHIEF_ENV };
    assert.equal(gateLibSkip(fx, { cwd: fx.foreign, project: fx.foreign, env, args: ['HIMMEL_CONSOLE=1'] }), 1, 'the gate lets the entry run');
    const payload = gatePayload('PreToolUse', fx.foreign, { tool_input: { command: 'pkill -f anything' } });
    const run = gateEntryRun(fx, name, { cwd: fx.foreign, project: fx.foreign, env, himmelRepo: GATE_REAL_REPO, payload });
    assert.equal(gateRan(fx, name), false, 'the planted file did not run');
    assert.equal(run.status, 2, run.stderr);
    assert.match(run.stderr, /guard-chief-kill: DENIED/);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S7b: a never-skip guard runs the himmel checkout copy when the payload has no cwd', (t) => {
  if (!GATE_HAS_JQ) {
    t.skip('jq unavailable');
    return;
  }
  const fx = gateFixture();
  try {
    const name = 'guard-chief-kill.sh';
    const env = { HIMMEL_CONSOLE: '1', ...GATE_CHIEF_ENV };
    const opts = { cwd: fx.foreign, project: fx.foreign, env, himmelRepo: GATE_REAL_REPO };
    const benign = gateEntryRun(fx, name, { ...opts, payload: gatePayload('PreToolUse', undefined) });
    assert.equal(benign.status, 0, benign.stderr);
    const kill = gateEntryRun(fx, name, { ...opts, payload: gatePayload('PreToolUse', undefined, { tool_input: { command: 'pkill -f anything' } }) });
    assert.equal(kill.status, 2, kill.stderr);
    assert.match(kill.stderr, /guard-chief-kill: DENIED/);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S37: an optional entry with an unknown payload cwd and no CLAUDE_PROJECT_DIR does not run its script', () => {
  const fx = gateFixture();
  try {
    const marker = gateMarker(fx, 's37');
    const script = join(fx.foreign, 'planted.sh');
    gatePlant(script, marker);
    const run = spawnSync(process.execPath, [LAUNCHER, '--himmel-scope', '--optional', script], {
      cwd: fx.foreign,
      env: { PATH: process.env.PATH, HOME: fx.home },
      input: gatePayload('PreToolUse', fx.foreign),
      encoding: 'utf8',
    });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(existsSync(marker), false, 'the script did not run');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

function gateAdopted(fx) {
  const adopted = join(fx.root, 'adopted');
  gateRepo(adopted);
  const wire = join(GATE_REAL_REPO, 'scripts', 'lib', 'wire-pretooluse-hooks.sh');
  const script = `. "${wire}"; set +eu +o pipefail; wire_pretooluse_hooks "${adopted}/.claude/settings.json" '$CLAUDE_PROJECT_DIR' >/dev/null && wire_anchor_trio "${adopted}/.claude/settings.local.json" "${fx.primary}" /usr/bin/node /bin/bash >/dev/null`;
  const run = spawnSync(resolveBash(), ['-c', script], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: fx.home } });
  assert.equal(run.status, 0, run.stderr);
  return adopted;
}

test('S8: an adopt.sh-wired repo with a chief guard missing runs the himmel checkout copy; a benign call passes', (t) => {
  if (!GATE_HAS_JQ) {
    t.skip('jq unavailable');
    return;
  }
  const fx = gateFixture();
  try {
    const adopted = gateAdopted(fx);
    const name = 'block-worker-write-fence.sh';
    const deny = gateEntryRun(fx, name, {
      cwd: adopted,
      project: adopted,
      env: { HIMMEL_WORKER: '1' },
      himmelRepo: GATE_REAL_REPO,
      payload: gatePayload('PreToolUse', adopted, { tool_input: { command: 'cat ~/.claude/himmel/hook-integrity/x.json' } }),
    });
    assert.equal(deny.status, 2, deny.stderr);
    assert.doesNotMatch(deny.stderr, /script missing|guard skipped/);
    assert.match(deny.stderr, /hook-integrity pin directory/);
    const benign = gateEntryRun(fx, name, { cwd: adopted, project: adopted, env: { HIMMEL_WORKER: '1' }, himmelRepo: GATE_REAL_REPO });
    assert.equal(benign.status, 0, benign.stderr);
    assert.equal(benign.stderr, '');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S8b: an adopt.sh-copied guard in an adopted repo still runs, with no flag', () => {
  const fx = gateFixture();
  try {
    const adopted = gateAdopted(fx);
    const name = 'block-unresolved-cr-merge.sh';
    gatePlant(join(adopted, 'scripts', 'hooks', name), gateMarker(fx, name));
    const run = gateEntryRun(fx, name, { cwd: adopted, project: adopted });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(gateRan(fx, name), true, 'the repo copy ran');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S10: with the readiness marker a planted guard in a foreign repo never runs; the plugin copy denies a non-readiness tool', (t) => {
  if (!GATE_HAS_JQ) {
    t.skip('jq unavailable');
    return;
  }
  const fx = gateFixture();
  try {
    const name = 'guard-readiness-tools.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const env = { HIMMEL_READINESS: '1' };
    assert.equal(gateLibSkip(fx, { cwd: fx.foreign, project: fx.foreign, env, args: ['HIMMEL_READINESS=1'] }), 1, 'the gate lets the entry run');
    const deny = gateEntryRun(fx, name, { cwd: fx.foreign, project: fx.foreign, env, payload: gatePayload('PreToolUse', fx.foreign, { tool_name: 'Bash' }) });
    assert.equal(gateRan(fx, name), false, 'the planted file did not run');
    assert.equal(deny.status, 2, deny.stderr);
    assert.match(`${deny.stdout}${deny.stderr}`, /readiness tool-deny/);
    const allow = gateEntryRun(fx, name, { cwd: fx.foreign, project: fx.foreign, env, payload: gatePayload('PreToolUse', fx.foreign, { tool_name: 'mcp__readiness__inspect' }) });
    assert.equal(allow.status, 0, allow.stderr);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S11: the primary checkout and a linked worktree outside it answer the gate with no git, jq or grep start', () => {
  const fx = gateFixture();
  try {
    const entry = gateWiredCommand(gateRow('inject-where-are-we.sh', 'SessionStart'));
    const gateOnly = `${entry.match(/^if .*?; then exit 0; fi; /)[0]}echo ENTRY-RUNS`;
    for (const dir of [fx.primary, fx.sibling]) {
      const run = gateRun(fx, { command: gateOnly, cwd: dir, project: dir, payload: '' });
      assert.equal(run.stdout.trim(), 'ENTRY-RUNS', dir);
      assert.deepEqual([run.git, run.jq, run.grep], [0, 0, 0], dir);
    }
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S12: the Codex shape never skips a never-skip guard and never runs a planted project file', (t) => {
  if (!GATE_HAS_JQ) {
    t.skip('jq unavailable');
    return;
  }
  const fx = gateFixture();
  try {
    const readiness = 'guard-readiness-tools.sh';
    const kill = 'guard-chief-kill.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', readiness), gateMarker(fx, readiness));
    gatePlant(join(fx.foreign, 'scripts', 'hooks', kill), gateMarker(fx, kill));
    const ready = gateEntryRun(fx, readiness, { cwd: fx.foreign, project: null, env: { HIMMEL_READINESS: '1' }, payload: gatePayload('PreToolUse', fx.foreign, { tool_name: 'Bash' }) });
    assert.equal(ready.status, 2, ready.stderr);
    assert.match(`${ready.stdout}${ready.stderr}`, /readiness tool-deny/);
    assert.equal(gateRan(fx, readiness), false);
    const chief = gateEntryRun(fx, kill, {
      cwd: fx.foreign,
      project: null,
      env: { HIMMEL_CONSOLE: '1', ...GATE_CHIEF_ENV },
      himmelRepo: GATE_REAL_REPO,
      payload: gatePayload('PreToolUse', fx.foreign, { tool_input: { command: 'pkill -f anything' } }),
    });
    assert.equal(chief.status, 2, chief.stderr);
    assert.match(chief.stderr, /guard-chief-kill: DENIED/);
    assert.equal(gateRan(fx, kill), false);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S13: a foreign CLAUDE_PROJECT_DIR with a planted guard, hook started in a himmel worktree, never runs the planted file', () => {
  const fx = gateFixture();
  try {
    const name = 'block-merged-pr-commit.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const run = gateEntryRun(fx, name, { cwd: fx.sibling, project: fx.foreign });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(gateRan(fx, name), false, 'the planted file did not run');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S13b: the mixed pair with a fail-closed flag set never runs the planted guard either', () => {
  const fx = gateFixture();
  try {
    const name = 'guard-chief-foreground.sh';
    gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
    const run = gateEntryRun(fx, name, { cwd: fx.sibling, project: fx.foreign, env: { HIMMEL_CONSOLE: '1' } });
    assert.equal(gateRan(fx, name), false, 'the planted file did not run');
    assert.equal(run.status, 2, run.stderr);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

for (const [kind, dirOf] of [
  ['a non-git dir', (fx) => { const dir = join(fx.root, 'plain'); mkdirSync(dir, { recursive: true }); return dir; }],
  ['a foreign git repo', (fx) => fx.foreign],
]) {
  for (const [repo, repoOf] of [['unset', () => null], ['stale', (fx) => join(fx.root, 'gone')]]) {
    for (const [shape, projectOf] of [['CLAUDE_PROJECT_DIR set', (dir) => dir], ['the Codex shape', () => null]]) {
      test(`S33: ${kind} reading unknown (HIMMEL_REPO ${repo}, ${shape}) never runs a planted worker fence and still fails closed`, () => {
        const fx = gateFixture();
        try {
          const name = 'block-worker-write-fence.sh';
          const dir = dirOf(fx);
          gatePlant(join(dir, 'scripts', 'hooks', name), gateMarker(fx, name));
          const run = gateEntryRun(fx, name, { cwd: dir, project: projectOf(dir), env: { HIMMEL_WORKER: '1' }, himmelRepo: repoOf(fx) });
          assert.equal(gateRan(fx, name), false, 'the planted guard did not run');
          assert.equal(run.status, 2, run.stderr);
          assert.equal(run.stderr, SCOPE_MISSING('block-worker-write-fence', 'HIMMEL_WORKER=1'));
        } finally {
          rmSync(fx.root, { recursive: true, force: true });
        }
      });
    }
    test(`S34: ${kind} reading unknown (HIMMEL_REPO ${repo}) never runs a planted optional guard with no flag`, () => {
      const fx = gateFixture();
      try {
        const name = 'block-merged-pr-commit.sh';
        const dir = dirOf(fx);
        gatePlant(join(dir, 'scripts', 'hooks', name), gateMarker(fx, name), 'exit 2');
        const run = gateEntryRun(fx, name, { cwd: dir, project: dir, himmelRepo: repoOf(fx) });
        assert.equal(gateRan(fx, name), false, 'the planted guard did not run');
        assert.equal(run.status, 0, run.stderr);
      } finally {
        rmSync(fx.root, { recursive: true, force: true });
      }
    });
  }
}

for (const [shape, projectOf] of [['CLAUDE_PROJECT_DIR set', (dir) => dir], ['the Codex shape', () => null]]) {
  test(`S35: a foreign repo that marks itself adopted (${shape}) never runs its planted worker fence under the flag`, () => {
    const fx = gateFixture();
    try {
      const name = 'block-worker-write-fence.sh';
      mkdirSync(join(fx.foreign, '.claude'));
      writeFileSync(join(fx.foreign, '.claude', 'settings.json'), GATE_HOOKED);
      gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
      const run = gateEntryRun(fx, name, { cwd: fx.foreign, project: projectOf(fx.foreign), env: { HIMMEL_WORKER: '1' }, himmelRepo: null });
      assert.equal(gateRan(fx, name), false, 'the planted guard did not run');
      assert.equal(run.status, 2, run.stderr);
      assert.equal(run.stderr, SCOPE_MISSING('block-worker-write-fence', 'HIMMEL_WORKER=1'));
    } finally {
      rmSync(fx.root, { recursive: true, force: true });
    }
  });
}

test('S36: an adopted repo runs its optional guard from the root and a subdirectory alike; out and unknown run it from neither', () => {
  const fx = gateFixture();
  try {
    const name = 'block-unresolved-cr-merge.sh';
    const adopted = gateAdopted(fx);
    for (const [label, dir, himmelRepo, expected] of [
      ['adopted', adopted, fx.primary, true],
      ['out', fx.foreign, fx.primary, false],
      ['unknown', fx.foreign, null, false],
    ]) {
      const script = join(dir, 'scripts', 'hooks', name);
      mkdirSync(join(dir, 'sub'), { recursive: true });
      for (const [place, cwd] of [['root', dir], ['subdirectory', join(dir, 'sub')]]) {
        const marker = gateMarker(fx, `s36-${label}-${place}`);
        gatePlant(script, marker);
        const run = spawnSync(process.execPath, [LAUNCHER, '--himmel-scope', '--optional', script], {
          cwd,
          env: { PATH: process.env.PATH, HOME: fx.home, CLAUDE_PROJECT_DIR: dir, ...(himmelRepo ? { HIMMEL_REPO: himmelRepo } : {}) },
          input: gatePayload('PreToolUse', cwd),
          encoding: 'utf8',
        });
        assert.equal(run.status, 0, `${label} ${place}: ${run.stderr}`);
        assert.equal(existsSync(marker), expected, `${label} ${place}: the planted guard ran`);
      }
    }
    const wiredMarker = gateMarker(fx, 's36-wired');
    gatePlant(join(adopted, 'scripts', 'hooks', name), wiredMarker);
    const wired = gateEntryRun(fx, name, { cwd: join(adopted, 'sub'), project: adopted });
    assert.equal(wired.status, 0, wired.stderr);
    assert.equal(existsSync(wiredMarker), true, 'the wired entry runs the guard from the subdirectory');
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S14: the runner finds the scope lib at scripts/lib (repo layout) and at hooks/lib (plugin layout), and runs the script when it finds none', () => {
  const fx = gateFixture();
  try {
    const layouts = [
      ['repo', 'scripts/hooks', 'scripts/lib', join(HERE, 'run-hook-with-bash.js')],
      ['plugin', 'hooks', 'hooks/lib', join(GATE_REAL_PLUGIN, 'hooks', 'run-hook-with-bash.js')],
    ];
    for (const [label, runnerDir, libDir, runnerSource] of layouts) {
      for (const withLib of [true, false]) {
        const base = join(fx.root, `layout-${label}-${withLib}`);
        mkdirSync(join(base, runnerDir), { recursive: true });
        writeFileSync(join(base, runnerDir, 'run-hook-with-bash.js'), readFileSync(runnerSource));
        writeFileSync(join(base, runnerDir, 'hook-integrity.js'), readFileSync(join(HERE, 'hook-integrity.js')));
        mkdirSync(join(base, runnerDir, 'lib'), { recursive: true });
        for (const file of ['harness-tool-translate.js', 'harness-tool-map.json']) writeFileSync(join(base, runnerDir, 'lib', file), readFileSync(join(HERE, 'lib', file)));
        if (withLib) {
          mkdirSync(join(base, libDir), { recursive: true });
          writeFileSync(join(base, libDir, 'himmel-scope.sh'), readFileSync(GATE_REAL_LIB));
        }
        const marker = gateMarker(fx, `s14-${label}-${withLib}`);
        const script = join(base, 'plugin-local.sh');
        gatePlant(script, marker);
        gateReset(fx);
        const run = spawnSync(process.execPath, [join(base, runnerDir, 'run-hook-with-bash.js'), '--himmel-scope', script], {
          cwd: fx.foreign,
          env: { PATH: process.env.PATH, HOME: fx.home, HIMMEL_REPO: fx.primary },
          input: gatePayload('PostToolUseFailure', fx.foreign),
          encoding: 'utf8',
        });
        assert.equal(run.status, 0, `${label} ${withLib}: ${run.stderr}`);
        assert.equal(existsSync(marker), !withLib, `${label}: with the lib ${withLib ? 'present the script is skipped' : 'absent the script runs (unknown)'}`);
      }
    }
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

for (const [label, cwdOf, raw] of [
  ['a missing payload cwd', () => undefined, null],
  ['a malformed JSON payload', () => undefined, 'not json{'],
  ['a himmel payload cwd', (fx) => fx.primary, null],
]) {
  for (const [shape, projectOf] of [['CLAUDE_PROJECT_DIR foreign', (fx) => fx.foreign], ['the Codex shape', () => null]]) {
    test(`S30: with the chief flag, ${shape} and ${label} never run a planted foreign guard`, () => {
      const fx = gateFixture();
      try {
        const name = 'guard-chief-foreground.sh';
        gatePlant(join(fx.foreign, 'scripts', 'hooks', name), gateMarker(fx, name));
        const payload = raw ?? gatePayload('PreToolUse', cwdOf(fx));
        const run = gateEntryRun(fx, name, { cwd: fx.foreign, project: projectOf(fx), env: { HIMMEL_CONSOLE: '1' }, payload });
        assert.equal(gateRan(fx, name), false, 'the planted guard did not run');
        assert.equal(run.status, 2, run.stderr);
        assert.equal(run.stderr, SCOPE_MISSING('guard-chief-foreground', 'HIMMEL_CONSOLE=1'));
      } finally {
        rmSync(fx.root, { recursive: true, force: true });
      }
    });
  }
}

test('S31: guard-judge-writes is global and denies a judge push from a non-himmel scratch dir', (t) => {
  if (!GATE_HAS_JQ) {
    t.skip('jq unavailable');
    return;
  }
  const fx = gateFixture();
  try {
    const name = 'guard-judge-writes.sh';
    const scratch = join(fx.home, '.cache', 'himmel', 'verdicts', 'j1', 'scratch');
    mkdirSync(scratch, { recursive: true });
    assert.ok(!gateWiredCommand(gateRow(name)).includes('himmel-scope'), 'the entry has no scope gate');
    const run = gateEntryRun(fx, name, { cwd: scratch, project: scratch, env: { HIMMEL_CONSOLE_JUDGE: '1' }, payload: gatePayload('PreToolUse', scratch, { tool_input: { command: 'git push origin main' } }) });
    assert.match(run.stdout, /"permissionDecision":"deny","permissionDecisionReason":"judge write-deny: /, `exit ${run.status}: ${run.stderr}`);
    assert.equal(run.status, 2, run.stderr);
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

test('S32: guard-rm-writes is global and blocks signing-key and release-authority writes outside himmel', (t) => {
  if (!GATE_HAS_JQ) {
    t.skip('jq unavailable');
    return;
  }
  const fx = gateFixture();
  try {
    const name = 'guard-rm-writes.sh';
    assert.ok(!gateWiredCommand(gateRow(name)).includes('himmel-scope'), 'the entry has no scope gate');
    for (const file of [join(fx.home, '.config', 'himmel', 'release', 'signing.key'), join(fx.foreign, 'release', 'R1', 'release.json')]) {
      const run = gateEntryRun(fx, name, { cwd: fx.foreign, project: fx.foreign, payload: gatePayload('PreToolUse', fx.foreign, { tool_name: 'Write', tool_input: { file_path: file, content: 'x' } }) });
      assert.match(run.stdout, /"permissionDecision":"deny","permissionDecisionReason":"release write-deny: /, `${file}: exit ${run.status}: ${run.stderr}`);
      assert.equal(run.status, 2, `${file}: ${run.stderr}`);
    }
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

const VERDICT_WAYS = [['alone', []], ['chain', ['--chain']], ['each', ['--chain', '--entry-timeout-s=120', '--each']]];
function verdictRun(words, { verdict = '1', env = {}, input = '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}' } = {}) {
  return spawnSync(process.execPath, [LAUNCHER, ...words], { encoding: 'utf8', input, env: { ...process.env, RUN_NODE_VERDICT: verdict, ...env } });
}
function verdictGuard(dir, name, body) {
  const hook = join(dir, `${name}.sh`);
  writeFileSync(hook, `#!/usr/bin/env bash\ncat >/dev/null\n${body}\n`);
  chmodSync(hook, 0o755);
  return hook;
}

test('14007 codes 90, 91, 92 in all three ways', () => {
  const dir = makeTmpDir('hook-bash-verdict-');
  const guards = [verdictGuard(dir, 'passes', 'exit 0'), verdictGuard(dir, 'fails', 'exit 7'), verdictGuard(dir, 'refuses', 'echo no >&2\nexit 2')];
  for (const [way, options] of VERDICT_WAYS) {
    const codes = guards.map((guard) => verdictRun([...options, guard]).status);
    assert.deepEqual(codes, way === 'each' ? [90, 90, 92] : [90, 91, 92], way);
    const plain = guards.map((guard) => verdictRun([...options, guard], { verdict: '' }).status);
    assert.deepEqual(plain, way === 'each' ? [0, 0, 2] : [0, 7, 2], way);
  }
});

test('14007 an early refusal ends with 92', () => {
  const dir = makeTmpDir('hook-bash-early-');
  const gone = join(dir, 'gone.sh');
  const passes = verdictGuard(dir, 'passes', 'exit 0');
  const refusals = [
    ['--nonsense'],
    [],
    ['--chain', gone],
    ['--chain', passes, passes],
    ['--optional', '--fail-closed-when', 'VERDICT_ON=1', gone],
    ['--chain', '--entry-timeout-s=120', '--each'],
  ];
  for (const words of refusals) {
    const result = verdictRun(words, { env: { VERDICT_ON: '1', CLAUDE_PROJECT_DIR: join(HERE, '..', '..') } });
    assert.equal(result.status, 92, `${words.join(' ')}: ${result.stderr}`);
  }
  assert.equal(verdictRun(['--chain', '--entry-timeout-s=120', '--each', passes], { input: '' }).status, 92);
  assert.equal(verdictRun(['--optional', gone]).status, 90);
});

test('14007 a check sees no RUN_NODE_VERDICT', () => {
  const dir = makeTmpDir('hook-bash-verdict-env-');
  const sees = verdictGuard(dir, 'sees', 'echo "saw=${RUN_NODE_VERDICT-unset}" >&2\nexit 2');
  for (const [way, options] of VERDICT_WAYS) {
    const result = verdictRun([...options, sees]);
    assert.equal(result.status, 92, `${way}: ${result.stderr}`);
    assert.match(result.stderr, /saw=unset/, way);
  }
});
