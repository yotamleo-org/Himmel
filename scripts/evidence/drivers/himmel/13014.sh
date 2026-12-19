#!/usr/bin/env bash
# evidence: Hook listing reads canonical short PreToolUse chains from disk and Git independently, rejects invalid launchers and never runs project code.
# not-shown: live hook execution and rollout of the short commands
# mutate: marketplace/plugins/himmel-guard/hooks/lib/chain-launchers.cjs:67
set -Euo pipefail
trap 'echo "fixture failed at line $LINENO" >&2; exit 2' ERR

cd "${EVIDENCE_REPO:-.}" || exit 2
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE
. scripts/lib/prim.sh || exit 2
project=$(tmpdir) || exit 2
project=$(cd "$project" && pwd -P)
trap 'rm -rf "$project"' EXIT
export HOME="$project" CLAUDE_PROJECT_DIR="$project"
git -C "$project" init -q
mkdir -p "$project/.claude" "$project/scripts/hooks"
root="\$CLAUDE_PROJECT_DIR"
cat > "$project/.claude/settings.json" <<JSON
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"command -p sh \"${root}/scripts/hooks/chain-pre-bash.sh\""}]}]}}
JSON
launcher="$project/scripts/hooks/chain-pre-bash.sh"
cat > "$launcher" <<SH
#!/bin/sh
# chain-pre-bash.sh: the PreToolUse "Bash" hook chain. The wired command only names this
# file, so a refusal shows the guard's reason, not every member path.
# wire-hook-bash.mjs checks this file against EXPECTED_SCRIPT_ORDER; edit both together.
h="${root}/scripts/hooks"
set -- --chain --entry-timeout-s=180 \\
  "\$h/guard-identical-denied-retry.sh" \\
  "\$h/auto-approve-safe-bash.sh"
if [ -f "${root}/scripts/lib/run-node.sh" ]; then
  command -p sh "${root}/scripts/lib/run-node.sh" "\$h/run-hook-with-bash.js" "\$@"
else
  node "\$h/run-hook-with-bash.js" "\$@"
fi
SH
echo 'require("node:fs").writeFileSync(__dirname + "/executed", "")' > "$project/scripts/hooks/run-hook-with-bash.js"
git -C "$project" add .claude scripts
git -C "$project" -c user.name=fixture -c user.email=fixture@example.org commit -qm canonical

node - "$project" <<'JS' || exit $?
const fs = require('node:fs');
const { runUnwire } = require('./scripts/himmelctl/lib/install-engine.js');
const projectPath = process.argv[2];
const settings = projectPath + '/.claude/settings.json';
const launcher = projectPath + '/scripts/hooks/chain-pre-bash.sh';
const list = () => runUnwire({ repoRoot: process.cwd(), projectPath, refs: ['HEAD'], worktrees: [] }, { list: true });
function fail(reason) {
  console.log('EVIDENCE-CLAIM fails: ' + reason);
  process.exit(1);
}
function checkExecution() {
  if (fs.existsSync(projectPath + '/scripts/hooks/executed')) fail('project code ran');
}
function reject(reason, pattern) {
  try {
    list();
  } catch (error) {
    checkExecution();
    if (!pattern.test(error.message)) throw error;
    console.log('Rejected ' + reason);
    return;
  }
  fail('accepted ' + reason);
}

const disk = fs.readFileSync(launcher, 'utf8').replace('auto-approve-safe-bash', 'block-edit-on-main');
fs.writeFileSync(launcher, disk);
const rows = list().filter(row => row.kind === 'hook');
checkExecution();
for (const [where, key] of [[settings, 'block-edit-on-main'], ['HEAD:.claude/settings.json', 'auto-approve-safe-bash']]) {
  const found = rows.filter(row => row.where === where).map(row => row.key);
  const source = where === settings ? 'Working tree' : 'Git HEAD';
  console.log(source + ' found [' + found.join(', ') + ']');
  if (found.length !== 1 || found[0] !== key) fail('wrong launcher inventory for ' + key);
}
fs.appendFileSync(launcher, 'touch "$h/executed"\n');
reject('altered launcher', /differs from the form/);
fs.unlinkSync(launcher);
reject('missing launcher', /not readable/);
fs.writeFileSync(launcher, disk);
fs.writeFileSync(settings, fs.readFileSync(settings, 'utf8').replace('"Bash"', '"Read|Grep"'));
reject('wrong matcher', /not the launcher for Read\|Grep/);
console.log('EVIDENCE-CLAIM holds');
JS
