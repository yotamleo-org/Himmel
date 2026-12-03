import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { chmodSync, existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import { classifyCommand } from './wire-hook-bash.mjs';

const require = createRequire(import.meta.url);
const {
  DEFAULT_CHAIN_BUDGET_MS,
  DEFAULT_ENTRY_TIMEOUT_MS,
  MIN_MEMBER_TIMEOUT_MS,
  MUST_RUN_CHAIN_MEMBERS,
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

const norm = (value) => String(value).replace(/\\/g, '/');

// A ~15 KB heredoc command timed out the chokepoint text guard's
// 15 s window (257 logged denies, nothing ran). The window scales with payload.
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

test('the hook child collates by bytes: LC_COLLATE=C, and LC_ALL replaced only when set', () => {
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
    assert.match(withoutAll.stderr, /COLLATE=C ALL=unset\n/);
    const chained = run(['--chain', hook], { LC_ALL: 'en_US.UTF-8' }, false);
    assert.match(chained.stderr, /COLLATE=C ALL=C\n/);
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

// A DELETED guard must not silently pass in a
// DISPATCHED WORKER. `--optional` alone exits 0 on a missing script, so a worker
// holding Edit(<worktree>/**) + Bash(node *) could remove the guard in one
// command and disable it for every later tool call. A worker cannot strip the
// marker either — a tool-call child cannot edit the harness process env — so
// under the marker a deleted hook bricks the worker, which is the correct
// outcome for tampering.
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

// The other half: an INTERACTIVE session whose cwd is outside a himmel checkout
// (the luna vault) has no himmel scripts/ tree, so the hook is legitimately
// absent. Keying on a provider env instead of worker-ness would deny every
// Bash/PowerShell/MCP call there. The marker is absent, so it must pass — even
// with a provider URL set.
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

// The CALL-SITE half of this resolver's contract. A bare `bash`
// spawned from Node/Bun/pwsh resolves through the SPAWNING process's PATH,
// which on Windows finds C:\Windows\System32\bash.exe (the WSL launcher)
// before Git Bash: a 600s hang or a silent wrong-shell run. The resolver above
// only helps where it is actually called, so this scans the covered trees for
// a spawn that still names a bare "bash".
//
// NOT flagged, deliberately: a bare `bash` INSIDE a fixture — a stub script's
// own shebang, a heredoc a test writes, an expected-argv string. Those run in
// an ALREADY-RUNNING bash and are not spawn sites; the patterns below match
// only the interpreter argument of a spawn/exec call, or a pwsh `& bash`.
const BASH_LINT_TREES = [
  'scripts/telegram',
  'scripts/himmelctl',
  'scripts/hooks',
  'scripts/lanes',
  'marketplace/plugins',
];
// Every JS/TS module extension in one rule, per tree: a per-tree extension list
// let a .ts under scripts/lanes (or any .cjs) introduce a bare-bash spawn the
// scan never opened.
const BASH_LINT_EXT = /\.(?:[cm]?js|[cm]?ts)$/;
// The trailing boundary is quote-OR-space so a command-STRING call -- one that
// passes the whole command line as a single quoted argument to exec/execSync --
// is caught too, not just the argv form. "bashful" still
// does not match. NB the scan is textual, so a covered file that merely spells
// that shape out in PROSE trips it: reword the comment, do not exempt the file.
// The name is matched with a trailing `[A-Za-z]*` so a local
// WRAPPER around the spawn is caught too, not just the node built-ins. That
// hole let scripts/himmelctl/lib/probes.js hand the bare name to its own
// spawn wrapper at 13 call sites and still lint clean here — the literal was
// right there, the function name simply was not one of the built-ins.
const SPAWN_BARE_BASH = /(?:spawn|exec)[A-Za-z]*\s*\(\s*\[?\s*["'`]bash(?:["'`]|\s)/;

test('no covered call site spawns a bare "bash" instead of the resolved one', () => {
  const repo = join(HERE, '..', '..');
  const offenders = [];
  for (const rel of BASH_LINT_TREES) {
    let entries = [];
    try {
      entries = readdirSync(join(repo, rel), { recursive: true, withFileTypes: true });
    } catch (_e) {
      continue; // a tree that does not exist in this checkout is not a finding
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

// ------------------------------------------------------------ chain mode
//
// The dispatcher contract: one node launch runs N guardrails in order, the
// first deny short-circuits, and our stdout stays ONE JSON object or empty.

const PAYLOAD = JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command: 'echo hi' } });

// Fixture members. Each writes a marker file so a short-circuit is provable by
// the ABSENCE of a later member's marker, not by output alone.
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
  // Outruns the 500 ms bound the timeout test sets by 6x, so "was it killed?"
  // is not a race — but stays short, because if the kill ever regressed this
  // member would run to completion and the suite would pay it. The assertion
  // still fails in that case (no kill message, wrong ordering), just cheaply.
  'hang.sh': `sleep 3`,
  'hang2.sh': `sleep 3`,
  // Same shape as hang.sh, named like a real must-run security guard so the
  // MUST_RUN_CHAIN_MEMBERS lookup (keyed by basename) actually fires in the
  // fixture dir.
  'block-read-secrets.sh': `sleep 3`,
  // The /pr-check literal guard is must-run too.
  'guard-pr-check-literal.sh': `sleep 3`,
  // The relay write-deny fence (Guard D) is must-run too.
  'guard-relay-writes.sh': `sleep 3`,
  // The worktree-isolation fence is must-run too.
  'block-edit-on-main.sh': `sleep 3`,
  // The memory-index form guard is must-run too.
  'guard-memory-capture.sh': `sleep 3`,
  // The bare-qmd-query fence is must-run too.
  'block-bare-qmd-query.sh': `sleep 3`,
  'block-agy-salus-egress.sh': `sleep 3`,
  // A must-run member that CRASHES (not a timeout) — named like
  // a real must-run guard so MUST_RUN_CHAIN_MEMBERS fires, exits 1 the way a
  // `set -u` abort or a failed `.` source would.
  'block-jira-compound-write.sh': `printf 'boom\\n' >&2; exit 1`,
  // A must-run member killed by a signal (null status), not via
  // our own timeout path.
  'block-git-stash.sh': `kill -9 "$$"`,
  // The LEGACY PreToolUse block spelling — valid output, and not a shape the
  // merge allowlist could carry, so it has to short-circuit.
  'deny-legacy.sh': `printf '{"decision":"block","reason":"legacy block"}'`,
  // Past the 16 MiB member buffer, so spawnSync returns ENOBUFS.
  'flood.sh': `head -c 17000000 /dev/zero | tr '\\0' 'x'`,
  // Advisory bodies for the --lifecycle chain.
  'adv1.sh': `printf 'ADV-ONE\\n'`,
  'adv2.sh': `printf 'ADV-TWO\\n'`,
  'adv3.sh': `printf 'ADV-THREE\\n'`,
};

function chainFixture() {
  const dir = makeTmpDir('hook-bash-chain-');
  for (const [name, body] of Object.entries(MEMBERS)) {
    // Every member drops a marker so "did it run?" is observable.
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

// A killed member leaves its `ran-*` marker (written before its body runs)
// even when SIGKILL lands mid-write, truncating its JSON stdout — the same
// starved-tail symptom the adjoining `ran()` assert already names, not a
// different failure. Route the parse through that assertion (same message)
// so retryFlaky treats it identically, instead of a raw
// JSON.parse SyntaxError it correctly refuses to retry as unrelated.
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

// Two chain-timeout tests race a trivial member's spawn against
// MIN_MEMBER_TIMEOUT_MS (the 500ms floor a spent budget clamps to). That floor
// is sized to the ~210ms per-member p95 the launcher's own comment documents —
// "usually still finishes", not a guarantee — so a loaded box (this suite's own
// prior chain tests, or a neighbor process) can occasionally push a bash.exe
// spawn past 500ms with no launcher misbehaviour at all. Retrying the whole
// attempt re-checks the SAME assertions (nothing here is loosened); it only
// absorbs transient scheduling noise the floor was never meant to survive.
//
// Residual risk: a GENUINE intermittent launcher
// regression that occasionally starves the tail would raise this exact same
// assertion, so no message-based filter can tell it apart from spawn-latency
// noise — that is inherent to any retry-tolerant flake fix, not something
// this function can algorithmically close. The distinction was made ONCE,
// out-of-band: a controlled A/B toggle of windowsHide (the commit under
// bisection) reproduced the identical failure with the flag OFF, and every
// failing run's stderr showed the launcher's kill/skip/clamp bounds reported
// correctly — only the wall-clock "did it finish in time" race varied.
function retryFlaky(fn, expectedMessages, attempts = 8) {
  const messages = Array.isArray(expectedMessages) ? expectedMessages : [expectedMessages];
  for (let i = 1; i <= attempts; i++) {
    try {
      fn();
      return;
    } catch (err) {
      // Only retry the KNOWN timing-sensitive assertions: a
      // blanket catch-and-retry would also mask a real intermittent launcher
      // regression surfacing as a DIFFERENT assertion — a wrong kill/skip
      // message, the decision, or any non-assertion error. Those must fail
      // on the first attempt, not get silently retried away.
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
    // Both bodies land on OUR stderr, in chain order, never on stdout.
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

// The entry's `timeout` bounds the WHOLE chain now, so a member
// that hangs must not be allowed to spend the budget the later security guards
// need — Claude Code would kill the entry and, because a PreToolUse timeout
// fails OPEN, skip them silently. Each member carries its own bound instead.
test('a hung chain member is killed and the chain continues past it', () => {
  retryFlaky(() => withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hang.sh'), join(dir, 'allow.sh')],
      // 2000ms, not the 500ms floor: this member's bound is a free choice (the
      // budget is untouched, default 50s), so give the member AFTER the kill
      // real headroom to spawn under load rather than racing the floor itself —
      // that race is what the budget-clamp test below exists to cover.
      { encoding: 'utf8', input: PAYLOAD, env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000' } },
    );
    // Not a deny: a hook that outran its bound is skipped, exactly as it was
    // when Claude Code killed it as its own settings entry.
    assert.notEqual(result.status, 2);
    // The verbose per-skip line collapsed to one compact line.
    assert.match(result.stderr, /^run-hook-with-bash: SKIP hang\.sh \(budget=2000ms elapsed=\d+ms\) — guard did not evaluate this call\.$/m);
    // The load-bearing half: the member AFTER the hang still ran.
    assert.equal(ran(dir, 'allow.sh'), true, 'a hung member must not starve later guards');
    assert.equal(
      parsedDecision(result, 'a hung member must not starve later guards').hookSpecificOutput.permissionDecision,
      'allow',
    );
  }), 'a hung member must not starve later guards');
});

// A member's own children (a jq it is waiting on) die with it, or a killed
// guard leaves a process pinning a core after the call was already denied.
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
      // a reaped-late zombie is dead too: only a live process state counts
      const alive = (p) => /^[^Z]/.test(spawnSync('ps', ['-o', 'stat=', '-p', String(p)], { encoding: 'utf8' }).stdout.trim());
      assert.equal(alive(process.pid), true, 'the liveness probe must see this test process alive');
      const until = Date.now() + 3000;
      while (alive(pid) && Date.now() < until) spawnSync('sleep', ['0.1']);
      assert.equal(alive(pid), false, 'the killed member left its child running');
    } finally {
      if (pid) try { process.kill(pid, 'SIGKILL'); } catch { /* already gone */ }
    }
  });
});

// The command model runs jq as `timeout --foreground -k 2 N jq …`. A plain
// `timeout` moves itself and jq into a group of their own, which the runner's
// group kill would miss.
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
      if (pid) try { process.kill(pid, 'SIGKILL'); } catch { /* already gone */ }
    }
  });
});

// N members at the full per-member bound can outlast the ENTRY's timeout, and
// that budget blowing is what silently skips the tail. The chain clamps each
// member to what is left, so it always reaches its own end and reports there.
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
          // Per-member bound deliberately LARGER than the whole-chain budget:
          // without the clamp the two hangs alone would run 2 x 4000ms.
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '4000',
          RUN_HOOK_CHAIN_BUDGET_MS: '1200',
        },
      },
    );
    // Assert the BOUNDS the launcher reports, not wall clock: a killed member
    // can leave an orphaned `sleep` holding the pipe on Windows, which makes
    // elapsed time measure the fixture rather than the clamp.
    //
    // Every skip is also reported BY US — that is the point: a budget this far
    // gone still ends with the launcher naming what it dropped, where letting
    // the entry's own timeout fire would have skipped the tail silently.
    //
    // First member: clamped to ~1200ms (the whole budget), well under its own
    // 4000ms bound — proof the budget clamp binds at all. Real overhead
    // between capturing the deadline and spawning member 1 can shave a few ms
    // off under load (observed 1199ms), so match a narrow window rather than
    // the exact literal — 10ms covers the observed jitter with
    // margin without loosening enough to hide a materially early clamp (a
    // wider window would mask a real regression that fires the clamp early).
    // This is itself a timing-sensitive assertion, so it carries
    // a message and is retried too (below) — a heavier-loaded host shaving
    // more than 10ms is the same spawn-latency story as the other two.
    assert.match(
      result.stderr,
      /run-hook-with-bash: SKIP hang\.sh \(budget=(119[0-9]|1200)ms/,
      'first member clamp fell outside the expected budget window',
    );
    // Second: budget spent, so it lands on the 500ms floor, not on 0ms and not
    // on its own 4000ms bound.
    assert.match(result.stderr, /run-hook-with-bash: SKIP hang2\.sh \(budget=500ms/);
    // The floor is the other half: a spent budget clamps the tail, but never to
    // a 0ms slice — the guard after two hangs still gets to decide, and its
    // decision still reaches the model.
    assert.equal(ran(dir, 'allow.sh'), true, 'a spent budget must not starve the tail to 0ms');
    assert.equal(
      parsedDecision(result, 'a spent budget must not starve the tail to 0ms').hookSpecificOutput.permissionDecision,
      'allow',
    );
  }), ['a spent budget must not starve the tail to 0ms', 'first member clamp fell outside the expected budget window']);
});

// Chaining BUFFERS member output (a lone hook streams with `stdio: 'inherit'`
// and has no ceiling), so buffer overflow is a hazard chaining introduced. It
// must never become a deny — a chatty hook is not grounds to block a tool call.
test('a member that overflows the output buffer is skipped, not turned into a deny', () => {
  withChain((dir) => {
    const result = runChain(dir, ['flood.sh', 'allow.sh']);
    assert.notEqual(result.status, 2, 'buffer overflow must not deny the tool call');
    assert.match(result.stderr, /run-hook-with-bash: SKIP flood\.sh \(budget=\d+ms elapsed=\d+ms\) — guard did not evaluate this call\./);
    assert.equal(ran(dir, 'allow.sh'), true, 'the chain must continue past an overflowing member');
    assert.equal(JSON.parse(result.stdout).hookSpecificOutput.permissionDecision, 'allow');
  });
});

// -------------------------------------------------- EPIPE-with-status is not a launcher failure
//
// spawnSync surfaces EPIPE on the parent's stdin WRITE when the child exits
// before draining it (a guard that returns on its first line, or the write
// racing the child's exit under load — 2d687f9c, main red 2026-09-12). The
// child still ran to completion, so its own status/stdout/stderr are the real
// verdict. A payload well past the 64 KiB pipe buffer makes the write land
// after the fixture has already closed its stdin and exited, reproducing the
// race deterministically instead of relying on scheduler timing.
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

// CONTROL: only EPIPE with a NUMERIC status (proof the child actually exited)
// may fall through. Every other spawn error, and EPIPE with a null status (the
// child never exited — e.g. it was itself killed), stays fail-closed. Exercised
// as a unit test on the extracted predicate rather than end-to-end: system bash
// always resolves on this box, so there is no way to force a genuine non-EPIPE
// `result.error` out of the real launcher without corrupting the system's own
// /bin/bash — the boundary the predicate encodes is the actual thing at risk.
test('isRecoverableEpipe only accepts EPIPE paired with a numeric status or a terminating signal', () => {
  assert.equal(isRecoverableEpipe({ error: { code: 'EPIPE' }, status: null }), false);
  assert.equal(isRecoverableEpipe({ error: { code: 'EPIPE' }, status: null, signal: null }), false);
  assert.equal(isRecoverableEpipe({ error: { code: 'ENOENT' }, status: 0 }), false);
  assert.equal(isRecoverableEpipe({ error: { code: 'ENOENT' }, status: null, signal: 'SIGKILL' }), false);
  assert.equal(isRecoverableEpipe({ error: { code: 'EPIPE' }, status: 2 }), true);
  assert.equal(isRecoverableEpipe({ error: { code: 'EPIPE' }, status: null, signal: 'SIGKILL' }), true);
});

// -------------------------------------------------- must-run vs skippable
//
// A shared chain budget can starve a LATE member down to the floor. Before
// this, every starved member was skipped-and-continued, including the deny-
// capable security guards — an advisory shape wrong for a security fence.
// Neither test below races a trivial follow-up member's spawn window the way
// the two retryFlaky tests above do (no member has to spawn+finish inside a
// tight post-kill window): the must-run test denies before `allow.sh` would
// ever need to run, and the skippable test chains only the starved member
// itself. So neither needs retryFlaky.

// This list is pinned EXACTLY on purpose: promoting a guard to must-run changes
// what a starved chain does to a real tool call, so it is a deliberate edit
// here, never an incidental one. Keep it in sync with MUST_RUN_CHAIN_MEMBERS in
// run-hook-with-bash.js.
//
// block-write-into-main-checkout.sh is the destination-write fence; its entry
// may precede the hook being wired. The set is
// BASENAME-keyed and is consulted only when a member with that basename has
// been starved of budget, so naming a file that does not exist yet is inert:
// nothing looks the entry up until that hook is actually wired into a chain.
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
      'block-edit-on-main.sh',
      'block-git-stash.sh',
      'block-himmel-config-writes.sh',
      'block-jira-compound-write.sh',
      'block-read-secrets.sh',
      'block-rogue-claude-schedule.sh',
      'block-subagent-release-operator.sh',
      'block-tail-pipe-on-gates.sh',
      'block-unexpanded-file-path.sh',
      'block-write-into-main-checkout.sh',
      'check-cr-marker-on-pr-create.sh',
      'guard-decision-number.sh',
      'guard-judge-write-scope.sh',
      'guard-memory-capture.sh',
      'guard-pr-check-literal.sh',
      'guard-readiness-tools.sh',
      'guard-relay-writes.sh',
    ].sort(),
  );
});

// The real fence, behind a first member that spends the whole shared chain budget: a skipped
// fence is an open fence, so it runs in its own window and the chain denies the subagent's write.
// A jq shim that waits 0.9 s makes the fence slower than the 500 ms floor a starved advisory
// member gets, and faster than its own 2000 ms window (as the starved tail above).
test('a starved subagent release-operator fence still runs and denies', () => {
  const dir = makeTmpDir('hook-bash-starve-fence-');
  try {
    writeFileSync(join(dir, 'hog.sh'), '#!/usr/bin/env bash\nsleep 3\n');
    chmodSync(join(dir, 'hog.sh'), 0o755);
    const realJq = (process.env.PATH || '').split(':').map((d) => join(d, 'jq')).find((p) => existsSync(p));
    assert.ok(realJq, 'the row needs jq on PATH');
    writeFileSync(join(dir, 'jq'), `#!/usr/bin/env bash\nsleep 0.9\nexec ${JSON.stringify(realJq)} "$@"\n`);
    chmodSync(join(dir, 'jq'), 0o755);
    const payload = JSON.stringify({
      tool_name: 'Bash', agent_id: 'a1',
      tool_input: { command: 'node scripts/jira/dist/index.js release operator spec-review R1 --keys K-2' },
    });
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'hog.sh'), join(HERE, 'block-subagent-release-operator.sh')],
      {
        encoding: 'utf8',
        input: payload,
        env: {
          ...process.env, PATH: `${dir}:${process.env.PATH}`, RUN_HOOK_CHAIN_BUDGET_MS: '600', RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000',
        },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stdout + result.stderr, /block-subagent-release-operator: a subagent may not run/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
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
    // The load-bearing half: a starved must-run guard ends the chain, it does
    // not let a later member decide in its place.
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

// A must-run member starved by the SHARED chain budget (an
// upstream non-must-run member ate it) must get its own dedicated evaluation
// window rather than being denied unevaluated at whatever floor was left. The
// guard here needs 900ms to decide — more than the MIN_MEMBER_TIMEOUT_MS
// floor (500ms) the old clamp would have left it, less than its own full
// per-member timeout (2000ms). hog.sh's bound is deliberately tighter than
// its own sleep, so it ALWAYS overruns and eats the whole 600ms chain budget,
// making the tail's shared-budget remainder land on the floor deterministically
// (Math.max's floor, not a race) — this fixture never depends on the retry
// wrapper the two timing-sensitive tests above need.
test('a must-run member starved by the shared chain budget gets its own window and still decides', () => {
  const dir = makeTmpDir('hook-bash-starve-');
  try {
    writeFileSync(join(dir, 'hog.sh'), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-hog.sh"\nsleep 3\n`);
    chmodSync(join(dir, 'hog.sh'), 0o755);
    // Named like the real must-run tail from the ticket's own incident.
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

// The denial message for a genuinely starved-and-still-timed-out
// must-run member must NAME the upstream member that ate the shared budget,
// not merely the starved tail — the ticket's DONE WHEN instrumentation ask.
// hog.sh's bound is clamped to the MIN_MEMBER_TIMEOUT_MS floor (500ms,
// deterministic regardless of jitter — see the comment on the test above),
// which always leaves the tail's shared remainder starved below its own
// 900ms window. The tail's body (1.3s) is longer even than that full 900ms
// window, so it denies on a REAL timeout of its OWN window, not the shared
// clamp — proving the consumer note reports upstream starvation that
// happened regardless of the ultimate cause of this member's own denial.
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
    // hog.sh's OWN skip line always names hog.sh (that is not the point being
    // tested) — the DENY line ITSELF, for the starved tail, must also name
    // hog.sh as the budget consumer, not just report the tail's own elapsed.
    const denyLine = result.stderr.split('\n').find((l) => l.includes('DENY block-chokepoint-env-prefix.sh'));
    assert.ok(denyLine, `expected a DENY line for the tail:\n${result.stderr}`);
    assert.match(denyLine, /hog\.sh/, 'the DENY line must name the member that ate the shared budget');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// A must-run member's own window must ALSO be capped
// by an entry-safe deadline — left uncapped, several must-run members (or one
// that hangs, here) can collectively outrun the settings.json entry `timeout`
// (60s on every real chain that carries a must-run member). Claude Code then
// kills the whole hook, and a killed PreToolUse hook fails OPEN — every guard
// that had not run yet is silently skipped, where the runner itself would
// have denied. Scaled ÷10 like the judge's own fixtures.sh. An outer
// `timeout`-shaped kill on the LAUNCHER process itself (spawnSync's own
// `timeout`/`killSignal`) stands in for that entry timeout: at base this
// test's chain outruns it and gets killed with no decision emitted; the fix
// must make the runner deny well inside it instead.
test('a chain whose advisory members hang and eat the budget, then a hung must-run member, DENIES strictly before the entry timeout (F1)', () => {
  const dir = makeTmpDir('hook-bash-entry-deadline-');
  try {
    const hangs = ['hog1.sh', 'hog2.sh', 'hog3.sh', 'hog4.sh'];
    for (const name of hangs) {
      writeFileSync(join(dir, name), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\nsleep 100\n`);
      chmodSync(join(dir, name), 0o755);
    }
    // Named like a real must-run guard so MUST_RUN_CHAIN_MEMBERS fires.
    writeFileSync(join(dir, 'block-read-secrets.sh'), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-tail.sh"\nsleep 100\n`);
    chmodSync(join(dir, 'block-read-secrets.sh'), 0o755);

    const HARNESS_MS = 6500;
    const t0 = Date.now();
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', ...hangs.map((n) => join(dir, n)), join(dir, 'block-read-secrets.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        timeout: HARNESS_MS,
        killSignal: 'SIGKILL',
        env: {
          ...process.env,
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '3000',
          RUN_HOOK_CHAIN_BUDGET_MS: '3000',
          RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '6500',
          RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '1000',
        },
      },
    );
    const wall = Date.now() - t0;
    assert.notEqual(
      result.signal,
      'SIGKILL',
      `the launcher must decide before the entry timeout, not be killed by it (stderr: ${result.stderr})`,
    );
    assert.equal(result.status, 2, result.stderr);
    assert.ok(wall < HARNESS_MS, `chain took ${wall}ms, must stay under the ${HARNESS_MS}ms entry timeout`);
    assert.match(result.stderr, /DENY block-read-secrets\.sh/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// The same regression without any single member ever
// hanging — several must-run members that each decide SLOWLY but always
// within their own full window can still, uncapped, collectively outrun the
// entry timeout. The fix must cap every window so the chain denies (here, via
// the new pre-spawn deadline-exhausted path once no safe window is left)
// strictly before the entry timeout, even though nothing ever times out on
// its own merits.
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

    const HARNESS_MS = 6000;
    const t0 = Date.now();
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', ...names.map((n) => join(dir, n))],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        timeout: HARNESS_MS,
        killSignal: 'SIGKILL',
        env: {
          ...process.env,
          RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '1500',
          RUN_HOOK_CHAIN_BUDGET_MS: '1000',
          RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '6000',
          RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '500',
        },
      },
    );
    const wall = Date.now() - t0;
    assert.notEqual(
      result.signal,
      'SIGKILL',
      `the launcher must decide before the entry timeout, not be killed by it (stderr: ${result.stderr})`,
    );
    assert.equal(result.status, 2, result.stderr);
    assert.ok(wall < HARNESS_MS, `chain took ${wall}ms, must stay under the ${HARNESS_MS}ms entry timeout`);
    const ranCount = names.filter((n) => existsSync(join(dir, `ran-${n}`))).length;
    assert.ok(ranCount < names.length, 'the chain must deny before every member gets a chance to run');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// The denial's "budget consumer" note must name the
// member that actually spent the SHARED chain budget, not merely whichever
// prior member has the largest raw elapsed time. block-destructive-commands.sh
// here runs LONGER (1.2s) than hog.sh's own budget spend (1.0s) but does so
// inside its OWN entry-safe window, after the shared budget was already gone —
// the old max-elapsed heuristic would wrongly blame it instead of hog.sh.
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

// mustRunWindow used to be
// `Math.min(memberTimeoutMs(), entryDeadline - Date.now())` with no floor, so
// a RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS override below MIN_MEMBER_TIMEOUT_MS
// (500ms) always landed under the floor regardless of how much of the real
// entry deadline was left — every must-run member was denied pre-spawn as
// "entry deadline exhausted", even a chain that would decide in a few ms. The
// fixture here decides instantly; the fix must let it actually run.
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

// An advisory member's bound used
// to be floored at MIN_MEMBER_TIMEOUT_MS (500ms) against the SHARED chain
// budget only, never capped by the entry-safe deadline — several advisory
// members after a slow must-run member could each add a floored 500ms slice
// past the point where the real settings.json entry timeout fires, and a
// killed entry fails the whole chain OPEN. Six advisory members that each
// hang past their bound, with an entry deadline tight enough that only ~2 of
// them fit inside it: at base, every one still gets the full 500ms floor
// (~3s total), outrunning the outer harness stand-in for the real entry
// timeout; the fix must shrink each member's bound as the entry deadline is
// approached so the chain decides (with SKIPs) well inside it instead.
test('advisory members are bounded by the entry deadline, not just the shared chain budget (N2)', () => {
  const dir = makeTmpDir('hook-bash-advisory-entry-deadline-');
  try {
    const names = ['hang1.sh', 'hang2.sh', 'hang3.sh', 'hang4.sh', 'hang5.sh', 'hang6.sh'];
    for (const name of names) {
      writeFileSync(join(dir, name), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\nsleep 100\n`);
      chmodSync(join(dir, name), 0o755);
    }

    const logFile = join(dir, 'skips.jsonl');
    const HARNESS_MS = 2200;
    const t0 = Date.now();
    const result = spawnSync(process.execPath, [LAUNCHER, '--chain', ...names.map((n) => join(dir, n))], {
      encoding: 'utf8',
      input: PAYLOAD,
      timeout: HARNESS_MS,
      killSignal: 'SIGKILL',
      env: {
        ...process.env,
        RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '2000',
        RUN_HOOK_CHAIN_BUDGET_MS: '50',
        RUN_HOOK_CHAIN_ENTRY_TIMEOUT_MS: '1000',
        RUN_HOOK_CHAIN_ENTRY_SAFETY_MARGIN_MS: '200',
        RUN_HOOK_CHAIN_SKIP_LOG: logFile,
      },
    });
    const wall = Date.now() - t0;
    assert.notEqual(
      result.signal,
      'SIGKILL',
      `advisory members must decide (with SKIPs) before the entry timeout, not be killed by it (stderr: ${result.stderr})`,
    );
    assert.ok(wall < HARNESS_MS, `chain took ${wall}ms, must stay under the ${HARNESS_MS}ms harness stand-in for the entry timeout`);
    // The real entry deadline is entryTimeoutMs - entrySafetyMarginMs = 1000 - 200 = 800ms from
    // chain start; HARNESS_MS is only a generous outer kill-switch, not a tight check that the
    // chain actually decided near that deadline rather than lingering toward the kill-switch
    // itself.
    assert.ok(wall < 1500, `chain took ${wall}ms, must decide near the real ~800ms entry deadline, not merely avoid the ${HARNESS_MS}ms kill-switch`);
    // typeof-number alone lets an early
    // error (e.g. a crash) satisfy this test. All six members here are
    // advisory (none in MUST_RUN_CHAIN_MEMBERS) and each hangs well past its
    // bound, so every one is spawned and skipped (advisory members are never
    // denied without spawning — that pre-spawn check only applies to
    // must-run members) — the chain's carried status must land on the
    // all-skipped value 1, never 0 (no emitter ran) or 2 (a deny).
    assert.equal(result.status, 1, `the chain must land on the all-skipped result, not crash or deny (stderr: ${result.stderr})`);
    const rows = readFileSync(logFile, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
    assert.equal(rows.length, names.length, `expected one skip entry per advisory member (stderr: ${result.stderr})`);
    for (const row of rows) {
      assert.equal(row.action, 'skip');
      assert.equal(row.reason, 'ETIMEDOUT');
    }
    assert.deepEqual(
      rows.map((row) => row.member).sort(),
      names.slice().sort(),
      'every advisory member must be accounted for in the skip log',
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// A starved guard-pr-check-literal.sh must deny, never let the
// bare scripts/cr literal fall through to the allow rule unchecked.
test('a starved guard-pr-check-literal.sh DENIES the chain instead of being skipped', () => {
  withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'guard-pr-check-literal.sh'), join(dir, 'allow.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl') },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY guard-pr-check-literal\.sh \(budget=500ms/);
    assert.equal(ran(dir, 'allow.sh'), false, 'a starved literal guard must deny, not skip past it');
  });
});

// guard-relay-writes.sh (Guard D) is deny-capable
// and fails closed by its own header, but was missing from
// MUST_RUN_CHAIN_MEMBERS — a starved run let its DENY be skipped instead of
// failing the chain closed.
test('a starved guard-relay-writes.sh DENIES the chain instead of being skipped', () => {
  withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'guard-relay-writes.sh'), join(dir, 'allow.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl') },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY guard-relay-writes\.sh \(budget=500ms/);
    assert.equal(ran(dir, 'allow.sh'), false, 'a starved relay-write guard must deny, not skip past it');
  });
});

// block-edit-on-main.sh self-describes as a "security hook"
// that "fails CLOSED" (worktree-isolation fence), but was missing from
// MUST_RUN_CHAIN_MEMBERS.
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

// guard-memory-capture.sh denies (exit 2) a malformed auto-memory
// write, but was missing from MUST_RUN_CHAIN_MEMBERS.
test('a starved guard-memory-capture.sh DENIES the chain instead of being skipped', () => {
  withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'guard-memory-capture.sh'), join(dir, 'allow.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl') },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY guard-memory-capture\.sh \(budget=500ms/);
    assert.equal(ran(dir, 'allow.sh'), false, 'a starved memory-capture guard must deny, not skip past it');
  });
});

// block-bare-qmd-query.sh denies (exit 2) a bare qmd search verb;
// a starved run must deny too, or the orphaning call goes through.
test('a starved block-bare-qmd-query.sh DENIES the chain instead of being skipped', () => {
  withChain((dir) => {
    const result = spawnSync(
      process.execPath,
      [LAUNCHER, '--chain', join(dir, 'block-bare-qmd-query.sh'), join(dir, 'allow.sh')],
      {
        encoding: 'utf8',
        input: PAYLOAD,
        env: { ...process.env, RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500', RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl') },
      },
    );
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY block-bare-qmd-query\.sh \(budget=500ms/);
    assert.equal(ran(dir, 'allow.sh'), false, 'a starved bare-qmd-query guard must deny, not skip past it');
  });
});

const UNEXPANDED_GUARD = join(HERE, 'block-unexpanded-file-path.sh');
function unexpandedHangingJqRun(extraEnv = {}) {
  let out;
  withChain((dir) => {
    writeFileSync(join(dir, 'jq'), '#!/bin/sh\nexec sleep 3\n');
    chmodSync(join(dir, 'jq'), 0o755);
    const env = {
      ...process.env,
      PATH: `${dir}:${process.env.PATH}`,
      RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS: '500',
      RUN_HOOK_CHAIN_SKIP_LOG: join(dir, 'skips.jsonl'),
      ...extraEnv,
    };
    if (!('UNEXPANDED_FILE_PATH_OK' in extraEnv)) delete env.UNEXPANDED_FILE_PATH_OK;
    const result = spawnSync(process.execPath, [LAUNCHER, '--chain', UNEXPANDED_GUARD, join(dir, 'allow.sh')], {
      encoding: 'utf8',
      input: JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'Write', tool_input: { file_path: '/tmp/x', content: 'x' } }),
      env,
    });
    out = { result, laterRan: ran(dir, 'allow.sh') };
  });
  return out;
}

test('a block-unexpanded-file-path.sh whose jq hangs DENIES the chain instead of being skipped', () => {
  const run = unexpandedHangingJqRun();
  assert.equal(run.result.status, 2, run.result.stderr);
  assert.match(run.result.stderr, /DENY block-unexpanded-file-path\.sh \(budget=500ms/);
  assert.equal(run.laterRan, false, 'a hung long-path guard must deny, not skip past it');
});

test('UNEXPANDED_FILE_PATH_OK=1 in the launcher env reaches the long-path guard as a chain member', () => {
  const run = unexpandedHangingJqRun({ UNEXPANDED_FILE_PATH_OK: '1' });
  assert.equal(run.result.status, 0, run.result.stderr);
  assert.doesNotMatch(run.result.stderr, /block-unexpanded-file-path/);
  assert.equal(run.laterRan, true, 'the switched-off guard lets the chain reach the next member');
});

// A must-run member that crashes (exits with anything other
// than 0 or 2) must deny the chain the same as one that times out, not fall
// to the generic non-blocking error path.
test('a must-run member that crashes DENIES the chain instead of falling open', () => {
  withChain((dir) => {
    const result = runChain(dir, ['block-jira-compound-write.sh', 'allow.sh']);
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /DENY block-jira-compound-write\.sh \(rc=1\)/);
    assert.equal(ran(dir, 'allow.sh'), false, 'a crashed must-run guard must deny, not fall open');
  });
});

// Same, for a must-run member killed by a signal (null status).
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
    // Not a deny — hang.sh is not in MUST_RUN_CHAIN_MEMBERS.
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

// A starved guard's own command text can BE
// a secret read (block-read-secrets.sh is itself must-run-able), so the JSONL
// row must never carry it verbatim.
test('a secret-shaped token in the starved command is redacted in the JSONL row', () => {
  withChain((dir) => {
    const logFile = join(dir, 'skips.jsonl');
    const input = JSON.stringify({
      hook_event_name: 'PreToolUse',
      tool_name: 'Bash',
      // Low-entropy filler (not a real credential shape) so this fixture
      // does not itself trip the gitleaks generic-api-key scan.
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

// The starved command is redacted before it is cut to its short form. A huge
// identifier-like run in it must not stall the launcher: the same secret
// patterns backtrack badly on one, and this runs for a refused call too.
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

// A token the redaction window cuts is too short for any pattern once cut, and redacting the long
// arguments before it shortens the text enough to bring the fragment inside the short form.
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

// The credential in an "Authorization:
// Bearer <token>" header sits in a SEPARATE word after the scheme, which the
// name=value redaction alone does not reach.
test('a Bearer-scheme credential is redacted even when short', () => {
  withChain((dir) => {
    const logFile = join(dir, 'skips.jsonl');
    const input = JSON.stringify({
      hook_event_name: 'PreToolUse',
      tool_name: 'Bash',
      // Not a literal `curl -H "Authorization: Bearer ..."` shape (avoids
      // gitleaks' dedicated curl-auth-header rule on this fixture) — the
      // header text alone is enough to exercise the redaction pass.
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
    // The credential is gone either way — whether "Bearer" itself survives
    // depends on redaction pass ORDER (NAMED_SECRET_ASSIGNMENT's own "Authorization:"
    // match can also consume the now-adjacent "Bearer" word on a second pass),
    // which is an implementation detail this test does not pin.
    assert.doesNotMatch(rows[0].toolCall, /shorttoken123/, 'the credential word after the scheme must not reach the durable log');
    assert.match(rows[0].toolCall, /<redacted>/);
  });
});

// curl's `-u user:pass` shorthand and URL
// userinfo (`https://user:pass@host`) carry a credential outside every other
// pattern's shape.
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

// The merge allowlist cannot carry a top-level `decision`, so if this did not
// short-circuit, a later member's `allow` would win and a refusal would have
// silently become an approval.
test('the legacy top-level decision:block short-circuits like a permissionDecision deny', () => {
  withChain((dir) => {
    const result = runChain(dir, ['deny-legacy.sh', 'allow.sh']);
    assert.equal(result.status, 2);
    assert.equal(ran(dir, 'allow.sh'), false, 'a legacy block must end the chain');
    // Passed through verbatim, so Claude Code sees the block it was given.
    assert.equal(JSON.parse(result.stdout).decision, 'block');
  });
});

test('the first deny short-circuits: a later member never runs', () => {
  withChain((dir) => {
    const result = runChain(dir, ['allow.sh', 'deny-exit2.sh', 'plain-stdout.sh']);
    assert.equal(result.status, 2);
    assert.equal(ran(dir, 'deny-exit2.sh'), true);
    assert.equal(ran(dir, 'plain-stdout.sh'), false, 'chain must not run past the first deny');
    // Verbatim, and only the denier's: no earlier member's held output.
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

test('a non-blocking member error carries its rc only when nothing decided', () => {
  withChain((dir) => {
    const failed = runChain(dir, ['exit1.sh', 'plain-stdout.sh']);
    assert.equal(failed.status, 1);
    assert.equal(ran(dir, 'plain-stdout.sh'), true, 'a non-blocking error must not stop the chain');
    assert.match(failed.stderr, /broke/);
  });
  withChain((dir) => {
    // A real decision outranks the error rc — exit 2/0 are the only outcomes
    // Claude Code acts on, and a JSON decision must reach it.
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

// ------------------------------------------------------ lifecycle mode
//
// The advisory contract: SessionStart hooks have no permission gate, so every
// member's stdout is CONCATENATED to ours, a member's failure never stops the
// chain and never changes our exit, and we always exit 0 once the whole-chain
// validation the PreToolUse path already performs has passed.

test('lifecycle concatenates every member body in chain order', () => {
  withChain((dir) => {
    const result = runLifecycle(dir, ['adv1.sh', 'adv2.sh', 'adv3.sh']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, 'ADV-ONE\nADV-TWO\nADV-THREE\n');
  });
});

// A member that never reads stdin (every advisory body here is a
// bare `printf`) can exit before OUR write of the shared `input` payload
// finishes landing in its pipe. That write then gets EPIPE even though the
// member ran to completion and its stdout was fully captured — the same
// recoverable case `isRecoverableEpipe` exists to absorb in the non-lifecycle
// loop below (:589). The lifecycle loop's `if (result.error)` at :511 has no
// such guard, so a recoverable EPIPE is treated as a launch failure and the
// member's stdout is dropped via `continue`. A payload past the OS pipe
// buffer (64 KiB on Linux) makes the child-exits-before-write-finishes race
// deterministic instead of load-dependent, reproducing CI's flaky drop
// on demand.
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
    // exit 2 is the PreToolUse deny convention; here there is nothing to deny.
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

// Documented limitation: lifecycle mode does NOT merge JSON. A member emitting a
// decision envelope is concatenated as text like any other body — no member does
// today, and a SessionStart hook has no permission gate to address one to.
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

// ------------------------------------------------- settings wiring shape

const SETTINGS = join(HERE, '..', '..', '.claude', 'settings.json');
// The wired command is now `if [ -f run-node.sh ]; then sh …
// run-hook-with-bash.js" --chain <members>; else node …
// run-hook-with-bash.js" --chain <members>; fi` — the SAME member list
// verbatim on both branches. Stop the capture at the first `;` (a chain
// member's quoted path never contains one) so it reads only the first
// branch's list, not both concatenated.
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

// Both chained events.
const CHAINED_EVENTS = ['PreToolUse', 'SessionStart'];

test('every chained hook member exists and appears at most once in its chain', () => {
  for (const event of CHAINED_EVENTS) {
    for (const group of groupsOf(event)) {
      for (const hook of group.hooks || []) {
        const members = chainMembersOf(hook.command);
        if (!members) continue;
        const where = `${event} ${group.matcher || ''}`.trim();
        assert.ok(members.length >= 2, `a chain of one is pointless: ${where}`);
        assert.deepEqual([...new Set(members)], members, `duplicate member in ${where}`);
        for (const member of members) {
          assert.ok(existsSync(join(HERE, member)), `${member} (chained on ${where}) does not exist`);
        }
      }
    }
  }
});

// The launcher's own budget only bounds a chain if the ENTRY outlives it: a
// `timeout` below budget + members x floor lets Claude Code SIGKILL the launcher
// while it still believes it has time, before it reports the members it skipped.
// The SessionStart chain once shipped at 30 s against a 50 s budget by
// inheriting the largest of the four per-hook timeouts it replaced; this asserts
// the worst case the clamp comment already documents, so the next chain cannot
// drift the same way.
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

// --lifecycle is what makes an advisory chain's stdout reach the model at all:
// without it the PreToolUse rules divert every non-JSON body to stderr. On a
// PreToolUse chain the inverse holds — it would drop the deny short-circuit.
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

// auto-arm-on-cap is the ONE side-effecting PreToolUse hook: it must fire for
// every tool AND regardless of an earlier deny, so it keeps its own `*` entry.
// Chaining it would let an earlier guardrail's deny silently disarm it.
test('auto-arm-on-cap.sh is never chained', () => {
  for (const group of preToolUseGroups()) {
    for (const hook of group.hooks || []) {
      const members = chainMembersOf(hook.command);
      assert.ok(!members || !members.includes('auto-arm-on-cap.sh'), 'auto-arm-on-cap.sh must stay on its own entry');
    }
  }
});

// The whole point of the dispatcher is ONE launch per tool event. That only
// holds while the chain-carrying matchers stay pairwise disjoint — two matching
// blocks is two launches again, and the drift would be invisible in a diff.
// Mirrors the OVERLAP probe in scripts/codex/test-codex-hook-parity.sh.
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

// ---------------------------------------------------- integrity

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

// A pin drift on the auto-arm-on-cap watchdog skips it with a
// once-per-session notice instead of denying; every other failure still denies.
// Fixture: a temp project with a stub watchdog at its real path (identity is by
// path; the real watchdog's side effects must not run here), a lib it sources,
// and two other members, all pinned by a legacy record hashed once at creation.
const hookIntegrity = require('./hook-integrity.js');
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
      'a proof bullet': appendCmd(fx, { text: "'PROOF HIMMEL-1 o1 PASS 2026-11-27 x'" }),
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
      assert.ok(res.stderr.includes('bypass queue'), res.stderr);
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

const CLOSURE_OK = ['guard-worker-context-handoff.sh', 'auto-arm-on-cap.sh'];
const lockers = (members, root) =>
  members.filter((m) => !CLOSURE_OK.some((n) => m.endsWith(`/${n}`)) && closureSize(m, root) > 0);

test('report pass: R13 — only the context guard and the watchdog source anything on the report tools', async () => {
  const fs = require('node:fs');
  const bench = await import('./bench-hook-stack.mjs');
  const root = join(HERE, '..', '..');
  const wirings = ['.claude/settings.json', ...fs.readdirSync(join(root, 'marketplace', 'plugins'))
    .map((plugin) => `marketplace/plugins/${plugin}/hooks/hooks.json`)
    .filter((rel) => existsSync(join(root, rel)))];
  const members = [...new Set(wirings.flatMap((rel) => reportMembers(bench, JSON.parse(readFileSync(join(root, rel), 'utf8')), root)))];
  const sizeOf = (name) => {
    const member = members.find((m) => m.endsWith(`/${name}`));
    assert.ok(member, `${name} found among ${members.join(', ')}`);
    return closureSize(member, root);
  };
  assert.ok(sizeOf('guard-worker-context-handoff.sh') > 0);
  assert.ok(sizeOf('auto-arm-on-cap.sh') > 0);
  assert.equal(sizeOf('guard-readiness-tools.sh'), 0);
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

// `..` segments and symlinks are resolved BEFORE the project-local
// and pin decisions. Fixture: a pinned guard under <dir>/scripts/hooks, a
// tampered copy of it, and a sibling directory outside the project.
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
      assert.equal(verifyProjectHookIntegrity(alias, 's1').ok, true); // untouched: verifies like the plain path
      writeFileSync(fx.scriptPath, 'echo tampered\n');
      const result = verifyProjectHookIntegrity(alias, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
      assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, false); // control: the plain path still denies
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
      assert.equal(result.ok, false); // the pin of the spelled path must still bind, not only the target's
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
    fx.fs.symlinkSync(join(hooks, 'mid.sh'), fx.scriptPath); // guard.sh -> mid.sh -> other.sh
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
    // <dir>/hop -> <outside>/deep, so <dir>/hop/../scripts/hooks/guard.sh executes
    // <outside>/scripts/hooks/guard.sh, though a lexical collapse reads <dir>/scripts/hooks/guard.sh.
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

// The claimed identities come from a kernel-order walk, so every
// directory link a path passes through is checked under its own pin.
test('a pinned hooks directory replaced by a link is still checked when reached through an alias', () => {
  const fx = dotdotFixture();
  try {
    const hooks = join(fx.dir, 'scripts', 'hooks');
    fx.fs.symlinkSync(hooks, join(fx.dir, 'alias-hooks'));
    withEnv(fx.env, () => {
      assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, true); // control: the wired spelling verifies
      assert.equal(verifyProjectHookIntegrity(join(fx.dir, 'alias-hooks', 'guard.sh'), 's1').ok, true);
      // scripts/hooks itself becomes a link to an unpinned in-project directory.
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
    // x1 -> x2 -> a1/../a6 queue two frames; each a<k> -> n<k> doubles the live aliases to 63.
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
      assert.equal(verifyProjectHookIntegrity(join(at, 'f.sh'), 's1').ok, true); // control: the plain spelling
      assert.equal(verifyProjectHookIntegrity(join(fx.dir, 'x1', 'f.sh'), 's1').ok, false);
    });
  } finally {
    fx.cleanup();
  }
});

test('`hop/..` after a directory link claims the target-side path, not the lexical collapse', () => {
  const fx = dotdotFixture();
  try {
    // <dir>/scripts/hop -> <dir>/other/deep, so scripts/hop/../guard.sh runs other/guard.sh.
    fx.fs.mkdirSync(join(fx.dir, 'other', 'deep'), { recursive: true });
    writeFileSync(join(fx.dir, 'other', 'guard.sh'), 'echo other\n');
    writeFileSync(join(fx.dir, 'scripts', 'guard.sh'), 'echo scripts\n');
    fx.fs.symlinkSync(join(fx.dir, 'other', 'deep'), join(fx.dir, 'scripts', 'hop'));
    const pin = (rel) => gitBlobSha1(readFileSync(join(fx.dir, ...rel.split('/'))));
    const writePins = (pins) => writeFileSync(join(fx.integrityDir, 's1.json'), JSON.stringify({ session_id: 's1', pins }));
    const viaHop = `${fx.dir}/scripts/hop/../guard.sh`;
    withEnv(fx.env, () => {
      // The lexical spelling is claimed too (an over-claim only ever denies), so a
      // differing pin on scripts/guard.sh is a safe-direction deny.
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

// A link target that is not valid UTF-8 cannot be walked faithfully (readlink and
// realpath decode it lossily), so it fails closed rather than dropping the pin.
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
    // scripts/hooks/sub -> x/y, so scripts/hooks/sub/../guard.sh runs x/guard.sh.
    fx.fs.mkdirSync(join(fx.dir, 'x', 'y'), { recursive: true });
    writeFileSync(join(fx.dir, 'x', 'guard.sh'), 'echo tampered\n');
    fx.fs.symlinkSync(join(fx.dir, 'x', 'y'), join(hooks, 'sub'));
    // scripts/hooks -> ../u, so scripts/hooks/../hooks/guard.sh runs hooks/guard.sh.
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

// The earlier non-UTF-8 round-trip check denied ANY path that
// crossed a non-UTF-8 symlink target, even one strictly ABOVE the project —
// where no alias it could produce ever claims an in-project pin key (the
// `keys` loop below only accepts a candidate rooted at resolvedProject or
// spelledProject). That fenced off a real filesystem shape: an ancestor
// mounted or reached through a non-UTF-8-named link, e.g. a bind mount or a
// locale-mismatched home directory. Fixture: <base>/anc -> a raw non-UTF-8
// byte sequence (never decoded by us — only the KERNEL follows it, via the
// clean lexical spelling `anc`), and the real project lives below that.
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
  const anc = join(base, 'anc'); // clean name; its TARGET (rawName) carries the non-UTF-8 byte
  fs.symlinkSync(rawName, anc);
  const projectDir = join(anc, 'proj'); // spelled via the clean link name, not the dirty target
  const scriptPath = join(projectDir, 'scripts', 'hooks', 'guard.sh');
  const env = { CLAUDE_PROJECT_DIR: projectDir, HIMMEL_HOOK_INTEGRITY_DIR: integrityDir, HIMMEL_HOOK_INTEGRITY_BYPASS_OK: undefined };
  const cleanup = () => { for (const d of [base, integrityDir]) rmSync(d, { recursive: true, force: true }); };
  return { fs, base, leaf, scriptRel, scriptPath, env, cleanup };
}

test('a non-UTF-8 symlink ABOVE the project still verifies what is below it', { skip: process.platform === 'win32' }, () => {
  const fx = ancestorNonUtf8Fixture();
  try {
    withEnv(fx.env, () => {
      // (a) untampered, reached through the ancestor link: ALLOW, not the old unwalkable DENY.
      assert.equal(verifyProjectHookIntegrity(fx.scriptPath, 's1').ok, true);
      // (b) tampered through that same ancestor: still DENY — the fix must not open anything.
      writeFileSync(fx.leaf, 'echo tampered\n');
      const result = verifyProjectHookIntegrity(fx.scriptPath, 's1');
      assert.equal(result.ok, false);
      assert.equal(result.relPath, fx.scriptRel);
    });
  } finally {
    fx.cleanup();
  }
});

// (c) a non-UTF-8 link AT or BELOW the project must still fail closed — the
// #1096 C1 rows above ("a hooks directory swapped for a ... non-UTF-8 link
// target fails closed", "a pinned leaf swapped for a link with a non-UTF-8
// target fails closed") already cover this and must stay green.

// (d) the same C1 invariant, but the at/below-project non-UTF-8 link is
// NESTED beneath an already-accepted above-project non-UTF-8 link on the
// same walk. Once the first (ancestor) hop is accepted, `resolved` carries
// that link's own unresolved spelling rather than a path lexically rooted
// at resolvedProject — a naive string-prefix containment check on the
// SECOND link would then misclassify it as "above" too and skip the
// fail-closed path, however deep it actually sits. Regression coverage for
// that specific drift.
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
  const anc = join(base, 'anc'); // first hop: above-project, accepted
  fs.symlinkSync(rawAnc, anc);
  const projectDir = join(anc, 'proj');
  fs.symlinkSync(rawHooks, join(projectDir, 'scripts', 'hooks')); // second hop: at/below-project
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

// (e) containment must be decided by the link's own LOCATION, not by
// following it to its target. A non-UTF-8 link that SITS inside the
// project, but whose (unreadable, untrusted) target points OUTSIDE it, must
// still fail closed even when a LATER hop happens to lead back inside —
// resolving the link's TARGET instead of its own location would read the
// first hop as "above the project" (since the target sits outside) and let
// the walk continue, silently skipping the fail-closed check the location
// alone should have triggered. The outer link's own PARENT directory never
// moves, so this needs no fast-path escape at scriptPath's own final
// resolution: the walk's final destination legitimately sits inside the
// project (via a second, valid, absolute symlink back in), only the
// INTERMEDIATE hop is the ambiguous one.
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
  // outReal/guard.sh -> absolute, valid-UTF-8, back INSIDE the project.
  fs.symlinkSync(leaf, Buffer.concat([outReal, Buffer.from('/guard.sh')]));
  // scripts/hooks -> ../../out<0xff> (relative, non-UTF-8). The link's own
  // LOCATION is inside the project; only its TARGET is outside.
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

// (f) round-3 panel finding [codex-1]: the containment test above compared
// realNext only against resolvedProject. A non-UTF-8 link located exactly AT
// the project root — CLAUDE_PROJECT_DIR itself spells a symlink — never
// equals its own resolved TARGET (that is what a symlink is), so a
// resolvedProject-only test always misread it as "above" and let the walk
// continue on the link's lexical spelling. That spelling IS spelledProject,
// so the outer `keys` loop (which checks both roots) still admitted the
// walked identity as in-project — the exact fail-closed ambiguity this
// branch exists to deny. Regression coverage for checking spelledProject too.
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
  const projectDir = join(base, 'proj'); // clean name; the link IS the project root, not an ancestor above it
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

// The bypass is worktree-only and audited. The old "always
// allows" contract is gone — a bypass with no linked worktree around it is no
// bypass at all, and every use that DOES override a deny leaves one audit line.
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

// A primary checkout plus one linked worktree, both holding a TAMPERED guard
// whose session pin is the original. The record has git_dir (the recorded repo
// the bypass validates against) but not the v2 anchor fields, so a mismatch
// always denies rather than re-pinning.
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
    // A directory where the audit file belongs: appending to it fails for any uid.
    require('node:fs').mkdirSync(fx.audit);
    withEnv(bypassEnv(fx, fx.worktree), () => {
      const result = withCwd(fx.worktree, () => verifyProjectHookIntegrity(fx.worktreeScript, 's1'));
      assert.equal(result.ok, false);
    });
  } finally {
    rmSync(fx.root, { recursive: true, force: true });
  }
});

// The worktree, the audit sink and "linked" come
// from the SESSION's own project dir and its RECORDED repo — never from `git
// rev-parse` in cwd, which follows a `.git` pointer FILE a worker can rewrite.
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

// MUST_RUN_CHAIN_MEMBERS is a hardcoded basename set
// with nothing cross-checking it against the chains actually wired, so a new
// or renamed deny-capable hook could silently join a chain as advisory. These
// tests enumerate every hook wired into a --chain in .claude/settings.json and
// every marketplace/plugins/*/hooks/hooks.json, and require each one to be
// either in MUST_RUN_CHAIN_MEMBERS or in the explicit ADVISORY_CHAIN_MEMBERS
// allowlist below (each entry carrying its own one-line reason).
const REPO_ROOT = join(HERE, '..', '..');
const SETTINGS_PATH = join(REPO_ROOT, '.claude', 'settings.json');

// --lifecycle chains are out of scope: runChain's lifecycle branch never
// consults MUST_RUN_CHAIN_MEMBERS at all (see run-hook-with-bash.js's
// runChain — "a --lifecycle chain is advisory BY DEFINITION"), so requiring
// its members to be must-run-or-advisory-classified would test a distinction
// the runner itself does not apply to them.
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
  ['block-station-load-test.sh', 'worker-only workflow guard, fails open on its own infra errors: a starved skip lets one load command through, and a must-run deny would fail every worker call on a loaded station'],
]);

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
  const chainPart = command.slice(idx);
  if (chainPart.startsWith('--chain --lifecycle')) return [];
  const members = [];
  for (const m of chainPart.matchAll(/([A-Za-z0-9_.-]+\.sh)(?![A-Za-z0-9_.-])/g)) {
    members.push(m[1]);
  }
  return members;
}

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
        if (classifyCommand(command).kind !== 'owned') {
          problems.push(`${where}: not in the wirer's owned form`);
          continue;
        }
        const declared = [...new Set([...command.matchAll(/--entry-timeout-s=(\S*)/g)].map((m) => m[1]))];
        const missing = declared.length === 0 ? defaultTimeoutProblem(hook.timeout) : null;
        if (missing !== null) problems.push(`${where}: no declared ceiling and ${missing}`);
        for (const value of declared) {
          if (!CEILING_DIGITS.test(value) || Number(value) !== hook.timeout) problems.push(`${where}: declared --entry-timeout-s=${value} differs from its timeout`);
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

test('R5: four Claude Code PreToolUse chains are checked, and each declares 180 s under a 180 s timeout', () => {
  const seen = [];
  scratchSettings((hook) => { seen.push({ declared: hook.command.match(/--entry-timeout-s=(\S*)/)?.[1], timeout: hook.timeout }); });
  assert.equal(seen.length, 4);
  for (const entry of seen) assert.deepEqual(entry, { declared: '180', timeout: 180 });
});

test('R5 (I1 mutation 2): a declared ceiling under the old timeout is refused, naming each entry', () => {
  const settings = scratchSettings((hook, group) => {
    hook.command = hook.command.replaceAll(/--chain (?:--entry-timeout-s=\S* )?"/g, '--chain --entry-timeout-s=180 "');
    hook.timeout = group.matcher === 'Bash' ? 63 : 60;
  });
  const problems = chainCeilingProblems({ settings });
  assert.equal(problems.length, 4, problems.join('\n'));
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

test('R5: a chain with no declared ceiling needs a numeric timeout of at least the launcher default', () => {
  for (const [timeout, reason] of [[30, /timeout 30 is under the 60 s launcher default/], ['60', /timeout "60" is not a finite number/], [undefined, /timeout undefined is not a finite number/], [{ toString: null }, /timeout \{"toString":null\} is not a finite number/]]) {
    const settings = scratchSettings((hook) => {
      hook.command = hook.command.replaceAll('--entry-timeout-s=180 ', '');
      if (timeout === undefined) delete hook.timeout;
      else hook.timeout = timeout;
    });
    const problems = chainCeilingProblems({ settings });
    assert.equal(problems.length, 4, `${shownTimeout(timeout)}: ${problems.join('\n')}`);
    for (const problem of problems) assert.match(problem, reason);
  }
  assert.match(defaultTimeoutProblem(Infinity), /timeout Infinity is not a finite number/);
  assert.match(defaultTimeoutProblem(null), /timeout null is not a finite number/);
  assert.match(defaultTimeoutProblem({ toString: null }), /timeout \{"toString":null\} is not a finite number/);
});

test('R5 control: a chain with no declared ceiling and a numeric 60 s timeout is accepted', () => {
  const settings = scratchSettings((hook) => {
    hook.command = hook.command.replaceAll('--entry-timeout-s=180 ', '');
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
  assert.equal(problems.length, 4, problems.join('\n'));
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

// ---- exact-identity incident rows and the per-chain run log -------------------
//
// A skip-log row used to name a member and a session but no call, so a reader
// could not say WHICH tool call a guard refused or never evaluated. Every row
// now carries the call id, the tool, a per-invocation id and the member's
// occurrence; the run log adds one row per chain invocation, including the
// rule denials the skip log never held.

const CALL_PAYLOAD = (extra = {}) =>
  JSON.stringify({
    hook_event_name: 'PreToolUse',
    tool_name: 'Read',
    tool_use_id: 'toolu_01IDENTITYA',
    session_id: 'sess-identity',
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
    assert.equal(row.session, 'sess-identity');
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

// The deny line is the only message text the log keeps. The whole message is
// redacted before anything else, so a secret that straddles the clip boundary
// cannot survive as an unrecognisable fragment.
const DENY_LINE_CASES = [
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
    // VT and FF count as whitespace to the secret patterns, so dropping them would join the scheme to its token.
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
    // Three long arguments shrink to the marker, which pulls a fragment of the key the redaction window cut
    // into the clip: the fragment is too short for any pattern, so the cut word must not survive.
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

// The deny line is built on the refusal path, after the guard decided: if building it stalled, a hook
// timeout would drop the refusal. A message that is one huge identifier-like run must not stall it.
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

//
// guard-readiness-tools.sh speaks one protocol: exit 0 with NO stdout (allow) or exit 2 (deny). The runner must turn
// everything else into a refusal for that basename, in a chain and as a lone `--optional --fail-closed-when
// HIMMEL_READINESS=1` hook, without touching how any other guard (ordinary or judge) is treated. The fixtures below
// are named by the exact guard basename, as the MUST_RUN_CHAIN_MEMBERS fixtures above are; the two "real guard" rows
// drive the shipped script. A supervisor killed by SIGKILL is a platform gate no child-status row here can close.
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

// A marker the caller did not ask for must never leak in from the suite's own environment.
function readinessEnv(extra = {}) {
  const env = { ...process.env, ...extra };
  if (!('HIMMEL_READINESS' in extra)) delete env.HIMMEL_READINESS;
  return env;
}

function readinessMember(dir, name, body) {
  writeFileSync(join(dir, name), `#!/usr/bin/env bash\n: > "$(dirname "$0")/ran-${name}"\n${body}\n`);
  chmodSync(join(dir, name), 0o755);
}

// The guard (or a control named `name`) first in a chain, the allow.sh fixture behind it: allow.sh runs only when the
// chain moved past the first member.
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

test('readiness residuals: the lone deadline default sits under the host timeout hooks.json registers', () => {
  const { DEFAULT_LONE_GUARD_TIMEOUT_MS } = require('./run-hook-with-bash.js');
  const hooks = JSON.parse(readFileSync(join(HERE, '../../marketplace/plugins/himmel-ops/hooks/hooks.json'), 'utf8'));
  const entry = hooks.hooks.PreToolUse.flatMap((group) => group.hooks).find((hook) => hook.command.includes(READINESS_GUARD));
  assert.ok(entry && entry.timeout > 0, 'hooks.json registers the readiness guard with a timeout');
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

// Ordinary and judge policy is untouched: the strictness is keyed to the guard's own basename, never to the
// marker, the optional flag or must-run status.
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

// The shipped guard through the runner: the fixtures above stand for exactly this protocol.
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
