// Promise: before a shell command every guard refuses, passes and speaks in its chain as it does in an entry of its own, or more strictly
import { after, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { ROOT, OLD_ROOT, OPS, PROJECT, entriesOf, matches, scriptsIn, PRE, LAUNCH, loneCommand, runs, run, freshDir, put, git, payloadOf, seen, jsonOf, refused, oldSide, words, stubTree, say, refusal, windowed } from './bash-guard-chain-testlib.mjs';

const { assertWindowsFit } = await import('./wire-plugin-hook-bash.mjs');

const infraDeny = readFileSync(join(ROOT, 'scripts/hooks/fixtures/infra-destroy/deny.tsv'), 'utf8').split('\n')[0].split('\t')[1];
const PRE_CASES = {
  'guard-readiness-tools': () => ({ no: 'ls', env: { HIMMEL_READINESS: '1' } }),
  'block-docker-privesc': () => ({ no: words('docker', 'run', '--privileged', 'alpine') }),
  'block-infra-destroy': () => ({ no: infraDeny }),
  'block-merged-pr-commit': (dir) => {
    git(join(dir, 'repo'), 'init', '-q', '-b', 'feat/x');
    git(join(dir, 'repo'), 'commit', '-q', '--allow-empty', '-m', 'init');
    return { no: 'git commit -m x', yes: 'git status', env: { FORGE: 'github', GH_CMD: put(join(dir, 'gh1'), '#!/bin/sh\necho 1\n', 0o755) } };
  },
  'block-unresolved-cr-merge': (dir) => {
    put(join(dir, 'bin/gh'), '#!/bin/sh\nexit 1\n', 0o755);
    return { no: 'gh pr merge 42 --squash --match-head-commit abc123', yes: 'gh pr checks 42', env: { PATH: `${join(dir, 'bin')}:${process.env.PATH}` } };
  },
  'block-worker-write-fence': () => ({ no: 'git update-ref refs/remotes/origin/main deadbeef', env: { HIMMEL_WORKER: '1' } }),
  'block-graphify-egress': (dir) => ({ no: `graphify extract ${dir}/repo/x --backend openai`, yes: 'echo graphify' }),
  'block-rogue-codex-exec': (dir) => {
    put(join(dir, 'cfg/config.json'), '{"policy":{"workflowGuards":{"rogue_codex_exec":true}}}\n');
    return { no: 'codex exec do-it', yes: 'codex --version', env: { HIMMEL_CONFIG_DIR: join(dir, 'cfg') } };
  },
  'block-lesson-enforcement-writes': () => ({ no: 'cp /x CLAUDE.md', env: { HIMMEL_LESSON_LOOP: '1' } }),
  'guard-chief-foreground': (dir) => ({
    no: 'bash scripts/handover/chief-kit/wrap-merged.sh --pr 12',
    env: { HIMMEL_CONSOLE_DOC: '/x/N-chief.md', CLAUDE_PID: '1', SESSION_NAME_CMDLINE_FILE: put(join(dir, 'cmdline'), 'claude\0-n\0N-chief\0') },
  }),
  'guard-chief-kill': (dir) => {
    const proc = (pid, comm, ppid, argv) => {
      put(join(dir, 'proc', String(pid), 'stat'), `${pid} (${comm}) S ${ppid} 0 0 0 0\n`);
      return put(join(dir, 'proc', String(pid), 'cmdline'), `${argv.join('\0')}\0`);
    };
    proc(1, 'init', 0, ['init']);
    proc(7000, 'konsole', 1, ['konsole']);
    proc(7001, 'claude', 7000, ['claude', '-n', 'ACME-1-N2-a']);
    const own = proc(7900, 'claude', 1, ['claude', '-n', 'HIMMEL-nextleg-2026-12-02ZZ-recovery-chief']);
    return {
      no: 'kill 7000',
      env: {
        HIMMEL_CONSOLE_DOC: '/x/N-chief.md', CLAUDE_PID: '7900', SESSION_NAME_CMDLINE_FILE: own, SESSION_NAME_REGISTRY_FILE: join(dir, 'none.json'),
        CLAUDE_SESSIONS_PROC: join(dir, 'proc'), CLAUDE_SESSIONS_PGREP: put(join(dir, 'pgrep'), '#!/bin/sh\nprintf "%s\\n" 7001 7900\n', 0o755),
      },
    };
  },
  'block-agent-native-egress': () => ({ no: 'higgsfield generate salus' }),
  'guard-judge-writes': () => ({ no: 'git push', env: { HIMMEL_CONSOLE_JUDGE: '1' } }),
  'guard-rm-writes': () => ({ no: 'echo x > /w/release/1.2/release.json' }),
  'block-busy-loop': (dir) => ({ no: words('while', 'true;', 'do', 'true;', 'done'), env: { BUSY_LOOP_LOG: join(dir, 'busy.jsonl') } }),
  'block-vault-sweep': (dir) => ({
    no: 'grep -rl "meeting notes" /home/u/Documents/luna',
    env: { HIMMEL_VAULT_SWEEP_DENY: '1', HIMMEL_VAULT_SWEEP_DIR: join(dir, 'sweep'), HIMMEL_VAULT_SWEEP_LOG: join(dir, 'sweep.jsonl') },
  }),
  'peer-taint-gate': (dir) => {
    mkdirSync(join(dir, 'home/.himmel/peer-bridge'), { recursive: true });
    return { no: `cat ${dir}/home/.himmel/peer-bridge/state.json` };
  },
};

async function comparePre(name, side, chain = PRE.command()) {
  const member = PRE.members.find((m) => m.name === name);
  const results = [];
  for (const which of ['old', 'new']) {
    const dir = freshDir();
    const c = PRE_CASES[name](dir);
    const isOld = which === 'old';
    const env = side === 'no' || name !== 'guard-readiness-tools' ? c.env : {};
    const r = await run(isOld ? loneCommand(OPS, 'PreToolUse', member) : chain, payloadOf('PreToolUse', dir, side === 'no' ? c.no : c.yes ?? 'ls'),
      { dir, ...(isOld ? oldSide : {}), env: { ...(isOld ? oldSide.repo : {}), ...env } });
    results.push(seen(r, dir));
  }
  return results;
}

function due(old) {
  const o = old.status === 2 ? jsonOf(old.stdout) : null;
  if (!o) return old;
  const reason = o.reason ?? o.hookSpecificOutput.permissionDecisionReason;
  return { ...old, stderr: `${reason}\n${old.stderr.trim() === reason.trim() ? '' : old.stderr}` };
}
const table = [];
test('every guard before a shell command has a case, in the order readiness first', () => {
  assert.deepEqual(PRE.members.map((m) => m.name).sort(), Object.keys(PRE_CASES).sort());
  assert.equal(PRE.members[0].name, 'guard-readiness-tools');
});
for (const { name } of PRE.members) {
  test(`before: ${name}: the chain refuses and passes like its own entry, and a reason given only as JSON is on stderr too`, async () => {
    const [no, yes] = await Promise.all([comparePre(name, 'no'), comparePre(name, 'yes')]);
    table.push([name, refused(no[0]) ? 'refused' : 'passed', refused(no[1]) ? 'refused' : 'passed', refused(yes[0]) ? 'refused' : 'passed', refused(yes[1]) ? 'refused' : 'passed']);
    assert.ok(refused(no[0]), `${name}: the refusing case is not refused by its own entry: ${JSON.stringify(no[0])}`);
    assert.deepEqual([no[1].status, no[1].stdout], [no[0].status, no[0].stdout], `${name}: the refusal changed in the chain`);
    assert.equal(no[1].stderr, due(no[0]).stderr, `${name}: the text of the refusal`);
    assert.deepEqual(yes[0], { status: 0, stdout: '', stderr: '' }, `${name}: the passing case`);
    assert.deepEqual(yes[1], yes[0], `${name}: the passing case changed in the chain`);
  });
}
test('before: a guard that could not check says so beside the pass, as in its own entry', async () => {
  const name = 'block-merged-pr-commit';
  const [lone, chained] = await Promise.all([loneFor(PRE.members.find((m) => m.name === name)), PRE.command()].map(async (command) => {
    const dir = freshDir();
    const { no, env } = PRE_CASES[name](dir);
    const GH_CMD = put(join(dir, 'gh-down'), '#!/bin/sh\nexit 1\n', 0o755);
    return seen(await run(command, payloadOf('PreToolUse', dir, no), { dir, env: { ...env, GH_CMD } }), dir);
  }));
  assert.match(lone.stderr, /forge unreachable/);
  assert.deepEqual(chained, lone);
});
test('before: a guard taken out of the chain is named by the comparison', async () => {
  const lost = await Promise.all(PRE.members.map(async ({ name }) => {
    const [old, now] = await comparePre(name, 'no', PRE.command(PRE.members.filter((m) => m.name !== name)));
    return refused(old) && !refused(now) ? name : null;
  }));
  assert.deepEqual(lost, PRE.members.map((m) => m.name));
});

const STUB_SCOPES = ['himmel', 'foreign', 'untrusted', 'missing', 'missing-foreign', 'codex'];
const ARMED = { HIMMEL_WORKER: '1', HIMMEL_LESSON_LOOP: '1', HIMMEL_CONSOLE: '1', HIMMEL_READINESS: '1' };
const mixedCwd = (dir, project, mixed) => (mixed ? join(dir, 'repo') : project);

for (const scope of STUB_SCOPES) {
  for (const armed of [false, true]) {
    test(`before: ${scope} project, special modes ${armed ? 'on' : 'off'}: every guard runs, is skipped or refuses as its own entry does`, async () => {
      const rows = await Promise.all(PRE.members.flatMap((m) => [false, true].map(async (mixed) => {
        const out = [];
        for (const command of [loneFor(m), PRE.command([m])]) {
          const dir = freshDir();
          const t = stubTree(dir, PRE, say, scope);
          const payload = { ...payloadOf('PreToolUse', dir, 'ls'), cwd: mixedCwd(dir, t.project, mixed) };
          out.push(seen(await run(command, payload, { dir, project: t.project, plugin: t.plugin, env: { ...t.env, ...(armed ? ARMED : {}) } }), dir));
        }
        return { name: m.name, mixed, out };
      })));
      for (const { name, mixed, out } of rows) assert.deepEqual(out[1], due(out[0]), `${name} in a ${scope} project${mixed ? ' with another cwd' : ''}`);
      const spoke = rows.filter((r) => r.out[0].status === 2).map((r) => r.name);
      const inPlugin = PRE.members.filter((m) => m.path.includes('PLUGIN') && !m.options.includes('--himmel-scope')).map((m) => m.name);
      for (const n of inPlugin) assert.ok(spoke.includes(n), `${n} refuses in every project`);
      if (scope === 'himmel') assert.equal(new Set(spoke).size, PRE.members.length);
    });
  }
}
function loneFor(member) {
  const own = `${member.options.replace(/--window-s=\d+ /, '')}"${member.path}"`;
  if (!own.includes('--himmel-scope')) return `${LAUNCH} ${own}`;
  const closed = /--fail-closed-when "([^"]+)"/.exec(own);
  return `if command -p sh "\${CLAUDE_PLUGIN_ROOT}/hooks/lib/himmel-scope.sh" skip${closed ? ` ${closed[1]}` : ''}; then exit 0; fi; ${LAUNCH} ${own}`;
}
test('the lone command used above is the entry the wirer writes', { skip: !OLD_ROOT }, () => {
  for (const m of PRE.members) assert.equal(loneFor(m), loneCommand(OPS, 'PreToolUse', m), m.name);
});

const HANG = 'cat >/dev/null; sleep 30';
const oneSecond = (command) => command.replace(/--window-s=\d+ /g, '').replace(/ (?=(?:--himmel-scope |--optional |--fail-closed-when "[^"]+" )*"(?:\$CLAUDE_PROJECT_DIR|\$\{CLAUDE_PLUGIN_ROOT\})\/(?:scripts\/)?hooks\/)/g, (space, at, all) => (/(--himmel-scope|--optional|"[A-Z_]+=1")$/.test(all.slice(0, at)) || all.slice(0, at).endsWith('run-node.sh"') || !all.slice(0, at).includes('--each') ? space : ' --window-s=1 '));
test('before: a guard after sixteen hung ones still refuses, and a hung guard alone lets the call run as today', async () => {
  const last = PRE.members.at(-1).name;
  const dir = freshDir();
  const t = stubTree(dir, PRE, (m) => (m.name === last ? say(m) : HANG));
  const command = oneSecond(PRE.command());
  assert.equal(command.match(/--window-s=1 /g).length, PRE.members.length);
  const r = await run(command, { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t });
  assert.deepEqual([r.status, r.stderr.includes(`stub ${last} speaks`)], [2, true], r.stderr);
  const dir2 = freshDir();
  const t2 = stubTree(dir2, PRE, () => HANG);
  const all = await run(command, { ...payloadOf('PreToolUse', dir2, 'ls'), cwd: t2.project }, { dir: dir2, ...t2 });
  assert.equal(refused(all), false, all.stderr);
});
test('before: the must-run guard refuses when it hangs, dies or answers nonsense while readiness is on', async () => {
  for (const body of [HANG, 'exit 1', 'kill -9 $$', 'cat >/dev/null; echo x']) {
    const dir = freshDir();
    const t = stubTree(dir, PRE, (m) => (m.name === 'guard-readiness-tools' ? body : 'cat >/dev/null'));
    const r = await run(oneSecond(PRE.command()), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t, env: { ...t.env, HIMMEL_READINESS: '1' } });
    assert.equal(r.status, 2, `${body}: ${JSON.stringify(r)}`);
  }
});
test('before: without a node the chain refuses, in readiness mode and outside it', async () => {
  const dir = freshDir();
  const t = stubTree(dir, PRE, say);
  put(join(t.plugin, 'hooks/resolve-node.sh'), 'resolve_node() { return 1; }\n');
  const payload = { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project };
  assert.equal((await run(PRE.command(), payload, { dir, ...t, env: { ...t.env, HIMMEL_READINESS: '1' } })).status, 2);
  const r = await run(PRE.command(), payload, { dir, ...t });
  assert.deepEqual([r.status, r.stdout, /node was not found.*by hand in a terminal.*resolve-node\.sh/.test(r.stderr)], [2, '', true], r.stderr);
});
test('before: a refusal after an allow wins, and an allow alone is relayed unchanged', async () => {
  const allow = '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"a"}}';
  const results = [];
  for (const denies of [true, false]) {
    const dir = freshDir();
    const t = stubTree(dir, PRE, (m) => (m.name === 'block-docker-privesc' ? `cat >/dev/null; printf '%s\\n' '${allow}'` : m.name === 'peer-taint-gate' && denies ? say(m) : 'cat >/dev/null'));
    results.push(await run(PRE.command(), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t }));
  }
  assert.deepEqual([results[0].status, results[0].stdout], [2, '']);
  assert.deepEqual([results[1].status, results[1].stdout], [0, `${allow}\n`]);
});

const windowOf = (m) => Number(/--window-s=(\d+)/.exec(m.options)?.[1] ?? 15);
test('every entry outlives the windows of all its members and the work of the runner', () => {
  assert.equal(PRE.entry.timeout, Number(/--entry-timeout-s=(\d+)/.exec(PRE.entry.command)[1]));
  assert.doesNotThrow(() => assertWindowsFit('chain', PRE.members.map(windowOf), PRE.entry.timeout));
  assert.throws(() => assertWindowsFit('chain', [15, 15], 59), /need an entry timeout/);
  assert.throws(() => assertWindowsFit('chain', [340], 381), /need an entry timeout/);
});
test('every member keeps the full window its own entry had', { skip: !OLD_ROOT }, () => {
  for (const m of PRE.members) {
    const old = entriesOf(OLD_ROOT, OPS, 'PreToolUse').find((e) => matches(e.matcher, 'Bash') && scriptsIn(e.command).includes(`${m.name}.sh`));
    assert.equal(windowOf(m), old.timeout, m.name);
  }
});
const TOOLS = ['', 'B', 'Ba', 'Bas', 'Bash', 'BashX', 'BashOutput', 'KillBash', 'bash', 'Bat', 'Bar', 'Xash', 'PowerShell', 'Monitor', 'Read', 'Write', 'Edit', 'MultiEdit', 'NotebookEdit',
  'Grep', 'Glob', 'Agent', 'Task', 'Skill', 'WebFetch', 'WebSearch', 'mcp__qmd__query', 'mcp__plugin_agent-native_x__y', 'mcp__t3-code__delegate_task', 'mcp__Bash', 'apply_patch', 'ToolSearch'];
test('no matcher beside the chain takes a shell command, and the one of a guard for all tools takes every other', () => {
  const again = entriesOf(ROOT, OPS, 'PreToolUse').filter((e) => !e.command.includes(' --each ') && matches(e.matcher, 'Bash')).flatMap((e) => scriptsIn(e.command));
  assert.deepEqual(PRE.members.filter((m) => again.includes(`${m.name}.sh`)), []);
  const rest = entriesOf(ROOT, OPS, 'PreToolUse').find((e) => e.command.includes('peer-taint-gate.sh') && !e.command.includes(' --each '));
  assert.doesNotMatch(rest.matcher, /\(\?/);
  const letters = ['', 'B', 'a', 's', 'h', 'x'];
  let spellings = [''];
  for (let i = 0; i < 5; i += 1) spellings = [...new Set(spellings.flatMap((w) => letters.map((l) => w + l)))];
  for (const t of [...TOOLS, ...spellings]) assert.equal(matches(rest.matcher, t), t !== 'Bash', JSON.stringify(t));
});
test('a matcher names the same shell tools anchored and unanchored, in JavaScript and in the engine Codex uses', (t) => {
  const names = TOOLS.filter((n) => n.toLowerCase().includes('bas'));
  const list = [OPS, PROJECT].flatMap((file) => ['PreToolUse', 'PostToolUse'].flatMap((event) => entriesOf(ROOT, file, event)));
  const regexes = [...new Set(list.map((e) => e.matcher).filter((m) => /Bas/.test(m) && !/^[A-Za-z0-9_\-, |]+$/.test(m)))];
  assert.ok(regexes.length > 1);
  const rust = spawnSync('rg', ['--version']).status === 0;
  if (!rust) t.diagnostic('rg is missing: only the JavaScript engine was checked');
  for (const m of regexes) {
    const loose = names.filter((n) => new RegExp(m).test(n));
    assert.deepEqual(names.filter((n) => new RegExp(`^(?:${m})$`).test(n)), loose, m);
    assert.equal(loose.includes('Bash'), false, m);
    for (const n of ['BashOutput', 'KillBash']) assert.ok(loose.includes(n), `${m} ${n}`);
    for (const args of rust ? [[], ['-x']] : []) {
      const found = spawnSync('rg', ['--no-config', '-N', ...args, '-e', m, '-'], { input: `${names.join('\n')}\n`, encoding: 'utf8' });
      assert.deepEqual(found.stdout.split('\n').filter(Boolean), loose, `rg ${args} ${m}`);
    }
  }
});

function monitorCalls(root, socket) {
  return entriesOf(root, OPS, 'PreToolUse').flatMap((e) => (matches(e.matcher, 'Monitor') ? scriptsIn(e.command).map((s) => `${s} as Monitor`)
    : matches(e.matcher, 'Bash') && !socket ? scriptsIn(e.command).map((s) => `${s} as Bash`) : []));
}
test('Monitor: a guard that sees the call itself still sees it once, and a WebSocket watch keeps both', () => {
  for (const socket of [false, true]) {
    const calls = monitorCalls(ROOT, socket);
    assert.deepEqual(calls.filter((c) => c.endsWith(' as Monitor')).sort(), ['guard-readiness-tools.sh as Monitor', 'peer-taint-gate.sh as Monitor']);
    assert.deepEqual(calls.filter((c) => c.endsWith(' as Bash')).sort(), socket ? [] : PRE.members.map((m) => `${m.name}.sh as Bash`).sort());
    if (OLD_ROOT) assert.deepEqual(monitorCalls(OLD_ROOT, socket).filter((c) => !calls.includes(c)), []);
  }
});
test('Monitor: readiness mode refuses a WebSocket watch, and a peer desk refuses Monitor even with a peer read', async () => {
  const own = (name) => entriesOf(ROOT, OPS, 'PreToolUse').find((e) => matches(e.matcher, 'Monitor') && e.command.includes(`/${name}.sh`)).command;
  for (const [name, env, input] of [
    ['guard-readiness-tools', { HIMMEL_READINESS: '1' }, { ws: { url: 'ws://localhost:1' } }],
    ['peer-taint-gate', { PEER_DESK: 'goomal' }, { command: 'bun /x/scripts/peer-bridge/read.ts goomal' }],
  ]) {
    const dir = freshDir();
    mkdirSync(join(dir, 'home/.himmel/peer-bridge'), { recursive: true });
    const r = await run(own(name), payloadOf('PreToolUse', dir, '', { tool_name: 'Monitor', tool_input: input }), { dir, env });
    assert.equal(r.status, 2, `${name}: ${JSON.stringify(r)}`);
  }
});

test('update: the single entries of a session from before the chain still refuse and pass on the new files', { skip: !OLD_ROOT }, async () => {
  const wrong = await Promise.all(PRE.members.flatMap(({ name }) => ['no', 'yes'].map(async (which) => {
    const dir = freshDir();
    const { no, yes = 'ls', env } = PRE_CASES[name](dir);
    const old = entriesOf(OLD_ROOT, OPS, 'PreToolUse').find((e) => matches(e.matcher, 'Bash') && scriptsIn(e.command).includes(`${name}.sh`));
    const r = seen(await run(old.command, payloadOf('PreToolUse', dir, which === 'no' ? no : yes), { dir, env: which === 'no' || name !== 'guard-readiness-tools' ? env : {} }), dir);
    return refused(r) === (which === 'no') ? null : `${name}, ${which}: ${JSON.stringify(r)}`;
  })));
  assert.deepEqual(wrong.filter(Boolean), []);
});
test('before: a guard that repeats a very long command still refuses', async () => {
  const dir = freshDir();
  const long = `${words('docker', 'run', '--privileged', 'alpine')} true #${'x'.repeat(17 * 1024 * 1024)}`;
  const r = await run(PRE.command(windowed(PRE.members.filter((m) => m.name === 'block-docker-privesc'), 'block-docker-privesc', 60)), payloadOf('PreToolUse', dir, long), { dir });
  assert.equal(r.status, 2, r.stderr.slice(0, 300));
  assert.match(r.stderr, /privileged/);
});
test('no tool loses a hook on any event', { skip: !OLD_ROOT }, () => {
  for (const file of [OPS, PROJECT]) {
    for (const event of ['PreToolUse', 'PostToolUse', 'PostToolUseFailure']) {
      for (const tool of TOOLS) {
        const hooks = (root) => entriesOf(root, file, event).filter((e) => matches(e.matcher, tool)).flatMap((e) => scriptsIn(e.command)).sort();
        assert.deepEqual(hooks(ROOT), hooks(OLD_ROOT), `${file} ${event} ${tool}`);
      }
    }
  }
});
after(() => {
  if (process.env.GUARD_CHAIN_TABLE) writeFileSync(process.env.GUARD_CHAIN_TABLE, `${JSON.stringify({ runs, table })}\n`);
  for (const [n, ...d] of table) process.stdout.write(`TABLE ${n} | refusing case: old ${d[0]}, new ${d[1]} | passing case: old ${d[2]}, new ${d[3]}\n`);
});
