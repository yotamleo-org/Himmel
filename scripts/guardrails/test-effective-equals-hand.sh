#!/usr/bin/env bash
# scripts/guardrails/test-effective-equals-hand.sh - the registry's effective lists equal the six hand wiring tables (I4)
#
# Platform guard: POSIX bash 3.2+, node, jq.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0

PARITY=$(cat <<'EOF'
import { readFileSync } from 'node:fs';
import { basename, join } from 'node:path';
const [root, tables, registryPath] = process.argv.slice(1);
const { extract, TABLES } = await import(join(root, 'scripts/guardrails/hand-table-extract.mjs'));
const { effective, matcherMatches } = await import(join(root, 'scripts/himmel/registry-effective.mjs'));
const reg = JSON.parse(readFileSync(registryPath, 'utf8'));
const hand = extract(tables);
const out = [];
const check = (name, bad) => out.push(bad.length ? `FAIL ${name}: ${bad.slice(0, 3).join(' | ')}` : `ok   ${name}`);
check('the extractor reads all six tables', TABLES.map((t) => t.id).filter((id) => !hand.some((g) => g.table === id)));
const guardOf = (member) => {
  const byId = reg.guards.filter((g) => g.id === member);
  const byScript = reg.guards.filter((g) => !g.script.startsWith('builtin:') && basename(g.script) === member);
  return byId.length === 1 ? byId[0].id : byScript.length === 1 ? byScript[0].id : null;
};
check('every hand-table member names exactly one registry guard', [...new Set(hand.flatMap((g) => g.members))].filter((m) => guardOf(m) === null));
const strip = ({ members, ...rest }) => rest;
check('registry groups equal the hand-table entries, in table order, every wiring field included',
  JSON.stringify(reg.groups) === JSON.stringify(hand.map(strip)) ? [] : reg.groups.map((g, i) => JSON.stringify(g) === JSON.stringify(strip(hand[i] ?? {})) ? null : g.id).filter(Boolean).concat(hand.length !== reg.groups.length ? [`count ${reg.groups.length} vs ${hand.length}`] : []));
const sample = (t) => t.replace(/\[(.)[^\]]*\]/g, '$1').replace(/\.[*+]/g, 'x');
const samples = (m) => (m ?? '').replace(/\((\w+)\|[^()]*\)/g, '$1').split('|').map(sample).filter((s, i, all) => /^[A-Za-z0-9_-]+$/.test(s) && matcherMatches(m, s) && all.indexOf(s) === i);
const tools = [null, 'UnknownTool', 'mcp__other__tool', 'BashOutput', 'KillBash', ...new Set(hand.flatMap((g) => samples(g.matcher)))];
check('every regex matcher yields a sample tool name', hand.filter((g) => g.matcher && !['*', '.*'].includes(g.matcher) && samples(g.matcher).length === 0).map((g) => g.id));
const handList = (table, event, tool) => hand.filter((g) => g.table === table && g.event === event && matcherMatches(g.matcher, tool))
  .flatMap((g) => g.members.map((m, order) => ({ guard: guardOf(m), group: g.id, table: g.table, matcher: g.matcher, order, timeoutS: g.timeoutS })));
const bad = [];
let lists = 0;
for (const t of TABLES) {
  for (const event of [...new Set(hand.filter((g) => g.table === t.id).map((g) => g.event))]) {
    for (const tool of tools) {
      const want = JSON.stringify(handList(t.id, event, tool));
      const got = JSON.stringify(effective(reg, { harness: t.harness, event, tool, table: t.id }));
      lists += 1;
      if (want !== got) bad.push(`${t.id} ${event} ${tool}`);
    }
  }
}
check(`effective(registry) equals effective(hand tables) for every table, event and tool name (${lists} lists)`, bad);
const total = hand.reduce((n, g) => n + g.members.length, 0);
const wired = reg.guards.reduce((n, g) => n + Object.keys(g.order).length, 0);
check(`registry positions equal hand-table members (${total})`, wired === total ? [] : [`${wired} vs ${total}`]);
console.log(out.join('\n'));
EOF
)

parity() { node --input-type=module -e "$PARITY" "$ROOT" "$1" "$2" 2>&1; }

out=$(parity "$ROOT" "$ROOT/scripts/guardrails/guards.json")
printf '%s\n' "$out"
fails=$((fails + $(printf '%s\n' "$out" | grep -c '^FAIL')))

refused() {
  local name=$1 tables=$2 registry=$3
  case "$(parity "$tables" "$registry")" in
    *FAIL* | *"the wirer calls malformed"*) echo "ok   $name" ;;
    *) echo "FAIL $name: parity did not fail"; fails=$((fails + 1)) ;;
  esac
}
mutated_registry() { jq "$1" "$ROOT/scripts/guardrails/guards.json" > "$TMP/reg.json" && printf '%s\n' "$TMP/reg.json"; }
refused "two guards swapped in a chain fail parity" "$ROOT" "$(mutated_registry '(.guards[] | select(.id == "block-read-secrets") | .order["claude:PreToolUse:0"]) = 2 | (.guards[] | select(.id == "block-destructive-commands") | .order["claude:PreToolUse:0"]) = 1')"
refused "a guard dropped from a group fails parity" "$ROOT" "$(mutated_registry '(.guards[] | select(.id == "block-read-secrets")) |= (.group.codex = ["codex:PreToolUse:0"] | .order |= del(.["codex:PreToolUse:2"]))')"
refused "a changed group timeout fails parity" "$ROOT" "$(mutated_registry '.groups[0].timeoutS = 170')"
refused "a changed group matcher fails parity" "$ROOT" "$(mutated_registry '.groups[0].matcher = "Bash|Monitor"')"

mkdir -p "$TMP/hand/.claude" "$TMP/hand/.codex" "$TMP/hand/.agents" "$TMP/hand/scripts/lib" \
  "$TMP/hand/marketplace/plugins/himmel-ops/hooks" "$TMP/hand/marketplace/plugins/himmel-guard/hooks" || exit 1
for f in .claude/settings.json .codex/hooks.json .codex/hook-chains.conf .agents/hooks.json scripts/lib/wire-pretooluse-hooks.sh \
  marketplace/plugins/himmel-ops/hooks/hooks.json marketplace/plugins/himmel-guard/hooks/hooks.json; do
  cp "$ROOT/$f" "$TMP/hand/$f" || exit 1
done
accepted() {
  local name=$1 out
  out=$(parity "$TMP/hand" "$ROOT/scripts/guardrails/guards.json")
  case "$out" in
    *FAIL*) ;;
    *"ok   registry positions equal"*) echo "ok   $name"; return ;;
  esac
  echo "FAIL $name: $out"
  fails=$((fails + 1))
}
accepted "the copied hand tables reproduce parity"
node "$ROOT/scripts/himmel/go-phase.mjs" --list "$ROOT/scripts/himmel/phase/list" --index-dir "$TMP/index" \
  --hooks-out "$TMP/hooks.json" --table-out "$TMP/hand/.claude/settings.json" || exit 1
grep -q 'phase-entry\.sh' "$TMP/hand/.claude/settings.json" || exit 1
accepted "a table with entries behind the phase launcher reproduces parity"
claude="$TMP/hand/.claude/settings.json"
mv "$claude" "$TMP/wrapped.json" || exit 1
change_wrapped() {
  jq -e '
    . as $before
    | (.hooks.PostToolUse[].hooks[] | select(.command | contains("phase-entry.sh\" PostToolUse detect-token-in-output "))) |= ('"$1"')
    | select(. != $before)
  ' "$TMP/wrapped.json" > "$claude"
}
change_wrapped '.command |= gsub("/detect-token-in-output\\.sh"; "/check-hook-file-parse.sh")' || exit 1
refused "a changed script in a wrapped Claude hook fails parity" "$TMP/hand" "$ROOT/scripts/guardrails/guards.json"
change_wrapped '.timeout -= 1' || exit 1
refused "a changed timeout on a wrapped Claude hook fails parity" "$TMP/hand" "$ROOT/scripts/guardrails/guards.json"
malformed() {
  case "$(parity "$TMP/hand" "$ROOT/scripts/guardrails/guards.json")" in
    *"the wirer calls malformed"*) echo "ok   $1" ;;
    *) echo "FAIL $1: the extractor read it"; fails=$((fails + 1)) ;;
  esac
}
change_wrapped '.command |= . + " || exit 2"' || exit 1
malformed "a wrapped hook with a stray refusal is not read"
change_wrapped '.command |= gsub(" PostToolUse detect-token-in-output "; " Stop detect-token-in-output ")' || exit 1
malformed "a wrapped hook with another event word is not read"
mv "$TMP/wrapped.json" "$claude" || exit 1
sed 's/^before 60 Bash:/before 999 Bash:/' "$ROOT/.codex/hook-chains.conf" > "$TMP/hand/.codex/hook-chains.conf" || exit 1
refused "a hand edit to a codex timeout fails parity" "$TMP/hand" "$ROOT/scripts/guardrails/guards.json"

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-effective-equals-hand.sh"
else
  echo "FAIL - test-effective-equals-hand.sh ($fails failure(s))"
  exit 1
fi
