#!/usr/bin/env bash
# scripts/himmel/test-engine-record-schema.sh - engine record fixtures validate (schema 1) and the overlay direction fixture covers every 5.3a row
#
# Platform guard: POSIX bash 3.2+, node, jq.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
SCHEMA="$HERE/engine-record.schema.json"
DIRECTIONS="$ROOT/scripts/guardrails/fixtures/overlay-directions.json"
tally() { printf '%s\n' "$1"; fails=$((fails + $(printf '%s\n' "$1" | grep -c '^FAIL'))); }

count=0
for f in "$HERE"/fixtures/engine-record/*.json; do
  count=$((count + 1))
  if errs=$(node "$HERE/testlib-schema-lite.mjs" "$SCHEMA" "$f" 2>&1); then
    echo "ok   fixture $(basename "$f") validates"
  else
    echo "FAIL fixture $(basename "$f"): $errs"; fails=$((fails + 1))
  fi
done
if [ "$count" -ge 3 ]; then echo "ok   at least three engine record fixtures ($count)"; else echo "FAIL only $count engine record fixtures"; fails=$((fails + 1)); fi

refused() {
  local name=$1 filter=$2
  jq "$filter" "$HERE/fixtures/engine-record/project-shared-lowered.json" > "$TMP/rec.json" || { echo "FAIL $name: jq"; fails=$((fails + 1)); return; }
  if node "$HERE/testlib-schema-lite.mjs" "$SCHEMA" "$TMP/rec.json" >/dev/null 2>&1; then
    echo "FAIL $name: the schema accepted it"; fails=$((fails + 1))
  else
    echo "ok   $name"
  fi
}
refused "schema version 2 is refused" '.schema = 2'
refused "a relative path is refused" '.paths = ["src/api"]'
refused "an unknown scope is refused" '.scope = "user"'
refused "a maintainer module key is refused" '.modules.maintainer = true'
refused "an unknown mode value is refused" '.modes["block-edit-on-main"] = "audit"'
refused "an unknown tracker backend is refused" '.tracker.backend = "linear"'
refused "a lowering not through the operator gate is refused" '.lowerings[0].via = "agent"'
refused "a lowering with no timestamp is refused" '.lowerings[0] |= del(.at)'
refused "an unknown top-level key is refused" '.enforcement = "native"'
refused "an unknown chief key is refused" '.chief.goKeyFile = "x"'
refused "an unknown key named like an object built-in is refused" '.constructor = "x"'
refused "a record without lowerings is refused" 'del(.lowerings)'

if node --input-type=module -e 'const { validate } = await import(process.argv[2]); process.exit(validate({ required: ["constructor"] }, {}).length === 1 ? 0 : 1)' _ "$HERE/testlib-schema-lite.mjs"; then
  echo "ok   a required key named like an object built-in is not satisfied by inheritance"
else
  echo "FAIL an inherited member satisfied a required key"; fails=$((fails + 1))
fi

DIRECTION_CHECKS=$(cat <<'EOF'
import { readFileSync } from 'node:fs';
const [file, registry] = process.argv.slice(1);
const fx = JSON.parse(readFileSync(file, 'utf8'));
const guards = new Set(JSON.parse(readFileSync(registry, 'utf8')).guards.map((g) => g.id));
const out = [];
const check = (name, bad) => out.push(bad.length ? `FAIL ${name}: ${bad.slice(0, 4).join(' | ')}` : `ok   ${name}`);
const ROWS = ['activated', 'modules.<m>', 'modes.<guard>', 'gate.checks', 'gate.exceptContexts', 'tracker.backend', 'tracker.store', 'tracker.prefix', 'forge.repo', 'pluginChoices.*', 'chief.*', '<unknown>'];
const keys = fx.rows.map((r) => r.key);
check('the fixture has exactly the 5.3a rows plus unknown keys', ROWS.filter((k) => !keys.includes(k)).concat(keys.filter((k) => !ROWS.includes(k)), keys.filter((k, i) => keys.indexOf(k) !== i)));
const pattern = (k) => k === '<unknown>' ? null : new RegExp(`^${k.replace('.<m>', '\\.(guard|gate|review|route|chief)').replace('.<guard>', '\\.[a-z0-9_-]+').replace('.*', '\\.[A-Za-z0-9_-]+').replace(/\.(?=[a-z])/g, '\\.')}$`);
const bad = (pred) => fx.rows.flatMap((r) => r.cases.filter((c) => pred(r, c)).map((c) => `${r.key}: ${c.name}`));
check('every case key is a key of its row', bad((r, c) => r.key === '<unknown>' ? ROWS.some((k) => pattern(k)?.test(c.key)) : !pattern(r.key).test(c.key)));
check('every row has a rule and at least one case', fx.rows.filter((r) => !['raise', 'union', 'set', 'ignore'].includes(r.rule) || r.cases.length === 0).map((r) => r.key));
check('every case names its scope and the four outcomes', bad((r, c) => !['project-local', 'project-shared'].includes(c.scope) || !('engine' in c) || !('overlay' in c) || !('effective' in c) || typeof c.applied !== 'boolean' || typeof c.reported !== 'boolean'));
const eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);
check('effective is the overlay value when applied, else the engine value (raise, set, ignore)', bad((r, c) => r.rule !== 'union' && !eq(c.effective, c.applied ? c.overlay : c.engine)));
check('a project-local case never applies the overlay', bad((r, c) => c.scope === 'project-local' && c.applied));
const rank = (r, v) => r.rank.findIndex((tier) => tier.some((x) => eq(x, v)));
check('a raise row ranks every value it uses', bad((r, c) => r.rule === 'raise' && [c.engine, c.overlay].some((v) => v !== null && rank(r, v) < 0)));
check('a raise applies exactly when the overlay ranks above a held engine value', bad((r, c) => r.rule === 'raise' && c.scope === 'project-shared' && c.engine !== null && c.applied !== rank(r, c.overlay) > rank(r, c.engine)));
check('a refused overlay value is reported unless it equals the engine value', bad((r, c) => r.rule !== 'union' && c.reported !== (!c.applied && !eq(c.overlay, c.engine))));
check('a union adds the overlay names, keeps every engine name and reports a dropped one', bad((r, c) => r.rule === 'union' && (
  !eq(c.effective, [...c.engine, ...c.overlay.filter((n) => !c.engine.includes(n))]) || c.applied !== c.overlay.some((n) => !c.engine.includes(n)) || c.reported !== c.engine.some((n) => !c.overlay.includes(n)))));
check('a set row always applies; an ignore row never does', bad((r, c) => (r.rule === 'set' && !c.applied) || (r.rule === 'ignore' && c.applied)));
check('every raise and union row has an applied and a refused case', fx.rows.filter((r) => ['raise', 'union'].includes(r.rule) && !(r.cases.some((c) => c.applied) && r.cases.some((c) => c.reported))).map((r) => r.key));
const CHIEF = ['mergeProcedure', 'target', 'goKeyPath', 'stateRoot', 'notify', 'tracker'];
check('every chief.* key has a case', CHIEF.filter((k) => !fx.rows.find((r) => r.key === 'chief.*').cases.some((c) => c.key === `chief.${k}`)));
check('the tracker backend cases cover none, move down and both lateral moves', ['local>none', 'jira>local', 'github>jira', 'jira>github'].filter((m) => !fx.rows.find((r) => r.key === 'tracker.backend').cases.some((c) => `${c.engine}>${c.overlay}` === m && !c.applied)));
check('every modes case names a registry guard', bad((r, c) => r.key === 'modes.<guard>' && !guards.has(c.key.slice('modes.'.length))));
console.log(out.join('\n'));
EOF
)
directions() { node --input-type=module -e "$DIRECTION_CHECKS" "$1" "$ROOT/scripts/guardrails/guards.json" 2>&1; }
tally "$(directions "$DIRECTIONS")"

direction_refused() {
  local name=$1 filter=$2 check_name=$3
  jq "$filter" "$DIRECTIONS" > "$TMP/dir.json" || { echo "FAIL $name: jq"; fails=$((fails + 1)); return; }
  case "$(directions "$TMP/dir.json")" in
    *"FAIL $check_name"*) echo "ok   $name" ;;
    *) echo "FAIL $name: the '$check_name' check did not refuse it"; fails=$((fails + 1)) ;;
  esac
}
direction_refused "a missing 5.3a row is refused" '.rows |= map(select(.key != "forge.repo"))' "the fixture has exactly the 5.3a rows"
direction_refused "an overlay lowering a mode is refused" '(.rows[] | select(.key == "modes.<guard>") | .cases[2]) |= (.applied = true | .effective = "off" | .reported = false)' "a raise applies exactly when"
direction_refused "an overlay setting gate.exceptContexts is refused" '(.rows[] | select(.key == "gate.exceptContexts") | .cases[0]) |= (.applied = true | .effective = ["unit"] | .reported = false)' "a set row always applies; an ignore row never does"
direction_refused "a lateral tracker move marked applied is refused" '(.rows[] | select(.key == "tracker.backend") | .cases[5]) |= (.applied = true | .effective = "jira" | .reported = false)' "a raise applies exactly when"
direction_refused "an overlay removing a gate check is refused" '(.rows[] | select(.key == "gate.checks") | .cases[1]) |= (.effective = ["build"])' "a union adds the overlay names"
direction_refused "a dropped chief key case is refused" '(.rows[] | select(.key == "chief.*") | .cases) |= map(select(.key != "chief.goKeyPath"))' "every chief.* key has a case"

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-engine-record-schema.sh"
else
  echo "FAIL - test-engine-record-schema.sh ($fails failure(s))"
  exit 1
fi
