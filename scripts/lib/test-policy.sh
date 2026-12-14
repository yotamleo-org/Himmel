#!/usr/bin/env bash
# Promise: only operator policy can relax workflow guards, and no policy can relax a hard guard.
set -uo pipefail
lib=$(cd "$(dirname "$0")" && pwd) || exit 1
tmp=$(mktemp -d "${TMPDIR:-/tmp}/policy.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_DIR="$tmp/other"
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$HOME/.himmel" "$tmp/other" "$tmp/main/.himmel" || exit 1
cfg="$HOME/.himmel/config.json"
project="$tmp/main/.himmel/project.conf"
git -C "$tmp/main" init -q || exit 1
git -C "$tmp/main" -c user.email=t@t -c user.name=t commit -qm init --allow-empty || exit 1
git -C "$tmp/main" worktree add -q --detach "$tmp/wt" || exit 1
cd "$tmp/wt" || exit 1
mkdir .himmel || exit 1
check() {
    local want=$1 got reader
    shift
    for reader in bash node; do
        if [ "$reader" = bash ]; then got=$(bash "$lib/policy.sh" "$@") || exit 1
        else got=$(node "$lib/policy.mjs" "$@") || exit 1; fi
        [ "$got" = "$want" ] || { echo "FAIL $reader $* got $got, want $want"; exit 1; }
    done
    echo "PASS $* -> $want"
}
printf '%s\n' '{"policy":{"guards":{"require-quiet-run":"off"}},"features":{"dark":true}}' > "$tmp/other/config.json" || exit 1
check enforce guard require-quiet-run
check false feature dark
printf '%s\n' '{"policy":{"guards":{"agy-manage-task-input":"enforce","guard-chief-dispatch":"warn"}}}' > "$cfg" || exit 1
check enforce guard antigravity_orchestration
check off guard agy-native-orchestration
rc=0
bash "$lib/workflow-guards.sh" enabled chief_dispatch 2>"$tmp/warn" || rc=$?
[ "$rc" = 1 ] && grep -q 'warn.*chief_dispatch' "$tmp/warn" || exit 1
printf '%s\n' '{"policy":{"workflowGuards":{"chief_dispatch":false}}}' > "$tmp/other/config.json" || exit 1
printf '%s\n' '{"policy":{"workflowGuards":{"chief_dispatch":true}}}' > "$cfg" || exit 1
bash "$lib/workflow-guards.sh" enabled chief_dispatch || exit 1
printf '%s\n' '{"features":{"dark":true}}' > "$tmp/other/config.json" || exit 1
printf '%s\n' '{"policy":{"guards":{"block-read-secrets":"off","guard-t3-thread-tools":"warn","unknown":"off","require-quiet-run":"warn"},"limits":{"worktreeCeiling":0,"fleetCap":0,"subagentCaps":{"spawnDepth":1}}},"features":{"dark":true}}' > "$cfg" || exit 1
check enforce guard block-read-secrets
check enforce guard guard-t3-thread-tools
check enforce guard unknown
check warn guard require-quiet-run
check 0 limit worktreeCeiling
check 4 limit fleetCap
check 1 limit subagentCaps.spawnDepth
check true feature dark
(
    chmod 111 "$HOME/.himmel" || exit 1
    trap 'chmod 700 "$HOME/.himmel"' EXIT
    check true feature dark
) || exit 1
printf 'policy.guards.require-quiet-run=enforce\n' > .himmel/project.conf || exit 1
printf 'policy.guards.require-quiet-run=off\npolicy.limits.worktreeCeiling=30\npolicy.limits.fleetCap=8\n' > "$project" || exit 1
check warn guard require-quiet-run
check 30 limit worktreeCeiling
check 4 limit fleetCap
printf 'policy.guards.require-quiet-run=enforce\npolicy.limits.fleetCap=2\n' > "$project" || exit 1
check enforce guard require-quiet-run
check 2 limit fleetCap
rm "$project" || exit 1
printf '%s\n' '{"policy":{"limits":{"worktreeCeiling":"0","fleetCap":1.5},"guards":{"require-quiet-run":"bad"}},"features":{"dark":"true"}}' > "$cfg" || exit 1
check enforce guard require-quiet-run
check 100 limit worktreeCeiling
check 4 limit fleetCap
check false feature dark
printf '{bad' > "$cfg" || exit 1
check enforce guard require-quiet-run
check false feature dark
node --input-type=module - "$lib" "$HOME/.himmel" "$tmp/other" <<'JS' || exit 1
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import assert from 'node:assert/strict';
const [lib, dir, replacement] = process.argv.slice(2);
const exists = fs.existsSync;
fs.existsSync = path => path !== '/proc/self/fd' && exists(path);
const { policyFeature } = await import(lib + '/policy.mjs');
const original = fs.lstatSync;
let swapped = false;
fs.lstatSync = (path, ...args) => {
  const stat = original(path, ...args);
  if (!swapped && path === dir) {
    fs.renameSync(dir, dir + '.original');
    fs.renameSync(replacement, dir);
    swapped = true;
  }
  return stat;
};
syncBuiltinESMExports();
assert.equal(policyFeature('dark'), false);
assert.ok(swapped);
fs.renameSync(dir, replacement);
fs.renameSync(dir + '.original', dir);
JS
node --input-type=module - "$lib" "$cfg" "$tmp/other/config.json" <<'JS' || exit 1
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import assert from 'node:assert/strict';
const [lib, file, target] = process.argv.slice(2);
const { policyFeature } = await import(lib + '/policy.mjs');
const original = fs.lstatSync;
let swapped = false;
fs.lstatSync = (path, ...args) => {
  const stat = original(path, ...args);
  if (!swapped && path.endsWith('/config.json')) {
    fs.unlinkSync(file);
    fs.symlinkSync(target, file);
    swapped = true;
  }
  return stat;
};
syncBuiltinESMExports();
assert.equal(policyFeature('dark'), false);
assert.ok(swapped);
JS
rm "$cfg" || exit 1
ln -s "$tmp/other/config.json" "$cfg" || exit 1
check enforce guard require-quiet-run
check false feature dark
rm "$cfg"; rmdir "$HOME/.himmel" || exit 1
ln -s "$tmp/other" "$HOME/.himmel" || exit 1
check enforce guard require-quiet-run
check false feature dark

cd "$lib/../.." || exit 1
node --input-type=module - <<'JS' || exit 1
import { guardMode } from './scripts/lib/policy.mjs';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { EXPECTED_HOOKS } from './scripts/hooks/wire-plugin-hook-bash.mjs';
import { EXPECTED_SCRIPT_ORDER } from './scripts/hooks/wire-hook-bash.mjs';
import runner from './scripts/hooks/run-hook-with-bash.js';
assert.equal(guardMode('block-read-secrets'), 'enforce');
const { guards } = JSON.parse(readFileSync('scripts/guardrails/guards.json'));
const ids = new Set(guards.map(g => g.id));
assert.equal(ids.size, guards.length);
for (const g of guards) {
  assert.ok(['guard', 'observer', 'watchdog', 'approver'].includes(g.role), g.id);
  assert.ok(g.harnesses.length && Array.isArray(g.envBypass), g.id);
  assert.ok(g.allowedModes.includes(g.defaultMode), g.id);
  if (g.tier === 'hard') assert.deepEqual(g.allowedModes, ['enforce'], g.id);
  else assert.equal(g.tier, 'workflow');
  if (g.script) assert.equal(g.mustRun, runner.MUST_RUN_CHAIN_MEMBERS.has(g.script), g.id);
}
for (const script of [...EXPECTED_SCRIPT_ORDER, ...EXPECTED_HOOKS.map(h => h.script), ...runner.MUST_RUN_CHAIN_MEMBERS]) {
  assert.ok(guards.some(g => g.script === script), script);
}
for (const id of ['agy-native-orchestration', 'agy-manage-task-input', 'agy-git-containment', 't3-non-fresh-bound-interval']) assert.ok(ids.has(id), id);
JS
echo "PASS registry covers both wirers and the runner"
