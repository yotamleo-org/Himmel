#!/usr/bin/env bash
# evidence: the 17 himmel-ops guards before one shell command start in one process: one chain runs them all in the listed order, a refusal comes through unchanged, and a refusal in a form a harness could drop still blocks with exit 2 and its text.
# verify: feature
# mutate: marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js::runEach(each, entryTimeoutS).then((code) => { process.exitCode = verdict[code]; });
set -uo pipefail
# not-shown: the real refusing case of each guard against its old entry (bash-guard-chain.test.mjs), the processor time on a station, and Claude Code itself starting the entries (https://code.claude.com/docs/en/hooks)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
T="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$T"' EXIT

cat > "$T/drive.mjs" <<'JS'
import { spawnSync } from 'node:child_process';
import { chmodSync, cpSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';

const [root, T] = process.argv.slice(2);
const fail = (why) => { console.log(`WRONG: ${why}`); process.exit(1); };
const OPS = 'marketplace/plugins/himmel-ops/hooks';
const on = (matcher) => matcher === '*' || (/^[\w|]+$/.test(matcher) ? matcher.split('|').includes('Bash') : new RegExp(matcher).test('Bash'));
const hooks = JSON.parse(readFileSync(join(root, OPS, 'hooks.json'), 'utf8')).hooks.PreToolUse.filter((g) => on(g.matcher ?? '*')).flatMap((g) => g.hooks);
console.log(`${hooks.length} entry before a shell command`);
if (hooks.length !== 1) fail('the guards start in more than one process');

const [hook] = hooks;
const dir = join(T, 'before');
const project = join(dir, 'project');
const plugin = join(dir, 'plugin');
mkdirSync(join(project, 'scripts/hooks'), { recursive: true });
mkdirSync(join(project, 'scripts/lib'), { recursive: true });
cpSync(join(root, OPS), join(plugin, 'hooks'), { recursive: true });
for (const f of ['run-hook-with-bash.js', 'hook-integrity.js']) cpSync(join(root, 'scripts/hooks', f), join(project, 'scripts/hooks', f));
cpSync(join(root, 'scripts/hooks/lib'), join(project, 'scripts/hooks/lib'), { recursive: true });
spawnSync('git', ['init', '-q', project]);
const body = hook.command.split(' --each ')[1];
const members = [...body.matchAll(/"(\$[^"]+\.sh)"/g)].map((m) => m[1]);
const write = (path, text) => {
  const at = path.replace('$CLAUDE_PROJECT_DIR', project).replace('${CLAUDE_PLUGIN_ROOT}', plugin);
  writeFileSync(at, `#!/usr/bin/env bash\ncat > /dev/null\n${text}\n`);
  chmodSync(at, 0o755);
};
const run = () => spawnSync('/bin/sh', ['-c', hook.command], {
  cwd: project, encoding: 'utf8', input: JSON.stringify({ session_id: 's', hook_event_name: 'PreToolUse', cwd: project, tool_name: 'Bash', tool_input: { command: 'ls' } }),
  env: { PATH: process.env.PATH, HOME: dir, TMPDIR: T, HIMMEL_REPO: project, CLAUDE_PROJECT_DIR: project, CLAUDE_PLUGIN_ROOT: plugin, HIMMEL_HOOK_INTEGRITY_DIR: join(dir, 'integrity') },
});
const name = (path) => basename(path, '.sh');
writeFileSync(join(dir, 'order'), '');
for (const path of members) write(path, `echo ${name(path)} >> "${dir}/order"`);
const open = run();
const order = readFileSync(join(dir, 'order'), 'utf8').split('\n').filter(Boolean);
if (open.status !== 0 || order.join() !== members.map(name).join() || members.length !== 17) fail(`${order.length} of ${members.length} guards ran, status ${open.status} ${open.stderr.trim()}`);
console.log(`${order.length} guards ran in order, the call goes on`);
write(members.at(-1), `echo "${name(members.at(-1))}: no" >&2\nexit 2`);
const shut = run();
if (shut.status !== 2 || shut.stderr !== `${name(members.at(-1))}: no\n`) fail(`the last guard's refusal is lost: ${shut.status} ${shut.stderr}`);
console.log(`a refusal of ${name(members.at(-1))} comes through unchanged`);
const deny = { note: 1, hookSpecificOutput: { permissionDecision: 'deny', permissionDecisionReason: 'odd no' } };
write(members[0], `printf '%s\\n' '${JSON.stringify(deny)}'`);
const odd = run();
if (odd.status !== 2 || odd.stderr !== 'odd no\n') fail(`a refusal with unknown fields is lost: ${odd.status} ${odd.stderr}`);
console.log(`a refusal of ${name(members[0])} with unknown fields still blocks`);
JS
node "$T/drive.mjs" "$PWD" "$T" || fail "the guards do not start in one process, or one of them is lost"
echo "EVIDENCE-CLAIM holds"
