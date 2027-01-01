#!/usr/bin/env bash
# scripts/guardrails/test-guards-schema.sh - guards.json matches guards.schema.json and its cross-references hold
#
# Platform guard: POSIX bash 3.2+, node, jq.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0

IFS= read -r -d '' CHECKS <<'EOF'
import { readFileSync, existsSync } from 'node:fs';
import { join } from 'node:path';
const [root, file] = process.argv.slice(1);
const { validate } = await import(join(root, 'scripts/himmel/testlib-schema-lite.mjs'));
const reg = JSON.parse(readFileSync(file, 'utf8'));
const schema = JSON.parse(readFileSync(join(root, 'scripts/guardrails/guards.schema.json'), 'utf8'));
const out = [];
const check = (name, bad) => out.push(bad.length ? `FAIL ${name}: ${bad.slice(0, 5).join(', ')}` : `ok   ${name}`);
check('the registry validates against guards.schema.json', validate(schema, reg));
if (out[0].startsWith('FAIL')) { console.log(out.join('\n')); process.exit(0); }
const groups = new Map(reg.groups.map((g) => [g.id, g]));
const dup = (xs) => xs.filter((x, i) => xs.indexOf(x) !== i);
check('guard ids are unique', dup(reg.guards.map((g) => g.id)));
check('group ids are unique', dup(reg.groups.map((g) => g.id)));
check('every group id names its own table and event', reg.groups.filter((g) => !g.id.startsWith(`${g.table}:${g.event}:`)).map((g) => g.id));
const refs = (g) => Object.entries(g.group).flatMap(([t, ids]) => ids.map((id) => [t, id]));
check('every group a guard names exists under its table', reg.guards.flatMap((g) => refs(g).filter(([t, id]) => groups.get(id)?.table !== t).map(([, id]) => `${g.id}:${id}`)));
if (out.at(-1).startsWith('FAIL')) { console.log(out.join('\n')); process.exit(0); }
check('order has exactly one position per group the guard sits in', reg.guards.filter((g) => JSON.stringify(refs(g).map(([, id]) => id).sort()) !== JSON.stringify(Object.keys(g.order).sort())).map((g) => g.id));
const members = new Map(reg.groups.map((g) => [g.id, []]));
for (const g of reg.guards) for (const [, id] of refs(g)) members.get(id)?.push(g.order[id]);
check('every group has at least one guard', [...members].filter(([, os]) => os.length === 0).map(([id]) => id));
check('positions in a group run 0..n-1 with no gap or tie', [...members].filter(([, os]) => os.sort((a, b) => a - b).some((o, i) => o !== i)).map(([id]) => id));
check('matchers lists the distinct matchers of the guard\'s groups, per table', reg.guards.filter((g) => {
  const want = Object.fromEntries(Object.entries(g.group).map(([t, ids]) => [t, [...new Set(ids.map((id) => groups.get(id).matcher))]]));
  return JSON.stringify(want) !== JSON.stringify(g.matchers);
}).map((g) => g.id));
check('events equal the events of the guard\'s groups for a wired guard', reg.guards.filter((g) => {
  const ev = [...new Set(refs(g).map(([, id]) => groups.get(id).event))].sort();
  return ev.length > 0 && JSON.stringify(ev) !== JSON.stringify([...g.events].sort());
}).map((g) => g.id));
check('harnesses include the harness of every group the guard sits in', reg.guards.filter((g) => refs(g).some(([, id]) => !g.harnesses.includes(groups.get(id).harness))).map((g) => g.id));
const HOOK_DIRS = ['scripts/hooks', 'marketplace/plugins/himmel-ops/hooks', 'marketplace/plugins/himmel-guard/hooks'];
check('every script resolves to a file, or is builtin:', reg.guards.filter((g) => !g.script.startsWith('builtin:')
  && !(g.script.includes('/') ? existsSync(join(root, g.script)) : HOOK_DIRS.some((d) => existsSync(join(root, d, g.script))))).map((g) => g.id));
check('a builtin: script names the guard itself', reg.guards.filter((g) => g.script.startsWith('builtin:') && g.script !== `builtin:${g.id}`).map((g) => g.id));
check('a maintainer-module guard is audience internal', reg.guards.filter((g) => g.module === 'maintainer' && g.audience !== 'internal').map((g) => g.id));
const PLUGIN_INTERNAL = ['inject-doc-freshness', 'inject-where-are-we', 'inject-worktree-nudge', 'jira-nudge-on-end', 'refresh-where-are-we-on-end', 'telegram-notification', 'telegram-session-end'];
check('a guard wired in a shipped plugin is audience adopter', reg.guards.filter((g) => (g.group['himmel-ops'] || g.group['himmel-guard']) && g.audience !== 'adopter'
  && !(PLUGIN_INTERNAL.includes(g.id) && !g.events.includes('PreToolUse'))).map((g) => g.id));
check('an adopter guard names an existing corpus; an internal guard names none', reg.guards.filter((g) => (g.audience === 'adopter') !== (g.corpus !== null) || (g.corpus && !existsSync(join(root, g.corpus)))).map((g) => g.id));
check('standalone exactly when the guard is in the himmel-guard bundle', reg.guards.filter((g) => g.standalone !== ('himmel-guard' in g.group)).map((g) => g.id));
// guard timeoutS is the guard's budget inside its group (spec 5.5): the group caps it, so it equals the largest of its groups' timeouts; with none set it stands alone.
check('a wired guard\'s timeoutS is the largest timeout of its groups', reg.guards.flatMap((g) => {
  const set = refs(g).map(([, id]) => groups.get(id).timeoutS).filter((t) => t !== null);
  return set.length && g.timeoutS !== Math.max(...set) ?[`${g.id} ${g.timeoutS} vs ${Math.max(...set)}`] : [];
}));
check('defaultMode is one of allowedModes', reg.guards.filter((g) => !g.allowedModes.includes(g.defaultMode)).map((g) => g.id));
const GIT = { 'check-no-force-push': ['guard', 'git:pre-push'], 'check-push-target': ['guard', 'git:pre-push'], 'check-commit-msg': ['gate', 'git:commit-msg'], 'check-worktree-isolation': ['gate', 'git:pre-commit'] };
check('the four git gates sit in their module at enforce with only their git event', Object.entries(GIT).filter(([id, [m, e]]) => {
  const g = reg.guards.find((x) => x.id === id);
  return !g || g.module !== m || JSON.stringify(g.events) !== JSON.stringify([e]) || g.defaultMode !== 'enforce' || g.tier !== 'hard'
    || JSON.stringify(g.allowedModes) !== '["enforce"]' || JSON.stringify(g.harnesses) !== '["git"]';
}).map(([id]) => id));
check('only the four git gates carry a git event', reg.guards.filter((g) => g.events.some((e) => e.startsWith('git:')) && !(g.id in GIT)).map((g) => g.id));
const READS = 'a check that allows warn or off reads its mode';
const readsMode = (g) => {
  const file = (g.script.includes('/') ? [g.script] : HOOK_DIRS.map((d) => `${d}/${g.script}`)).map((f) => join(root, f)).find(existsSync);
  return Boolean(file && g.legacyKey) && new RegExp(`^[^#\\n]*\\bworkflow_guard_enabled\\s+${g.legacyKey}\\b`, 'm').test(readFileSync(file, 'utf8'));
};
const relaxable = reg.guards.filter((g) => !g.script.startsWith('builtin:') && g.allowedModes.some((m) => m !== 'enforce'));
const deaf = relaxable.filter((g) => !readsMode(g)).map((g) => g.id);
// Not check(): the whole list is wanted here, not the first five.
out.push(deaf.length ? `FAIL ${READS}: ${deaf.length} of ${relaxable.length}: ${deaf.join(', ')}` : `ok   ${READS}`);
check('the four mode readers allow all three modes', ['block-rogue-claude-schedule', 'block-subagent-park', 'guard-chief-dispatch', 'guard-worker-wakeup']
  .filter((id) => [...(reg.guards.find((g) => g.id === id)?.allowedModes ?? [])].sort().join() !== 'enforce,off,warn'));
console.log(out.join('\n'));
EOF

run_checks() { node --input-type=module -e "$CHECKS" "$ROOT" "$1" 2>&1; }

out=$(run_checks "$ROOT/scripts/guardrails/guards.json")
printf '%s\n' "$out"
fails=$((fails + $(printf '%s\n' "$out" | grep -c '^FAIL')))

refused() {
  local name=$1 filter=$2 check_name=$3
  if ! jq "$filter" "$ROOT/scripts/guardrails/guards.json" > "$TMP/reg.json"; then
    echo "FAIL $name: jq could not build the broken copy"; fails=$((fails + 1)); return
  fi
  case "$(run_checks "$TMP/reg.json")" in
    *"FAIL $check_name:"*) echo "ok   $name" ;;
    *) echo "FAIL $name: the '$check_name' check did not refuse it"; fails=$((fails + 1)) ;;
  esac
}
SCHEMA="the registry validates against guards.schema.json"
refused "a guard with no module is refused" '.guards[0] |= del(.module)' "$SCHEMA"
refused "an unknown module is refused" '.guards[0].module = "factory"' "$SCHEMA"
refused "an unknown guard key is refused" '.guards[0].modul = "guard"' "$SCHEMA"
refused "a script that is neither a path nor builtin: is refused" '.guards[0].script = "../evil"' "$SCHEMA"
refused "a group with no matcher key is refused" '.groups[0] |= del(.matcher)' "$SCHEMA"
refused "a duplicate guard id is refused" '.guards[1].id = .guards[0].id' "guard ids are unique"
refused "a reference to a missing group is refused" '(.guards[] | select(.id == "block-read-secrets") | .group.claude) += ["claude:PreToolUse:999"]' "every group a guard names exists under its table"
refused "a group reference without an order is refused" '(.guards[] | select(.id == "block-read-secrets") | .order) |= del(.["claude:PreToolUse:1"])' "order has exactly one position per group the guard sits in"
refused "two guards at one position are refused" '(.guards[] | select(.id == "block-destructive-commands") | .order["claude:PreToolUse:0"]) = 0' "positions in a group run 0..n-1 with no gap or tie"
refused "a stale matchers list is refused" '(.guards[] | select(.id == "block-read-secrets") | .matchers.claude) = ["Bash"]' "matchers lists the distinct matchers of the guard's groups, per table"
refused "an event the guard is not wired at is refused" '(.guards[] | select(.id == "block-read-secrets") | .events) += ["Stop"]' "events equal the events of the guard's groups for a wired guard"
refused "a script with no file is refused" '(.guards[] | select(.id == "block-read-secrets") | .script) = "block-read-secretz.sh"' "every script resolves to a file, or is builtin:"
BUDGET="a wired guard's timeoutS is the largest timeout of its groups"
refused "a guard budget above every group timeout is refused" '(.guards[] | select(.id == "block-read-secrets") | .timeoutS) = 181' "$BUDGET"
refused "a guard budget below its largest group timeout is refused" '(.guards[] | select(.id == "block-read-secrets") | .timeoutS) = 60' "$BUDGET"
refused "a maintainer guard shipped to adopters is refused" '(.guards[] | select(.id == "inject-where-are-we") | .audience) = "adopter"' "a maintainer-module guard is audience internal"
refused "a plugin PreToolUse guard tagged internal is refused" '(.guards[] | select(.id == "block-docker-privesc") | .audience) = "internal"' "a guard wired in a shipped plugin is audience adopter"
refused "an adopter guard with no corpus is refused" '(.guards[] | select(.id == "block-read-secrets") | .corpus) = null' "an adopter guard names an existing corpus; an internal guard names none"
refused "a git gate lowered to warn is refused" '(.guards[] | select(.id == "check-commit-msg") | .defaultMode) = "warn" | (.guards[] | select(.id == "check-commit-msg") | .allowedModes) = ["warn","enforce"]' "the four git gates sit in their module at enforce with only their git event"
refused "a standalone flag off the himmel-guard bundle is refused" '(.guards[] | select(.id == "block-read-secrets") | .standalone) = true' "standalone exactly when the guard is in the himmel-guard bundle"
refused "a check that reads no mode and allows warn is refused" '(.guards[] | select(.id == "read-clamp") | .allowedModes) = ["enforce","warn"]' "a check that allows warn or off reads its mode"
refused "a mode reader without warn is refused" '(.guards[] | select(.id == "guard-worker-wakeup") | .allowedModes) = ["enforce","off"]' "the four mode readers allow all three modes"

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-guards-schema.sh"
else
  echo "FAIL - test-guards-schema.sh ($fails failure(s))"
  exit 1
fi
