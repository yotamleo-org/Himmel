#!/usr/bin/env bash
# Promise: only operator policy can relax workflow guards, and no policy can relax a hard guard.
set -uo pipefail
lib=$(cd "$(dirname "$0")" && pwd) || exit 1
tmp=$(mktemp -d -t policy.XXXXXX) || exit 1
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
printf '%s\n' '{"policy":{"guards":{"guard-worker-wakeup":"enforce"}},"features":{"dark":true}}' > "$tmp/other/config.json" || exit 1
check off guard guard-worker-wakeup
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
printf '%s\n' '{"policy":{"guards":{"block-read-secrets":"off","guard-t3-thread-tools":"warn","unknown":"off","guard-worker-wakeup":"warn"},"limits":{"worktreeCeiling":0,"fleetCap":0,"subagentCaps":{"spawnDepth":1}}},"features":{"dark":true}}' > "$cfg" || exit 1
check enforce guard block-read-secrets
check enforce guard guard-t3-thread-tools
check enforce guard unknown
check warn guard guard-worker-wakeup
check 0 limit worktreeCeiling
check 4 limit fleetCap
check 1 limit subagentCaps.spawnDepth
check true feature dark
(
    chmod 111 "$HOME/.himmel" || exit 1
    trap 'chmod 700 "$HOME/.himmel"' EXIT
    check true feature dark
) || exit 1
printf 'policy.guards.guard-worker-wakeup=enforce\n' > .himmel/project.conf || exit 1
printf 'policy.guards.guard-worker-wakeup=off\npolicy.limits.worktreeCeiling=30\npolicy.limits.fleetCap=8\n' > "$project" || exit 1
check warn guard guard-worker-wakeup
check 30 limit worktreeCeiling
check 4 limit fleetCap
printf 'policy.guards.guard-worker-wakeup=enforce\npolicy.limits.fleetCap=2\n' > "$project" || exit 1
check enforce guard guard-worker-wakeup
check 2 limit fleetCap
rm "$project" || exit 1
printf '%s\n' '{"policy":{"limits":{"worktreeCeiling":"0","fleetCap":1.5},"guards":{"guard-worker-wakeup":"bad"}},"features":{"dark":"true"}}' > "$cfg" || exit 1
check enforce guard guard-worker-wakeup
check 100 limit worktreeCeiling
check 4 limit fleetCap
check false feature dark
printf '{bad' > "$cfg" || exit 1
check enforce guard guard-worker-wakeup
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
check enforce guard guard-worker-wakeup
check false feature dark
rm "$cfg"; rmdir "$HOME/.himmel" || exit 1
ln -s "$tmp/other" "$HOME/.himmel" || exit 1
check enforce guard guard-worker-wakeup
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
for (const script of [...EXPECTED_SCRIPT_ORDER, ...EXPECTED_HOOKS.flatMap(h => h.each ?? [h]).map(h => h.script), ...runner.MUST_RUN_CHAIN_MEMBERS]) {
  assert.ok(guards.some(g => g.script === script), script);
}
for (const id of ['agy-native-orchestration', 'agy-manage-task-input', 'agy-git-containment', 't3-non-fresh-bound-interval']) assert.ok(ids.has(id), id);
JS
echo "PASS registry covers both wirers and the runner"

export HOME="$tmp/v-home"
vcfg="$HOME/.himmel/config.json"
mkdir -p "$HOME/.himmel" "$tmp/v-repo/.himmel" || exit 1
git -C "$tmp/v-repo" init -q || exit 1
cd "$tmp/v-repo" || exit 1
node --input-type=module - "$lib" "$vcfg" "$tmp/v-repo/.himmel/project.conf" <<'JS' || exit 1
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { writeFileSync, rmSync } from 'node:fs';
import { userInfo } from 'node:os';
const [lib, cfg, project] = process.argv.slice(2);
const { guardMode, policyLimit, policyFeature, explain, limitName } = await import(lib + '/policy.mjs');
const cli = (...args) => spawnSync(process.execPath, [lib + '/policy.mjs', ...args], { encoding: 'utf8' });

const docs = [
  {},
  { policy: { guards: { 'guard-worker-wakeup': 'off', 'block-read-secrets': 'off', 'guard-chief-dispatch': 'warn' } } },
  { policy: { guards: { 'guard-worker-wakeup': 'bad' }, workflowGuards: { chief_dispatch: true }, limits: { fleetCap: 9, worktreeCeiling: 0, subagentCaps: { spawnDepth: 1 } } }, features: { dark: true } },
  { policy: { limits: { fleetCap: 1.5 } }, features: { dark: 'true' } },
];
const guards = ['guard-worker-wakeup', 'block-read-secrets', 'guard-chief-dispatch', 'chief_dispatch', 'subagent_park', 'unknown'];
for (const doc of docs) {
  writeFileSync(cfg, JSON.stringify(doc));
  for (const conf of ['', 'policy.guards.guard-worker-wakeup=enforce\npolicy.limits.fleetCap=2\n']) {
    writeFileSync(project, conf);
    for (const id of guards) assert.equal(explain('guard', id).value, guardMode(id), id);
    for (const n of ['fleetCap', 'worktreeCeiling', 'subagentCaps.spawnDepth', 'criticTimeout']) assert.equal(explain('limit', n).value, policyLimit(n), n);
    for (const n of ['dark', 'nope']) assert.equal(explain('feature', n).value, policyFeature(n), n);
  }
}
writeFileSync(cfg, JSON.stringify({ policy: { guards: { 'guard-worker-wakeup': 'off' }, limits: { fleetCap: 9 } }, features: { dark: true } }));
writeFileSync(project, '');
assert.equal(explain('guard', 'guard-worker-wakeup').layer, 'config.json:policy.guards');
assert.equal(explain('limit', 'fleetCap').layer, 'config.json:policy.limits');
assert.equal(explain('limit', 'worktreeCeiling').layer, 'registry-default');
assert.equal(explain('feature', 'dark').layer, 'config.json:features');
writeFileSync(project, 'policy.limits.fleetCap=2\n');
assert.equal(explain('limit', 'fleetCap').layer, 'project.conf');
assert.deepEqual(JSON.parse(cli('explain', 'limit', 'fleetCap').stdout), { value: 2, layer: 'project.conf' });
console.log('PASS explain agrees with the evaluator');

writeFileSync(cfg, JSON.stringify({ policy: { guards: { 'block-git-stash': 'warn' } } }));
writeFileSync(project, '');
assert.deepEqual(explain('guard', 'block-git-stash'), { value: 'enforce', layer: 'error' });
const narrowed = cli('validate', 'guard', 'block-git-stash', '"warn"');
assert.equal(narrowed.status, 1);
assert.match(narrowed.stdout, /allowedModes \[enforce\]/);
console.log('PASS a check that only enforces refuses warn, and a stored warn enforces');

const code = (...args) => cli('validate', ...args).status;
const bad = cli('validate', 'guard', 'block-read-secrets', '"off"');
assert.equal(bad.status, 1);
assert.match(bad.stdout + bad.stderr, /allowedModes/);
assert.equal(code('guard', 'block-read-secrets', '"enforce"'), 0);
assert.equal(code('guard', 'guard-worker-wakeup', '"off"'), 0);
assert.equal(code('guard', 'no-such-id', '"off"'), 1);
assert.equal(code('workflowGuard', 'subagent_park', 'true'), 0);
assert.equal(code('workflowGuard', 'subagent_park', '"true"'), 1);
assert.equal(code('workflowGuard', 'no_such_key', 'true'), 1);
assert.equal(code('limit', 'subagentCaps.spawnDepth', '0'), 1);
for (const retired of ['usageCapThreshold', 'apiMaxConcurrent']) assert.match(cli('validate', 'limit', retired, '1').stdout, /unknown policy limit/, retired);
assert.equal(code('limit', 'fleetCap', '4'), 0);
assert.equal(code('limit', 'no.such', '4'), 1);
assert.equal(limitName('policy.limits.subagentCaps.spawnDepth'), 'subagentCaps.spawnDepth');
console.log('PASS validate admits only what the evaluator reads');

const block = { policy: { guards: { 'guard-worker-wakeup': 'off', 'block-read-secrets': 'off' }, limits: { subagentCaps: { spawnDepth: 0 } } } };
const all = spawnSync(process.execPath, [lib + '/policy.mjs', 'validate-all'], { input: JSON.stringify(block), encoding: 'utf8' });
assert.equal(all.status, 0, all.stderr);
const rows = JSON.parse(all.stdout);
assert.equal(rows.length, 3);
assert.deepEqual(rows.map(r => r.ok), [['guard', 'guard-worker-wakeup', '"off"'], ['guard', 'block-read-secrets', '"off"'], ['limit', 'subagentCaps.spawnDepth', '0']].map(a => code(...a) === 0));
console.log('PASS validate-all matches the single-key calls');

const flat = spawnSync(process.execPath, [lib + '/policy.mjs', 'validate-all'], { input: JSON.stringify({ policy: { limits: { 'subagentCaps.spawnDepth': 3 } } }), encoding: 'utf8' });
assert.equal(flat.status, 0, flat.stderr);
assert.deepEqual(JSON.parse(flat.stdout).map(r => [r.key, r.ok]), [['subagentCaps.spawnDepth', false]]);
console.log('PASS validate-all refuses a dotted limit key the evaluator never reads');

writeFileSync(cfg, JSON.stringify({ policy: { limits: { criticTimeout: 240, fleetCap: 4 } } }));
for (const [conf, name, want] of [['criticTimeout=300', 'criticTimeout', 300], ['criticTimeout=200', 'criticTimeout', 240], ['fleetCap=2', 'fleetCap', 2], ['fleetCap=8', 'fleetCap', 4]]) {
  writeFileSync(project, 'policy.limits.' + conf + '\n');
  assert.equal(policyLimit(name), want, conf);
}
rmSync(project);
console.log('PASS a higher limit tightens upward');

const where = env => execFileSync(process.execPath, [lib + '/policy-home.cjs', 'path'], { env: { ...process.env, ...env }, encoding: 'utf8' });
assert.equal(where({ HIMMEL_POLICY_FOLLOWS_HOME: '' }), userInfo().homedir + '/.himmel/config.json\n');
assert.equal(where({ HIMMEL_POLICY_FOLLOWS_HOME: '1' }), process.env.HOME + '/.himmel/config.json\n');
console.log('PASS the config path follows HOME only through the seam');
JS

vt="$tmp/vtree/scripts"
mkdir -p "$vt/lib" "$vt/guardrails" || exit 1
cp "$lib/policy.mjs" "$lib/policy-home.cjs" "$lib/config-seam-gate.sh" "$lib/chokepoint-seam-guard.sh" "$vt/lib/" || exit 1
cp "$lib/../guardrails/guards.json" "$vt/guardrails/" || exit 1
printf 'op_row\ton\tpermanent\t-\toperator\td\nbeh_row\ton\tpermanent\t-\tbehaviour\td\n' > "$vt/lib/flags.tsv"
node "$vt/lib/policy.mjs" validate feature op_row true || { echo "FAIL an operator row is not admitted"; exit 1; }
if node "$vt/lib/policy.mjs" validate feature beh_row true >/dev/null 2>&1; then echo "FAIL a behaviour row was admitted"; exit 1; fi
echo "PASS only an operator-scope flag row is a feature"

signer() {
    local label=$1 text=$2 want=$3 got
    printf '%s' "$text" > "$cfg" || exit 1
    got=$(node "$lib/policy.mjs" signer) || { echo "FAIL signer: $label exited non-zero"; exit 1; }
    case "$got" in *"$want"*) ;; *) echo "FAIL signer: $label got $got, want $want"; exit 1 ;; esac
    echo "PASS signer: $label"
}
cfg=$vcfg
rm -f "$cfg"
dflt='{"value":"chief-default","layer":"default"}'
signer 'absent key -> chief-default (default)' '{}' "$dflt"
signer 'absent key -> chief-default (default), empty policy' '{"policy":{}}' "$dflt"
signer 'null policy block -> chief-default (default)' '{"policy":null}' "$dflt"
for v in chief-default explicit-only always-operator; do
    signer "each listed value $v" "{\"policy\":{\"specSignerPolicy\":\"$v\"}}" "{\"value\":\"$v\",\"layer\":\"config.json:policy\"}"
done
signer '"nobody" -> invalid' '{"policy":{"specSignerPolicy":"nobody"}}' '"value":"invalid"'
signer '"nobody" names the value' '{"policy":{"specSignerPolicy":"nobody"}}' '\"nobody\"'
signer 'null -> invalid' '{"policy":{"specSignerPolicy":null}}' '"value":"invalid"'
signer '7 -> invalid' '{"policy":{"specSignerPolicy":7}}' '"value":"invalid"'
signer '7 names the value' '{"policy":{"specSignerPolicy":7}}' 'is 7,'
signer 'array -> invalid' '{"policy":{"specSignerPolicy":["always-operator"]}}' '"value":"invalid"'
signer 'object -> invalid' '{"policy":{"specSignerPolicy":{"v":"always-operator"}}}' '"value":"invalid"'
signer 'empty string -> invalid' '{"policy":{"specSignerPolicy":""}}' '"value":"invalid"'
signer 'case variant -> invalid' '{"policy":{"specSignerPolicy":"Always-Operator"}}' '"value":"invalid"'
signer 'case variant names the value' '{"policy":{"specSignerPolicy":"Always-Operator"}}' 'Always-Operator'
signer 'non-object policy block "x" -> invalid' '{"policy":"x"}' 'cannot be read safely (invalid policy)'
signer 'non-object policy block [] -> invalid' '{"policy":[]}' 'cannot be read safely (invalid policy)'
signer 'non-object guard list -> invalid' '{"policy":{"guards":[]}}' 'cannot be read safely (invalid policy)'
signer 'non-object workflow guard list -> invalid' '{"policy":{"workflowGuards":"x"}}' 'cannot be read safely (invalid policy)'
signer 'null guard lists -> default' '{"policy":{"guards":null,"workflowGuards":null}}' "$dflt"
signer 'unparsable config -> invalid' '{' 'cannot be read safely'
signer 'unparsable config value is invalid' '{' '"value":"invalid"'
printf '%s' '{"policy":{"specSignerPolicy":"always-operator"}}' > "$tmp/real.json" || exit 1
rm -f "$cfg"
ln -s "$tmp/real.json" "$cfg" || exit 1
got=$(node "$lib/policy.mjs" signer) || exit 1
case "$got" in *'"value":"invalid"'*) echo "PASS signer: symlinked config -> invalid" ;; *) echo "FAIL signer: symlinked config got $got"; exit 1 ;; esac
rm -f "$cfg"

mkdir "$tmp/bin" || exit 1
printf '#!/bin/sh\necho start >> "%s"\nexec "%s" "$@"\n' "$tmp/git-starts" "$(command -v git)" > "$tmp/bin/git" || exit 1
chmod +x "$tmp/bin/git" || exit 1
printf '%s\n' '{"policy":{"guards":{"guard-worker-wakeup":"warn"},"limits":{"fleetCap":3}}}' > "$cfg" || exit 1
PATH="$tmp/bin:$PATH" node --input-type=module -e '
import { existsSync, readFileSync } from "node:fs";
import assert from "node:assert/strict";
const [lib, starts] = process.argv.slice(1);
const { explain, explainAll } = await import(lib + "/policy.mjs");
const { guards, limits } = JSON.parse(readFileSync(lib + "/../guardrails/guards.json", "utf8"));
const all = [...guards.map((g) => ({ kind: "guard", name: g.id })), ...Object.keys(limits).map((name) => ({ kind: "limit", name })), { kind: "feature", name: "dark" }];
const found = explainAll(all);
assert.equal(existsSync(starts) ? readFileSync(starts, "utf8").split("\n").length - 1 : 0, 1);
assert.deepEqual(found, all.map(({ kind, name }) => explain(kind, name)));
' "$lib" "$tmp/git-starts" || { echo "FAIL the whole list is read once and says what each single question says"; exit 1; }
echo "PASS the whole list is read once and says what each single question says"
