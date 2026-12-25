// Shared by the bash-guard-chain*.test.mjs files; each of them runs in a process of its own, with a TMP of its own.
import { after, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gitClean } from '../../lanes/git-clean.mjs';

export const ROOT = realpathSync(join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..'));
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
export const REASONS = { 'with a reason': 'it says no', 'without a reason': undefined, 'with an empty reason': '' };
export const OUTPUTS = [
  ['no output', ''],
  ['a text', 'echo aside'],
  ['broken JSON', "echo '{\"decision\":\"block\",}'"],
  ['an allow', json({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })],
  ['a context', json(ctxOf('PreToolUse', 'x context'))],
  ['a mark and an allow, cannot be passed on', `printf '\\357\\273\\277'; ${json({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })}`],
  ...Object.entries(REASONS).flatMap(([how, reason]) => [['deny', refusal({ permissionDecisionReason: reason })], ['block', { decision: 'block', reason }]]
    .flatMap(([word, answer]) => [[`${word} ${how}`, json(answer)], ...(reason ? [[`a mark and ${word} ${how}`, `printf '\\357\\273\\277'; ${json(answer)}`]] : [])])),
];
export const NO = { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: 'it says no' };
OUTPUTS.push(...[
  ['deny with a reason, no event name', { hookSpecificOutput: { ...NO, hookEventName: undefined } }],
  ['deny with a reason, the name of another event', { hookSpecificOutput: { ...NO, hookEventName: 'PostToolUse' } }],
  ['deny with a reason, an unknown field beside it', { note: 1, hookSpecificOutput: NO }],
  ['deny with a reason, an unknown field inside', { hookSpecificOutput: { ...NO, note: 1 } }],
  ['deny with a number for a text', { hookSpecificOutput: { ...NO, permissionDecisionReason: 7 } }],
  ['block with a reason, an allow beside it', { decision: 'block', reason: 'it says no', hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } }],
].map(([output, o]) => [output, json(o)]), ['deny with a reason, a mark behind it', `${json({ hookSpecificOutput: NO })}; printf '\\357\\273\\277'`]);
export const raw = (text) => `printf '%s\\n' '${text}'`;
export const NOT_CARRIED = 'cannot be passed on';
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
export const EXITS = [['exit 0', 'exit 0'], ['exit 1', 'exit 1'], ['exit 2', 'exit 2'], ['exit 3', 'exit 3'], ['SIGTERM', 'kill -TERM $$; sleep 9'], ['SIGKILL', 'kill -9 $$; sleep 9'],
  ['a child holds the output, exit 0', 'exit 0', 'sleep 9 &'], ['a child holds the output, exit 2', 'exit 2', 'sleep 9 &'], ['a child holds the output, SIGKILL', 'kill -9 $$; sleep 9', 'sleep 9 &']];
export const CASES = EXITS.flatMap(([exit, end, first = '']) => OUTPUTS.flatMap(([output, out]) => ['', 'echo unrelated >&2'].map((text) => ({
  label: `${exit}, ${output}${text ? ', a text on stderr' : ''}`, body: ['cat >/dev/null', first && `{ ${first} }`, out, text, end].filter(Boolean).join('\n'), late: Boolean(first), reason: /with a reason/.test(output),
}))));
export const strictJson = (text) => {
  try { return JSON.parse(text); } catch { return null; }
};
export const saysNo = (o) => (o?.decision === 'block' ? { reason: o.reason } : o?.hookSpecificOutput?.permissionDecision === 'deny' ? { reason: o.hookSpecificOutput.permissionDecisionReason } : null);
export const denies = (r) => r.status === 2 || Boolean(saysNo(strictJson(r.stdout.trim())));
export const stops = (r) => strictJson(r.stdout.trim())?.continue === false;
export const claudeRefuses = (r) => denies(r) || stops(r);
export const plainNo = (o) => {
  const { hookEventName, permissionDecision, permissionDecisionReason: why, ...more } = o?.hookSpecificOutput ?? {};
  const keys = Object.keys(o ?? {}).filter((k) => k !== 'systemMessage').join();
  const said = keys === 'decision,reason' && o.decision === 'block' ? o.reason
    : keys === 'hookSpecificOutput' && hookEventName === 'PreToolUse' && permissionDecision === 'deny' && Object.keys(more).length === 0 ? why : null;
  return typeof said === 'string' && Boolean(said.trim());
};
export const claudeRefusesForSure = (r) => {
  const text = r.stdout.trim();
  return text.startsWith('{') ? plainNo(strictJson(text)) || stops(r) : r.status === 2;
};
export const claudeAllows = (r) => {
  const specific = strictJson(r.stdout.trim())?.hookSpecificOutput;
  return r.status !== 2 && specific?.permissionDecision === 'allow' && specific.hookEventName === 'PreToolUse';
};
export const CODEX = `import base64, json, sys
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
export function asCodex(results) {
  const r = spawnSync('python3', ['-I', '-c', CODEX], { input: JSON.stringify(results.map((one) => one.raw)), encoding: 'utf8', maxBuffer: 1 << 26 });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout).map(([refuses, readable, allows]) => ({ refuses, readable, allows }));
}

export const RUNNER = join(ROOT, 'scripts/hooks/run-hook-with-bash.js');
export const TABLE_DIR = freshDir();
export const script = (dir, name, body) => put(join(dir, `${name}.sh`), `#!/usr/bin/env bash\n${body}\n`, 0o755);
export const PASSES = [1, 2].map((n) => script(TABLE_DIR, `passes-${n}`, 'cat >/dev/null'));
export const REFUSES = script(TABLE_DIR, 'refuses', 'cat >/dev/null\necho the next one refuses >&2\nexit 2');
export const quoted = (...paths) => paths.map((p) => `"${p}"`).join(' ');
export const direct = (words, { env = {}, late = false } = {}) => run(`node "${RUNNER}" ${words}`, payloadOf('PreToolUse', TABLE_DIR, 'ls'), { dir: TABLE_DIR, env, share: late ? 0.125 : 1 });
export const eachOf = (members, late) => direct(`--chain --entry-timeout-s=120 --each ${members.join(' ')}`, { late });
export const PLACES = {
  first: (x) => [x, quoted(...PASSES)],
  middle: (x) => [quoted(PASSES[0]), x, quoted(PASSES[1])],
  last: (x) => [quoted(...PASSES), x],
  'before a guard that refuses': (x) => [x, quoted(REFUSES)],
};
export function exitTables(wanted) {
  for (const [exit] of EXITS.filter(([end]) => wanted(end))) {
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
}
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
