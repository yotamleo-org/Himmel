#!/usr/bin/env bash
# selector: tree-scan
# scripts/release/test-audience.sh - audience.json rows are well formed, match tracked files and leave guard scripts to the registry
# Platform guard: POSIX bash 3.2+, node, jq, git.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
git -C "$ROOT" ls-files --cached --others --exclude-standard > "$TMP/files.txt" || exit 1

CHECKS=$(cat <<'EOF'
import { readFileSync } from 'node:fs';
import { basename, join } from 'node:path';
const [root, file, filesList] = process.argv.slice(1);
const a = JSON.parse(readFileSync(file, 'utf8'));
const files = readFileSync(filesList, 'utf8').split('\n').filter(Boolean);
const reg = JSON.parse(readFileSync(join(root, 'scripts/guardrails/guards.json'), 'utf8'));
const out = [];
const check = (name, bad) => out.push(bad.length ? `FAIL ${name}: ${bad.slice(0, 5).join(' | ')}` : `ok   ${name}`);
check('schema 1 with default internal and a rows list', a.schema === 1 && a.default === 'internal' && Array.isArray(a.rows) ? [] : ['shape']);
check('every row is a glob, an audience and a reason', a.rows.filter((r) => Object.keys(r).sort().join() !== 'audience,glob,why' || !['adopter', 'internal'].includes(r.audience) || !r.glob || !r.why).map((r) => JSON.stringify(r)));
const re = (g) => new RegExp(`^${g.split('**').map((p) => p.replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '[^/]*')).join('.*')}$`);
const rows = a.rows.map((r) => ({ ...r, re: re(r.glob) }));
check('every glob matches a tracked file', rows.filter((r) => !files.some((f) => r.re.test(f))).map((r) => r.glob));
check('globs are unique', rows.filter((r, i) => rows.findIndex((x) => x.glob === r.glob) !== i).map((r) => r.glob));
const guardPaths = new Set(reg.guards.filter((g) => !g.script.startsWith('builtin:')).flatMap((g) => g.script.includes('/') ? [g.script] : ['scripts/hooks/', 'marketplace/plugins/himmel-ops/hooks/', 'marketplace/plugins/himmel-guard/hooks/'].map((d) => d + g.script)));
check('no row names a guard script by its exact path (the registry holds its audience)', rows.filter((r) => guardPaths.has(r.glob)).map((r) => r.glob));
const resolve = (f) => rows.reduce((acc, r) => (r.re.test(f) ? r.audience : acc), a.default);
const SAMPLES = { 'README.md': 'adopter', 'scripts/guardrails/guards.json': 'adopter', 'scripts/himmel/registry-effective.mjs': 'adopter', 'scripts/lib/policy.sh': 'adopter',
  'scripts/himmel/test-engine-record-schema.sh': 'internal', 'docs/internals/enforcement.md': 'internal', 'scripts/release/deletion-schedule.json': 'internal',
  'scripts/guardrails/hand-table-extract.mjs': 'internal', 'scripts/handover/chief-kit/relay-batch.sh': 'internal' };
check('sample files resolve to their audience', Object.entries(SAMPLES).filter(([f, want]) => resolve(f) !== want).map(([f, want]) => `${f} is ${resolve(f)}, want ${want}`));
console.log(out.join('\n'));
EOF
)
checks() { node --input-type=module -e "$CHECKS" "$ROOT" "$1" "$TMP/files.txt" 2>&1; }
out=$(checks "$HERE/audience.json")
printf '%s\n' "$out"
fails=$((fails + $(printf '%s\n' "$out" | grep -c '^FAIL')))

refused() {
  local name=$1 filter=$2 check_name=$3
  jq "$filter" "$HERE/audience.json" > "$TMP/a.json" || { echo "FAIL $name: jq"; fails=$((fails + 1)); return; }
  case "$(checks "$TMP/a.json")" in
    *"FAIL $check_name"*) echo "ok   $name" ;;
    *) echo "FAIL $name: the '$check_name' check did not refuse it"; fails=$((fails + 1)) ;;
  esac
}
refused "an unknown audience is refused" '.rows[0].audience = "public"' "every row is a glob, an audience and a reason"
refused "a glob matching nothing is refused" '.rows += [{"glob":"scripts/nowhere/**","audience":"adopter","why":"x"}]' "every glob matches a tracked file"
refused "a guard script listed by path is refused" '.rows += [{"glob":"scripts/hooks/block-read-secrets.sh","audience":"adopter","why":"x"}]' "no row names a guard script"
refused "an internal file made adopter is caught by the samples" '.rows += [{"glob":"docs/internals/**","audience":"adopter","why":"x"}]' "sample files resolve to their audience"

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-audience.sh"
else
  echo "FAIL - test-audience.sh ($fails failure(s))"
  exit 1
fi
