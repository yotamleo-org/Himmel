// Shared by the bash-guard-chain*.test.mjs files; each of them runs in a process of its own, with a TMP of its own.
import { after } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gitClean } from '../lanes/git-clean.mjs';

export const ROOT = realpathSync(join(dirname(fileURLToPath(import.meta.url)), '..', '..'));
export const OLD_ROOT = process.env.GUARD_CHAIN_OLD_ROOT ? realpathSync(process.env.GUARD_CHAIN_OLD_ROOT) : null;
export const PLUGIN = 'marketplace/plugins/himmel-ops';
export const OPS = `${PLUGIN}/hooks/hooks.json`;
export const PROJECT = '.claude/settings.json';
export const TMP = realpathSync(mkdtempSync(join(tmpdir(), 'bash-guard-chain.')));
after(() => rmSync(TMP, { recursive: true, force: true }));
export const entriesOf = (root, file, event) => (JSON.parse(readFileSync(join(root, file), 'utf8')).hooks[event] ?? [])
  .flatMap((g) => g.hooks.map((h) => ({ matcher: g.matcher ?? '*', command: h.command, timeout: h.timeout, onFailure: h.onFailure })));
export const matches = (matcher, tool) => (matcher === '' || matcher === '*' ? true
  : /^[A-Za-z0-9_\-, |]+$/.test(matcher) ? matcher.split(/[|,]/).map((s) => s.trim()).includes(tool) : new RegExp(matcher).test(tool));
export const LAUNCHERS = new Set(['run-node.sh', 'himmel-scope.sh']);
export const scriptsIn = (command) => [...new Set((command.match(/[\w-]+\.(?:sh|mjs)/g) ?? []).filter((s) => !LAUNCHERS.has(s)))];

export function chainOf(file, event) {
  const found = entriesOf(ROOT, file, event).filter((e) => e.command.includes(' --each '));
  assert.equal(found.length, 1, `${file} ${event}: one shell-command chain`);
  const [entry] = found;
  const head = entry.command.slice(0, entry.command.indexOf(' --each ') + 8);
  const body = entry.command.slice(head.length).split('; else ')[0];
  const members = [...body.matchAll(/((?:--window-s=\d+ |--himmel-scope |--optional |--fail-closed-when "[^"]+" )*)"([^"]+)"/g)]
    .map(([text, options, path]) => ({ text, options, path, name: basename(path, '.sh') }));
  return { entry, members, command: (some = members) => `${head}${some.map((m) => m.text).join(' ')}` };
}
export const PRE = chainOf(OPS, 'PreToolUse');
export const LAUNCH = 'command -p sh "${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"';
export function loneCommand(file, event, member) {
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
export let runs = 0;
export async function run(command, payload, { env = {}, project = ROOT, plugin = join(ROOT, PLUGIN), dir, share = 1, input = JSON.stringify(payload) }) {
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
export function freshDir() {
  count += 1;
  const dir = join(TMP, `d${String(count).padStart(5, '0')}`);
  for (const d of ['home', 'tmp', 'integrity', 'repo']) mkdirSync(join(dir, d), { recursive: true });
  return dir;
}
export const put = (path, text, mode = 0o644) => {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, text, { mode });
  chmodSync(path, mode);
  return path;
};
export const git = (dir, ...args) => gitClean(['-C', dir, '-c', 'user.email=t@t', '-c', 'user.name=t', ...args], { stdio: 'ignore' });
export const payloadOf = (event, dir, command, more = {}) => ({
  session_id: 'chain-test', cwd: join(dir, 'repo'), hook_event_name: event, tool_name: 'Bash', tool_use_id: 't1', tool_input: { command }, ...more,
});
export const seen = (r, dir) => {
  const clean = (s) => [dir, ...(OLD_ROOT ? [OLD_ROOT] : []), ROOT].reduce((t, p) => t.replaceAll(p, p === dir ? '<dir>' : '<root>'), s)
    .replace(/\d{4}-\d\d-\d\dT[\d:.]+Z/g, '<time>');
  return { status: r.status, stdout: clean(r.stdout), stderr: clean(r.stderr) };
};
export const jsonOf = (text) => {
  try {
    const value = JSON.parse(text);
    return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
};
export function shown(r) {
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
export const refused = (r) => r.status === 2 || (r.status === 0 && /"permissionDecision":"deny"|"decision":"block"/.test(r.stdout));
export const oldSide = OLD_ROOT ? { project: OLD_ROOT, plugin: join(OLD_ROOT, PLUGIN), repo: { HIMMEL_REPO: OLD_ROOT } } : { repo: {} };

export const words = (...w) => w.join(' ');
export function stubTree(dir, chain, body, scope = 'himmel') {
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
export const say = (m) => `cat >/dev/null; echo "stub ${m.name} speaks" >&2; exit 2`;
export const json = (o) => `printf '%s\\n' '${JSON.stringify(o)}'`;
export const ctxOf = (event, text) => ({ hookSpecificOutput: { hookEventName: event, additionalContext: text } });
export const LEFT = 'sleep 4 &';
export const refusal = (reason) => ({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', ...reason } });
export const windowed = (members, name, s) => members.map((m) => (m.name === name ? { ...m, text: `--window-s=${s} ${m.text.replace(/--window-s=\d+ /, '')}` } : m));
export const silent = () => 'cat >/dev/null';
export const RUNNER = join(ROOT, 'scripts/hooks/run-hook-with-bash.js');
export const TABLE_DIR = freshDir();
export const script = (dir, name, body) => put(join(dir, `${name}.sh`), `#!/usr/bin/env bash\n${body}\n`, 0o755);
export const PASSES = [1, 2].map((n) => script(TABLE_DIR, `passes-${n}`, 'cat >/dev/null'));
export const REFUSES = script(TABLE_DIR, 'refuses', 'cat >/dev/null\necho the next one refuses >&2\nexit 2');
export const quoted = (...paths) => paths.map((p) => `"${p}"`).join(' ');
export const direct = (words, { env = {}, late = false } = {}) => run(`node "${RUNNER}" ${words}`, payloadOf('PreToolUse', TABLE_DIR, 'ls'), { dir: TABLE_DIR, env, share: late ? 0.125 : 1 });
export const eachOf = (members, late) => direct(`--chain --entry-timeout-s=120 --each ${members.join(' ')}`, { late });
export const HELD = 'sleep 100 & echo $! > "$TMPDIR/left.pid";';
export const gone = async (dir) => {
  const pid = Number(readFileSync(join(dir, 'tmp/left.pid'), 'utf8'));
  for (let i = 0; i < 100; i += 1) {
    try { process.kill(pid, 0); } catch { return true; }
    await new Promise((r) => setTimeout(r, 100));
  }
  process.kill(pid, 'SIGKILL');
  return false;
};
