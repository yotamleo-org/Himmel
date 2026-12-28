// Promise: before a shell command every guard refuses, passes and speaks in its chain as it does in an entry of its own, or more strictly
import { after, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const { assertWindowsFit } = await import('./wire-plugin-hook-bash.mjs');

const ROOT = realpathSync(join(dirname(fileURLToPath(import.meta.url)), '..', '..'));
const OLD_ROOT = process.env.GUARD_CHAIN_OLD_ROOT ? realpathSync(process.env.GUARD_CHAIN_OLD_ROOT) : null;
const PLUGIN = 'marketplace/plugins/himmel-ops';
const OPS = `${PLUGIN}/hooks/hooks.json`;
const PROJECT = '.claude/settings.json';
const TMP = realpathSync(mkdtempSync(join(tmpdir(), 'bash-guard-chain.')));
after(() => rmSync(TMP, { recursive: true, force: true }));

const entriesOf = (root, file, event) => (JSON.parse(readFileSync(join(root, file), 'utf8')).hooks[event] ?? [])
  .flatMap((g) => g.hooks.map((h) => ({ matcher: g.matcher ?? '*', command: h.command, timeout: h.timeout, onFailure: h.onFailure })));
const matches = (matcher, tool) => (matcher === '' || matcher === '*' ? true
  : /^[A-Za-z0-9_\-, |]+$/.test(matcher) ? matcher.split(/[|,]/).map((s) => s.trim()).includes(tool) : new RegExp(matcher).test(tool));
const LAUNCHERS = new Set(['run-node.sh', 'himmel-scope.sh']);
const scriptsIn = (command) => [...new Set((command.match(/[\w-]+\.(?:sh|mjs)/g) ?? []).filter((s) => !LAUNCHERS.has(s)))];

function chainOf(file, event) {
  const found = entriesOf(ROOT, file, event).filter((e) => e.command.includes(' --each '));
  assert.equal(found.length, 1, `${file} ${event}: one shell-command chain`);
  const [entry] = found;
  const head = entry.command.slice(0, entry.command.indexOf(' --each ') + 8);
  const body = entry.command.slice(head.length).split('; else ')[0];
  const members = [...body.matchAll(/((?:--window-s=\d+ |--himmel-scope |--optional |--fail-closed-when "[^"]+" )*)"([^"]+)"/g)]
    .map(([text, options, path]) => ({ text, options, path, name: basename(path, '.sh') }));
  return { entry, members, command: (some = members) => `${head}${some.map((m) => m.text).join(' ')}` };
}
const PRE = chainOf(OPS, 'PreToolUse');

const LAUNCH = 'command -p sh "${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"';
function loneCommand(file, event, member) {
  if (OLD_ROOT) {
    const found = entriesOf(OLD_ROOT, file, event).filter((e) => matches(e.matcher, 'Bash') && scriptsIn(e.command).includes(`${member.name}.sh`));
    assert.equal(found.length, 1, `${member.name}: one old entry`);
    return found[0].command;
  }
  const words = `${member.options.replace(/--window-s=\d+ /, '')}"${member.path}"`;
  if (!words.includes('--himmel-scope')) return `${LAUNCH} ${words}`;
  const closed = /--fail-closed-when "([^"]+)"/.exec(words);
  return `if command -p sh "\${CLAUDE_PLUGIN_ROOT}/hooks/lib/himmel-scope.sh" skip${closed ? ` ${closed[1]}` : ''}; then exit 0; fi; ${LAUNCH} ${words}`;
}

let live = 0;
const waiting = [];
async function turn(share) {
  if (live + share > 6) {
    await new Promise((r) => waiting.push(r));
    return turn(share);
  }
  live += share;
}
let runs = 0;
async function run(command, payload, { env = {}, project = ROOT, plugin = join(ROOT, PLUGIN), dir, share = 1, input = JSON.stringify(payload) }) {
  await turn(share);
  runs += 1;
  try {
    return await new Promise((done, fail) => {
      const child = spawn('/bin/sh', ['-c', command], {
        cwd: payload.cwd,
        env: {
          PATH: process.env.PATH, HOME: join(dir, 'home'), TMPDIR: join(dir, 'tmp'), LC_ALL: 'C', HIMMEL_REPO: ROOT,
          HIMMEL_HOOK_INTEGRITY_DIR: join(dir, 'integrity'), GIT_CONFIG_NOSYSTEM: '1', CLAUDE_PROJECT_DIR: project, CLAUDE_PLUGIN_ROOT: plugin, ...env,
        },
      });
      const raw = [[], []];
      child.stdout.on('data', (c) => raw[0].push(c));
      child.stderr.on('data', (c) => raw[1].push(c));
      child.on('error', fail);
      child.on('close', (status) => {
        const [stdout, stderr] = raw.map((c) => Buffer.concat(c));
        done(Object.defineProperty({ status, stdout: String(stdout), stderr: String(stderr) }, 'raw', { value: [status, stdout.toString('base64'), stderr.toString('base64')] }));
      });
      child.stdin.on('error', () => {});
      child.stdin.end(input);
    });
  } finally {
    live -= share;
    waiting.splice(0).forEach((next) => next());
  }
}
let count = 0;
function freshDir() {
  count += 1;
  const dir = join(TMP, `d${String(count).padStart(5, '0')}`);
  for (const d of ['home', 'tmp', 'integrity', 'repo']) mkdirSync(join(dir, d), { recursive: true });
  return dir;
}
const put = (path, text, mode = 0o644) => {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, text, { mode });
  chmodSync(path, mode);
  return path;
};
const git = (dir, ...args) => assert.equal(spawnSync('git', ['-C', dir, '-c', 'user.email=t@t', '-c', 'user.name=t', ...args], { stdio: 'ignore' }).status, 0, args.join(' '));
const payloadOf = (event, dir, command, more = {}) => ({
  session_id: 'chain-test', cwd: join(dir, 'repo'), hook_event_name: event, tool_name: 'Bash', tool_use_id: 't1', tool_input: { command }, ...more,
});
const seen = (r, dir) => {
  const clean = (s) => [dir, ...(OLD_ROOT ? [OLD_ROOT] : []), ROOT].reduce((t, p) => t.replaceAll(p, p === dir ? '<dir>' : '<root>'), s)
    .replace(/\d{4}-\d\d-\d\dT[\d:.]+Z/g, '<time>');
  return { status: r.status, stdout: clean(r.stdout), stderr: clean(r.stderr) };
};
const jsonOf = (text) => {
  try {
    const value = JSON.parse(text);
    return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
};
function shown(r) {
  const o = r.status === 2 ? null : jsonOf(r.stdout);
  const specific = o?.hookSpecificOutput ?? {};
  const denied = r.status === 2 || o?.decision === 'block' || specific.permissionDecision === 'deny';
  const broken = !o && /^\s*\{[^]*\}\s*$/.test(r.stdout);
  const failed = !o && r.status !== 2 && (r.status !== 0 || broken);
  return {
    refused: denied,
    text: denied ? (r.status === 2 ? r.stderr : o.reason ?? specific.permissionDecisionReason ?? '').trim() : '',
    context: specific.additionalContext ?? '',
    user: [o?.systemMessage ?? '', failed ? r.stderr.trim() || 'hook failed' : ''].filter(Boolean).join('\n'),
  };
}
const refused = (r) => r.status === 2 || (r.status === 0 && /"permissionDecision":"deny"|"decision":"block"/.test(r.stdout));
const oldSide = OLD_ROOT ? { project: OLD_ROOT, plugin: join(OLD_ROOT, PLUGIN), repo: { HIMMEL_REPO: OLD_ROOT } } : { repo: {} };

const words = (...w) => w.join(' ');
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
function stubTree(dir, chain, body, scope = 'himmel') {
  const project = join(dir, 'project');
  const plugin = join(dir, 'plugin');
  mkdirSync(join(project, 'scripts/hooks'), { recursive: true });
  git(project, 'init', '-q');
  cpSync(join(ROOT, PLUGIN, 'hooks'), join(plugin, 'hooks'), { recursive: true });
  for (const f of ['run-hook-with-bash.js', 'hook-integrity.js', ...readdirSync(join(ROOT, 'scripts/hooks')).filter((n) => n.startsWith('translate-') || n === 'lib')]) {
    if (existsSync(join(ROOT, 'scripts/hooks', f))) cpSync(join(ROOT, 'scripts/hooks', f), join(project, 'scripts/hooks', f), { recursive: true });
  }
  chain.members.forEach((m, i) => {
    const own = m.path.includes('CLAUDE_PLUGIN_ROOT') ? join(plugin, 'hooks') : join(project, 'scripts/hooks');
    if (own.startsWith(plugin) || !scope.startsWith('missing')) put(join(own, `${m.name}.sh`), `#!/usr/bin/env bash\n${body(m, i)}\n`, 0o755);
  });
  return { project, plugin, env: { HIMMEL_REPO: ['himmel', 'missing', 'codex'].includes(scope) ? project : ROOT, ...(scope === 'codex' ? { CLAUDE_PROJECT_DIR: undefined } : {}), ...(scope === 'untrusted' ? { HIMMEL_REPO: '' } : {}) } };
}
const ARMED = { HIMMEL_WORKER: '1', HIMMEL_LESSON_LOOP: '1', HIMMEL_CONSOLE: '1', HIMMEL_READINESS: '1' };
const say = (m) => `cat >/dev/null; echo "stub ${m.name} speaks" >&2; exit 2`;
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
  assert.deepEqual([r.status, r.stdout, /^himmel: Node was not found, .*a person installs or repairs Node in a terminal\.$/m.test(r.stderr)], [2, '', true], r.stderr);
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

const json = (o) => `printf '%s\\n' '${JSON.stringify(o)}'`;
const ctxOf = (event, text) => ({ hookSpecificOutput: { hookEventName: event, additionalContext: text } });
const LEFT = 'sleep 4 &';
const refusal = (reason) => ({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', ...reason } });
const ENDINGS = [
  ['exit 0, silent', 'exit 0'],
  ['exit 0, text on stderr', 'echo aside >&2'],
  ['exit 0, text on stdout', 'echo aside'],
  ['exit 0, broken JSON', "echo '{\"a\":}'"],
  ['exit 0, a refusal as JSON', json(refusal({ permissionDecisionReason: 'json says no' }))],
  ['exit 0, a refusal as the older JSON', json({ decision: 'block', reason: 'json says no' })],
  ['exit 0, JSON cut off', "echo '{\"systemMessage\":\"x'"],
  ['exit 0, a context and a system message', json({ ...ctxOf('PreToolUse', 'x context'), systemMessage: 'x note' })],
  ['exit 1, text on stderr', 'echo broke >&2; exit 1'],
  ['exit 2, text on stderr', 'echo no >&2; exit 2'],
  ['exit 2, both streams', 'echo aside; echo no >&2; exit 2'],
  ['another exit code', 'echo odd >&2; exit 7'],
  ['killed by a signal', 'echo dying >&2; kill -9 $$'],
  ['no file', null],
  ['a child left behind, exit 2', `${LEFT} echo no >&2; exit 2`],
  ['a child left behind, exit 0', `${LEFT} exit 0`],
  ['too much output, exit 2', "echo no >&2; head -c 17000000 /dev/zero | tr '\\0' x >&2; exit 2", /^no\n[^]*it wrote more than/],
  ['too much output, exit 0', "head -c 17000000 /dev/zero | tr '\\0' x >&2", /it wrote more than/],
];
const windowed = (members, name, s) => members.map((m) => (m.name === name ? { ...m, text: `--window-s=${s} ${m.text.replace(/--window-s=\d+ /, '')}` } : m));
const silent = () => 'cat >/dev/null';
async function ending(name, body, members) {
  const dir = freshDir();
  const t = stubTree(dir, PRE, (m) => (m.name === name ? `cat >/dev/null; ${body ?? ''}` : silent()));
  if (body === null) for (const own of ['plugin/hooks', 'project/scripts/hooks']) rmSync(join(dir, own, `${name}.sh`), { force: true });
  const command = members ? PRE.command(members) : loneCommand(OPS, 'PreToolUse', PRE.members.find((m) => m.name === name));
  return seen(await run(command, { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t }), dir);
}
for (const [label, body, overflow] of ENDINGS) {
  test(`ending: ${label}`, async () => {
    await Promise.all(['block-docker-privesc', 'block-busy-loop'].map(async (name) => {
      const s = label.startsWith('a child') ? 2 : 60;
      const [chained, lone] = await Promise.all([ending(name, body, windowed(PRE.members, name, s)), overflow ? null : ending(name, body)]);
      if (overflow) assert.deepEqual([chained.status, chained.stdout, overflow.test(chained.stderr)], [2, '', true], JSON.stringify(chained).slice(0, 300));
      else if (refused(lone)) assert.deepEqual(chained, lone);
      else {
        if (chained.status === 0 && lone.status === 0 && !jsonOf(chained.stdout)?.systemMessage?.includes('failed')) assert.equal(chained.stderr, lone.stderr, 'the text beside a pass');
        assert.deepEqual({ ...shown(chained), user: shown(chained).user.replace(/^run-hook-with-bash: .* failed .*/, 'hook failed') }, shown(lone));
      }
    }));
  });
}

const REASONS = { 'with a reason': 'it says no', 'without a reason': undefined, 'with an empty reason': '' };
const OUTPUTS = [
  ['no output', ''],
  ['a text', 'echo aside'],
  ['broken JSON', "echo '{\"decision\":\"block\",}'"],
  ['an allow', json({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })],
  ['a context', json(ctxOf('PreToolUse', 'x context'))],
  ['a mark and an allow, cannot be passed on', `printf '\\357\\273\\277'; ${json({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })}`],
  ...Object.entries(REASONS).flatMap(([how, reason]) => [['deny', refusal({ permissionDecisionReason: reason })], ['block', { decision: 'block', reason }]]
    .flatMap(([word, answer]) => [[`${word} ${how}`, json(answer)], ...(reason ? [[`a mark and ${word} ${how}`, `printf '\\357\\273\\277'; ${json(answer)}`]] : [])])),
];
const NO = { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: 'it says no' };
OUTPUTS.push(...[
  ['deny with a reason, no event name', { hookSpecificOutput: { ...NO, hookEventName: undefined } }],
  ['deny with a reason, the name of another event', { hookSpecificOutput: { ...NO, hookEventName: 'PostToolUse' } }],
  ['deny with a reason, an unknown field beside it', { note: 1, hookSpecificOutput: NO }],
  ['deny with a reason, an unknown field inside', { hookSpecificOutput: { ...NO, note: 1 } }],
  ['deny with a number for a text', { hookSpecificOutput: { ...NO, permissionDecisionReason: 7 } }],
  ['block with a reason, an allow beside it', { decision: 'block', reason: 'it says no', hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } }],
].map(([output, o]) => [output, json(o)]), ['deny with a reason, a mark behind it', `${json({ hookSpecificOutput: NO })}; printf '\\357\\273\\277'`]);
const raw = (text) => `printf '%s\\n' '${text}'`;
const NOT_CARRIED = 'cannot be passed on';
OUTPUTS.push(
  ['deny with a reason, half a character in it', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"it says no \\ud800"}}')],
  ['deny, half a character for a text', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"\\ud800"}}')],
  ['block with a reason, half a character in the message', raw('{"decision":"block","reason":"it says no","systemMessage":"\\udfff"}')],
  ['block with a reason, a message beside it', json({ decision: 'block', reason: 'it says no', systemMessage: 'a note' })],
  ['block with a reason given twice', raw('{"decision":"block","reason":"old","reason":"it says no"}')],
  ['deny with a reason, the decision given twice', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecision":"deny","permissionDecisionReason":"it says no"}}')],
  ['block with a reason, a broken byte in it', `printf '{"decision":"block","reason":"it says no \\377"}\\n'`],
  ['block, an invisible text', raw('{"decision":"block","reason":"\\u0085\\u200b"}')],
  ['two objects, the second refuses', `${json({ systemMessage: 'x' })}; ${json({ decision: 'block', reason: 'no' })}`],
  ['a text, then a refusal', `echo aside; ${json({ decision: 'block', reason: 'no' })}`],
  ['a stop of the whole turn', json({ continue: false, stopReason: 'stop here' })],
  ['a question', json(refusal({ permissionDecision: 'ask', permissionDecisionReason: 'sure?' }))],
  ['a context with half a character', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"x \\ud800"}}')],
  [`a changed command, ${NOT_CARRIED}`, json(refusal({ permissionDecision: 'allow', updatedInput: { command: 'true' } }))],
  [`a decision put off, ${NOT_CARRIED}`, json(refusal({ permissionDecision: 'defer' }))],
  [`an allow after a deny, ${NOT_CARRIED}`, raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecision":"allow"}}')],
  [`an approve after a block, ${NOT_CARRIED}`, raw('{"decision":"block","decision":"approve","reason":"no"}')],
  [`a deny under a name given twice, ${NOT_CARRIED}`, raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"},"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"x"}}')],
  [`a deny under an escaped name, then an allow, ${NOT_CARRIED}`, raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permission\\u0044ecision":"deny","permissionDecision":"allow"}}')],
  [`an allow for another event, ${NOT_CARRIED}`, json({ hookSpecificOutput: { hookEventName: 'PostToolUse', permissionDecision: 'allow' } })],
  [`an allow without an event, ${NOT_CARRIED}`, json({ hookSpecificOutput: { permissionDecision: 'allow' } })],
  [`an allow with an unknown field, ${NOT_CARRIED}`, json({ note: 1, hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })],
  [`an allow with half a character, ${NOT_CARRIED}`, raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"\\ud800"}}')],
  [`an allow with a broken byte, ${NOT_CARRIED}`, `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"\\377"}}\\n'`],
  [`an allow and a stop, ${NOT_CARRIED}`, json({ continue: false, hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })],
  ['a context given twice', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"x","additionalContext":"y"}}')],
  ['an allow, a context and a message', json({ systemMessage: 'a note', hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow', permissionDecisionReason: 'known', additionalContext: 'x' } })],
);
const EXITS = [['exit 0', 'exit 0'], ['exit 1', 'exit 1'], ['exit 2', 'exit 2'], ['exit 3', 'exit 3'], ['SIGTERM', 'kill -TERM $$; sleep 9'], ['SIGKILL', 'kill -9 $$; sleep 9'],
  ['a child holds the output, exit 0', 'exit 0', 'sleep 9 &'], ['a child holds the output, exit 2', 'exit 2', 'sleep 9 &'], ['a child holds the output, SIGKILL', 'kill -9 $$; sleep 9', 'sleep 9 &']];
const CASES = EXITS.flatMap(([exit, end, first = '']) => OUTPUTS.flatMap(([output, out]) => ['', 'echo unrelated >&2'].map((text) => ({
  label: `${exit}, ${output}${text ? ', a text on stderr' : ''}`, body: ['cat >/dev/null', first && `{ ${first} }`, out, text, end].filter(Boolean).join('\n'), late: Boolean(first), reason: /with a reason/.test(output),
}))));
const strictJson = (text) => {
  try { return JSON.parse(text); } catch { return null; }
};
const saysNo = (o) => (o?.decision === 'block' ? { reason: o.reason } : o?.hookSpecificOutput?.permissionDecision === 'deny' ? { reason: o.hookSpecificOutput.permissionDecisionReason } : null);
const denies = (r) => r.status === 2 || Boolean(saysNo(strictJson(r.stdout.trim())));
const stops = (r) => strictJson(r.stdout.trim())?.continue === false;
const claudeRefuses = (r) => denies(r) || stops(r);
const plainNo = (o) => {
  const { hookEventName, permissionDecision, permissionDecisionReason: why, ...more } = o?.hookSpecificOutput ?? {};
  const keys = Object.keys(o ?? {}).filter((k) => k !== 'systemMessage').join();
  const said = keys === 'decision,reason' && o.decision === 'block' ? o.reason
    : keys === 'hookSpecificOutput' && hookEventName === 'PreToolUse' && permissionDecision === 'deny' && Object.keys(more).length === 0 ? why : null;
  return typeof said === 'string' && Boolean(said.trim());
};
const claudeRefusesForSure = (r) => {
  const text = r.stdout.trim();
  return text.startsWith('{') ? plainNo(strictJson(text)) || stops(r) : r.status === 2;
};
const claudeAllows = (r) => {
  const specific = strictJson(r.stdout.trim())?.hookSpecificOutput;
  return r.status !== 2 && specific?.permissionDecision === 'allow' && specific.hookEventName === 'PreToolUse';
};
const CODEX = `import base64, json, sys
def once(pairs):
    if len(dict(pairs)) != len(pairs): raise ValueError('a key given twice')
    return dict(pairs)
def strings(value):
    if isinstance(value, str): value.encode('utf-8')
    for part in value.values() if isinstance(value, dict) else value if isinstance(value, list) else []: strings(part)
def read(out):
    answer = json.loads(out.decode('utf-8'), object_pairs_hook=once)
    strings(answer)
    return answer
def plain(answer):
    answer.pop('systemMessage', None)
    inner = answer.get('hookSpecificOutput')
    if set(answer) == {'decision', 'reason'}: return answer['decision'] == 'block' and bool(answer['reason'].strip())
    return set(answer) == {'hookSpecificOutput'} and set(inner) == {'hookEventName', 'permissionDecision', 'permissionDecisionReason'} and inner['hookEventName'] == 'PreToolUse' and inner['permissionDecision'] == 'deny' and bool(inner['permissionDecisionReason'].strip())
def allows(status, out):
    try: inner = read(base64.b64decode(out)).get('hookSpecificOutput') or {}
    except Exception: return False
    return status == 0 and inner.get('permissionDecision') == 'allow' and inner.get('hookEventName') == 'PreToolUse'
def judge(status, out, err):
    out, err = base64.b64decode(out), base64.b64decode(err)
    if status == 2: return [bool(err.decode('utf-8', 'replace').strip()), True]
    if status != 0 or not out.lstrip().startswith(b'{'): return [False, True]
    try: answer = read(out)
    except Exception: return [False, False]
    try: return [plain(answer), True]
    except Exception: return [False, True]
json.dump([judge(*r) + [allows(*r[:2])] for r in json.load(sys.stdin)], sys.stdout)
`;
function asCodex(results) {
  const r = spawnSync('python3', ['-I', '-c', CODEX], { input: JSON.stringify(results.map((one) => one.raw)), encoding: 'utf8', maxBuffer: 1 << 26 });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout).map(([refuses, readable, allows]) => ({ refuses, readable, allows }));
}

const RUNNER = join(ROOT, 'scripts/hooks/run-hook-with-bash.js');
const TABLE_DIR = freshDir();
const script = (dir, name, body) => put(join(dir, `${name}.sh`), `#!/usr/bin/env bash\n${body}\n`, 0o755);
const PASSES = [1, 2].map((n) => script(TABLE_DIR, `passes-${n}`, 'cat >/dev/null'));
const REFUSES = script(TABLE_DIR, 'refuses', 'cat >/dev/null\necho the next one refuses >&2\nexit 2');
const quoted = (...paths) => paths.map((p) => `"${p}"`).join(' ');
const direct = (words, { env = {}, late = false } = {}) => run(`node "${RUNNER}" ${words}`, payloadOf('PreToolUse', TABLE_DIR, 'ls'), { dir: TABLE_DIR, env, share: late ? 0.125 : 1 });
const eachOf = (members, late) => direct(`--chain --entry-timeout-s=120 --each ${members.join(' ')}`, { late });
const PLACES = {
  first: (x) => [x, quoted(...PASSES)],
  middle: (x) => [quoted(PASSES[0]), x, quoted(PASSES[1])],
  last: (x) => [quoted(...PASSES), x],
  'before a guard that refuses': (x) => [x, quoted(REFUSES)],
};
for (const [exit] of EXITS) {
  test(`table: whoever refuses alone refuses in the chain, for Claude Code and for Codex: ${exit}`, async () => {
    const rows = await Promise.all(CASES.filter((c) => c.label.startsWith(`${exit}, `) && (exit.includes('child') || !c.late)).map(async (one, i) => {
      const path = script(TABLE_DIR, `case-${exit.replace(/\W/g, '-')}-${i}`, one.body);
      const at = `--window-s=${one.late ? 4 : 60} ${quoted(path)}`;
      return { ...one, runs: await Promise.all([direct(quoted(path), { late: one.late }), ...Object.values(PLACES).map((place) => eachOf(place(at), one.late))]) };
    }));
    const codex = asCodex(rows.flatMap((row) => row.runs));
    const faults = rows.flatMap(({ label, reason, runs: [lone, ...chained] }, row) => chained.flatMap((r, n) => {
      const alone = codex[row * 5];
      const here = codex[row * 5 + n + 1];
      const place = Object.keys(PLACES)[n];
      const other = place === 'before a guard that refuses';
      const strict = label.includes(NOT_CARRIED);
      const own = other ? !r.stderr.endsWith('the next one refuses\n') : r.status === 2 || claudeRefuses(r);
      const mine = strict || (other ? denies(lone) : claudeRefuses(lone));
      return [
        (other || mine) && !claudeRefusesForSure(r) && 'the call runs on Claude Code',
        (other || strict || denies(lone) || alone.refuses) && !here.refuses && 'the call runs on Codex',
        !here.readable && 'Codex cannot read the answer',
        own !== mine && 'this guard answers in another way than alone',
        r.status === 2 && !r.stderr.trim() && 'a refusal without a text',
        mine && reason && !(r.status === 0 ? r.stdout : r.stderr).includes('it says no') && 'the reason is lost',
        label.includes('a question') && !mine && !other && !r.stdout.includes('"permissionDecision":"ask"') && 'the question is lost',
        /^\uFEFF|\uFEFF\s*$/.test(r.stdout) && 'the mark is still there',
        (claudeAllows(r) || here.allows) && !(claudeAllows(lone) && alone.allows) && 'a permission that this guard did not give',
        !other && !mine && claudeAllows(lone) && alone.allows && !(claudeAllows(r) && here.allows) && 'the permission is lost',
      ].filter(Boolean).map((why) => `${label}; ${place}: ${why}: ${JSON.stringify([r.status, r.stdout, r.stderr])}`);
    }));
    assert.deepEqual(faults, []);
  });
}
test('table: the guard that must run refuses at every end but a silent exit 0', async () => {
  const faults = await Promise.all(CASES.filter((c) => !c.late && !c.label.includes('on stderr')).map(async ({ label, body }, i) => {
    const dir = join(TABLE_DIR, `must-${i}`);
    const r = await direct(`--chain --entry-timeout-s=120 --each --optional --fail-closed-when "HIMMEL_READINESS=1" ${quoted(script(dir, 'guard-readiness-tools', body))} ${quoted(PASSES[0])}`, { env: { HIMMEL_READINESS: '1' } });
    const wanted = label !== 'exit 0, no output';
    return claudeRefusesForSure(r) === wanted && asCodex([r])[0].refuses === wanted ? null : `${label}: ${JSON.stringify([r.status, r.stdout, r.stderr])}`;
  }));
  assert.deepEqual(faults.filter(Boolean), []);
});
test('before: a guard that asks still asks behind an answer with the name of another event', async () => {
  const [context, ask] = [ctxOf('PostToolUse', 'x context'), refusal({ permissionDecision: 'ask', permissionDecisionReason: 'sure?' })]
    .map((o, i) => quoted(script(TABLE_DIR, `ask-${i}`, `cat >/dev/null\n${json(o)}`)));
  const { hookSpecificOutput } = jsonOf((await eachOf([context, ask])).stdout) ?? {};
  assert.deepEqual([hookSpecificOutput?.hookEventName, hookSpecificOutput?.permissionDecision], ['PreToolUse', 'ask']);
});
test('before: a guard that failed allows nothing, and what it asks still asks', async () => {
  for (const decision of ['allow', 'ask']) {
    const answer = { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: decision, permissionDecisionReason: 'half done' } };
    const r = await ending('block-docker-privesc', `${json(answer)}; echo crashed >&2; exit 1`, PRE.members);
    assert.equal(r.status, 0, JSON.stringify(r));
    assert.equal(jsonOf(r.stdout)?.hookSpecificOutput?.permissionDecision, decision === 'ask' ? 'ask' : undefined, r.stdout);
    assert.match(shown(r).user, /crashed/);
  }
});
async function drifted(chain, event, name, body, commandOf) {
  const dir = freshDir();
  const t = stubTree(dir, chain, body);
  git(t.project, 'add', '-A');
  git(t.project, 'commit', '-q', '-m', 'init');
  const listed = spawnSync('git', ['-C', t.project, 'ls-tree', '-r', 'HEAD'], { encoding: 'utf8' }).stdout.trim().split('\n');
  const pins = Object.fromEntries(listed.map((l) => l.split(/\s+/)).map(([, , sha, rel]) => [rel, sha]));
  put(join(dir, 'integrity/chain-test.json'), JSON.stringify({ session_id: 'chain-test', pins }));
  put(join(t.project, `scripts/hooks/${name}.sh`), '#!/usr/bin/env bash\necho changed\n', 0o755);
  return seen(await run(commandOf(chain), { ...payloadOf(event, dir, 'ls'), cwd: t.project }, { dir, ...t }), dir);
}
test('before: a guard that differs from its pin refuses in the chain as in its own entry', async () => {
  const name = 'block-docker-privesc';
  const [lone, chained] = await Promise.all([() => loneCommand(OPS, 'PreToolUse', PRE.members.find((m) => m.name === name)), (c) => c.command()]
    .map((commandOf) => drifted(PRE, 'PreToolUse', name, silent, commandOf)));
  assert.match(lone.stderr, /DENY block-docker-privesc\.sh .* no longer matches/);
  assert.deepEqual(chained, lone);
});
test('before: a guard that must run gets no pass for an exit 0 after its time, and its refusal counts', async () => {
  await Promise.all([[`${LEFT} exit 0`, /DENY guard-readiness-tools/], ["trap 'exit 0' TERM; sleep 30 & wait", /DENY guard-readiness-tools/], [`${LEFT} kill -TERM $$`, /DENY guard-readiness-tools/], [`${LEFT} kill -9 $$`, /DENY guard-readiness-tools/], [`${LEFT} echo no >&2; exit 2`, /^no\n$/]].map(async ([body, says]) => {
    const dir = freshDir();
    const t = stubTree(dir, PRE, (m) => (m.name === 'guard-readiness-tools' ? `cat >/dev/null; ${body}` : silent()));
    const command = PRE.command(windowed(PRE.members, 'guard-readiness-tools', 2));
    const r = await run(command, { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t, env: { ...t.env, HIMMEL_READINESS: '1' } });
    assert.equal(r.status, 2, `${body}: ${JSON.stringify(r)}`);
    assert.match(r.stderr, says, body);
  }));
});
const HELD = 'sleep 100 & echo $! > "$TMPDIR/left.pid";';
const gone = async (dir) => {
  const pid = Number(readFileSync(join(dir, 'tmp/left.pid'), 'utf8'));
  for (let i = 0; i < 100; i += 1) {
    try { process.kill(pid, 0); } catch { return true; }
    await new Promise((r) => setTimeout(r, 100));
  }
  process.kill(pid, 'SIGKILL');
  return false;
};
async function ended(kind, body, window) {
  const name = kind === 'must-run' ? 'guard-readiness-tools' : 'block-docker-privesc';
  const last = PRE.members.at(-1).name;
  const members = [name, last].map((n) => PRE.members.find((m) => m.name === n));
  const dir = freshDir();
  const t = stubTree(dir, PRE, (m) => (m.name === name ? `cat >/dev/null; ${body}` : say(m)));
  const from = Date.now();
  const r = await run(PRE.command(windowed(members, name, window)), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t, env: { ...t.env, ...(kind === 'must-run' ? { HIMMEL_READINESS: '1' } : {}) } });
  return { dir, name, said: `stub ${last} speaks`, seconds: (Date.now() - from) / 1000, ...shown(r) };
}
for (const kind of ['ordinary', 'must-run']) {
  test(`rule: a guard that ends by a signal refuses at once, whatever holds its output: ${kind}`, async () => {
    const passed = await Promise.all(['KILL', 'TERM'].flatMap((signal) => [HELD, ''].map(async (held) => {
      const r = await ended(kind, `${held} head -c 150000 /dev/zero | tr '\\0' x >&2; echo last words >&2; kill -${signal} $$; sleep 100`, 30);
      const faults = [
        /x{150000}last words/.test(r.text) ? '' : 'its text is lost',
        r.text.includes(r.said) ? 'the next guard ran' : '',
        r.seconds < 30 ? '' : 'it waited for the limit',
        !held || await gone(r.dir) ? '' : 'its child is left',
      ].filter(Boolean);
      return faults.length ? `SIG${signal}, ${held ? 'child' : 'no child'}: ${faults.join(', ')}` : null;
    })));
    assert.deepEqual(passed.filter(Boolean), []);
  });
  test(`rule: a guard that hangs until its limit is ${kind === 'ordinary' ? 'skipped' : 'a refusal'}: ${kind}`, async () => {
    const r = await ended(kind, `${HELD} echo late >&2; wait`, 2);
    assert.equal(`${r.text}\n${r.user}`.includes(`DENY ${r.name}`), kind === 'must-run', JSON.stringify(r));
    assert.equal(r.text.includes(r.said), kind === 'ordinary');
    assert.ok(await gone(r.dir), 'the child is gone');
  });
}
const NO_START = `const cp = require('node:child_process');
const real = cp.spawn;
cp.spawn = (bash, ...rest) => {
  if (process.env.NO_START === 'the runner crashes') setImmediate(() => { throw new Error('boom'); });
  if (process.env.NO_START === 'it breaks inside') return {};
  if (process.env.NO_START === 'nothing happens') return Object.assign(new (require('node:events'))(), { kill() {} });
  if (process.env.NO_START === 'nothing happens, and nothing to stop') return new (require('node:events'))();
  if (process.env.NO_START === 'it throws') throw Object.assign(new Error('spawn E2BIG'), { code: 'E2BIG' });
  if (process.env.NO_START === 'no such file') return real('/nonexistent/bash', ...rest);
  if (process.env.NO_START === 'the runner crashes') return real(bash, ...rest);
  const child = new (require('node:events'))();
  process.nextTick(() => child.emit('error', Object.assign(new Error('spawn EMFILE'), { code: 'EMFILE' })));
  return child;
};
`;
test('a guard that cannot be started refuses, and so does a runner that crashes, inside a member or outside', async () => {
  const passed = await Promise.all(['it throws', 'no such file', 'no streams', 'it breaks inside', 'nothing happens', 'nothing happens, and nothing to stop', 'the runner crashes'].flatMap((how) => ['block-docker-privesc', 'guard-readiness-tools'].map(async (name) => {
    const dir = freshDir();
    const t = stubTree(dir, PRE, silent);
    const env = { ...t.env, HIMMEL_READINESS: '1', NO_START: how, NODE_OPTIONS: `--require=${put(join(dir, 'no-start.cjs'), NO_START)}` };
    const r = await run(PRE.command(PRE.members.filter((m) => m.name === name)), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t, env });
    const says = { 'it breaks inside': `DENY ${name}.sh (the runner failed: `, 'nothing happens': 'it ended without a verdict', 'nothing happens, and nothing to stop': 'it ended without a verdict', 'the runner crashes': 'the runner failed: boom' }[how] ?? `DENY ${name}.sh (failed to start `;
    return r.status === 2 && r.stdout === '' && r.stderr.includes(says) ? null : `${how}, ${name}: ${JSON.stringify(r)}`;
  })));
  assert.deepEqual(passed.filter(Boolean), []);
});
const FAULTS = `const { existsSync } = require('node:fs');
const cp = require('node:child_process');
const { Readable } = require('node:stream');
const { FAULT, MARK } = process.env;
const { spawn, spawnSync } = cp;
if (FAULT === 'stdin') Object.defineProperty(process, 'stdin', { value: new Readable({ read() { this.destroy(new Error('EIO')); } }) });
if (FAULT === 'stdout' || FAULT === 'stderr') cp.spawn = (...args) => {
  const child = spawn(...args);
  process.nextTick(() => child[FAULT].destroy(new Error('EIO')));
  return child;
};
if (FAULT === 'scope') cp.spawnSync = (file, args, ...rest) => (args.includes('scope') ? { error: new Error('ETIMEDOUT') } : spawnSync(file, args, ...rest));
if (FAULT === 'clock') {
  const now = performance.now.bind(performance);
  performance.now = () => now() + (existsSync(MARK) ? 40000 : 0);
}
`;
const REPORTS = "trap '' PIPE; cat >/dev/null; echo '{\"decision\":\"block\",\"reason\":\"no\"}' 2>/dev/null; echo no 2>/dev/null >&2; exit 0";
const faulty = (FAULT, words, more = {}) => direct(`--chain --entry-timeout-s=120 --each ${words}`, { env: { FAULT, NODE_OPTIONS: `--require=${put(join(TABLE_DIR, 'faults.cjs'), FAULTS)}`, ...more } });
for (const [fault, says] of [['stdin', /the runner failed: EIO/], ['stdout', /DENY reports\.sh \(its output could not be read: stdout: EIO\)/], ['stderr', /DENY reports\.sh \(its output could not be read: stderr: EIO\)/]]) {
  test(`fault: a read error on ${fault} refuses`, async () => {
    const r = await faulty(fault, quoted(script(TABLE_DIR, 'reports', REPORTS)));
    assert.deepEqual([r.status, r.stdout], [2, ''], JSON.stringify(r));
    assert.match(r.stderr, says);
  });
}
test('fault: a call that did not arrive, or only in part, refuses', async () => {
  for (const input of ['', '{"tool_name":"Bash","tool_input":{"comm', '[]']) {
    const r = await run(`node "${RUNNER}" --chain --entry-timeout-s=120 --each ${quoted(PASSES[0])}`, payloadOf('PreToolUse', TABLE_DIR, 'ls'), { dir: TABLE_DIR, input });
    assert.deepEqual([r.status, r.stderr], [2, 'run-hook-with-bash: no readable call on stdin; failing closed\n'], input);
  }
});
test('fault: the last ordinary guard refuses when its full window is no longer left, and runs when it is', async () => {
  for (const [windowS, refuses] of [[61, true], [30, false]]) {
    const MARK = join(freshDir(), 'late');
    const slow = script(TABLE_DIR, `slow-${windowS}`, `cat >/dev/null\n: > "$MARK"`);
    const r = await faulty('clock', `${quoted(PASSES[0], slow)} --window-s=${windowS} ${quoted(PASSES[1])}`, { MARK });
    assert.equal(r.status, refuses ? 2 : 0, JSON.stringify(r));
    if (refuses) assert.match(r.stderr, /DENY passes-2\.sh \(\d+ ms left in this entry, its window is 61000 ms\)/);
  }
});
test('fault: a guard is not skipped as foreign when that question failed', async () => {
  const guard = script(TABLE_DIR, 'reports', REPORTS);
  const r = await faulty('scope', `--himmel-scope --optional ${quoted(guard)}`);
  assert.equal(r.status, 2, JSON.stringify(r));
  assert.match(r.stderr, /DENY reports\.sh \(the question whether this is a himmel project failed\)/);
});
const NO_VERDICT = (code) => `himmel: The checks ended without an answer (code ${code}), so this call was not run. Wait a minute and try once more, then tell the chief. A person sees with \`node --version\` in a terminal whether Node starts.\n`;
const SHELLS = ['sh', 'dash', 'bash'].filter((sh) => spawnSync(sh, ['-c', 'exit 0']).status === 0);
const launched = (sh, plugin, words) => `${sh} "${plugin}/hooks/run-node.sh" "${plugin}/hooks/run-hook-with-bash.js" --chain --entry-timeout-s=120 --each ${words}`;
test('no verdict: a runner killed by SIGKILL refuses the call, through the real entry', async () => {
  const dir = freshDir();
  const t = stubTree(dir, PRE, (m) => (m.name === PRE.members[0].name ? 'cat >/dev/null; kill -9 $PPID' : silent()));
  const r = await run(PRE.command(), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t });
  assert.deepEqual([r.status, r.stdout], [2, ''], JSON.stringify(r));
  assert.ok(r.stderr.endsWith(NO_VERDICT(137)), r.stderr);
});
test('no verdict: a node that dies at start refuses the call, whatever its end', async () => {
  const passed = await Promise.all([['exit 0', 0], ['exit 2', 2], ['exit 1', 1], ['exit 9', 9], ['exit 127', 127], ['exit 255', 255], ['kill -ABRT $$', 134], ['kill -SEGV $$', 139], ['kill -KILL $$', 137]].map(async ([body, code]) => {
    const dir = freshDir();
    const t = stubTree(dir, PRE, say);
    const node = put(join(dir, 'bin/node'), `#!/bin/sh\n${body}\n`, 0o755);
    put(join(t.plugin, 'hooks/resolve-node.sh'), `resolve_node() { printf '%s\\n' '${node}'; }\n`);
    const r = await run(PRE.command(), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t });
    return r.status === 2 && r.stdout === '' && r.stderr.endsWith(NO_VERDICT(code)) ? null : `${body}: ${JSON.stringify(r)}`;
  }));
  assert.deepEqual(passed.filter(Boolean), []);
});
test('no verdict: the shell in front passes the call, the verdict and the text on unchanged', async () => {
  const guard = script(TABLE_DIR, 'reads', 'grep -q "say no" || exit 0\necho "it says no" >&2\nexit 2');
  for (const sh of SHELLS) {
    for (const [command, status, stderr] of [['say no', 2, 'it says no\n'], ['ls', 0, '']]) {
      const r = await run(launched(sh, join(ROOT, PLUGIN), quoted(guard)), payloadOf('PreToolUse', TABLE_DIR, command), { dir: TABLE_DIR });
      assert.deepEqual([r.status, r.stdout, r.stderr], [status, '', stderr], sh);
    }
  }
});
test('no verdict: the runner answers the shell in front with codes of its own, a direct start with 0 and 2, and no guard sees the difference', async () => {
  const sees = script(TABLE_DIR, 'sees', 'cat >/dev/null\necho "${RUN_NODE_VERDICT-unset}" >&2');
  const words = (guard) => `--chain --entry-timeout-s=120 --each ${quoted(guard)}`;
  const own = { RUN_NODE_VERDICT: '1' };
  const passed = await Promise.all([direct(words(sees), { env: own }), direct(words(sees)), direct(words(REFUSES), { env: own }), direct(words(REFUSES))]);
  assert.deepEqual(passed.map((r) => r.status), [90, 0, 92, 2]);
  assert.deepEqual(passed.slice(0, 2).map((r) => r.stderr), ['unset\n', 'unset\n']);
});
test('before: a session without a verified record says so once, on both streams, as an entry of its own does', async () => {
  const member = PRE.members.find((m) => m.name === 'block-docker-privesc');
  const [lone, chained] = await Promise.all([loneCommand(OPS, 'PreToolUse', member), PRE.command([member])].map(async (command) => {
    const dir = freshDir();
    const t = stubTree(dir, PRE, silent);
    put(join(dir, 'integrity/chain-test.recorder'), 'failed');
    const call = async () => seen(await run(command, { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t }), dir);
    return [await call(), await call()];
  }));
  assert.match(lone[0].stderr, /ran UNVERIFIED/);
  assert.match(jsonOf(lone[0].stdout).systemMessage, /ran UNVERIFIED/);
  assert.deepEqual(lone[1], { status: 0, stdout: '', stderr: '' });
  assert.deepEqual(chained, lone);
});
const STOPS = ['TERM', 'INT', 'HUP', 'QUIT', 'ABRT', 'ALRM', 'USR1', 'USR2', 'XCPU', 'VTALRM'];
test('no verdict: a stop of the shell in front refuses and leaves no child', async () => {
  await Promise.all(SHELLS.flatMap((sh) => STOPS.map(async (signal) => {
    const dir = freshDir();
    const guard = script(dir, 'hangs', `cat >/dev/null\n${HELD}\nkill -${signal} "$(cat "$TMPDIR/shell.pid")"\nwait`);
    const r = await run(`echo $$ > "$TMPDIR/shell.pid"; exec ${launched(sh, join(ROOT, PLUGIN), quoted(guard))}`, payloadOf('PreToolUse', dir, 'ls'), { dir });
    assert.deepEqual([r.status, r.stderr], [2, 'run-hook-with-bash: the runner failed: it got SIGTERM; failing closed\n'], `${sh} ${signal}`);
    assert.ok(await gone(dir), `${sh} ${signal}: its child is left`);
  })));
});
test('no verdict: a stop before the shell in front knows its runner refuses and leaves no guard', async () => {
  const line = '        _pid=$!\n';
  const launcher = readFileSync(join(ROOT, PLUGIN, 'hooks/run-node.sh'), 'utf8');
  assert.equal(launcher.split(line).length, 2);
  await Promise.all(SHELLS.map(async (sh) => {
    const dir = freshDir();
    const hooks = join(dir, 'plugin/hooks');
    cpSync(join(ROOT, PLUGIN, 'hooks'), hooks, { recursive: true });
    put(join(hooks, 'run-node.sh'), launcher.replace(line, () => `        until [ -e "$TMPDIR/left.pid" ]; do sleep 0.1; done; kill -TERM $$\n${line}`));
    const guard = script(dir, 'hangs', 'cat >/dev/null\nsleep 100 & echo $! > "$TMPDIR/new.pid"; mv "$TMPDIR/new.pid" "$TMPDIR/left.pid"\nwait');
    const r = await run(`exec ${launched(sh, join(dir, 'plugin'), quoted(guard))}`, payloadOf('PreToolUse', dir, 'ls'), { dir });
    assert.equal(r.status, 2, `${sh}: ${JSON.stringify(r)}`);
    assert.ok(await gone(dir), `${sh}: its child is left`);
  }));
});
const OUTPUT_ENDS = [['closed, no stop', true, null], ['closed, then TERM', true, 'SIGTERM'], ['closed, then INT', true, 'SIGINT'], ['closed, then HUP', true, 'SIGHUP'], ['closed, then QUIT', true, 'SIGQUIT'], ['open, then TERM', false, 'SIGTERM'], ['open, then QUIT', false, 'SIGQUIT'], ['open, then USR1', false, 'SIGUSR1'], ['open, then ALRM', false, 'SIGALRM'], ['open, no stop', false, null]];
const alive = (path) => {
  try { return process.kill(Number(readFileSync(path, 'utf8')), 0); } catch { return false; }
};
const soon = async (is) => {
  for (let i = 0; i < 200; i += 1) {
    if (is()) return true;
    await new Promise((r) => setTimeout(r, 50));
  }
  return is();
};
async function cutOff(command, payload, { dir, env, close, signal, ready, alone }) {
  const child = spawn('/bin/sh', ['-c', command], {
    cwd: payload.cwd, detached: true,
    env: { PATH: process.env.PATH, HOME: join(dir, 'home'), TMPDIR: join(dir, 'tmp'), LC_ALL: 'C', HIMMEL_REPO: ROOT, HIMMEL_HOOK_INTEGRITY_DIR: join(dir, 'integrity'), GIT_CONFIG_NOSYSTEM: '1', ...env },
  });
  const ended = new Promise((done) => child.on('exit', (status, by) => done(by ?? status)));
  for (const stream of [child.stdout, child.stderr]) stream.resume();
  child.stdin.on('error', () => {});
  child.stdin.end(JSON.stringify(payload));
  assert.ok(await soon(ready), 'the guard started');
  if (close) {
    await Promise.all([child.stdout, child.stderr].map((stream) => new Promise((done) => {
      stream.once('close', done);
      stream.destroy();
    })));
  }
  writeFileSync(join(dir, 'tmp/closed'), '');
  if (signal) process.kill(alone ? child.pid : -child.pid, signal);
  const end = await ended;
  if (alone) try { process.kill(-child.pid, 'SIGKILL'); } catch {}
  return end;
}
for (const place of ['running', 'waiting']) {
  test(`no verdict: a refusal still ends with 2 when nobody reads the output any more, and a stop leaves no guard: ${place}`, async () => {
    const passed = await Promise.all(SHELLS.flatMap((sh) => OUTPUT_ENDS.map(async ([how, close, signal]) => {
      const dir = freshDir();
      const pid = join(dir, 'tmp/guard.pid');
      const body = (end) => `cat >/dev/null\necho $$ > "$TMPDIR/new.pid"; mv "$TMPDIR/new.pid" "$TMPDIR/guard.pid"\n${signal ? 'sleep 60' : 'until [ -e "$TMPDIR/closed" ]; do sleep 0.1; done'}\n${end}`;
      const no = 'echo no >&2\nexit 2';
      const guards = place === 'running' ? [script(dir, 'refuses', body(no))] : [script(dir, 'passes', body('exit 0')), script(dir, 'refuses', `cat >/dev/null\n: > "$TMPDIR/second"\n${no}`)];
      const end = await cutOff(`exec ${launched(sh, join(ROOT, PLUGIN), quoted(...guards))}`, payloadOf('PreToolUse', dir, 'ls'), { dir, close, signal, ready: () => existsSync(pid) });
      const faults = [end === 2 ? '' : `it ended with ${end}`, signal && !await soon(() => !alive(pid)) ? 'its guard is left' : '', signal && existsSync(join(dir, 'tmp/second')) ? 'the next guard ran' : ''].filter(Boolean);
      return faults.length ? `${sh}, ${how}: ${faults.join(', ')}` : null;
    })));
    assert.deepEqual(passed.filter(Boolean), []);
  });
}
test('no verdict: a stop while node is still looked up ends with 2', async () => {
  const passed = await Promise.all(SHELLS.flatMap((sh) => OUTPUT_ENDS.filter(([, , signal]) => signal).map(async ([how, close, signal]) => {
    const dir = freshDir();
    const hooks = join(dir, 'plugin/hooks');
    put(join(hooks, 'run-node.sh'), readFileSync(join(ROOT, PLUGIN, 'hooks/run-node.sh'), 'utf8'));
    put(join(hooks, 'resolve-node.sh'), 'resolve_node() { : > "$TMPDIR/looking"; sleep 60; }\n');
    const end = await cutOff(`exec ${launched(sh, join(dir, 'plugin'), quoted(REFUSES))}`, payloadOf('PreToolUse', dir, 'ls'), { dir, close, signal, ready: () => existsSync(join(dir, 'tmp/looking')) });
    return end === 2 ? null : `${sh}, ${how}: it ended with ${end}`;
  })));
  assert.deepEqual(passed.filter(Boolean), []);
});
test('no verdict: a shell in front that is killed, crashes or is stopped at once never ends as a pass, and the entry has the harness refuse such an end', async () => {
  assert.equal(PRE.entry.onFailure, 'block');
  const cases = SHELLS.flatMap((sh) => ['SIGKILL', 'SIGSEGV', 'SIGTERM'].flatMap((signal) => ['at once', 'while a guard runs'].flatMap((when) => [false, true].map((alone) => [sh, signal, when, alone]))));
  const passed = await Promise.all(cases.map(async ([sh, signal, when, alone]) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/guard.pid');
    const guard = script(dir, 'slow', 'cat >/dev/null\necho $$ > "$TMPDIR/guard.pid"\nsleep 60');
    const end = await cutOff(`exec ${launched(sh, join(ROOT, PLUGIN), quoted(guard))}`, payloadOf('PreToolUse', dir, 'ls'), { dir, close: false, signal, alone, ready: () => when === 'at once' || existsSync(pid) });
    return end === 0 ? `${sh}, ${signal} ${when}, ${alone ? 'the shell alone' : 'the whole group'}: it ended with 0` : null;
  }));
  assert.deepEqual(passed.filter(Boolean), []);
});
test('no verdict: a missing launcher never ends as a pass', () => {
  for (const sh of SHELLS) assert.notEqual(spawnSync('/bin/sh', ['-c', `exec ${launched(sh, join(TMP, 'gone'), quoted(PASSES[0]))}`], { input: '{}' }).status, 0, sh);
});
test('no verdict: a pass ends with 0 and with no output or one valid object, so no harness takes it for a failure', async () => {
  const says = (name, body) => script(TABLE_DIR, `pass-${name}`, `cat >/dev/null\n${body}`);
  const notice = says('notice', `printf '%s\\n' '{"systemMessage":"a"}'`);
  const allow = says('allow', `printf '%s\\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"a"}}'`);
  const fails = says('fails', 'echo broke >&2\nexit 7');
  const text = says('text', 'echo plain words');
  for (const guards of [[PASSES[0]], [notice], [allow], [fails], [text], [notice, notice], [fails, notice, allow, text, PASSES[0]]]) {
    const r = await eachOf(guards.map((g) => quoted(g)));
    assert.equal(r.status, 0, r.stderr);
    if (r.stdout.trim()) assert.equal(typeof JSON.parse(r.stdout), 'object');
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
test('no verdict: a runner that is killed still ends with 2 when nobody reads the output any more', async () => {
  const ends = await Promise.all(SHELLS.map(async (sh) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/guard.pid');
    const kills = script(dir, 'kills', 'cat >/dev/null\necho $$ > "$TMPDIR/guard.pid"\nuntil [ -e "$TMPDIR/closed" ]; do sleep 0.1; done\nkill -9 $PPID');
    return cutOff(`exec ${launched(sh, join(ROOT, PLUGIN), quoted(kills))}`, payloadOf('PreToolUse', dir, 'ls'), { dir, close: true, signal: null, ready: () => existsSync(pid) });
  }));
  assert.deepEqual(ends, SHELLS.map(() => 2));
});
test('no verdict: a call that every guard passes in silence ends with 0 when nobody reads the output any more', async () => {
  const ends = await Promise.all(SHELLS.map(async (sh) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/guard.pid');
    const slow = script(dir, 'slow', 'cat >/dev/null\necho $$ > "$TMPDIR/guard.pid"\nuntil [ -e "$TMPDIR/closed" ]; do sleep 0.1; done');
    const command = `exec ${launched(sh, join(ROOT, PLUGIN), quoted(slow, PASSES[0]))}`;
    return cutOff(command, payloadOf('PreToolUse', dir, 'ls'), { dir, close: true, signal: null, ready: () => existsSync(pid) });
  }));
  assert.deepEqual(ends, SHELLS.map(() => 0));
});
test('no verdict: a stop ends the guard at once, and a guard that hangs unread still ends at its limit', async () => {
  const passed = await Promise.all([['TERM', 'SIGTERM'], ['limit', null]].map(async ([how, signal]) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/left.pid');
    const guard = script(dir, 'hangs', `cat >/dev/null\nsleep 100 & echo $! > "$TMPDIR/new.pid"; mv "$TMPDIR/new.pid" "$TMPDIR/left.pid"\nwait`);
    const command = `exec ${launched('sh', join(ROOT, PLUGIN), `--window-s=8 ${quoted(guard)}`)}`;
    const end = await cutOff(command, payloadOf('PreToolUse', dir, 'ls'), { dir, close: true, signal, ready: () => existsSync(pid) });
    const left = !await gone(dir);
    return !left && end === 2 ? null : `${how}: ended with ${end}${left ? ', its child is left' : ''}`;
  }));
  assert.deepEqual(passed.filter(Boolean), []);
});
test('no verdict: a refusal nobody reads ends with 2 in its chain as in its own entry on main', { skip: !OLD_ROOT }, async () => {
  const ends = await Promise.all([[OLD_ROOT, ''], [ROOT, '--chain --entry-timeout-s=120 --each ']].map(async ([root, words]) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/guard.pid');
    const guard = script(dir, 'refuses', 'cat >/dev/null\necho $$ > "$TMPDIR/guard.pid"\nuntil [ -e "$TMPDIR/closed" ]; do sleep 0.1; done\necho no >&2\nexit 2');
    const command = `exec sh "${root}/${PLUGIN}/hooks/run-node.sh" "${root}/${PLUGIN}/hooks/run-hook-with-bash.js" ${words}${quoted(guard)}`;
    return cutOff(command, payloadOf('PreToolUse', dir, 'ls'), { dir, close: true, signal: null, ready: () => existsSync(pid) });
  }));
  assert.deepEqual(ends, [2, 2]);
});
test('no verdict: a guard that fails without a refusal is a notice, and the runner still ends with 0', async () => {
  const r = await eachOf([quoted(script(TABLE_DIR, 'fails', 'cat >/dev/null\necho broke >&2\nexit 7')), quoted(PASSES[0])]);
  assert.deepEqual([r.status, jsonOf(r.stdout), r.stderr], [0, { systemMessage: 'broke' }, '']);
});
test('fault: a runner that is asked to end refuses', async () => {
  for (const signal of STOPS) {
    const r = await eachOf([quoted(script(TABLE_DIR, `ends-${signal}`, `cat >/dev/null\nkill -${signal} $PPID\nsleep 5`)), quoted(PASSES[0])]);
    assert.deepEqual([r.status, r.stderr], [2, `run-hook-with-bash: the runner failed: it got SIG${signal}; failing closed\n`]);
  }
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
