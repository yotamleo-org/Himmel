#!/usr/bin/env bash
# scripts/release/test-deletion-schedule.sh - a deletion-schedule row whose slice is done fails while its path exists (I18, spec 5.17)
#
# Platform guard: POSIX bash 3.2+, node, jq, git.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
SCHEDULE="$HERE/deletion-schedule.json"

BASE=""
if base=$(git -C "$ROOT" merge-base HEAD origin/main 2>/dev/null) \
  && git -C "$ROOT" cat-file -e "$base:scripts/release/deletion-schedule.json" 2>/dev/null; then
  BASE="$TMP/base-schedule.json"
  git -C "$ROOT" show "$base:scripts/release/deletion-schedule.json" > "$BASE" || exit 1
fi

IFS= read -r -d '' CHECKS <<'EOF'
import { readFileSync, existsSync, readdirSync } from 'node:fs';
import { join, dirname, basename } from 'node:path';
const [root, file, baseFile] = process.argv.slice(1);
const s = JSON.parse(readFileSync(file, 'utf8'));
const out = [];
const check = (name, bad) => out.push(bad.length ? `FAIL ${name}: ${bad.slice(0, 5).join(' | ')}` : `ok   ${name}`);
const FIELDS = ['id', 'mechanism', 'path', 'replacedBy', 'slice', 'trigger', 'refCount', 'done'];
const rows = s.rows ?? [];
check('every row has exactly the schedule fields', rows.filter((r) => FIELDS.some((f) => !(f in r)) || Object.keys(r).some((k) => !FIELDS.includes(k) && k !== 'members')).map((r) => r.id ?? JSON.stringify(r).slice(0, 40)));
check('row ids are unique kebab names', rows.filter((r, i) => !/^[a-z0-9][a-z0-9-]*$/.test(r.id) || rows.findIndex((x) => x.id === r.id) !== i).map((r) => r.id));
check('every slice is a plan slice', rows.filter((r) => !/^(A([1-9]|1[0-6])b?|W1-S[0-9]+)$/.test(r.slice)).map((r) => `${r.id}:${r.slice}`));
const paths = (r) => r.path === null ? [] : [].concat(r.path);
check('path is null, a path, a glob or path#token, never absolute or ..', rows.filter((r) => !(r.path === null || typeof r.path === 'string' || (Array.isArray(r.path) && r.path.length > 0))
  || paths(r).some((p) => typeof p !== 'string' || p.startsWith('/') || p.split('/').includes('..'))).map((r) => r.id));
check('refCount is a non-negative integer and done a boolean', rows.filter((r) => !Number.isInteger(r.refCount) || r.refCount < 0 || typeof r.done !== 'boolean').map((r) => r.id));
check('mechanism, replacedBy and trigger are non-empty', rows.filter((r) => [r.mechanism, r.replacedBy, r.trigger].some((x) => typeof x !== 'string' || !x)).map((r) => r.id));
const bySlice = {};
for (const r of rows) (bySlice[r.slice] ??= new Set()).add(r.done);
check('a slice is done only with every one of its rows closed', Object.entries(bySlice).filter(([, v]) => v.size > 1).map(([k]) => k));
const glob = (p) => {
  const dir = join(root, dirname(p));
  if (!existsSync(dir)) return [];
  const re = new RegExp(`^${basename(p).replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '[^/]*')}$`);
  return readdirSync(dir).filter((f) => re.test(f));
};
const present = (p) => {
  const [f, token] = p.split('#');
  if (token !== undefined) return existsSync(join(root, f)) && readFileSync(join(root, f), 'utf8').includes(token);
  return f.includes('*') ? glob(f).length > 0 : existsSync(join(root, f));
};
check('a done row\'s paths are gone', rows.filter((r) => r.done).flatMap((r) => paths(r).filter(present).map((p) => `${r.id}: ${p}`)));
check('a done row has driven its references to zero', rows.filter((r) => r.done && r.refCount !== 0).map((r) => `${r.id}:${r.refCount}`));
check('an open row with paths names at least one file or token present today', rows.filter((r) => !r.done && paths(r).length && !paths(r).some(present)).map((r) => r.id));
if (baseFile) {
  const base = JSON.parse(readFileSync(baseFile, 'utf8')).rows;
  check('no row is removed and no done row reopens against the merge-base copy', base.filter((b) => !rows.some((r) => r.id === b.id && (!b.done || r.done))).map((b) => b.id));
} else {
  out.push('ok   no row is removed (no merge-base copy to compare)');
}
console.log(out.join('\n'));
EOF
checks() { node --input-type=module -e "$CHECKS" "$ROOT" "$1" "${2:-}" 2>&1; }

out=$(checks "$SCHEDULE" "$BASE")
printf '%s\n' "$out"
fails=$((fails + $(printf '%s\n' "$out" | grep -c '^FAIL')))
n=$(jq '.rows | length' "$SCHEDULE")
if [ "$n" -ge 25 ]; then echo "ok   the schedule holds every spec 5.17 row ($n)"; else echo "FAIL the schedule holds $n rows, spec 5.17 needs 25"; fails=$((fails + 1)); fi

fires() {
  local name=$1 filter=$2 check_name=$3 base=${4:-}
  jq "$filter" "$SCHEDULE" > "$TMP/s.json" || { echo "FAIL $name: jq"; fails=$((fails + 1)); return; }
  case "$(checks "$TMP/s.json" "$base")" in
    *"FAIL $check_name"*) echo "ok   $name" ;;
    *) echo "FAIL $name: the '$check_name' check did not fire"; fails=$((fails + 1)) ;;
  esac
}
FIXTURE_ROW='{"id":"fixture-done-row","mechanism":"fixture","path":"scripts/release/deletion-schedule.json","replacedBy":"nothing","slice":"A16","trigger":"fixture","refCount":0,"done":true}'
fires "a done row whose path exists fails" ".rows += [$FIXTURE_ROW]" "a done row's paths are gone"
fires "a done row whose token is still in its file fails" '.rows += [{"id":"fixture-token","mechanism":"fixture","path":"scripts/adopt.sh#PORTABLE_FILES","replacedBy":"x","slice":"A16","trigger":"x","refCount":0,"done":true}]' "a done row's paths are gone"
fires "a done row whose glob still matches fails" '.rows += [{"id":"fixture-glob","mechanism":"fixture","path":"docs/setup/profiles/adopter-*.install-profile.json","replacedBy":"x","slice":"A16","trigger":"x","refCount":0,"done":true}]' "a done row's paths are gone"
fires "a done row with references left fails" '.rows += [{"id":"fixture-refs","mechanism":"fixture","path":null,"replacedBy":"x","slice":"A16","trigger":"x","refCount":3,"done":true}]' "a done row has driven its references to zero"
fires "a slice marked done with one row still open fails" '(.rows[] | select(.id == "codex-hook-adapter") | .done) = true' "a slice is done only with every one of its rows closed"
fires "an unknown slice fails" '.rows[0].slice = "B9"' "every slice is a plan slice"
fires "a path outside the repository fails" '.rows[0].path = "../outside"' "path is null, a path, a glob or path#token"
jq '.' "$SCHEDULE" > "$TMP/base.json" || exit 1
fires "a removed row fails against the base" '.rows |= map(select(.id != "uninstall-sh"))' "no row is removed" "$TMP/base.json"
jq '(.rows[] | select(.id == "known-refusals") | .done) = true' "$SCHEDULE" > "$TMP/base-done.json" || exit 1
fires "a done row reopened fails against the base" '.' "no row is removed" "$TMP/base-done.json"

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-deletion-schedule.sh"
else
  echo "FAIL - test-deletion-schedule.sh ($fails failure(s))"
  exit 1
fi
